import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:expense_tracker/look/look_charts.dart';
import 'package:expense_tracker/look/look_part.dart';
import 'package:expense_tracker/look/look_parts.dart';
import 'package:expense_tracker/look/look_theme.dart';
import 'package:expense_tracker/look/map_month.dart';
import 'package:expense_tracker/look/month_layout.dart';
import 'package:expense_tracker/look/month_page.dart';
import 'package:expense_tracker/look/space_paint.dart';
import 'package:expense_tracker/look/split_page.dart';
import 'package:expense_tracker/look/week_page.dart';
import 'package:expense_tracker/models/spend_budget.dart';
import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/providers/settings_provider.dart';
import 'package:expense_tracker/screens/app_nav.dart';
import 'package:expense_tracker/screens/cockpit_tabs.dart';
import 'package:expense_tracker/screens/home_screen.dart';
import 'package:expense_tracker/screens/people_screen.dart';
import 'package:expense_tracker/services/drive_backup_service.dart';
import 'package:expense_tracker/services/launch_actions.dart';
import 'package:expense_tracker/services/monthly_recap.dart';
import 'package:expense_tracker/services/weekly_digest.dart';
import 'package:expense_tracker/utils/format.dart';
import 'package:expense_tracker/widgets/chart_popup.dart';
import 'package:expense_tracker/widgets/lock_gate.dart';
import 'package:expense_tracker/widgets/spending_heatmap.dart';

