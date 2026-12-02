import '../models/account.dart';
import '../models/dashboard_layout.dart' show kAheadDays;
import '../models/emi_plan.dart';
import '../models/transaction.dart';
import '../providers/finance_provider.dart';
import '../utils/dates.dart';
import 'recurring_detector.dart';
import 'reminder_schedule.dart';
import 'safe_to_spend.dart';
import 'subscriptions.dart';
import 'upcoming_items.dart' show hitMarkedPaid, reminderCoversHit;

/// The days ahead, one by one: the bills the monthly budget counts, the
/// savings subscriptions, the money expected in, and the balance each day
/// leaves. The Ahead projection and the Expected balance widgets read it.
/// Only known payments and income move the balance: no everyday spending
/// is guessed.

/// What an item does to the balance.
enum ForwardKind { spend, savings, income }

/// One payment expected on a day.
class ForwardItem {
  /// Its own due date; an overdue one keeps the past date.
  final DueBill bill;
  final ForwardKind kind;
  final String categoryId;

  const ForwardItem(this.bill, this.kind, this.categoryId);

  /// Plus for income, minus otherwise.
  double get signed => kind == ForwardKind.income ? bill.amount : -bill.amount;
}

/// One day of the series.
class ForwardDay {
  /// Midnight.
  final DateTime date;

  /// Larger amount first; day 0 also holds overdue items.
  final List<ForwardItem> items;

  /// The expected balance after this day.
  final double balance;

  const ForwardDay({
    required this.date,
    required this.items,
    required this.balance,
  });
}

/// The whole series from today.
class ForwardSeries {
  final double start;

  /// days[0] is today.
  final List<ForwardDay> days;

  const ForwardSeries(this.start, this.days);

  ForwardDay get last => days.last;

  /// The lowest balance; the earliest such day on a tie.
  ForwardDay get lowest {
    var low = days.first;
    for (final d in days.skip(1)) {
      if (d.balance < low.balance) low = d;
    }
    return low;
  }

  Iterable<ForwardItem> get _items => days.expand((d) => d.items);

  double _sum(bool Function(ForwardItem) test) =>
      _items.where(test).fold(0.0, (s, i) => s + i.bill.amount);

  /// Spend items from a detected or marked payment.
  double get spendSubscriptions =>
      _sum((i) => i.kind == ForwardKind.spend && i.bill.patternKey != null);

  /// Spend items from a reminder.
  double get spendReminders =>
      _sum((i) => i.kind == ForwardKind.spend && i.bill.reminderId != null);

  /// Card EMI instalments billed in the window.
  double get cardEmi => _sum((i) => i.bill.emiPlanId != null);

  double get savings => _sum((i) => i.kind == ForwardKind.savings);
  double get income => _sum((i) => i.kind == ForwardKind.income);
}

