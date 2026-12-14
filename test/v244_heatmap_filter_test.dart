import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:expense_tracker/models/account.dart';
import 'package:expense_tracker/models/heatmap_filter.dart';
import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/providers/settings_provider.dart';
import 'package:expense_tracker/services/backup_service.dart';
import 'package:expense_tracker/widgets/spending_heatmap.dart';

/// v2.4.4: the Spending heatmap shades by one category or one tag. The
/// figures below are worked out by hand from the ledger in [ledger]; every
/// name, amount and merchant is made up.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    setCustomCategories(const []);
    setBuiltinOverrides(const {});
    FinanceProvider.useIsolateCodec = false;
  });

  final nov = DateTime(2026, 11);
  const food = HeatmapFilter.category('food');
  // A different case from every row's spelling: tags match by tagKey.
  final goa = HeatmapFilter.tag('GOA trip');

  group('figures', () {
    test('All spending stays as before', () async {
      final p = await ledger();
      expect(p.expenseByDayInMonth(nov), {
        2: 120.0, // moved in from 29 Oct
        3: 1900.0, // 400 food + 1,500 shopping
        5: 1000.0, // the category split, 300 + 700
        10: 300.0, // own share of the group bill
      });
    });

    test('a category counts its own rows and its split part', () async {
      final p = await ledger();
      expect(p.expenseByDayInMonth(nov, only: food), {
        2: 120.0,
        3: 400.0,
        5: 300.0,
        10: 300.0,
      });
    });

    test('a tag counts its rows whatever the case, transfers left out', () async {
      final p = await ledger();
      expect(p.expenseByDayInMonth(nov, only: goa), {
        3: 400.0,
        5: 300.0,
        10: 300.0,
      });
      // The same tag in lower case is the same filter.
      expect(
        p.expenseByDayInMonth(nov, only: HeatmapFilter.tag('goa trip')),
        p.expenseByDayInMonth(nov, only: goa),
      );
    });

    test('the moved row counts in December under its choice', () async {
      final p = await ledger();
      expect(p.expenseByDayInMonth(DateTime(2026, 12), only: food), {2: 650.0});
      expect(p.expenseByDayInMonth(DateTime(2026, 12), only: goa), {2: 650.0});
    });

    test('the day lists hold only the rows of the choice', () async {
      final p = await ledger();
      List<String> ids(DateTime day, HeatmapFilter? only) => [
        for (final t in p.expensesOnDay(day, only: only)) t.id,
      ];
      expect(ids(DateTime(2026, 11, 5), food), ['partFood']);
      expect(ids(DateTime(2026, 11, 5), null)..sort(), [
        'partFood',
        'partShop',
      ]);
      expect(ids(DateTime(2026, 11, 3), food), ['dinner']);
      // The refunded purchase stays listed, as it does under All.
      expect(ids(DateTime(2026, 11, 8), goa), ['jacket']);
      // The group bill, not the tagged transfer on the same day.
      expect(ids(DateTime(2026, 11, 10), goa), ['group']);
      // Waiting for review and the uncounted wallet row: nothing.
      expect(ids(DateTime(2026, 11, 12), goa), isEmpty);
      expect(ids(DateTime(2026, 11, 12), food), isEmpty);
    });

    test('weekday averages follow the choice over the same days', () async {
      final p = await ledger();
      final all = p.avgExpenseByWeekday();
      final byFood = p.avgExpenseByWeekday(only: food);
      final byTag = p.avgExpenseByWeekday(only: goa);
      int wd(int y, int m, int d) => DateTime(y, m, d).weekday - 1;
      // Each weekday's totals, by hand. The divisor is the same for all
      // three (that weekday's count from the first row to today), so the
      // filtered average over the whole one is the totals' ratio.
      final allTotals = <int, double>{
        wd(2026, 11, 2): 120, // Monday
        wd(2026, 11, 3): 1900 + 300, // Tuesday, 3 and 10 Nov
        wd(2026, 11, 5): 1000, // Thursday
        wd(2026, 12, 2): 650, // Wednesday, the moved row
      };
      final foodTotals = <int, double>{
        wd(2026, 11, 2): 120,
        wd(2026, 11, 3): 400 + 300,
        wd(2026, 11, 5): 300,
        wd(2026, 12, 2): 650,
      };
      final tagTotals = <int, double>{
        wd(2026, 11, 3): 400 + 300,
        wd(2026, 11, 5): 300,
        wd(2026, 12, 2): 650,
      };
      for (var w = 0; w < 7; w++) {
        expect(all[w] > 0, allTotals.containsKey(w), reason: 'weekday $w');
        expect(byFood[w] > 0, foodTotals.containsKey(w), reason: 'food $w');
        expect(byTag[w] > 0, tagTotals.containsKey(w), reason: 'tag $w');
        if (all[w] == 0) continue;
        expect(
          byFood[w] / all[w],
          closeTo((foodTotals[w] ?? 0) / allTotals[w]!, 1e-9),
        );
        expect(
          byTag[w] / all[w],
          closeTo((tagTotals[w] ?? 0) / allTotals[w]!, 1e-9),
        );
      }
      // The unfiltered average is untouched by a filtered ask.
      expect(p.avgExpenseByWeekday(), same(all));
    });
  });

  group('choice', () {
    test('only tags on counted spending can be chosen', () async {
      final p = await ledger();
      expect(p.allTags.map((u) => tagKey(u.tag)).toSet(), {
        'goa trip',
        'returned only',
        'money in only',
        'moves only',
        'wallet only',
      });
      expect(p.heatmapTagKeys, {'goa trip'});
      // Worked out once per change, not on every ask.
      expect(p.heatmapTagKeys, same(p.heatmapTagKeys));
    });

    test('a category and a tag show by their names', () async {
      final p = await ledger();
      final cat = heatmapChoice(p, 'cat:food')!;
      expect(cat.label, 'Food & Dining');
      expect(cat.name, 'Food & Dining');
      expect(cat.color, categoryById('food').color);
      final tag = heatmapChoice(p, 'tag:goa trip')!;
      // The spelling the Tags list shows.
      final spelling = p.allTags
          .firstWhere((u) => tagKey(u.tag) == 'goa trip')
          .tag;
      expect(tag.label, '# $spelling');
      expect(tag.name, spelling);
      expect(tag.filter, goa);
      expect(heatmapChoice(p, null), isNull);
    });

    test('falls back to All spending when its category or tag is gone', () async {
      const gifts = TxCategory(
        id: 'gift_cards',
        label: 'Gift cards',
        icon: Icons.card_giftcard,
        color: Colors.teal,
        type: TxType.expense,
      );
      setCustomCategories(const [gifts]);
      final p = await ledger();
      expect(heatmapChoice(p, 'cat:gift_cards')?.label, 'Gift cards');

      // Deleted.
      setCustomCategories(const []);
      expect(heatmapChoice(p, 'cat:gift_cards'), isNull);

      // Now a transfer category.
      setCustomCategories(const [
        TxCategory(
          id: 'gift_cards',
          label: 'Gift cards',
          icon: Icons.card_giftcard,
          color: Colors.teal,
          type: TxType.expense,
          isTransfer: true,
        ),
      ]);
      expect(heatmapChoice(p, 'cat:gift_cards'), isNull);
      expect(heatmapChoice(p, 'cat:$kTransferOutCategoryId'), isNull);

      // A tag no confirmed row carries; one only on the row waiting for
      // review counts as none.
      expect(heatmapChoice(p, 'tag:old trip'), isNull);
      expect(heatmapChoice(p, 'tag:waiting only'), isNull);
      // Tags only on rows the heatmap never counts: a transfer, income, an
      // uncounted wallet row, a purchase refunded in full.
      for (final only in [
        'moves only',
        'money in only',
        'wallet only',
        'returned only',
      ]) {
        expect(heatmapChoice(p, 'tag:$only'), isNull, reason: only);
      }

      // Values that are not a choice at all.
      expect(heatmapChoice(p, 'food'), isNull);
      expect(heatmapChoice(p, 'cat:'), isNull);
    });
  });

  group('stored', () {
    test('survives a restart', () async {
      final s = SettingsProvider();
      await s.load();
      expect(s.heatmapFilter, isNull);
      await s.setHeatmapFilter(goa.stored);
      expect(goa.stored, 'tag:goa trip');

      final again = SettingsProvider();
      await again.load();
      expect(again.heatmapFilter, 'tag:goa trip');

      await again.setHeatmapFilter(null);
      final cleared = SettingsProvider();
      await cleared.load();
      expect(cleared.heatmapFilter, isNull);
    });

    test('travels in the backup and comes back on a replace restore', () async {
      final p = await ledger();
      final s = SettingsProvider();
      await s.load();
      await s.setHeatmapFilter('cat:food');
      final data = p.exportData()..['settings'] = s.toBackupMap();
      expect(data['settings']['heatmapFilter'], 'cat:food');
      final file =
          jsonDecode(jsonEncode(data)) as Map<String, dynamic>;

      SharedPreferences.setMockInitialValues({});
      final p2 = FinanceProvider();
      await p2.load();
      final s2 = SettingsProvider();
      await s2.load();
      expect(s2.heatmapFilter, isNull);
      await BackupService.importBackup(p2, file, replace: true, settings: s2);
      expect(s2.heatmapFilter, 'cat:food');
      final reloaded = SettingsProvider();
      await reloaded.load();
      expect(reloaded.heatmapFilter, 'cat:food');

      // All spending travels as an empty value and clears the choice.
      await s.setHeatmapFilter(null);
      expect(s.toBackupMap()['heatmapFilter'], '');
      await s2.applyBackupMap(
        jsonDecode(jsonEncode(s.toBackupMap())) as Map<String, dynamic>,
      );
      expect(s2.heatmapFilter, isNull);
    });

    test('a missing, wrongly typed or unknown key changes nothing', () async {
      final s = SettingsProvider();
      await s.load();
      await s.setHeatmapFilter('tag:goa trip');
      await s.applyBackupMap({'heatmapFilter': 42, 'someLaterSetting': 'x'});
      expect(s.heatmapFilter, 'tag:goa trip');
      await s.applyBackupMap(const {});
      expect(s.heatmapFilter, 'tag:goa trip');
    });
  });
}

