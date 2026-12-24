import '../models/transaction.dart';
import 'sms_parser.dart';

/// The missing payment check. A bank alert states the balance after its
/// payment, so between two alerts of one number the payments here should
/// add up to the change. Where they don't, a payment is missing. Pure: the
/// provider hands in the rows, and nothing here writes one.

/// How far back the check reads: well past [_kReportFor], so an old gap a
/// newer one cancels is still seen.
const Duration kGapLookback = Duration(days: 60);

/// A gap older than this is not worth asking about.
const Duration _kReportFor = Duration(days: 30);

/// How long after an alert its gap stays quiet: the missing alert may only
/// be late.
const Duration _kSettleFor = Duration(hours: 2);

/// Differences under ₹1, in paise: rounding by the bank.
const int _kIgnoreUnder = 100;

/// Alerts this close together may have arrived in another order than the
/// bank sent them.
const Duration _kBurst = Duration(minutes: 5);

/// The longest burst [_inBankOrder] puts back in order.
const int _kMaxBurst = 8;

/// Payment apps: an alert of theirs may be about any bank's money.
const Set<String> _appCodes = {
  'PAYTM',
  'PHONPE',
  'GPAY',
  'AMAZONP',
  'MOBIKW',
  'FREECH',
  'BHIMPAY',
};

/// Whether an alert from [sender] that names no account may be about a bank
/// with [codes]: its sender names that bank, or no bank at all.
bool mayBeAbout(Set<String> codes, String sender) {
  final code = SmsTxnParser.dedupBankOf(sender);
  return codes.contains(code) ||
      _appCodes.contains(code) ||
      !SmsTxnParser.knownBankCodes.contains(code);
}

/// When [t] reached the phone; the date stands in for a row with no arrival
/// time. One value per row, so every row has one place in the order.
DateTime gapTimeOf(Tx t) => t.receivedAt ?? t.smsArrivedAt;

/// A row and what it moves the balance by, in paise. A category split is
/// one row, its anchor, at the payment's total.
typedef GapRow = ({Tx tx, int paise});

/// A difference between two balances the bank stated and the payments
/// between them.
class BalanceGap {
  final String accountId;

  /// The two alerts, in the order they arrived.
  final Tx from;
  final Tx to;

  /// How much lower the bank's balance is than the payments here make it:
  /// money out that is missing. Negative when the balance is higher.
  final int paise;

  const BalanceGap({
    required this.accountId,
    required this.from,
    required this.to,
    required this.paise,
  });

  bool get isOut => paise > 0;
  double get amount => paise.abs() / 100;

  /// What Ignore remembers: another amount between the same rows asks again.
  String get key => '${from.id}|${to.id}|$paise';

  /// The two rows' dates, earlier first: the later one may have arrived
  /// first.
  DateTime get start => from.date.isBefore(to.date) ? from.date : to.date;
  DateTime get end => from.date.isBefore(to.date) ? to.date : from.date;

  /// Where Add it dates the missing payment: midway, always before [end],
  /// whose stated balance then includes it, so today's balance stays put.
  DateTime get addAt => start == end
      ? end.subtract(const Duration(seconds: 1))
      : start.add(end.difference(start) ~/ 2);

  /// Whether the gap is old enough to be real and new enough to matter.
  bool isDueAt(DateTime now) {
    final age = now.difference(gapTimeOf(to));
    return age >= _kSettleFor && age <= _kReportFor;
  }
}

/// A stated balance after [from]'s, and the paise the rows between leave
/// unexplained.
typedef _Step = ({GapRow from, GapRow to, int missing, bool others});

