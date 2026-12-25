import '../models/transaction.dart';
import '../providers/finance_provider.dart';
import '../screens/dashboard_screen.dart' show budgetVerdict;
import '../services/recurring_detector.dart';
import '../services/reminder_schedule.dart';
import '../services/safe_to_spend.dart';
import '../services/upcoming_items.dart';
import '../utils/dates.dart';
import '../utils/format.dart';

/// The regular payments the app has spotted, as the monthly budget reads
/// them.
List<RecurringHit> regularPayments(FinanceProvider finance, DateTime now) =>
    detectRecurringPatterns(
      finance.countedTransactions,
      now: now,
      alias: finance.merchantAlias,
      pinned: finance.subscriptionPins,
    );

/// What the monthly budget leaves once its bills are paid, the budget card's
/// own answer; null when it says no more than what is left now. "Budget
/// bills": Bills also lists the cards' own, which no budget counts.
String? afterBills(SafeToSpend s) => s.billsDue > 0
    ? '${fmtMoneyWhole(s.remainingAfterToday.abs())} '
          '${s.over ? 'over' : 'left'} once budget bills are paid'
    : s.pendingSpent > 0
    ? '${budgetVerdict(s)}, counting payments to review'
    : null;

List<String> _words(String name) => [
  for (final w in name.toLowerCase().split(
    RegExp(r'[^\p{L}\p{M}\p{N}]+', unicode: true),
  ))
    if (w.isNotEmpty) w,
];

/// Whether [name] is about a card but not about which: "Pay card bill".
bool _generalCardName(String name) {
  const general = {
    'pay', 'paid', 'payment', 'payments', 'card', 'cards', 'credit', 'cc', //
    'bill', 'bills', 'due', 'dues', 'monthly', 'my', 'the', 'of', 'for',
  };
  final words = _words(name);
  return words.isNotEmpty && words.every(general.contains);
}

/// Every bill still due this month: the budget's [counted] bills and those
/// it leaves out: the cards' own, reminders with no amount and reminders to
/// move money. Soonest first, so an overdue one leads. The map's tile counts
/// these and Bills lists them; for what comes after, Bills asks again up to
/// [till].
List<DueBill> everyBillThisMonth(
  FinanceProvider finance,
  List<DueBill> counted,
  DateTime now, {
  DateTime? till,
}) {
  final end = till ?? DateTime(now.year, now.month + 1, 0);
  final cards = [
    for (final u in buildUpcomingItems(
      finance,
      hits: const [],
      hidden: const {},
      now: now,
    ))
      // Muted: paid, or not billed yet.
      if (u.card != null && !u.muted && !u.due.isAfter(end))
        DueBill(
          due: u.due,
          label: u.label,
          amount: u.amount!,
          cardId: u.card!.id,
        ),
  ];
  // A reminder about a card listed here, or whose bill is paid, is that
  // bill again when due within 3 days of it. It says which card by name
  // ("Quill card", not "Quill home loan"), or filed under Card bill, by
  // nothing but general words. Any other name may be a card the app does
  // not know: that one stays, since a bill shown twice beats one missed.
  // One reminder for each bill.
  final reminders = {for (final r in finance.reminders) r.id: r};
  final open = [
    for (final a in finance.openAccounts)
      if (a.isCard) a,
  ];
  String padded(String name) => ' ${_words(name).join(' ')} ';
  final taken = <String>{};
  // Reminders whose card has an overdue bill listed: the card's next bill
  // comes after it, so a later date of theirs is not due yet.
  final overdue = <String>{};
  bool cardsOwn(DueBill b) {
    final r = reminders[b.reminderId];
    if (r == null) return false;
    if (overdue.contains(r.id)) return true;
    final name = padded(r.name);
    var named = [
      for (final a in open)
        if (_words(a.name).isNotEmpty &&
            name.contains(padded(a.name)) &&
            // One called just "Credit card" is in every card's name.
            (!_generalCardName(a.name) || _generalCardName(r.name)))
          a,
    ];
    // "Quill card 2" is not Quill card.
    named = [
      for (final a in named)
        if (!named.any(
          (o) =>
              padded(o.name).length > padded(a.name).length &&
              padded(o.name).contains(padded(a.name)),
        ))
          a,
    ];
    final filed = r.categoryId == kCardBillCategoryId;
    if (named.isEmpty
        ? !filed || !_generalCardName(r.name)
        : !filed && !name.contains(' card ')) {
      return false;
    }
    if (named.any((a) => a.dueDay == null)) return false;
    for (final a in named.isEmpty ? open : named) {
      if (a.dueDay == null) continue;
      final due = nextMonthlyOccurrence(a.dueDay!, addCalendarDays(b.due, -3));
      if (calendarDaysBetween(b.due, due) > 3) continue;
      final listed = cards.any((c) => c.cardId == a.id && c.due == due);
      if (!listed && (a.billPaidMonth ?? '').compareTo(monthKey(due)) < 0) {
        continue;
      }
      if (!taken.add('${a.id} $due')) continue;
      if (listed && calendarDaysBetween(due, now) > 0) overdue.add(r.id);
      return true;
    }
    return false;
  }

  return [
    ...cards,
    for (final b in [
      ...counted,
      for (final r in finance.reminders)
        if ((r.expectedAmount == null || isTransferCategory(r.categoryId)) &&
            categoryById(r.categoryId, fallbackType: TxType.expense).type ==
                TxType.expense)
          for (final due in reminderDueDatesBetween(
            r,
            addCalendarDays(now, -kReminderGraceDays),
            end,
          ))
            if (!reminderOccurrenceDone(r, due))
              DueBill(
                due: due,
                label: r.name,
                amount: r.expectedAmount ?? 0,
                reminderId: r.id,
              ),
    ])
      if (!cardsOwn(b)) b,
  ]..sort((a, b) => a.due.compareTo(b.due));
}