/// v3.1.0: the Month tab goes on under the map with budgets, the week and who
/// owes who; the parts of Month and Trends fold; the pages stay where they
/// were left.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final artifacts = File(Platform.resolvedExecutable).parent.parent.parent;
    final loader = FontLoader('Roboto');
    for (final f in Directory('${artifacts.path}/material_fonts').listSync()) {
      if (f is File &&
          const {
            'roboto-regular.ttf',
            'roboto-medium.ttf',
            'roboto-bold.ttf',
          }.contains(f.uri.pathSegments.last.toLowerCase())) {
        loader.addFont(Future.value(ByteData.sublistView(f.readAsBytesSync())));
      }
    }
    await loader.load();
  });

  final real = DateTime.now();
  final month = DateTime(real.year, real.month);
  DateTime ago(int months) => DateTime(month.year, month.month - months);
  DateTime day(int d, [int monthsAgo = 0]) =>
      DateTime(month.year, month.month - monthsAgo, d, 9);
  final today = day(20);

  /// A month as a page names it: with its year when that is another one.
  String named(DateTime m) =>
      m.year == month.year ? monthFormat.format(m) : fmtMonth(m);

  setUp(() {
    setBuiltinOverrides(const {});
    LaunchActions.instance.resetForTest();
    appLocked.value = false;
    FinanceProvider.figuresClock = () => today;
    weekClock = () => today;
    recapClock = () => today;
    heatmapClock = () => today;
  });
  tearDown(() {
    appLocked.value = true;
    FinanceProvider.figuresClock = DateTime.now;
    weekClock = DateTime.now;
    recapClock = DateTime.now;
    heatmapClock = DateTime.now;
  });

  late FinanceProvider finance;
  late SettingsProvider settings;

  Future<void> settle(WidgetTester tester, [int frames = 12]) async {
    for (var i = 0; i < frames; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<String> spend(
    String payee,
    double amount, {
    String category = 'food',
    required DateTime date,
    List<String> tags = const [],
  }) => finance.addTransaction(
    type: TxType.expense,
    categoryId: category,
    amount: amount,
    note: '',
    payee: payee,
    tags: tags,
    date: date,
  );

  const ids = [
    'shopping',
    'food',
    'bills',
    'transport',
    'health',
    'entertainment',
    'education',
  ];

  /// Eight months of eleven categories, 60 payments a month.
  Future<void> ledger() => finance.batchForTest(() async {
    final own = [
      for (final name in ['Rent', 'Pets', 'Plants', 'Gym'])
        await finance.addCategory(
          label: name,
          type: TxType.expense,
          icon: Icons.star,
          color: Colors.teal,
        ),
    ];
    for (var m = 0; m < 8; m++) {
      await spend('Rooftop', 18000, category: own.first, date: day(1, m));
      for (var p = 0; p < 56; p++) {
        final all = [...ids, ...own.skip(1)];
        await spend(
          'Shop number ${p % 17} of the long arcade',
          (120 + (p % all.length == 0 ? 400 : 0) + p * 9 % 230 + m * 3)
              .toDouble(),
          category: all[p % all.length],
          date: day(1 + p % 20, m),
        );
      }
    }
  });

  /// Food over its limit, transport nearly used up, the rest with room.
  Future<void> budgets() async {
    double used(String id, [int m = 0]) => finance
        .expenseByCategory(ago(m))
        .firstWhere((e) => e.key.id == id)
        .value;
    Future<void> own(String name, String id, double limit) => finance.addBudget(
      name: name,
      limit: limit,
      mode: BudgetMode.include,
      categoryIds: {id},
    );
    await own('Roomy', 'health', used('health') * 4);
    await own('Tight', 'transport', (used('transport') / 0.93).roundToDouble());
    await own('Burst', 'food', used('food') - 354);
  }

  Future<void> trip() async {
    await spend(
      'Sky Ferry',
      1700,
      category: 'entertainment',
      date: day(18),
      tags: const ['Goa trip'],
    );
    await finance.addBudget(
      name: 'Goa trip',
      limit: 20000,
      mode: BudgetMode.include,
      categoryIds: const {},
      tag: 'Goa trip',
      range: DateTimeRange(
        start: DateTime(month.year, month.month, 17),
        end: DateTime(month.year, month.month, 23),
      ),
    );
  }

  Future<void> debts() async {
    await finance.addTransaction(
      type: TxType.expense,
      categoryId: kPaidForOthersCategoryId,
      amount: 4100,
      note: '',
      people: const [SplitShare(name: 'Asha', amount: 4100)],
      date: day(4),
    );
    await finance.addTransaction(
      type: TxType.income,
      categoryId: kBorrowedCategoryId,
      amount: 2650,
      note: '',
      owedTo: const SplitShare(name: 'Meera', amount: 2650),
      date: day(4),
    );
  }

  Future<void> all() async {
    await ledger();
    await budgets();
    await trip();
    await debts();
  }

  Future<void> pumpHome(
    WidgetTester tester, {
    AppLook look = AppLook.map,
    Future<void> Function()? seed,
    Size size = const Size(390, 844),
    double text = 1,
    bool still = false,
    Map<String, Object> prefs = const {},
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.view.padding = const FakeViewPadding(top: 24, bottom: 24);
    tester.view.viewPadding = const FakeViewPadding(top: 24, bottom: 24);
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = text;
    if (still) {
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
    }
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    SharedPreferences.setMockInitialValues({
      'look_v1': look.name,
      'monthly_budget_v1': 60000.0,
      ...prefs,
    });
    setCustomCategories(const []);
    finance = FinanceProvider();
    settings = SettingsProvider();
    await finance.load();
    await settings.load();
    await seed?.call();
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: finance),
          ChangeNotifierProvider.value(value: settings),
          Provider<DriveBackupService>(create: (_) => DriveBackupService()),
        ],
        child: Consumer<SettingsProvider>(
          builder: (_, s, _) => MaterialApp(
            theme: appThemeFor(s.theme, Brightness.light),
            darkTheme: appThemeFor(s.theme, Brightness.dark),
            themeMode: s.mode,
            navigatorObservers: [HoldTapsOnClose()],
            home: const HomeScreen(),
          ),
        ),
      ),
    );
    await settle(tester);
  }

  BuildContext home(WidgetTester tester) =>
      tester.element(find.byType(HomeScreen, skipOffstage: false));
  Future<void> back(WidgetTester tester) async {
    await tester.binding.handlePopRoute();
    await settle(tester);
  }

  ScrollPosition scrollOf(WidgetTester tester, Finder page) => tester
      .stateList<ScrollableState>(
        find.descendant(of: page, matching: find.byType(Scrollable)),
      )
      .firstWhere((s) => s.position.axis == Axis.vertical)
      .position;

  /// Down [page] until [f] can be tapped, then taps it.
  Future<void> tap(WidgetTester tester, Finder f) async {
    await Scrollable.ensureVisible(tester.element(f.first), alignment: 0.5);
    await settle(tester, 4);
    await tester.tap(f.first);
    await settle(tester);
  }

  final map = find.byType(MapMonth);
  Map<String, Rect> blocks(WidgetTester tester) {
    // Against the page they stand on, wherever it is scrolled.
    final top = tester.getTopLeft(find.byKey(const ValueKey('left'))).dy;
    return {
      for (final e in finance.expenseByCategory(month))
        if (find.byKey(ValueKey('block-${e.key.id}')).evaluate().isNotEmpty)
          e.key.id: tester
              .getRect(find.byKey(ValueKey('block-${e.key.id}')))
              .translate(0, -top),
    };
  }

  group('the Month tab', () {
    testWidgets('goes on with budgets, the week and who owes who', (
      tester,
    ) async {
      await pumpHome(tester, seed: all);
      // The trip first, then the ones nearest their limit.
      double top(String text) => tester.getTopLeft(find.text(text)).dy;
      final order = [
        for (final t in [
          'Budgets',
          'Goa trip',
          'Burst',
          'Tight',
          'Roomy',
          'All budgets',
          'This week',
          'Who owes who',
        ])
          top(t),
      ];
      expect(order, [...order]..sort());
      expect(find.text('1 over, 1 nearly used up'), findsOneWidget);
      expect(find.text('₹354 over'), findsOneWidget);
      expect(find.text('₹18,300 left'), findsOneWidget);
      expect(find.textContaining('Trip, 3 days left'), findsOneWidget);
      // Said in words, not by a colour alone.
      final tight = tester
          .widgetList<LookMoneyLine>(find.byType(LookMoneyLine))
          .firstWhere((l) => l.title == 'Tight');
      expect(tight.figure, endsWith(' left'));
      expect(tight.sub, contains('93%. Nearly\u{00A0}used\u{00A0}up'));
      final d = buildWeekDigest(finance, weekStartOf(today), now: today);
      expect(
        find.text(
          '${fmtMoneyWhole(d.spent)}, '
          '${fmtMoneyWhole((d.spent - d.usual!).abs())} '
          '${d.spent > d.usual! ? 'over' : 'under'} usual',
        ),
        findsOneWidget,
      );
      expect(find.text('₹4,100 to get, ₹2,650 to pay'), findsOneWidget);

      for (final (line, page) in [
        ('Burst', LookBudgetPage),
        ('Goa trip', LookBudgetPage),
        ('All budgets', LookBudgetsPage),
        ('This week', LookWeekPage),
        ('Who owes who', PeopleScreen),
      ]) {
        await Scrollable.ensureVisible(
          tester.element(find.text(line)),
          alignment: 0.5,
        );
        await settle(tester, 4);
        final at = scrollOf(tester, map).pixels;
        await tester.tap(find.text(line));
        await settle(tester);
        expect(find.byType(page), findsOneWidget, reason: line);
        await back(tester);
        expect(scrollOf(tester, map).pixels, at, reason: line);
      }
    });

    testWidgets(
      'each part hides in Page layout, and an empty one is not there',
      (tester) async {
        await pumpHome(tester, seed: all);
        for (final part in MonthPart.of(MonthPartPage.tab)) {
          expect(find.text(part.label), findsOneWidget);
          await tester.runAsync(() => settings.setMonthPartHidden(part, true));
          await settle(tester);
          expect(find.text(part.label), findsNothing);
          await tester.runAsync(() => settings.setMonthPartHidden(part, false));
          await settle(tester);
        }
        await tester.runAsync(
          () => settings.setMonthPartOrder(MonthPartPage.tab, const [
            MonthPart.owed,
            MonthPart.budgets,
            MonthPart.week,
          ]),
        );
        await settle(tester);
        expect(
          tester.getTopLeft(find.text('Who owes who')).dy,
          lessThan(tester.getTopLeft(find.text('Budgets')).dy),
        );
        await tester.pumpWidget(const SizedBox());

        await pumpHome(tester, seed: ledger);
        expect(find.text('Budgets'), findsNothing);
        expect(find.text('Who owes who'), findsNothing);
        expect(find.text('This week'), findsOneWidget);
      },
    );

    testWidgets('a limit changed and a payment added show at once', (
      tester,
    ) async {
      await pumpHome(tester, seed: all);
      final roomy = finance.budgets.firstWhere((b) => b.name == 'Roomy');
      final used = finance.budgetSpentFor(roomy, month);
      await tester.runAsync(
        () => finance.updateBudget(roomy.copyWith(limit: used + 123)),
      );
      await settle(tester);
      expect(find.text('₹123 left'), findsOneWidget);
      expect(find.text('1 over, 2 nearly used up'), findsOneWidget);
      await tester.runAsync(
        () => spend('Willow', 200, category: 'health', date: day(19)),
      );
      await settle(tester);
      expect(find.text('₹77 over'), findsOneWidget);
      expect(find.text('2 over, 1 nearly used up'), findsOneWidget);
    });

    testWidgets('budgets follow the month shown, the other two are of today', (
      tester,
    ) async {
      await pumpHome(tester, seed: all);
      await tester.tap(find.byTooltip('Previous month'));
      await settle(tester);
      expect(find.text('This week'), findsNothing);
      expect(find.text('Who owes who'), findsNothing);
      expect(find.text('Goa trip'), findsNothing);
      final food = finance.budgets.firstWhere((b) => b.name == 'Burst');
      final row = tester
          .widgetList<LookMoneyLine>(find.byType(LookMoneyLine))
          .firstWhere((l) => l.title == 'Burst');
      expect(
        row.sub,
        startsWith(fmtMoneyWhole(finance.budgetSpentFor(food, ago(1)))),
      );
      await tap(tester, find.text('All budgets'));
      expect(find.text(named(ago(1))), findsOneWidget);
    });

    // Measured in v3.0.1 with this ledger: the striped block's top and bottom.
    for (final (text, top, bottom) in [
      (1.0, 443.27, 642.0),
      (1.3, 455.0, 616.2),
      (2.0, 644.0, 892.0),
    ]) {
      testWidgets('with nothing under it the map is as high as it was, '
          'text $text', (tester) async {
        await pumpHome(
          tester,
          seed: ledger,
          text: text,
          prefs: {
            'month_layout_v1':
                '{"order":[],"hidden":["budgets","week","owed"]}',
          },
        );
        final left = tester.getRect(find.byKey(const ValueKey('left')));
        expect(left.top, closeTo(top, 0.5));
        expect(left.bottom, closeTo(bottom, 0.5));
      });
    }

    for (final (size, text) in [
      (const Size(390, 844), 1.0),
      (const Size(360, 760), 1.0),
      (const Size(390, 844), 1.3),
    ]) {
      testWidgets('the next part\'s name is in sight, $size at $text', (
        tester,
      ) async {
        await pumpHome(tester, seed: all, size: size, text: text);
        final name = tester.getRect(find.text('Budgets'));
        expect(name.bottom, lessThanOrEqualTo(tester.getRect(map).bottom));
        expect(tester.takeException(), isNull);
      });
    }

    for (final look in [AppLook.map, AppLook.space]) {
      testWidgets('the map scrolls away and comes back as it was, '
          '${look.name}', (tester) async {
        await pumpHome(tester, look: look, seed: all);
        final before = blocks(tester);
        final at = tester.getRect(find.byKey(const ValueKey('left')));
        List<String> planets() => [
          for (final e
              in find
                  .descendant(of: map, matching: find.byType(CustomPaint))
                  .evaluate())
            if ((e.widget as CustomPaint).painter
                case final SpaceBlockPainter p)
              '${p.id} ${p.planet?.$1.name} ${p.planet?.$2.toStringAsFixed(2)}',
        ];
        final sky = planets();
        expect(sky.isEmpty, look != AppLook.space);
        // A drag that starts on a block moves the page, and opens nothing.
        await tester.dragFrom(
          tester.getCenter(find.byKey(const ValueKey('block-food'))),
          const Offset(0, -300),
        );
        for (var i = 0; i < 20; i++) {
          await tester.pump(const Duration(milliseconds: 16));
          expect(blocks(tester), before);
          expect(planets(), sky);
        }
        await settle(tester);
        expect(scrollOf(tester, map).pixels, greaterThan(200));
        expect(find.byType(LookPage), findsNothing);
        scrollOf(tester, map).jumpTo(scrollOf(tester, map).maxScrollExtent);
        await settle(tester);
        expect(blocks(tester), before);
        expect(planets(), sky);
        await tester.fling(map, const Offset(0, 4000), 4000);
        await settle(tester, 30);
        expect(scrollOf(tester, map).pixels, 0);
        expect(tester.getRect(find.byKey(const ValueKey('left'))), at);
        expect(blocks(tester), before);
        expect(planets(), sky);
        await tester.tap(find.byKey(const ValueKey('block-food')));
        await settle(tester);
        expect(find.text('Food & Dining'), findsWidgets);
        expect(find.byType(LookPage), findsOneWidget);
      });
    }

    for (final still in [false, true]) {
      testWidgets('Play the month brings the map back up, still $still', (
        tester,
      ) async {
        await pumpHome(tester, seed: all, still: still);
        scrollOf(tester, map).jumpTo(400);
        await settle(tester);
        await tester.tap(find.byTooltip('More'));
        await settle(tester);
        await tester.tap(find.text('Play the month'));
        await settle(tester, 6);
        expect(scrollOf(tester, map).pixels, 0);
        await tester.tap(find.byTooltip('Close the player'));
        await settle(tester);
        // What stands under it is not part of the play.
        expect(find.text('Budgets'), findsOneWidget);
      });
    }

    for (final width in [320.0, 360.0, 390.0]) {
      for (final text in [1.0, 1.3, 2.0]) {
        testWidgets('fits $width wide at text $text', (tester) async {
          await pumpHome(
            tester,
            look: width == 360 ? AppLook.space : AppLook.map,
            seed: all,
            size: Size(width, 760),
            text: text,
          );
          expect(tester.takeException(), isNull);
          final view = scrollOf(tester, map);
          for (var at = 0.0; at < view.maxScrollExtent + 300; at += 300) {
            view.jumpTo(at.clamp(0, view.maxScrollExtent));
            await tester.pump(const Duration(milliseconds: 100));
            expect(tester.takeException(), isNull);
          }
          // Whole amounts, whatever the size.
          for (final t in ['₹354 over', '₹18,300 left']) {
            final box = tester.renderObject<RenderBox>(
              find.descendant(
                of: find.text(t),
                matching: find.byType(RichText),
              ),
            );
            expect(box.size.width, greaterThan(30), reason: t);
          }
        });
      }
    }
  });

  testWidgets('the month\'s name shows it can be tapped, and the menu has '
      'Trends and Year', (tester) async {
    await pumpHome(tester, seed: ledger);
    expect(
      find.descendant(
        of: find.byType(MapTitle),
        matching: find.byType(LookPickMark),
      ),
      findsOneWidget,
    );
    for (final (name, there) in [
      ('Trends', find.text('In each block: against your usual')),
      ('Year', find.text('Months of ${month.year}')),
    ]) {
      await tester.tap(find.byTooltip('More'));
      await settle(tester);
      await tester.tap(find.text(name));
      await settle(tester);
      expect(there, findsOneWidget);
      // Back and the month before it are two signs.
      final header = find.byType(LookHeader).last;
      IconData sign(String tip) =>
          (tester
                      .widget<IconButton>(
                        find.descendant(
                          of: header,
                          matching: find.byWidgetPredicate(
                            (w) => w is IconButton && w.tooltip == tip,
                          ),
                        ),
                      )
                      .icon
                  as Icon)
              .icon!;
      expect(
        sign('Back'),
        isNot(sign(name == 'Year' ? 'Previous year' : 'Previous month')),
      );
      await back(tester);
    }
  });

  group('Budgets', () {
    LookBudgetRow row(WidgetTester tester, String name) => tester
        .widgetList<LookBudgetRow>(find.byType(LookBudgetRow))
        .firstWhere((r) => r.name == name);

    testWidgets('say what is left, and step through the months', (
      tester,
    ) async {
      await pumpHome(tester, seed: all, size: const Size(390, 3000));
      openLookBudgets(home(tester));
      await settle(tester);
      expect(find.text('₹354 over'), findsOneWidget);
      expect(find.byType(LookTripCard), findsOneWidget);
      expect(find.text('1 over, 1 nearly used up'), findsOneWidget);
      expect(
        tester
            .widget<IconButton>(
              find.ancestor(
                of: find.byTooltip('Next month'),
                matching: find.byType(IconButton),
              ),
            )
            .onPressed,
        isNull,
      );
      final place = tester.getCenter(find.byTooltip('Previous month'));
      for (final m in [1, 2]) {
        await tester.tap(find.byTooltip('Previous month'));
        await settle(tester);
        expect(find.text(named(ago(m))), findsOneWidget);
        // The arrows stay under the finger.
        expect(tester.getCenter(find.byTooltip('Previous month')), place);
        final food = finance.budgets.firstWhere((b) => b.name == 'Burst');
        expect(
          row(tester, 'Burst').spent,
          finance.budgetSpentFor(food, ago(m)),
        );
        expect(
          row(tester, 'Everything').spent,
          finance.budgetSpentInMonth(ago(m)),
        );
        expect(find.byType(LookTripCard), findsNothing);
      }
      await tap(tester, find.text('Burst'));
      expect(find.text('Burst budget, ${fmtMonth(ago(2))}'), findsNothing);
      expect(find.textContaining(fmtMonth(ago(2))), findsWidgets);
      await back(tester);
      await tester.tap(find.byTooltip('Next month'));
      await tester.pump();
      await settle(tester);
      expect(find.text(named(ago(1))), findsOneWidget);
    });

    testWidgets('the monthly one leads to them, on its own month', (
      tester,
    ) async {
      await pumpHome(tester, seed: all, size: const Size(390, 3000));
      openLookBudget(home(tester), month: ago(1));
      await settle(tester);
      expect(
        tester.getTopLeft(find.text('All budgets')).dy,
        lessThan(tester.getTopLeft(find.text('Where it went')).dy),
      );
      await tap(tester, find.text('All budgets'));
      expect(find.byType(LookBudgetsPage), findsOneWidget);
      expect(find.text(named(ago(1))), findsOneWidget);
      await back(tester);
      await back(tester);
      openLookBudget(home(tester));
      await settle(tester);
      expect(find.text('1 over, 1 nearly used up'), findsWidgets);
    });
  });

  group('parts that fold', () {
    testWidgets('no first visit is longer than two screens', (tester) async {
      await pumpHome(tester, seed: all);
      for (final view in [LookMonthView.month, LookMonthView.trends]) {
        openLookMonth(home(tester), month, view: view);
        await settle(tester);
        final p = scrollOf(tester, find.byType(LookMonthPage));
        expect(
          p.maxScrollExtent,
          lessThanOrEqualTo(p.viewportDimension),
          reason: view.name,
        );
        await back(tester);
      }
    });

    testWidgets('keep their place and height, answer folded, and stay as they '
        'were left', (tester) async {
      await pumpHome(tester, seed: ledger, size: const Size(390, 4000));
      openLookMonth(home(tester), month, view: LookMonthView.trends);
      await settle(tester);
      expect(find.textContaining(' a month on average'), findsOneWidget);
      expect(find.textContaining(' changed most, '), findsOneWidget);
      expect(find.byType(LookColumns), findsNothing);
      expect(find.text('This month so far'), findsNothing);
      final head = find.text('Last 6 months');
      Rect line() => tester.getRect(
        find.ancestor(of: head, matching: find.byType(InkWell)).first,
      );
      final before = line();
      await tester.tap(head);
      await settle(tester);
      expect(find.byType(LookColumns), findsOneWidget);
      expect(line(), before);
      await back(tester);

      // For a phone that starts again too.
      final again = SettingsProvider();
      await tester.runAsync(again.load);
      expect(
        again.isSectionCollapsed(LookPart.keyOf('sixMonths', open: false)),
        isTrue,
      );
      openLookMonth(home(tester), ago(1), view: LookMonthView.trends);
      await settle(tester);
      expect(find.byType(LookColumns), findsOneWidget);
      await tester.tap(find.textContaining('6 months till'));
      await settle(tester);
      expect(find.byType(LookColumns), findsNothing);
    });

    testWidgets('a widget\'s tap opens its part for that visit alone', (
      tester,
    ) async {
      await pumpHome(tester, seed: ledger);
      LaunchActions.instance.pending.value = LaunchAction.openBreakdown;
      await settle(tester);
      expect(find.textContaining('% of the month'), findsWidgets);
      await back(tester);
      openLookMonth(home(tester), month);
      await settle(tester);
      expect(find.textContaining('% of the month'), findsNothing);
    });
  });

  for (final text in [1.0, 1.3]) {
    testWidgets('a tapped month of the year has its figures beside it at once, '
        'text $text', (tester) async {
      await pumpHome(tester, seed: ledger, text: text);
      openLookMonth(home(tester), month, view: LookMonthView.year);
      await settle(tester);
      final columns = find.byType(LookColumns);
      final chart = tester.getRect(columns);
      expect(find.byType(LookColumnsKey), findsOneWidget);
      expect(find.text('Spent, with its figure on top'), findsOneWidget);
      final shown = ago(0);
      final at = find.descendant(
        of: columns,
        matching: find.text(shortMonthFormat.format(shown)),
      );
      await tester.tap(at);
      await settle(tester);
      final popup = tester.getRect(find.byType(ChartPopup));
      expect(popup.top, greaterThanOrEqualTo(0));
      expect(popup.bottom, lessThanOrEqualTo(844));
      for (final words in [
        fmtMoneyWhole(finance.expenseInMonth(shown)),
        'Left over',
        'Open ${fmtMonth(shown)}',
      ]) {
        expect(
          find.descendant(
            of: find.byType(ChartPopup),
            matching: find.text(words),
          ),
          findsOneWidget,
          reason: words,
        );
      }
      // Nothing under it moved, and the key is still there.
      expect(tester.getRect(columns), chart);
      expect(find.byType(LookColumnsKey), findsOneWidget);
      await tester.tap(find.text('Open ${fmtMonth(shown)}'));
      await settle(tester);
      expect(find.byType(ChartPopup), findsNothing);
      expect(find.text('Day by day'), findsOneWidget);
    });
  }

  testWidgets(
    'the page opens where it was left, coming back from another tab',
    (tester) async {
      await pumpHome(tester, seed: ledger);
      Future<void> title() async {
        await tester.tap(find.byType(LookPickMark).hitTestable().first);
        await settle(tester);
      }

      final page = find.byType(LookMonthPage);
      await title();
      await tester.tap(find.widgetWithText(LookChip, 'Trends'));
      await settle(tester);
      scrollOf(tester, page).jumpTo(300);
      await settle(tester, 3);
      await back(tester);
      AppNav.instance.openHomeTab(home(tester), kHomeTabAccounts);
      await settle(tester);
      AppNav.instance.openHomeTab(home(tester), kHomeTabDashboard);
      await settle(tester);
      await title();
      expect(find.text('Usual by this day'), findsNothing);
      expect(tester.widget<LookMonthPage>(page).view, LookMonthView.trends);
      expect(scrollOf(tester, page).pixels, 300);
      // Each of the three has its own place.
      await tester.drag(page, const Offset(0, 600));
      await settle(tester);
      await tester.tap(find.widgetWithText(LookChip, '${month.year}'));
      await settle(tester);
      expect(scrollOf(tester, page).pixels, 0);
      await back(tester);
      await title();
      expect(find.text('Months of ${month.year}'), findsOneWidget);
      await back(tester);
      // A link says itself where it leads, and changes nothing of it.
      LaunchActions.instance.pending.value = LaunchAction.openPace;
      await settle(tester);
      expect(tester.widget<LookMonthPage>(page).view, LookMonthView.trends);
      await back(tester);
      await title();
      expect(tester.widget<LookMonthPage>(page).view, LookMonthView.year);
    },
  );

  testWidgets('small categories are measured against the whole month', (
    tester,
  ) async {
    await pumpHome(tester, seed: all, size: const Size(390, 3000));
    final spent = finance.expenseByCategory(month);
    final total = spent.fold(0.0, (s, e) => s + e.value);
    openLookSplit(
      home(tester),
      LookSplit.few,
      month,
      only: {for (final e in spent.skip(1)) e.key.id},
    );
    await settle(tester);
    for (final e in spent.skip(1)) {
      final line = tester
          .widgetList<LookMoneyLine>(find.byType(LookMoneyLine))
          .firstWhere((l) => l.title == e.key.label);
      expect((line.bar! as LookBar).share, closeTo(e.value / total, 0.0001));
      expect(
        line.sub,
        startsWith('${(e.value / total * 100).round()}% of the month'),
      );
      if (e.key.id == 'food') {
        final limit = finance.budgets
            .firstWhere((b) => b.name == 'Burst')
            .limit;
        final over = fmtMoneyWhole(e.value - limit);
        expect(
          line.sub,
          endsWith('$over over its ${fmtMoneyWhole(limit)} budget'),
        );
      }
    }
  });

  test('shares in words', () {
    expect(
      shareWords(9049, 103493, limit: 12000),
      '9% of the month, budget ₹12,000',
    );
    expect(
      shareWords(12427, 103493, limit: 12000),
      '12% of the month, ₹427 over its ₹12,000 budget',
    );
    expect(shareWords(100, 103493), 'Under 1% of the month');
    expect(shareWords(0, 0), '');
  });

  test('a layout stored before keeps its choices', () {
    final old = MonthLayout.fromJson({
      'order': ['topNames', 'dayByDay', 'week', 'recap', 'soFar', 'usual'],
      'hidden': ['week', 'soFar'],
    })!;
    expect(old.hidden, {MonthPart.week});
    expect(old.order.toSet(), MonthPart.values.toSet());
    expect(
      old.order.indexOf(MonthPart.topNames),
      lessThan(old.order.indexOf(MonthPart.dayByDay)),
    );
  });

  group('from the review', () {
    LookPart part(WidgetTester tester, String title) => tester.widget<LookPart>(
      find.byWidgetPredicate((w) => w is LookPart && w.title == title),
    );

    testWidgets('a new category that changed most is not "about as usual"', (
      tester,
    ) async {
      await pumpHome(tester, seed: ledger);
      await tester.runAsync(() async {
        final id = await finance.addCategory(
          label: 'Travel',
          type: TxType.expense,
          icon: Icons.flight,
          color: Colors.blue,
        );
        await spend('Sky Ferry', 45000, category: id, date: day(12));
      });
      openLookMonth(home(tester), month, view: LookMonthView.trends);
      await settle(tester);
      expect(
        part(tester, 'Categories vs usual').sub,
        'Travel changed most, +₹45,000',
      );
    });

    testWidgets('the heading of Budgets counts the rows under it', (
      tester,
    ) async {
      await pumpHome(
        tester,
        seed: () async {
          await ledger();
          await budgets();
        },
        size: const Size(390, 3000),
        prefs: {'monthly_budget_v1': 5000.0},
      );
      openLookBudgets(home(tester));
      await settle(tester);
      expect(find.text('2 over, 1 nearly used up'), findsOneWidget);
    });

    testWidgets('an ended trip over its limit is not called near none', (
      tester,
    ) async {
      await pumpHome(tester, seed: ledger, size: const Size(390, 3000));
      await tester.runAsync(() async {
        await spend('Sky', 3000, date: day(15), tags: const ['Goa']);
        await finance.addBudget(
          name: 'Goa',
          limit: 1000,
          mode: BudgetMode.include,
          categoryIds: const {},
          tag: 'Goa',
          range: DateTimeRange(start: day(14), end: day(18)),
        );
      });
      openLookBudget(home(tester));
      await settle(tester);
      expect(find.text('1 more'), findsOneWidget);
      expect(find.textContaining('none near'), findsNothing);
    });

    testWidgets('a budget used to the last rupee is used up', (tester) async {
      await pumpHome(tester, seed: ledger, size: const Size(390, 3000));
      await tester.runAsync(
        () => finance.addBudget(
          name: 'Even',
          limit: finance
              .expenseByCategory(month)
              .firstWhere((e) => e.key.id == 'food')
              .value
              .roundToDouble(),
          mode: BudgetMode.include,
          categoryIds: const {'food'},
        ),
      );
      openLookBudgets(home(tester));
      await settle(tester);
      expect(find.textContaining('Used\u{00A0}up'), findsOneWidget);
    });

    testWidgets('space promises no month that is not on record', (
      tester,
    ) async {
      await pumpHome(
        tester,
        look: AppLook.space,
        size: const Size(390, 3000),
        seed: () async {
          for (var d = 3; d < 20; d++) {
            await spend('Shop $d', 300.0 + d, date: day(d));
          }
        },
      );
      openLookMonth(home(tester), month, view: LookMonthView.trends);
      await settle(tester);
      expect(part(tester, 'Day by day').sub, 'Each day, beside another month');
    });

    testWidgets('the details of another month open at their top', (
      tester,
    ) async {
      await pumpHome(tester, seed: ledger);
      Finder title() => find.descendant(
        of: find.byType(MapTitle),
        matching: find.byType(LookPickMark),
      );
      double at() => scrollOf(tester, find.byType(LookMonthPage)).pixels;
      await tester.tap(title());
      await settle(tester);
      final p = scrollOf(tester, find.byType(LookMonthPage));
      p.jumpTo(p.maxScrollExtent);
      await settle(tester);
      final left = at();
      expect(left, greaterThan(100));
      await back(tester);
      await tester.tap(title());
      await settle(tester);
      expect(at(), left);
      await back(tester);
      await tester.tap(find.byTooltip('Previous month'));
      await settle(tester);
      await tester.tap(title());
      await settle(tester);
      expect(at(), 0);
    });
  });
}
