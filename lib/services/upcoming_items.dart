import '../models/account.dart';
import '../models/reminder.dart';
import '../models/transaction.dart';
import '../providers/finance_provider.dart';
import '../utils/dates.dart';
import 'card_bill.dart';
import 'recurring_detector.dart';
import 'reminder_schedule.dart';

/// Where an Upcoming row comes from.
enum UpcomingKind { cardBill, recurring, reminder }

/// One Upcoming row as data: the dashboard card and the home-screen widget
/// both render from [buildUpcomingItems], so they list the same things.
class UpcomingItem {
  final UpcomingKind kind;
  final DateTime due;

  /// Calendar days from today to [due]; negative is overdue.
  final int days;
  final String label;
  final double? amount;

  /// Asks for attention: a card bill due soon or overdue, an overdue
  /// repeat, a reminder due today or earlier.
  final bool urgent;

  /// A card cycle that owes nothing right now (not billed yet, or paid):
  /// its amount is the live figure building toward the next statement.
  final bool muted;

  /// Null for card bills, which show a card icon.
  final String? categoryId;
  final TxType type;
  final CardBillStatus? cardStatus;
  final Account? card;
  final Reminder? reminder;

  /// The recurring pattern's key, which the hide list uses.
  final String? hideKey;

  const UpcomingItem({
    required this.kind,
    required this.due,
    required this.days,
    required this.label,
    required this.amount,
    required this.urgent,
    required this.muted,
    this.categoryId,
    required this.type,
    this.cardStatus,
    this.card,
    this.reminder,
    this.hideKey,
  });

  /// A card bill whose current cycle was marked paid.
  bool get paid => cardStatus?.phase == CardBillPhase.paid;
}

/// Whether a date of [h] since its last payment was marked paid by hand (its
/// alert never came).
bool hitMarkedPaid(FinanceProvider finance, RecurringHit h) {
  final through = DateTime.tryParse(finance.patternPaidThrough(h.key) ?? '');
  return through != null && !_day(h.firstDue).isAfter(through);
}

/// The mark [h] had before its latest one by hand: the date before the last
/// it covers, or null when that is its first since the last payment. For
/// Mark unpaid, which takes back one.
String? hitMarkBefore(FinanceProvider finance, RecurringHit h) {
  final through = DateTime.tryParse(finance.patternPaidThrough(h.key) ?? '');
  if (through == null) return null;
  DateTime? before;
  for (var d = _day(h.firstDue); ; d = h.after(d)) {
    if (h.after(d).isAfter(through)) break;
    before = d;
  }
  return before == null
      ? null
      : '${monthKey(before)}-${'${before.day}'.padLeft(2, '0')}';
}

DateTime _day(DateTime d) => DateTime(d.year, d.month, d.day);

/// [hits] with each payment's [RecurringHit.nextDue] at the first date still
/// owed as of [now], soonest first. A date is paid without a payment to see
/// when it was marked paid by hand, or when the reminder that stands for it
/// ([reminderCoversHit]) is. Every list of what is due reads its dates
/// here, so they agree; a payment has ended once this date is more than
/// [kReminderGraceDays] past. Hits already moved stay as they are. [hits]
/// holds every payment: a paid reminder settles one of them, and none while
/// it could be another's.
List<RecurringHit> owedHits(
  FinanceProvider finance,
  List<RecurringHit> hits,
  DateTime now,
) {
  /// The other payments [paid] of [r] may stand for as well: with the same
  /// amount and category, one made or first due around it.
  int others(RecurringHit h, Reminder r, DateTime paid) => hits
      .where(
        (o) =>
            o.key != h.key &&
            _sameBill(r, o) &&
            [o.lastDate, o.firstDue, o.after(o.firstDue)].any(
              (d) => calendarDaysBetween(d, paid).abs() <= kReminderGraceDays,
            ),
      )
      .map((o) => o.key)
      .toSet()
      .length;

  RecurringHit owed(RecurringHit h) {
    final through = DateTime.tryParse(finance.patternPaidThrough(h.key) ?? '');
    final own = [
      for (final r in finance.reminders)
        if (_sameBill(r, h)) r,
    ];
    if (own.isEmpty && through == null) return h;
    var hit = h;
    for (var i = 0; i < kMaxReminderCatchUp; i++) {
      final due = _day(hit.nextDue);
      // The reminder is the bill, and says itself what is paid.
      if (own.any((r) => _repeatsAs(r, h) && reminderCoversHit(r, hit, now))) {
        break;
      }
      DateTime? next;
      final settled = [
        for (final r in own)
          if (_paidOccurrence(r, due) case final paid?) (r, paid),
      ];
      for (final (r, paid) in settled) {
        if (others(h, r, paid) >= settled.length) continue;
        // On the reminder's own dates: counted from the payment's, the two
        // would part.
        next = _repeatsAs(r, h)
            ? reminderDueDatesBetween(
                r,
                addCalendarDays(paid, 1),
                DateTime(paid.year, paid.month + r.cycle.months + 1, 0),
              ).firstOrNull
            : hit.after(due);
        if (next != null) break;
      }
      if (next == null && through != null && !due.isAfter(through)) {
        next = hit.after(due);
      }
      if (next == null) break;
      hit = hit.owedFrom(next);
    }
    return hit;
  }

  return [for (final h in hits) owed(h)]..sort((a, b) {
    final byDate = a.nextDue.compareTo(b.nextDue);
    return byDate != 0 ? byDate : a.key.compareTo(b.key);
  });
}

