import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/transaction.dart';
import '../utils/dates.dart';
import 'sms_parser.dart';

/// Whether bank alerts are still importing, per bank: alerts that looked
/// like transactions but could not be read (often a changed SMS format),
/// and banks that sent alerts regularly and then went quiet. The Overview
/// banner reads [buildImportWarnings].
///
/// Only the unreadable alerts are stored (prefs key `import_health_v1`,
/// device only, never in backups, removed by Delete all data); silence is
/// read from the ledger itself.

const String kImportHealthKey = 'import_health_v1';

/// When the SMS inbox was last read up to (SmsImportService's marker).
/// Silence counts only up to it: a bank is not quiet because nothing was
/// imported.
const String kSmsLastScanKey = 'sms_last_scan_millis';

/// Timestamps kept per bank; samples kept per bank; sample length.
const int kMaxUnreadTimes = 30;
const int kMaxUnreadSamples = 3;
const int kMaxSampleChars = 300;

/// Unreadable alerts warn from this many within [kUnreadWindowDays]. One
/// is enough when it stated a completed payment the import skipped
/// ([UnreadHit.droppedButDone]): a monthly EMI alert never sends a second
/// within the window.
const int kUnreadThreshold = 2;
const int kUnreadWindowDays = 14;

/// A bank silent this long is taken as closed, and no longer warned about.
const int kSilenceGiveUpDays = 60;

/// One bank alert reaches the inbox and, as a notification copy, the
/// capture buffer, a moment apart: within this they count as one. The
/// ledger's duplicate check uses the same window.
const Duration kSameAlertWindow = Duration(minutes: 3);

/// Bumped whenever this isolate writes the record or the SMS scan marker,
/// so the Overview banner reads them again even when an import added no
/// rows (the ledger then does not change).
final ValueNotifier<int> importHealthChanged = ValueNotifier<int>(0);

typedef UnreadSample = ({DateTime at, String sender, String body});

/// An unreadable alert: when it was sent, and when this app first saw it
/// (a Weekly import or a range scan can see it days later).
/// [droppedButDone]: it stated a completed debit or credit, but a built-in
/// ignore phrase (often in its footer) or a foreign currency made the
/// parser skip it, rather than a format the parser does not know.
typedef UnreadHit = ({DateTime at, DateTime seen, bool droppedButDone});

/// An alert the parser could not read, as the import hands it over.
/// [unknownSender]: it reads as a bank alert, but its DLT sender code is not
/// one the app knows ([SmsTxnParser.unknownSenderAlert]).
typedef ImportMiss = ({
  String sender,
  String body,
  DateTime date,
  bool droppedButDone,
  bool unknownSender,
});

class BankHealth {
  /// A bank code, or for [unknownSender] the sender's DLT code.
  final String bank;

  /// Readable alerts skipped because the app does not know the sender.
  final bool unknownSender;

  /// Each unreadable alert, oldest first.
  final List<UnreadHit> unread;

  /// The newest few unreadable texts, oldest first.
  final List<UnreadSample> samples;
  final DateTime? dismissedAt;

  const BankHealth({
    required this.bank,
    this.unknownSender = false,
    this.unread = const [],
    this.samples = const [],
    this.dismissedAt,
  });

  BankHealth copyWith({
    List<UnreadHit>? unread,
    List<UnreadSample>? samples,
    DateTime? dismissedAt,
  }) => BankHealth(
    bank: bank,
    unknownSender: unknownSender,
    unread: unread ?? this.unread,
    samples: samples ?? this.samples,
    dismissedAt: dismissedAt ?? this.dismissedAt,
  );

  Map<String, dynamic> toJson() => {
    if (unknownSender) 'unknown': 1,
    'unread': [
      for (final u in unread)
        [
          u.at.millisecondsSinceEpoch,
          u.seen.millisecondsSinceEpoch,
          if (u.droppedButDone) 1,
        ],
    ],
    'samples': [
      for (final s in samples)
        {'at': s.at.millisecondsSinceEpoch, 'sender': s.sender, 'body': s.body},
    ],
    if (dismissedAt != null) 'dismissedAt': dismissedAt!.millisecondsSinceEpoch,
  };

