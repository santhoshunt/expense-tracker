import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:expense_tracker/models/account.dart';
import 'package:expense_tracker/models/dashboard_layout.dart';
import 'package:expense_tracker/models/heatmap_filter.dart';
import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/providers/settings_provider.dart';
import 'package:expense_tracker/screens/app_nav.dart';
import 'package:expense_tracker/screens/dashboard_screen.dart';
import 'package:expense_tracker/services/home_widgets_service.dart';
import 'package:expense_tracker/services/safe_to_spend.dart';
import 'package:expense_tracker/utils/format.dart';
import 'package:expense_tracker/widgets/dashboard_fold.dart';
import 'package:expense_tracker/widgets/spending_heatmap.dart';

import 'dashboard_test_utils.dart';

/// v2.5.0: the Spending heatmap home screen widget's snapshot block, and
/// the Dashboard visit its tap opens. Every name, amount and merchant is
/// made up.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    setCustomCategories(const []);
    setBuiltinOverrides(const {});
    FinanceProvider.useIsolateCodec = false;
  });

  final nov = DateTime(2026, 11);
  final now = DateTime(2026, 11, 20, 12);

  Future<Map<String, dynamic>> block(FinanceProvider p, DateTime at) async {
    final s = SettingsProvider();
    await s.load();
    // Through JSON, as Kotlin reads it.
    final snap = jsonDecode(
      jsonEncode(buildHomeWidgetSnapshot(p, s, at, const [])),
    );
    return (snap as Map<String, dynamic>)['heatmap'] as Map<String, dynamic>;
  }

  List<Map<String, dynamic>> choices(Map<String, dynamic> b) => [
    b['all'] as Map<String, dynamic>,
    for (final c in b['categories'] as List) c as Map<String, dynamic>,
    for (final c in b['tags'] as List) c as Map<String, dynamic>,
  ];

  group('snapshot block', () {
    test('offers what the pill offers, in its order', () async {
      final p = await ledger();
      final b = await block(p, now);
      expect(b['all'], containsPair('id', ''));
      expect(b['all'], containsPair('label', 'All spending'));
      expect([for (final c in b['categories'] as List) c['id']], [
        for (final c in allCategories)
          if (heatmapOffers(c)) HeatmapFilter.category(c.id).stored,
      ]);
      expect([for (final c in b['categories'] as List) c['label']], [
        for (final c in allCategories)
          if (heatmapOffers(c)) c.label,
      ]);
      // Only the tag on counted spending; the transfer's, the refund's and
      // the wallet row's are not offered, so a widget set to one of them
      // falls back to All spending.
      expect(b['tags'], [
        {
          'id': 'tag:goa trip',
          'label': '# ${heatmapOfferedTags(p).single.tag}',
          'total': '₹1,000 on 3\u{00A0}days',
          'days': [
            [3, 400.0, '400'],
            [5, 300.0, '300'],
            [10, 300.0, '300'],
          ],
        },
      ]);
      final ids = {for (final c in choices(b)) c['id']};
      expect(ids.contains('cat:$kTransferOutCategoryId'), isFalse);
      expect(ids.contains('tag:moves only'), isFalse);
    });

    test('each choice\'s days are the heatmap\'s own figures', () async {
      final p = await ledger();
      final b = await block(p, now);
      for (final c in choices(b)) {
        final filter = HeatmapFilter.parse(c['id'] as String);
        final expected = {
          for (final e in p.expenseByDayInMonth(nov, only: filter).entries)
            if (e.value > 0) e.key: e.value,
        };
        final days = {
          for (final d in (c['days'] as List?) ?? const [])
            (d as List)[0] as int: (d[1] as num).toDouble(),
        };
        expect(days, expected, reason: c['id'] as String);
        for (final d in (c['days'] as List?) ?? const []) {
          // The in-app amount, its ₹ left to the total line.
          expect(
            (d as List)[2],
            fmtMoneyCompact(expected[d[0]]!).replaceFirst('₹', ''),
          );
          expect(d[2], isNot(contains('₹')));
        }
      }
    });

    test('All spending carries the in-app total line and tile text', () async {
      final p = await ledger();
      final all = (await block(p, now))['all'] as Map<String, dynamic>;
      expect(all['total'], '₹3,320 on 4\u{00A0}days');
      expect(all['total'], heatmapTotalLine(p.expenseByDayInMonth(nov)));
      expect(all['days'], [
        [2, 120.0, '120'],
        [3, 1900.0, fmtMoneyCompact(1900).replaceFirst('₹', '')],
        [5, 1000.0, fmtMoneyCompact(1000).replaceFirst('₹', '')],
        [10, 300.0, '300'],
      ]);
    });

    test('a choice with nothing this month is only its id and label', () async {
      final p = await ledger();
      final b = await block(p, now);
      final quiet = (b['categories'] as List).firstWhere(
        (c) => c['id'] == 'cat:entertainment',
      );
      expect(quiet, {'id': 'cat:entertainment', 'label': 'Entertainment'});
      // Every choice but the four with spending is that small: the block
      // stays compact however many categories there are.
      final full = [
        for (final c in choices(b))
          if (c.containsKey('days')) c['id'],
      ];
      expect(full, ['', 'cat:food', 'cat:shopping', 'tag:goa trip']);
      expect(jsonEncode(b).length, lessThan(3000));
    });

    test('a month with nothing spent says so', () async {
      final p = await ledger();
      final b = await block(p, DateTime(2027, 1, 10, 12));
      expect(choices(b).any((c) => c.containsKey('days')), isFalse);
    });

    test('bill days are this month\'s from today on', () async {
      final p = await ledger();
      final today = DateTime.now();
      // Due today: always within today to the month's end. One with no
      // amount gets its dot too.
      await p.addReminder(
        name: 'Plover Water',
        dayOfMonth: today.day,
        expectedAmount: 450,
        categoryId: 'other_expense',
      );
      await p.addReminder(
        name: 'Kestrel Gym',
        dayOfMonth: today.day,
        categoryId: 'other_expense',
      );
      final at = today.add(const Duration(milliseconds: 200));
      final b = await block(p, at);
      expect(b['bills'], [at.day]);
      final s = SettingsProvider();
      await s.load();
      expect(
        heatmapBillsDue(
          p,
          patterns: const [],
          hidden: s.hiddenUpcoming,
          now: at,
        ).map((d) => d.label).toSet(),
        {'Plover Water', 'Kestrel Gym'},
      );
    });
  });

  group('a widget tap opens a visit', () {
    Future<SettingsProvider> pumpDashboard(WidgetTester tester) async {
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

    final fold = find.byKey(const ValueKey('fold-heatmap'));
    // The pill's label: the day squares name no choice.
    Finder pill(String label) => find.descendant(
      of: find.byType(SpendingHeatmap),
      matching: find.text(label),
    );

    testWidgets('showing its choice, the stored one left alone', (
      tester,
    ) async {
      final s = await pumpDashboard(tester);
      AppNav.instance.showDashboardSection(
        DashboardSection.heatmap,
        heatmapFilter: '',
      );
      await tester.pumpAndSettle();
      // On Breakdown, the heatmap unfolded for the visit, in view.
      expect(tester.widget<DashboardFold>(fold).open, isTrue);
      expect(pill('All spending'), findsOneWidget);
      expect(find.text('₹5,100 on 1\u{00A0}day'), findsOneWidget);
      expect(s.heatmapFilter, 'cat:food');
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('heatmap_filter_v1'), 'cat:food');

      // Leaving Breakdown ends the visit: the stored choice is back.
      await openDashboardView(tester, 'Overview');
      await openDashboardView(tester, 'Breakdown');
      await openDashboardSection(tester, 'heatmap');
      expect(pill('Food & Dining'), findsOneWidget);
      expect(s.heatmapFilter, 'cat:food');
    });

    testWidgets('a pick in the pill during the visit is stored', (
      tester,
    ) async {
      final s = await pumpDashboard(tester);
      AppNav.instance.showDashboardSection(
        DashboardSection.heatmap,
        heatmapFilter: '',
      );
      await tester.pumpAndSettle();
      await tester.tap(pill('All spending'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Shopping').last);
      await tester.pumpAndSettle();
      expect(s.heatmapFilter, 'cat:shopping');
      expect(pill('Shopping'), findsOneWidget);
    });

    testWidgets('a category choice shows that category', (tester) async {
      final s = await pumpDashboard(tester);
      AppNav.instance.showDashboardSection(
        DashboardSection.heatmap,
        heatmapFilter: 'cat:shopping',
      );
      await tester.pumpAndSettle();
      expect(pill('Shopping'), findsOneWidget);
      expect(find.text('₹5,000 on 1\u{00A0}day'), findsOneWidget);
      expect(s.heatmapFilter, 'cat:food');
      // Another widget's tap on the same page ends the visit.
      AppNav.instance.showDashboardSection(DashboardSection.donut);
      await tester.pumpAndSettle();
      await openDashboardSection(tester, 'heatmap');
      expect(pill('Food & Dining'), findsOneWidget);
    });
  });
}

/// A November of rows covering what the heatmap counts and leaves out: a
/// category split, a tag in several cases, a full refund, a group bill's
/// own share, a tagged transfer, a row waiting for review, an uncounted
/// wallet row and rows moved between months.
Future<FinanceProvider> ledger() async {
  Tx row(
    String id,
    String categoryId,
    double amount,
    DateTime date, {
    List<String> tags = const [],
    TxType type = TxType.expense,
    double? myShare,
    String? splitId,
    String? refundOf,
    DateTime? countIn,
    bool pending = false,
    String? acctKey,
  }) => Tx(
    id: id,
    type: type,
    categoryId: categoryId,
    amount: amount,
    note: 'Wren Cafe',
    date: date,
    tags: tags,
    myShare: myShare,
    splitId: splitId,
    refundOf: refundOf,
    countIn: countIn,
    pending: pending,
    acctKey: acctKey,
  );

  final rows = [
    row('dinner', 'food', 400, DateTime(2026, 11, 3, 20), tags: ['Goa trip']),
    row('shoes', 'shopping', 1500, DateTime(2026, 11, 3, 12)),
    row(
      'partFood',
      'food',
      300,
      DateTime(2026, 11, 5, 13),
      splitId: 'split1',
      tags: ['goa TRIP'],
    ),
    row('partShop', 'shopping', 700, DateTime(2026, 11, 5, 13), splitId: 'split1'),
    row(
      'jacket',
      'shopping',
      900,
      DateTime(2026, 11, 8, 11),
      tags: ['Goa Trip', 'Returned only'],
    ),
    row(
      'jacketBack',
      'other_income',
      900,
      DateTime(2026, 11, 20, 11),
      type: TxType.income,
      refundOf: 'jacket',
    ),
    row(
      'group',
      'food',
      1200,
      DateTime(2026, 11, 10, 21),
      myShare: 300,
      tags: ['Goa trip'],
    ),
    row(
      'toSavings',
      kTransferOutCategoryId,
      2000,
      DateTime(2026, 11, 10, 9),
      tags: ['Goa trip', 'Moves only'],
    ),
    row(
      'waiting',
      'food',
      500,
      DateTime(2026, 11, 12, 9),
      pending: true,
      tags: ['Goa trip'],
    ),
    row(
      'walletRow',
      'food',
      250,
      DateTime(2026, 11, 12, 18),
      acctKey: 'WALLET:9',
      tags: ['Goa trip', 'Wallet only'],
    ),
    row(
      'movedOut',
      'food',
      650,
      DateTime(2026, 11, 15, 10),
      countIn: DateTime(2026, 12, 2),
      tags: ['Goa trip'],
    ),
    row(
      'movedIn',
      'food',
      120,
      DateTime(2026, 10, 29, 10),
      countIn: DateTime(2026, 11, 2),
    ),
  ];
  SharedPreferences.setMockInitialValues({
    'transactions_v1': jsonEncode([for (final t in rows) t.toJson()]),
    'accounts_v1': jsonEncode([
      Account(
        id: 'w1',
        name: 'Office wallet',
        type: AccountType.wallet,
        keys: const {'WALLET:9'},
      ).toJson(),
    ]),
  });
  final p = FinanceProvider();
  await p.load();
  return p;
}
