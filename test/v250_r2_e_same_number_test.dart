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

/// Second review of v2.5.0: the switch's subtitle, the live line and the
/// saved amount should name one number. The dialog measures the EMI when
/// it opens (accounts_screen.dart, emiNow) and again at Save. A purchase
/// dated a few minutes ahead (bank clocks run ahead) is left out at open
/// and counted at Save. Names and amounts are invented.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final open = DateTime(2026, 12, 10, 12);

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    setCustomCategories(const []);
    setBuiltinOverrides(const {});
    FinanceProvider.figuresClock = () => open;
  });
  tearDown(() => FinanceProvider.figuresClock = DateTime.now);

  testWidgets('the saved amount equals the live line', (tester) async {
    tester.view.physicalSize = const Size(900, 2000);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    const key = 'TCARD:8765';
    final p = await tester.runAsync(() async {
      SharedPreferences.setMockInitialValues({
        'accounts_v1': jsonEncode([
          Account(
            id: 'card1',
            name: 'Test card',
            type: AccountType.creditCard,
            keys: const {key},
            creditLimit: 200000,
            manualBalance: 30000,
            manualBalanceAt: DateTime(2026, 12, 1),
            emiPlans: [
              EmiPlan(
                id: 'pA',
                label: 'Test laptop',
                principal: 90000,
                months: 12,
                firstBill: DateTime(2026, 11, 3),
                setupDay: DateTime(2026, 11, 1),
              ),
              EmiPlan(
                id: 'pC',
                label: 'Test phone',
                principal: 30000,
                months: 6,
                firstBill: DateTime(2027, 1, 3),
                sourceTxId: 'buyC',
                setupDay: DateTime(2026, 12, 1),
              ),
            ],
          ).toJson(),
        ]),
        'transactions_v1': jsonEncode([
          Tx(
            id: 'buyC',
            type: TxType.expense,
            categoryId: 'shopping',
            amount: 30000,
            note: '',
            date: DateTime(2026, 12, 10, 12, 2),
            acctKey: key,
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
    await tester.enterText(find.byType(TextField), '20000');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('set-outstanding-emi')));
    await tester.pump();
    expect(find.text('${fmtMoney(75000)} not billed yet'), findsOneWidget);
    final shown =
        'Saved as ${fmtMoney(95000)} in all: ${fmtMoney(20000)} plus '
        '${fmtMoney(75000)} EMI not billed yet';
    expect(find.text(shown), findsOneWidget);
    // Five minutes with the dialog open: the 12:02 purchase is now past.
    FinanceProvider.figuresClock = () => DateTime(2026, 12, 10, 12, 5);
    // v2.5.0 decision: when the amount moved, the first Save does not save;
    // it redraws the line with the new amount, and a second Save stores it.
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(p.accountById('card1')!.manualBalance, 30000,
        reason: 'the amount moved, so nothing is saved yet');
    expect(
      find.text('Saved as ${fmtMoney(125000)} in all: ${fmtMoney(20000)} '
          'plus ${fmtMoney(105000)} EMI not billed yet'),
      findsOneWidget,
    );
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(
      p.accountById('card1')!.manualBalance,
      125000,
      reason: 'the dialog said "Saved as ${fmtMoney(125000)}"',
    );
  });
}
