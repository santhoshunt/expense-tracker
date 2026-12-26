import '../models/transaction.dart';
import '../planets/planets_data.dart';
import '../providers/finance_provider.dart';
import '../services/safe_to_spend.dart';
import '../utils/dates.dart';
import '../utils/format.dart';
import 'look_colors.dart';
import 'month_player.dart';

/// The banks and cash less the cards, today, by the Overview's rule, as both
/// faces of the month show it. To the paisa: what adding leaves over
/// (-0.0000000000001) is no money, and not below zero.
double balanceShown(FinanceProvider finance) {
  final exact = finance.hasNetAccounts ? finance.netWorth : finance.balance;
  return (exact * 100).round() / 100;
}

/// The day [month] shows, null for all of it, as the map reads the player.
int? dayShown(MonthPlayer? player, DateTime month, DateTime now) {
  final last = MonthPlayer.lastDay(month, now), asked = player?.dayIn(month);
  return (asked ?? last) >= last ? null : asked;
}

/// The world a category has, 0 to 8, in every month and wherever it is drawn.
/// Two that share one still differ in colour.
int worldOf(String categoryId) =>
    const {
      'shopping': 0,
      'food': 1,
      'bills': 2,
      'transport': 3,
      'health': 4,
      'education': 5,
      'entertainment': 6,
      kFeesCategoryId: 7,
    }[categoryId] ??
    // Not hashCode, which another version of Dart may work out differently.
    categoryId.codeUnits.fold(7, (h, c) => (h * 31 + c) & 0xFFFFFF) % 9;

/// What names [b] among this month's bills. It has no id of its own: a
/// reminder can be due twice, so the date is part of it.
String _billId(DueBill b) => [
  b.reminderId ?? '',
  b.cardId ?? '',
  b.emiPlanId ?? '',
  b.patternKey ?? '',
  if (b.reminderId == null &&
      b.cardId == null &&
      b.emiPlanId == null &&
      b.patternKey == null)
    b.label,
  monthKey(b.due),
  b.due.day,
].join('|');

/// Turns the ledger into what the planets show. Kept between builds: a month
/// is worked out once for each state of the ledger and each day, and playing
/// it only picks another day.
class PlanetsLedger {
  Object? _rev;

  /// Today, when the kept months were worked out: they go as far as it.
  DateTime? _today;
  final _months = <DateTime, List<PlanetCategory>>{};
  final _rows = <DateTime, Map<String, List<Tx>>>{};

  /// The month's bills by the id the planets know them by.
  Map<String, DueBill> billsById = const {};

  /// [month] at [day], null for all of it. [budgetOf] is a category's own
  /// monthly limit. [bills] are the ones the map's tile counts; a month that
  /// is not this one shows none.
  PlanetsMonth read(
    FinanceProvider finance,
    DateTime month, {
    required DateTime now,
    int? day,
    List<DueBill> bills = const [],
    double? Function(String categoryId)? budgetOf,
  }) {
    final today = DateTime(now.year, now.month, now.day);
    // Two or three months are looked back and forth between, not all of them.
    if (!identical(_rev, finance.revision) ||
        today != _today ||
        (_months.length > 4 && !_months.containsKey(month))) {
      _rev = finance.revision;
      _today = today;
      _months.clear();
      _rows.clear();
    }
    final thisMonth = month.year == now.year && month.month == now.month;
    final rows = _rows[month] ??= _rowsIn(finance, month);
    final spending = _months[month] ??= _spendingIn(
      finance,
      month,
      MonthPlayer.lastDay(month, now),
    );
    billsById = thisMonth ? _named(bills) : const {};
    return PlanetsMonth(
      key: monthKey(month),
      balance: balanceShown(finance),
      day: day,
      today: thisMonth ? now.day : null,
      categories: [
        for (final c in spending)
          PlanetCategory(
            id: c.id,
            name: c.name,
            color: c.color,
            amount: c.amount,
            byDay: c.byDay,
            world: c.world,
            budget: budgetOf?.call(c.id) ?? 0,
            latest: _latest(finance, rows[c.id] ?? const [], day),
          ),
      ],
      bills: [
        for (final MapEntry(key: id, value: b) in billsById.entries)
          PlanetBill(
            id: id,
            name: b.label,
            daysLeft: calendarDaysBetween(now, b.due),
            // 0 is a reminder that has none.
            amount: b.amount > 0 ? b.amount : null,
          ),
      ],
    );
  }

  static Map<String, DueBill> _named(List<DueBill> bills) {
    final out = <String, DueBill>{};
    for (final b in bills) {
      var id = _billId(b);
      while (out.containsKey(id)) {
        id = '$id+';
      }
      out[id] = b;
    }
    return out;
  }

  /// Every spending category in the app's own order, those with nothing spent
  /// too: its place in the list is its orbit, so the list may not depend on
  /// the month. Then what only rows still name.
  static List<PlanetCategory> _spendingIn(
    FinanceProvider finance,
    DateTime month,
    int last,
  ) {
    final whole = {
      for (final e in finance.expenseByCategory(month)) e.key.id: e,
    };
    final days = [
      for (var d = 1; d <= last; d++)
        {
          for (final e in finance.expenseByCategoryThrough(month, d))
            e.key.id: e.value,
        },
    ];
    final known = [
      for (final c in allCategories)
        if (c.type == TxType.expense && !c.isTransfer) c,
    ];
    final ids = {for (final c in known) c.id};
    final others = [
      for (final e in whole.values)
        if (!ids.contains(e.key.id)) e.key,
    ]..sort((a, b) => a.id.compareTo(b.id));
    return [
      for (final c in known.followedBy(others))
        PlanetCategory(
          id: c.id,
          name: c.label,
          color: blockColor(c.color),
          amount: whole[c.id]?.value ?? 0,
          byDay: [for (final d in days) d[c.id] ?? 0],
          world: worldOf(c.id),
        ),
    ];
  }

  /// The month's rows behind those figures, newest first.
  static Map<String, List<Tx>> _rowsIn(
    FinanceProvider finance,
    DateTime month,
  ) {
    final out = <String, List<Tx>>{};
    for (final t in finance.countedTransactions) {
      final on = t.effectiveDate;
      if (t.type != TxType.expense ||
          isTransferCategory(t.categoryId) ||
          on.year != month.year ||
          on.month != month.month ||
          // Refunded in full: it adds nothing.
          finance.netSpendOf(t) < 0.005) {
        continue;
      }
      (out[t.categoryId] ??= []).add(t);
    }
    for (final rows in out.values) {
      // A row counted in this month can be dated in another.
      rows.sort((a, b) => b.effectiveDate.compareTo(a.effectiveDate));
    }
    return out;
  }

  static List<PlanetPayment> _latest(
    FinanceProvider finance,
    List<Tx> rows,
    int? day,
  ) => [
    for (final t
        in rows.where((t) => day == null || t.effectiveDate.day <= day).take(4))
      PlanetPayment(
        id: t.id,
        name:
            finance.rowTitleFor(t) ??
            'Payment on ${dayMonthFormat.format(t.effectiveDate)}',
        amount: finance.netSpendOf(t),
      ),
  ];
}
