import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:expense_tracker/look/look_nav_bar.dart';
import 'package:expense_tracker/look/map_month.dart';
import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/providers/settings_provider.dart';
import 'package:expense_tracker/screens/accounts_screen.dart';
import 'package:expense_tracker/screens/app_nav.dart';
import 'package:expense_tracker/screens/cockpit_tabs.dart';
import 'package:expense_tracker/screens/dashboard_screen.dart';
import 'package:expense_tracker/screens/home_screen.dart';
import 'package:expense_tracker/screens/search_screen.dart';
import 'package:expense_tracker/screens/transactions_screen.dart';
import 'package:expense_tracker/services/drive_backup_service.dart';
import 'package:expense_tracker/services/launch_actions.dart';
import 'package:expense_tracker/services/update_service.dart';
import 'package:expense_tracker/services/weekly_digest.dart';
import 'package:expense_tracker/utils/format.dart';
import 'package:expense_tracker/widgets/category_donut_chart.dart';
import 'package:expense_tracker/widgets/glossy.dart';
import 'package:expense_tracker/widgets/lock_gate.dart';

/// The Look setting, and Home in both looks: the new one's bar, Details
/// over the map, and every link that lands on the dashboard.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    setCustomCategories(const []);
    setBuiltinOverrides(const {});
    LaunchActions.instance.resetForTest();
    appLocked.value = false;
  });
  tearDown(() {
    LaunchActions.instance.resetForTest();
    appLocked.value = true;
  });

  group('the setting', () {
    Future<SettingsProvider> loaded(Map<String, Object> prefs) async {
      SharedPreferences.setMockInitialValues(prefs);
      final s = SettingsProvider();
      await s.load();
      return s;
    }

    test('is Classic until picked, and on anything unreadable', () async {
      expect((await loaded({})).look, AppLook.classic);
      expect((await loaded({'look_v1': 'map'})).look, AppLook.map);
      expect((await loaded({'look_v1': 'neon'})).look, AppLook.classic);
      expect((await loaded({'look_v1': 3})).look, AppLook.classic);
    });

    test('is stored, and stays out of backups', () async {
      final s = await loaded({});
      final backup = jsonEncode(s.toBackupMap());
      var told = 0;
      s.addListener(() => told++);
      await s.setLook(AppLook.map);
      expect(told, 1);
      await s.setLook(AppLook.map);
      expect(told, 1);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('look_v1'), 'map');
      expect(jsonEncode(s.toBackupMap()), backup);
      final again = SettingsProvider();
      await again.load();
      expect(again.look, AppLook.map);
    });
  });

  final now = DateTime.now();
  final month = DateTime(now.year, now.month);
  final before = DateTime(now.year, now.month - 1);
  late SettingsProvider settings;
  late FinanceProvider finance;

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> pumpHome(
    WidgetTester tester, {
    AppLook look = AppLook.map,
    Map<String, Object> prefs = const {},
  }) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({'look_v1': look.name, ...prefs});
    finance = FinanceProvider();
    await finance.load();
    settings = SettingsProvider();
    await settings.load();
    await finance.addTransaction(
      type: TxType.expense,
      categoryId: 'food',
      amount: 250,
      note: 'Test lunch',
      date: month,
    );
    await finance.addTransaction(
      type: TxType.expense,
      categoryId: 'transport',
      amount: 400,
      note: 'Test ride',
      date: DateTime(before.year, before.month, 2),
    );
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

  // The dashboard stays mounted behind the map, so "shown" is what a finger
  // can reach.
  final map = find.byType(MapMonth).hitTestable();
  final details = find.byType(DashboardScreen).hitTestable();
  final payments = find.byType(TransactionsScreen).hitTestable();
  final accounts = find.byType(AccountsScreen).hitTestable();
  Finder slot(String label) =>
      find.descendant(of: find.byType(LookNavBar), matching: find.text(label));
  // Its full name is what a screen reader hears, however it is written.
  Finder monthName(DateTime m) => find.byWidgetPredicate(
    (w) =>
        w is Text &&
        w.semanticsLabel ==
            (m.year == now.year
                ? monthFormat.format(m)
                : shortMonthYearFormat.format(m)),
  );

  Future<void> tap(WidgetTester tester, Finder f) async {
    await tester.tap(f);
    await settle(tester);
  }

  Future<void> back(WidgetTester tester) async {
    await tester.binding.handlePopRoute();
    await settle(tester);
  }

  group('Classic', () {
    testWidgets('has the old bar and button, and no map', (tester) async {
      await pumpHome(tester, look: AppLook.classic);
      expect(find.byType(NavigationBar), findsOneWidget);
      expect(find.byType(GlassButton), findsOneWidget);
      expect(find.byType(LookNavBar), findsNothing);
      expect(find.byType(MapMonth, skipOffstage: false), findsNothing);
      expect(details, findsOneWidget);
      expect(find.text(fmtMonth(month)), findsOneWidget);
      await tap(tester, find.byTooltip('More'));
      expect(find.text('Details'), findsNothing);
      expect(find.text('Year view'), findsOneWidget);
    });
  });

  group('New', () {
    testWidgets('opens on the map, with five slots', (tester) async {
      await pumpHome(tester);
      expect(map, findsOneWidget);
      expect(details, findsNothing);
      expect(find.byType(NavigationBar), findsNothing);
      expect(find.byType(GlassButton), findsNothing);
      for (final s in ['Month', 'Payments', 'Search', 'Accounts']) {
        expect(slot(s), findsOneWidget);
      }
      expect(find.byTooltip('Add'), findsOneWidget);
      expect(find.byTooltip('Settings'), findsOneWidget);

      await tap(tester, slot('Payments'));
      expect(payments, findsOneWidget);
      await tap(tester, slot('Accounts'));
      expect(accounts, findsOneWidget);
      // On Accounts the button adds an account, as Classic's does.
      expect(find.byTooltip('New account'), findsOneWidget);
      await tap(tester, slot('Month'));
      expect(map, findsOneWidget);
      await tap(tester, slot('Search'));
      expect(find.byType(SearchScreen), findsOneWidget);
      await back(tester);
      expect(map, findsOneWidget);
      await tap(tester, find.byTooltip('Add'));
      expect(find.widgetWithText(TextFormField, 'Amount'), findsOneWidget);
    });

    testWidgets('keeps clear of the phone\'s side insets', (tester) async {
      await pumpHome(tester);
      final food = find.bySemanticsLabel(RegExp('^Food & Dining, '));
      final upright = tester.getRect(food);
      expect(upright.left, 12);
      // Bars above and below move nothing: the app bar and the slots below
      // have those.
      tester.view.padding = const FakeViewPadding(top: 30, bottom: 24);
      tester.view.viewPadding = const FakeViewPadding(top: 30, bottom: 24);
      await settle(tester);
      expect(
        tester.getTopLeft(food) - tester.getBottomLeft(find.byType(AppBar)),
        const Offset(12, 0),
      );
      tester.view.physicalSize = const Size(844, 390);
      tester.view.padding = const FakeViewPadding(left: 48, right: 40);
      tester.view.viewPadding = const FakeViewPadding(left: 48, right: 40);
      await settle(tester);
      expect(tester.getRect(food).left, 60);
      expect(tester.getRect(food).right, 844 - 40 - 12);
      expect(tester.takeException(), isNull);
    });

    testWidgets('Payments carries what waits for review', (tester) async {
      await pumpHome(
        tester,
        prefs: {
          'transactions_v1': jsonEncode([
            Tx(
              id: 'p1',
              type: TxType.expense,
              categoryId: 'food',
              amount: 90,
              note: 'Test alert',
              date: month,
              pending: true,
            ).toJson(),
          ]),
        },
      );
      expect(slot('1'), findsOneWidget);
      expect(find.bySemanticsLabel('Payments, 1 to review'), findsOneWidget);
      await tap(tester, find.text('1 to review'));
      expect(find.text('Test alert'), findsWidgets);
    });

    testWidgets('the month name opens Details on that month, Back returns', (
      tester,
    ) async {
      await pumpHome(tester);
      await tap(tester, find.byTooltip('Previous month'));
      expect(find.bySemanticsLabel('Transport, ₹400'), findsOneWidget);
      await tap(tester, monthName(before));
      expect(details, findsOneWidget);
      expect(map, findsNothing);
      expect(find.text(fmtMonth(before)), findsOneWidget);
      await back(tester);
      expect(map, findsOneWidget);
      expect(monthName(before), findsOneWidget);

      // The arrow does the same, and so does the bar's Month.
      await tap(tester, monthName(before));
      await tap(tester, find.byTooltip('Back to the map'));
      expect(map, findsOneWidget);
      await tap(tester, monthName(before));
      await tap(tester, slot('Month'));
      expect(map, findsOneWidget);
    });

    testWidgets('Back retraces the tabs, Details with them', (tester) async {
      await pumpHome(tester);
      await tap(tester, monthName(month));
      await tap(tester, slot('Payments'));
      await back(tester);
      expect(details, findsOneWidget);
      await back(tester);
      expect(map, findsOneWidget);
    });

    testWidgets('a block opens the history a dashboard row opens', (
      tester,
    ) async {
      await pumpHome(tester);
      await tap(tester, find.byTooltip('Previous month'));
      await tap(tester, find.bySemanticsLabel('Transport, ₹400'));
      // The records start that month, so the sheet covers it alone.
      expect(
        find.descendant(
          of: find.byType(BottomSheet),
          matching: find.text(fmtMonth(before)),
        ),
        findsWidgets,
      );
      final see = find.text('View transactions');
      await tester.ensureVisible(see);
      await tap(tester, see);
      expect(payments, findsOneWidget);
      expect(find.text('Test ride'), findsOneWidget);
      expect(find.text('Test lunch'), findsNothing);
      await back(tester);
      expect(map, findsOneWidget);
    });

    testWidgets('the menu is the dashboard\'s, about the map\'s month', (
      tester,
    ) async {
      await pumpHome(tester);
      await tap(tester, find.byTooltip('More'));
      await tap(tester, find.text('Details'));
      expect(details, findsOneWidget);
      // Left on Ahead, which has no month.
      await tap(tester, find.text('Ahead'));
      await tap(tester, find.byTooltip('Back to the map'));
      await tap(tester, find.byTooltip('More'));
      expect(find.text('Month report (PDF)'), findsOneWidget);
      // Year view needs the page in front to show anything.
      await tap(tester, find.text('Year view'));
      expect(details, findsOneWidget);
      expect(AppNav.instance.dashboardHeader.yearMode, isTrue);
      await back(tester);
      expect(map, findsOneWidget);
      expect(AppNav.instance.dashboardHeader.yearMode, isFalse);
    });

    // Budgets and bills open pages of their own: new_look_money_test.dart.
    for (final action in const [
      LaunchAction.openRecap,
      LaunchAction.openPace,
      LaunchAction.openBreakdown,
      LaunchAction.openThisWeek,
      LaunchAction.openHeatmap,
    ]) {
      testWidgets('${action.name} opens Details from the map', (tester) async {
        await pumpHome(tester);
        expect(map, findsOneWidget);
        LaunchActions.instance.pending.value = action;
        await settle(tester);
        await settle(tester);
        // A sheet may cover the page: what the stack shows is Details.
        expect(find.byType(DashboardScreen), findsOneWidget);
        expect(find.byType(MapMonth), findsNothing);
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('an unusual spending alert and the Monday note do too', (
      tester,
    ) async {
      for (final payload in [
        unusualPayload('food', month),
        weeklyPayload(weekStartOf(month)),
      ]) {
        await pumpHome(tester);
        LaunchActions.instance.onNotificationPayload(payload);
        await settle(tester);
        // The sheet is up, over Details.
        expect(find.byType(BottomSheet), findsOneWidget);
        await back(tester);
        expect(details, findsOneWidget);
        await back(tester);
        expect(map, findsOneWidget);
        await tester.pumpWidget(const SizedBox());
      }
    });

    testWidgets('N smaller opens Breakdown on the month it was tapped in', (
      tester,
    ) async {
      await pumpHome(tester);
      for (var i = 0; i < 11; i++) {
        final id = await finance.addCategory(
          label: 'S$i',
          type: TxType.expense,
          icon: Icons.star,
          color: Colors.indigo,
        );
        await finance.addTransaction(
          type: TxType.expense,
          categoryId: id,
          amount: 300.0 - i * 10,
          note: 'Test shop $i',
          date: DateTime(before.year, before.month, 3),
        );
      }
      await tap(tester, find.byTooltip('Previous month'));
      await tap(tester, find.text('3 smaller'));
      await settle(tester);
      // The chart's heading: the middle of the chart itself takes no tap.
      expect(find.byType(CategoryDonutChart), findsOneWidget);
      expect(find.text('Spending split').hitTestable(), findsOneWidget);
      expect(find.text(fmtMonth(before)), findsWidgets);
      expect(AppNav.instance.dashboardHeader.label, fmtMonth(before));
      await back(tester);
      expect(map, findsOneWidget);
    });

    testWidgets('a link to the dashboard opens Details, Back the map', (
      tester,
    ) async {
      await pumpHome(tester);
      goDashboard(tester.element(find.byType(HomeScreen)));
      await settle(tester);
      expect(details, findsOneWidget);
      await back(tester);
      expect(map, findsOneWidget);
    });

    testWidgets('leaving Details ends a heatmap widget\'s visit', (
      tester,
    ) async {
      await pumpHome(tester);
      var ended = 0;
      final dashboard = AppNav.instance;
      LaunchActions.instance.pending.value = LaunchAction.openHeatmap;
      await settle(tester);
      expect(find.byType(MapMonth), findsNothing);
      // Stands in for the dashboard, to hear the call.
      final owner = Object();
      dashboard.attachDashboard(
        owner,
        showRecap: () {},
        showSection: (_, {heatmapFilter}) {},
        showCategoryHistory: (_, _) {},
        showWeeklyDigest: (_) {},
        showBigBills: () {},
        endHeatmapVisit: () => ended++,
      );
      addTearDown(() => dashboard.detachDashboard(owner));
      await tap(tester, find.byTooltip('Back to the map'));
      expect(ended, greaterThan(0));
    });

    testWidgets('a link to Transactions lands on Payments', (tester) async {
      await pumpHome(tester);
      LaunchActions.instance.pending.value = LaunchAction.openTransactions;
      await settle(tester);
      expect(payments, findsOneWidget);
      await back(tester);
      expect(map, findsOneWidget);
    });
  });

  testWidgets('switching looks: New starts on the map, Classic is as it was', (
    tester,
  ) async {
    await pumpHome(tester, look: AppLook.classic);
    // A link in Classic leaves no trace in New.
    LaunchActions.instance.pending.value = LaunchAction.openBreakdown;
    await settle(tester);
    await tap(tester, find.byTooltip('Settings'));
    await tap(tester, find.text('Appearance'));
    await tap(tester, find.bySemanticsLabel('New look'));
    expect(settings.look, AppLook.map);
    await back(tester);
    await back(tester);
    expect(map, findsOneWidget);
    expect(details, findsNothing);

    await tap(tester, find.byTooltip('Settings'));
    await tap(tester, find.text('Appearance'));
    await tap(tester, find.bySemanticsLabel('Classic look'));
    await back(tester);
    await back(tester);
    expect(details, findsOneWidget);
    expect(find.byType(NavigationBar), findsOneWidget);
    expect(find.byType(GlassButton), findsOneWidget);
    expect(find.byType(MapMonth, skipOffstage: false), findsNothing);
    expect(tester.takeException(), isNull);

    // New once more, from another tab: the map waits offstage.
    await tap(tester, find.text('Accounts').last);
    await tester.runAsync(() => settings.setLook(AppLook.map));
    await settle(tester);
    expect(accounts, findsOneWidget);
    expect(find.byType(MapMonth), findsNothing);
    expect(find.byType(MapMonth, skipOffstage: false), findsOneWidget);
  });

  testWidgets('the map gives the budget card\'s own verdict', (tester) async {
    await pumpHome(
      tester,
      prefs: {
        'monthly_budget_v1': 9000.0,
        'transactions_v1': jsonEncode([
          Tx(
            id: 'p1',
            type: TxType.expense,
            categoryId: 'food',
            amount: 90,
            note: 'Test alert',
            date: month,
            pending: true,
          ).toJson(),
        ]),
      },
    );
    await tester.runAsync(
      () => finance.addReminder(
        name: 'Test rent',
        dayOfMonth: now.day,
        expectedAmount: 700,
        categoryId: 'bills',
      ),
    );
    await settle(tester);
    // 9,000 less 250 spent, 90 waiting and 700 due.
    expect(find.text('₹7,960 left once budget bills are paid'), findsOneWidget);
    await tap(tester, find.text('left of ₹9,000 this month'));
    // The monthly budget's own page says the same.
    expect(details, findsNothing);
    expect(find.byType(LookBudgetPage), findsOneWidget);
    expect(find.text('₹7,960 left once budget bills are paid'), findsOneWidget);
    await back(tester);
    expect(map, findsOneWidget);
  });

  testWidgets('a stopped import opens the Overview at its notice', (
    tester,
  ) async {
    final at = now.subtract(const Duration(days: 2)).millisecondsSinceEpoch;
    await pumpHome(
      tester,
      prefs: {
        'import_health_v1': jsonEncode({
          'HDFC': {
            'unread': [
              [at, at, 1],
            ],
            'samples': <Object>[],
          },
        }),
      },
    );
    const words = '1 HDFC alert in 14 days could not be read';
    Future<void> open() async {
      await tap(tester, find.text('Not importing'));
      await settle(tester);
      expect(find.text(words).hitTestable(), findsOneWidget);
      expect(find.text('See alerts').hitTestable(), findsOneWidget);
    }

    await open();
    // Left further down the page, then on another one.
    await tester.drag(find.text('See alerts'), const Offset(0, -500));
    await settle(tester);
    await tap(tester, find.byTooltip('Back to the map'));
    await open();
    await tap(tester, find.text('Ahead'));
    await tap(tester, find.byTooltip('Back to the map'));
    await open();

    // With an update waiting too, that visit starts on this notice; any
    // other starts on the update, as in Classic.
    await tap(tester, find.byTooltip('Back to the map'));
    availableUpdate.value = const UpdateList('2.7.0', [
      ReleaseOption(
        tag: 'v9.9.9',
        publishedAt: null,
        sizeBytes: 1,
        notes: '',
        downloadUrl: '',
      ),
    ]);
    addTearDown(() => availableUpdate.value = null);
    await settle(tester);
    await open();
    expect(find.text('2 of 2'), findsOneWidget);
    await tap(tester, find.byTooltip('Previous notice'));
    expect(find.text('Update available: v9.9.9'), findsOneWidget);
    await tap(tester, find.byTooltip('Back to the map'));
    await open();
    await tap(tester, find.byTooltip('Back to the map'));
    await tap(tester, monthName(month));
    expect(find.text('1 of 2'), findsOneWidget);
    expect(find.text('Update available: v9.9.9'), findsOneWidget);
    // Nor does it carry over to Classic.
    await tap(tester, find.byTooltip('Back to the map'));
    await open();
    await tester.runAsync(() => settings.setLook(AppLook.classic));
    await settle(tester);
    expect(find.text('1 of 2'), findsOneWidget);
  });
}