  factory BankHealth.fromJson(String bank, Map<String, dynamic> json) {
    DateTime? at(Object? v) =>
        v is num ? DateTime.fromMillisecondsSinceEpoch(v.toInt()) : null;
    final unread = <UnreadHit>[];
    for (final v in json['unread'] as List? ?? const []) {
      // [sent, seen, 1 when droppedButDone], or a bare send time (seen
      // then).
      final sent = at(v is List && v.isNotEmpty ? v[0] : v);
      if (sent == null) continue;
      final seen = v is List && v.length > 1 ? at(v[1]) : null;
      unread.add((
        at: sent,
        seen: seen ?? sent,
        droppedButDone: v is List && v.length > 2 && v[2] == 1,
      ));
    }
    unread.sort((a, b) => a.at.compareTo(b.at));
    return BankHealth(
      bank: bank,
      unknownSender: json['unknown'] == 1,
      unread: unread,
      samples: [
        for (final s in json['samples'] as List? ?? const [])
          if (s is Map && at(s['at']) != null)
            (
              at: at(s['at'])!,
              sender: '${s['sender'] ?? ''}',
              body: '${s['body'] ?? ''}',
            ),
      ],
      dismissedAt: at(json['dismissedAt']),
    );
  }
}

class ImportHealthState {
  final Map<String, BankHealth> banks;
  const ImportHealthState(this.banks);
  static const empty = ImportHealthState({});
}

