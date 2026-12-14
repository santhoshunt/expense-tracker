import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/providers/settings_provider.dart';
import 'package:expense_tracker/screens/dashboard_screen.dart';
import 'package:expense_tracker/services/monthly_recap.dart';
import 'package:expense_tracker/widgets/dashboard_fold.dart';
import 'package:expense_tracker/widgets/spending_heatmap.dart';

import 'dashboard_test_utils.dart';
import 'v244_heatmap_filter_test.dart' show ledger;

/// v2.4.4 on screen: the heatmap's choice pill and its sheet, the filtered
/// day sheet and weekday bars, today's outline, days ahead, the legend and
/// the folded line. Names and amounts are made up.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    setCustomCategories(const []);
    setBuiltinOverrides(const {});
    FinanceProvider.useIsolateCodec = false;
  });

  final nov = DateTime(2026, 11);

  Future<List<String?>> pump(
    WidgetTester tester,
    FinanceProvider p,
    DateTime month, {
    String? filter,
    Size size = const Size(400, 2600),
    double textScale = 1,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final picked = <String?>[];
    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: p,
        child: MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(textScale)),
            child: child!,
          ),
          home: Scaffold(
            body: SingleChildScrollView(
              child: SpendingHeatmap(
                month: month,
                filter: filter,
                onFilterChanged: picked.add,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return picked;
  }

  final pill = find.byWidgetPredicate(
    (w) =>
        w is Semantics &&
        (w.properties.label ?? '').startsWith('Show on the heatmap'),
  );
  Finder inSheet(Finder f) =>
      find.descendant(of: find.byType(BottomSheet), matching: f);

  group('pill row', () {
    testWidgets('names the month total, the days and the choice', (
      tester,
    ) async {
      final p = await ledger();
      await pump(tester, p, nov);
      expect(find.text('₹3,320 on 4\u{00A0}days'), findsOneWidget);
      expect(find.text('All spending'), findsOneWidget);
      expect(tester.getSize(pill).height, greaterThanOrEqualTo(44));

      await pump(tester, p, nov, filter: 'cat:food');
      expect(find.text('₹1,120 on 4\u{00A0}days'), findsOneWidget);
      expect(find.text('Food & Dining'), findsOneWidget);

      await pump(tester, p, nov, filter: 'tag:goa trip');
      expect(find.text('₹1,000 on 3\u{00A0}days'), findsOneWidget);
      expect(find.text('# Goa trip'), findsOneWidget);

      // One day, then none.
      await pump(tester, p, DateTime(2026, 12), filter: 'cat:food');
      expect(find.text('₹650 on 1\u{00A0}day'), findsOneWidget);
      await pump(tester, p, nov, filter: 'cat:fees');
      expect(find.text('Nothing spent'), findsOneWidget);
    });

    testWidgets('a choice that is gone shows All spending', (tester) async {
      final p = await ledger();
      await pump(tester, p, nov, filter: 'cat:no_such_category');
      expect(find.text('All spending'), findsOneWidget);
      expect(find.text('₹3,320 on 4\u{00A0}days'), findsOneWidget);
      await pump(tester, p, nov, filter: 'tag:a tag no row has');
      expect(find.text('All spending'), findsOneWidget);
    });

    testWidgets('fits a 360dp screen at large text', (tester) async {
      final p = await ledger();
      await pump(
        tester,
        p,
        nov,
        filter: 'cat:food',
        size: const Size(360, 2600),
        textScale: 2,
      );
      expect(tester.takeException(), isNull);
      expect(find.text('Food & Dining'), findsOneWidget);
    });
  });

  group('picker sheet', () {
    testWidgets('lists All spending, categories and tags, the choice marked', (
      tester,
    ) async {
      final p = await ledger();
      final picked = await pump(tester, p, nov, filter: 'cat:food');
      await tester.tap(pill);
      await tester.pumpAndSettle();
      expect(inSheet(find.text('Show on the heatmap')), findsOneWidget);
      expect(inSheet(find.text('All spending')), findsOneWidget);
      expect(inSheet(find.text('CATEGORIES')), findsOneWidget);
      expect(inSheet(find.text('TAGS')), findsOneWidget);
      expect(inSheet(find.text('# Goa trip')), findsOneWidget);
      expect(inSheet(find.text('Shopping')), findsOneWidget);
      // Tags only on rows the heatmap never counts are not offered.
      for (final t in [
        'Moves only',
        'Money in only',
        'Wallet only',
        'Returned only',
      ]) {
        expect(inSheet(find.text('# $t')), findsNothing, reason: t);
      }
      // All spending's name starts where the others do.
      expect(
        tester.getTopLeft(inSheet(find.text('All spending'))).dx,
        tester.getTopLeft(inSheet(find.text('Shopping'))).dx,
      );
      expect(
        tester.getTopLeft(inSheet(find.text('# Goa trip'))).dx,
        tester.getTopLeft(inSheet(find.text('Shopping'))).dx,
      );
      // Transfers and To sort are not offered.
      expect(
        inSheet(find.text(categoryById(kTransferOutCategoryId).label)),
        findsNothing,
      );
      expect(
        inSheet(find.text(categoryById(kToSortExpenseId).label)),
        findsNothing,
      );
      // Food & Dining's row carries the tick.
      final ticked = find.ancestor(
        of: find.byIcon(Icons.check_circle),
        matching: find.byType(Row),
      );
      expect(
        find.descendant(of: ticked.first, matching: find.text('Food & Dining')),
        findsOneWidget,
      );

      await tester.tap(inSheet(find.text('# Goa trip')));
      await tester.pumpAndSettle();
      expect(picked, ['tag:goa trip']);

      await tester.tap(pill);
      await tester.pumpAndSettle();
      await tester.tap(inSheet(find.text('All spending')));
      await tester.pumpAndSettle();
      expect(picked, ['tag:goa trip', null]);
    });

    testWidgets('leaves Tags out when there are none', (tester) async {
      final p = FinanceProvider();
      await p.load();
      await pump(tester, p, nov);
      await tester.tap(pill);
      await tester.pumpAndSettle();
      expect(inSheet(find.text('CATEGORIES')), findsOneWidget);
      expect(inSheet(find.text('TAGS')), findsNothing);
      // All spending is the choice: its row carries the tick.
      final ticked = find.ancestor(
        of: find.byIcon(Icons.check_circle),
        matching: find.byType(Row),
      );
      expect(
        find.descendant(of: ticked.first, matching: find.text('All spending')),
        findsOneWidget,
      );
    });
  });

  group('day sheet', () {
    Future<void> openDay(WidgetTester tester, int day) async {
      await tester.tap(find.text('$day'));
      await tester.pumpAndSettle();
    }

    testWidgets('lists only the choice and names it in the title', (
      tester,
    ) async {
      final p = await ledger();
      await pump(tester, p, nov);
      await openDay(tester, 5);
      expect(inSheet(find.text('5 Nov 2026 · ₹1,000 spent')), findsOneWidget);
      expect(inSheet(find.byType(ListTile)), findsNWidgets(2));
      Navigator.of(tester.element(find.byType(BottomSheet))).pop();
      await tester.pumpAndSettle();

      await pump(tester, p, nov, filter: 'cat:food');
      await openDay(tester, 5);
      expect(
        inSheet(find.text('5 Nov 2026 · ₹300 on Food\u{00A0}&\u{00A0}Dining')),
        findsOneWidget,
      );
      expect(inSheet(find.byType(ListTile)), findsOneWidget);
      Navigator.of(tester.element(find.byType(BottomSheet))).pop();
      await tester.pumpAndSettle();

      await pump(tester, p, nov, filter: 'tag:goa trip');
      await openDay(tester, 10);
      expect(
        inSheet(find.text('10 Nov 2026 · ₹300 on #\u{00A0}Goa\u{00A0}trip')),
        findsOneWidget,
      );
      // The group bill; the tagged transfer that day is not spending.
      expect(inSheet(find.byType(ListTile)), findsOneWidget);
    });

    testWidgets('a past day with nothing for the choice opens nothing', (
      tester,
    ) async {
      final p = await ledger();
      // 2 Nov holds only an untagged food row.
      await pump(tester, p, nov, filter: 'tag:goa trip');
      await openDay(tester, 2);
      expect(find.byType(BottomSheet), findsNothing);
      await pump(tester, p, nov, filter: 'cat:food');
      await openDay(tester, 2);
      expect(find.byType(BottomSheet), findsOneWidget);
    });

    testWidgets('the weekday bars say what they count', (tester) async {
      final p = await ledger();
      await pump(tester, p, nov);
      expect(find.text('Average per weekday, all history.'), findsOneWidget);
      await pump(tester, p, nov, filter: 'cat:food');
      expect(
        find.text('Average per weekday on Food & Dining, all history.'),
        findsOneWidget,
      );
      await pump(tester, p, nov, filter: 'tag:goa trip');
      expect(
        find.text('Average per weekday on Goa trip, all history.'),
        findsOneWidget,
      );
    });
  });

  group('tiles and legend', () {
    BoxDecoration tile(WidgetTester tester, int day) =>
        tester
                .widget<DecoratedBox>(
                  find
                      .ancestor(
                        of: find.text('$day'),
                        matching: find.byType(DecoratedBox),
                      )
                      .first,
                )
                .decoration
            as BoxDecoration;

    testWidgets('today has the accent outline, this month only', (
      tester,
    ) async {
      final now = DateTime.now();
      final p = FinanceProvider();
      await p.load();
      await pump(tester, p, DateTime(now.year, now.month));
      final scheme = Theme.of(
        tester.element(find.byType(SpendingHeatmap)),
      ).colorScheme;
      final today = tile(tester, now.day);
      expect(today.border, Border.all(color: scheme.primary, width: 1.5));

      await pump(tester, p, DateTime(now.year, now.month - 1));
      for (var d = 1; d <= 28; d++) {
        expect(
          tile(tester, d).border,
          isNot(Border.all(color: scheme.primary, width: 1.5)),
        );
      }
    });

    testWidgets('days ahead draw as an outline with no fill', (tester) async {
      final now = DateTime.now();
      final p = FinanceProvider();
      await p.load();
      await pump(tester, p, DateTime(now.year, now.month + 1));
      final scheme = Theme.of(
        tester.element(find.byType(SpendingHeatmap)),
      ).colorScheme;
      final ahead = tile(tester, 15);
      expect(ahead.color, isNull);
      expect(ahead.border, Border.all(color: scheme.outlineVariant));
      // Still opens, to set a reminder.
      await tester.tap(find.text('15'));
      await tester.pumpAndSettle();
      expect(find.text('Set a reminder'), findsOneWidget);
      Navigator.of(tester.element(find.byType(BottomSheet))).pop();
      await tester.pumpAndSettle();

      // A day gone by with nothing spent keeps its plain fill.
      await pump(tester, p, DateTime(now.year, now.month - 1));
      final past = tile(tester, 15);
      expect(past.color, scheme.surfaceContainerHigh);
      expect(past.border, isNull);
    });

    testWidgets('the legend sits under the grid, right aligned', (
      tester,
    ) async {
      final p = await ledger();
      await pump(tester, p, nov);
      final less = find.text('Less');
      final more = find.text('More');
      expect(less, findsOneWidget);
      expect(more, findsOneWidget);
      final lastDay = tester.getRect(find.text('30'));
      final byWeekday = tester.getRect(find.text('By weekday'));
      final lessAt = tester.getRect(less);
      expect(lessAt.top, greaterThan(lastDay.bottom));
      expect(lessAt.bottom, lessThan(byWeekday.top));
      expect(
        tester.getRect(more).right,
        closeTo(tester.getRect(find.byType(SpendingHeatmap)).right, 0.5),
      );
      // Four swatches between the words, none under them.
      final swatches = find.descendant(
        of: find.ancestor(of: less, matching: find.byType(Row)).first,
        matching: find.byType(Container),
      );
      expect(swatches, findsNWidgets(4));
      // Only the no-spending swatch is outlined, as a day ahead is.
      final scheme = Theme.of(
        tester.element(find.byType(SpendingHeatmap)),
      ).colorScheme;
      final borders = [
        for (final c in tester.widgetList<Container>(swatches))
          (c.decoration! as BoxDecoration).border,
      ];
      expect(borders, [
        Border.all(color: scheme.outlineVariant),
        null,
        null,
        null,
      ]);
    });
  });

  group('dashboard', () {
    setUp(() {
      final now = DateTime.now();
      recapClock = () => DateTime(now.year, now.month, 20, 10);
    });
    tearDown(() => recapClock = DateTime.now);

    const weekdayNames = [
      'Monday',
      'Tuesday',
      'Wednesday',
      'Thursday',
      'Friday',
      'Saturday',
      'Sunday',
    ];

    Future<SettingsProvider> pumpDashboard(
      WidgetTester tester, {
      String? filter,
      bool bill = false,
    }) async {
      tester.view.physicalSize = const Size(400, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final now = DateTime.now();
      final today = DateTime(now.year, now.month, now.day);
      final dayBefore = DateTime(now.year, now.month, now.day - 1);
      SharedPreferences.setMockInitialValues({
        'transactions_v1': jsonEncode([
          Tx(
            id: 'lunch',
            type: TxType.expense,
            categoryId: 'food',
            amount: 100,
            note: 'Wren Cafe',
            date: today,
          ).toJson(),
          Tx(
            id: 'boots',
            type: TxType.expense,
            categoryId: 'shopping',
            amount: 5000,
            note: 'Ridge Outfitters',
            date: dayBefore,
          ).toJson(),
        ]),
        'heatmap_filter_v1': ?filter,
      });
      final p = FinanceProvider();
      final s = SettingsProvider();
      await p.load();
      await s.load();
      if (bill) {
        // Due today: always within today to the month's end.
        await p.addReminder(
          name: 'Plover Water',
          dayOfMonth: now.day,
          expectedAmount: 450,
          categoryId: 'other_expense',
        );
      }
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
      await openDashboardView(tester, 'Breakdown');
      final fold = find.byKey(const ValueKey('fold-heatmap'));
      await tester.scrollUntilVisible(
        fold,
        300,
        scrollable: verticalScrollable(),
      );
      await tester.pumpAndSettle();
      return s;
    }

    testWidgets('the folded line names the choice', (tester) async {
      final now = DateTime.now();
      final dayBefore = DateTime(now.year, now.month, now.day - 1);
      final fold = find.byKey(const ValueKey('fold-heatmap'));

      await pumpDashboard(tester);
      expect(tester.widget<DashboardFold>(fold).open, isFalse);
      expect(
        find.descendant(
          of: fold,
          matching: find.text(
            'Busiest on ${weekdayNames[dayBefore.weekday - 1]}s',
          ),
        ),
        findsOneWidget,
      );

      await pumpDashboard(tester, filter: 'cat:food');
      expect(
        find.descendant(
          of: fold,
          matching: find.text(
            'Food & Dining only · busiest on '
            '${weekdayNames[now.weekday - 1]}s',
          ),
        ),
        findsOneWidget,
      );
    });

    testWidgets('bills come first, as they are never filtered', (
      tester,
    ) async {
      final fold = find.byKey(const ValueKey('fold-heatmap'));
      await pumpDashboard(tester, bill: true);
      expect(
        find.descendant(of: fold, matching: find.text('1 bill due')),
        findsOneWidget,
      );
      await pumpDashboard(tester, filter: 'cat:food', bill: true);
      expect(
        find.descendant(
          of: fold,
          matching: find.text('1 bill due · Food & Dining only'),
        ),
        findsOneWidget,
      );
    });

    testWidgets('shows with a choice that has nothing this month', (
      tester,
    ) async {
      final s = await pumpDashboard(tester, filter: 'cat:fees');
      await openDashboardSection(tester, 'heatmap');
      expect(find.text('Nothing spent'), findsOneWidget);
      expect(find.text('Fees & Charges'), findsOneWidget);

      // A pick from the sheet is stored.
      await tester.tap(pill);
      await tester.pumpAndSettle();
      await tester.tap(inSheet(find.text('Food & Dining')));
      await tester.pumpAndSettle();
      expect(s.heatmapFilter, 'cat:food');
      expect(find.text('₹100 on 1\u{00A0}day'), findsOneWidget);
    });
  });
}
