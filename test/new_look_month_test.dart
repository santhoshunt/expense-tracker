import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:expense_tracker/look/compare_page.dart';
import 'package:expense_tracker/look/day_grid.dart';
import 'package:expense_tracker/look/history_page.dart';
import 'package:expense_tracker/look/look_charts.dart';
import 'package:expense_tracker/look/look_part.dart';
import 'package:expense_tracker/look/look_parts.dart';
import 'package:expense_tracker/look/look_theme.dart';
import 'package:expense_tracker/look/map_layout.dart' show kMapGap;
import 'package:expense_tracker/look/map_month.dart';
import 'package:expense_tracker/look/month_layout.dart';
import 'package:expense_tracker/look/month_page.dart';
import 'package:expense_tracker/look/notices_page.dart';
import 'package:expense_tracker/look/payment_row.dart';
import 'package:expense_tracker/look/recap_page.dart';
import 'package:expense_tracker/look/split_page.dart';
import 'package:expense_tracker/look/trend_map.dart';
import 'package:expense_tracker/look/week_page.dart';
import 'package:expense_tracker/models/account.dart';
import 'package:expense_tracker/models/dashboard_layout.dart';
import 'package:expense_tracker/models/spend_budget.dart';
import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/providers/settings_provider.dart';
import 'package:expense_tracker/screens/accounts_screen.dart';
import 'package:expense_tracker/screens/app_nav.dart';
import 'package:expense_tracker/screens/cockpit_tabs.dart';
import 'package:expense_tracker/screens/dashboard_screen.dart';
import 'package:expense_tracker/screens/home_screen.dart';
import 'package:expense_tracker/screens/people_screen.dart';
import 'package:expense_tracker/screens/search_screen.dart';
import 'package:expense_tracker/screens/transactions_screen.dart';
import 'package:expense_tracker/services/comparison_series.dart';
import 'package:expense_tracker/services/drive_backup_service.dart';
import 'package:expense_tracker/services/launch_actions.dart';
import 'package:expense_tracker/services/merchant_stats.dart';
import 'package:expense_tracker/services/monthly_recap.dart';
import 'package:expense_tracker/services/recurring_detector.dart';
import 'package:expense_tracker/services/safe_to_spend.dart';
import 'package:expense_tracker/services/spend_comparison.dart';
import 'package:expense_tracker/services/spend_history.dart';
import 'package:expense_tracker/services/weekly_digest.dart';
import 'package:expense_tracker/utils/format.dart';
import 'package:expense_tracker/widgets/budget_dialog.dart';
import 'package:expense_tracker/widgets/lock_gate.dart';
import 'package:expense_tracker/widgets/spending_heatmap.dart';

