import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:expense_tracker/models/account.dart';
import 'package:expense_tracker/models/emi_plan.dart';
import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/providers/settings_provider.dart';
import 'package:expense_tracker/widgets/ahead_projection.dart';

/// Reviewer's test for v2.4.4's Ahead taps: a card EMI item opens its plan,
/// and items whose plan or reminder is deleted while the list shows lose
/// their tap. Names and amounts are invented.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final clock = DateTime(2026, 12, 10, 12);

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    setCustomCategories(const []);
    setBuiltinOverrides(const {});
    FinanceProvider.figuresClock = () => clock;
    aheadClock = () => clock;
  });
  tearDown(() {
    FinanceProvider.figuresClock = DateTime.now;
    aheadClock = DateTime.now;
  });

  EmiPlan plan(String id, String label) => EmiPlan(
    id: id,
    label: label,
    principal: 90000,
    months: 12,
    ratePct: 15,
    fee: 199,
    firstBill: DateTime(2026, 12, 20),
    setupDay: DateTime(2026, 11, 20),
  );

  Future<FinanceProvider> pump(WidgetTester tester) async {
    tester.view.physicalSize = const Size(400, 4000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({
      'accounts_v1': jsonEncode([
        Account(
          id: 'card1',
          name: 'Tern card',
          type: AccountType.creditCard,
          keys: const {},
          creditLimit: 200000,
          manualBalance: 90000,
          manualBalanceAt: DateTime(2026, 11, 30),
          emiPlans: [plan('p1', 'Kite phone'), plan('p2', 'Owl laptop')],
        ).toJson(),
      ]),
    });
    final finance = FinanceProvider();
    await finance.load();
    final settings = SettingsProvider();
    await settings.load();
    final heron = await finance.addReminder(
      name: 'Heron Broadband',
      dayOfMonth: 14,
      expectedAmount: 700,
      categoryId: 'other_expense',
      onDate: DateFormat('yyyy-MM-dd').format(DateTime(2026, 12, 14)),
    );
    // Made before the fixed clock, whatever the real date.
    await finance.updateReminder(
      finance.reminders
          .firstWhere((r) => r.id == heron)
          .copyWith(createdOn: '2026-01-01'),
    );
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: finance),
          ChangeNotifierProvider.value(value: settings),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: Consumer<FinanceProvider>(
                builder: (context, f, _) =>
                    AheadProjection(finance: f, patterns: const []),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return finance;
  }

  Finder tapOf(String label) =>
      find.ancestor(of: find.text(label), matching: find.byType(InkWell));

  testWidgets('a card EMI item opens its own plan, not the other one', (
    tester,
  ) async {
    await pump(tester);
    const second = 'Owl laptop EMI · Tern card';
    expect(find.text(second), findsOneWidget);
    expect(tapOf(second), findsOneWidget);
    await tester.tap(find.text(second));
    await tester.pumpAndSettle();
    expect(find.text('Edit EMI plan'), findsOneWidget);
    expect(find.widgetWithText(TextField, 'Owl laptop'), findsOneWidget);
    expect(find.widgetWithText(TextField, 'Kite phone'), findsNothing);
  });

  testWidgets('deleting the plan or the reminder while the list shows takes '
      'the item and its tap away', (tester) async {
    final finance = await pump(tester);
    const first = 'Kite phone EMI · Tern card';
    expect(tapOf(first), findsOneWidget);
    expect(tapOf('Heron Broadband'), findsOneWidget);

    await finance.deleteEmiPlan('card1', 'p1');
    await tester.pumpAndSettle();
    expect(find.text(first), findsNothing);
    expect(tapOf('Owl laptop EMI · Tern card'), findsOneWidget);

    await finance.deleteReminder(finance.reminders.single.id);
    await tester.pumpAndSettle();
    expect(find.text('Heron Broadband'), findsNothing);
  });
}