/// Reads and writes [kImportHealthKey]. Writes reload from prefs first, so a
/// background engine's writes are never lost.
class ImportHealth {
  /// The record, without anything older than [kSilenceGiveUpDays]: a bank
  /// with no new misses would otherwise keep its sample texts for good.
  ///
  /// [fromStorage] reloads prefs first, which re-reads every stored key
  /// (the ledger among them), to see what the headless import wrote from
  /// its own isolate. Without it the read comes from this isolate's cached
  /// copy, which already holds this isolate's own writes.
  static Future<ImportHealthState> load({
    DateTime? now,
    bool fromStorage = true,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    if (fromStorage) await prefs.reload();
    final cutoff = (now ?? DateTime.now()).subtract(
      const Duration(days: kSilenceGiveUpDays),
    );
    final state = _decode(prefs.getString(kImportHealthKey));
    var pruned = false;
    final banks = <String, BankHealth>{};
    for (final e in state.banks.entries) {
      final h = e.value;
      final unread = [
        for (final u in h.unread)
          if (!u.at.isBefore(cutoff)) u,
      ];
      final samples = [
        for (final s in h.samples)
          if (!s.at.isBefore(cutoff)) s,
      ];
      if (unread.length != h.unread.length ||
          samples.length != h.samples.length) {
        pruned = true;
      }
      banks[e.key] = h.copyWith(unread: unread, samples: samples);
    }
    if (!pruned) return state;
    final kept = ImportHealthState(banks);
    await prefs.setString(
      kImportHealthKey,
      jsonEncode({for (final e in banks.entries) e.key: e.value.toJson()}),
    );
    return kept;
  }

  /// When the SMS inbox was last read up to, or null before the first scan.
  static Future<DateTime?> lastScan() async {
    final prefs = await SharedPreferences.getInstance();
    final millis = prefs.getInt(kSmsLastScanKey);
    return millis == null ? null : DateTime.fromMillisecondsSinceEpoch(millis);
  }

  static ImportHealthState _decode(String? raw) {
    if (raw == null) return ImportHealthState.empty;
    try {
      final map = jsonDecode(raw) as Map<String, dynamic>;
      return ImportHealthState({
        for (final e in map.entries)
          if (e.value is Map)
            e.key: BankHealth.fromJson(
              e.key,
              Map<String, dynamic>.from(e.value as Map),
            ),
      });
    } catch (e) {
      // A damaged record only costs the warning history.
      debugPrint('Import health unreadable: $e');
      return ImportHealthState.empty;
    }
  }

  static Future<void> _save(ImportHealthState state) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      kImportHealthKey,
      jsonEncode({
        for (final e in state.banks.entries) e.key: e.value.toJson(),
      }),
    );
    changed();
  }

  /// Tells the banner to read the record and the scan marker again.
  static void changed() => importHealthChanged.value++;

  /// Adds alerts the parser could not read. An alert already held (a
  /// re-scan of a date range, or the same alert's notification copy) is
  /// counted once: one per bank within [kSameAlertWindow].
  static Future<void> recordUnreadable(
    List<ImportMiss> misses, {
    DateTime? now,
  }) async {
    if (misses.isEmpty) return;
    final seenAt = now ?? DateTime.now();
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    final banks = {..._decode(prefs.getString(kImportHealthKey)).banks};
    final cutoff = seenAt.subtract(const Duration(days: kSilenceGiveUpDays));
    var changed = false;
    for (final m in misses) {
      // An unknown sender by its code alone, so "AD-" and "VM-" copies of
      // one sender are one entry.
      final bank = m.unknownSender
          ? SmsTxnParser.dltCodeOf(m.sender) ?? ''
          : SmsTxnParser.dedupBankOf(m.sender);
      if (bank.isEmpty || m.date.isBefore(cutoff)) continue;
      // An unreadable alert from a sender once unknown starts afresh: kept
      // under the old entry it would stay hidden with that card.
      final old = banks[bank];
      final was = old != null && old.unknownSender == m.unknownSender
          ? old
          : BankHealth(bank: bank, unknownSender: m.unknownSender);
      // Stored to the millisecond.
      final at = DateTime.fromMillisecondsSinceEpoch(
        m.date.millisecondsSinceEpoch,
      );
      if (was.unread.any(
        (u) => u.at.difference(at).abs() <= kSameAlertWindow,
      )) {
        continue;
      }
      final unread = [
        ...was.unread,
        (at: at, seen: seenAt, droppedButDone: m.droppedButDone),
      ]..sort((a, b) => a.at.compareTo(b.at));
      final body = m.body.length > kMaxSampleChars
          ? m.body.substring(0, kMaxSampleChars)
          : m.body;
      final samples = [
        for (final s in was.samples)
          if (!s.at.isBefore(cutoff)) s,
        (at: at, sender: m.sender, body: body),
      ]..sort((a, b) => a.at.compareTo(b.at));
      final kept = [
        for (final u in unread)
          if (!u.at.isBefore(cutoff)) u,
      ];
      banks[bank] = was.copyWith(
        unread: kept.length > kMaxUnreadTimes
            ? kept.sublist(kept.length - kMaxUnreadTimes)
            : kept,
        samples: samples.length > kMaxUnreadSamples
            ? samples.sublist(samples.length - kMaxUnreadSamples)
            : samples,
      );
      changed = true;
    }
    if (changed) await _save(ImportHealthState(banks));
  }

  /// Hides [bank]'s current warning; an unreadable alert seen after this,
  /// or for a silent bank a new alert and a fresh silence, brings it back.
  static Future<void> dismiss(String bank, DateTime now) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    final banks = {..._decode(prefs.getString(kImportHealthKey)).banks};
    banks[bank] = (banks[bank] ?? BankHealth(bank: bank)).copyWith(
      dismissedAt: now,
    );
    await _save(ImportHealthState(banks));
  }

  /// Drops the skipped alerts of senders the user now imports from, once a
  /// scan from [from] read them again: those from that day on are in the
  /// ledger. An entry with an earlier alert stays, so its card stays.
  static Future<void> forgetImported(DateTime from) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    final banks = {..._decode(prefs.getString(kImportHealthKey)).banks};
    final day = DateTime(from.year, from.month, from.day);
    final before = banks.length;
    banks.removeWhere(
      (code, h) =>
          h.unknownSender &&
          SmsTxnParser.isUserBankCode(code) &&
          h.unread.every((u) => !u.at.isBefore(day)),
    );
    if (banks.length == before) return;
    await _save(ImportHealthState(banks));
  }
}

