import '../models/emi_plan.dart';
import '../models/reminder.dart';
import '../models/transaction.dart';
import '../providers/finance_provider.dart';
import '../utils/dates.dart';
import 'recurring_detector.dart';
import 'reminder_schedule.dart';
import 'upcoming_items.dart';

/// What the monthly cap still leaves this month once the bills still due
/// are set aside: the Monthly budget card's verdict.
///
///   cap - spent this month - bills due
///
/// Spend is money out without transfers, the figure the budget card uses,
/// plus rows still waiting for review: an imported alert is money already
/// gone, and it may be what marked a bill paid.
class SafeToSpend {
  /// The cap less this month's spend (today's too) and the bills due.
  final double remainingAfterToday;

  final double billsDue;

  /// The bills [billsDue] adds up, for the Due this month sheet.
  final List<DueBill> bills;

  /// Spend this month other than today's (rows dated later in the month
  /// included), and today's.
  final double spentBeforeToday;
  final double spentToday;

  /// The part of that spend on rows still waiting for review, today's
  /// included.
  final double pendingSpent;

  /// The cap it was worked out against.
  final double cap;

  const SafeToSpend({
    required this.remainingAfterToday,
    required this.billsDue,
    required this.bills,
    required this.spentBeforeToday,
    required this.spentToday,
    required this.pendingSpent,
    required this.cap,
  });

  /// This month's spend, waiting rows included, plus the bills due: what
  /// the cap is measured against.
  double get committed => spentBeforeToday + spentToday + billsDue;

  /// Spend and the bills due together pass the cap: nothing is left.
  bool get over => remainingAfterToday < 0;

  /// Spend alone passes the cap.
  bool get overCap => spentBeforeToday + spentToday > cap;
}

/// One unpaid bill: a reminder occurrence or a detected payment's next date.
class DueBill {
  final DateTime due;
  final String label;
  final double amount;

  /// The detected payment's identity ([RecurringHit.key]); null for a
  /// reminder.
  final String? patternKey;

  /// The reminder's id; null for a detected payment.
  final String? reminderId;

  /// A card EMI plan's id: on the Ahead series, an instalment; in the
  /// Monthly budget's bills ([emiChargesDue]), a bill's charges the app
  /// records itself on its date.
  final String? emiPlanId;

  /// The card's account id on a card's own bill, which only the money map
  /// lists here: no budget counts one.
  final String? cardId;

  /// An overdue date of the same detected payment, still owed before this
  /// one: a paid mark covers every date up to its own.
  final DateTime? owedBefore;

  const DueBill({
    required this.due,
    required this.label,
    required this.amount,
    this.patternKey,
    this.reminderId,
    this.emiPlanId,
    this.cardId,
    this.owedBefore,
  });
}