/// Every date of [h] from its [RecurringHit.nextDue] through [end]. From the
/// one a reminder that repeats as it does stands for, the later dates are
/// the reminder's own.
List<DateTime> owedDates(
  FinanceProvider finance,
  RecurringHit h,
  DateTime end,
) {
  final own = [
    for (final r in finance.reminders)
      if (_sameBill(r, h) && _repeatsAs(r, h)) r,
  ];
  bool reminded(DateTime d) =>
      own.any((r) => _occurrencesNear(r, d).isNotEmpty);
  final out = <DateTime>[];
  var d = _day(h.nextDue);
  while (!d.isAfter(end)) {
    out.add(d);
    if (reminded(d)) break;
    d = h.after(d);
    if (reminded(d)) break;
  }
  return out;
}

/// Whether [r] comes as often as [h], and so goes on standing for it.
bool _repeatsAs(Reminder r, RecurringHit h) =>
    !r.isOnce && r.cycle.months == (h.cycle?.months ?? 1);

/// The dates of [r] close enough to [due] to stand for a payment due then.
List<DateTime> _occurrencesNear(Reminder r, DateTime due) =>
    reminderDueDatesBetween(
      r,
      addCalendarDays(due, -_kCoverDays),
      addCalendarDays(due, _kCoverDays),
    );

/// The occurrence of [r] that stands for a payment due on [due] and is
/// marked paid ([Reminder.lastPaidMonth] alone: one from before the reminder
/// was made is not paid); null when there is none.
DateTime? _paidOccurrence(Reminder r, DateTime due) {
  final paid = r.lastPaidMonth;
  if (paid == null) return null;
  return _occurrencesNear(
    r,
    due,
  ).where((d) => paid.compareTo(monthKey(d)) >= 0).firstOrNull;
}

/// How many days ahead a detected payment is listed.
const int _kUpcomingDays = 14;

/// Card bills with something outstanding, detected repeats due within
/// [_kUpcomingDays] or up to a week overdue that the user has not hidden or
/// marked paid, and reminders from a week before their due day, soonest
/// first. [hits] may hold every pattern.
List<UpcomingItem> buildUpcomingItems(
  FinanceProvider finance, {
  required List<RecurringHit> hits,
  required Set<String> hidden,
  required DateTime now,
}) {
  final items = <UpcomingItem>[];
  for (final a in finance.openAccounts) {
    final s = cardBillStatus(a, now);
    if (s == null) continue;
    // What the card owes now: EMI not billed yet is no part of a bill.
    final out = finance.cardDue(a);
    if (out == null || out <= 0) continue;
    items.add(
      UpcomingItem(
        kind: UpcomingKind.cardBill,
        due: s.due,
        days: calendarDaysBetween(now, s.due),
        label: '${a.name} bill',
        amount: out,
        urgent: s.urgent,
        muted: s.phase != CardBillPhase.billed,
        type: TxType.expense,
        cardStatus: s,
        card: a,
      ),
    );
  }
  for (final h in owedHits(finance, hits, now)) {
    if (hidden.contains(h.key)) continue;
    final days = h.daysUntil(now);
    if (days > _kUpcomingDays || days < -kReminderGraceDays) continue;
    // A reminder for the same payment is its row already.
    if (finance.reminders.any((r) => reminderCoversHit(r, h, now))) continue;
    items.add(
      UpcomingItem(
        kind: UpcomingKind.recurring,
        due: h.nextDue,
        days: days,
        label: h.label,
        amount: h.expectedAmount,
        urgent: days < 0,
        muted: false,
        categoryId: h.categoryId,
        type: h.type,
        hideKey: h.key,
      ),
    );
  }
  for (final r in finance.reminders) {
    if (reminderFinished(r, now)) continue;
    final days = reminderDaysUntil(r, now);
    if (days > 7) continue;
    items.add(
      UpcomingItem(
        kind: UpcomingKind.reminder,
        due: reminderNextDue(r, now),
        days: days,
        label: r.name,
        amount: r.expectedAmount,
        urgent: days <= 0,
        muted: false,
        categoryId: r.categoryId,
        // A salary reminder is money in, and shows in green.
        type: reminderIsIncome(r) ? TxType.income : TxType.expense,
        reminder: r,
      ),
    );
  }
  items.sort((a, b) => a.due.compareTo(b.due));
  return items;
}

/// Whether reminder [r] already stands for the payment [h] was detected
/// from, so the two show as one row (and count once in the monthly budget):
/// - an Add it for me reminder whose name reads as the hit's payee: it
///   notes its own rows with its name, which the detector then groups;
/// - any reminder in the hit's category expecting the same amount (to the
///   rupee) with a date it still owes within 3 days of the hit's next date.
bool reminderCoversHit(Reminder r, RecurringHit h, DateTime now) {
  // A finished one-time reminder is gone from Upcoming; it must not keep
  // hiding the payment it once stood for.
  if (h.type != TxType.expense || reminderFinished(r, now)) return false;
  if (r.autoAdd) {
    final name = r.name
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9]+'), ' ')
        .trim();
    if (name.isNotEmpty && h.key == 'expense|$name') return true;
  }
  if (!_sameBill(r, h)) return false;
  final next = reminderNextDue(r, now);
  if (!_repeatsAs(r, h)) {
    return calendarDaysBetween(h.nextDue, next).abs() <= _kCoverDays;
  }
  // Not its next alone: an overdue one lists the date after it as well.
  return _occurrencesNear(
    r,
    h.nextDue,
  ).any((d) => !d.isBefore(next) && !reminderOccurrenceDone(r, d));
}

/// How far apart a reminder's date and the payment's it stands for may be.
const int _kCoverDays = 3;

bool _sameBill(Reminder r, RecurringHit h) {
  final expected = r.expectedAmount;
  return expected != null &&
      h.type == TxType.expense &&
      (expected - h.expectedAmount).abs() < 1 &&
      r.categoryId == h.categoryId;
}
