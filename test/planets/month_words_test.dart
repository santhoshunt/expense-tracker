import 'dart:convert';

import 'package:expense_tracker/look/look_parts.dart';
import 'package:expense_tracker/look/map_month.dart';
import 'package:expense_tracker/look/planets_page.dart';
import 'package:expense_tracker/models/account.dart';
import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'harness.dart';
import 'page_host.dart';

/// The two faces of the first tab say the same of a month: what is left,
/// what waits for an answer, the bills and the line for anything else.
void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadFont();
    keepPictures();
    PlanetsKeeper.instance.take();
  });

  final month = PageHost.month, before = PageHost.before;

  /// What the map's own blocks say, without the categories.
  Set<String> onMap(WidgetTester tester) => {
    for (final b in tester.widgetList<LookBlock>(
      find.descendant(
        of: find.byType(MapMonth),
        matching: find.byType(LookBlock),
      ),
    ))
      if (!b.label.contains('smaller categor') &&
          !allCategories.any((c) => b.label.startsWith('${c.label}, ')))
        b.label,
  };

  /// Everything the planets page tells a screen reader, and shows.
  Set<String> onPlanets(WidgetTester tester) => {
    for (final s in tester.widgetList<Semantics>(
      find.descendant(
        of: find.byType(PlanetsPage),
        matching: find.byType(Semantics),
      ),
    ))
      ?s.properties.label,
  };

  Future<void> same(
    WidgetTester tester, {
    Future<void> Function(FinanceProvider p)? fill,
    Map<String, Object> prefs = const {},
    double budget = 60000,
    DateTime? shown,
    int? day,
    required List<String> says,
  }) async {
    final host = PageHost(tester)
      ..budget = budget
      ..size = const Size(390, 900);
    await host.seed(fill, {'look_v1': 'map', ...prefs});
    final at = shown ?? month;
    tester.view.physicalSize = host.size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    Future<void> put(Widget face) async {
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(() async {
        await tester.pumpWidget(host.app(face));
        for (var i = 0; i < 12; i++) {
          await tester.pump(const Duration(milliseconds: 50));
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
      });
      if (day != null) host.player.pick(at, day, 20);
      await tester.pump(const Duration(milliseconds: 600));
    }

    await put(
      MapMonth(
        month: at,
        player: host.player,
        onOpenDetails: ({section}) {},
        onViewCategory: (_, _) {},
      ),
    );
    final map = onMap(tester);
    expect(map, hasLength(says.length), reason: '$map');
    for (final s in says) {
      expect(map.where((m) => m.contains(s)), hasLength(1), reason: '$s $map');
    }
    await put(
      MonthPlanets(
        month: at,
        player: host.player,
        onViewCategory: (_, _) {},
        onFailed: () {},
      ),
    );
    final planets = onPlanets(tester);
    for (final m in map) {
      expect(planets, contains(m));
    }
    expect(tester.takeException(), isNull);
    await host.gone();
  }

  Map<String, Object> rows(
    List<Tx> rows, [
    List<Account> accounts = const [],
  ]) => {
    'transactions_v1': jsonEncode([for (final t in rows) t.toJson()]),
    if (accounts.isNotEmpty)
      'accounts_v1': jsonEncode([for (final a in accounts) a.toJson()]),
  };
  Tx waiting() => Tx(
    id: 'w1',
    type: TxType.expense,
    categoryId: 'food',
    amount: 90,
    note: 'Test alert',
    date: PageHost.on(18),
    pending: true,
  );

  /// A card whose limit is lower than its own alerts allow.
  final card = Account(
    id: 'c1',
    name: 'Demo Card',
    type: AccountType.creditCard,
    keys: const {'DEMO:4523'},
    creditLimit: 130000,
  );
  Tx charge(String id, double amount, int day, double left) => Tx(
    id: id,
    type: TxType.expense,
    categoryId: 'other_expense',
    amount: amount,
    note: '',
    smsBody: 'Rs.$amount',
    date: PageHost.on(day),
    source: TxSource.sms,
    sender: 'VM-DEMOBK',
    acctKey: 'DEMO:4523',
    balanceAfter: left,
  );
  final lowLimit = [
    charge('a', 1000, 9, 285000),
    charge('b', 125000, 17, 160000),
    charge('c', 45000, 19, 115000),
  ];
  Future<void> nothing(FinanceProvider p) async {}

  testWidgets('this month, with bills to come', (tester) async {
    await same(
      tester,
      says: ['left, ₹35,600 spent of ₹60,000', 'All reviewed', '2 bills due'],
    );
  });

  testWidgets('over the budget', (tester) async {
    await same(
      tester,
      budget: 20000,
      says: ['over, ₹35,600 spent of ₹20,000', 'All reviewed', '2 bills due'],
    );
  });

  testWidgets('with no budget', (tester) async {
    await same(
      tester,
      budget: 0,
      says: [
        'spent this month. Tap to set a budget.',
        'All reviewed',
        '2 bills due',
      ],
    );
  });

  testWidgets('a day that was picked', (tester) async {
    await same(
      tester,
      day: 9,
      says: ['left on 9 ', 'All reviewed', '2 bills due'],
    );
  });

  testWidgets('a month that is over', (tester) async {
    await same(
      tester,
      shown: before,
      says: [
        'was left, ₹6,000 spent of ₹60,000',
        'All reviewed',
        '2 bills due',
      ],
    );
  });

  testWidgets('nothing used yet, and nothing at all', (tester) async {
    await same(
      tester,
      fill: nothing,
      says: ['to spend this month. Nothing used yet.', 'All reviewed', 'Add a'],
    );
    await same(
      tester,
      fill: (p) => PageHost.spend(p, 'food', 500, 3, of: before),
      says: [
        'to spend this month. Nothing used yet.',
        'All reviewed',
        'No bills due',
      ],
    );
  });

  testWidgets('something to review', (tester) async {
    await same(
      tester,
      fill: nothing,
      prefs: rows([waiting()]),
      says: ['left, ₹0 spent of ₹60,000', '1 to review', 'No bills due'],
    );
  });

  testWidgets('a card whose limit looks too low', (tester) async {
    await same(
      tester,
      fill: nothing,
      prefs: rows(lowLimit, [card]),
      budget: 500000,
      says: ['₹5,00,000', 'Check a card', 'No bills due'],
    );
    // Behind something to review it takes the line of its own.
    await same(
      tester,
      fill: nothing,
      prefs: rows([...lowLimit, waiting()], [card]),
      budget: 500000,
      says: ['₹5,00,000', '1 to review', 'No bills due', 'limit of Demo Card'],
    );
  });
}
