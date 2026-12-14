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

/// Review of v2.5.0's Set outstanding switch, through the dialog: Undo,
/// the switch kept across a minus figure, Done on the keyboard, a narrow
/// screen with large text, a card whose plans are all billed. Names and
/// amounts are invented.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // 10 Dec 2026, noon: 75,000 of the plan below is not billed yet.
  final clock = DateTime(2026, 12, 10, 12);

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    setCustomCategories(const []);
    setBuiltinOverrides(const {});
    FinanceProvider.figuresClock = () => clock;
  });
  tearDown(() => FinanceProvider.figuresClock = DateTime.now);

  EmiPlan plan({DateTime? firstBill, int months = 12}) => EmiPlan(
    id: 'p1',
    label: 'Test laptop',
    principal: 90000,
    months: months,
    ratePct: 0,
    fee: 0,
    firstBill: firstBill ?? DateTime(2026, 11, 3),
    setupDay: DateTime(2026, 1, 1),
  );

  final stamped = DateTime(2026, 12, 1, 9, 30);

  Account bank() => Account(
    id: 'bank1',
    name: 'Test bank',
    type: AccountType.bank,
    keys: const {},
    manualBalance: 100000,
    manualBalanceAt: stamped,
  );

  Account card({List<EmiPlan>? plans}) => Account(
    id: 'card1',
    name: 'Test card',
    type: AccountType.creditCard,
    keys: const {},
    creditLimit: 200000,
    manualBalance: 30000,
    manualBalanceAt: stamped,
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

  Future<FinanceProvider> open(
    WidgetTester tester,
    List<Account> accounts, {
    Size size = const Size(900, 2000),
    double dpr = 2,
    double textScale = 1,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = dpr;
    addTearDown(tester.view.reset);
    final p = await tester.runAsync(() => seeded(accounts));
    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: p!,
        child: MaterialApp(
          builder: (c, child) => MediaQuery(
            data: MediaQuery.of(
              c,
            ).copyWith(textScaler: TextScaler.linear(textScale)),
            child: child!,
          ),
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

  final toggle = find.byKey(const ValueKey('set-outstanding-emi'));
  String live(double typed) =>
      'Saved as ${fmtMoney(typed + 75000)} in all: ${fmtMoney(typed)} '
      'plus ${fmtMoney(75000)} EMI not billed yet';

  testWidgets('Undo after a switch-off save puts the old figure and its '
      'moment back', (tester) async {
    final p = await open(tester, [bank(), card()]);
    await tester.enterText(find.byType(TextField), '20000');
    await tester.pump();
    await tester.tap(toggle);
    await tester.pump();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(p.accountById('card1')!.manualBalance, 95000);
    expect(p.cardDue(p.accountById('card1')!), 20000);
    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    final a = p.accountById('card1')!;
    expect(a.manualBalance, 30000);
    expect(a.manualBalanceAt, stamped);
    // S = 30,000: hold min(75,000, 30,000) = 30,000, due 0 as before.
    expect(p.cardDue(a), 0);
  });

  testWidgets('the switch stays off across a minus figure, and the line '
      'comes back with it', (tester) async {
    final p = await open(tester, [bank(), card()]);
    await tester.enterText(find.byType(TextField), '20000');
    await tester.pump();
    await tester.tap(toggle);
    await tester.pump();
    await tester.enterText(find.byType(TextField), '−500');
    await tester.pump();
    expect(toggle, findsNothing);
    await tester.enterText(find.byType(TextField), '15000');
    await tester.pump();
    expect(tester.widget<SwitchListTile>(toggle).value, isFalse);
    expect(find.text(live(15000)), findsOneWidget);
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(p.accountById('card1')!.manualBalance, 90000);
    expect(p.cardDue(p.accountById('card1')!), 15000);
  });

  testWidgets('Done on the keyboard saves with the EMI added', (tester) async {
    final p = await open(tester, [bank(), card()]);
    await tester.enterText(find.byType(TextField), '20000');
    await tester.pump();
    await tester.tap(toggle);
    await tester.pump();
    await tester.showKeyboard(find.byType(TextField));
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(p.accountById('card1')!.manualBalance, 95000);
  });

  testWidgets('0 typed with the switch off stores the EMI alone: nothing '
      'due', (tester) async {
    final p = await open(tester, [bank(), card()]);
    await tester.enterText(find.byType(TextField), '0');
    await tester.pump();
    await tester.tap(toggle);
    await tester.pump();
    expect(find.text(live(0)), findsOneWidget);
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(p.accountById('card1')!.manualBalance, 75000);
    expect(p.cardDue(p.accountById('card1')!), 0);
  });

  testWidgets('fits 360 dp wide at twice the text size, with no dashes', (
    tester,
  ) async {
    await open(
      tester,
      [bank(), card()],
      size: const Size(1080, 2340),
      dpr: 3,
      textScale: 2,
    );
    await tester.enterText(find.byType(TextField), '20000');
    await tester.pump();
    // The dialog scrolls at this size: the switch sits below the fold.
    await tester.ensureVisible(toggle);
    await tester.pumpAndSettle();
    await tester.tap(toggle);
    await tester.pump();
    expect(find.text(live(20000)), findsOneWidget);
    expect(tester.takeException(), isNull);
    expect(tester.getSize(find.byType(AlertDialog)).width, lessThan(360.01));
    expect(tester.getSize(toggle).width, greaterThan(100));
    for (final t in tester.widgetList<Text>(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(Text),
      ),
    )) {
      final s = t.data ?? '';
      expect(s.contains('—') || s.contains('–'), isFalse, reason: s);
    }
  });

  testWidgets('no switch on a card whose plans are all billed', (
    tester,
  ) async {
    // Six bills from 3 Jan to 3 Jun 2026: nothing left by 10 Dec.
    await open(tester, [
      bank(),
      card(plans: [plan(firstBill: DateTime(2026, 1, 3), months: 6)]),
    ]);
    expect(find.text('Set outstanding'), findsOneWidget);
    expect(toggle, findsNothing);
  });

  testWidgets('no switch when the only plan waits on a purchase dated '
      'after today', (tester) async {
    tester.view.physicalSize = const Size(900, 2000);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final p = await tester.runAsync(() async {
      SharedPreferences.setMockInitialValues({
        'accounts_v1': jsonEncode([
          bank().toJson(),
          Account(
            id: 'card1',
            name: 'Test card',
            type: AccountType.creditCard,
            keys: const {'TCARD:4321'},
            creditLimit: 200000,
            manualBalance: 30000,
            manualBalanceAt: stamped,
            emiPlans: [
              EmiPlan(
                id: 'p1',
                label: 'Test laptop',
                principal: 90000,
                months: 12,
                firstBill: DateTime(2027, 1, 20),
                sourceTxId: 'buy1',
                setupDay: DateTime(2026, 12, 1),
              ),
            ],
          ).toJson(),
        ]),
        'transactions_v1': jsonEncode([
          Tx(
            id: 'buy1',
            type: TxType.expense,
            categoryId: 'shopping',
            amount: 90000,
            note: '',
            date: DateTime(2026, 12, 20),
            acctKey: 'TCARD:4321',
          ).toJson(),
        ]),
      });
      final p = FinanceProvider();
      await p.load();
      return p;
    });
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
    expect(find.text('Set outstanding'), findsOneWidget);
    expect(toggle, findsNothing);
  });
}
