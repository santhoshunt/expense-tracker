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
import 'package:expense_tracker/utils/format.dart';

/// v2.5.0: Set outstanding's "Includes the EMI" switch.
/// Names, amounts and merchants are invented.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // 10 Dec 2026, noon: the plan below has billed 3 Nov and 3 Dec, so
  // ₹75,000 of its ₹90,000 is not billed yet.
  final clock = DateTime(2026, 12, 10, 12);

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    setCustomCategories(const []);
    setBuiltinOverrides(const {});
    FinanceProvider.figuresClock = () => clock;
  });
  tearDown(() => FinanceProvider.figuresClock = DateTime.now);

  EmiPlan plan({String? sourceTxId}) => EmiPlan(
    id: 'p1',
    label: 'Test laptop',
    principal: 90000,
    months: 12,
    ratePct: 0,
    fee: 0,
    firstBill: DateTime(2026, 11, 3),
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

  Account card({double? owed = 30000, List<EmiPlan>? plans}) => Account(
    id: 'card1',
    name: 'Test card',
    type: AccountType.creditCard,
    keys: const {},
    creditLimit: 200000,
    manualBalance: owed,
    manualBalanceAt: owed == null ? null : stamped,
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

  group('worked figures', () {
    test('typed ₹20,000 with the switch on: nothing due, and the warning '
        '(as before)', () async {
      final p = await seeded([bank(), card(owed: 20000)]);
      final c = p.accountById('card1')!;
      expect(p.cardEmiCountedNow(c), 75000);
      expect(p.cardDue(c), 0);
      expect(p.cardEmiAboveOutstanding(c), isTrue);
      expect(p.netWorth, 100000);
    });

    test('₹95,000 stored (₹20,000 with the switch off, or ₹95,000 typed '
        'with it on): ₹20,000 due, no warning', () async {
      final p = await seeded([bank(), card(owed: 95000)]);
      final c = p.accountById('card1')!;
      expect(p.cardDue(c), 20000);
      expect(p.netWorth, 80000);
      expect(p.accountAvailable(c), 105000);
      expect(p.cardEmiAboveOutstanding(c), isFalse);
    });

    test('a plan whose purchase is not counted yet adds nothing', () async {
      final p = await seeded([
        bank(),
        card(plans: [plan(sourceTxId: 'buy1')]),
      ]);
      await p.restoreTransactions([
        Tx(
          id: 'buy1',
          type: TxType.expense,
          categoryId: 'shopping',
          amount: 90000,
          note: '',
          date: DateTime(2026, 12, 20),
        ),
      ]);
      await p.assignAccount('buy1', 'card1');
      expect(p.cardEmiCountedNow(p.accountById('card1')!), 0);
    });

    test('no plan, a bank: nothing to add', () async {
      final p = await seeded([bank(), card(plans: const [])]);
      expect(p.cardEmiCountedNow(p.accountById('card1')!), 0);
      expect(p.cardEmiCountedNow(p.accountById('bank1')!), 0);
    });
  });

  group('the dialog', () {
    Future<FinanceProvider> open(
      WidgetTester tester,
      List<Account> accounts, {
      String id = 'card1',
      Future<void> Function(FinanceProvider p)? prepare,
    }) async {
      tester.view.physicalSize = const Size(900, 2000);
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.reset);
      final p = await tester.runAsync(() async {
        final p = await seeded(accounts);
        await prepare?.call(p);
        return p;
      });
      await tester.pumpWidget(
        ChangeNotifierProvider.value(
          value: p!,
          child: MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (c) => ElevatedButton(
                  onPressed: () => showSetBalanceDialog(c, p.accountById(id)!),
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

    final toggle = find.byKey(const ValueKey('set-outstanding-emi'));
    String live(double typed) =>
        'Saved as ${fmtMoney(typed + 75000)} in all: ${fmtMoney(typed)} '
        'plus ${fmtMoney(75000)} EMI not billed yet';

    testWidgets('switch on by default saves what was typed', (tester) async {
      final p = await open(tester, [bank(), card()]);
      expect(find.text('Includes the EMI'), findsOneWidget);
      expect(find.text('${fmtMoney(75000)} not billed yet'), findsOneWidget);
      // The switch names the EMI; the Now block does not again.
      expect(find.textContaining('of it EMI'), findsNothing);
      expect(tester.widget<SwitchListTile>(toggle).value, isTrue);
      // The switch asks now; the old line does not.
      expect(find.textContaining('Include the'), findsNothing);
      await tester.enterText(find.byType(TextField), '20000');
      await tester.pump();
      expect(find.textContaining('Saved as'), findsNothing);
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      final c = p.accountById('card1')!;
      expect(c.manualBalance, 20000);
      expect(p.cardDue(c), 0);
      expect(p.cardEmiAboveOutstanding(c), isTrue);
    });

    testWidgets('switch off adds the EMI, the line following the field', (
      tester,
    ) async {
      final p = await open(tester, [bank(), card()]);
      await tester.enterText(find.byType(TextField), '20000');
      await tester.pump();
      await tester.tap(toggle);
      await tester.pump();
      expect(find.text(live(20000)), findsOneWidget);
      await tester.enterText(find.byType(TextField), '25000');
      await tester.pump();
      expect(find.text(live(25000)), findsOneWidget);
      expect(tester.widget<SwitchListTile>(toggle).value, isFalse);
      await tester.enterText(find.byType(TextField), '20000');
      await tester.pump();
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      final c = p.accountById('card1')!;
      expect(c.manualBalance, 95000);
      expect(p.cardDue(c), 20000);
      expect(p.netWorth, 80000);
      expect(p.accountAvailable(c), 105000);
      expect(p.cardEmiAboveOutstanding(c), isFalse);
      expect(
        find.text('Test card outstanding set to ${fmtMoney(95000)} in all'),
        findsOneWidget,
      );
    });

    testWidgets('an EMI that moved while open is shown again before it is '
        'saved', (tester) async {
      // A second plan from a purchase dated 12:02: left out at noon,
      // counted by 12:05.
      final p = await open(
        tester,
        [
          bank(),
          card(
            plans: [
              plan(),
              EmiPlan(
                id: 'p2',
                label: 'Test phone',
                principal: 30000,
                months: 6,
                firstBill: DateTime(2027, 1, 3),
                sourceTxId: 'buy2',
                setupDay: DateTime(2026, 12, 1),
              ),
            ],
          ),
        ],
        prepare: (p) async {
          await p.restoreTransactions([
            Tx(
              id: 'buy2',
              type: TxType.expense,
              categoryId: 'shopping',
              amount: 30000,
              note: '',
              date: DateTime(2026, 12, 10, 12, 2),
            ),
          ]);
          await p.assignAccount('buy2', 'card1');
        },
      );
      await tester.enterText(find.byType(TextField), '20000');
      await tester.pump();
      await tester.tap(toggle);
      await tester.pump();
      expect(find.text(live(20000)), findsOneWidget);
      FinanceProvider.figuresClock = () => DateTime(2026, 12, 10, 12, 5);
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      // Not saved: the new amount is shown instead.
      expect(p.accountById('card1')!.manualBalance, 30000);
      expect(find.text('${fmtMoney(105000)} not billed yet'), findsOneWidget);
      final now =
          'Saved as ${fmtMoney(125000)} in all: ${fmtMoney(20000)} plus '
          '${fmtMoney(105000)} EMI not billed yet';
      expect(find.text(now), findsOneWidget);
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(p.accountById('card1')!.manualBalance, 125000);
    });

    testWidgets('a minus figure hides the switch and is saved as typed', (
      tester,
    ) async {
      final p = await open(tester, [bank(), card()]);
      await tester.enterText(find.byType(TextField), '20000');
      await tester.pump();
      await tester.tap(toggle);
      await tester.pump();
      await tester.enterText(find.byType(TextField), '-2000');
      await tester.pump();
      expect(toggle, findsNothing);
      expect(find.textContaining('Saved as'), findsNothing);
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      final c = p.accountById('card1')!;
      expect(c.manualBalance, -2000);
      expect(p.cardDue(c), -2000);
      expect(p.cardCreditTotal, 2000);
      // As with the switch on today: the plan is above the figure.
      expect(p.cardEmiAboveOutstanding(c), isTrue);
    });

    testWidgets('a blank field clears, the switch off or not', (tester) async {
      final p = await open(tester, [bank(), card()]);
      await tester.tap(toggle);
      await tester.pump();
      await tester.enterText(find.byType(TextField), '');
      await tester.pump();
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(p.accountById('card1')!.manualBalance, isNull);
    });

    testWidgets('360dp, text at 1.6: turning the switch off brings the line '
        'into view', (tester) async {
      tester.platformDispatcher.textScaleFactorTestValue = 1.6;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await open(tester, [bank(), card()]);
      tester.view.physicalSize = const Size(720, 1300);
      // The keyboard takes the lower 300dp.
      tester.view.viewInsets = const FakeViewPadding(bottom: 600);
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '20000');
      await tester.pump();
      await tester.ensureVisible(toggle);
      await tester.pumpAndSettle();
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      final line = find.text(live(20000));
      expect(line, findsOneWidget);
      expect(tester.getBottomLeft(line).dy, lessThanOrEqualTo(350));
    });

    testWidgets('no switch on a card with nothing not billed yet', (
      tester,
    ) async {
      await open(tester, [bank(), card(plans: const [])]);
      expect(toggle, findsNothing);
    });

    testWidgets('no switch on a bank', (tester) async {
      await open(tester, [bank(), card()], id: 'bank1');
      expect(find.text('Set balance'), findsOneWidget);
      expect(toggle, findsNothing);
    });
  });
}