/// Unpaid bills due from [from] through [to] (calendar dates), soonest
/// first: each reminder occurrence not yet paid, and each date still owed
/// ([owedHits]) of the detected payments in [patterns]
/// ([detectRecurringPatterns]) that are not hidden, not ended and not
/// already a reminder. One due in [now]'s month has no second date in it: a
/// payment on the 1st, 30 days on, would come twice. Neither counts when an
/// alert still waiting for review paid it, since that alert already counts
/// as spend. Card
/// bills are left out (the card's spending is counted as it happens) and
/// so are transfers (the budget cap does not cover them).
List<DueBill> billsDue(
  FinanceProvider finance, {
  required List<RecurringHit> patterns,
  required Set<String> hidden,
  required DateTime from,
  required DateTime to,
  required DateTime now,
}) {
  final start = DateTime(from.year, from.month, from.day);
  final end = DateTime(to.year, to.month, to.day);
  final out = <DueBill>[];
  // A reminder's payment waiting for review already counts as spend, but
  // marks nothing paid until confirmed: each such row (up to today) takes
  // the first occurrence it could pay, on the rules a confirmed row pays by.
  final tomorrow = DateTime(now.year, now.month, now.day + 1);
  final pendingPaid = [
    for (final t in finance.pendingTransactions)
      if (pendingIsSpend(finance, t) && t.date.isBefore(tomorrow)) t,
  ];
  bool paidByPending(Reminder r, DateTime due) {
    if (r.autoAdd) return false;
    for (var i = 0; i < pendingPaid.length; i++) {
      final t = pendingPaid[i];
      final day = DateTime(t.date.year, t.date.month, t.date.day);
      if ((t.amount - r.expectedAmount!).abs() >= 1 ||
          (t.source == TxSource.manual && t.categoryId != r.categoryId) ||
          due.isBefore(addCalendarDays(day, -kReminderGraceDays)) ||
          due.isAfter(addCalendarDays(day, kReminderEarlyPayDays))) {
        continue;
      }
      pendingPaid.removeAt(i);
      return true;
    }
    return false;
  }

  for (final r in finance.reminders) {
    final amount = r.expectedAmount;
    if (amount == null ||
        isTransferCategory(r.categoryId) ||
        reminderIsIncome(r)) {
      continue;
    }
    for (final due in reminderDueDatesBetween(r, start, end)) {
      if (!reminderOccurrenceDone(r, due) && !paidByPending(r, due)) {
        out.add(
          DueBill(due: due, label: r.name, amount: amount, reminderId: r.id),
        );
      }
    }
  }
  // An alert waiting for review already counts as spend; the detected
  // payment it made is not due any more.
  final pendingKeys = <String, DateTime>{};
  for (final t in finance.pendingTransactions) {
    if (t.suspectedSpam) continue;
    final key = recurringKeyOf(t);
    if (key == null) continue;
    final seen = pendingKeys[key];
    if (seen == null || t.date.isAfter(seen)) pendingKeys[key] = t.date;
  }
  final today = DateTime(now.year, now.month, now.day);
  final monthEnd = DateTime(now.year, now.month + 1, 0);
  for (final h in owedHits(finance, patterns, now)) {
    if (h.type != TxType.expense || hidden.contains(h.key)) continue;
    if (isTransferCategory(h.categoryId)) continue;
    final first = DateTime(h.nextDue.year, h.nextDue.month, h.nextDue.day);
    if (first.isBefore(addCalendarDays(today, -kReminderGraceDays))) continue;
    // Listed once, as its reminder, when that reminder is listed above.
    if (finance.reminders.any(
      (r) =>
          r.expectedAmount != null &&
          !isTransferCategory(r.categoryId) &&
          reminderCoversHit(r, h, now),
    )) {
      continue;
    }
    final pending = pendingKeys[h.key];
    final paid =
        pending != null &&
        pending.isAfter(h.lastDate) &&
        // It may be for a date already marked paid, and not for this one.
        (first == h.firstDue ||
            !first.isAfter(addCalendarDays(pending, kReminderEarlyPayDays)));
    final month = DateTime(now.year, now.month);
    final once = !first.isBefore(month) || paid && !pending.isBefore(month);
    for (final d in owedDates(finance, h, end)) {
      if (d.isBefore(start) || d == first && paid) continue;
      if (d != first && once && !d.isAfter(monthEnd)) continue;
      out.add(
        DueBill(
          due: d,
          label: h.label,
          amount: h.expectedAmount,
          patternKey: h.key,
          owedBefore: d != first && !paid && first.isBefore(today)
              ? first
              : null,
        ),
      );
    }
  }
  out.sort((a, b) => a.due.compareTo(b.due));
  return out;
}

/// The Spending heatmap's dots: [now]'s month's unpaid bills from today to
/// the month's end ([billsDue]), plus reminders with no amount. The
/// Dashboard's heatmap and the home screen widget both mark these.
List<DueBill> heatmapBillsDue(
  FinanceProvider finance, {
  required List<RecurringHit> patterns,
  required Set<String> hidden,
  required DateTime now,
}) {
  final monthEnd = DateTime(now.year, now.month + 1, 0);
  final bills = billsDue(
    finance,
    patterns: patterns,
    hidden: hidden,
    from: now,
    to: monthEnd,
    now: now,
  );
  // billsDue leaves out reminders with no amount (nothing to set aside),
  // but their day still wants its dot: such as a one-time reminder saved
  // from a heatmap day with the amount left blank. Amount 0 marks them;
  // the day sheet lists them without one.
  final amountless = [
    for (final r in finance.reminders)
      if (r.expectedAmount == null &&
          !isTransferCategory(r.categoryId) &&
          !reminderIsIncome(r))
        for (final due in reminderDueDatesBetween(r, now, monthEnd))
          if (!reminderOccurrenceDone(r, due))
            DueBill(due: due, label: r.name, amount: 0, reminderId: r.id),
  ];
  if (amountless.isEmpty) return bills;
  return [...bills, ...amountless]..sort((a, b) => a.due.compareTo(b.due));
}