/// The series from [now]'s day through [to], starting at [start].
///
/// Spending is [billsDue] from [kReminderGraceDays] back, so up to the
/// month's last day it holds the bills the monthly budget counts; a
/// payment repeats only past this month. [savings] (the active savings
/// subscriptions) and the income patterns in [patterns] add one item per
/// date, as do reminders [billsDue] leaves out: an income reminder from
/// tomorrow, a money-out transfer reminder (not a Card bill) as savings.
ForwardSeries buildForwardSeries(
  FinanceProvider finance, {
  required List<RecurringHit> patterns,
  List<RecurringHit> savings = const [],
  required Set<String> hidden,
  required DateTime now,
  required DateTime to,
  double start = 0,
}) {
  DateTime day(DateTime d) => DateTime(d.year, d.month, d.day);
  final today = day(now);
  final end = day(to);
  final from = addCalendarDays(today, -kReminderGraceDays);
  final monthEnd = DateTime(now.year, now.month + 1, 0);
  final byKey = <String, RecurringHit>{
    for (final h in patterns) h.key: h,
    for (final h in savings) h.key: h,
  };
  DateTime step(RecurringHit h, DateTime d) =>
      h.cycle?.nextAfter(d) ??
      DateTime(d.year, d.month, d.day + h.intervalDays);
  final reminderCategory = {
    for (final r in finance.reminders) r.id: r.categoryId,
  };
  String catOf(DueBill b) => b.reminderId != null
      ? reminderCategory[b.reminderId] ?? 'other_expense'
      : byKey[b.patternKey]!.categoryId;

  final items = <ForwardItem>[];
  // A spend pattern's dates after [due], only past this month, where the
  // bills match the monthly budget's.
  void repeatSpend(RecurringHit h, DateTime due) {
    for (var d = step(h, due); !d.isAfter(end); d = step(h, d)) {
      if (!d.isAfter(monthEnd)) continue;
      items.add(
        ForwardItem(
          DueBill(
            due: d,
            label: h.label,
            amount: h.expectedAmount,
            patternKey: h.key,
          ),
          ForwardKind.spend,
          h.categoryId,
        ),
      );
    }
  }

  // The bills the monthly budget counts, then their repeats.
  final listed = <String>{};
  for (final b in billsDue(
    finance,
    patterns: patterns,
    hidden: hidden,
    from: from,
    to: end,
    now: now,
  )) {
    items.add(ForwardItem(b, ForwardKind.spend, catOf(b)));
    final key = b.patternKey;
    if (key == null) continue;
    listed.add(key);
    repeatSpend(byKey[key]!, day(b.due));
  }
  // A pattern billsDue would list but for its current date being paid (by
  // hand, or by an alert waiting for review) still repeats after it.
  for (final h in patterns) {
    if (h.type != TxType.expense ||
        hidden.contains(h.key) ||
        listed.contains(h.key) ||
        isTransferCategory(h.categoryId)) {
      continue;
    }
    final due = day(h.nextDue);
    if (due.isBefore(from) || due.isAfter(end)) continue;
    if (finance.reminders.any(
      (r) =>
          r.expectedAmount != null &&
          !isTransferCategory(r.categoryId) &&
          reminderCoversHit(r, h, now),
    )) {
      continue;
    }
    repeatSpend(h, due);
  }

  // A pattern's first date still owed; null when hidden or stopped (past
  // its date by more than the grace days).
  DateTime? startOf(RecurringHit h) {
    if (hidden.contains(h.key)) return null;
    var d = day(h.nextDue);
    if (hitMarkedPaid(finance, h)) d = step(h, d);
    return d.isBefore(from) ? null : d;
  }

  void addPattern(RecurringHit h, ForwardKind kind) {
    final first = startOf(h);
    if (first == null) return;
    for (var d = first; !d.isAfter(end); d = step(h, d)) {
      items.add(
        ForwardItem(
          DueBill(
            due: d,
            label: h.label,
            amount: h.expectedAmount,
            patternKey: h.key,
          ),
          kind,
          h.categoryId,
        ),
      );
    }
  }

  bool moneyOutTransfer(String categoryId) =>
      isTransferCategory(categoryId) &&
      categoryId != kCardBillCategoryId &&
      categoryById(categoryId, fallbackType: TxType.expense).type ==
          TxType.expense;

  for (final h in savings) {
    // A chit with its own reminder counts once, as the reminder.
    if (finance.reminders.any(
      (r) =>
          r.expectedAmount != null &&
          moneyOutTransfer(r.categoryId) &&
          reminderCoversHit(r, h, now),
    )) {
      continue;
    }
    addPattern(h, ForwardKind.savings);
  }
  for (final h in patterns) {
    if (h.type == TxType.income) addPattern(h, ForwardKind.income);
  }

  // The reminders billsDue leaves out.
  final tomorrow = DateTime(today.year, today.month, today.day + 1);
  for (final r in finance.reminders) {
    final amount = r.expectedAmount;
    if (amount == null) continue;
    final ForwardKind kind;
    final DateTime since;
    if (reminderIsIncome(r)) {
      // A salary the app already spots counts once, as its pattern; a
      // stopped one leaves the reminder to stand in.
      if (patterns.any(
        (h) =>
            h.type == TxType.income &&
            h.categoryId == r.categoryId &&
            startOf(h) != null,
      )) {
        continue;
      }
      kind = ForwardKind.income;
      // Money already in today is in the balance.
      since = tomorrow;
    } else if (moneyOutTransfer(r.categoryId)) {
      kind = ForwardKind.savings;
      since = from;
    } else {
      continue;
    }
    for (final due in reminderDueDatesBetween(r, since, end)) {
      if (reminderOccurrenceDone(r, due)) continue;
      items.add(
        ForwardItem(
          DueBill(due: due, label: r.name, amount: amount, reminderId: r.id),
          kind,
          r.categoryId,
        ),
      );
    }
  }

  // A card EMI bill joins its card's outstanding, and leaves net balance,
  // on its bill date: its part of the purchase, and its interest, fee and
  // GST as the row the app records that day. A known bill from tomorrow
  // on, never a budget's spending. Cards with no known outstanding count
  // in no net balance. Each step is what the card's due (outstanding less
  // the EMI not billed yet it holds out, [FinanceProvider.emiHeldFor])
  // moves by that day, so where the rule holds less than the whole bill
  // the step is what the app's own Due will do.
  final byCard = <String, List<({Account card, EmiPlan plan})>>{};
  for (final e in finance.activeCardEmiPlans) {
    (byCard[e.card.id] ??= []).add(e);
  }
  for (final entries in byCard.values) {
    final card = entries.first.card;
    var owed = finance.accountOutstanding(card)!;
    // Each plan's amount not billed as the bills come; held out by the
    // same rule as Due ([FinanceProvider.emiHeldFor]). The charges rows to
    // come are rows since the source and make no plan's purchase newer.
    final unbilled = {for (final e in entries) e.plan.id: e.plan.unbilled(now)};
    // A plan's purchase dated after today joins the outstanding on its
    // date, and the plan is held from then. The purchase itself is not an
    // item: the series leaves out rows dated after today.
    final countedLate = <String, double>{};
    double dueNow() =>
        owed -
        (finance.emiHeldFor(
              card,
              unbilledOf: (p) => unbilled[p.id] ?? 0,
              owed: owed,
              countedLate: countedLate,
            ) ??
            0);
    final rowsComing = [
      for (final r in finance.emiRowsComing(card))
        if (!day(r.date).isAfter(end)) r,
    ];
    final coming = [
      for (final e in entries)
        for (final bill in e.plan.bills)
          if (bill.date.isAfter(today) && !bill.date.isAfter(end))
            (plan: e.plan, bill: bill),
    ]..sort((a, b) => a.bill.date.compareTo(b.bill.date));
    for (final (:plan, :bill) in coming) {
      for (final r in rowsComing.toList()) {
        if (day(r.date).isAfter(bill.date)) continue;
        owed += r.amount;
        countedLate[r.plan.id] = r.amount;
        rowsComing.remove(r);
      }
      final before = dueNow();
      unbilled[plan.id] = unbilled[plan.id]! - bill.principalPart;
      owed += bill.charges;
      final step = dueNow() - before;
      if (step < 0.005) continue;
      final label = plan.label.trim();
      items.add(
        ForwardItem(
          DueBill(
            due: bill.date,
            label: label.isEmpty
                ? '${card.name} EMI'
                : '$label EMI · ${card.name}',
            amount: step,
            emiPlanId: plan.id,
          ),
          ForwardKind.spend,
          kCardBillCategoryId,
        ),
      );
    }
  }

  final days = <ForwardDay>[];
  var balance = start;
  for (var i = 0; ; i++) {
    final date = DateTime(today.year, today.month, today.day + i);
    if (date.isAfter(end)) break;
    final onDay = [
      for (final it in items)
        if (i == 0
            ? !day(it.bill.due).isAfter(today)
            : day(it.bill.due) == date)
          it,
    ]..sort((a, b) => b.bill.amount.compareTo(a.bill.amount));
    balance += onDay.fold(0.0, (s, it) => s + it.signed);
    days.add(ForwardDay(date: date, items: onDay, balance: balance));
  }
  return ForwardSeries(start, days);
}

