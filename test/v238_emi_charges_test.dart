import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:expense_tracker/models/account.dart';
import 'package:expense_tracker/models/card_rewards.dart';
import 'package:expense_tracker/models/emi_plan.dart';
import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/providers/settings_provider.dart';
import 'package:expense_tracker/screens/home_screen.dart' show postDueEntries;
import 'package:expense_tracker/services/backup_service.dart';
import 'package:expense_tracker/services/forward_series.dart';
import 'package:expense_tracker/services/recurring_detector.dart';
import 'package:expense_tracker/services/upcoming_monitor.dart';
import 'package:expense_tracker/utils/format.dart';

import 'upcoming_monitor_test.dart' show FakeNotifications;

/// Card EMI charges (v2.3.8): each bill's interest, fee and GST recorded as
/// one spending row on its bill date, one per calendar month, from the
/// setup day on. Names and amounts are invented.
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

  /// The worked example: ₹90,000 over 12 months at 15%, ₹199 fee, 18% GST,
  /// first bill 3 Dec 2026, set up on 20 Nov unless [setupDay] says.
  EmiPlan plan({
    String id = 'p1',
    DateTime? chargedThrough,
    DateTime? firstBill,
    DateTime? setupDay,
    int months = 12,
  }) => EmiPlan(
    id: id,
    label: 'Test phone',
    principal: 90000,
    months: months,
    ratePct: 15,
    fee: 199,
    firstBill: firstBill ?? DateTime(2026, 12, 3),
    chargedThrough: chargedThrough,
    setupDay: setupDay ?? DateTime(2026, 11, 20),
  );

  /// [p] with its first bill moved to [firstBill], as the editor saves an
  /// edit: the charged date and setup day kept.
  EmiPlan moved(EmiPlan p, DateTime firstBill) => EmiPlan(
    id: p.id,
    label: p.label,
    principal: p.principal,
    months: p.months,
    ratePct: p.ratePct,
    fee: p.fee,
    firstBill: firstBill,
    chargedThrough: p.chargedThrough,
    setupDay: p.setupDay,
  );

  Account cardWith(
    List<EmiPlan> plans, {
    String id = 'card1',
    Set<String> keys = const {},
    DateTime? closedAt,
    DateTime? stamped,
    double owed = 90000,
    CardRewards? rewards,
  }) => Account(
    id: id,
    name: 'Test card',
    type: AccountType.creditCard,
    keys: keys,
    creditLimit: 200000,
    manualBalance: owed,
    manualBalanceAt: stamped ?? DateTime(2026, 11, 30),
    closedAt: closedAt,
    rewards: rewards,
    emiPlans: plans,
  );

  Future<FinanceProvider> seeded({
    List<EmiPlan>? plans,
    DateTime? closedAt,
    DateTime? stamped,
    double owed = 90000,
    CardRewards? rewards,
  }) async {
    final at = stamped ?? DateTime(2026, 11, 30);
    SharedPreferences.setMockInitialValues({
      'accounts_v1': jsonEncode([
        Account(
          id: 'bank1',
          name: 'Test bank',
          type: AccountType.bank,
          keys: const {},
          manualBalance: 125000,
          manualBalanceAt: at,
        ).toJson(),
        cardWith(
          plans ?? [plan()],
          closedAt: closedAt,
          stamped: at,
          owed: owed,
          rewards: rewards,
        ).toJson(),
      ]),
    });
    final p = FinanceProvider();
    await p.load();
    return p;
  }

  List<Tx> charges(FinanceProvider p) => [
    for (final t in p.transactions)
      if (t.emiPlanId != null) t,
  ]..sort((a, b) => a.date.compareTo(b.date));

  EmiPlan stored(FinanceProvider p, [String id = 'p1']) =>
      p.emiPlanById(id)!.plan;

  Future<void> replace(FinanceProvider p, EmiPlan plan) =>
      p.saveEmiPlan('card1', plan);

  /// Steps the clock to each day the Ahead series moves, runs the charges
  /// there, and checks net balance lands where the series said.
  Future<void> aheadMatchesNetBalance(FinanceProvider p, DateTime to) async {
    final s = buildForwardSeries(
      p,
      patterns: const [],
      hidden: const {},
      now: clock,
      to: to,
      start: p.netWorth,
    );
    var moved = 0;
    for (final d in s.days.skip(1)) {
      if (d.items.isEmpty) continue;
      clock = DateTime(d.date.year, d.date.month, d.date.day, 9);
      await p.postDueEmiCharges(clock);
      expect(p.netWorth, closeTo(d.balance, 0.01), reason: '${d.date}');
      moved++;
    }
    expect(moved, greaterThan(0));
  }

  test('a bill billed by today gets one row, however often it runs', () async {
    final p = await seeded();
    final ids = await p.postDueEmiCharges(clock);
    expect(ids, hasLength(1));
    final row = charges(p).single;
    expect(row.type, TxType.expense);
    expect(row.amount, closeTo(1562.32, 0.01));
    expect(row.date, DateTime(2026, 12, 3));
    expect(row.payee, 'Test phone EMI charges');
    expect(row.note, 'Interest ₹1,125.00 · GST ₹238.32 · fee ₹199.00');
    expect(row.categoryId, kEmiChargesCategoryId);
    expect(row.emiPlanId, 'p1');
    expect(row.pending, isFalse);
    expect(p.accountForKey(row.acctKey)!.id, 'card1');
    expect(stored(p).chargedThrough, DateTime(2026, 12, 3));

    expect(await p.postDueEmiCharges(clock), isEmpty);
    expect(await p.postDueEmiCharges(clock), isEmpty);
    expect(charges(p), hasLength(1));
  });

  test('none for bills before the setup day', () async {
    final p = await seeded(plans: [plan(setupDay: DateTime(2026, 12, 10))]);
    expect(await p.postDueEmiCharges(clock), isEmpty);
    expect(stored(p).chargedThrough, isNull);
    clock = DateTime(2027, 1, 3, 8);
    expect(await p.postDueEmiCharges(clock), hasLength(1));
    expect(charges(p).single.date, DateTime(2027, 1, 3));
    // Bill 2 carries no fee.
    expect(charges(p).single.amount, closeTo(1224.27, 0.02));
    expect(charges(p).single.note, isNot(contains('fee')));
  });

  group('a corrected first bill date', () {
    test('a wrong earlier date, corrected, never skips a bill', () async {
      // Set up on 10 Dec with a wrong first bill of 3 Nov.
      final p = await seeded(
        plans: [
          plan(
            firstBill: DateTime(2026, 11, 3),
            setupDay: DateTime(2026, 12, 10),
          ),
        ],
      );
      expect(await p.postDueEmiCharges(clock), isEmpty);
      await replace(p, moved(stored(p), DateTime(2026, 12, 3)));
      clock = DateTime(2027, 1, 3, 8);
      expect(await p.postDueEmiCharges(clock), hasLength(1));
      expect(charges(p).single.date, DateTime(2027, 1, 3));
    });

    test('moved a month earlier, no second row for a month done', () async {
      // Set up 1 Dec; 3 Dec recorded; then corrected to 3 Nov.
      clock = DateTime(2026, 12, 3, 9);
      final p = await seeded(plans: [plan(setupDay: DateTime(2026, 12, 1))]);
      expect(await p.postDueEmiCharges(clock), hasLength(1));
      clock = DateTime(2026, 12, 10, 12);
      await replace(p, moved(stored(p), DateTime(2026, 11, 3)));
      expect(await p.postDueEmiCharges(clock), isEmpty);
      expect(charges(p), hasLength(1));
    });

    test('moved a month later, the next month still gets its row', () async {
      // 3 Dec and 3 Jan recorded; then corrected to 3 Jan.
      clock = DateTime(2027, 1, 3, 9);
      final p = await seeded();
      expect(await p.postDueEmiCharges(clock), hasLength(2));
      await replace(p, moved(stored(p), DateTime(2027, 1, 3)));
      clock = DateTime(2027, 2, 3, 9);
      expect(await p.postDueEmiCharges(clock), hasLength(1));
      expect(charges(p).last.date, DateTime(2027, 2, 3));
    });

    test('moved from the 30th to the 1st, no second row two days on', () async {
      // Rows for 30 Nov and 30 Dec; then the bills move to the 1st.
      clock = DateTime(2026, 12, 30, 9);
      final p = await seeded(plans: [plan(firstBill: DateTime(2026, 11, 30))]);
      expect(await p.postDueEmiCharges(clock), hasLength(2));
      await replace(p, moved(stored(p), DateTime(2026, 12, 1)));
      // 1 Jan is two days after 30 Dec: the same bill, moved.
      clock = DateTime(2027, 1, 1, 9);
      expect(await p.postDueEmiCharges(clock), isEmpty);
      // 1 Feb is the next one.
      clock = DateTime(2027, 2, 1, 9);
      expect(await p.postDueEmiCharges(clock), hasLength(1));
      expect(charges(p).last.date, DateTime(2027, 2, 1));
    });

    for (final day in [5, 28]) {
      test('the bill day moved from the 3rd to the ${day}th', () async {
        clock = DateTime(2026, 12, 3, 9);
        final p = await seeded();
        expect(await p.postDueEmiCharges(clock), hasLength(1));
        await replace(p, moved(stored(p), DateTime(2026, 12, day)));
        // December is done: no second row on its new day.
        clock = DateTime(2026, 12, day, 9);
        expect(await p.postDueEmiCharges(clock), isEmpty);
        // January still gets one, on the new day.
        clock = DateTime(2027, 1, day, 9);
        expect(await p.postDueEmiCharges(clock), hasLength(1));
        expect(charges(p).last.date, DateTime(2027, 1, day));
      });
    }
  });

  group('a row already there', () {
    test('a plan deleted and made again records no bill twice', () async {
      clock = DateTime(2026, 12, 3, 9);
      final p = await seeded(plans: [plan(setupDay: DateTime(2026, 12, 3))]);
      expect(await p.postDueEmiCharges(clock), hasLength(1));
      await p.deleteEmiPlan('card1', 'p1');
      await p.saveEmiPlan(
        'card1',
        plan(id: 'p2', setupDay: DateTime(2026, 12, 3)),
      );
      expect(await p.postDueEmiCharges(clock), isEmpty);
      expect(charges(p), hasLength(1));
      expect(stored(p, 'p2').chargedThrough, DateTime(2026, 12, 3));
    });

    test(
      'a row of this plan on the date counts, whatever its amount',
      () async {
        final p = await seeded();
        await p.restoreTransactions([
          Tx(
            id: 'old1',
            type: TxType.expense,
            categoryId: 'bills',
            amount: 1000,
            note: '',
            date: DateTime(2026, 12, 3),
            emiPlanId: 'p1',
          ),
        ]);
        await p.assignAccount('old1', 'card1');
        expect(await p.postDueEmiCharges(clock), isEmpty);
        expect(stored(p).chargedThrough, DateTime(2026, 12, 3));
      },
    );

    test('two plans with the same terms each get their rows, and the Ahead '
        'tab follows net balance', () async {
      final p = await seeded(
        plans: [
          plan(),
          plan(id: 'p2'),
        ],
      );
      expect(await p.postDueEmiCharges(clock), hasLength(2));
      expect({for (final t in charges(p)) t.emiPlanId}, {'p1', 'p2'});
      await aheadMatchesNetBalance(p, DateTime(2027, 2, 15));
      expect(charges(p), hasLength(6));
    });
  });

  test('while the plans are above the typed outstanding, the Ahead tab '
      'follows net balance', () async {
    // ₹78,000 typed against ₹83,001.75 not billed after bill 1.
    final p = await seeded(owed: 78000);
    await p.postDueEmiCharges(clock);
    expect(p.cardEmiAboveOutstanding(p.accountById('card1')!), isTrue);
    await aheadMatchesNetBalance(p, DateTime(2027, 3, 15));
  });

  test('three missed months give three rows on their own dates', () async {
    final p = await seeded(plans: [plan(setupDay: DateTime(2026, 12, 10))]);
    clock = DateTime(2027, 3, 4, 9);
    expect(await p.postDueEmiCharges(clock), hasLength(3));
    final bills = plan().bills;
    expect(
      [for (final t in charges(p)) t.date],
      [DateTime(2027, 1, 3), DateTime(2027, 2, 3), DateTime(2027, 3, 3)],
    );
    for (final (i, t) in charges(p).indexed) {
      expect(t.amount, closeTo(bills[i + 1].charges, 0.006));
    }
    expect(stored(p).chargedThrough, DateTime(2027, 3, 3));
  });

  test('a deleted row is not recorded again', () async {
    final p = await seeded();
    final ids = await p.postDueEmiCharges(clock);
    await p.deleteTransactions(ids);
    expect(await p.postDueEmiCharges(clock), isEmpty);
    expect(charges(p), isEmpty);
  });

  test('deleting the plan keeps its rows', () async {
    final p = await seeded();
    await p.postDueEmiCharges(clock);
    await p.deleteEmiPlan('card1', 'p1');
    expect(charges(p), hasLength(1));
  });

  test('a closed card and a finished plan get no rows', () async {
    final closed = await seeded(closedAt: DateTime(2026, 12, 5));
    expect(await closed.postDueEmiCharges(clock), isEmpty);
    expect(closed.transactions, isEmpty);
    // Since v2.6.0 (cards can be closed from the menu) its bills wait,
    // unmarked: reopening adds them, dated on their bills.
    expect(stored(closed).chargedThrough, isNull);

    // Set up after its last bill: nothing to record.
    final finished = await seeded(
      plans: [
        plan(firstBill: DateTime(2025, 1, 3), setupDay: DateTime(2026, 12, 10)),
      ],
    );
    expect(await finished.postDueEmiCharges(clock), isEmpty);
    expect(finished.transactions, isEmpty);
  });

  test('a split charges row keeps its mark on every part', () async {
    final p = await seeded();
    final id = (await p.postDueEmiCharges(clock)).single;
    await p.splitTransaction(id, [
      (categoryId: 'bills', amount: 1000),
      (categoryId: 'other_expense', amount: 562.32),
    ]);
    final parts = [
      for (final t in p.transactions)
        if (t.splitId != null) t,
    ];
    expect(parts, hasLength(2));
    expect(parts.every((t) => t.emiPlanId == 'p1'), isTrue);
  });

  test(
    'the rows earn no rewards and grow no pattern or subscription',
    () async {
      final p = await seeded(
        rewards: const CardRewards(groups: [], baseRate: 1),
      );
      clock = DateTime(2027, 3, 4, 9);
      await p.postDueEmiCharges(clock);
      final rows = charges(p);
      expect(rows, hasLength(4));
      for (final t in rows) {
        expect(p.earnsOnCard(t), isFalse);
        expect(recurringKeyOf(t), isNull);
        expect(subscriptionKeyOf(t), isNull);
      }
      expect(
        detectRecurringPatterns(
          p.countedTransactions,
          now: clock,
          alias: p.merchantAlias,
        ),
        isEmpty,
      );
      expect(p.recentPayees(TxType.expense), isEmpty);
    },
  );

  test('the Ahead tab shows each bill to come once', () async {
    final p = await seeded();
    await p.postDueEmiCharges(clock);
    final s = buildForwardSeries(
      p,
      patterns: detectRecurringPatterns(
        p.countedTransactions,
        now: clock,
        alias: p.merchantAlias,
      ),
      hidden: const {},
      now: clock,
      to: DateTime(2027, 2, 15),
    );
    final items = [for (final d in s.days) ...d.items];
    expect([for (final i in items) i.bill.emiPlanId], ['p1', 'p1']);
  });

  test('net balance falls by the whole bill on its date', () async {
    // The outstanding typed in on 1 Jan; set up on 10 Dec, after bill 1.
    clock = DateTime(2027, 1, 2, 12);
    final p = await seeded(
      plans: [plan(setupDay: DateTime(2026, 12, 10))],
      stamped: DateTime(2027, 1, 1, 10),
    );
    final before = p.netWorth;
    clock = DateTime(2027, 1, 3, 9);
    await p.postDueEmiCharges(clock);
    final bill = plan().bills[1];
    expect(p.netWorth, closeTo(before - bill.total, 0.01));
  });

  test('backup and restore keep the charged date, the setup day and the '
      'marker', () async {
    final source = await seeded();
    await source.postDueEmiCharges(clock);
    final data = jsonDecode(jsonEncode(source.exportData())) as Map;
    SharedPreferences.setMockInitialValues({});
    final target = FinanceProvider();
    await target.load();
    await target.importData(Map<String, dynamic>.from(data), replace: true);
    expect(charges(target).single.emiPlanId, 'p1');
    final restored = stored(target);
    expect(restored.chargedThrough, DateTime(2026, 12, 3));
    expect(restored.setupDay, DateTime(2026, 11, 20));
    expect(await target.postDueEmiCharges(clock), isEmpty);
  });

  test('CSV export and import keep the marker', () async {
    final p = await seeded();
    await p.postDueEmiCharges(clock);
    final csv = BackupService.buildCsvOf(charges(p));
    expect(BackupService.txsFromCsv(csv).single.emiPlanId, 'p1');
  });

  group('a merge restore', () {
    Future<Map<String, dynamic>> backupOf(List<Account> accounts) async {
      SharedPreferences.setMockInitialValues({
        'accounts_v1': jsonEncode([for (final a in accounts) a.toJson()]),
      });
      final p = FinanceProvider();
      await p.load();
      return Map<String, dynamic>.from(
        jsonDecode(jsonEncode(p.exportData())) as Map,
      );
    }

    Future<FinanceProvider> phoneWith(List<Account> accounts) async {
      SharedPreferences.setMockInitialValues({
        'accounts_v1': jsonEncode([for (final a in accounts) a.toJson()]),
      });
      final p = FinanceProvider();
      await p.load();
      return p;
    }

    test("folding a card into the phone's card brings its plans", () async {
      final data = await backupOf([
        cardWith(
          [plan(chargedThrough: DateTime(2027, 1, 3))],
          id: 'other',
          keys: const {'TCARD:1234'},
        ),
      ]);
      final phone = await phoneWith([
        cardWith(const [], keys: const {'TCARD:1234'}),
      ]);
      await phone.importData(data, replace: false);
      final plans = phone.accountById('card1')!.emiPlans;
      expect(plans.single.id, 'p1');
      expect(plans.single.chargedThrough, DateTime(2027, 1, 3));
    });

    test('a plan on both keeps the later charged date', () async {
      final data = await backupOf([
        cardWith([plan(chargedThrough: DateTime(2027, 2, 3))]),
      ]);
      final phone = await phoneWith([
        cardWith([plan(chargedThrough: DateTime(2026, 12, 3))]),
      ]);
      await phone.importData(data, replace: false);
      expect(stored(phone).chargedThrough, DateTime(2027, 2, 3));
    });
  });

  group('the toast after the due run', () {
    Future<ScaffoldMessengerState> page(WidgetTester tester) async {
      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: SizedBox())),
      );
      return tester.state<ScaffoldMessengerState>(
        find.byType(ScaffoldMessenger),
      );
    }

    /// A ledger with an Add it for me reminder due today and, with
    /// [emi], a plan whose bill is today. Real dates: the reminders read
    /// the wall clock.
    Future<FinanceProvider> ledger({required bool emi}) async {
      final now = DateTime.now();
      final today = DateTime(now.year, now.month, now.day);
      FinanceProvider.figuresClock = DateTime.now;
      SharedPreferences.setMockInitialValues({
        'accounts_v1': jsonEncode([
          cardWith([
            if (emi) plan(firstBill: today, setupDay: today),
          ], stamped: today.subtract(const Duration(days: 1))).toJson(),
        ]),
      });
      final p = FinanceProvider();
      await p.load();
      await p.addReminder(
        name: 'Test rent',
        dayOfMonth: today.day,
        expectedAmount: 500,
        categoryId: 'bills',
        autoAdd: true,
      );
      return p;
    }

    testWidgets('one toast for reminders and card EMIs, and Remove takes '
        'both', (tester) async {
      final p = await tester.runAsync(() => ledger(emi: true));
      final messenger = await page(tester);
      await tester.runAsync(
        () => postDueEntries(messenger, p!, DateTime.now()),
      );
      await tester.pumpAndSettle();
      expect(p!.transactions, hasLength(2));
      expect(
        find.text('Added 2 entries from reminders and card EMIs'),
        findsOneWidget,
      );
      await tester.tap(find.text('Remove'));
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pumpAndSettle();
      expect(p.transactions, isEmpty);
    });

    testWidgets('a failed EMI run leaves the reminder toast', (tester) async {
      final p = await tester.runAsync(() => ledger(emi: false));
      final messenger = await page(tester);
      await tester.runAsync(
        () => postDueEntries(
          messenger,
          p!,
          DateTime.now(),
          emiCharges: (_) async => throw StateError('test'),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.text('Added Test rent ${fmtMoney(500)} from its reminder'),
        findsOneWidget,
      );
    });
  });

  test('the card bill notification says what is due', () async {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    FinanceProvider.figuresClock = DateTime.now;
    final notes = FakeNotifications();
    final finance = FinanceProvider();
    await finance.load();
    final settings = SettingsProvider();
    await settings.load();
    final id = await finance.addAccount(
      name: 'Test card',
      type: AccountType.creditCard,
    );
    await finance.setManualBalance(id, 90000);
    await finance.setCardCycle(id, dueDay: today.day);
    // A no-cost plan billed today: ₹7,500 due, ₹82,500 not billed yet.
    await finance.saveEmiPlan(
      id,
      EmiPlan(
        id: 'p1',
        label: 'Test phone',
        principal: 90000,
        months: 12,
        firstBill: today,
        setupDay: today,
      ),
    );
    await UpcomingMonitor(notifications: notes).check(finance, settings);
    expect(notes.shown.single.$3, contains(fmtMoney(7500)));
    expect(notes.shown.single.$3, isNot(contains(fmtMoney(90000))));
  });
}
