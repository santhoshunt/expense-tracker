import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:expense_tracker/models/account.dart';
import 'package:expense_tracker/models/emi_plan.dart';
import 'package:expense_tracker/models/reminder.dart';
import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/providers/settings_provider.dart';
import 'package:expense_tracker/screens/dashboard_screen.dart';
import 'package:expense_tracker/services/forward_series.dart';
import 'package:expense_tracker/services/safe_to_spend.dart';
import 'package:expense_tracker/utils/format.dart';

/// v2.3.9: a coming card EMI bill's charges count in the Monthly budget's
/// Due this month until the app records them on the bill date. Names and
/// amounts are invented.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  var clock = DateTime(2026, 12, 10, 12);

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    setCustomCategories(const []);
    setBuiltinOverrides(const {});
    clock = DateTime(2026, 12, 10, 12);
    FinanceProvider.figuresClock = () => clock;
  });
  tearDown(() => FinanceProvider.figuresClock = DateTime.now);

  /// ₹90,000 over 12 months at 15%, ₹199 fee, 18% GST: the first bill's
  /// charges are ₹1,562.32.
  EmiPlan plan({
    String id = 'p1',
    String label = 'Test phone',
    DateTime? firstBill,
    DateTime? setupDay,
    DateTime? chargedThrough,
    double ratePct = 15,
    double fee = 199,
    int months = 12,
  }) => EmiPlan(
    id: id,
    label: label,
    principal: 90000,
    months: months,
    ratePct: ratePct,
    fee: fee,
    firstBill: firstBill ?? DateTime(2026, 12, 20),
    chargedThrough: chargedThrough,
    setupDay: setupDay ?? DateTime(2026, 11, 20),
  );

  Account card(
    List<EmiPlan> plans, {
    String id = 'card1',
    DateTime? closedAt,
    bool known = true,
  }) => Account(
    id: id,
    name: 'Test card',
    type: AccountType.creditCard,
    keys: const {},
    creditLimit: 200000,
    manualBalance: known ? 90000 : null,
    manualBalanceAt: known ? DateTime(2026, 11, 30) : null,
    closedAt: closedAt,
    emiPlans: plans,
  );

  Future<FinanceProvider> seeded(List<Account> accounts) async {
    SharedPreferences.setMockInitialValues({
      'accounts_v1': jsonEncode([for (final a in accounts) a.toJson()]),
    });
    final p = FinanceProvider();
    await p.load();
    return p;
  }

  SafeToSpend safe(FinanceProvider p, DateTime now) => computeSafeToSpend(
    p,
    cap: 50000,
    patterns: const [],
    hidden: const {},
    now: now,
  )!;

  test(
    'a coming bill is due for its charges only, under the plan label',
    () async {
      final p = await seeded([
        card([plan()]),
      ]);
      final due = emiChargesDue(p, now: clock);
      expect(due, hasLength(1));
      final b = due.single;
      expect(b.label, 'Test phone EMI charges');
      expect(b.due, DateTime(2026, 12, 20));
      expect(b.amount, 1562.32);
      expect(b.emiPlanId, 'p1');
      expect(b.reminderId, isNull);
      expect(b.patternKey, isNull);

      final s = safe(p, clock);
      expect(s.bills.single.emiPlanId, 'p1');
      expect(s.billsDue, closeTo(1562.32, 0.001));
      expect(s.committed, closeTo(1562.32, 0.001));
      expect(s.remainingAfterToday, closeTo(50000 - 1562.32, 0.001));
    },
  );

  test('it joins the reminders in date order', () async {
    final p = await seeded([
      card([plan()]),
    ]);
    for (final (id, day) in [('early', 15), ('late', 28)]) {
      await p.restoreReminder(
        Reminder(
          id: id,
          name: 'Test $id bill',
          dayOfMonth: day,
          categoryId: 'other_expense',
          expectedAmount: 500,
          lastPaidMonth: '2026-11',
        ),
      );
    }
    final s = safe(p, clock);
    expect(s.bills.map((b) => b.label), [
      'Test early bill',
      'Test phone EMI charges',
      'Test late bill',
    ]);
    expect(s.billsDue, closeTo(1000 + 1562.32, 0.001));
  });

  test('a bill dated today stays due until the run records it', () async {
    final p = await seeded([
      card([plan()]),
    ]);
    clock = DateTime(2026, 12, 19, 21);
    final dayBefore = safe(p, clock).committed;
    clock = DateTime(2026, 12, 20, 8);
    // The bill day, before the run.
    expect(emiChargesDue(p, now: clock).single.amount, 1562.32);
    expect(safe(p, clock).committed, closeTo(dayBefore, 0.001));
    await p.postDueEmiCharges(clock);
    expect(emiChargesDue(p, now: clock), isEmpty);
    expect(safe(p, clock).committed, closeTo(dayBefore, 0.001));
    // Days later, nothing comes back.
    clock = DateTime(2026, 12, 28, 8);
    expect(emiChargesDue(p, now: clock), isEmpty);
  });

  test('while a load warning holds the run back, the bill stays due', () async {
    SharedPreferences.setMockInitialValues({
      'accounts_v1': jsonEncode([
        card([plan()]).toJson(),
      ]),
      // A rules blob that does not read: a load warning.
      'classifier_rules_v1': '{not json',
    });
    final p = FinanceProvider();
    await p.load();
    expect(p.loadWarnings, isNotEmpty);
    clock = DateTime(2026, 12, 23, 8);
    expect(emiChargesDue(p, now: clock).single.due, DateTime(2026, 12, 20));
    expect(safe(p, clock).billsDue, closeTo(1562.32, 0.001));
  });

  test('a bill missed in an earlier month is not this month\'s', () async {
    final p = await seeded([
      card([plan(firstBill: DateTime(2026, 11, 25))]),
    ]);
    // 25 Nov was never recorded; only 25 Dec is this month's.
    expect(emiChargesDue(p, now: clock).map((b) => b.due), [
      DateTime(2026, 12, 25),
    ]);
  });

  test(
    'the day before and the bill day after the run commit the same',
    () async {
      final p = await seeded([
        card([plan()]),
      ]);
      clock = DateTime(2026, 12, 19, 21);
      final before = safe(p, clock);
      expect(before.billsDue, closeTo(1562.32, 0.001));

      clock = DateTime(2026, 12, 20, 9);
      final added = await p.postDueEmiCharges(clock);
      expect(added, hasLength(1));
      final after = safe(p, clock);
      expect(after.bills, isEmpty);
      expect(after.committed, closeTo(before.committed, 0.001));
      expect(
        after.remainingAfterToday,
        closeTo(before.remainingAfterToday, 1e-6),
      );
    },
  );

  test('only bills the run will record: not before the setup day, not in '
      'a month already dealt with, not with no charges', () async {
    final p = await seeded([
      card([
        plan(id: 'late', setupDay: DateTime(2026, 12, 25)),
        plan(
          id: 'done',
          firstBill: DateTime(2026, 12, 20),
          chargedThrough: DateTime(2026, 12, 2),
        ),
        plan(id: 'free', ratePct: 0, fee: 0),
      ]),
    ]);
    expect(emiChargesDue(p, now: clock), isEmpty);
  });

  test('a bill after the month end waits for its month', () async {
    final p = await seeded([
      card([plan(firstBill: DateTime(2027, 1, 3))]),
    ]);
    expect(emiChargesDue(p, now: clock), isEmpty);
    clock = DateTime(2027, 1, 1, 10);
    expect(emiChargesDue(p, now: clock).single.due, DateTime(2027, 1, 3));
  });

  test('a closed card and a finished plan add nothing; a card with no '
      'known outstanding does, since the run records its rows', () async {
    final p = await seeded([
      card(
        [plan(id: 'shut')],
        id: 'closed',
        closedAt: DateTime(2026, 12, 1),
      ),
      card([
        plan(
          id: 'old',
          months: 2,
          firstBill: DateTime(2026, 9, 20),
          setupDay: DateTime(2026, 9, 1),
        ),
      ], id: 'finished'),
      card([plan(id: 'unknown')], id: 'unknown', known: false),
    ]);
    final due = emiChargesDue(p, now: clock);
    expect(due.map((b) => b.emiPlanId), ['unknown']);
    // The Ahead tab leaves that card out: nothing for it to step twice.
    expect(p.activeCardEmiPlans, isEmpty);
  });

  test('no EMI plan: the bills due are exactly the reminders', () async {
    final p = await seeded([card(const [])]);
    await p.restoreReminder(
      const Reminder(
        id: 'r1',
        name: 'Test fibre',
        dayOfMonth: 28,
        categoryId: 'other_expense',
        expectedAmount: 700,
        lastPaidMonth: '2026-11',
      ),
    );
    expect(emiChargesDue(p, now: clock), isEmpty);
    final s = safe(p, clock);
    final plain = billsDue(
      p,
      patterns: const [],
      hidden: const {},
      from: DateTime(2026, 12, 3),
      to: DateTime(2026, 12, 31),
      now: clock,
    );
    expect(s.bills.map((b) => (b.label, b.amount, b.due)), [
      for (final b in plain) (b.label, b.amount, b.due),
    ]);
    expect(s.billsDue, 700);
  });

  test('the Ahead series is the same with or without the budget figures, '
      'and steps by the whole bill once', () async {
    final p = await seeded([
      card([plan()]),
    ]);
    ForwardSeries series() => buildForwardSeries(
      p,
      patterns: const [],
      hidden: const {},
      now: clock,
      to: DateTime(2026, 12, 31),
      start: p.netWorth,
    );
    final first = series();
    safe(p, clock);
    final second = series();
    expect(
      [for (final d in second.days) d.balance],
      [for (final d in first.days) d.balance],
    );
    final emiItems = [
      for (final d in second.days)
        for (final it in d.items)
          if (it.bill.emiPlanId != null) it,
    ];
    expect(emiItems, hasLength(1));
    expect(emiItems.single.bill.label, isNot(contains('charges')));
    // More than the charges: the step is the bill's due, purchase part
    // included.
    expect(emiItems.single.bill.amount, greaterThan(1562.32));
  });

  group('the Due this month sheet', () {
    final now = DateTime.now();
    // Today: due until the run records it, which this screen never runs.
    final today = DateTime(now.year, now.month, now.day);

    testWidgets('shows the charges with their date and no Paid button', (
      tester,
    ) async {
      FinanceProvider.figuresClock = DateTime.now;
      SharedPreferences.setMockInitialValues({
        'accounts_v1': jsonEncode([
          card([plan(firstBill: today, setupDay: today)]).toJson(),
        ]),
      });
      final p = FinanceProvider();
      await p.load();
      final s = SettingsProvider();
      await s.load();
      await s.setMonthlyBudget(50000);
      tester.view.physicalSize = const Size(412, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider.value(value: p),
            ChangeNotifierProvider.value(value: s),
          ],
          child: const MaterialApp(home: Scaffold(body: DashboardScreen())),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Due this month (1)'), findsOneWidget);
      await tester.tap(find.text('Due this month (1)'));
      await tester.pumpAndSettle();
      expect(find.text('Test phone EMI charges'), findsOneWidget);
      // joinFacts keeps each fact whole with no-break spaces.
      expect(
        find.text(joinFacts(['Due ${fmtDateCompact(today)}', 'card EMI'])),
        findsOneWidget,
      );
      expect(find.text('Added for you on the day'), findsOneWidget);
      expect(find.text('Paid'), findsNothing);
      expect(
        find.textContaining('Reminders, regular payments and card EMI charges'),
        findsOneWidget,
      );
    });
  });
}