/// The charges of card EMI bills dated in [now]'s month that the charges
/// run has still to record ([FinanceProvider.postDueEmiCharges]): on an
/// open credit card, a bill [EmiPlan.billsToCharge] names by the month's
/// end, with charges of a paisa or more. A bill dated today or earlier
/// stays until the run records it, however long that waits (a load
/// warning holds the run back). The amount is the charges alone, rounded
/// as the run rounds: the purchase already counted as spending. Once the
/// run records the row, which then counts as spent, the plan's handled
/// date leaves the bill out of this list. Soonest first. The Ahead series
/// never reads these: it steps by the whole bill on its own.
List<DueBill> emiChargesDue(FinanceProvider finance, {required DateTime now}) {
  final monthEnd = DateTime(
    now.year,
    now.month,
    daysInMonth(now.year, now.month),
  );
  final out = <DueBill>[];
  for (final card in finance.accounts) {
    // A closed card's bills wait until it is reopened: none is due now.
    if (!card.isCard || card.isClosed) continue;
    for (final plan in card.emiPlans) {
      for (final bill in plan.billsToCharge(monthEnd)) {
        // A bill missed in an earlier month counts in that month's spend.
        if (bill.date.year != now.year || bill.date.month != now.month) {
          continue;
        }
        final amount = (bill.charges * 100).round() / 100;
        if (amount < 0.01) continue;
        out.add(
          DueBill(
            due: bill.date,
            label: emiChargesPayee(plan),
            amount: amount,
            emiPlanId: plan.id,
          ),
        );
      }
    }
  }
  out.sort((a, b) => a.due.compareTo(b.due));
  return out;
}

/// Whether a row waiting for review counts as money already spent: an
/// expense, not suspected spam, not a transfer, and counted in totals.
bool pendingIsSpend(FinanceProvider finance, Tx t) =>
    t.type == TxType.expense &&
    !t.suspectedSpam &&
    !isTransferCategory(t.categoryId) &&
    finance.countsInTotals(t);

/// The rows waiting for review that count as spend in [month] (by
/// effective date).
Iterable<Tx> _pendingSpendRows(FinanceProvider finance, DateTime month) =>
    finance.pendingTransactions.where((t) {
      final d = t.effectiveDate;
      return d.year == month.year &&
          d.month == month.month &&
          pendingIsSpend(finance, t);
    });

/// Spend on rows still waiting for review whose effective date is in
/// [month].
double pendingSpendIn(FinanceProvider finance, DateTime month) =>
    _pendingSpendRows(finance, month).fold(0.0, (s, t) => s + t.spendAmount);

/// How many rows [pendingSpendIn] adds up: those with an amount to add (a
/// split the user paid none of adds nothing, so it is not counted).
int pendingSpendCountIn(FinanceProvider finance, DateTime month) =>
    _pendingSpendRows(finance, month).where((t) => t.spendAmount > 0).length;

/// Null without a cap ([cap] <= 0).
///
/// Bills are [billsDue] from a week ago (the overdue grace, into last month
/// too: their payment lands in this month's spend) to the month's end.
SafeToSpend? computeSafeToSpend(
  FinanceProvider finance, {
  required double cap,
  required List<RecurringHit> patterns,
  required Set<String> hidden,
  required DateTime now,
}) {
  if (cap <= 0) return null;
  final today = DateTime(now.year, now.month, now.day);
  final month = DateTime(now.year, now.month);
  final last = daysInMonth(now.year, now.month);
  final dueList = billsDue(
    finance,
    patterns: patterns,
    hidden: hidden,
    from: addCalendarDays(today, -7),
    to: DateTime(now.year, now.month, last),
    now: now,
  );
  // Each after the bills due on or before its date, so their order stays.
  for (final e in emiChargesDue(finance, now: now)) {
    final at = dueList.lastIndexWhere((b) => !b.due.isAfter(e.due));
    dueList.insert(at + 1, e);
  }
  final bills = dueList.fold(0.0, (s, b) => s + b.amount);
  var pendingMonth = 0.0;
  var pendingToday = 0.0;
  for (final t in finance.pendingTransactions) {
    final d = t.effectiveDate;
    if (!pendingIsSpend(finance, t) ||
        d.year != now.year ||
        d.month != now.month) {
      continue;
    }
    pendingMonth += t.spendAmount;
    if (d.day == now.day) pendingToday += t.spendAmount;
  }
  final todaySpent = finance.spendOnDay(now).spent + pendingToday;
  final monthSpent = finance.expenseInMonth(month) + pendingMonth;
  return SafeToSpend(
    remainingAfterToday: cap - monthSpent - bills,
    billsDue: bills,
    bills: dueList,
    spentBeforeToday: monthSpent - todaySpent,
    spentToday: todaySpent,
    pendingSpent: pendingMonth,
    cap: cap,
  );
}