/// The gaps on bank [accountId], oldest first, their age not looked at
/// ([BalanceGap.isDueAt]).
///
/// [rows] are the confirmed rows its balance runs over, in ledger order.
/// [cardKeys] are its linked debit cards' numbers, whose alerts state this
/// bank's balance. [doubtful] rows may have moved this balance but are not
/// counted: one between two alerts keeps that pair quiet. [elsewhere] rows
/// are counted somewhere else but could be this bank's.
List<BalanceGap> findBalanceGaps({
  required String accountId,
  required List<GapRow> rows,
  required Set<String> cardKeys,
  required List<Tx> doubtful,
  required List<GapRow> elsewhere,
  required DateTime now,
}) {
  final tomorrow = DateTime(now.year, now.month, now.day + 1);
  bool byHand(Tx t) => t.acctKey?.startsWith('manual:') ?? true;
  // The balance leaves rows dated after today out, so such a row cannot
  // bound a gap either: adding a payment before it would move today's
  // balance.
  bool states(Tx t) =>
      t.source == TxSource.sms &&
      t.balanceAfter != null &&
      t.receivedAt != null &&
      !byHand(t) &&
      SmsTxnParser.isDltSender(t.sender) &&
      t.date.isBefore(tomorrow);

  List<GapRow> sorted(int Function(Tx a, Tx b) order) {
    final list = rows.indexed.toList()
      ..sort((a, b) {
        final c = order(a.$2.tx, b.$2.tx);
        return c != 0 ? c : a.$1.compareTo(b.$1);
      });
    return [for (final (_, r) in list) r];
  }

  final arrived = sorted((a, b) => gapTimeOf(a).compareTo(gapTimeOf(b)));
  // Rows with one date come latest arrival first here, the other way round
  // from [arrived]: where the two orders disagree, neither is certain.
  final dated = sorted((a, b) {
    final c = a.date.compareTo(b.date);
    return c != 0 ? c : gapTimeOf(b).compareTo(gapTimeOf(a));
  });

  // With one real number the linked cards' alerts state its balance. With
  // several, each number is checked on its own.
  final keys = {
    for (final r in rows)
      if (!byHand(r.tx) && !cardKeys.contains(r.tx.acctKey)) r.tx.acctKey!,
  };
  final numbers = {for (final k in keys) _wholeNumber(k, keys)};
  final gaps = <BalanceGap>[];
  for (final number in numbers.length > 1 ? numbers : {null}) {
    bool other(Tx t) =>
        number != null &&
        !byHand(t) &&
        _wholeNumber(t.acctKey!, keys) != number;
    bool anchors(Tx t) => !other(t) && states(t);
    List<_Step> steps(List<GapRow> order) {
      final out = <_Step>[];
      GapRow? from;
      var moved = 0;
      var others = false;
      for (final r in order) {
        final t = r.tx;
        if (other(t)) {
          others = true;
          continue;
        }
        moved += r.paise;
        if (!states(t)) continue;
        if (from != null) {
          final off = _stated(from.tx) + moved - _stated(t);
          out.add((
            from: from,
            to: r,
            missing: off.abs() < _kIgnoreUnder ? 0 : off,
            others: others,
          ));
        }
        from = r;
        moved = 0;
        others = false;
      }
      return out;
    }

    final (order, unsure) = _inBankOrder(arrived, anchors, other);
    final chain = steps(order);
    if (chain.every((s) => s.missing == 0)) continue;
    final quiet = _cancelled(chain);
    final byDate = {
      for (final s in steps(_inBankOrder(dated, anchors, other).$1))
        s.to.tx.id: s,
    };
    for (final (i, s) in chain.indexed) {
      if (s.missing == 0 || quiet.contains(i)) continue;
      // Whose balance the other number's payments moved is not known.
      if (s.others) continue;
      final from = s.from.tx;
      final to = s.to.tx;
      if (unsure.contains(from.id) || unsure.contains(to.id)) continue;
      // The dates tell another story: where they explain either balance,
      // the alerts arrived out of order.
      final d = byDate[to.id];
      final agree = d?.from.tx.id == from.id && d?.missing == s.missing;
      if (!agree && (d?.missing == 0 || byDate[from.id]?.missing == 0)) {
        continue;
      }
      // The alerts drop the sign of an overdrawn balance.
      final a = _stated(from);
      final b = _stated(to);
      if ([
        s.missing - 2 * a,
        s.missing + 2 * b,
        s.missing - 2 * a + 2 * b,
      ].any((off) => off.abs() < _kIgnoreUnder)) {
        continue;
      }
      final gap = BalanceGap(
        accountId: accountId,
        from: from,
        to: to,
        paise: s.missing,
      );
      bool within(DateTime at, DateTime lo, DateTime hi) =>
          !at.isBefore(lo) && !at.isAfter(hi);
      if (doubtful.any(
        (t) =>
            within(gapTimeOf(t), gapTimeOf(from), gapTimeOf(to)) ||
            within(t.date, gap.start, gap.end),
      )) {
        continue;
      }
      if (_explained(gap, order, elsewhere, byHand, states)) continue;
      gaps.add(gap);
    }
  }
  return gaps;
}

int _stated(Tx t) => (t.balanceAfter! * 100).round();

bool _same(int a, int b) => (a - b).abs() < _kIgnoreUnder;

/// [key], or the one longer mask in [keys] it is the end of: a bank that
/// writes both XX351 and XX7351 names one account.
String _wholeNumber(String key, Set<String> keys) {
  final [bank, digits] = [key.split(':').first, key.split(':').last];
  final longer = [
    for (final k in keys)
      if (k.length > key.length && k.startsWith('$bank:') && k.endsWith(digits))
        k,
  ];
  return digits.length >= 3 && longer.length == 1 ? longer.single : key;
}

