import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:expense_tracker/models/heatmap_filter.dart';
import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/providers/settings_provider.dart';
import 'package:expense_tracker/services/home_widgets_service.dart';
import 'package:expense_tracker/widgets/spending_heatmap.dart';

/// Reviewer's proof tests for the v2.5.0 Spending heatmap widget's
/// snapshot block. Every name, amount and merchant is made up.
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

  Tx row(
    String id,
    String categoryId,
    double amount,
    DateTime date, {
    List<String> tags = const [],
    DateTime? countIn,
    TxType type = TxType.expense,
  }) => Tx(
    id: id,
    type: type,
    categoryId: categoryId,
    amount: amount,
    note: 'Heron Stores',
    date: date,
    tags: tags,
    countIn: countIn,
  );

  Future<FinanceProvider> load(
    List<Tx> rows, {
    List<Map<String, dynamic>> customs = const [],
  }) async {
    SharedPreferences.setMockInitialValues({
      'transactions_v1': jsonEncode([for (final t in rows) t.toJson()]),
      if (customs.isNotEmpty) 'custom_categories_v1': jsonEncode(customs),
    });
    final p = FinanceProvider();
    await p.load();
    return p;
  }

  Future<Map<String, dynamic>> block(FinanceProvider p, DateTime at) async {
    final s = SettingsProvider();
    await s.load();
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

  final customs = [
    {
      'id': 'cat_pets',
      'label': 'Pet care',
      'type': 'expense',
      'icon': 'category',
      'color': 0xFF8E44AD,
    },
    // A custom transfer category: the pill leaves it out.
    {
      'id': 'cat_chit',
      'label': 'Chit fund',
      'type': 'expense',
      'transfer': true,
      'icon': 'category',
      'color': 0xFF16A085,
    },
  ];

  test('a custom category counted in only through a moved row', () async {
    final p = await load([
      row('kibble', 'cat_pets', 640, DateTime(2026, 10, 30, 9),
          countIn: DateTime(2026, 11, 4)),
      row('chit', 'cat_chit', 5000, DateTime(2026, 11, 6, 9)),
      row('tea', 'food', 80, DateTime(2026, 11, 7, 9), tags: ['Office']),
    ], customs: customs);
    final b = await block(p, now);
    final pets = (b['categories'] as List).firstWhere(
      (c) => c['id'] == 'cat:cat_pets',
    );
    expect(pets['label'], 'Pet care');
    expect(pets['days'], [
      [4, 640.0, '640'],
    ]);
    expect(
      pets['total'],
      heatmapTotalLine(
        p.expenseByDayInMonth(nov, only: const HeatmapFilter.category('cat_pets')),
      ),
    );
    final ids = {for (final c in choices(b)) c['id']};
    expect(ids.contains('cat:cat_chit'), isFalse, reason: 'a transfer');
  });

  testWidgets('order and labels equal the pill sheet as it renders', (
    tester,
  ) async {
    final p = await tester.runAsync(
      () => load([
        row('kibble', 'cat_pets', 640, DateTime(2026, 11, 4, 9)),
        row('tea', 'food', 80, DateTime(2026, 11, 7, 9),
            tags: ['Office', 'Monsoon']),
        row('cab', 'transport', 300, DateTime(2026, 11, 9, 9),
            tags: ['Monsoon']),
        row('move', kTransferOutCategoryId, 900, DateTime(2026, 11, 9, 9),
            tags: ['Moves only']),
      ], customs: customs),
    );
    final b = (await tester.runAsync(() => block(p!, now)))!;
    tester.view.physicalSize = const Size(400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: p!,
        child: MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(child: SpendingHeatmap(month: nov)),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('All spending'));
    await tester.pumpAndSettle();
    final body = tester.widget(
      find.byWidgetPredicate(
        (w) => w.runtimeType.toString().startsWith('_PickerSheetBody'),
      ),
    );
    final items = (body as dynamic).items as List;
    final sheet = [
      for (final i in items)
        if (!(i.isHeader as bool))
          ((i as dynamic).value as String? ?? '', i.label as String),
    ];
    final headers = [
      for (final i in items)
        if ((i as dynamic).isHeader as bool) i.label as String,
    ];
    final widget = [
      for (final c in choices(b)) (c['id'] as String, c['label'] as String),
    ];
    expect(widget, sheet);
    expect(headers, ['Categories', 'Tags']);
  });

  test('size with many categories and tags', () async {
    final customsMany = [
      for (var i = 0; i < 30; i++)
        {
          'id': 'cat_c$i',
          'label': 'Custom spend $i',
          'type': 'expense',
          'icon': 'category',
          'color': 0xFF336699,
        },
    ];
    final rows = <Tx>[
      // 200 tags used last year only: offered, but nothing this month.
      for (var i = 0; i < 200; i++)
        row('old$i', 'food', 50, DateTime(2025, 6, 1 + i % 28, 9),
            tags: ['Old tag $i']),
      // 40 tags and 30 custom categories with spend on every day so far.
      for (var d = 1; d <= 30; d++)
        for (var i = 0; i < 40; i++)
          row('t$d-$i', 'cat_c${i % 30}', 1234.5 + i, DateTime(2026, 11, d, 9),
              tags: ['Busy tag $i']),
    ];
    final p = await load(rows, customs: customsMany);
    final b = await block(p, now);
    final s = SettingsProvider();
    await s.load();
    final whole = jsonEncode(buildHomeWidgetSnapshot(p, s, now, const []));
    final heat = jsonEncode(b);
    // Printed for the report.
    // ignore: avoid_print
    print('heatmap block ${heat.length} chars, whole snapshot '
        '${whole.length} chars, choices ${choices(b).length}');
    final quiet = [
      for (final c in choices(b))
        if (!c.containsKey('days')) jsonEncode(c).length,
    ];
    expect(quiet.length, greaterThanOrEqualTo(200));
    expect(quiet.reduce((a, b) => a > b ? a : b), lessThan(60));
  });

  test('the headless sync writes the block from the ledger alone', () async {
    final today = DateTime.now();
    final p = await load([
      row('lunch', 'food', 210, DateTime(today.year, today.month, today.day, 9),
          tags: ['Desk']),
    ]);
    final s = SettingsProvider();
    await s.load();
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    try {
      await HomeWidgetsService(headless: true).sync(p, s);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString('home_widget_data_v1');
    expect(raw, isNotNull);
    final heat = (jsonDecode(raw!) as Map<String, dynamic>)['heatmap'] as Map;
    expect(heat['all']['total'], heatmapTotalLine({today.day: 210}));
    expect(
      (heat['tags'] as List).map((c) => c['id']),
      ['tag:${tagKey('Desk')}'],
    );
  });

  test('a later bill this month gets a dot, an earlier one does not', () async {
    final today = DateTime.now();
    final last = DateTime(today.year, today.month + 1, 0).day;
    final p = await load(const []);
    if (today.day > 1) {
      await p.addReminder(
        name: 'Finch Broadband',
        dayOfMonth: today.day - 1,
        expectedAmount: 700,
        categoryId: 'other_expense',
      );
    }
    if (today.day < last) {
      await p.addReminder(
        name: 'Lark Insurance',
        dayOfMonth: last,
        expectedAmount: 1500,
        categoryId: 'other_expense',
      );
    }
    final b = await block(p, today.add(const Duration(milliseconds: 200)));
    expect(b['bills'], [if (today.day < last) last]);
  });
}