/// A bank that alerted regularly and then stopped.
class BankSilence {
  final String bank;
  final DateTime lastAlert;
  final int usualGapDays;
  const BankSilence({
    required this.bank,
    required this.lastAlert,
    required this.usualGapDays,
  });
}

/// Each row's bank code, by the row object. The code depends only on the
/// row's sender, and a row is never changed in place (an edit replaces the
/// object), so it holds as long as the row lives: the banner's scan after a
/// data change runs the sender patterns only on rows it has not seen.
final Expando<String> _bankOfRow = Expando('bankOfRow');

/// Banks with at least 5 alerts in the 120 days before their latest one,
/// spread over 30 days or more, whose latest alert is older than 3 times
/// their usual (median) gap, and at least 10 days, but within the last
/// [kSilenceGiveUpDays]. [rows] should hold imported rows, confirmed and
/// waiting for review; others are ignored.
///
/// Quiet days count up to [scannedUntil], the last inbox scan: with
/// Auto-import off, or Weekly and the app unopened, nothing arrived because
/// nothing was read, not because the bank stopped. None before a first
/// scan.
List<BankSilence> detectSilentBanks(
  Iterable<Tx> rows,
  DateTime now, {
  required DateTime? scannedUntil,
}) {
  if (scannedUntil == null) return const [];
  final until = scannedUntil.isAfter(now) ? now : scannedUntil;
  final today = DateTime(until.year, until.month, until.day);
  final byBank = <String, List<DateTime>>{};
  for (final t in rows) {
    if (t.source != TxSource.sms || t.sender.trim().isEmpty) continue;
    final bank = _bankOfRow[t] ??= SmsTxnParser.dedupBankOf(t.sender);
    if (bank.isEmpty) continue;
    (byBank[bank] ??= []).add(t.date);
  }
  final out = <BankSilence>[];
  for (final e in byBank.entries) {
    final dates = e.value..sort();
    final last = dates.last;
    final from = last.subtract(const Duration(days: 120));
    final recent = [
      for (final d in dates)
        if (!d.isBefore(from)) d,
    ];
    if (recent.length < 5) continue;
    if (recent.last.difference(recent.first).inDays < 30) continue;
    final days = <DateTime>{
      for (final d in recent) DateTime(d.year, d.month, d.day),
    }.toList()..sort();
    final gaps = [
      for (var i = 1; i < days.length; i++)
        calendarDaysBetween(days[i - 1], days[i]),
    ]..sort();
    if (gaps.isEmpty) continue;
    final median = gaps[gaps.length ~/ 2] < 1 ? 1 : gaps[gaps.length ~/ 2];
    final quiet = calendarDaysBetween(last, today);
    final threshold = median * 3 < 10 ? 10 : median * 3;
    if (quiet <= threshold || quiet > kSilenceGiveUpDays) continue;
    out.add(BankSilence(bank: e.key, lastAlert: last, usualGapDays: median));
  }
  return out;
}

enum ImportWarningKind { unreadable, silent, unknownSender }

class ImportWarning {
  final String bank;
  final ImportWarningKind kind;

  /// Unreadable alerts in the window; 0 for silence.
  final int count;

  /// The first unreadable alert in the window, or the last alert read.
  final DateTime since;
  final int usualGapDays;
  final BankHealth? health;

  /// Every unreadable alert in the window stated a completed payment the
  /// import skipped ([UnreadHit.droppedButDone]), so no format change is
  /// to blame.
  final bool droppedButDone;

  const ImportWarning({
    required this.bank,
    required this.kind,
    required this.count,
    required this.since,
    this.usualGapDays = 0,
    this.health,
    this.droppedButDone = false,
  });
}