/// The Ahead tab's series: [kAheadDays] days from [now], starting at the
/// headline net balance less the spend waiting for review that is dated
/// today or earlier, with the savings subscriptions. [headline] and
/// [waiting] are the two parts of that start. The Ahead view and the
/// Expected balance widgets both read it.
({ForwardSeries series, double headline, double waiting}) aheadSeries(
  FinanceProvider finance, {
  required List<RecurringHit> patterns,
  required Set<String> hidden,
  required DateTime now,
}) {
  final savingsHits = [
    for (final i in cachedSubscriptions(finance, hidden).active)
      if (i.isSavings) i.hit,
  ];
  final headline = finance.hasNetAccounts ? finance.netWorth : finance.balance;
  final tomorrow = DateTime(now.year, now.month, now.day + 1);
  final waiting = finance.pendingTransactions
      .where((t) => pendingIsSpend(finance, t) && t.date.isBefore(tomorrow))
      .fold(0.0, (s, t) => s + t.amount);
  final series = buildForwardSeries(
    finance,
    patterns: patterns,
    savings: savingsHits,
    hidden: hidden,
    now: now,
    to: DateTime(now.year, now.month, now.day + kAheadDays - 1),
    start: headline - waiting,
  );
  return (series: series, headline: headline, waiting: waiting);
}
