import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:expense_tracker/models/account.dart';
import 'package:expense_tracker/models/emi_plan.dart';
import 'package:expense_tracker/models/heatmap_filter.dart';
import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/providers/settings_provider.dart';
import 'package:expense_tracker/services/backup_service.dart';
import 'package:expense_tracker/services/home_widgets_service.dart';
import 'package:expense_tracker/widgets/spending_heatmap.dart';

/// Reviewer's own fixture for v2.4.4's heatmap filter. Every expected
/// figure below was worked out by hand before the run; every name and
/// amount is invented.
///
/// September 2026 starts on a Tuesday, so: 2 Sep Wed, 3 Thu, 5 Sat,
/// 7 Mon, 10 Thu, 12 Sat, 15 Tue; 1 Oct Thu, 2 Oct Fri.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    setCustomCategories(const []);
    setBuiltinOverrides(const {});
    FinanceProvider.useIsolateCodec = false;
  });

  final sep = DateTime(2026, 9);
  final oct = DateTime(2026, 10);
  const food = HeatmapFilter.category('food');
  const shopping = HeatmapFilter.category('shopping');
  // Written in yet another case from every row's spelling.
  final hill = HeatmapFilter.tag('hILL tRIP');

  // By hand, from [fixture].
  const allSep = {
    2: 220.0, // moved in from 30 Aug
    3: 1120.0, // coffee 120 + split 600 + 400
    5: 1500.0, // lamp 2,000 less the 500 refunded on 9 Sep
    10: 400.0, // own share of the 1,600 dinner; the tagged transfer is out
    12: 60.0, // the wallet row that counts; the other one and the review row are out
    15: 150.0, // card EMI charges
    // 7 Sep: the tent refunded in full on 2 Oct, so no cell.
  };
  const foodSep = {2: 220.0, 3: 720.0, 10: 400.0, 12: 60.0};
  const shopSep = {3: 400.0, 5: 1500.0};
  const hillSep = {3: 1000.0, 5: 1500.0, 10: 400.0, 12: 60.0};
  const allOct = {1: 350.0}; // moved out of 28 Sep
  const hillOct = {1: 350.0};
  const shopOct = {1: 350.0};

  group('figures by hand', () {
    test('the fixture holds as meant', () async {
      final p = await fixture();
      Tx row(String id) => p.transactions.firstWhere((t) => t.id == id);
      expect(p.isLinkedRefund(row('lampBack')), isTrue);
      expect(p.isLinkedRefund(row('tentBack')), isTrue);
      expect(p.refundedFor(row('tent')), 800);
      expect(p.countsInTotals(row('walletTea')), isFalse);
      expect(p.countsInTotals(row('walletSnack')), isTrue);
      expect(p.transactions.any((t) => t.id == 'waiting'), isFalse);
      expect(row('emiFee').emiPlanId, 'plan-x');
      expect(isTransferCategory(row('emiFee').categoryId), isFalse);
      expect(DateTime(2026, 9, 1).weekday, DateTime.tuesday);
    });

    test('All spending', () async {
      final p = await fixture();
      expect(p.expenseByDayInMonth(sep), allSep);
      expect(p.expenseByDayInMonth(oct), allOct);
    });

    test('a category: its own rows, its part of the split, its share of the '
        'group bill', () async {
      final p = await fixture();
      expect(p.expenseByDayInMonth(sep, only: food), foodSep);
      expect(p.expenseByDayInMonth(oct, only: food), isEmpty);
      expect(p.expenseByDayInMonth(sep, only: shopping), shopSep);
      expect(p.expenseByDayInMonth(oct, only: shopping), shopOct);
    });

    test('a tag: both split parts, net of refunds, no transfer, any case',
        () async {
      final p = await fixture();
      expect(p.expenseByDayInMonth(sep, only: hill), hillSep);
      expect(p.expenseByDayInMonth(oct, only: hill), hillOct);
    });

    test('the unfiltered path gives what HEAD gave', () async {
      final p = await fixture();
      for (final m in [DateTime(2026, 8), sep, oct, DateTime(2026, 11)]) {
        expect(p.expenseByDayInMonth(m), headByDay(p, m), reason: '$m');
        for (var d = 1; d <= 31; d++) {
          final day = DateTime(m.year, m.month, d);
          if (day.month != m.month) break;
          expect(
            [for (final t in p.expensesOnDay(day)) t.id],
            [for (final t in headOnDay(p, day)) t.id],
            reason: '$day',
          );
        }
      }
      final avg = p.avgExpenseByWeekday();
      final head = headWeekdayAvg(p);
      for (var w = 0; w < 7; w++) {
        expect(avg[w], closeTo(head[w], 1e-9));
      }
    });

    test('day sheet rows add up to the cell; days add up to the pill total',
        () async {
      final p = await fixture();
      for (final only in <HeatmapFilter?>[null, food, shopping, hill]) {
        for (final m in [sep, oct]) {
          final byDay = p.expenseByDayInMonth(m, only: only);
          for (var d = 1; d <= 30; d++) {
            final rows = p.expensesOnDay(
              DateTime(m.year, m.month, d),
              only: only,
            );
            final sum = rows.fold(0.0, (s, t) => s + p.netSpendOf(t));
            expect(sum, closeTo(byDay[d] ?? 0, 1e-9), reason: '$only $m $d');
            if (only != null) {
              expect(rows.every(only.matches), isTrue);
            }
          }
        }
      }
      // The day lists by hand.
      List<String> ids(DateTime d, HeatmapFilter? o) =>
          [for (final t in p.expensesOnDay(d, only: o)) t.id]..sort();
      expect(ids(DateTime(2026, 9, 3), hill), ['splitFood', 'splitShop']);
      expect(ids(DateTime(2026, 9, 3), food), ['coffee', 'splitFood']);
      expect(ids(DateTime(2026, 9, 7), hill), ['tent']); // listed, adds 0
      expect(ids(DateTime(2026, 9, 10), hill), ['dinner']);
      expect(ids(DateTime(2026, 9, 12), hill), ['walletSnack']);
      expect(ids(DateTime(2026, 9, 28), null), isEmpty); // moved out
      expect(ids(DateTime(2026, 10, 1), hill), ['bookOut']);
    });

    test('weekday averages: hand totals over the same weekday count', () async {
      final p = await fixture();
      // Weekday counts from the first counted day (2 Sep, the moved-in
      // row's) to today, counted one day at a time.
      final counts = List<int>.filled(7, 0);
      final now = DateTime.now();
      final today = DateTime(now.year, now.month, now.day);
      for (var d = DateTime(2026, 9, 2);
          !d.isAfter(today);
          d = DateTime(d.year, d.month, d.day + 1)) {
        counts[d.weekday - 1]++;
      }
      List<double> expected(Map<int, double> totals) => [
        for (var w = 1; w <= 7; w++) (totals[w] ?? 0) / counts[w - 1],
      ];
      final all = expected({
        DateTime.tuesday: 150,
        DateTime.wednesday: 220,
        DateTime.thursday: 1120 + 400 + 350,
        DateTime.saturday: 1500 + 60,
      });
      final byFood = expected({
        DateTime.wednesday: 220,
        DateTime.thursday: 720 + 400,
        DateTime.saturday: 60,
      });
      final byHill = expected({
        DateTime.thursday: 1000 + 400 + 350,
        DateTime.saturday: 1500 + 60,
      });
      void same(List<double> got, List<double> want, String what) {
        for (var w = 0; w < 7; w++) {
          expect(got[w], closeTo(want[w], 1e-9), reason: '$what $w');
        }
      }

      same(p.avgExpenseByWeekday(), all, 'all');
      same(p.avgExpenseByWeekday(only: food), byFood, 'food');
      same(p.avgExpenseByWeekday(only: hill), byHill, 'hill');
      // The same filter spelled differently is one cache entry.
      expect(
        p.avgExpenseByWeekday(only: HeatmapFilter.tag('Hill Trip')),
        same_(p.avgExpenseByWeekday(only: hill)),
      );
    });
  });

  group('weekday cache stays fresh', () {
    double fri(FinanceProvider p, HeatmapFilter? o) =>
        p.avgExpenseByWeekday(only: o)[DateTime.friday - 1];
    double thu(FinanceProvider p, HeatmapFilter? o) =>
        p.avgExpenseByWeekday(only: o)[DateTime.thursday - 1];

    test('after add, retag, recategorise, delete, restore, Delete all data',
        () async {
      final p = await fixture();
      final backup = jsonDecode(jsonEncode(p.exportData()))
          as Map<String, dynamic>;
      final thuHill = thu(p, hill);
      final thuFood = thu(p, food);
      expect(fri(p, hill), 0);

      // Add: a tagged Friday row.
      final id = await p.addTransaction(
        type: TxType.expense,
        categoryId: 'food',
        amount: 700,
        note: 'Bay Kiosk',
        date: DateTime(2026, 10, 2, 9),
        tags: const ['Hill trip'],
      );
      expect(fri(p, hill), greaterThan(0));
      expect(p.expenseByDayInMonth(oct, only: hill), {1: 350.0, 2: 700.0});

      // Retag: the tag taken off.
      final added = p.transactions.firstWhere((t) => t.id == id);
      await p.updateTransaction(added.copyWith(tags: const []));
      expect(fri(p, hill), 0);
      expect(fri(p, food), greaterThan(0));

      // Recategorise: coffee (Thu 3 Sep, 120) to Shopping.
      await p.setCategoryForMany({'coffee'}, 'shopping');
      expect(thu(p, food), lessThan(thuFood));

      // Delete: the tagged dinner (Thu 10 Sep, 400).
      await p.deleteTransaction('dinner');
      expect(thu(p, hill), lessThan(thuHill));

      // Replace restore of the original backup.
      await p.importData(backup, replace: true);
      expect(thu(p, hill), closeTo(thuHill, 1e-9));
      expect(thu(p, food), closeTo(thuFood, 1e-9));
      expect(fri(p, food), 0);

      // Delete all data.
      await p.clearAll();
      expect(p.avgExpenseByWeekday(only: hill), List.filled(7, 0.0));
      expect(p.expenseByDayInMonth(sep, only: hill), isEmpty);
    });
  });

  group('the stored choice', () {
    test('a replace restore from a backup without the key keeps the phone\'s '
        'choice', () async {
      final p = await fixture();
      final s = SettingsProvider();
      await s.load();
      await s.setHeatmapFilter('cat:food');
      final older = p.exportData()
        ..['settings'] = (s.toBackupMap()..remove('heatmapFilter'));
      final file = jsonDecode(jsonEncode(older)) as Map<String, dynamic>;
      await BackupService.importBackup(p, file, replace: true, settings: s);
      // Documents the behaviour: the convention for a missing key.
      expect(s.heatmapFilter, 'cat:food');
    });

    test('a restore naming a tag this phone lacks shows All spending',
        () async {
      final p = await fixture();
      final s = SettingsProvider();
      await s.load();
      await s.applyBackupMap({'heatmapFilter': 'tag:old coast trip'});
      expect(s.heatmapFilter, 'tag:old coast trip');
      expect(heatmapChoice(p, s.heatmapFilter), isNull);
      await s.applyBackupMap({'heatmapFilter': 'cat:custom_gone'});
      expect(heatmapChoice(p, s.heatmapFilter), isNull);
    });

    test('a tag taken off its last row falls back, and comes back with it',
        () async {
      final p = await fixture();
      await p.addTransaction(
        type: TxType.expense,
        categoryId: 'food',
        amount: 90,
        note: 'Bay Kiosk',
        date: DateTime(2026, 9, 20, 9),
        tags: const ['Solo Tag'],
      );
      expect(heatmapChoice(p, 'tag:solo tag')?.label, '# Solo Tag');
      final t = p.transactions.firstWhere((t) => t.tags.contains('Solo Tag'));
      await p.updateTransaction(t.copyWith(tags: const []));
      expect(heatmapChoice(p, 'tag:solo tag'), isNull);
    });

    test('a transfer-only tag is not offered and shows All spending', () async {
      final p = await fixture();
      await p.addTransaction(
        type: TxType.expense,
        categoryId: kTransferOutCategoryId,
        amount: 5000,
        note: 'Own savings',
        date: DateTime(2026, 9, 21, 9),
        tags: const ['Moves only'],
      );
      expect(p.heatmapTagKeys.contains('moves only'), isFalse);
      expect(heatmapChoice(p, 'tag:moves only'), isNull);
      expect(
        p.expenseByDayInMonth(sep, only: HeatmapFilter.tag('Moves only')),
        isEmpty,
      );
    });
  });

  group('widgets snapshot dates', () {
    test('epochDay counts the local date, as LocalDate.toEpochDay does', () {
      // On this machine (India, UTC+5:30) 00:30 local on 14 Dec 2026 is
      // still 13 Dec in UTC. LocalDate.of(2026, 12, 14).toEpochDay() is
      // 20801 (days from 1 Jan 1970).
      final justAfterMidnight = DateTime(2026, 12, 14, 0, 30);
      expect(epochDay(justAfterMidnight), 20801);
      expect(epochDay(DateTime(2026, 12, 14, 23, 59)), 20801);
      expect(epochDay(DateTime(1970, 1, 1)), 0);
      if (justAfterMidnight.timeZoneOffset > Duration.zero) {
        expect(justAfterMidnight.toUtc().day, 13);
      }
    });
  });

  group('pill and day sheet on screen', () {
    Future<void> pump(WidgetTester tester, FinanceProvider p, String? f) async {
      tester.view.physicalSize = const Size(400, 2600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        ChangeNotifierProvider.value(
          value: p,
          child: MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(
                child: SpendingHeatmap(month: sep, filter: f),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('pill totals by hand', (tester) async {
      final p = await fixture();
      await pump(tester, p, null);
      expect(find.text('₹3,450 on 6\u{00A0}days'), findsOneWidget);
      await pump(tester, p, 'cat:food');
      expect(find.text('₹1,400 on 4\u{00A0}days'), findsOneWidget);
      await pump(tester, p, 'cat:shopping');
      expect(find.text('₹1,900 on 2\u{00A0}days'), findsOneWidget);
      await pump(tester, p, 'tag:hill trip');
      expect(find.text('₹2,960 on 4\u{00A0}days'), findsOneWidget);
      expect(find.text('# Hill Trip'), findsOneWidget);
    });

    testWidgets('the tag day sheet lists both split parts', (tester) async {
      final p = await fixture();
      await pump(tester, p, 'tag:hill trip');
      await tester.tap(find.text('3').first);
      await tester.pumpAndSettle();
      final sheet = find.byType(BottomSheet);
      expect(
        find.descendant(
          of: sheet,
          matching: find.text('3 Sep 2026 · ₹1,000 on #\u{00A0}Hill\u{00A0}Trip'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(of: sheet, matching: find.byType(ListTile)),
        findsNWidgets(2),
      );
    });
  });
}

Matcher same_(Object o) => same(o);

/// HEAD's expenseByDayInMonth, copied from `git show HEAD`, through public
/// calls ([FinanceProvider.confirmedInMonth] hands out the same buckets).
Map<int, double> headByDay(FinanceProvider p, DateTime month) {
  final rows = p.confirmedInMonth(month);
  if (rows.isEmpty) return const {};
  final byDay = <int, double>{};
  for (final t in rows) {
    if (t.type != TxType.expense ||
        isTransferCategory(t.categoryId) ||
        !p.countsInTotals(t)) {
      continue;
    }
    final spend = p.netSpendOf(t);
    if (spend < 0.005 && p.refundedFor(t) > 0) continue;
    final day = t.effectiveDate.day;
    byDay[day] = (byDay[day] ?? 0) + spend;
  }
  return byDay;
}

/// HEAD's expensesOnDay.
List<Tx> headOnDay(FinanceProvider p, DateTime day) => [
  for (final t in p.transactions)
    if (t.type == TxType.expense &&
        !isTransferCategory(t.categoryId) &&
        p.countsInTotals(t) &&
        t.effectiveDate.year == day.year &&
        t.effectiveDate.month == day.month &&
        t.effectiveDate.day == day.day)
      t,
];

/// HEAD's _weekdayAvg, the weekday count done a day at a time.
List<double> headWeekdayAvg(FinanceProvider p) {
  final rows = p.transactions;
  if (rows.isEmpty) return List.filled(7, 0);
  final totals = List<double>.filled(7, 0);
  var first = rows.first.effectiveDate;
  for (final t in rows) {
    final d = t.effectiveDate;
    if (d.isBefore(first)) first = d;
    if (t.type != TxType.expense ||
        isTransferCategory(t.categoryId) ||
        !p.countsInTotals(t)) {
      continue;
    }
    totals[d.weekday - 1] += p.netSpendOf(t);
  }
  final counts = List<int>.filled(7, 0);
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  for (var d = DateTime(first.year, first.month, first.day);
      !d.isAfter(today);
      d = DateTime(d.year, d.month, d.day + 1)) {
    counts[d.weekday - 1]++;
  }
  return [for (var w = 0; w < 7; w++) counts[w] == 0 ? 0 : totals[w] / counts[w]];
}

Future<FinanceProvider> fixture() async {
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
    bool walletCounted = false,
    String? emiPlanId,
  }) => Tx(
    id: id,
    type: type,
    categoryId: categoryId,
    amount: amount,
    note: 'Quill Store',
    date: date,
    tags: tags,
    myShare: myShare,
    splitId: splitId,
    refundOf: refundOf,
    countIn: countIn,
    pending: pending,
    acctKey: acctKey,
    walletCounted: walletCounted,
    emiPlanId: emiPlanId,
  );

  final rows = [
    row('movedIn', 'food', 220, DateTime(2026, 8, 30, 10),
        countIn: DateTime(2026, 9, 2)),
    row('splitFood', 'food', 600, DateTime(2026, 9, 3, 12),
        splitId: 'sp1', tags: ['Hill Trip']),
    row('splitShop', 'shopping', 400, DateTime(2026, 9, 3, 12),
        splitId: 'sp1', tags: ['hill trip']),
    row('coffee', 'food', 120, DateTime(2026, 9, 3, 8)),
    row('lamp', 'shopping', 2000, DateTime(2026, 9, 5, 11),
        tags: ['HILL TRIP']),
    row('lampBack', 'other_income', 500, DateTime(2026, 9, 9, 11),
        type: TxType.income, refundOf: 'lamp'),
    row('tent', 'shopping', 800, DateTime(2026, 9, 7, 11), tags: ['Hill trip']),
    row('tentBack', 'other_income', 800, DateTime(2026, 10, 2, 11),
        type: TxType.income, refundOf: 'tent'),
    row('dinner', 'food', 1600, DateTime(2026, 9, 10, 21),
        myShare: 400, tags: ['hill trip', 'Hill Trip']),
    row('toSavings', kTransferOutCategoryId, 3000, DateTime(2026, 9, 10, 9),
        tags: ['Hill trip']),
    row('waiting', 'food', 700, DateTime(2026, 9, 12, 9),
        pending: true, tags: ['hill trip']),
    row('walletTea', 'food', 90, DateTime(2026, 9, 12, 17),
        acctKey: 'WALLET:7', tags: ['hill trip']),
    row('walletSnack', 'food', 60, DateTime(2026, 9, 12, 18),
        acctKey: 'WALLET:7', walletCounted: true, tags: ['hill trip']),
    row('emiFee', kEmiChargesCategoryId, 150, DateTime(2026, 9, 15, 0),
        emiPlanId: 'plan-x'),
    row('bookOut', 'shopping', 350, DateTime(2026, 9, 28, 10),
        countIn: DateTime(2026, 10, 1), tags: ['Hill trip']),
  ];
  SharedPreferences.setMockInitialValues({
    'transactions_v1': jsonEncode([for (final t in rows) t.toJson()]),
    'accounts_v1': jsonEncode([
      Account(
        id: 'w7',
        name: 'Desk wallet',
        type: AccountType.wallet,
        keys: const {'WALLET:7'},
      ).toJson(),
    ]),
  });
  final p = FinanceProvider();
  await p.load();
  return p;
}
