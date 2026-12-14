import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:expense_tracker/models/dashboard_layout.dart';
import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/providers/settings_provider.dart';
import 'package:expense_tracker/screens/app_nav.dart';
import 'package:expense_tracker/screens/dashboard_screen.dart';
import 'package:expense_tracker/services/launch_actions.dart';
import 'package:expense_tracker/services/weekly_digest.dart';
import 'package:expense_tracker/widgets/spending_heatmap.dart';

import 'dashboard_test_utils.dart';

/// Reviewer's proof tests for the Dashboard visit a Spending heatmap widget
/// tap opens. Every name, amount and merchant is made up.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    setCustomCategories(const []);
    setBuiltinOverrides(const {});
    FinanceProvider.useIsolateCodec = false;
  });

  Future<SettingsProvider> pumpDashboard(
    WidgetTester tester, {
    bool withRows = true,
  }) async {
    tester.view.physicalSize = const Size(400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final day = DateTime.now();
    SharedPreferences.setMockInitialValues({
      'transactions_v1': jsonEncode([
        if (withRows) ...[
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
        ],
      ]),
      'heatmap_filter_v1': 'cat:food',
    });
    final p = FinanceProvider();
    final s = SettingsProvider();
    await p.load();
    await s.load();
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: p),
          ChangeNotifierProvider.value(value: s),
        ],
        child: MaterialApp(home: dashboardShell(const DashboardScreen())),
      ),
    );
    await tester.pumpAndSettle();
    return s;
  }

  Finder pill(String label) => find.descendant(
    of: find.byType(SpendingHeatmap),
    matching: find.text(label),
  );

  Future<void> closeSheet(WidgetTester tester) async {
    tester.state<NavigatorState>(find.byType(Navigator).first).pop();
    await tester.pumpAndSettle();
  }

  testWidgets('a Big bills widget tap ends the visit', (tester) async {
    await pumpDashboard(tester);
    AppNav.instance.showDashboardSection(
      DashboardSection.heatmap,
      heatmapFilter: 'cat:shopping',
    );
    await tester.pumpAndSettle();
    expect(pill('Shopping'), findsOneWidget);
    // What LaunchAction.openBigBills runs (home_screen.dart).
    AppNav.instance.showBigBills();
    await tester.pumpAndSettle();
    await closeSheet(tester);
    expect(
      pill('Food & Dining'),
      findsOneWidget,
      reason: 'another widget\'s tap ends the heatmap widget\'s visit',
    );
  });

  testWidgets('a This week widget tap ends the visit', (tester) async {
    await pumpDashboard(tester);
    AppNav.instance.showDashboardSection(
      DashboardSection.heatmap,
      heatmapFilter: 'cat:shopping',
    );
    await tester.pumpAndSettle();
    expect(pill('Shopping'), findsOneWidget);
    // What LaunchAction.openThisWeek runs (home_screen.dart).
    AppNav.instance.showWeeklyDigest(weekStartOf(DateTime.now()));
    await tester.pumpAndSettle();
    await closeSheet(tester);
    expect(
      pill('Food & Dining'),
      findsOneWidget,
      reason: 'another widget\'s tap ends the heatmap widget\'s visit',
    );
  });

  testWidgets('a tap with the heatmap hidden changes nothing stored', (
    tester,
  ) async {
    final s = await pumpDashboard(tester, withRows: false);
    AppNav.instance.showDashboardSection(
      DashboardSection.heatmap,
      heatmapFilter: 'cat:shopping',
    );
    await tester.pumpAndSettle(const Duration(milliseconds: 100));
    // The reveal retries after 350ms: let it run out.
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byType(SpendingHeatmap), findsNothing);
    expect(s.heatmapFilter, 'cat:food');
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('heatmap_filter_v1'), 'cat:food');
  });

  testWidgets('a second widget tap replaces the first visit, never stored', (
    tester,
  ) async {
    final s = await pumpDashboard(tester);
    AppNav.instance.showDashboardSection(
      DashboardSection.heatmap,
      heatmapFilter: 'cat:shopping',
    );
    await tester.pumpAndSettle();
    expect(pill('Shopping'), findsOneWidget);
    AppNav.instance.showDashboardSection(
      DashboardSection.heatmap,
      heatmapFilter: '',
    );
    await tester.pumpAndSettle();
    expect(pill('All spending'), findsOneWidget);
    expect(find.text('₹5,100 on 1\u{00A0}day'), findsOneWidget);
    // Leave and come back by hand: the stored choice, untouched.
    await openDashboardView(tester, 'Trends');
    await openDashboardView(tester, 'Breakdown');
    await openDashboardSection(tester, 'heatmap');
    expect(pill('Food & Dining'), findsOneWidget);
    expect(s.heatmapFilter, 'cat:food');
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('heatmap_filter_v1'), 'cat:food');
  });

  testWidgets('a pill pick during the visit writes the setting', (
    tester,
  ) async {
    await pumpDashboard(tester);
    AppNav.instance.showDashboardSection(
      DashboardSection.heatmap,
      heatmapFilter: 'cat:shopping',
    );
    await tester.pumpAndSettle();
    await tester.tap(pill('Shopping'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('All spending').last);
    await tester.pumpAndSettle();
    expect(pill('All spending'), findsOneWidget);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.containsKey('heatmap_filter_v1'), isFalse);
    // The visit is over: leaving and coming back keeps the pick.
    await openDashboardView(tester, 'Trends');
    await openDashboardView(tester, 'Breakdown');
    await openDashboardSection(tester, 'heatmap');
    expect(pill('All spending'), findsOneWidget);
  });

  group('launch names', () {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    setUp(LaunchActions.instance.resetForTest);
    tearDown(() {
      messenger.setMockMethodCallHandler(LaunchActions.channel, null);
      LaunchActions.instance.resetForTest();
    });

    test('a later heatmap tap before Home runs it wins', () async {
      messenger.setMockMethodCallHandler(
        LaunchActions.channel,
        (call) async => call.method == 'takeLaunchAction'
            ? 'open_heatmap:cat:food'
            : null,
      );
      await LaunchActions.instance.init();
      // A warm launch while the first still waits (locked app).
      await messenger.handlePlatformMessage(
        LaunchActions.channel.name,
        LaunchActions.channel.codec.encodeMethodCall(
          const MethodCall('launchAction', 'open_heatmap:tag:goa trip'),
        ),
        (_) {},
      );
      expect(LaunchActions.instance.pending.value, LaunchAction.openHeatmap);
      expect(LaunchActions.instance.takeHeatmapFilter(), 'tag:goa trip');
    });
  });
}
