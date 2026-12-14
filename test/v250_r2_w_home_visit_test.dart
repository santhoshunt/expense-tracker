import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/providers/settings_provider.dart';
import 'package:expense_tracker/screens/home_screen.dart';
import 'package:expense_tracker/services/drive_backup_service.dart';
import 'package:expense_tracker/services/launch_actions.dart';
import 'package:expense_tracker/widgets/lock_gate.dart';
import 'package:expense_tracker/widgets/spending_heatmap.dart';

/// Second review of v2.5.0: the Spending heatmap widget's visit through
/// HomeScreen. The stored choice is Food & Dining; the widget's tap below
/// carries no choice, so the visit shows All spending. Every name and
/// amount is made up.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    setCustomCategories(const []);
    setBuiltinOverrides(const {});
    FinanceProvider.useIsolateCodec = false;
    LaunchActions.instance.resetForTest();
    appLocked.value = false;
  });

  tearDown(() {
    LaunchActions.instance.resetForTest();
    appLocked.value = true;
  });

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> pumpHome(WidgetTester tester) async {
    tester.view.physicalSize = const Size(400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final day = DateTime.now();
    SharedPreferences.setMockInitialValues({
      'transactions_v1': jsonEncode([
        Tx(
          id: 'lunch',
          type: TxType.expense,
          categoryId: 'food',
          amount: 100,
          note: 'Wren Cafe',
          date: DateTime(day.year, day.month, day.day),
        ).toJson(),
        Tx(
          id: 'boots',
          type: TxType.expense,
          categoryId: 'shopping',
          amount: 5000,
          note: 'Ridge Outfitters',
          date: DateTime(day.year, day.month, day.day),
        ).toJson(),
      ]),
      'heatmap_filter_v1': 'cat:food',
    });
    final finance = FinanceProvider();
    final settings = SettingsProvider();
    await finance.load();
    await settings.load();
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: finance),
          ChangeNotifierProvider.value(value: settings),
          Provider<DriveBackupService>(create: (_) => DriveBackupService()),
        ],
        child: const MaterialApp(home: HomeScreen()),
      ),
    );
    await settle(tester);
  }

  Finder pill(String label) => find.descendant(
    of: find.byType(SpendingHeatmap),
    matching: find.text(label),
  );

  Future<void> heatmapTap(WidgetTester tester) async {
    LaunchActions.instance.pending.value = LaunchAction.openHeatmap;
    await settle(tester);
    await settle(tester);
  }

  testWidgets('from Transactions: the tab switch onto the Dashboard keeps '
      'the visit it is about to set', (tester) async {
    await pumpHome(tester);
    await tester.tap(find.text('Transactions').last);
    await settle(tester);
    await heatmapTap(tester);
    expect(pill('All spending'), findsOneWidget);
  });

  testWidgets('leaving by the Transactions tab and coming back shows the '
      'stored choice', (tester) async {
    await pumpHome(tester);
    await heatmapTap(tester);
    expect(pill('All spending'), findsOneWidget);
    await tester.tap(find.text('Transactions').last);
    await settle(tester);
    await tester.tap(find.text('Dashboard').last);
    await settle(tester);
    expect(pill('Food & Dining'), findsOneWidget);
  });

  testWidgets('leaving by Android back and coming back shows the stored '
      'choice', (tester) async {
    await pumpHome(tester);
    await tester.tap(find.text('Transactions').last);
    await settle(tester);
    await heatmapTap(tester);
    expect(pill('All spending'), findsOneWidget);
    // Back retraces the tab switch to Transactions (HomeScreen._back).
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(find.byType(SpendingHeatmap), findsNothing);
    await tester.tap(find.text('Dashboard').last);
    await settle(tester);
    final visitShown = pill('All spending').evaluate().length;
    expect(
      pill('Food & Dining'),
      findsOneWidget,
      reason:
          'leaving the Dashboard tab by back should end the visit too '
          '(All spending pills found: $visitShown)',
    );
  });
}
