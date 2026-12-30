import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:expense_tracker/look/history_page.dart';
import 'package:expense_tracker/look/look_nav_bar.dart';
import 'package:expense_tracker/look/map_month.dart';
import 'package:expense_tracker/look/month_page.dart';
import 'package:expense_tracker/look/notices_page.dart';
import 'package:expense_tracker/look/recap_page.dart';
import 'package:expense_tracker/look/split_page.dart';
import 'package:expense_tracker/look/week_page.dart';
import 'package:expense_tracker/models/heatmap_filter.dart';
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
import 'package:expense_tracker/widgets/glossy.dart';
import 'package:expense_tracker/widgets/lock_gate.dart';

/// The Look setting, and Home in both looks: the new one's bar, the pages
/// over the map, and every link that lands on the dashboard in Classic.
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

  // The tabs stay mounted behind each other, so "shown" is what a finger can
  // reach. The dashboard is not built at all in New.
  final map = find.byType(MapMonth).hitTestable();
  final details = find.byType(DashboardScreen).hitTestable();
  final dashboard = find.byType(DashboardScreen, skipOffstage: false);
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
      expect(find.byTooltip('Show the planets'), findsOneWidget);
      expect(find.byTooltip('Settings'), findsNothing);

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

    testWidgets('the month name opens that month\'s page, Back returns', (
      tester,
    ) async {
      await pumpHome(tester);
      await tap(tester, find.byTooltip('Previous month'));
      expect(find.bySemanticsLabel('Transport, ₹400'), findsOneWidget);
      await tap(tester, monthName(before));
      final page = find.byType(LookMonthPage);
      expect(page, findsOneWidget);
      expect(dashboard, findsNothing);
      expect(map, findsNothing);
      expect(
        find.descendant(of: page, matching: find.text('₹400')),
        findsWidgets,
      );
      await back(tester);
      expect(map, findsOneWidget);
      expect(monthName(before), findsOneWidget);

      // The arrow does the same, on the month the page was left at.
      await tap(tester, monthName(before));
      await tap(tester, find.byTooltip('Next month'));
      await tap(tester, find.byTooltip('Back'));
      expect(map, findsOneWidget);
      expect(monthName(month), findsOneWidget);
    });

    testWidgets('Back retraces the tabs, from a month\'s page too', (
      tester,
    ) async {
      await pumpHome(tester);
      await tap(tester, monthName(month));
      final all = find.text('All payments');
      await tester.ensureVisible(all);
      await tap(tester, all);
      expect(payments, findsOneWidget);
      expect(find.byType(LookMonthPage), findsNothing);
      // The list stands over the page it was asked on.
      await back(tester);
      expect(find.byType(LookMonthPage), findsOneWidget);
      await back(tester);
      expect(map, findsOneWidget);
      // The tabs come after each other as before.
      AppNav.instance.openHomeTab(
        tester.element(find.byType(HomeScreen)),
        kHomeTabTransactions,
      );
      await settle(tester);
      expect(payments, findsOneWidget);
      await back(tester);
      expect(map, findsOneWidget);
    });

    testWidgets('a block opens its category\'s page', (tester) async {
      await pumpHome(tester);
      await tap(tester, find.byTooltip('Previous month'));
      await tap(tester, find.bySemanticsLabel('Transport, ₹400'));
      // The records start that month, so the page covers it alone.
      expect(
        find.descendant(
          of: find.byType(LookHistoryPage),
          matching: find.text('spent in ${fmtMonth(before)}'),
        ),
        findsOneWidget,
      );
      expect(find.byType(BottomSheet), findsNothing);
      final see = find.text('All payments');
      await tester.ensureVisible(see);
      await tap(tester, see);
      expect(payments, findsOneWidget);
      expect(find.text('Test ride'), findsOneWidget);
      expect(find.text('Test lunch'), findsNothing);
      await back(tester);
      expect(find.byType(LookHistoryPage), findsOneWidget);
      await back(tester);
      expect(map, findsOneWidget);
    });

    testWidgets('the menu has the map\'s own entries', (tester) async {
      await pumpHome(tester);
      await tap(tester, find.byTooltip('More'));
      for (final gone in ['Details', 'Year view', 'Customise page']) {
        expect(find.text(gone), findsNothing);
      }
      expect(find.text('Month report (PDF)'), findsOneWidget);
      expect(find.text('What shows here'), findsOneWidget);
      await tap(tester, find.text('${monthFormat.format(before)} recap'));
      expect(find.byType(LookRecapPage), findsOneWidget);
      await back(tester);
      await tap(tester, find.byTooltip('More'));
      // Under the map it has a line of its own too.
      await tap(tester, find.text('This week').last);
      expect(find.byType(LookWeekPage), findsOneWidget);
      await back(tester);
      expect(map, findsOneWidget);
    });

    // Budgets and bills open pages of their own: new_look_money_test.dart.
    for (final (action, page) in const [
      (LaunchAction.openRecap, LookRecapPage),
      (LaunchAction.openPace, LookMonthPage),
      (LaunchAction.openBreakdown, LookMonthPage),
      (LaunchAction.openThisWeek, LookWeekPage),
      (LaunchAction.openHeatmap, LookMonthPage),
    ]) {
      testWidgets('${action.name} opens its page over the map', (tester) async {
        await pumpHome(tester);
        expect(map, findsOneWidget);
        // Twice, as a widget may be: one Back is enough.
        for (var i = 0; i < 2; i++) {
          LaunchActions.instance.pending.value = action;
          await settle(tester);
          await settle(tester);
        }
        expect(find.byType(page), findsOneWidget);
        expect(dashboard, findsNothing);
        expect(tester.takeException(), isNull);
        await back(tester);
        expect(map, findsOneWidget);
      });
    }

    testWidgets('an unusual spending alert and the Monday note do too', (
      tester,
    ) async {
      for (final (payload, page) in [
        (unusualPayload('food', month), LookHistoryPage),
        (weeklyPayload(weekStartOf(month)), LookWeekPage),
      ]) {
        await pumpHome(tester);
        LaunchActions.instance.onNotificationPayload(payload);
        await settle(tester);
        expect(find.byType(page), findsOneWidget);
        expect(find.byType(BottomSheet), findsNothing);
        expect(dashboard, findsNothing);
        await back(tester);
        expect(map, findsOneWidget);
        await tester.pumpWidget(const SizedBox());
      }
    });

    testWidgets('N smaller lists them, in the month it was tapped in', (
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
      final page = find.byType(LookSplitPage);
      expect(page, findsOneWidget);
      // Transport and S0 to S7 have a block of their own.
      expect(
        find.descendant(of: page, matching: find.text('₹630')),
        findsOneWidget,
      );
      expect(find.text('in ${fmtMonth(before)}'), findsOneWidget);
      for (final (name, there) in [('S8', 1), ('S10', 1), ('S7', 0)]) {
        expect(
          find.descendant(of: page, matching: find.text(name)),
          findsNWidgets(there),
        );
      }
      await back(tester);
      expect(map, findsOneWidget);
    });

    testWidgets('a link to the dashboard opens the map', (tester) async {
      await pumpHome(tester);
      await tap(tester, slot('Accounts'));
      goDashboard(tester.element(find.byType(HomeScreen)));
      await settle(tester);
      expect(map, findsOneWidget);
      expect(dashboard, findsNothing);
    });

    testWidgets('a heatmap widget\'s visit ends with its page', (tester) async {
      await pumpHome(tester);
      final food = HeatmapFilter.category('food').stored;
      await tester.runAsync(() => settings.setHeatmapFilter(food));
      // The widget shows all spending: a pick of its own.
      LaunchActions.instance.pending.value = LaunchAction.openHeatmap;
      await settle(tester);
      expect(find.text('All spending'), findsOneWidget);
      await back(tester);
      expect(settings.heatmapFilter, food);
      await tap(tester, monthName(month));
      expect(find.text('All spending'), findsNothing);
      expect(
        find.bySemanticsLabel('Days show Food & Dining, change'),
        findsOneWidget,
      );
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
    await tap(tester, find.bySemanticsLabel('Map look'));
    expect(settings.look, AppLook.map);
    await back(tester);
    await back(tester);
    expect(map, findsOneWidget);
    expect(details, findsNothing);

    // The map has Settings in its menu.
    await tap(tester, find.byTooltip('More'));
    await tap(tester, find.text('Settings'));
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
    await tap(tester, find.text('left, ₹250 spent of ₹9,000'));
    // The monthly budget's own page says the same.
    expect(details, findsNothing);
    expect(find.byType(LookBudgetPage), findsOneWidget);
    expect(find.text('₹7,960 left once budget bills are paid'), findsOneWidget);
    await back(tester);
    expect(map, findsOneWidget);
  });

  testWidgets('a stopped import opens Notices at its card', (tester) async {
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
    expect(find.byType(LookNoticesPage), findsOneWidget);
    expect(find.text('Nothing to answer'), findsNothing);
    await tap(tester, find.byTooltip('Back'));

    // With an update waiting too, both stand there, this one first, and the
    // map says so under its tiles.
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
    expect(find.text('Update available: v9.9.9'), findsOneWidget);
    await open();
    expect(
      tester.getTopLeft(find.text('Update available: v9.9.9')).dy,
      greaterThan(tester.getTopLeft(find.text(words)).dy),
    );
    await back(tester);
    // Classic starts on the update, as before.
    await tester.runAsync(() => settings.setLook(AppLook.classic));
    await settle(tester);
    expect(find.text('1 of 2'), findsOneWidget);
  });
}
