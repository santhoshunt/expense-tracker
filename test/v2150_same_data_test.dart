import 'dart:convert';

import 'package:expense_tracker/look/look_nav_bar.dart';
import 'package:expense_tracker/look/look_parts.dart';
import 'package:expense_tracker/look/planets_page.dart';
import 'package:expense_tracker/models/spend_budget.dart';
import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/planets/planets_view.dart';
import 'package:expense_tracker/screens/app_nav.dart';
import 'package:expense_tracker/screens/home_screen.dart';
import 'package:expense_tracker/services/launch_actions.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'ledger_test_files.dart';
import 'planets/harness.dart';
import 'planets/home_host.dart';
import 'planets/page_host.dart';

/// One list of things a person does, done on the map, in the space look and
/// with the planets open: the ledger, the preferences and the backup end the
/// same.
void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadFont();
    keepPictures();
    PlanetsKeeper.instance.take();
  });

  final month = PageHost.month;

  /// Text that is the same on two runs: ids in the order they come, and no
  /// clock times.
  String plain(String text) {
    final ids = <String, String>{};
    return text
        .replaceAllMapped(
          RegExp(r'[a-z]+_\d{12,}(_\d+)?|"(g|manual:)?\d{13,}[-_\d]*"'),
          (m) => ids.putIfAbsent(m[0]!, () => 'id${ids.length}'),
        )
        // A run may pass from one minute to the next.
        .replaceAll(RegExp(r'"timeLabel":"[^"]*"'), '')
        // The world of a category follows from its id.
        .replaceAll(RegExp(r'"planet":\d'), '')
        .replaceAll(RegExp(r'T\d\d:\d\d:\d\d(\.\d+)?Z?'), '')
        .replaceAll(RegExp(r'"(exportedAt|timeLabel)":"[^"]*"'), '');
  }

  test('a run that goes from one minute into the next is still the same', () {
    expect(
      plain('{"timeLabel":"3:42 PM","spent":5}'),
      plain('{"timeLabel":"3:43 PM","spent":5}'),
    );
    expect(plain('{"spent":5}'), isNot(plain('{"spent":6}')));
  });

  /// Everything on the phone, apart from the look and the month in which the
  /// star last burst.
  Future<Map<String, String>> stored(HomeHost h) async {
    final prefs = await SharedPreferences.getInstance();
    // What is on the disk: a reload while the app starts can leave a key out
    // of the copy in memory until the next one.
    await prefs.reload();
    return {
      'the ledger': plain(await storedLedger() ?? ''),
      'the backup': plain(
        jsonEncode([h.finance.exportData(), h.settings.toBackupMap()]),
      ),
      for (final k in prefs.getKeys().toList()..sort())
        // The widgets' key says which look they wear.
        if (k != 'look_v1' && k != 'planets_burst_v1' && k != 'widget_look_v1')
          k: plain('${prefs.get(k)}'),
    };
  }

  /// Where the two part first, short enough to read; empty when nowhere.
  String parts(Map<String, String> a, Map<String, String> b) {
    for (final k in {...a.keys, ...b.keys}) {
      final x = a[k] ?? '(none)', y = b[k] ?? '(none)';
      if (x == y) continue;
      var i = 0;
      while (i < x.length && i < y.length && x[i] == y[i]) {
        i++;
      }
      String near(String s) =>
          s.substring((i - 80).clamp(0, s.length), (i + 80).clamp(0, s.length));
      return '$k: ...${near(x)}... against ...${near(y)}...';
    }
    return '';
  }

  final waiting = Tx(
    id: 'w1',
    type: TxType.expense,
    categoryId: 'shopping',
    amount: 90,
    note: '',
    payee: 'Test alert',
    date: PageHost.on(18),
    source: TxSource.sms,
    sender: 'VM-TESTBK',
    pending: true,
  );

  Future<HomeHost> start(
    WidgetTester tester,
    String look, {
    double balance = 72450,
  }) async {
    final h = HomeHost(tester);
    await h.seed(
      balance: balance,
      prefs: {
        'look_v1': look,
        'transactions_v1': jsonEncode([waiting.toJson()]),
      },
    );
    PlanetsKeeper.instance.quality = PlanetsQuality.full;
    await h.show();
    // What every start writes for the home screen widgets.
    await h.pass(1);
    return h;
  }

  /// Everything the planets answer to.
  Future<void> play(HomeHost h) async {
    final tester = h.tester;
    await tester.dragFrom(const Offset(195, 300), const Offset(90, 20));
    await h.pass(.5);
    h.view!.controller!.visit('food');
    await h.pass(2);
    await h.back();
    await h.menu('Play the month');
    await h.pass(4);
    await h.back();
    await h.tap(find.byTooltip('Previous month'));
    await h.tap(find.byTooltip('Next month'));
    await h.load();
  }

  Future<void> act(HomeHost h) async {
    final tester = h.tester;
    Future<void> press(Finder f) async {
      await tester.ensureVisible(f.first);
      await tester.pump();
      await tester.tap(f.first);
      await h.pass(1.2);
    }

    Finder button(String label) => find.widgetWithText(LookButton, label);
    final home = tester.element(find.byType(HomeScreen));

    // Add: keys, then a category saves.
    await press(find.byTooltip('Add'));
    for (final k in ['2', '5', '0']) {
      await tester.tap(find.widgetWithText(LookBlock, k).first);
      await tester.pump();
    }
    await press(find.widgetWithText(LookBlock, 'Food'));
    await h.pass(6);

    // Review: another category files the row.
    LaunchActions.instance.pending.value = LaunchAction.openReview;
    await h.pass(2.4);
    await press(find.bySemanticsLabel('Save Test alert as another category'));
    await press(find.bySemanticsLabel('Food & Dining').last);
    await h.pass(6);
    if (find.text('To review').evaluate().isNotEmpty) await h.back();

    // Bills: paid, undone, paid.
    goBills(home);
    await h.pass(1.2);
    await press(button('Paid'));
    await press(button('Undo'));
    await press(button('Paid'));
    await h.back();

    // The rest with the month standing there: Review leaves Payments behind.
    await press(
      find.descendant(
        of: find.byType(LookNavBar),
        matching: find.text('Month'),
      ),
    );
    final f = h.finance;
    final gym = await PageHost.spend(f, 'health', 640, 11, note: 'Test gym');
    await h.pass(.5);
    await f.deleteTransaction(gym);
    await h.pass(.5);
    await f.addBudget(
      name: 'Test rides',
      limit: 3000,
      mode: BudgetMode.values.first,
      categoryIds: {'transport'},
    );
    await h.settings.setMonthlyBudget(55000);
    await h.pass(1);
  }

  testWidgets('the same on the map, in space and with the planets open', (
    tester,
  ) async {
    final after = <String, Map<String, String>>{};
    for (final (name, look, planets) in [
      ('map', 'map', false),
      ('space', 'space', false),
      ('3D from the map', 'map', true),
      ('3D from space', 'space', true),
    ]) {
      final h = await start(tester, look);
      final before = await stored(h);
      if (planets) {
        await h.open3D();
        await play(h);
        expect(HomeHost.planets, findsOneWidget);
        expect(parts(await stored(h), before), '', reason: 'looking writes');
      }
      await act(h);
      if (planets) {
        await h.load();
        expect(HomeHost.planets, findsOneWidget);
        await h.openMap();
      }
      // The widgets' figures are worked out in real time.
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 200)),
      );
      await h.pass(.5);
      after[name] = await stored(h);
      expect(parts(after[name]!, before), isNotEmpty);
      expect(tester.takeException(), isNull);
      await h.gone();
    }
    for (final name in after.keys) {
      expect(parts(after[name]!, after['map']!), '', reason: name);
    }
  });

  testWidgets('below zero only the month of the burst is written', (
    tester,
  ) async {
    final h = await start(tester, 'map', balance: -8250);
    final before = await stored(h);
    final prefs = await SharedPreferences.getInstance();
    await h.open3D();
    await h.pass(12);
    expect(h.settings.planetsBurstMonth, isNotNull);
    await prefs.reload();
    expect(
      prefs.getString('planets_burst_v1'),
      '${month.year}-${month.month.toString().padLeft(2, '0')}',
    );
    await play(h);
    await h.openMap();
    expect(parts(await stored(h), before), '');
    await h.gone();
  });
}
