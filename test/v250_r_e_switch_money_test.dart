import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:expense_tracker/models/account.dart';
import 'package:expense_tracker/models/emi_plan.dart';
import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/services/forward_series.dart';
import 'package:expense_tracker/services/upcoming_items.dart';

/// Review of v2.5.0's "Includes the EMI not billed yet" switch: the money
/// figures after a switch-off save, each worked by hand in the comments.
/// The save is simulated as the dialog makes it: typed plus
/// cardEmiCountedNow, stored with a stamp at the clock (restoreAccount),
/// so later rows can sit between the stamp and the clock. Names, numbers
/// and amounts are invented.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // 10 Dec 2026, noon.
  final clock = DateTime(2026, 12, 10, 12);
  // The moment the switch-off save is stamped at.
  final saveAt = DateTime(2026, 12, 10, 8);

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    setCustomCategories(const []);
    setBuiltinOverrides(const {});
    FinanceProvider.figuresClock = () => clock;
  });
  tearDown(() => FinanceProvider.figuresClock = DateTime.now);

  const key = 'TCARD:4321';

  /// 90,000 over 12 months, no cost, first bill 3 Nov: 3 Nov and 3 Dec are
  /// billed by 10 Dec, so 90,000 − 2 × 7,500 = 75,000 is not billed yet.
  EmiPlan planA({String? sourceTxId}) => EmiPlan(
    id: 'pA',
    label: 'Test laptop',
    principal: 90000,
    months: 12,
    ratePct: 0,
    fee: 0,
    firstBill: DateTime(2026, 11, 3),
    sourceTxId: sourceTxId,
    setupDay: DateTime(2026, 11, 1),
  );

  EmiPlan plan(
    String id,
    double principal,
    int months,
    DateTime firstBill, {
    String? sourceTxId,
    double rate = 0,
    double fee = 0,
  }) => EmiPlan(
    id: id,
    label: 'Test item $id',
    principal: principal,
    months: months,
    ratePct: rate,
    fee: fee,
    firstBill: firstBill,
    sourceTxId: sourceTxId,
    setupDay: DateTime(2026, 11, 1),
  );

  final stamped = DateTime(2026, 12, 1);

  Account bank() => Account(
    id: 'bank1',
    name: 'Test bank',
    type: AccountType.bank,
    keys: const {},
    manualBalance: 100000,
    manualBalanceAt: stamped,
  );

  Account card({
    double? owed = 30000,
    List<EmiPlan>? plans,
    bool keyed = false,
    int? dueDay,
  }) => Account(
    id: 'card1',
    name: 'Test card',
    type: AccountType.creditCard,
    keys: keyed ? const {key} : const {},
    creditLimit: 200000,
    manualBalance: owed,
    manualBalanceAt: owed == null ? null : stamped,
    dueDay: dueDay,
    emiPlans: plans ?? [planA()],
  );

  Tx buy(
    String id,
    double amount,
    DateTime date, {
    bool pending = false,
    String? splitId,
  }) => Tx(
    id: id,
    type: TxType.expense,
    categoryId: 'shopping',
    amount: amount,
    note: '',
    date: date,
    acctKey: key,
    pending: pending,
    splitId: splitId,
  );

  Future<FinanceProvider> seeded(
    List<Account> accounts, {
    List<Tx> txs = const [],
  }) async {
    SharedPreferences.setMockInitialValues({
      'accounts_v1': jsonEncode([for (final a in accounts) a.toJson()]),
      if (txs.isNotEmpty)
        'transactions_v1': jsonEncode([for (final t in txs) t.toJson()]),
    });
    final p = FinanceProvider();
    await p.load();
    return p;
  }

  Account c(FinanceProvider p) => p.accountById('card1')!;

  /// Set outstanding with the switch off, as the dialog saves it: the
  /// typed figure plus cardEmiCountedNow, stamped [at]. Returns what was
  /// added.
  Future<double> saveOff(
    FinanceProvider p,
    double typed, {
    DateTime? at,
  }) async {
    final e = p.cardEmiCountedNow(c(p));
    await p.restoreAccount(
      c(p).copyWith(manualBalance: typed + e, manualBalanceAt: at ?? saveAt),
    );
    return e;
  }

  List<ForwardItem> emiItems(FinanceProvider p, DateTime to) => [
    for (final d in buildForwardSeries(
      p,
      patterns: const [],
      hidden: const {},
      now: clock,
      to: to,
    ).days)
      for (final i in d.items)
        if (i.bill.emiPlanId != null) i,
  ];

  group('worked example: limit 2,00,000, 75,000 not billed yet', () {
    test('(a) 20,000 typed with the switch on: nothing due, the warning, no '
        'Ahead step', () async {
      final p = await seeded([bank(), card(owed: 20000)]);
      // S = 20,000; hold = min(min(75,000, 20,000), 20,000) = 20,000.
      expect(p.cardEmiCountedNow(c(p)), 75000);
      expect(p.cardDue(c(p)), 0);
      expect(p.cardEmiAboveOutstanding(c(p)), isTrue);
      expect(p.netWorth, 100000);
      expect(p.accountAvailable(c(p)), 180000);
      // At 3 Jan the hold stays 20,000 (67,500 is still above it): no step.
      expect(emiItems(p, DateTime(2027, 1, 10)), isEmpty);
    });

    test('(b) 20,000 typed with the switch off: 95,000 stored, 20,000 due, '
        'the 3 Jan step is the 7,500 share', () async {
      final p = await seeded([bank(), card(dueDay: 20)]);
      final e = await saveOff(p, 20000);
      expect(e, 75000);
      expect(c(p).manualBalance, 95000);
      // O = S = 95,000; hold = min(75,000, 95,000) = 75,000.
      expect(p.cardEmiUnbilled(c(p)), 75000);
      expect(p.cardDue(c(p)), 20000);
      expect(p.netWorth, 80000);
      expect(p.accountAvailable(c(p)), 105000);
      expect(p.cardEmiAboveOutstanding(c(p)), isFalse);
      expect(p.cardOutstandingTotal, 20000);
      // 3 Jan: hold 67,500, due 27,500, step 7,500 (no charges at 0%).
      final items = emiItems(p, DateTime(2027, 1, 10));
      expect(items, hasLength(1));
      expect(items.single.bill.due, DateTime(2027, 1, 3));
      expect(items.single.bill.amount, closeTo(7500, 0.005));
      // Due this month: the card bill is the 20,000 due now.
      final upcoming = buildUpcomingItems(
        p,
        hits: const [],
        hidden: const {},
        now: clock,
      );
      expect(upcoming.single.kind, UpcomingKind.cardBill);
      expect(upcoming.single.amount, 20000);
    });

    test('(c) 95,000 typed with the switch on gives the same figures as '
        '(b)', () async {
      final p = await seeded([bank(), card()]);
      await p.restoreAccount(
        c(p).copyWith(manualBalance: 95000, manualBalanceAt: saveAt),
      );
      expect(p.cardDue(c(p)), 20000);
      expect(p.netWorth, 80000);
      expect(p.accountAvailable(c(p)), 105000);
      expect(p.cardEmiAboveOutstanding(c(p)), isFalse);
      expect(
        emiItems(p, DateTime(2027, 1, 10)).single.bill.amount,
        closeTo(7500, 0.005),
      );
    });
  });

  test('a plan with interest: the 3 Jan step is the share plus its charges, '
      '8,310.00', () async {
    // 15% a year, ₹199 fee, 18% GST, first bill 3 Dec: 83,001.75 not
    // billed by 10 Dec (v238's schedule). Bill 2 on 3 Jan: interest
    // 83,001.75 × 1.25% = 1,037.52, GST 186.75, share 8,123.25 − 1,037.52
    // = 7,085.73: step 7,085.73 + 1,037.52 + 186.75 = 8,310.00.
    final p = await seeded([
      bank(),
      card(
        plans: [
          plan(
            'pW',
            90000,
            12,
            DateTime(2026, 12, 3),
            rate: 15,
            fee: 199,
          ),
        ],
      ),
    ]);
    final e = await saveOff(p, 20000);
    expect(e, closeTo(83001.75, 0.005));
    expect(c(p).manualBalance, closeTo(103001.75, 0.005));
    expect(p.cardDue(c(p)), closeTo(20000, 0.01));
    final items = emiItems(p, DateTime(2027, 1, 10));
    expect(items.single.bill.due, DateTime(2027, 1, 3));
    expect(items.single.bill.amount, closeTo(8310.00, 0.02));
  });

  test('two plans, one partly billed: both added, 20,000 due', () async {
    // A: 75,000 left. B: 24,000 over 6 from 3 Dec, one bill of 4,000
    // billed: 20,000 left. Added 95,000; stored 1,15,000; hold 95,000.
    final p = await seeded([
      bank(),
      card(plans: [planA(), plan('pB', 24000, 6, DateTime(2026, 12, 3))]),
    ]);
    final e = await saveOff(p, 20000);
    expect(e, 95000);
    expect(c(p).manualBalance, 115000);
    expect(p.cardEmiUnbilled(c(p)), 95000);
    expect(p.cardDue(c(p)), 20000);
    expect(p.accountAvailable(c(p)), 85000);
    expect(p.netWorth, 80000);
    // 3 Jan: 7,500 + 4,000.
    final items = emiItems(p, DateTime(2027, 1, 10));
    expect(items.fold(0.0, (s, i) => s + i.bill.amount), closeTo(11500, 0.01));
  });

  test('a plan bought after an earlier typed figure is added, and its row '
      'no longer counts on top after the save', () async {
    // Typed 30,000 on 1 Dec; a 90,000 purchase on 5 Dec, EMI over 12 from
    // 3 Jan. Before: O = 1,20,000, hold 90,000, due 30,000. Switch off with
    // 20,000: stored 1,10,000; the row is before the new stamp; hold
    // min(90,000, 1,10,000) = 90,000; due 20,000.
    final p = await seeded(
      [
        bank(),
        card(
          keyed: true,
          plans: [plan('pD', 90000, 12, DateTime(2027, 1, 3), sourceTxId: 'buyD')],
        ),
      ],
      txs: [buy('buyD', 90000, DateTime(2026, 12, 5, 10))],
    );
    expect(p.accountOutstanding(c(p)), 120000);
    expect(p.cardDue(c(p)), 30000);
    final e = await saveOff(p, 20000);
    expect(e, 90000);
    expect(p.accountOutstanding(c(p)), 110000);
    expect(p.cardDue(c(p)), 20000);
    expect(p.accountAvailable(c(p)), 90000);
  });

  test('a split purchase: the plan is added once, 20,000 due', () async {
    // A 90,000 purchase split 60,000 + 30,000 on 5 Dec, EMI from the
    // anchor. Stored 20,000 + 90,000; both parts before the stamp; hold
    // min(90,000, 1,10,000) = 90,000.
    final p = await seeded(
      [
        bank(),
        card(
          keyed: true,
          plans: [plan('pS', 90000, 12, DateTime(2027, 1, 3), sourceTxId: 's1')],
        ),
      ],
      txs: [
        buy('s1', 60000, DateTime(2026, 12, 5, 10), splitId: 'sp1'),
        buy('s1.b', 30000, DateTime(2026, 12, 5, 10), splitId: 'sp1'),
      ],
    );
    final e = await saveOff(p, 20000);
    expect(e, 90000);
    expect(p.cardDue(c(p)), 20000);
  });

  test('a plan whose purchase is dated after today adds nothing, and is '
      'held in full when its day comes', () async {
    // Purchase of 30,000 dated 20 Dec, EMI over 6 from 20 Jan. Added only
    // A's 75,000: stored 95,000, due 20,000. On 21 Dec the row counts
    // after the stamp: O = 1,25,000, hold min(30,000, 30,000) +
    // min(75,000, 95,000) = 1,05,000, due 20,000.
    final p = await seeded(
      [
        bank(),
        card(
          keyed: true,
          plans: [
            planA(),
            plan('pC', 30000, 6, DateTime(2027, 1, 20), sourceTxId: 'buyC'),
          ],
        ),
      ],
      txs: [buy('buyC', 30000, DateTime(2026, 12, 20, 10))],
    );
    final e = await saveOff(p, 20000);
    expect(e, 75000);
    expect(p.cardDue(c(p)), 20000);
    FinanceProvider.figuresClock = () => DateTime(2026, 12, 21, 12);
    await p.restoreAccount(c(p)); // a change, so the figures are worked again
    expect(p.accountOutstanding(c(p)), 125000);
    expect(p.cardDue(c(p)), 20000);
  });

  group('a plan whose purchase waits for review', () {
    // A: 75,000 left, no row. B: 30,000 over 6 from 3 Jan, made from a
    // 30,000 purchase on 8 Dec that waits for review. The bank's figure
    // without the EMI is 20,000; its whole figure 20,000 + 75,000 +
    // 30,000 = 1,25,000.
    Future<FinanceProvider> start() => seeded(
      [
        bank(),
        card(
          keyed: true,
          plans: [
            planA(),
            plan('pB', 30000, 6, DateTime(2027, 1, 3), sourceTxId: 'buyB'),
          ],
        ),
      ],
      txs: [buy('buyB', 30000, DateTime(2026, 12, 8, 10), pending: true)],
    );

    test('counts it at Save, since the bank figure already includes it', () async {
      final p = await start();
      expect(p.pendingTransactions.map((t) => t.id), ['buyB']);
      final e = await saveOff(p, 20000);
      // Coordinator's rule: B's purchase is dated before Save, so it counts.
      expect(e, 105000);
      // As the switch-on control while the row waits: due 50,000.
      expect(p.cardDue(c(p)), 50000);
    });

    test('the switch on, typed the whole 1,25,000: 20,000 due once the row '
        'is confirmed (the control)', () async {
      final p = await start();
      await p.restoreAccount(
        c(p).copyWith(manualBalance: 125000, manualBalanceAt: saveAt),
      );
      // While B's row waits, B holds nothing: hold min(75,000, 1,25,000)
      // = 75,000, due 50,000 (today's behaviour with the switch on).
      expect(p.cardDue(c(p)), 50000);
      await p.confirmAllPending();
      expect(p.pendingTransactions, isEmpty);
      // hold min(1,05,000, 1,25,000) = 1,05,000.
      expect(p.cardDue(c(p)), 20000);
    });

    test('the switch off, typed 20,000: due stays 20,000 once the row is '
        'confirmed', () async {
      final p = await start();
      await saveOff(p, 20000); // stored 20,000 + 1,05,000 = 1,25,000
      await p.confirmAllPending();
      expect(p.pendingTransactions, isEmpty);
      // The row is dated before the stamp, so B is held against S:
      // hold min(75,000 + 30,000, 1,25,000) = 1,05,000, due 20,000, as
      // with the switch on.
      expect(p.cardDue(c(p)), 20000);
      expect(p.cardEmiAboveOutstanding(c(p)), isFalse);
    });
  });

  test('a later alert with an available limit takes over after a '
      'switch-off save', () async {
    // Stored 95,000 at 08:00. At 09:00 a 500 spend with 1,04,500 available:
    // S = O = 2,00,000 − 1,04,500 = 95,500; hold min(75,000, 95,500) =
    // 75,000; due 20,500; net 1,00,000 − 20,500 = 79,500.
    final p = await seeded([bank(), card(keyed: true)]);
    await saveOff(p, 20000);
    expect(p.cardDue(c(p)), 20000);
    await p.restoreTransactions([
      Tx(
        id: 'alert1',
        type: TxType.expense,
        categoryId: 'shopping',
        amount: 500,
        note: '',
        date: DateTime(2026, 12, 10, 9),
        acctKey: key,
        balanceAfter: 104500,
      ),
    ]);
    expect(p.accountProvenance(c(p)).source, BalanceSource.alert);
    expect(p.accountOutstanding(c(p)), 95500);
    expect(p.cardDue(c(p)), 20500);
    expect(p.netWorth, 79500);
    expect(p.accountAvailable(c(p)), 104500);
  });
}