/// November 2026 in made-up rows: a category split, a refund that nets a
/// purchase to zero, a group split, a transfer carrying the tag, a row
/// waiting for review, a wallet row with Count as spending off, and rows
/// moved across months. Tags are spelled in different cases.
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
    // One payment split across two categories; only the food part is tagged.
    row(
      'partFood',
      'food',
      300,
      DateTime(2026, 11, 5, 13),
      splitId: 'split1',
      tags: ['goa TRIP'],
    ),
    row('partShop', 'shopping', 700, DateTime(2026, 11, 5, 13), splitId: 'split1'),
    // Refunded in full on 20 Nov: nothing on the 8th.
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
      tags: ['Money in only'],
    ),
    // A group bill: own share 300 of 1,200.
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
      tags: ['Goa trip', 'waiting only'],
    ),
    row(
      'walletRow',
      'food',
      250,
      DateTime(2026, 11, 12, 18),
      acctKey: 'WALLET:9',
      tags: ['Goa trip', 'Wallet only'],
    ),
    // Moved out of November into December, and into November from October.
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
  // The set-up holds as meant.
  final jacketBack = p.transactions.firstWhere((t) => t.id == 'jacketBack');
  expect(p.isLinkedRefund(jacketBack), isTrue);
  final wallet = p.transactions.firstWhere((t) => t.id == 'walletRow');
  expect(p.countsInTotals(wallet), isFalse);
  expect(p.transactions.any((t) => t.id == 'waiting'), isFalse);
  return p;
}
