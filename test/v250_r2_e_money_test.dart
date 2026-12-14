import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:expense_tracker/models/account.dart';
import 'package:expense_tracker/models/emi_plan.dart';
import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';

/// Second review of v2.5.0's Set outstanding switch: the coordinator's
/// worked example (limit 2,00,000, plan A 75,000 not billed, plan B 30,000
/// from a purchase waiting for review, 20,000 typed with the switch off),
/// a plan bought later today, and a rejected waiting row. The save is made
/// as the dialog makes it: typed plus cardEmiCountedNow. Names, numbers and
/// amounts are invented.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // 10 Dec 2026, noon.
  final clock = DateTime(2026, 12, 10, 12);

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    setCustomCategories(const []);
    setBuiltinOverrides(const {});
    FinanceProvider.figuresClock = () => clock;
  });
  tearDown(() => FinanceProvider.figuresClock = DateTime.now);

  const key = 'TCARD:8765';
  final stamped = DateTime(2026, 12, 1);

  /// 90,000 over 12 from 3 Nov at 0%: 3 Nov and 3 Dec billed, 75,000 left.
  final planA = EmiPlan(
    id: 'pA',
    label: 'Test laptop',
    principal: 90000,
    months: 12,
    ratePct: 0,
    fee: 0,
    firstBill: DateTime(2026, 11, 3),
    setupDay: DateTime(2026, 11, 1),
  );

  EmiPlan later(String id, String source) => EmiPlan(
    id: id,
    label: 'Test item $id',
    principal: 30000,
    months: 6,
    ratePct: 0,
    fee: 0,
    firstBill: DateTime(2027, 1, 3),
    sourceTxId: source,
    setupDay: DateTime(2026, 12, 1),
  );

  Account bank() => Account(
    id: 'bank1',
    name: 'Test bank',
    type: AccountType.bank,
    keys: const {},
    manualBalance: 100000,
    manualBalanceAt: stamped,
  );

  Account card(List<EmiPlan> plans) => Account(
    id: 'card1',
    name: 'Test card',
    type: AccountType.creditCard,
    keys: const {key},
    creditLimit: 200000,
    manualBalance: 30000,
    manualBalanceAt: stamped,
    emiPlans: plans,
  );

  Tx buy(String id, DateTime date, {bool pending = false}) => Tx(
    id: id,
    type: TxType.expense,
    categoryId: 'shopping',
    amount: 30000,
    note: '',
    date: date,
    acctKey: key,
    pending: pending,
  );

  Future<FinanceProvider> seeded(List<Account> accounts, List<Tx> txs) async {
    SharedPreferences.setMockInitialValues({
      'accounts_v1': jsonEncode([for (final a in accounts) a.toJson()]),
      'transactions_v1': jsonEncode([for (final t in txs) t.toJson()]),
    });
    final p = FinanceProvider();
    await p.load();
    return p;
  }

  Account c(FinanceProvider p) => p.accountById('card1')!;

  /// The switch-off save, stamped at the clock as setManualBalance does.
  Future<double> saveOff(FinanceProvider p, double typed) async {
    final e = p.cardEmiCountedNow(c(p));
    await p.restoreAccount(
      c(p).copyWith(manualBalance: typed + e, manualBalanceAt: clock),
    );
    return e;
  }

  group('worked example: B waits for review', () {
    // An older confirmed row keeps the card from reading as emptied
    // (isOrphanedAccount) once B's row is rejected; dated before both
    // stamps, it changes no figure.
    Future<FinanceProvider> start() => seeded(
      [bank(), card([planA, later('pB', 'buyB')])],
      [
        Tx(
          id: 'old1',
          type: TxType.expense,
          categoryId: 'food',
          amount: 500,
          note: '',
          date: DateTime(2026, 11, 25, 10),
          acctKey: key,
        ),
        buy('buyB', DateTime(2026, 12, 8, 10), pending: true),
      ],
    );

    test('stored 1,25,000; while B waits due 50,000, net 50,000, '
        'available 75,000', () async {
      final p = await start();
      final e = await saveOff(p, 20000);
      // A 75,000 + B 30,000 (dated 8 Dec, before the save).
      expect(e, 105000);
      expect(c(p).manualBalance, 125000);
      // O = S = 1,25,000; B holds nothing while it waits; hold 75,000.
      expect(p.accountOutstanding(c(p)), 125000);
      expect(p.cardEmiUnbilled(c(p)), 75000);
      expect(p.cardDue(c(p)), 50000);
      expect(p.netWorth, 50000);
      expect(p.accountAvailable(c(p)), 75000);
    });

    test('after confirm: due 20,000, net 80,000, available 75,000', () async {
      final p = await start();
      await saveOff(p, 20000);
      await p.confirmAllPending();
      // The row is dated before the stamp: hold min(1,05,000, 1,25,000).
      expect(p.accountOutstanding(c(p)), 125000);
      expect(p.cardEmiUnbilled(c(p)), 105000);
      expect(p.cardDue(c(p)), 20000);
      expect(p.netWorth, 80000);
      expect(p.accountAvailable(c(p)), 75000);
    });

    test('rejected (deleted) row: B stays a plan with no row, held against '
        'S, so due is the typed 20,000; deleting B then owes its 30,000', () async {
      final p = await start();
      await saveOff(p, 20000);
      await p.deleteTransaction('buyB');
      expect(p.pendingTransactions, isEmpty);
      expect(c(p).emiPlans.map((x) => x.id), ['pA', 'pB']);
      expect(p.cardEmiUnbilled(c(p)), 105000);
      expect(p.cardDue(c(p)), 20000);
      expect(p.netWorth, 80000);
      // The purchase never happened: the user deletes B. The stored figure
      // still carries B's 30,000, now owed: due 50,000 until a new figure.
      await p.deleteEmiPlan('card1', 'pB');
      expect(p.cardDue(c(p)), 50000);
    });
  });

  test('a plan whose purchase is dated later today, after the save: not '
      'added, then counted on top and held in full, due 20,000', () async {
    final p = await seeded(
      [bank(), card([planA, later('pC', 'buyC')])],
      [buy('buyC', DateTime(2026, 12, 10, 12, 30))],
    );
    final e = await saveOff(p, 20000);
    expect(e, 75000);
    expect(c(p).manualBalance, 95000);
    // 12:30 is after the 12:00 stamp: O = 95,000 + 30,000; hold
    // min(30,000, 30,000) + min(75,000, 95,000) = 1,05,000.
    expect(p.accountOutstanding(c(p)), 125000);
    expect(p.cardEmiUnbilled(c(p)), 105000);
    expect(p.cardDue(c(p)), 20000);
    expect(p.netWorth, 80000);
    expect(p.accountAvailable(c(p)), 75000);
  });

  test('the same plan waiting for review, dated later today: due 20,000 '
      'before and after confirm', () async {
    final p = await seeded(
      [bank(), card([planA, later('pC', 'buyC')])],
      [buy('buyC', DateTime(2026, 12, 10, 12, 30), pending: true)],
    );
    expect(await saveOff(p, 20000), 75000);
    expect(p.cardDue(c(p)), 20000);
    await p.confirmAllPending();
    expect(p.cardDue(c(p)), 20000);
    expect(p.accountOutstanding(c(p)), 125000);
  });

  test('cardEmiCountedNow moves while the dialog is open: a purchase dated '
      '12:02 is left out at 12:00 and counted at 12:05', () async {
    final p = await seeded(
      [bank(), card([planA, later('pC', 'buyC')])],
      [buy('buyC', DateTime(2026, 12, 10, 12, 2))],
    );
    expect(p.cardEmiCountedNow(c(p)), 75000);
    FinanceProvider.figuresClock = () => DateTime(2026, 12, 10, 12, 5);
    expect(p.cardEmiCountedNow(c(p)), 105000);
  });

  test('a CSV merge of only an old charges row moves it to Fees & '
      'Charges', () async {
    final p = await seeded([bank(), card([planA])], const []);
    final n = await p.importTransactions([
      Tx(
        id: 'oldCharges',
        type: TxType.expense,
        categoryId: 'bills',
        amount: 199,
        note: 'Test laptop EMI 1 of 12 charges',
        date: DateTime(2026, 11, 3),
        acctKey: key,
        emiPlanId: 'pA',
      ),
    ], replace: false);
    expect(n, 1);
    expect(
      p.transactions.firstWhere((t) => t.id == 'oldCharges').categoryId,
      kFeesCategoryId,
    );
  });
}