/// The new look's Month, Trends, Year, Day by day, category, week and recap
/// pages: every figure against the function Classic shows it from, every
/// action that stores something once in Classic and once in New, and every
/// way in.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // The phone's own font: the test font's letters are twice as wide.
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

  // The 20th of the running month, so every case has days gone and to come.
  final real = DateTime.now();
  final month = DateTime(real.year, real.month);
  DateTime ago(int months) => DateTime(month.year, month.month - months);
  DateTime day(int d, [int monthsAgo = 0]) =>
      DateTime(month.year, month.month - monthsAgo, d, 9);
  var today = day(20);

  void setClocks() {
    FinanceProvider.figuresClock = () => today;
    weekClock = () => today;
    recapClock = () => today;
    heatmapClock = () => today;
  }

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    setCustomCategories(const []);
    setBuiltinOverrides(const {});
    LaunchActions.instance.resetForTest();
    appLocked.value = false;
    today = day(20);
    setClocks();
  });
  tearDown(() {
    LaunchActions.instance.resetForTest();
    appLocked.value = true;
    FinanceProvider.figuresClock = DateTime.now;
    weekClock = DateTime.now;
    recapClock = DateTime.now;
    heatmapClock = DateTime.now;
  });

  late FinanceProvider finance;
  late SettingsProvider settings;

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> pumpHome(
    WidgetTester tester, {
    AppLook look = AppLook.map,
    Map<String, Object> prefs = const {},
    Future<void> Function()? seed,
    Size size = const Size(390, 844),
    double text = 1,
    bool still = false,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = text;
    if (still) {
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
    }
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    SharedPreferences.setMockInitialValues({
      'look_v1': look.name,
      // Every part open: what stands in them is looked at here, how they fold
      // in v310_month_test.
      'collapsed_sections_v1': [
        for (final id in [
          'weekday',
          'counts',
          'byCategory',
          'topNames',
          'usual',
          'categories',
          'sixMonths',
        ])
          LookPart.keyOf(id, open: false),
      ],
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

  Future<void> tap(WidgetTester tester, Finder f) async {
    await Scrollable.ensureVisible(tester.element(f.first), alignment: 0.5);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(f.first);
    await settle(tester);
  }

  Future<void> back(WidgetTester tester) async {
    await tester.binding.handlePopRoute();
    await settle(tester);
  }

  /// The words on [page], spoken ones too.
  Iterable<String> words(WidgetTester tester, Type page) sync* {
    for (final e
        in find
            .descendant(of: find.byType(page), matching: find.byType(Text))
            .evaluate()) {
      final t = e.widget as Text;
      yield t.data ?? t.textSpan!.toPlainText();
    }
    for (final e
        in find
            .descendant(of: find.byType(page), matching: find.byType(Semantics))
            .evaluate()) {
      final p = (e.widget as Semantics).properties;
      yield '${p.label} ${p.value} ${p.hint}';
    }
  }

  /// The figure a [LookMoneyLine] called [title] ends with.
  String figureOf(WidgetTester tester, String title) => tester
      .widgetList<LookMoneyLine>(find.byType(LookMoneyLine))
      .firstWhere((l) => l.title == title, orElse: () => fail('no "$title"'))
      .figure;
  String big(WidgetTester tester) =>
      tester.widget<LookFigure>(find.byType(LookFigure)).figure;

  Future<String> spend(
    String payee,
    double amount, {
    String category = 'food',
    required DateTime date,
    TxType type = TxType.expense,
    List<String> tags = const [],
  }) => finance.addTransaction(
    type: type,
    categoryId: category,
    amount: amount,
    note: '',
    payee: payee,
    tags: tags,
    date: date,
  );

  Map<String, Object> waiting(double amount) => {
    'transactions_v1': jsonEncode([
      Tx(
        id: 'p1',
        type: TxType.expense,
        categoryId: 'food',
        amount: amount,
        note: 'Test alert',
        date: day(19),
        pending: true,
      ).toJson(),
    ]),
  };

  /// Seven months and a year ago, eleven categories, a tag, a group, savings
  /// and pay.
  Future<void> ledger() async {
    final ids = [
      for (final name in ['Rent', 'Pets', 'Plants', 'Gym'])
        await finance.addCategory(
          label: name,
          type: TxType.expense,
          icon: Icons.star,
          color: Colors.teal,
        ),
    ];
    final group = await finance.addGroup(label: 'Home', color: Colors.brown);
    await finance.assignCategoryToGroup(ids[0], group);
    const plan = [
      ('food', 'Fern Cafe', 5200.0),
      ('shopping', 'Kite Stores', 4300.0),
      ('transport', 'Tern Cabs', 3100.0),
      ('bills', 'Lark Fibre', 2700.0),
      ('health', 'Willow Clinic', 1800.0),
      ('entertainment', 'Reel House', 1200.0),
      ('education', 'Paper Heron', 900.0),
    ];
    for (final m in [0, 1, 2, 3, 4, 5, 6, 12, 13]) {
      await spend('Rooftop', 18000, category: ids[0], date: day(1, m));
      for (final (i, (c, name, amount)) in plan.indexed) {
        await spend(
          name,
          amount + (m * 37 * (i + 1)) % 500,
          category: c,
          date: day(2 + i * 2, m),
          tags: c == 'transport' ? const ['Goa trip'] : const [],
        );
        await spend('$name Two', 100.0 + i * 10, category: c, date: day(24, m));
      }
      for (final (i, id) in ids.skip(1).indexed) {
        await spend('Shop $i', 300.0 - i * 70, category: id, date: day(5, m));
      }
      await spend(
        'Studio Kite',
        92000,
        category: 'salary',
        type: TxType.income,
        date: day(1, m),
      );
      await spend(
        '',
        10000,
        category: kSavingsTransferCategoryId,
        date: day(3, m),
      );
    }
  }

  void showMonth(
    WidgetTester tester, [
    LookMonthView view = LookMonthView.month,
    int monthsAgo = 0,
  ]) => openLookMonth(home(tester), ago(monthsAgo), view: view);

  /// Tall enough for a whole page, so nothing has to be scrolled to.
  const tall = Size(390, 6000);

  group('figures', () {
    testWidgets('a month: Classic\'s totals, categories and names', (
      tester,
    ) async {
      await pumpHome(tester, seed: ledger, size: tall);
      for (final m in [0, 1]) {
        showMonth(tester, LookMonthView.month, m);
        await settle(tester);
        expect(big(tester), fmtMoneyWhole(finance.expenseInMonth(ago(m))));
        for (final (box, value) in [
          ('Came in', finance.incomeInMonth(ago(m))),
          ('Moved to savings', finance.savingsOutflowInMonth(ago(m))),
        ]) {
          expect(
            find.bySemanticsLabel('$box, ${fmtMoneyWhole(value)}'),
            findsOneWidget,
          );
        }
        final spent = finance.expenseByCategory(ago(m));
        expect(
          find.textContaining('${spent.length} categories, '),
          findsOneWidget,
        );
        await tap(tester, find.text('Show all ${spent.length} categories'));
        for (final e in spent) {
          expect(figureOf(tester, e.key.label), fmtMoneyWhole(e.value));
        }
        final names = topMerchants(
          finance.countedTransactions,
          month: ago(m),
          limit: 1 << 20,
          alias: finance.merchantAlias,
          spendOf: finance.netSpendOf,
        );
        expect(find.textContaining('${names.length} names, '), findsOneWidget);
        await tap(tester, find.text('Show all ${names.length} names'));
        for (final n in names) {
          expect(figureOf(tester, n.label), fmtMoneyWhole(n.total));
        }
        // Each day of the grid, and nothing on a day with nothing.
        final byDay = finance.expenseByDayInMonth(ago(m));
        for (final MapEntry(key: d, value: v) in byDay.entries) {
          expect(
            find.bySemanticsLabel(
              RegExp('^$d ${fmtMonth(ago(m))}, spent ${fmtMoneyWhole(v)}'),
            ),
            findsOneWidget,
          );
        }
        expect(find.text(heatmapTotalLine(byDay)), findsOneWidget);
        final week = finance.avgExpenseByWeekday();
        for (final (i, v) in week.indexed) {
          final name = weekdayFormat.format(DateTime(2026, 6, 1 + i));
          expect(
            find.bySemanticsLabel('$name, ${fmtMoneyWhole(v)} on average'),
            findsOneWidget,
          );
        }
        await back(tester);
      }
    });

    testWidgets('Trends: the comparison\'s, and a map in the order of money', (
      tester,
    ) async {
      await pumpHome(tester, seed: ledger, size: tall);
      for (final m in [0, 1]) {
        showMonth(tester, LookMonthView.trends, m);
        await settle(tester);
        final c = buildMonthComparison(finance, ago(m), now: today);
        expect(c.usualMonths, greaterThanOrEqualTo(kMinUsualMonths));
        expect(big(tester), signedMoney(c.vsPrevious.delta));
        final map = tester.widget<TrendMap>(find.byType(TrendMap));
        final spent = c.categories.where((e) => e.actual > 0).toList()
          ..sort((a, b) => b.actual.compareTo(a.actual));
        expect(
          [for (final b in map.blocks) (b.category.id, b.amount, b.change)],
          [for (final e in spent.take(9)) (e.category.id, e.actual, e.delta)],
        );
        for (final b in map.blocks) {
          // The line ends at the block's own figure, on the month's total.
          expect(b.months.last, b.amount);
          expect(b.months, hasLength(6));
          expect(
            b.months.first,
            finance
                .expenseByCategory(ago(m + 5))
                .firstWhere((e) => e.key.id == b.category.id)
                .value,
          );
        }
        final areas = [
          for (final b in map.blocks)
            switch (tester.getSize(
              find.byKey(ValueKey('trend-${b.category.id}')),
            )) {
              final s => s.width * s.height,
            },
        ];
        for (var i = 1; i < areas.length; i++) {
          expect(areas[i], lessThanOrEqualTo(areas[i - 1] * 1.002));
        }
        // What has no block is on the line under the map, and on its page.
        final rest = spent.skip(9).toList();
        final sum = fmtMoneyWhole(rest.fold(0.0, (s, e) => s + e.actual));
        final line = '${rest.length} smaller categories';
        expect(figureOf(tester, line), sum);
        await tap(tester, find.text(line));
        expect(big(tester), sum);
        for (final e in rest) {
          expect(figureOf(tester, e.category.label), fmtMoneyWhole(e.actual));
        }
        expect(find.byType(LookMoneyLine), findsNWidgets(rest.length));
        await back(tester);
        // Against usual, in words and in the list.
        expect(
          figureOf(tester, m == 0 ? 'Usual by this day' : 'Usual month'),
          fmtMoneyWhole(c.vsUsual.reference),
        );
        await tap(
          tester,
          find.text('Show all ${c.categories.length} categories'),
        );
        for (final e in c.categories) {
          final figure = figureOf(tester, e.category.label);
          expect(
            figure,
            e.state == CompareState.ok && !e.negligible
                ? signedMoney(e.delta)
                : '',
          );
        }
        await back(tester);
      }
    });

    testWidgets('Day by day agrees with Trends and names what waits', (
      tester,
    ) async {
      await pumpHome(tester, seed: ledger, size: tall, prefs: waiting(1530));
      final c = buildMonthComparison(finance, month, now: today);
      final s = buildComparisonSeries(
        finance,
        month,
        now: today,
        lastMonthOnRecord: true,
      );
      openLookCompare(home(tester), month);
      await settle(tester);
      expect(s.waiting, 1530);
      expect(s.actual.last - s.confirmed.last, 1530);
      expect(big(tester), signedMoney(c.vsPrevious.delta));
      expect(find.text('₹1,530 more waits for review'), findsOneWidget);
      final name = monthFormat.format(month);
      expect(
        figureOf(tester, '$name by the 20th'),
        fmtMoneyWhole(c.vsPrevious.actual),
      );
      // Against usual, and the year before.
      await tap(tester, find.widgetWithText(LookChip, 'Usual'));
      expect(big(tester), signedMoney(c.vsUsual.delta));
      await tap(tester, find.widgetWithText(LookChip, fmtMonth(ago(12))));
      final year = finance.expenseInMonthThrough(ago(12), 20);
      expect(big(tester), signedMoney(c.vsPrevious.actual - year));
      // A day ahead has the other month's figure alone.
      final slider = tester.widget<Slider>(find.byType(Slider));
      slider.onChanged!(27);
      await settle(tester);
      expect(find.text('No figures after today'), findsOneWidget);
      expect(
        big(tester),
        fmtMoneyWhole(finance.expenseInMonthThrough(ago(12), 27)),
      );
      expect(find.byType(LookMoneyLine), findsNWidgets(2));
    });

    testWidgets('the year: its totals, months, categories and tags', (
      tester,
    ) async {
      await pumpHome(tester, seed: ledger, size: tall);
      for (final start in YearStart.values) {
        await tester.runAsync(() => settings.setYearStart(start));
        final sm = start.month;
        final year = month.month >= sm ? month.year : month.year - 1;
        showMonth(tester, LookMonthView.year);
        await settle(tester);
        expect(
          big(tester),
          fmtMoneyWhole(finance.expenseInYear(year, startMonth: sm)),
        );
        final spend = finance.expenseByCategoryInYear(year, startMonth: sm);
        final all = find.text('Show all ${spend.length} categories');
        if (all.evaluate().isNotEmpty) await tap(tester, all.last);
        final shown = {
          for (final l in tester.widgetList<LookMoneyLine>(
            find.byType(LookMoneyLine),
          ))
            if (l.sub.contains('% of the year')) l.title: l.figure,
        };
        expect(shown, {
          for (final e in spend) e.key.label: fmtMoneyWhole(e.value),
        });
        final columns = tester
            .widget<LookColumns>(find.byType(LookColumns))
            .columns;
        expect(columns, hasLength(12));
        expect(
          columns.fold(0.0, (s, c) => s + c.value),
          closeTo(finance.expenseInYear(year, startMonth: sm), 0.01),
        );
        await tap(tester, find.text('By tag'));
        final tags = finance.expenseByTagInYear(year, startMonth: sm);
        expect(
          figureOf(tester, tags.first.tag),
          fmtMoneyWhole(tags.first.spent),
        );
        await back(tester);
        await back(tester);
      }
    });

    testWidgets('a category and a name: the history, and its own rows', (
      tester,
    ) async {
      await pumpHome(tester, seed: ledger, size: tall);
      for (final subject in const [
        HistorySubject.category('food', 'Food & Dining'),
        HistorySubject.merchant('expense|fern cafe', 'Fern Cafe'),
      ]) {
        openLookHistory(home(tester), subject, month);
        await settle(tester);
        final h = buildSpendHistory(
          finance,
          subject: subject,
          months: [for (var i = 11; i >= 0; i--) ago(i)],
          now: today,
        );
        expect(h.anchorAmount, greaterThan(0));
        expect(big(tester), fmtMoneyWhole(h.anchorAmount));
        expect(
          find.textContaining('Usually ${fmtMoneyWhole(h.usual!)} a month'),
          findsOneWidget,
        );
        for (final i in [11, 10]) {
          await tap(
            tester,
            find.bySemanticsLabel(
              '${fmtMonth(h.months[i])}, ${fmtMoneyWhole(h.amounts[i])}',
            ),
          );
          expect(big(tester), fmtMoneyWhole(h.amounts[i]));
          final rows = historyRows(finance, subject, [h.months[i]]);
          expect(rows, hasLength(h.counts[i]));
          expect(
            rows.fold(0.0, (s, t) => s + finance.netSpendOf(t)),
            closeTo(h.amounts[i], 0.01),
          );
          expect(find.text('${rows.length}'), findsWidgets);
        }
        await tap(tester, find.text('All payments'));
        expect(find.byType(TransactionsScreen).hitTestable(), findsOneWidget);
      }
    });

    testWidgets('a week and a recap', (tester) async {
      await pumpHome(tester, seed: ledger, size: tall);
      openLookWeek(home(tester), day(3));
      await settle(tester);
      final d = buildWeekDigest(finance, weekStartOf(day(3)), now: today);
      expect(d.spent, greaterThan(0));
      expect(big(tester), fmtMoneyWhole(d.spent));
      expect(find.bySemanticsLabel('Payments, ${d.count}'), findsOneWidget);
      final columns = tester
          .widget<LookColumns>(find.byType(LookColumns))
          .columns;
      expect([for (final c in columns) c.value], d.byDay);
      for (final e in d.topCategories) {
        expect(find.text(fmtMoneyWhole(e.value)), findsWidgets);
      }
      await back(tester);

      openLookRecap(home(tester), ago(1));
      await settle(tester);
      final r = buildRecapFor(finance, settings, ago(1))!;
      expect(big(tester), fmtMoneyWhole(r.spent));
      final top = r.topCategories.fold(0.0, (s, e) => s + e.value);
      final others = finance.expenseByCategory(ago(1)).length - 3;
      expect(
        find.bySemanticsLabel(
          'The rest, ${fmtMoneyWhole(r.spent - top)} in $others categories',
        ),
        findsOneWidget,
      );
      expect(
        figureOf(tester, r.topMerchant!.label),
        fmtMoneyWhole(r.topMerchant!.total),
      );
      await tap(tester, find.byKey(const ValueKey('recap-rest')));
      expect(big(tester), fmtMoneyWhole(r.spent - top));
      expect(find.byType(LookMoneyLine), findsNWidgets(others));
    });

    testWidgets('groups, tags and moved money add up to their figure', (
      tester,
    ) async {
      await pumpHome(tester, seed: ledger, size: tall);
      openLookSplit(home(tester), LookSplit.groups, month);
      await settle(tester);
      final groups = finance.groupSpendInMonth(month);
      expect(big(tester), fmtMoneyWhole(groups.fold(0.0, (s, g) => s + g.$2)));
      expect(find.byType(LookMoneyLine), findsNWidgets(groups.length));
      await back(tester);

      openLookSplit(home(tester), LookSplit.tags, month);
      await settle(tester);
      final out =
          finance.expenseInMonth(month) + finance.transferOutInMonth(month);
      expect(big(tester), fmtMoneyWhole(out));
      final tag = finance.expenseByTagInMonth(month).single;
      expect(find.text('${(tag.spent / out * 100).round()}%'), findsOneWidget);
      await back(tester);

      openLookSplit(home(tester), LookSplit.moved, month);
      await settle(tester);
      expect(big(tester), fmtMoneyWhole(finance.transferOutInMonth(month)));
      expect(figureOf(tester, 'To savings'), '−₹10,000');
    });

    testWidgets('the monthly budget says what waits and what is due', (
      tester,
    ) async {
      await pumpHome(
        tester,
        seed: () async {
          await ledger();
          await finance.addReminder(
            name: 'Test water',
            dayOfMonth: 24,
            expectedAmount: 700,
            categoryId: 'bills',
          );
        },
        size: tall,
        prefs: {...waiting(1530), 'monthly_budget_v1': 60000.0},
      );
      openLookBudget(home(tester));
      await settle(tester);
      expect(pendingSpendCountIn(finance, month), 1);
      expect(figureOf(tester, 'Waiting for review'), '₹1,530');
      final due = tester
          .widgetList<LookMoneyLine>(find.byType(LookMoneyLine))
          .firstWhere((l) => l.title == 'Bills due');
      final safe = computeSafeToSpend(
        finance,
        cap: 60000,
        patterns: detectRecurringPatterns(
          finance.countedTransactions,
          now: today,
        ),
        hidden: const {},
        now: today,
      )!;
      expect(due.figure, fmtMoneyWhole(safe.billsDue));
      expect(due.sub, startsWith('${safe.bills.length} bill'));
    });
  });

  test('trend blocks: never larger than one with more money', () {
    final random = math.Random(7);
    var drawn = 0;
    for (var run = 0; run < 400; run++) {
      final n = 1 + random.nextInt(9);
      final money = [
        for (var i = 0; i < n; i++)
          10.0 + math.pow(random.nextDouble(), 3) * 30000,
      ]..sort((a, b) => b.compareTo(a));
      final width = [296.0, 336.0, 366.0][run % 3];
      final least = [
        for (var i = 0; i < n; i++)
          Size(70 + random.nextDouble() * 50, 110 + random.nextDouble() * 40),
      ];
      final size = Size(width, 380 + random.nextDouble() * 700);
      final rows = trendRows(money, least: least, size: size);
      if (rows == null) continue;
      drawn++;
      expect(
        rows.fold(-kMapGap, (s, r) => s + r.height + kMapGap),
        closeTo(size.height, 0.1),
      );
      var i = 0;
      var last = double.infinity;
      for (final r in rows) {
        expect(
          r.widths.fold(-kMapGap, (s, w) => s + w + kMapGap),
          closeTo(width, 0.1),
        );
        for (final w in r.widths) {
          expect(w, greaterThanOrEqualTo(least[i].width - 0.1));
          expect(r.height, greaterThanOrEqualTo(least[i].height - 0.1));
          expect(w * r.height, lessThanOrEqualTo(last * 1.002));
          last = w * r.height;
          i++;
        }
      }
      expect(i, n);
    }
    expect(drawn, greaterThan(200));
    // Where the words alone fill the height, the map grows for the money.
    const month = [18000.0, 6760.0, 6720.0, 5160.0, 2700.0, 2480.0, 1200.0];
    final least = [for (final _ in month) const Size(96, 150)];
    final low = trendRows(month, least: least, size: const Size(296, 460))!;
    final grown = trendRowsFrom(460, month, least: least, width: 296);
    expect(trendOff(month, low), greaterThan(0.35));
    expect(trendOff(month, grown), lessThan(trendOff(month, low)));
    double first(TrendRows r, int i) => [
      for (final row in r)
        for (final w in row.widths) w * row.height,
    ][i];
    expect(first(grown, 0) / first(grown, 1), greaterThan(1.7));
    // Given the room, twice the money is about twice the block.
    final two = trendRows(
      [2000, 1000],
      least: const [Size(80, 100), Size(80, 100)],
      size: const Size(364, 460),
    )!;
    final areas = [
      for (final r in two)
        for (final w in r.widths) w * r.height,
    ];
    expect(areas[0] / areas[1], closeTo(2, 0.05));
  });

  /// Everything stored, in words that are the same on two runs.
  String stored() {
    final ids = <String, String>{};
    return jsonEncode([
          finance.exportData(),
          settings.toBackupMap(),
          settings.recapDismissed,
        ])
        .replaceAllMapped(
          RegExp(r'[a-z]+_\d{12,}(_\d+)?|"(g|manual:)?\d{13,}[-_\d]*"'),
          (m) => ids.putIfAbsent(m[0]!, () => 'id${ids.length}'),
        )
        .replaceAll(RegExp(r'T\d\d:\d\d:\d\d(\.\d+)?Z?'), '')
        .replaceAll(RegExp(r'"exportedAt":"[^"]*"'), '');
  }

  /// Runs an action in Classic and in New over the same ledger. Both change
  /// something, store the same, and with [undo] go back to how it was.
  void paired(
    String name, {
    required Future<void> Function(WidgetTester tester) classic,
    required Future<void> Function(WidgetTester tester) modern,
    bool undo = true,
  }) => testWidgets('Classic and New store the same: $name', (tester) async {
    final after = <String>[];
    for (final look in AppLook.values) {
      await pumpHome(tester, look: look, seed: ledger, size: tall);
      final before = stored();
      await (look == AppLook.classic ? classic : modern)(tester);
      expect(stored(), isNot(before), reason: '$look changed nothing');
      after.add(stored());
      if (undo) {
        await tester.tap(find.text('Undo').last);
        await settle(tester);
        expect(stored(), before, reason: 'Undo in $look');
      }
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 6));
    }
    expect(after[1], after[0]);
  });

  group('data', () {
    Future<void> rename(WidgetTester t) async {
      await tap(t, find.text('Rename'));
      await t.enterText(find.byType(TextField).last, 'The Fern');
      await tap(t, find.text('Save').last);
    }

    paired(
      'a name changed from its history',
      classic: (t) async {
        AppNav.instance.showDashboardSection(DashboardSection.merchants);
        await settle(t);
        await tap(t, find.text('Fern Cafe'));
        await rename(t);
        await back(t);
      },
      modern: (t) async {
        openLookHistory(
          home(t),
          const HistorySubject.merchant('expense|fern cafe', 'Fern Cafe'),
          month,
        );
        await settle(t);
        await rename(t);
        expect(find.text('The Fern'), findsWidgets);
      },
    );

    paired(
      'last month\'s recap put away',
      classic: (t) async {
        today = day(3);
        await t.runAsync(() => settings.setHideIncome(false));
        AppNav.instance.showDashboardMonth(month);
        AppNav.instance.showRecap();
        finance.notifyListeners();
        await settle(t);
        await tap(t, find.text('Done'));
      },
      modern: (t) async {
        today = day(3);
        openLookRecap(home(t), ago(1));
        await settle(t);
        await tap(t, find.text('Done'));
        expect(find.byType(LookRecapPage), findsNothing);
      },
    );

    paired(
      'a budget for one category',
      undo: false,
      classic: (t) async {
        // What Set budget on its row under By category opens.
        showBudgetDialog(
          home(t),
          presetName: 'Food & Dining',
          presetMode: BudgetMode.include,
          presetCategoryIds: {'food'},
        );
        await settle(t);
        await t.enterText(
          find.widgetWithText(TextField, 'Monthly limit'),
          '6000',
        );
        await tap(t, find.text('Create budget').last);
      },
      modern: (t) async {
        openLookHistory(
          home(t),
          const HistorySubject.category('food', 'Food & Dining'),
          month,
        );
        await settle(t);
        await tap(t, find.text('Budget'));
        await t.enterText(
          find.widgetWithText(TextField, 'Monthly limit'),
          '6000',
        );
        await tap(t, find.text('Create budget').last);
      },
    );

    paired(
      'what the days are shaded by',
      undo: false,
      classic: (t) async {
        AppNav.instance.showDashboardSection(DashboardSection.heatmap);
        await settle(t);
        await tap(t, find.text('All spending'));
        await tap(t, find.text('Transport').last);
      },
      modern: (t) async {
        showMonth(t);
        await settle(t);
        await tap(t, find.text('All spending'));
        await tap(t, find.text('Transport').last);
        expect(settings.heatmapFilter, 'cat:transport');
      },
    );

    paired(
      'the order of the categories',
      undo: false,
      classic: (t) =>
          t.runAsync(() => settings.setCategorySort(CategorySort.highestSpend)),
      modern: (t) async {
        showMonth(t, LookMonthView.trends);
        await settle(t);
        await tap(t, find.text(CategorySort.highestSpend.label));
      },
    );

    paired(
      'the month the year starts in',
      undo: false,
      classic: (t) => t.runAsync(() => settings.setYearStart(YearStart.april)),
      modern: (t) async {
        showMonth(t, LookMonthView.year);
        await settle(t);
        await tap(t, find.text('April'));
      },
    );

    Future<void> hide(WidgetTester t) async {
      final hits = detectRecurring(finance.countedTransactions, now: today);
      final hit = hits.firstWhere((h) => h.label == 'Rooftop');
      showDetectedActions(home(t), hit.key, hits);
      await settle(t);
      await tap(t, find.text('Hide'));
      await tap(t, find.widgetWithText(FilledButton, 'Hide'));
    }

    paired('a spotted payment hidden', classic: hide, modern: hide);
  });

  group('ways in', () {
    const actions = [
      (LaunchAction.openRecap, LookRecapPage),
      (LaunchAction.openPace, LookMonthPage),
      (LaunchAction.openBreakdown, LookMonthPage),
      (LaunchAction.openHeatmap, LookMonthPage),
      (LaunchAction.openThisWeek, LookWeekPage),
    ];

    for (final (action, page) in actions) {
      testWidgets('${action.name}, cold and behind the lock', (tester) async {
        appLocked.value = true;
        LaunchActions.instance.pending.value = action;
        await pumpHome(tester, seed: ledger);
        expect(find.byType(page), findsNothing);
        appLocked.value = false;
        await settle(tester);
        await settle(tester);
        expect(find.byType(page), findsOneWidget);
        expect(find.byType(DashboardScreen, skipOffstage: false), findsNothing);
        await back(tester);
        expect(find.byType(MapMonth), findsOneWidget);
      });
    }

    testWidgets('each on its own view and part, on this month', (tester) async {
      await pumpHome(tester, seed: ledger);
      await tap(tester, find.byTooltip('Previous month'));
      Future<void> open(LaunchAction action) async {
        LaunchActions.instance.pending.value = action;
        await settle(tester);
      }

      await open(LaunchAction.openPace);
      expect(find.byType(TrendMap), findsOneWidget);
      await open(LaunchAction.openBreakdown);
      expect(find.text('By category').hitTestable(), findsOneWidget);
      expect(tester.getTopLeft(find.text('By category')).dy, lessThan(200));
      await open(LaunchAction.openHeatmap);
      expect(find.text('Day by day').hitTestable(), findsOneWidget);
      await back(tester);
      // The map came along from the month it stood on.
      expect(tester.widget<MapMonth>(find.byType(MapMonth)).month, month);
    });

    testWidgets('the heatmap widget shows a hidden day grid for its visit', (
      tester,
    ) async {
      await pumpHome(tester, seed: ledger);
      await tester.runAsync(
        () => settings.setMonthPartHidden(MonthPart.dayByDay, true),
      );
      LaunchActions.instance.pending.value = LaunchAction.openHeatmap;
      await settle(tester);
      expect(find.text('Day by day').hitTestable(), findsOneWidget);
      await back(tester);
      showMonth(tester);
      await settle(tester);
      expect(find.text('Day by day'), findsNothing);
    });

    testWidgets('the recap note with no month to sum up opens Trends', (
      tester,
    ) async {
      await pumpHome(tester, seed: () => spend('Fern Cafe', 100, date: day(2)));
      LaunchActions.instance.pending.value = LaunchAction.openRecap;
      await settle(tester);
      expect(find.byType(TrendMap), findsOneWidget);
    });

    testWidgets('an answer half typed is not lost to a note', (tester) async {
      await pumpHome(tester, seed: ledger);
      await tester.tap(find.byTooltip('Add'));
      await settle(tester);
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Amount'),
        '42',
      );
      await settle(tester);
      LaunchActions.instance.pending.value = LaunchAction.openThisWeek;
      await settle(tester);
      expect(find.byType(LookWeekPage), findsOneWidget);
      await back(tester);
      expect(find.text('42'), findsWidgets);
    });
  });

  group('over an open page', () {
    void bills(WidgetTester tester) => goBills(home(tester));
    final over = <(String, void Function(WidgetTester))>[
      ('the month', showMonth),
      ('Bills', bills),
      (
        'a list',
        (t) =>
            openLookPayments(home(t), const TxFilterRequest(tag: 'Goa trip')),
      ),
    ];
    // Every action that ends on a tab.
    final tabs = <(LaunchAction, Type)>[
      (LaunchAction.openToday, TransactionsScreen),
      (LaunchAction.openTransactions, TransactionsScreen),
      (LaunchAction.openChecks, TransactionsScreen),
      (LaunchAction.openAccounts, AccountsScreen),
      (LaunchAction.openCard, AccountsScreen),
      // With no Cash account there is nothing to count.
      (LaunchAction.openCountCash, AccountsScreen),
      // Its payment has gone since.
      (LaunchAction.openTransaction, TransactionsScreen),
    ];
    bool onTab(WidgetTester tester, Type page) =>
        find.byType(page).hitTestable().evaluate().isNotEmpty &&
        topRouteOf(Navigator.of(home(tester)))!.isFirst;

    for (final (action, page) in tabs) {
      testWidgets('${action.name} shows its tab, warm and locked', (
        tester,
      ) async {
        await pumpHome(tester, seed: ledger);
        for (final (name, open) in over) {
          for (final locked in [false, true]) {
            AppNav.instance.openHomeTab(home(tester), kHomeTabDashboard);
            await settle(tester);
            open(tester);
            await settle(tester);
            expect(onTab(tester, page), isFalse);
            appLocked.value = locked;
            LaunchActions.instance.pending.value = action;
            await settle(tester);
            if (locked) {
              expect(onTab(tester, page), isFalse);
              appLocked.value = false;
              await settle(tester);
            }
            expect(onTab(tester, page), isTrue, reason: '$name, $locked');
          }
        }
      });
    }

    testWidgets('what was typed stays, and Search and people come forward', (
      tester,
    ) async {
      await pumpHome(tester, seed: ledger);
      await tester.tap(find.byTooltip('Add'));
      await settle(tester);
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Amount'),
        '42',
      );
      await settle(tester);
      for (final (action, _) in tabs) {
        LaunchActions.instance.pending.value = action;
        await settle(tester);
        expect(
          find.text('42').hitTestable(),
          findsWidgets,
          reason: action.name,
        );
      }
      Navigator.of(home(tester)).popUntil((r) => r.isFirst);
      await settle(tester);

      for (final (action, page) in [
        (LaunchAction.openSearch, SearchScreen),
        (LaunchAction.openPeople, PeopleScreen),
      ]) {
        LaunchActions.instance.pending.value = action;
        await settle(tester);
        showMonth(tester);
        await settle(tester);
        LaunchActions.instance.pending.value = action;
        await settle(tester);
        expect(find.byType(page).hitTestable(), findsOneWidget);
        // Once more in front, one Back is enough.
        LaunchActions.instance.pending.value = action;
        await settle(tester);
        await back(tester);
        expect(topRouteOf(Navigator.of(home(tester)))!.isFirst, isTrue);
      }
    });
  });

  group('small dialogs, picking and two lists', () {
    testWidgets('a tap elsewhere keeps the text of a small dialog, and closes '
        'one left alone', (tester) async {
      await pumpHome(
        tester,
        seed: () =>
            finance.addAccount(name: 'Quill Bank', type: AccountType.bank),
      );
      void open() =>
          showLowBalanceDialog(home(tester), finance.accounts.first).ignore();
      open();
      await settle(tester);
      LaunchActions.instance.pending.value = LaunchAction.openAccounts;
      await settle(tester);
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.byType(AccountsScreen).hitTestable(), findsOneWidget);

      open();
      await settle(tester);
      await tester.enterText(find.byType(TextField).last, '4321');
      await tester.pump();
      for (final action in [
        LaunchAction.openToday,
        LaunchAction.openAccounts,
      ]) {
        LaunchActions.instance.pending.value = action;
        await settle(tester);
        expect(find.text('4321').hitTestable(), findsOneWidget);
      }
    });

    testWidgets('the Accounts widget opens over rules being picked', (
      tester,
    ) async {
      await pumpHome(
        tester,
        seed: () async {
          await finance.addRule('mossy', 'health');
          await finance.addRule('zephyr', 'food');
        },
      );
      goCockpitRules(home(tester));
      await settle(tester);
      await tap(tester, find.text('Select'));
      expect(find.text('0 picked'), findsOneWidget);
      LaunchActions.instance.pending.value = LaunchAction.openAccounts;
      await settle(tester);
      expect(find.text('0 picked'), findsNothing);
      expect(find.byType(AccountsScreen).hitTestable(), findsOneWidget);
    });

    testWidgets('a list keeps its menu after a list opened over it closed', (
      tester,
    ) async {
      await pumpHome(tester, seed: ledger);
      const request = TxFilterRequest(tag: 'Goa trip');
      openLookPayments(home(tester), request);
      await settle(tester);
      showMonth(tester);
      await settle(tester);
      openLookPayments(home(tester), request);
      await settle(tester);
      await back(tester);
      await back(tester);
      expect(find.byType(TransactionsScreen).hitTestable(), findsOneWidget);
      await tap(tester, find.byTooltip('More').last);
      expect(find.text('Export CSV'), findsOneWidget);
    });
  });

  group('Back from a list', () {
    testWidgets('returns to the page that opened it, as it was left', (
      tester,
    ) async {
      await pumpHome(tester, seed: ledger, size: const Size(390, 6000));
      for (final (page, open, link) in <(Type, void Function(), String)>[
        (LookMonthPage, () => showMonth(tester), 'All payments'),
        (
          LookMonthPage,
          () => showMonth(tester, LookMonthView.year),
          'All payments',
        ),
        (
          LookHistoryPage,
          () => openLookHistory(
            home(tester),
            const HistorySubject.category('food', 'Food & Dining'),
            month,
          ),
          'All payments',
        ),
        (
          LookRecapPage,
          () => openLookRecap(home(tester), ago(1)),
          'Moved to savings',
        ),
      ]) {
        open();
        await settle(tester);
        await tap(tester, find.text(link));
        expect(find.byType(TransactionsScreen).hitTestable(), findsOneWidget);
        await back(tester);
        expect(find.byType(page).hitTestable(), findsOneWidget);
        await back(tester);
        expect(find.byType(MapMonth).hitTestable(), findsOneWidget);
      }
    });

    testWidgets('it shows what the figure counted, and leaves the tab alone', (
      tester,
    ) async {
      await pumpHome(tester, seed: ledger, size: tall);
      openLookSplit(home(tester), LookSplit.tags, month);
      await settle(tester);
      await tap(tester, find.text('Goa trip'));
      expect(find.byType(LookPaymentRow), findsOneWidget);
      // Back ends a selection first.
      await tap(tester, find.text('Select'));
      expect(find.text('0 selected'), findsOneWidget);
      await back(tester);
      expect(find.text('0 selected'), findsNothing);
      expect(find.byType(LookPaymentRow), findsOneWidget);
      await back(tester);
      expect(find.byType(LookSplitPage).hitTestable(), findsOneWidget);
      AppNav.instance.openHomeTab(home(tester), kHomeTabTransactions);
      await settle(tester);
      expect(find.text('Filter'), findsOneWidget);
      // Its own ⋮ entries are still there.
      expect(
        AppNav.instance.pageMenu.actionsFor(kHomeTabTransactions),
        isNotEmpty,
      );
    });
  });

  testWidgets('a second tap on Done opens nothing on the map', (tester) async {
    today = day(3);
    await pumpHome(tester, seed: ledger);
    for (final gap in [60, 150, 250]) {
      openLookRecap(home(tester), ago(1));
      await settle(tester);
      final at = tester.getCenter(find.text('Done'));
      await tester.tapAt(at);
      await tester.pump(Duration(milliseconds: gap));
      await tester.tapAt(at);
      await settle(tester);
      expect(
        topRouteOf(Navigator.of(home(tester)))!.isFirst,
        isTrue,
        reason: '$gap ms',
      );
      await tester.tap(find.text('Undo').last);
      await settle(tester);
    }
  });

  testWidgets('a year on never passes the latest month', (tester) async {
    today = DateTime(2025, 6, 20, 9);
    await pumpHome(
      tester,
      seed: () async {
        for (final d in [
          DateTime(2023, 12, 5),
          DateTime(2024, 12, 5),
          DateTime(2025, 6, 5),
        ]) {
          await spend('Fern Cafe', 300, date: d);
        }
      },
    );
    openLookMonth(home(tester), DateTime(2024, 12), view: LookMonthView.year);
    await settle(tester);
    await tester.tap(find.byTooltip('Next year'));
    await settle(tester);
    MapMonth map() =>
        tester.widget<MapMonth>(find.byType(MapMonth, skipOffstage: false));
    expect(map().month, DateTime(2025, 6));
    // Nor by a year picked from the list.
    openLookMonth(home(tester), DateTime(2023, 12), view: LookMonthView.year);
    await settle(tester);
    await tester.tap(
      find.descendant(
        of: find.byType(LookPeriodTitle),
        matching: find.byType(InkWell),
      ),
    );
    await settle(tester);
    await tester.tap(find.widgetWithText(ListTile, '2025'));
    await settle(tester);
    expect(map().month, DateTime(2025, 6));
  });

  testWidgets('the recap note\'s Trends is this month\'s, not the map\'s', (
    tester,
  ) async {
    await pumpHome(
      tester,
      seed: () async {
        await spend('Fern Cafe', 100, date: day(2));
        await spend('Fern Cafe', 100, date: day(2, 3));
      },
    );
    for (var i = 0; i < 3; i++) {
      await tap(tester, find.byTooltip('Previous month'));
    }
    LaunchActions.instance.pending.value = LaunchAction.openRecap;
    await settle(tester);
    expect(
      tester.widget<LookMonthPage>(find.byType(LookMonthPage)).month,
      month,
    );
    await back(tester);
    expect(tester.widget<MapMonth>(find.byType(MapMonth)).month, month);
  });

  testWidgets('Trends says once that there is no usual yet', (tester) async {
    await pumpHome(
      tester,
      seed: () => spend('Fern Cafe', 100, date: day(2)),
      size: tall,
    );
    showMonth(tester, LookMonthView.trends);
    await settle(tester);
    expect(find.textContaining('A usual figure needs'), findsOneWidget);
    expect(find.text(MonthPart.usual.label), findsNothing);
  });

  testWidgets('an empty month says so and keeps its days', (tester) async {
    await pumpHome(tester, seed: ledger, size: tall);
    showMonth(tester, LookMonthView.month, 8);
    await settle(tester);
    expect(
      find.text('Nothing spent in ${monthFormat.format(ago(8))}.'),
      findsOneWidget,
    );
    expect(find.byType(LookDayGrid), findsOneWidget);
  });

  testWidgets('a page nothing changed on is not built again', (tester) async {
    await pumpHome(tester, seed: ledger, size: tall);
    for (final (view, part) in [
      (LookMonthView.month, LookDayGrid),
      (LookMonthView.trends, TrendMap),
      (LookMonthView.year, LookColumns),
    ]) {
      showMonth(tester, view);
      await settle(tester);
      Widget shown() => tester.widget(find.byType(part).first);
      final before = shown();
      // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
      settings.notifyListeners();
      await tester.pump();
      expect(identical(shown(), before), isTrue, reason: view.name);
      // The ledger, another month and what the page shows are something.
      await tester.runAsync(() => settings.setHideIncome(!settings.hideIncome));
      await tester.pump();
      expect(identical(shown(), before), isFalse, reason: view.name);
      final hidden = shown();
      await tester.runAsync(() => spend('Fern Cafe', 7, date: day(2)));
      await tester.pump();
      expect(identical(shown(), hidden), isFalse, reason: view.name);
      await back(tester);
    }
  });

  testWidgets('the month map: no block larger than one with more money', (
    tester,
  ) async {
    const months = [
      [18000, 6760, 6720, 5160, 2700, 2480, 1200, 1080, 900],
      [5000, 4900, 4800, 4700, 4600, 4500, 4400, 4300, 4200],
      [45000, 1500, 1400, 1300, 1200, 300, 260, 90],
      [9100, 7600, 3300, 3200, 3100, 3000, 2900],
      [9000, 5200, 4900],
    ];
    const ids = [
      'entertainment',
      'food',
      'shopping',
      'education',
      'transport',
      'health',
      'bills',
      'other_expense',
      'groceries',
    ];
    for (final (size, text) in [
      (const Size(390, 844), 1.0),
      (const Size(360, 760), 1.15),
      (const Size(320, 640), 2.0),
    ]) {
      for (final money in months) {
        final shown = <String>[];
        await pumpHome(
          tester,
          seed: () async {
            for (final (i, amount) in money.indexed) {
              if (!allCategories.any((c) => c.id == ids[i])) continue;
              shown.add(ids[i]);
              await spend(
                'Shop $i',
                amount.toDouble(),
                category: ids[i],
                date: day(1 + i),
              );
            }
          },
          size: size,
          text: text,
        );
        var last = double.infinity;
        for (final id in shown) {
          final block = find.byKey(ValueKey('block-$id'));
          if (block.evaluate().isEmpty) continue;
          final s = tester.getSize(block);
          expect(
            s.width * s.height,
            lessThanOrEqualTo(last * 1.002),
            reason: '$id of $money at $size, $text',
          );
          last = s.width * s.height;
        }
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      }
    }
  });

  testWidgets('going over the budget with a bill due overflows nowhere', (
    tester,
  ) async {
    for (final width in [320.0, 360.0, 390.0]) {
      for (final text in [1.0, 1.3, 2.0]) {
        await pumpHome(
          tester,
          size: Size(width, 640),
          text: text,
          seed: () => spend('Fern Cafe', 900, date: day(2)),
          prefs: {...waiting(1530), 'monthly_budget_v1': 60000.0},
        );
        // Each change eases in from the height before it.
        Future<void> change(Future<void> Function() make) async {
          await tester.runAsync(make);
          for (var i = 0; i < 30; i++) {
            await tester.pump(const Duration(milliseconds: 16));
            expect(tester.takeException(), isNull, reason: '$width at $text');
          }
          await settle(tester);
        }

        await change(
          () => finance.addReminder(
            name: 'Test water',
            dayOfMonth: 24,
            expectedAmount: 70000,
            categoryId: 'bills',
          ),
        );
        await change(
          () => spend('Rooftop', 123456, category: 'bills', date: day(1)),
        );
        // The phone's text size is changed while the map is open.
        for (final scale in [1.0, 2.0]) {
          await change(
            () async =>
                tester.platformDispatcher.textScaleFactorTestValue = scale,
          );
        }
        await tester.pumpWidget(const SizedBox());
      }
    }
  });
  group('the line under the map\'s tiles', () {
    testWidgets('last month\'s recap for a week, until Done', (tester) async {
      today = day(3);
      await pumpHome(tester, seed: ledger);
      final line = find.text('${monthFormat.format(ago(1))} recap');
      expect(line.hitTestable(), findsOneWidget);
      // Not under another month, whose recap it would read as.
      await tap(tester, find.byTooltip('Previous month'));
      expect(line, findsNothing);
      await tap(tester, find.byTooltip('Next month'));
      await tap(tester, line);
      await tap(tester, find.text('Done'));
      expect(find.byType(MapMonth), findsOneWidget);
      expect(line, findsNothing);
      await tap(tester, find.text('Undo'));
      expect(line, findsOneWidget);
      await tester.runAsync(
        () => settings.setMonthPartHidden(MonthPart.recap, true),
      );
      await settle(tester);
      expect(line, findsNothing);
      // The recap itself is still there, with nothing to put away.
      openLookRecap(home(tester), ago(2));
      await settle(tester);
      expect(find.text('Done'), findsNothing);
    });

    testWidgets('a stopped import stays in sight while reviews wait', (
      tester,
    ) async {
      final at = real.subtract(const Duration(days: 2)).millisecondsSinceEpoch;
      today = real;
      await pumpHome(
        tester,
        prefs: {
          ...waiting(90),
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
      expect(find.text('1 to review'), findsOneWidget);
      expect(find.text('Not importing'), findsNothing);
      await tap(tester, find.textContaining('1 HDFC alert'));
      expect(find.byType(LookNoticesPage), findsOneWidget);
      await tap(tester, find.text('Dismiss'));
      expect(find.text('Nothing to answer'), findsOneWidget);
      await back(tester);
      expect(find.textContaining('HDFC alert'), findsNothing);
    });
  });

  testWidgets('each part goes when hidden and moves when moved', (
    tester,
  ) async {
    await pumpHome(tester, seed: ledger, size: tall);
    // Those under the map: v310_month_test.
    for (final page in [MonthPartPage.month, MonthPartPage.trends]) {
      for (final part in MonthPart.of(page)) {
        final view = part == MonthPart.years
            ? LookMonthView.year
            : page == MonthPartPage.month
            ? LookMonthView.month
            : LookMonthView.trends;
        final heading = find.text(
          part == MonthPart.recap
              ? '${monthFormat.format(ago(1))} recap'
              : part.label,
        );
        showMonth(tester, view);
        await settle(tester);
        expect(heading, findsOneWidget, reason: part.label);
        await tester.runAsync(() => settings.setMonthPartHidden(part, true));
        await settle(tester);
        expect(heading, findsNothing, reason: part.label);
        await tester.runAsync(() => settings.setMonthPartHidden(part, false));
        await back(tester);
      }
    }
    await tester.runAsync(
      () => settings.setMonthPartOrder(MonthPartPage.month, [
        MonthPart.topNames,
        for (final p in MonthPart.of(MonthPartPage.month))
          if (p != MonthPart.topNames) p,
      ]),
    );
    showMonth(tester);
    await settle(tester);
    expect(
      tester.getTopLeft(find.text('Top names')).dy,
      lessThan(tester.getTopLeft(find.text('Day by day')).dy),
    );
  });

  /// Every page of this release, by the page's own type.
  Map<String, (Type, void Function(BuildContext))> pages() => {
    for (final v in LookMonthView.values)
      v.name: (LookMonthPage, (c) => openLookMonth(c, month, view: v)),
    'last month': (LookMonthPage, (c) => openLookMonth(c, ago(1))),
    'next month': (LookMonthPage, (c) => openLookMonth(c, ago(-1))),
    'next month\'s trends': (
      LookMonthPage,
      (c) => openLookMonth(c, ago(-1), view: LookMonthView.trends),
    ),
    'compare': (LookComparePage, (c) => openLookCompare(c, month)),
    'category': (
      LookHistoryPage,
      (c) => openLookHistory(
        c,
        const HistorySubject.category('food', 'Food & Dining'),
        month,
      ),
    ),
    'category, year': (
      LookHistoryPage,
      (c) => openLookHistory(
        c,
        const HistorySubject.category('food', 'Food & Dining'),
        month,
        yearly: true,
      ),
    ),
    'week': (LookWeekPage, (c) => openLookWeek(c, today)),
    'recap': (LookRecapPage, (c) => openLookRecap(c, ago(1))),
    for (final k in LookSplit.values)
      k.name: (
        LookSplitPage,
        (c) => openLookSplit(c, k, month, only: const {'food', 'health'}),
      ),
    'notices': (LookNoticesPage, openLookNotices),
  };

  testWidgets('money in shows nowhere while it is hidden', (tester) async {
    await pumpHome(
      tester,
      seed: () async {
        await ledger();
        await finance.addReminder(
          name: 'Studio Kite pay',
          dayOfMonth: 23,
          expectedAmount: 92000,
          categoryId: 'salary',
        );
      },
      size: tall,
    );
    final money = RegExp(r'92,?000|92K|11,04,000|7,36,000|8,28,000');
    for (final hidden in [false, true]) {
      await tester.runAsync(() => settings.setHideIncome(hidden));
      var seen = 0;
      for (final MapEntry(key: name, value: (type, open)) in pages().entries) {
        open(home(tester));
        await settle(tester);
        // What a tapped month says beside it: v310_month_test.
        final told = words(tester, type).where((w) => w.contains(money));
        seen += told.length;
        if (hidden) expect(told, isEmpty, reason: name);
        await back(tester);
      }
      if (!hidden) expect(seen, greaterThan(5));
    }
  });

  testWidgets('every page opens on an empty ledger and a first month', (
    tester,
  ) async {
    for (final seed in <Future<void> Function()>[
      () async {},
      () => spend('Fern Cafe', 100, date: day(2)),
      () => spend('Fern Cafe', 100, date: day(2, -1)),
      () => spend('Fern Cafe', 100, date: day(2, 1)),
    ]) {
      await pumpHome(tester, seed: seed);
      for (final MapEntry(key: name, value: (type, open)) in pages().entries) {
        open(home(tester));
        await settle(tester);
        expect(find.byType(type), findsOneWidget, reason: name);
        expect(tester.takeException(), isNull, reason: name);
        for (final w in words(tester, type)) {
          expect(w, isNot(contains(RegExp('NaN|Infinity'))), reason: name);
          expect(w, isNot(contains('—')), reason: name);
        }
        await back(tester);
      }
      await tester.pumpWidget(const SizedBox());
    }
  });

  for (final (width, height) in [
    (320.0, 640.0),
    (360.0, 760.0),
    (390.0, 844.0),
  ]) {
    for (final text in [1.0, 1.3, 2.0]) {
      testWidgets('every page fits $width wide at text $text', (tester) async {
        await pumpHome(
          tester,
          seed: ledger,
          size: Size(width, height),
          text: text,
          still: text == 1.3,
          prefs: {
            ...waiting(1530),
            'theme_mode_v1': width == 360 ? 'light' : 'dark',
            'monthly_budget_v1': 60000.0,
          },
        );
        tester.view.padding = const FakeViewPadding(top: 24, bottom: 48);
        tester.view.viewPadding = const FakeViewPadding(top: 24, bottom: 48);
        for (final MapEntry(key: name, value: (type, open))
            in pages().entries) {
          open(home(tester));
          await settle(tester);
          final lists = find
              .descendant(
                of: find.byType(type),
                matching: find.byType(Scrollable),
              )
              .hitTestable();
          for (var i = 0; i < 14; i++) {
            expect(tester.takeException(), isNull, reason: name);
            // The phone's own buttons cover nothing at the end.
            await tester.drag(
              lists.first,
              const Offset(0, -500),
              warnIfMissed: false,
            );
            await tester.pump(const Duration(milliseconds: 200));
          }
          for (final e
              in find
                  .descendant(
                    of: find.byType(type),
                    matching: find.byWidgetPredicate(
                      (w) =>
                          w is LookChip || w is LookButton || w is IconButton,
                    ),
                  )
                  .evaluate()) {
            final size = (e.renderObject! as RenderBox).size;
            expect(size.height, greaterThanOrEqualTo(48), reason: name);
            expect(size.width, greaterThanOrEqualTo(48), reason: name);
          }
          await back(tester);
        }
      });
    }
  }

  testWidgets('the arrows stop where the payments do, and the map follows', (
    tester,
  ) async {
    await pumpHome(tester, seed: ledger);
    MapMonth map() =>
        tester.widget<MapMonth>(find.byType(MapMonth, skipOffstage: false));
    VoidCallback? next() => tester
        .widget<IconButton>(
          find.descendant(
            of: find.byType(LookMonthPage),
            matching: find.byWidgetPredicate(
              (w) => w is IconButton && w.tooltip!.startsWith('Next'),
            ),
          ),
        )
        .onPressed;
    showMonth(tester);
    await settle(tester);
    expect(next(), isNull);
    await tester.tap(find.byTooltip('Previous month'));
    await settle(tester);
    expect(map().month, ago(1));
    expect(next(), isNotNull);
    // Another year keeps the month.
    await tester.tap(find.bySemanticsLabel(RegExp(r'^\d{4}$')).last);
    await settle(tester);
    await tester.tap(find.byTooltip('Previous year'));
    await settle(tester);
    expect(map().month, ago(13));
    // Any month from the list.
    await tester.tap(find.bySemanticsLabel(monthFormat.format(ago(13))).last);
    await settle(tester);
    await tester.tap(
      find.descendant(
        of: find.byType(LookPeriodTitle),
        matching: find.byType(InkWell),
      ),
    );
    await settle(tester);
    await tester.tap(find.text(fmtMonth(month)));
    await settle(tester);
    expect(map().month, month);
  });

  testWidgets('no sheet and no dashboard behind anything on the map', (
    tester,
  ) async {
    await pumpHome(tester, seed: ledger);
    final block = finance.expenseByCategory(month).first;
    for (final (name, f) in [
      (
        'a block',
        find.bySemanticsLabel(
          '${block.key.label}, ${fmtMoneyWhole(block.value)}',
        ),
      ),
      ('smaller', find.textContaining('smaller')),
      ('review', find.text('All reviewed')),
      ('bills', find.textContaining('due')),
      ('left', find.textContaining('Tap to set a budget')),
    ]) {
      await tester.tap(f.first);
      await settle(tester);
      expect(find.byType(MapMonth).hitTestable(), findsNothing, reason: name);
      expect(find.byType(BottomSheet), findsNothing, reason: name);
      expect(
        find.byType(DashboardScreen, skipOffstage: false),
        findsNothing,
        reason: name,
      );
      // The review opens over Payments.
      await back(tester);
      if (name == 'review') await back(tester);
      expect(find.byType(MapMonth).hitTestable(), findsOneWidget, reason: name);
    }
  });

  test('the average leaves out months that would drag it down', () async {
    finance = FinanceProvider();
    await finance.load();
    // On record from the middle of a month, with a gap and this one running.
    await spend('A', 50, date: day(12, 4));
    await spend('A', 300, date: day(2, 3));
    await spend('A', 500, date: day(2, 1));
    await spend('A', 10, date: day(2));
    final months = [for (var i = 5; i >= 0; i--) ago(i)];
    expect(averageOfFinishedMonths(finance, months, thisMonth: month), 400);
    expect(averageOfFinishedMonths(finance, [month], thisMonth: month), isNull);
  });
}
