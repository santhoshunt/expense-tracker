import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/providers/settings_provider.dart';
import 'package:expense_tracker/screens/dashboard_screen.dart';
import 'package:expense_tracker/services/monthly_recap.dart';
import 'package:expense_tracker/services/recurring_detector.dart';
import 'package:expense_tracker/widgets/ahead_projection.dart';

import 'dashboard_test_utils.dart';

/// v2.4.4: the Ahead tab's day list opens what each item came from. Names
/// and amounts are made up.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    setCustomCategories(const []);
    setBuiltinOverrides(const {});
  });
  tearDown(() => aheadClock = DateTime.now);

  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  DateTime inDays(int n) => DateTime(today.year, today.month, today.day + n);

  RecurringHit gym() => RecurringHit(
    key: 'expense|lumen gym',
    label: 'Lumen Gym',
    categoryId: 'other_expense',
    type: TxType.expense,
    expectedAmount: 999,
    lastDate: inDays(-26),
    intervalDays: 30,
    nextDue: inDays(4),
  );

  Future<FinanceProvider> pump(
    WidgetTester tester, {
    required List<RecurringHit> patterns,
    VoidCallback? Function(BuildContext, String)? detectedActions,
  }) async {
    tester.view.physicalSize = const Size(400, 3000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final finance = FinanceProvider();
    await finance.load();
    final settings = SettingsProvider();
    await settings.load();
    await finance.addReminder(
      name: 'Kestrel Broadband',
      dayOfMonth: inDays(2).day,
      expectedAmount: 700,
      categoryId: 'other_expense',
      onDate: DateFormat('yyyy-MM-dd').format(inDays(2)),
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
              child: AheadProjection(
                finance: finance,
                patterns: patterns,
                detectedActions: detectedActions,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return finance;
  }

  Finder rowTap(String label) =>
      find.ancestor(of: find.text(label), matching: find.byType(InkWell));

  testWidgets('a reminder opens its actions', (tester) async {
    await pump(tester, patterns: const []);
    expect(rowTap('Kestrel Broadband'), findsOneWidget);
    await tester.tap(find.text('Kestrel Broadband'));
    await tester.pumpAndSettle();
    expect(find.text('Mark paid'), findsOneWidget);
  });

  testWidgets('a detected payment opens what the dashboard passes in', (
    tester,
  ) async {
    final opened = <String>[];
    await pump(
      tester,
      patterns: [gym()],
      detectedActions: (context, key) =>
          () => opened.add(key),
    );
    await tester.tap(find.text('Lumen Gym').first);
    await tester.pumpAndSettle();
    expect(opened, ['expense|lumen gym']);
  });

  testWidgets('on the dashboard, a payment past the Upcoming fortnight opens '
      'its actions', (tester) async {
    tester.view.physicalSize = const Size(400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    recapClock = () => DateTime(now.year, now.month, 20, 10);
    addTearDown(() => recapClock = DateTime.now);
    final finance = FinanceProvider();
    await finance.load();
    final settings = SettingsProvider();
    await settings.load();
    // Three payments a month apart: next due in 15 days, past the
    // Upcoming card's 14.
    for (final back in [75, 45, 15]) {
      await finance.addTransaction(
        type: TxType.expense,
        categoryId: 'other_expense',
        amount: 999,
        note: 'Lumen Gym',
        date: inDays(-back).add(const Duration(hours: 9)),
      );
    }
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: finance),
          ChangeNotifierProvider.value(value: settings),
        ],
        child: MaterialApp(home: dashboardShell(const DashboardScreen())),
      ),
    );
    await tester.pumpAndSettle();
    await openDashboardView(tester, 'Ahead');
    final item = find.descendant(
      of: find.byType(AheadProjection),
      matching: find.text('Lumen Gym'),
    );
    await tester.scrollUntilVisible(
      item.first,
      300,
      scrollable: verticalScrollable(),
    );
    await tester.pumpAndSettle();
    await tester.tap(item.first);
    await tester.pumpAndSettle();
    expect(find.text('View transactions'), findsOneWidget);
  });

  testWidgets('an item with nothing to open has no tap', (tester) async {
    await pump(
      tester,
      patterns: [gym()],
      detectedActions: (context, key) => null,
    );
    expect(rowTap('Lumen Gym'), findsNothing);
    await pump(tester, patterns: [gym()]);
    expect(rowTap('Lumen Gym'), findsNothing);
  });
}
