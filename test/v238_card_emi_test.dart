import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:expense_tracker/models/account.dart';
import 'package:expense_tracker/models/emi_plan.dart';
import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/providers/settings_provider.dart';
import 'package:expense_tracker/screens/accounts_screen.dart';
import 'package:expense_tracker/screens/add_transaction_sheet.dart';
import 'package:expense_tracker/services/forward_series.dart';
import 'package:expense_tracker/services/safe_to_spend.dart';
import 'package:expense_tracker/services/upcoming_items.dart';
import 'package:expense_tracker/utils/format.dart';
import 'package:expense_tracker/widgets/balance_breakdown.dart';
import 'package:expense_tracker/widgets/emi_plan_editor.dart';

/// Card EMI plans (v2.3.8): the bill schedule, what each card figure takes
/// off, the card bill row, the Ahead series, storage and the screens. The
/// charges rows have their own file (v238_emi_charges_test.dart). Names,
/// amounts and merchants are invented.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // Mid-December 2026, noon: one bill of the plan below (first bill 3 Dec)
  // is billed.
  final clock = DateTime(2026, 12, 10, 12);

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    setCustomCategories(const []);
    setBuiltinOverrides(const {});
    FinanceProvider.figuresClock = () => clock;
  });
  tearDown(() => FinanceProvider.figuresClock = DateTime.now);

  /// A no-cost plan by default (equal shares); [worked] gives the bank's
  /// terms of the worked example: 15% a year, a ₹199 fee, 18% GST.
  EmiPlan plan({
    String id = 'p1',
    String label = 'Test phone',
    double principal = 90000,
    int months = 12,
    bool worked = false,
    double? rate,
    double? fee,
    DateTime? firstBill,
    String? sourceTxId,
    DateTime? chargedThrough,
    DateTime? setupDay,
  }) => EmiPlan(
    id: id,
    label: label,
    principal: principal,
    months: months,
    ratePct: rate ?? (worked ? 15 : 0),
    fee: fee ?? (worked ? 199 : 0),
    firstBill: firstBill ?? DateTime(2026, 12, 3),
    sourceTxId: sourceTxId,
    chargedThrough: chargedThrough,
    setupDay: setupDay ?? DateTime(2026, 11, 20),
  );

  final stamped = DateTime(2026, 12, 1);

  Account bank({double balance = 125000}) => Account(
    id: 'bank1',
    name: 'Test bank',
    type: AccountType.bank,
    keys: const {},
    manualBalance: balance,
    manualBalanceAt: stamped,
  );

  Account card({
    String id = 'card1',
    String name = 'Test card',
    double? owed = 90000,
    List<EmiPlan>? plans,
    int? dueDay,
    int? statementDay,
    DateTime? closedAt,
  }) => Account(
    id: id,
    name: name,
    type: AccountType.creditCard,
    // No bank numbers: a number no row uses reads as an emptied account.
    keys: const {},
    creditLimit: 200000,
    manualBalance: owed,
    manualBalanceAt: owed == null ? null : stamped,
    dueDay: dueDay,
    statementDay: statementDay,
    closedAt: closedAt,
    emiPlans: plans ?? [plan()],
  );

  Future<FinanceProvider> seeded(List<Account> accounts) async {
    SharedPreferences.setMockInitialValues({
      'accounts_v1': jsonEncode([for (final a in accounts) a.toJson()]),
    });
    final p = FinanceProvider();
    await p.load();
    return p;
  }

  group('schedule', () {
    test('the worked example, bill by bill (emiSchedule)', () {
      final p = plan(worked: true);
      final bills = emiSchedule(p);
      expect(bills, hasLength(12));
      expect(p.emi, closeTo(8123.25, 0.01));
      final first = bills.first;
      expect(first.date, DateTime(2026, 12, 3));
      expect(first.interest, closeTo(1125.00, 0.005));
      expect(first.principalPart, closeTo(6998.25, 0.01));
      expect(first.interestGst, closeTo(202.50, 0.005));
      expect(first.feeGst, closeTo(35.82, 0.005));
      expect(first.gst, closeTo(238.32, 0.01));
      expect(first.total, closeTo(8560.57, 0.01));
      expect(first.charges, closeTo(1562.32, 0.01));
      expect(bills[0].balanceAfter, closeTo(83001.75, 0.01));
      expect(bills[1].balanceAfter, closeTo(75916.02, 0.01));
      expect(bills[2].balanceAfter, closeTo(68741.72, 0.01));
      // 61,477.75 unrounded; the figure worked by hand rounds the
      // instalment first.
      expect(bills[3].balanceAfter, closeTo(61477.74, 0.02));
      expect(bills[1].charges, closeTo(1224.27, 0.02));
      expect(bills.last.balanceAfter, 0);
      expect(bills.last.fee, 0);
      expect(bills.last.total, closeTo(8141, 1));
      double sum(double Function(EmiBill) of) =>
          bills.fold(0.0, (s, b) => s + of(b));
      expect(sum((b) => b.principalPart), closeTo(90000, 0.001));
      expect(sum((b) => b.interest), closeTo(7479, 1));
      expect(sum((b) => b.gst), closeTo(1382, 1));
      expect(sum((b) => b.total), closeTo(99060, 1));
    });

    test('no interest: equal shares, GST only on the fee', () {
      final bills = plan(rate: 0, fee: 199).bills;
      expect(bills.first.emi, 7500);
      expect(bills.every((b) => b.interest == 0), isTrue);
      expect(bills.first.gst, closeTo(35.82, 0.001));
      expect(bills.skip(1).every((b) => b.gst == 0 && b.charges == 0), isTrue);
      expect(bills.last.balanceAfter, 0);
    });

    test('no fee: GST only on the interest', () {
      final first = plan(rate: 15, fee: 0).bills.first;
      expect(first.fee, 0);
      expect(first.feeGst, 0);
      expect(first.gst, closeTo(202.50, 0.005));
    });

    test('billed counts each bill date from its day on', () {
      final p = plan();
      expect(p.billed(DateTime(2026, 12, 2, 23, 59)), 0);
      expect(p.billed(DateTime(2026, 12, 3)), 1);
      expect(p.billed(DateTime(2026, 12, 3, 23, 59)), 1);
      expect(p.billed(DateTime(2027, 1, 2)), 1);
      expect(p.billed(DateTime(2027, 1, 3)), 2);
      expect(p.billed(DateTime(2027, 11, 3)), 12);
      expect(p.billed(DateTime(2030)), 12);
      expect(p.lastBill, DateTime(2027, 11, 3));
    });

    test('not billed yet is the balance after the bills billed', () {
      final p = plan(worked: true);
      expect(p.unbilled(DateTime(2026, 12, 1)), 90000);
      expect(p.unbilled(DateTime(2026, 12, 10)), closeTo(83001.75, 0.01));
      expect(p.monthsLeft(DateTime(2026, 12, 10)), 11);
      expect(p.isActive(DateTime(2027, 11, 2)), isTrue);
      final after = DateTime(2027, 11, 3);
      expect(p.unbilled(after), 0);
      expect(p.monthsLeft(after), 0);
      expect(p.isActive(after), isFalse);
    });

    test('an EMI already running: 4 bills past, 8 left', () {
      // First bill on 3 Sep: 3 Sep, Oct, Nov and Dec are billed by 10 Dec.
      final p = plan(worked: true, firstBill: DateTime(2026, 9, 3));
      expect(p.billed(clock), 4);
      expect(p.monthsLeft(clock), 8);
      expect(p.unbilled(clock), closeTo(61477.74, 0.02));
      // The fee sat in bill 1, long past.
      expect(p.bills.skip(4).every((b) => b.fee == 0), isTrue);
      expect(emiStatusFacts(p, clock), [
        '8 of 12 months left',
        '₹61,477.75 not billed yet',
      ]);
    });

    test('a 31st falls on short months and comes back after them', () {
      final p = plan(months: 4, firstBill: DateTime(2027, 1, 31));
      expect(p.billDate(2), DateTime(2027, 2, 28));
      expect(p.billDate(3), DateTime(2027, 3, 31));
      expect(p.billDate(4), DateTime(2027, 4, 30));
      expect(p.billed(DateTime(2027, 2, 27)), 1);
      expect(p.billed(DateTime(2027, 2, 28)), 2);
      final leap = plan(months: 2, firstBill: DateTime(2028, 1, 31));
      expect(leap.billDate(2), DateTime(2028, 2, 29));
    });

    test('the first bill defaults to the statement after the purchase', () {
      final withStatement = card(statementDay: 3);
      expect(
        emiDefaultFirstBill(withStatement, DateTime(2026, 11, 20, 15)),
        DateTime(2026, 12, 3),
      );
      // A purchase on statement day waits for the next one.
      expect(
        emiDefaultFirstBill(withStatement, DateTime(2026, 11, 3)),
        DateTime(2026, 12, 3),
      );
      // No statement day: a month after, a 31st on the month's last day.
      expect(
        emiDefaultFirstBill(card(), DateTime(2027, 1, 31)),
        DateTime(2027, 2, 28),
      );
    });
  });

  group('card figures', () {
    test('the worked example: due, not billed yet and net balance', () async {
      final p = await seeded([
        bank(),
        card(plans: [plan(worked: true)]),
      ]);
      final c = p.accountById('card1')!;
      expect(p.accountOutstanding(c), 90000);
      expect(p.cardEmiUnbilled(c), closeTo(83001.75, 0.01));
      expect(p.cardDue(c), closeTo(6998.25, 0.01));
      expect(p.cardOutstandingTotal, closeTo(6998.25, 0.01));
      expect(p.cardEmiUnbilledTotal, closeTo(83001.75, 0.01));
      expect(p.netWorth, closeTo(118001.75, 0.01));
      // The bank has blocked the whole amount: the limit left is unchanged.
      expect(p.accountAvailable(c), 110000);
    });

    test('a no-cost plan: ₹7,500 due, ₹82,500 not billed yet', () async {
      final p = await seeded([bank(), card()]);
      final c = p.accountById('card1')!;
      expect(p.cardEmiUnbilled(c), 82500);
      expect(p.cardDue(c), 7500);
      expect(p.cardOutstandingCount, 1);
      expect(p.activeCardEmiPlans, hasLength(1));
      expect(p.netWorth, 117500);
    });

    test('two cards add up their own due parts', () async {
      final p = await seeded([
        bank(),
        card(),
        card(
          id: 'card2',
          name: 'Other card',
          owed: 30000,
          plans: [plan(id: 'p2', principal: 24000, months: 6)],
        ),
      ]);
      // Card 2: ₹24,000 over 6, one billed, ₹20,000 not billed yet.
      expect(p.cardDue(p.accountById('card2')!), 10000);
      expect(p.cardOutstandingTotal, 17500);
      expect(p.cardEmiUnbilledTotal, 102500);
      expect(p.netWorth, 107500);
      expect(p.activeCardEmiPlans, hasLength(2));
    });

    test('a card with no known outstanding has no due or EMI figure', () async {
      final p = await seeded([bank(), card(owed: null)]);
      final c = p.accountById('card1')!;
      expect(p.accountOutstanding(c), isNull);
      expect(p.cardEmiUnbilled(c), isNull);
      expect(p.cardDue(c), isNull);
      expect(p.cardEmiUnbilledTotal, 0);
      expect(p.activeCardEmiPlans, isEmpty);
      expect(p.cardsMissingLimit, 1);
      expect(p.netWorth, 125000);
    });

    test('plans above the outstanding never make the card owe less than '
        'nothing', () async {
      final p = await seeded([bank(), card(owed: 50000)]);
      final c = p.accountById('card1')!;
      expect(p.cardEmiPlansUnbilled(c), 82500);
      expect(p.cardEmiUnbilled(c), 50000);
      expect(p.cardDue(c), 0);
      expect(p.cardOutstandingCount, 0);
      expect(p.netWorth, 125000);
    });

    test('a card in credit keeps its credit', () async {
      final p = await seeded([bank(), card(owed: -2000)]);
      final c = p.accountById('card1')!;
      expect(p.cardEmiUnbilled(c), 0);
      expect(p.cardDue(c), -2000);
      expect(p.cardCreditTotal, 2000);
      expect(p.netWorth, 127000);
    });

    test('a closed card counts nowhere', () async {
      final p = await seeded([bank(), card(closedAt: DateTime(2026, 12, 5))]);
      expect(p.cardEmiUnbilledTotal, 0);
      expect(p.activeCardEmiPlans, isEmpty);
      expect(p.netWorth, 125000);
    });

    test('a finished plan leaves nothing out and is not listed', () async {
      final p = await seeded([
        bank(),
        card(plans: [plan(firstBill: DateTime(2025, 1, 3))]),
      ]);
      final c = p.accountById('card1')!;
      expect(p.activeEmiPlans(c), isEmpty);
      expect(p.cardDue(c), 90000);
      expect(c.emiPlans, hasLength(1));
    });

    test(
      'deleting the plan puts the whole amount back; Undo restores',
      () async {
        final p = await seeded([
          bank(),
          card(plans: [plan(chargedThrough: DateTime(2026, 12, 3))]),
        ]);
        final gone = await p.deleteEmiPlan('card1', 'p1');
        expect(gone, isNotNull);
        final c = p.accountById('card1')!;
        expect(c.emiPlans, isEmpty);
        expect(p.cardDue(c), 90000);
        expect(p.netWorth, 35000);
        await p.saveEmiPlan('card1', gone!.plan, index: gone.index);
        expect(p.cardDue(p.accountById('card1')!), 7500);
        expect(
          p.accountById('card1')!.emiPlans.single.chargedThrough,
          DateTime(2026, 12, 3),
        );
        expect(p.netWorth, 117500);
      },
    );

    test('merging a card into another card takes its plans along', () async {
      final p = await seeded([
        bank(),
        card(),
        card(id: 'card2', name: 'Other card', owed: 0, plans: const []),
      ]);
      await p.mergeAccounts('card1', 'card2');
      expect(p.accountById('card2')!.emiPlans.single.id, 'p1');
    });

    test('moving the purchase row to another card moves its plan', () async {
      final p = await seeded([
        bank(),
        card(plans: [plan(sourceTxId: 'buy1')]),
        card(id: 'card2', name: 'Other card', owed: 0, plans: const []),
      ]);
      await p.restoreTransactions([
        Tx(
          id: 'buy1',
          type: TxType.expense,
          categoryId: 'shopping',
          amount: 90000,
          note: '',
          date: DateTime(2026, 11, 20),
        ),
      ]);
      await p.assignAccount('buy1', 'card1');
      await p.assignAccount('buy1', 'card2');
      expect(p.accountById('card1')!.emiPlans, isEmpty);
      expect(p.accountById('card2')!.emiPlans.single.sourceTxId, 'buy1');
      expect(p.emiPlanForTx('buy1')!.card.id, 'card2');
    });
  });

  group('card bill row', () {
    test('shows what is due now, not the EMI not billed yet', () async {
      final p = await seeded([bank(), card(dueDay: 20)]);
      final items = buildUpcomingItems(
        p,
        hits: const [],
        hidden: const {},
        now: clock,
      );
      expect(items.single.kind, UpcomingKind.cardBill);
      expect(items.single.amount, 7500);
    });

    test('no row when only EMI not billed yet is owed', () async {
      final p = await seeded([bank(), card(owed: 82500, dueDay: 20)]);
      expect(p.cardDue(p.accountById('card1')!), 0);
      final items = buildUpcomingItems(
        p,
        hits: const [],
        hidden: const {},
        now: clock,
      );
      expect(items, isEmpty);
    });
  });

  group('Ahead series', () {
    ForwardSeries series(FinanceProvider p, {int days = 70}) =>
        buildForwardSeries(
          p,
          patterns: const [],
          hidden: const {},
          now: clock,
          to: DateTime(clock.year, clock.month, clock.day + days),
        );

    List<ForwardItem> emiItems(ForwardSeries s) => [
      for (final d in s.days)
        for (final i in d.items)
          if (i.bill.emiPlanId != null) i,
    ];

    test('each bill lands on its date for its whole total', () async {
      final worked = plan(worked: true);
      final p = await seeded([
        bank(),
        card(plans: [worked]),
      ]);
      final s = series(p);
      final items = emiItems(s);
      // 3 Jan and 3 Feb 2027: inside 70 days; 3 Dec is billed already.
      expect(
        [for (final i in items) i.bill.due],
        [DateTime(2027, 1, 3), DateTime(2027, 2, 3)],
      );
      expect(items[0].bill.amount, closeTo(worked.bills[1].total, 1e-6));
      expect(items[1].bill.amount, closeTo(worked.bills[2].total, 1e-6));
      expect(items.first.bill.label, 'Test phone EMI · Test card');
      expect(
        s.cardEmi,
        closeTo(worked.bills[1].total + worked.bills[2].total, 0.001),
      );
      // Never counted as spending.
      expect(s.spendSubscriptions, 0);
      expect(s.spendReminders, 0);
    });

    test('none on or before today, none past the plan end', () async {
      final p = await seeded([
        bank(),
        card(
          plans: [
            // Billed today: already in net balance.
            plan(id: 'today', firstBill: DateTime(2026, 12, 10), months: 2),
            // Bills 3 Nov, 3 Dec and 3 Jan: only 3 Jan is ahead.
            plan(id: 'ending', firstBill: DateTime(2026, 11, 3), months: 3),
          ],
        ),
      ]);
      final items = emiItems(series(p));
      expect(
        [for (final i in items) (i.bill.emiPlanId, i.bill.due)],
        [('ending', DateTime(2027, 1, 3)), ('today', DateTime(2027, 1, 10))],
      );
    });

    test('an EMI already running shows only its bills to come', () async {
      final running = plan(worked: true, firstBill: DateTime(2026, 9, 3));
      final p = await seeded([
        bank(),
        card(plans: [running]),
      ]);
      final items = emiItems(series(p, days: 30));
      expect(items.single.bill.due, DateTime(2027, 1, 3));
      expect(items.single.bill.amount, closeTo(running.bills[4].total, 1e-6));
    });

    test(
      'while the plans are above the outstanding, the steps follow Due',
      () async {
        // ₹82,500 not billed against ₹78,000 owed: Due is held at 0 until
        // the 3 Jan bill brings the plan to ₹75,000, then ₹3,000 is due.
        final p = await seeded([bank(), card(owed: 78000)]);
        final items = emiItems(series(p));
        expect(
          [for (final i in items) i.bill.amount],
          [closeTo(3000, 1e-6), closeTo(7500, 1e-6)],
        );
        // In credit, or the plans far above the outstanding: no step.
        for (final owed in [-2000.0, 20000.0]) {
          final q = await seeded([bank(), card(owed: owed)]);
          expect(emiItems(series(q)), isEmpty, reason: '$owed');
        }
      },
    );

    test('not in the bills the monthly budget counts', () async {
      final p = await seeded([bank(), card()]);
      expect(
        billsDue(
          p,
          patterns: const [],
          hidden: const {},
          from: clock,
          to: DateTime(2027, 3, 1),
          now: clock,
        ),
        isEmpty,
      );
    });

    test('a card with no known outstanding adds no bills', () async {
      final p = await seeded([bank(), card(owed: null)]);
      expect(emiItems(series(p)), isEmpty);
    });
  });

  group('storage', () {
    test('an account round-trips its plans', () {
      final a = card(
        plans: [
          plan(
            worked: true,
            sourceTxId: 'buy1',
            chargedThrough: DateTime(2027, 2, 3),
          ),
        ],
      );
      final back = Account.fromJson(
        jsonDecode(jsonEncode(a.toJson())) as Map<String, dynamic>,
      );
      final p = back.emiPlans.single;
      expect(p.id, 'p1');
      expect(p.label, 'Test phone');
      expect(p.principal, 90000);
      expect(p.months, 12);
      expect(p.ratePct, 15);
      expect(p.fee, 199);
      expect(p.gstPct, 18);
      expect(p.firstBill, DateTime(2026, 12, 3));
      expect(p.sourceTxId, 'buy1');
      expect(p.chargedThrough, DateTime(2027, 2, 3));
      expect(p.setupDay, DateTime(2026, 11, 20));
      // No plans, no key: older JSON stays as it was.
      expect(card(plans: const []).toJson().containsKey('emiPlans'), isFalse);
    });

    test('an unreadable plan is dropped, never the account', () async {
      final json = card().toJson();
      Map<String, Object?> good(Map<String, Object?> change) => {
        'id': 'x',
        'principal': 1000,
        'months': 4,
        'firstBill': '2026-12-03',
        'setupDay': '2026-11-20',
        ...change,
      };
      json['emiPlans'] = [
        ...json['emiPlans'] as List,
        good({'id': 'bad1', 'principal': 'lots'}),
        good({'id': 'bad2', 'months': 1}),
        good({'id': 'bad3', 'firstBill': null}),
        good({'id': 'bad4', 'ratePct': 99}),
        good({'id': 'bad5', 'gstPct': -1}),
        good({'id': 'bad6', 'fee': -5}),
        good({'id': 'bad7', 'chargedThrough': 'soon'}),
        good({'id': 'bad8', 'setupDay': null}),
        good({'id': 'bad9', 'setupDay': 'someday'}),
        'not a plan',
      ];
      SharedPreferences.setMockInitialValues({
        'accounts_v1': jsonEncode([bank().toJson(), json]),
      });
      final p = FinanceProvider();
      await p.load();
      expect(p.accounts, hasLength(2));
      expect([for (final x in p.accountById('card1')!.emiPlans) x.id], ['p1']);
      expect(p.netWorth, 117500);
    });

    test('a plan with no terms stored reads as no-cost with 18% GST; one '
        'with no setup day is dropped', () {
      final stored = {
        'id': 'p9',
        'principal': 1200,
        'months': 3,
        'firstBill': '2026-12-03',
        'setupDay': '2026-11-20',
      };
      final p = EmiPlan.tryFromJson(stored)!;
      expect(p.ratePct, 0);
      expect(p.fee, 0);
      expect(p.gstPct, 18);
      expect(p.chargedThrough, isNull);
      expect(EmiPlan.tryFromJson({...stored}..remove('setupDay')), isNull);
    });

    test('a backup carries plans through export and restore', () async {
      final source = await seeded([
        bank(),
        card(
          plans: [plan(worked: true, chargedThrough: DateTime(2026, 12, 3))],
        ),
      ]);
      final data = jsonDecode(jsonEncode(source.exportData())) as Map;
      expect(data['version'], 38);
      SharedPreferences.setMockInitialValues({});
      final target = FinanceProvider();
      await target.load();
      await target.importData(Map<String, dynamic>.from(data), replace: true);
      final restored = target.accountById('card1')!.emiPlans.single;
      expect(restored.label, 'Test phone');
      expect(restored.ratePct, 15);
      expect(restored.chargedThrough, DateTime(2026, 12, 3));
      expect(target.netWorth, closeTo(118001.75, 0.01));
    });

    test('a backup from before plans restores with none', () async {
      final source = await seeded([bank(), card(plans: const [])]);
      final data = Map<String, dynamic>.from(
        jsonDecode(jsonEncode(source.exportData())) as Map,
      )..['version'] = 36;
      SharedPreferences.setMockInitialValues({});
      final target = FinanceProvider();
      await target.load();
      await target.importData(data, replace: true);
      expect(target.accountById('card1')!.emiPlans, isEmpty);
      expect(target.netWorth, 35000);
    });
  });

  group('screens', () {
    Widget host(FinanceProvider p, void Function(BuildContext) onOpen) =>
        MultiProvider(
          providers: [
            ChangeNotifierProvider.value(value: p),
            ChangeNotifierProvider(create: (_) => SettingsProvider()..load()),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => Center(
                  child: ElevatedButton(
                    onPressed: () => onOpen(context),
                    child: const Text('open'),
                  ),
                ),
              ),
            ),
          ),
        );

    Future<void> openBreakdown(WidgetTester tester, FinanceProvider p) async {
      tester.view.physicalSize = const Size(900, 1800);
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(host(p, (c) => showBalanceBreakdownSheet(c, p)));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
    }

    testWidgets('breakdown shows the EMI row for one plan', (tester) async {
      final p = await tester.runAsync(() => seeded([bank(), card()]));
      await openBreakdown(tester, p!);
      expect(
        find.text('Card EMI not billed yet (not in net balance)'),
        findsOneWidget,
      );
      expect(find.text(fmtMoney(82500)), findsOneWidget);
      expect(find.text('−${fmtMoney(7500)}'), findsOneWidget);
      expect(find.text(fmtMoney(117500)), findsOneWidget);
    });

    testWidgets('breakdown keeps one label for two plans', (tester) async {
      final p = await tester.runAsync(
        () => seeded([
          bank(),
          card(
            plans: [
              plan(),
              plan(id: 'p2', label: 'Test fridge'),
            ],
          ),
        ]),
      );
      await openBreakdown(tester, p!);
      expect(
        find.text('Card EMI not billed yet (not in net balance)'),
        findsOneWidget,
      );
      // ₹1,65,000 of plans, held at the card's ₹90,000 outstanding.
      expect(find.text(fmtMoney(90000)), findsOneWidget);
    });

    testWidgets('breakdown has no EMI row without a plan', (tester) async {
      final p = await tester.runAsync(
        () => seeded([bank(), card(plans: const [])]),
      );
      await openBreakdown(tester, p!);
      expect(find.textContaining('Card EMI'), findsNothing);
    });

    TextField field(WidgetTester tester, String key) =>
        tester.widget<TextField>(find.byKey(ValueKey(key)));

    testWidgets('the editor fills in, works the bills out and checks fields', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(900, 2400);
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.reset);
      final p = await tester.runAsync(
        () => seeded([bank(), card(plans: const [], statementDay: 3)]),
      );
      await tester.pumpWidget(
        host(
          p!,
          (c) => showEmiPlanEditor(
            c,
            card: p.accountById('card1')!,
            label: 'Test phone',
            amount: 90000,
            purchaseDate: DateTime(2026, 11, 20),
            sourceTxId: 'buy1',
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      expect(find.text('New EMI plan'), findsOneWidget);
      expect(field(tester, 'emi-label').controller!.text, 'Test phone');
      expect(field(tester, 'emi-amount').controller!.text, '90000');
      expect(field(tester, 'emi-gst').controller!.text, '18');
      expect(find.text(fmtDate(DateTime(2026, 12, 3))), findsOneWidget);
      expect(
        find.text(
          'For an EMI already running, pick the date of its first '
          'bill.',
        ),
        findsOneWidget,
      );
      expect(find.text('Enter the months'), findsOneWidget);

      // Months takes digits only; an invalid field names itself in the
      // footer, so Save is never grey without a reason.
      await tester.enterText(find.byKey(const ValueKey('emi-months')), '1x');
      await tester.pump();
      expect(field(tester, 'emi-months').controller!.text, '1');
      expect(find.text('Enter 2 till 60 months'), findsOneWidget);
      expect(find.text('Fix the field marked in red'), findsOneWidget);
      await tester.enterText(find.byKey(const ValueKey('emi-months')), '12');
      await tester.pump();
      expect(find.text('Enter the interest a year, 0 if none'), findsOneWidget);
      await tester.enterText(find.byKey(const ValueKey('emi-rate')), '99');
      await tester.pump();
      expect(find.text('Enter 0 till 60'), findsOneWidget);
      await tester.enterText(find.byKey(const ValueKey('emi-fee')), '-1');
      await tester.pump();
      expect(find.text('Enter 0 or more, or leave it blank'), findsOneWidget);
      await tester.enterText(find.byKey(const ValueKey('emi-gst')), '41');
      await tester.pump();
      expect(find.text('Enter 0 till 40'), findsOneWidget);
      await tester.enterText(find.byKey(const ValueKey('emi-gst')), '18');
      await tester.enterText(
        find.byKey(const ValueKey('emi-amount')),
        '2000000000000',
      );
      await tester.pump();
      expect(find.text('Enter a smaller amount'), findsOneWidget);
      await tester.enterText(find.byKey(const ValueKey('emi-amount')), '90000');
      await tester.enterText(find.byKey(const ValueKey('emi-rate')), '15');
      await tester.enterText(find.byKey(const ValueKey('emi-fee')), '199');
      // The GST hint shows only while the figure is not 18.
      await tester.enterText(find.byKey(const ValueKey('emi-gst')), '12');
      await tester.pump();
      expect(find.text('Usually 18%'), findsOneWidget);
      await tester.enterText(find.byKey(const ValueKey('emi-gst')), '18');
      await tester.pump();
      expect(find.text('Usually 18%'), findsNothing);
      expect(find.text('Processing fee (optional)'), findsOneWidget);

      expect(find.text('₹8,123 + GST on interest'), findsOneWidget);
      expect(find.text('₹8,561'), findsOneWidget);
      expect(find.text('Interest, fee and GST in all'), findsOneWidget);
      expect(find.text('₹9,060'), findsOneWidget);
      // One line where it fits, else a line each (the test font is wide).
      expect(find.textContaining('11 of 12 months left'), findsOneWidget);
      expect(find.textContaining('₹83,001.75 not billed yet'), findsOneWidget);
      // The first bill (3 Dec) is before today (10 Dec): one sentence says
      // both.
      expect(
        find.text(
          "The app adds each bill's interest, fee and GST as spending on "
          'its bill date. Bills before today are not added.',
        ),
        findsOneWidget,
      );
      expect(find.textContaining('from today on'), findsNothing);
      expect(
        find.bySemanticsLabel(
          'First bill on, ${fmtDate(DateTime(2026, 12, 3))}. For an EMI '
          'already running, pick the date of its first bill.',
        ),
        findsOneWidget,
      );

      // Every bill: the first one past and marked Billed, then the totals.
      final every = find.byKey(const ValueKey('emi-every-bill'));
      await tester.ensureVisible(every);
      await tester.tap(every);
      await tester.pumpAndSettle();
      expect(find.text('Every bill'), findsOneWidget);
      expect(find.text('Billed'), findsOneWidget);
      expect(
        find.text(
          joinFacts(['EMI ₹8,123 (interest ₹1,125)', 'GST ₹238', 'fee ₹199']),
        ),
        findsOneWidget,
      );
      expect(find.text('Not billed after this ₹83,002'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Cost in all'),
        300,
        scrollable: find.descendant(
          of: find.byType(DraggableScrollableSheet),
          matching: find.byType(Scrollable),
        ),
      );
      expect(find.text('₹99,060'), findsOneWidget);
      Navigator.of(tester.element(find.text('Cost in all'))).pop();
      await tester.pumpAndSettle();

      await tester.tap(find.widgetWithText(FilledButton, 'Create'));
      await tester.pumpAndSettle();
      final saved = p.accountById('card1')!.emiPlans.single;
      expect(saved.principal, 90000);
      expect(saved.months, 12);
      expect(saved.ratePct, 15);
      expect(saved.fee, 199);
      expect(saved.gstPct, 18);
      expect(saved.firstBill, DateTime(2026, 12, 3));
      expect(saved.sourceTxId, 'buy1');
      expect(saved.setupDay, DateTime(2026, 12, 10));
      expect(saved.chargedThrough, isNull);
      // Bill 1 (3 Dec) was before the setup day: never recorded.
      expect(p.transactions.where((t) => t.emiPlanId != null), isEmpty);
    });

    testWidgets('a bill dated today is recorded on save', (tester) async {
      tester.view.physicalSize = const Size(900, 2400);
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.reset);
      // Statement on the 10th: the first bill after a 20 Nov purchase is
      // today, 10 Dec.
      final p = await tester.runAsync(
        () => seeded([bank(), card(plans: const [], statementDay: 10)]),
      );
      await tester.pumpWidget(
        host(
          p!,
          (c) => showEmiPlanEditor(
            c,
            card: p.accountById('card1')!,
            label: 'Test phone',
            amount: 90000,
            purchaseDate: DateTime(2026, 11, 20),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const ValueKey('emi-months')), '12');
      await tester.enterText(find.byKey(const ValueKey('emi-rate')), '15');
      await tester.enterText(find.byKey(const ValueKey('emi-fee')), '199');
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, 'Create'));
      await tester.pumpAndSettle();
      final row = p.transactions.singleWhere((t) => t.emiPlanId != null);
      expect(row.date, DateTime(2026, 12, 10));
      expect(row.amount, closeTo(1562.32, 0.01));
      expect(
        find.text('Added Test phone EMI charges ${fmtMoney(row.amount)}'),
        findsOneWidget,
      );
    });

    testWidgets('the worked-out amounts end on one edge when narrow', (
      tester,
    ) async {
      // 320dp wide, text at 1.3.
      tester.view.physicalSize = const Size(640, 3000);
      tester.view.devicePixelRatio = 2;
      tester.platformDispatcher.textScaleFactorTestValue = 1.3;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final p = await tester.runAsync(
        () => seeded([bank(), card(plans: const [])]),
      );
      await tester.pumpWidget(
        host(
          p!,
          (c) => showEmiPlanEditor(
            c,
            card: p.accountById('card1')!,
            label: 'Test phone',
            amount: 90000,
            purchaseDate: DateTime(2026, 11, 20),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const ValueKey('emi-months')), '12');
      await tester.enterText(find.byKey(const ValueKey('emi-rate')), '15');
      await tester.enterText(find.byKey(const ValueKey('emi-fee')), '199');
      await tester.pump();
      final edges = {
        for (final amount in ['₹8,123 + GST on interest', '₹8,561', '₹9,060'])
          tester.getTopRight(find.text(amount)).dx,
      };
      expect(edges, hasLength(1));
      // The long one sits on its own line, still at the right edge.
      final each = tester.widget<Text>(find.text('₹8,123 + GST on interest'));
      expect(each.textAlign, TextAlign.end);
    });

    testWidgets('saving an edit never marks a due bill handled', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(900, 2400);
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.reset);
      // Set up on 20 Nov; bill 1 (3 Dec) is due and has no row yet.
      final p = await tester.runAsync(
        () => seeded([
          bank(),
          card(plans: [plan(worked: true)]),
        ]),
      );
      await tester.pumpWidget(
        host(
          p!,
          (c) => showEmiPlanEditor(
            c,
            card: p.accountById('card1')!,
            existing: p.accountById('card1')!.emiPlans.single,
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('emi-label')),
        'Test phone 2',
      );
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, 'Save'));
      await tester.pumpAndSettle();
      final rows = p.transactions.where((t) => t.emiPlanId != null).toList();
      expect(rows.single.date, DateTime(2026, 12, 3));
      expect(
        p.accountById('card1')!.emiPlans.single.chargedThrough,
        DateTime(2026, 12, 3),
      );
    });

    testWidgets('a run while the editor is open keeps its date on save', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(900, 2400);
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.reset);
      final p = await tester.runAsync(
        () => seeded([
          bank(),
          card(plans: [plan(worked: true)]),
        ]),
      );
      await tester.pumpWidget(
        host(
          p!,
          (c) => showEmiPlanEditor(
            c,
            card: p.accountById('card1')!,
            existing: p.accountById('card1')!.emiPlans.single,
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      // A run lands while the sheet is open and records bill 1.
      await tester.runAsync(() => p.postDueEmiCharges(clock));
      await tester.enterText(
        find.byKey(const ValueKey('emi-label')),
        'Test phone 2',
      );
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, 'Save'));
      await tester.pumpAndSettle();
      expect(
        p.accountById('card1')!.emiPlans.single.chargedThrough,
        DateTime(2026, 12, 3),
      );
      expect(p.transactions.where((t) => t.emiPlanId != null), hasLength(1));
    });

    testWidgets('a plan for an EMI already running, from the card alone', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(900, 2400);
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.reset);
      final p = await tester.runAsync(
        () => seeded([bank(), card(plans: const [])]),
      );
      await tester.pumpWidget(
        host(p!, (c) => showEmiPlanEditor(c, card: p.accountById('card1')!)),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('emi-label')),
        'Test sofa',
      );
      await tester.enterText(find.byKey(const ValueKey('emi-amount')), '90000');
      await tester.enterText(find.byKey(const ValueKey('emi-months')), '12');
      await tester.enterText(find.byKey(const ValueKey('emi-rate')), '15');
      await tester.enterText(find.byKey(const ValueKey('emi-fee')), '199');
      await tester.pump();

      // The picker reaches back six years; typed in, the first bill is 3
      // Sep, four bills ago.
      await tester.tap(find.byKey(const ValueKey('emi-first-bill')));
      await tester.pumpAndSettle();
      final picker = tester.widget<DatePickerDialog>(
        find.byType(DatePickerDialog),
      );
      expect(picker.firstDate.year, lessThanOrEqualTo(clock.year - 6));
      await tester.tap(find.byIcon(Icons.edit_outlined));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.descendant(
          of: find.byType(DatePickerDialog),
          matching: find.byType(TextField),
        ),
        '09/03/2026',
      );
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
      expect(find.text(fmtDate(DateTime(2026, 9, 3))), findsOneWidget);
      expect(find.textContaining('8 of 12 months left'), findsOneWidget);
      expect(find.textContaining('₹61,477.75 not billed yet'), findsOneWidget);
      expect(
        find.textContaining('Bills before today are not added.'),
        findsOneWidget,
      );

      final every = find.byKey(const ValueKey('emi-every-bill'));
      await tester.ensureVisible(every);
      await tester.tap(every);
      await tester.pumpAndSettle();
      expect(find.text('Billed'), findsNWidgets(4));
      Navigator.of(tester.element(find.text('Every bill'))).pop();
      await tester.pumpAndSettle();

      await tester.tap(find.widgetWithText(FilledButton, 'Create'));
      await tester.pumpAndSettle();
      final saved = p.accountById('card1')!.emiPlans.single;
      expect(saved.sourceTxId, isNull);
      expect(saved.setupDay, DateTime(2026, 12, 10));
      expect(saved.chargedThrough, isNull);
      expect(p.cardEmiUnbilled(p.accountById('card1')!), closeTo(61477.74, 1));
      // Its past bills stay as they were: no row for any of them.
      expect(p.transactions, isEmpty);
    });

    testWidgets('the row action makes a plan, then opens it', (tester) async {
      tester.view.physicalSize = const Size(900, 2400);
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.reset);
      final p = await tester.runAsync(() async {
        final p = await seeded([bank(), card(plans: const [])]);
        await p.restoreTransactions([
          Tx(
            id: 'buy1',
            type: TxType.expense,
            categoryId: 'shopping',
            amount: 90000,
            note: '',
            payee: 'Sample Electronics',
            date: DateTime(2026, 11, 20, 15),
          ),
        ]);
        await p.assignAccount('buy1', 'card1');
        return p;
      });
      Tx row() => p!.transactions.single;
      await tester.pumpWidget(
        host(p!, (c) => showAddTransactionSheet(c, existing: row())),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      final action = find.byKey(const ValueKey('tx-emi'));
      await tester.ensureVisible(action);
      await tester.pumpAndSettle();
      expect(find.text('Pay in instalments (EMI)'), findsOneWidget);
      await tester.tap(action);
      await tester.pumpAndSettle();
      expect(find.text('New EMI plan'), findsOneWidget);
      expect(field(tester, 'emi-label').controller!.text, 'Sample Electronics');
      await tester.enterText(find.byKey(const ValueKey('emi-months')), '12');
      await tester.enterText(find.byKey(const ValueKey('emi-rate')), '0');
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, 'Create'));
      await tester.pumpAndSettle();
      expect(p.emiPlanForTx('buy1')!.plan.principal, 90000);
      // A change closes the row's sheet, as a split does.
      expect(find.text('Edit transaction'), findsNothing);

      // The same row now opens the plan it made.
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(action);
      await tester.pumpAndSettle();
      expect(find.text('Open EMI plan'), findsOneWidget);
      await tester.tap(action);
      await tester.pumpAndSettle();
      expect(find.text('Edit EMI plan'), findsOneWidget);
      expect(p.accountById('card1')!.emiPlans, hasLength(1));

      // ⋮ deletes it; the sheet closes and the Undo waits on the page.
      await tester.tap(find.byTooltip('EMI plan actions'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete EMI plan'));
      await tester.pumpAndSettle();
      expect(p.accountById('card1')!.emiPlans, isEmpty);
      expect(find.text('Edit transaction'), findsNothing);
      expect(
        find.text('Deleted EMI plan "Sample Electronics"'),
        findsOneWidget,
      );
      await tester.tap(find.text('Undo'));
      await tester.pumpAndSettle();
      expect(p.emiPlanForTx('buy1'), isNotNull);
    });

    testWidgets('a charges row opens its plan while the plan exists', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(900, 2400);
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.reset);
      final p = await tester.runAsync(() async {
        final p = await seeded([
          bank(),
          card(plans: [plan(worked: true)]),
        ]);
        await p.postDueEmiCharges(clock);
        return p;
      });
      Tx row() => p!.transactions.singleWhere((t) => t.emiPlanId != null);
      await tester.pumpWidget(
        host(p!, (c) => showAddTransactionSheet(c, existing: row())),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      final action = find.byKey(const ValueKey('tx-emi'));
      await tester.ensureVisible(action);
      await tester.pumpAndSettle();
      expect(find.text('Open EMI plan'), findsOneWidget);
      expect(find.text('Pay in instalments (EMI)'), findsNothing);
      await tester.tap(action);
      await tester.pumpAndSettle();
      expect(find.text('Edit EMI plan'), findsOneWidget);
      // Saved from its charges row, the plan (made from the card, with no
      // purchase row) still has no source row.
      await tester.tap(find.widgetWithText(FilledButton, 'Save'));
      await tester.pumpAndSettle();
      expect(p.accountById('card1')!.emiPlans.single.sourceTxId, isNull);
      expect(find.text('Edit transaction'), findsNothing);

      // Plan gone: no button at all.
      await tester.runAsync(() => p.deleteEmiPlan('card1', 'p1'));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('tx-emi')), findsNothing);
    });

    testWidgets('Undo of moving a purchase row brings its plan back', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(900, 2400);
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.reset);
      final p = await tester.runAsync(() async {
        SharedPreferences.setMockInitialValues({
          'accounts_v1': jsonEncode([
            bank().toJson(),
            // The row comes from a bank alert: its key is the alert's.
            Account(
              id: 'card1',
              name: 'Test card',
              type: AccountType.creditCard,
              keys: const {'TCARD:1234'},
              creditLimit: 200000,
              manualBalance: 90000,
              manualBalanceAt: stamped,
              emiPlans: [plan(sourceTxId: 'buy1')],
            ).toJson(),
            card(
              id: 'card2',
              name: 'Other card',
              owed: 0,
              plans: const [],
            ).toJson(),
          ]),
        });
        final p = FinanceProvider();
        await p.load();
        await p.restoreTransactions([
          Tx(
            id: 'buy1',
            type: TxType.expense,
            categoryId: 'shopping',
            amount: 90000,
            note: '',
            payee: 'Sample Electronics',
            date: DateTime(2026, 11, 20, 15),
            source: TxSource.sms,
            acctKey: 'TCARD:1234',
          ),
        ]);
        return p;
      });
      await tester.pumpWidget(
        host(
          p!,
          (c) => showAddTransactionSheet(c, existing: p.transactions.single),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Test card').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Other card').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save changes'));
      await tester.pumpAndSettle();
      expect(p.accountById('card2')!.emiPlans.single.sourceTxId, 'buy1');
      await tester.tap(find.text('Undo'));
      await tester.pumpAndSettle();
      expect(p.accountById('card1')!.emiPlans.single.sourceTxId, 'buy1');
      expect(p.accountById('card2')!.emiPlans, isEmpty);
    });

    testWidgets('a card with no known outstanding still lists its plans', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(900, 2400);
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.reset);
      final p = await tester.runAsync(() => seeded([card(owed: null)]));
      final s = await tester.runAsync(() async {
        final s = SettingsProvider();
        await s.load();
        await s.setAccountExpanded('card1', true);
        return s;
      });
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider.value(value: p!),
            ChangeNotifierProvider.value(value: s!),
          ],
          child: MaterialApp(
            home: Scaffold(body: AccountsScreen(onViewAccount: (_) {})),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('EMI plans'), findsOneWidget);
      expect(find.byKey(const ValueKey('emi-plan-p1')), findsOneWidget);
      expect(find.text('Add EMI plan'), findsOneWidget);
    });
  });

  group('card lines', () {
    test('the open card names the whole outstanding', () async {
      final p = await seeded([bank(), card()]);
      expect(
        cardEmiWholeLine(p, p.accountById('card1')!),
        '${fmtMoney(90000)} in all with EMI not billed yet',
      );
      expect(cardEmiCappedLine(p, p.accountById('card1')!), isNull);
    });

    test('plans above the outstanding ask about a typed figure', () async {
      final p = await seeded([bank(), card(owed: 50000)]);
      expect(cardEmiWholeLine(p, p.accountById('card1')!), isNull);
      expect(
        cardEmiCappedLine(p, p.accountById('card1')!),
        'The ${fmtMoney(50000)} set for this card is lower than its '
        '${fmtMoney(82500)} EMI not billed yet. If you typed it without the '
        'EMI, add it in Set outstanding.',
      );
    });

    test('a spend after a figure typed without the EMI still counts', () async {
      // ₹50,000 typed, ₹82,500 not billed: Due was held at 0. A later
      // ₹10,000 spend on the card must show.
      final p = await seeded([bank(), card(owed: 50000)]);
      await p.restoreTransactions([
        Tx(
          id: 'spend1',
          type: TxType.expense,
          categoryId: 'shopping',
          amount: 10000,
          note: '',
          date: DateTime(2026, 12, 5),
        ),
      ]);
      await p.assignAccount('spend1', 'card1');
      final c = p.accountById('card1')!;
      expect(p.cardDue(c), 10000);
      expect(p.netWorth, 115000);
      expect(cardEmiCappedLine(p, c), contains(fmtMoney(50000)));
    });

    test('a refund after the bill is paid, while the card still owes, is '
        'not credit', () async {
      // Typed with the EMI: ₹90,000 in all, ₹7,500 due. The bill is paid,
      // then ₹5,000 comes back: the card still owes ₹77,500, so nothing is
      // due and nothing is credit (v238_emi_hold_test has the rest).
      final p = await seeded([bank(), card()]);
      await p.restoreTransactions([
        Tx(
          id: 'pay1',
          type: TxType.income,
          categoryId: kCardPaymentCategoryId,
          amount: 7500,
          note: '',
          date: DateTime(2026, 12, 6),
        ),
        Tx(
          id: 'back1',
          type: TxType.income,
          categoryId: 'other_income',
          amount: 5000,
          note: '',
          date: DateTime(2026, 12, 7),
        ),
      ]);
      await p.assignAccount('pay1', 'card1');
      await p.assignAccount('back1', 'card1');
      final c = p.accountById('card1')!;
      expect(p.cardDue(c), 0);
      expect(p.cardCreditTotal, 0);
      expect(p.cardOutstandingTotal, 0);
      expect(p.netWorth, 125000);
    });

    test('no line without an active plan', () async {
      final p = await seeded([bank(), card(plans: const [])]);
      expect(cardEmiWholeLine(p, p.accountById('card1')!), isNull);
    });

    Future<FinanceProvider> openSetOutstanding(
      WidgetTester tester,
      double owed,
    ) async {
      tester.view.physicalSize = const Size(900, 2000);
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.reset);
      final p = await tester.runAsync(() => seeded([bank(), card(owed: owed)]));
      await tester.pumpWidget(
        ChangeNotifierProvider.value(
          value: p!,
          child: MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (c) => ElevatedButton(
                  onPressed: () =>
                      showSetBalanceDialog(c, p.accountById('card1')!),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      return p;
    }

    testWidgets('Set outstanding asks to include the EMI only when the '
        'figure left it out', (tester) async {
      await openSetOutstanding(tester, 50000);
      expect(
        find.text(
          'Now ${fmtMoney(50000)} in all\n'
          '${fmtMoney(50000)} of it EMI not billed yet\n'
          'Set by you on 1 Dec\n'
          'Include the ${fmtMoney(82500)} EMI not billed yet.',
        ),
        findsOneWidget,
      );
    });

    testWidgets('the capped line opens Set outstanding', (tester) async {
      tester.view.physicalSize = const Size(900, 2400);
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.reset);
      final p = await tester.runAsync(() => seeded([card(owed: 50000)]));
      final s = await tester.runAsync(() async {
        final s = SettingsProvider();
        await s.load();
        await s.setAccountExpanded('card1', true);
        return s;
      });
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider.value(value: p!),
            ChangeNotifierProvider.value(value: s!),
          ],
          child: MaterialApp(
            home: Scaffold(body: AccountsScreen(onViewAccount: (_) {})),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final line = find.byKey(const ValueKey('card-emi-capped'));
      expect(tester.getSize(line).height, greaterThanOrEqualTo(48));
      await tester.tap(line);
      await tester.pumpAndSettle();
      expect(find.text('Set outstanding'), findsOneWidget);
    });

    testWidgets('Set outstanding names the whole figure and its EMI', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(900, 2000);
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.reset);
      final p = await tester.runAsync(() => seeded([bank(), card()]));
      await tester.pumpWidget(
        ChangeNotifierProvider.value(
          value: p!,
          child: MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (c) => ElevatedButton(
                  onPressed: () =>
                      showSetBalanceDialog(c, p.accountById('card1')!),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(
        find.text(
          'Now ${fmtMoney(90000)} in all\n'
          '${fmtMoney(82500)} of it EMI not billed yet\n'
          'Set by you on 1 Dec',
        ),
        findsOneWidget,
      );
      expect(find.textContaining('Include the'), findsNothing);
      await tester.enterText(find.byType(TextField), '91000');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(
        find.text('Test card outstanding set to ${fmtMoney(91000)} in all'),
        findsOneWidget,
      );
    });
  });
}