/// What the Overview banner should say, most urgent first: unreadable
/// alerts (2 or more sent in 14 days, or 1 that stated a completed payment,
/// and seen after a dismissal), then silent banks (unless dismissed since
/// their last alert). A bank with both shows once, as unreadable.
List<ImportWarning> buildImportWarnings(
  ImportHealthState health,
  List<BankSilence> silent,
  DateTime now,
) {
  final windowStart = now.subtract(const Duration(days: kUnreadWindowDays));
  final out = <ImportWarning>[];
  final unknown = <ImportWarning>[];
  final seen = <String>{};
  for (final h in health.banks.values) {
    if (h.unknownSender) {
      // One is enough, at any age [load] keeps: each was a payment the
      // import dropped. Gone once marked not a bank. One the user imports
      // from stays until a scan over its alerts ran ([forgetImported]), so
      // a scan that never happened can be asked for again.
      if (h.unread.isEmpty ||
          (SmsTxnParser.isChosenSender(h.bank) &&
              !SmsTxnParser.isUserBankCode(h.bank))) {
        continue;
      }
      unknown.add(
        ImportWarning(
          bank: h.bank,
          kind: ImportWarningKind.unknownSender,
          count: h.unread.length,
          since: h.unread.first.at,
          health: h,
        ),
      );
      continue;
    }
    final dismissed = h.dismissedAt;
    // Seen, not sent, after the dismissal: an alert sent before it but
    // imported later is still news.
    final hits = [
      for (final u in h.unread)
        if (!u.at.isBefore(windowStart) &&
            (dismissed == null || u.seen.isAfter(dismissed)))
          u,
    ];
    if (hits.isEmpty) continue;
    final skippedDone = hits.any((u) => u.droppedButDone);
    if (hits.length < kUnreadThreshold && !skippedDone) continue;
    out.add(
      ImportWarning(
        bank: h.bank,
        kind: ImportWarningKind.unreadable,
        count: hits.length,
        since: hits.first.at,
        health: h,
        droppedButDone: hits.every((u) => u.droppedButDone),
      ),
    );
    seen.add(h.bank);
  }
  out.sort((a, b) => b.count.compareTo(a.count));
  for (final s in silent) {
    if (seen.contains(s.bank)) continue;
    final dismissed = health.banks[s.bank]?.dismissedAt;
    if (dismissed != null && !s.lastAlert.isAfter(dismissed)) continue;
    out.add(
      ImportWarning(
        bank: s.bank,
        kind: ImportWarningKind.silent,
        count: 0,
        since: s.lastAlert,
        usualGapDays: s.usualGapDays,
        health: health.banks[s.bank],
      ),
    );
  }
  // First: the one warning with a fix of a tap.
  unknown.sort((a, b) => b.count.compareTo(a.count));
  return [...unknown, ...out];
}

const _bankNames = {
  'HDFC': 'HDFC',
  'ICICI': 'ICICI',
  'SBI': 'SBI',
  'SBIUPI': 'SBI',
  'SBIINB': 'SBI',
  'AXIS': 'Axis',
  'AXISBK': 'Axis',
  'KOTAK': 'Kotak',
  'IDFC': 'IDFC First',
  'IDFCFB': 'IDFC First',
  'YESBNK': 'Yes Bank',
  'INDUS': 'IndusInd',
  'INDBNK': 'Indian Bank',
  'IDBI': 'IDBI',
  'CENTBK': 'Central Bank',
  'MAHABK': 'Bank of Maharashtra',
  'PNB': 'PNB',
  'BOB': 'Bank of Baroda',
  'BOI': 'Bank of India',
  'CANBNK': 'Canara',
  'UNION': 'Union Bank',
  'UCO': 'UCO',
  'IOB': 'IOB',
  'FEDBNK': 'Federal Bank',
  'RBL': 'RBL',
  'AUBANK': 'AU Bank',
  'DBS': 'DBS',
  'HSBC': 'HSBC',
  'CITI': 'Citi',
  'SCB': 'Standard Chartered',
  'PAYTM': 'Paytm',
  'PHONPE': 'PhonePe',
  'GPAY': 'Google Pay',
  'AMAZONP': 'Amazon Pay',
  'MOBIKW': 'MobiKwik',
  'SLICEIT': 'slice',
  'ONECRD': 'OneCard',
  'TMBANK': 'TMB',
};

/// A display name for a [SmsTxnParser.dedupBankOf] code.
String bankLabel(String code) => _bankNames[code.toUpperCase()] ?? code;