/// [order] with each burst of alerts ([_kBurst]) that arrived out of order
/// put back the way the bank sent it, where the stated balances prove one
/// way. The set holds the alerts of the bursts where they don't: nothing is
/// known there. Only rows that [anchors] accepts state a balance; [other]
/// marks another number's.
(List<GapRow>, Set<String>) _inBankOrder(
  List<GapRow> order,
  bool Function(Tx t) anchors,
  bool Function(Tx t) other,
) {
  bool close(GapRow a, GapRow b) =>
      gapTimeOf(b.tx).difference(gapTimeOf(a.tx)).abs() <= _kBurst;
  // The balance just before an alert, by its own figures.
  int opens(GapRow r) => _stated(r.tx) - r.paise;
  final out = <GapRow>[];
  final unsure = <String>{};
  int? balance;
  for (var i = 0; i < order.length;) {
    var end = i + 1;
    while (end < order.length && close(order[end - 1], order[end])) {
      end++;
    }
    var burst = order.sublist(i, end);
    i = end;
    final before = balance;
    // What the rows here with no balance move: they may sit anywhere in it.
    var loose = 0;
    for (final r in burst) {
      if (!anchors(r.tx) && !other(r.tx)) loose += r.paise;
    }
    var swapped = false;
    for (final (at, r) in burst.indexed) {
      if (!anchors(r.tx)) {
        if (balance != null && !other(r.tx)) balance += r.paise;
        continue;
      }
      // It does not follow what came before it, but does follow one that
      // arrived after it.
      if (!swapped && (balance == null || !_same(balance, opens(r)))) {
        swapped = burst
            .skip(at + 1)
            .takeWhile((l) => close(r, l))
            .any(
              (l) =>
                  anchors(l.tx) &&
                  (_same(_stated(l.tx), opens(r)) ||
                      _same(_stated(l.tx) + loose, opens(r))),
            );
      }
      balance = _stated(r.tx);
    }
    if (swapped) {
      final paths = <List<GapRow>>[];
      if (burst.length <= _kMaxBurst && burst.every((r) => anchors(r.tx))) {
        for (final start in burst) {
          final left = [...burst]..remove(start);
          final path = [start];
          while (left.isNotEmpty) {
            final next = left.indexWhere(
              (r) => _same(_stated(path.last.tx), opens(r)),
            );
            if (next == -1) break;
            path.add(left.removeAt(next));
          }
          if (left.isEmpty) paths.add(path);
        }
      }
      // Money out and in again adds up both ways round: only the one that
      // follows what came before is then proven.
      final sent =
          paths
              .where((p) => before != null && _same(before, opens(p.first)))
              .firstOrNull ??
          (paths.length == 1 ? paths.single : null);
      if (sent != null) {
        burst = sent;
        balance = _stated(sent.last.tx);
      } else {
        unsure.addAll([for (final r in burst) r.tx.id]);
      }
    }
    out.addAll(burst);
  }
  return (out, unsure);
}

/// The places in [chain] of gaps that cancel out: a run whose sum returns
/// to where it began is alerts out of order, not missing payments.
Set<int> _cancelled(List<_Step> chain) {
  final out = <int>{};
  // The last place each running sum was reached; 0 is before the first gap.
  final last = <int, int>{};
  var sum = 0;
  final sums = [0, for (final s in chain) sum += s.missing];
  for (final (i, v) in sums.indexed) {
    last[v] = i;
  }
  for (var i = 0; i < chain.length; i++) {
    if (chain[i].missing == 0) continue;
    for (var j = i; j < last[sums[i]]!; j++) {
      out.add(j);
    }
  }
  return out;
}

/// Whether one row could be [gap]'s missing payment: entered or placed by
/// hand on the days it covers, on this account just outside it or among
/// [elsewhere], or inside it where the bank never had it or booked it
/// later. A typed time is not exact, and adding the payment then would
/// count it twice. An alert with no balance counts the same way when it
/// arrived within [_kBurst] of either end. Never several rows together:
/// a few small ones add up to almost any amount.
bool _explained(
  BalanceGap gap,
  List<GapRow> order,
  List<GapRow> elsewhere,
  bool Function(Tx t) byHand,
  bool Function(Tx t) states,
) {
  final ends = [gapTimeOf(gap.from), gapTimeOf(gap.to)];
  // Where Add it puts the payment is one of the days, even the one before.
  final times = [gap.start, gap.end, gap.addAt, ...ends]..sort();
  final first = times.first;
  final last = times.last;
  final from = DateTime(first.year, first.month, first.day);
  final till = DateTime(last.year, last.month, last.day + 1);
  bool near(Tx t) => !t.date.isBefore(from) && t.date.isBefore(till);
  bool late(Tx t) =>
      !states(t) &&
      ends.any((e) => gapTimeOf(t).difference(e).abs() <= _kBurst);

  var inside = false;
  for (final r in order) {
    final t = r.tx;
    if ((byHand(t) ? inside || near(t) : late(t)) &&
        _same(gap.paise, inside ? r.paise : -r.paise)) {
      return true;
    }
    if (t.id == gap.from.id) inside = true;
    if (t.id == gap.to.id) inside = false;
  }
  return elsewhere.any((r) => near(r.tx) && _same(gap.paise, -r.paise));
}
