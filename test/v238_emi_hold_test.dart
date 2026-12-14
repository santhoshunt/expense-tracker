import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:expense_tracker/models/account.dart';
import 'package:expense_tracker/models/emi_plan.dart';
import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/screens/accounts_screen.dart';
import 'package:expense_tracker/services/forward_series.dart';
import 'package:expense_tracker/utils/format.dart';

/// How much of a card's outstanding an EMI holds out (v2.3.8,
/// FinanceProvider.emiHeldFor): plans from a row after the outstanding's
/// source in full, the rest up to that figure, never above what the card
/// owes now. Names and amounts are invented.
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

  /// A no-cost plan by default; [worked] gives 15% a year, a ₹199 fee and
  /// 18% GST.
  EmiPlan plan({
    String id = 'p1',
    double principal = 90000,
    int months = 12,
    bool worked = false,
    DateTime? firstBill,
    String? sourceTxId,
  }) => EmiPlan(
    id: id,
    label: 'Test phone',
    principal: principal,
    months: months,
    ratePct: worked ? 15 : 0,
    fee: worked ? 199 : 0,
    firstBill: firstBill ?? DateTime(2026, 12, 3),
    sourceTxId: sourceTxId,
    setupDay: DateTime(2026, 11, 20),
  );

  /// A bank with ₹1,25,000 and a card; [owed] typed on 1 Dec unless
  /// [keys] make it alert-sourced (no typed figure).
  Future<FinanceProvider> seeded({
    double? owed = 90000,
    List<EmiPlan> plans = const [],
    Set<String> keys = const {},
    Set<String> bankKeys = const {},
  }) async {
    SharedPreferences.setMockInitialValues({
      'accounts_v1': jsonEncode([
        Account(
          id: 'bank1',
          name: 'Test bank',
          type: AccountType.bank,
          keys: bankKeys,
          manualBalance: 125000,
          manualBalanceAt: DateTime(2026, 11, 30),
        ).toJson(),
        Account(
          id: 'card1',
          name: 'Test card',
          type: AccountType.creditCard,
          keys: keys,
          creditLimit: 200000,
          manualBalance: owed,
          manualBalanceAt: owed == null ? null : DateTime(2026, 12, 1),
          emiPlans: plans,
        ).toJson(),
      ]),
    });
    final p = FinanceProvider();
    await p.load();
    return p;
  }

  /// Adds a row on the card: money out by default.
  Future<void> row(
    FinanceProvider p,
    String id,
    double amount,
    DateTime date, {
    TxType type = TxType.expense,
    String categoryId = 'shopping',
  }) async {
    await p.restoreTransactions([
      ...p.transactions,
      Tx(
        id: id,
        type: type,
        categoryId: categoryId,
        amount: amount,
        note: '',
        date: date,
      ),
    ]);
    await p.assignAccount(id, 'card1');
  }

  Account card(FinanceProvider p) => p.accountById('card1')!;

  /// Steps the clock to each bill date of the card's plans in the next
  /// [days], runs the charges there, and checks net balance is where the
  /// Ahead series put it that day, moving or not.
  Future<void> aheadMatchesNetBalance(FinanceProvider p, int days) async {
    final to = DateTime(clock.year, clock.month, clock.day + days);
    final s = buildForwardSeries(
      p,
      patterns: const [],
      hidden: const {},
      now: clock,
      to: to,
      start: p.netWorth,
    );
    final today = DateTime(clock.year, clock.month, clock.day);
    final dates = {
      for (final pl in card(p).emiPlans)
        for (final b in pl.bills)
          if (b.date.isAfter(today) && !b.date.isAfter(to)) b.date,
    }.toList()..sort();
    expect(dates, isNotEmpty);
    for (final d in dates) {
      clock = DateTime(d.year, d.month, d.day, 9);
      await p.postDueEmiCharges(clock);
      final day = s.days.firstWhere((x) => x.date == d);
      expect(p.netWorth, closeTo(day.balance, 0.01), reason: '$d');
    }
  }

  group('a purchase after the typed outstanding', () {
    /// ₹10,000 typed on 1 Dec; a ₹90,000 purchase on 5 Dec, and its plan
    /// with the first bill on 3 Jan.
    Future<FinanceProvider> proved() async {
      final p = await seeded(owed: 10000);
      await row(p, 'buy1', 90000, DateTime(2026, 12, 5, 15));
      await p.saveEmiPlan(
        'card1',
        plan(worked: true, firstBill: DateTime(2027, 1, 3), sourceTxId: 'buy1'),
      );
      return p;
    }

    test('only the typed figure is due', () async {
      final p = await proved();
      expect(p.accountOutstanding(card(p)), 100000);
      expect(p.cardEmiUnbilled(card(p)), 90000);
      expect(p.cardDue(card(p)), 10000);
      expect(p.netWorth, 115000);
      expect(p.cardEmiAboveOutstanding(card(p)), isFalse);
    });

    test('on the first bill net balance falls by that bill', () async {
      final p = await proved();
      final before = p.netWorth;
      final first = card(p).emiPlans.single.bills.first;
      clock = DateTime(2027, 1, 3, 9);
      await p.postDueEmiCharges(clock);
      expect(p.netWorth, closeTo(before - first.total, 0.01));
    });

    test('the Ahead tab follows net balance day by day', () async {
      final p = await proved();
      await aheadMatchesNetBalance(p, 70);
    });

    test('on an alert-sourced card whose purchase alert states no '
        'available limit', () async {
      final p = await seeded(owed: null, keys: const {'TCARD:1234'});
      // The alert on 1 Dec states ₹1,90,000 available of ₹2,00,000.
      await p.restoreTransactions([
        Tx(
          id: 'alert1',
          type: TxType.expense,
          categoryId: 'food',
          amount: 500,
          note: '',
          date: DateTime(2026, 12, 1, 9),
          source: TxSource.sms,
          acctKey: 'TCARD:1234',
          balanceAfter: 190000,
        ),
        Tx(
          id: 'buy1',
          type: TxType.expense,
          categoryId: 'shopping',
          amount: 90000,
          note: '',
          date: DateTime(2026, 12, 5, 15),
          source: TxSource.sms,
          acctKey: 'TCARD:1234',
        ),
      ]);
      await p.saveEmiPlan(
        'card1',
        plan(firstBill: DateTime(2027, 1, 3), sourceTxId: 'buy1'),
      );
      expect(p.accountOutstanding(card(p)), 100000);
      expect(p.cardDue(card(p)), 10000);
    });
  });

  group('a card typed with the EMI in it', () {
    test('paid off in full, the plan left: nothing due, no credit', () async {
      final p = await seeded(plans: [plan()]);
      await row(
        p,
        'pay1',
        90000,
        DateTime(2026, 12, 6),
        type: TxType.income,
        categoryId: kCardPaymentCategoryId,
      );
      expect(p.accountOutstanding(card(p)), 0);
      expect(p.cardDue(card(p)), 0);
      expect(p.cardCreditTotal, 0);
      expect(p.netWorth, 125000);
    });

    test('paid off, the Ahead tab follows net balance day by day', () async {
      final p = await seeded(plans: [plan(worked: true)]);
      await p.postDueEmiCharges(clock);
      await row(
        p,
        'pay1',
        90000 + 1562.32,
        DateTime(2026, 12, 6),
        type: TxType.income,
        categoryId: kCardPaymentCategoryId,
      );
      await aheadMatchesNetBalance(p, 70);
    });

    test('a refund after the bill is paid is not credit; a later spend '
        'is due', () async {
      final p = await seeded(plans: [plan()]);
      // ₹7,500 due; the bill paid; ₹1,000 back.
      await row(
        p,
        'pay1',
        7500,
        DateTime(2026, 12, 6),
        type: TxType.income,
        categoryId: kCardPaymentCategoryId,
      );
      await row(
        p,
        'back1',
        1000,
        DateTime(2026, 12, 7),
        type: TxType.income,
        categoryId: 'other_income',
      );
      expect(p.cardDue(card(p)), 0);
      expect(p.cardCreditTotal, 0);
      await row(p, 'spend1', 5000, DateTime(2026, 12, 8));
      expect(p.cardDue(card(p)), 4000);
    });
  });

  test('a plan from after the source, partly billed, with one from '
      'before that exceeds the source', () async {
    // ₹20,000 typed. Before it: ₹83,001.75 not billed. After it: a
    // ₹30,000 purchase over 3 months, one bill billed, ₹20,000 left.
    final p = await seeded(owed: 20000, plans: [plan(worked: true)]);
    await row(p, 'buy2', 30000, DateTime(2026, 12, 2, 10));
    await p.saveEmiPlan(
      'card1',
      plan(id: 'p2', principal: 30000, months: 3, sourceTxId: 'buy2'),
    );
    expect(p.cardEmiUnbilled(card(p)), closeTo(20000 + 20000, 0.001));
    expect(p.cardDue(card(p)), closeTo(10000, 0.001));
    expect(p.cardEmiAboveOutstanding(card(p)), isTrue);
    expect(p.cardEmiBeforeSource(card(p)), closeTo(83001.75, 0.01));
  });

  test('a plan is held no more than its purchase row', () async {
    // ₹10,000 typed; a ₹20,000 row after it; its plan says ₹30,000.
    final p = await seeded(owed: 10000);
    await row(p, 'buy3', 20000, DateTime(2026, 12, 5));
    await p.saveEmiPlan(
      'card1',
      plan(
        principal: 30000,
        months: 3,
        firstBill: DateTime(2027, 1, 3),
        sourceTxId: 'buy3',
      ),
    );
    expect(p.cardEmiUnbilled(card(p)), 20000);
    expect(p.cardDue(card(p)), 10000);
  });

  group('a split purchase', () {
    test('splitting the purchase leaves Due where it was', () async {
      final p = await seeded(owed: 10000);
      await row(p, 'buy1', 90000, DateTime(2026, 12, 5, 15));
      await p.saveEmiPlan(
        'card1',
        plan(firstBill: DateTime(2027, 1, 3), sourceTxId: 'buy1'),
      );
      expect(p.cardDue(card(p)), 10000);
      await p.splitTransaction('buy1', const [
        (categoryId: 'shopping', amount: 80000),
        (categoryId: 'food', amount: 10000),
      ]);
      expect(p.accountOutstanding(card(p)), 100000);
      expect(p.cardEmiUnbilled(card(p)), 90000);
      expect(p.cardDue(card(p)), 10000);
      expect(p.netWorth, 115000);
    });

    test('a part on another account is not held', () async {
      // ₹10,000 typed; a ₹90,000 purchase after it in three parts, the
      // ₹10,000 one on the bank (as a restored backup can have it).
      final p = await seeded(
        owed: 10000,
        keys: const {'TCARD:1234'},
        bankKeys: const {'TBANK:5678'},
      );
      Tx part(String id, double amount, String acct) => Tx(
        id: id,
        type: TxType.expense,
        categoryId: 'shopping',
        amount: amount,
        note: '',
        date: DateTime(2026, 12, 5, 15),
        acctKey: acct,
        splitId: 'split_t1',
      );
      await p.restoreTransactions([
        part('buy1', 50000, 'TCARD:1234'),
        part('buy1b', 30000, 'TCARD:1234'),
        part('buy1c', 10000, 'TBANK:5678'),
      ]);
      await p.saveEmiPlan(
        'card1',
        plan(firstBill: DateTime(2027, 1, 3), sourceTxId: 'buy1'),
      );
      expect(p.accountOutstanding(card(p)), 90000);
      expect(p.cardEmiUnbilled(card(p)), 80000);
      expect(p.cardDue(card(p)), 10000);
    });
  });

  group('a purchase the card does not count yet', () {
    test('waiting for review, then confirmed', () async {
      final p = await seeded(owed: 10000, keys: const {'TCARD:1234'});
      await p.restoreTransactions([
        Tx(
          id: 'buy1',
          type: TxType.expense,
          categoryId: 'shopping',
          amount: 90000,
          note: '',
          date: DateTime(2026, 12, 5, 15),
          source: TxSource.sms,
          acctKey: 'TCARD:1234',
          pending: true,
        ),
      ]);
      await p.saveEmiPlan(
        'card1',
        plan(firstBill: DateTime(2027, 1, 3), sourceTxId: 'buy1'),
      );
      expect(p.accountOutstanding(card(p)), 10000);
      expect(p.cardEmiUnbilled(card(p)), 0);
      expect(p.cardDue(card(p)), 10000);
      expect(p.cardEmiAboveOutstanding(card(p)), isFalse);
      expect(p.cardEmiBeforeSource(card(p)), 0);
      await p.confirmTransaction('buy1');
      expect(p.accountOutstanding(card(p)), 100000);
      expect(p.cardEmiUnbilled(card(p)), 90000);
      expect(p.cardDue(card(p)), 10000);
    });

    /// ₹10,000 typed on 1 Dec; a ₹90,000 purchase dated 15 Dec, five days
    /// on, and its plan with the first bill on 3 Jan.
    Future<FinanceProvider> datedAhead() async {
      final p = await seeded(owed: 10000);
      await row(p, 'buy1', 90000, DateTime(2026, 12, 15, 15));
      await p.saveEmiPlan(
        'card1',
        plan(worked: true, firstBill: DateTime(2027, 1, 3), sourceTxId: 'buy1'),
      );
      return p;
    }

    test('dated after today, then on its date', () async {
      final p = await datedAhead();
      expect(p.accountOutstanding(card(p)), 10000);
      expect(p.cardDue(card(p)), 10000);
      expect(p.cardEmiAboveOutstanding(card(p)), isFalse);
      clock = DateTime(2026, 12, 15, 18);
      expect(p.accountOutstanding(card(p)), 100000);
      expect(p.cardEmiUnbilled(card(p)), 90000);
      expect(p.cardDue(card(p)), 10000);
    });

    test('dated after today, the Ahead tab follows net balance', () async {
      final p = await datedAhead();
      await aheadMatchesNetBalance(p, 70);
    });
  });

  test('a card truly in credit holds nothing and keeps its credit', () async {
    final p = await seeded(owed: -2000, plans: [plan()]);
    expect(p.cardEmiUnbilled(card(p)), 0);
    expect(p.cardDue(card(p)), -2000);
    expect(p.cardCreditTotal, 2000);
    expect(p.netWorth, 127000);
  });

  testWidgets('Set outstanding never holds out more than the card owes', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(900, 2000);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    // Typed with the EMI, the bill paid, ₹1,000 back: ₹81,500 in all
    // against ₹82,500 of plans.
    final p = await tester.runAsync(() async {
      final p = await seeded(plans: [plan()]);
      await row(
        p,
        'pay1',
        7500,
        DateTime(2026, 12, 6),
        type: TxType.income,
        categoryId: kCardPaymentCategoryId,
      );
      await row(
        p,
        'back1',
        1000,
        DateTime(2026, 12, 7),
        type: TxType.income,
        categoryId: 'other_income',
      );
      return p;
    });
    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: p!,
        child: MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (c) => ElevatedButton(
                onPressed: () => showSetBalanceDialog(c, card(p)),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    // v2.5.0: while the "Includes the EMI" switch is offered, the Now block
    // leaves out the held-amount line; the switch subtitle names the EMI.
    expect(find.textContaining('Now ${fmtMoney(81500)} in all'), findsOneWidget);
    expect(find.textContaining('of it EMI not billed yet'), findsNothing);
  });
}
