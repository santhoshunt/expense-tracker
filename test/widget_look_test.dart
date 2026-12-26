import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:expense_tracker/look/account_block.dart';
import 'package:expense_tracker/look/budget_colour.dart';
import 'package:expense_tracker/look/look_colors.dart';
import 'package:expense_tracker/look/look_theme.dart';
import 'package:expense_tracker/look/map_layout.dart';
import 'package:expense_tracker/look/planets_month.dart' show worldOf;
import 'package:expense_tracker/look/widget_look.dart';
import 'package:expense_tracker/models/account.dart';
import 'package:expense_tracker/models/spend_budget.dart';
import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/providers/settings_provider.dart';
import 'package:expense_tracker/screens/settings_screen.dart';
import 'package:expense_tracker/services/budget_widget_service.dart';
import 'package:expense_tracker/services/drive_backup_service.dart';
import 'package:expense_tracker/services/home_widgets_service.dart';
import 'package:expense_tracker/utils/app_palettes.dart';
import 'package:expense_tracker/utils/format.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The New look's home screen widgets: what the app writes for them, and
/// that Classic's data stays as it was.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // Late in a month with a full one before it, whatever day the suite runs.
  final now = DateTime(2026, 7, 18, 14, 30);
  final month = DateTime(2026, 7);

  late FinanceProvider f;
  late SettingsProvider s;
  late String bank;
  late String card;
  late String cash;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    setCustomCategories(const []);
    setBuiltinOverrides(const {});
    FinanceProvider.figuresClock = () => now;
    addTearDown(() => FinanceProvider.figuresClock = DateTime.now);
    f = FinanceProvider();
    await f.load();
    s = SettingsProvider();
    await s.load();
    // Said, not left to the default, which is a release's own choice.
    await s.setLook(AppLook.classic);
    await s.setMonthlyBudget(60000);
    bank = await f.addAccount(name: 'Plover Bank', type: AccountType.bank);
    card = await f.addAccount(
      name: 'Kestrel Card',
      type: AccountType.creditCard,
      creditLimit: 90000,
    );
    cash = await f.addAccount(name: 'Cash', type: AccountType.cash);
    Future<void> pay(
      String cat,
      double amount,
      DateTime d, {
      String? on,
      TxType type = TxType.expense,
    }) async {
      final id = await f.addTransaction(
        type: type,
        categoryId: cat,
        amount: amount,
        note: 'Test $cat',
        date: d,
      );
      await f.assignAccount(id, on ?? bank);
    }

    // More categories than the map has blocks for.
    setCustomCategories([
      for (final (id, color) in const [
        ('gifts', Colors.teal),
        ('pets', Colors.brown),
        ('travel', Colors.indigo),
        ('rent', Colors.lime),
        ('garden', Colors.green),
      ])
        TxCategory(
          id: id,
          label: id,
          icon: Icons.category,
          color: color,
          type: TxType.expense,
        ),
    ]);
    var n = 0;
    for (final cat in [
      'food', 'shopping', 'bills', 'transport', 'health', 'education', //
      'entertainment', 'gifts', 'pets', 'travel', 'rent', 'garden',
    ]) {
      n++;
      await pay(cat, 700.0 * n + 0.4, DateTime(2026, 7, n % 17 + 1, 10));
      await pay(cat, 90.0 * n, DateTime(2026, 6, n % 28 + 1, 10));
    }
    await pay('food', 310, DateTime(2026, 7, 18, 9), on: card);
    await pay('food', 5000, DateTime(2026, 7, 18, 8), type: TxType.income);
    // Moved money is not spending.
    await pay('transfer_out', 7000, DateTime(2026, 7, 16, 9));
    await f.addBudget(
      name: 'Shopping',
      limit: 900,
      mode: BudgetMode.include,
      categoryIds: const {'shopping'},
    );
    await f.setManualBalance(bank, 68150);
    await f.setManualBalance(cash, 2500);
    await f.setManualBalance(card, 12400);
  });

  Map<String, dynamic> home({required bool look, bool light = false}) =>
      buildHomeWidgetSnapshot(f, s, now, const [], light: light, look: look);

  /// [o] without the keys only the New widgets read.
  Object? plain(Object? o) {
    const added = {
      'look', 'fill', 'cat', 'planet', 'figure', 'weight', 'low', //
      'amountLabel',
    };
    return switch (o) {
      Map() => {
        for (final e in o.entries)
          if (!added.contains(e.key)) e.key: plain(e.value),
      },
      List() => [for (final v in o) plain(v)],
      _ => o,
    };
  }

  group('which widgets a look has', () {
    test('Classic has Classic ones, whatever the Widgets choice says', () {
      for (final c in WidgetChoice.values) {
        expect(widgetSkin(AppLook.classic, c), WidgetSkin.classic);
      }
    });

    test('every other look has a New skin, and a choice wins over it', () {
      for (final l in AppLook.values.where((l) => l != AppLook.classic)) {
        expect(widgetSkin(l), isNot(WidgetSkin.classic));
        expect(widgetSkin(l, WidgetChoice.map), WidgetSkin.map);
        expect(widgetSkin(l, WidgetChoice.space), WidgetSkin.space);
      }
    });

    test('the look alone says map or planets', () {
      expect(widgetSkin(AppLook.map), WidgetSkin.map);
      expect(widgetSkin(AppLook.space), WidgetSkin.space);
    });

    test('the planets open over the map leave the widgets a map', () async {
      await s.setLook(AppLook.map);
      final before = widgetLookJson(f, s);
      s.setPlanetsOpen(true);
      expect(s.dress, AppLook.space);
      expect(widgetSkinOf(s), WidgetSkin.map);
      expect(widgetLookJson(f, s), before);
    });

    test('the Widgets choice is stored, and stays out of backups', () async {
      expect(s.widgetChoice, WidgetChoice.app);
      final backup = jsonEncode(s.toBackupMap());
      var told = 0;
      s.addListener(() => told++);
      await s.setWidgetChoice(WidgetChoice.space);
      await s.setWidgetChoice(WidgetChoice.space);
      expect(told, 1);
      expect(jsonEncode(s.toBackupMap()), backup);
      final again = SettingsProvider();
      await again.load();
      expect(again.widgetChoice, WidgetChoice.space);
      for (final bad in ['rings', 3]) {
        SharedPreferences.setMockInitialValues({'widget_choice_v1': bad});
        final other = SettingsProvider();
        await other.load();
        expect(other.widgetChoice, WidgetChoice.app, reason: '$bad');
      }
    });

    test('Kotlin knows each skin by its word', () {
      final kt = File(
        'android/app/src/main/kotlin/com/fabletest/expense_tracker/'
        'WidgetLook.kt',
      ).readAsStringSync();
      expect(kt, contains('"flutter.$kWidgetLookKey"'));
      for (final skin in WidgetSkin.values.where((k) => k != WidgetSkin.map)) {
        expect(kt, contains('"${skin.name}" -> Skin.'));
      }
    });
  });

  group('Classic', () {
    test('writes its name and nothing else', () {
      expect(buildWidgetLook(f, s), {'skin': 'classic'});
    });

    test('gets none of the New fields, and New changes none of its own', () {
      for (final light in [true, false]) {
        final classic = home(look: false, light: light);
        final added = home(look: true, light: light);
        expect(classic.containsKey('look'), isFalse);
        expect(jsonEncode(plain(added)), jsonEncode(plain(classic)));
        for (final list in ['recent', 'upcoming', 'accounts']) {
          for (final r in (classic[list] as List).cast<Map>()) {
            expect(r.keys, isNot(contains('fill')), reason: list);
          }
        }
      }
      final a = buildWidgetSnapshot(f, s, now);
      final b = buildWidgetSnapshot(f, s, now, look: true);
      expect(jsonEncode(plain(b)), jsonEncode(plain(a)));
      expect((a.first as Map).keys, isNot(contains('fill')));
    });
  });

  group('New colours', () {
    test("are the app's own in light and dark, for every palette", () async {
      await s.setLook(AppLook.map);
      for (final palette in AppPalette.values) {
        for (final accent in [palette.colors.accent, const Color(0xFF336699)]) {
          await s.setPalette(palette);
          await s.setAccent(accent);
          final look = buildWidgetLook(f, s);
          for (final b in Brightness.values) {
            final app = buildLookTheme(
              brightness: b,
              accent: s.accent,
              palette: s.palette,
            ).extension<LookColors>()!;
            final set = look[b.name] as Map<String, int>;
            expect(set['bg'], app.bg.toARGB32());
            expect(set['panel'], app.panel.toARGB32());
            expect(set['ink'], app.ink.toARGB32());
            expect(set['mute'], app.mute.toARGB32());
            expect(set['line'], app.line.toARGB32());
            expect(set['out'], app.out.toARGB32());
            expect(set['income'], app.income.toARGB32());
            expect(set['main'], app.main.toARGB32());
            expect(set['onMain'], app.onMain.toARGB32());
          }
        }
      }
    });

    test("space has one set, day and night: the app's own", () {
      final look = buildWidgetLook(f, s, as: WidgetSkin.space);
      expect(look['light'], look['dark']);
      expect(look['skin'], 'space');
      final set = look['light'] as Map<String, int>;
      expect(set['bg'], LookColors.space.bg.toARGB32());
      expect(set['ink'], LookColors.space.ink.toARGB32());
    });

    test('every word reads on what it stands on', () {
      double ratio(int a, int b) {
        final x = Color(a).computeLuminance() + 0.05;
        final y = Color(b).computeLuminance() + 0.05;
        return x > y ? x / y : y / x;
      }

      for (final skin in [WidgetSkin.map, WidgetSkin.space]) {
        final look = buildWidgetLook(f, s, as: skin);
        for (final b in ['light', 'dark']) {
          final c = look[b] as Map<String, int>;
          for (final word in ['ink', 'mute', 'out', 'income']) {
            expect(ratio(c[word]!, c['bg']!), greaterThanOrEqualTo(4.5));
          }
          expect(ratio(c['ink']!, c['panel']!), greaterThanOrEqualTo(4.5));
          expect(ratio(c['onMain']!, c['main']!), greaterThanOrEqualTo(4.5));
        }
      }
      // A block's words are one dark ink on every category's colour.
      for (final e in f.expenseByCategory(month)) {
        expect(
          ratio(lookMark(e.key)['fill'] as int, kBlockInk.toARGB32()),
          greaterThanOrEqualTo(4.5),
        );
      }
    });
  });

  group('New figures are the ones the app shows', () {
    Map<String, dynamic> look() =>
        home(look: true)['look'] as Map<String, dynamic>;

    test("the split's blocks, the rest and the budget", () {
      final l = look();
      final spend = f.expenseByCategory(month);
      expect(spend.length, greaterThan(kMapBlocks));
      final blocks = (l['blocks'] as List).cast<Map<String, dynamic>>();
      expect(blocks, hasLength(kMapBlocks));
      for (var i = 0; i < blocks.length; i++) {
        expect(blocks[i]['label'], spend[i].key.label);
        expect(blocks[i]['amount'], spend[i].value);
        expect(blocks[i]['amountLabel'], fmtMoneyWhole(spend[i].value));
        expect(blocks[i]['fill'], blockColor(spend[i].key.color).toARGB32());
      }
      // The same planet as on the app's own pages, one for each of the nine.
      expect(blocks.map((b) => b['planet']), [
        for (final e in spend.take(kMapBlocks)) worldOf(e.key.id),
      ]);
      expect(l['moreCount'], spend.length - kMapBlocks);
      final all =
          blocks.fold(0.0, (t, b) => t + (b['amount'] as double)) +
          (l['more'] as double);
      expect(
        all,
        closeTo(
          f.expenseByCategory(month).fold(0.0, (t, e) => t + e.value),
          0.001,
        ),
      );
      expect(l['spent'], f.budgetSpentInMonth(month));
      expect(l['cap'], 60000);
    });

    test("last month's running total", () {
      final l = look();
      final byDay = (l['lastByDay'] as List).cast<double>();
      expect(byDay, hasLength(31));
      for (final d in [1, 10, 18, 30]) {
        final spent = f.transactions
            .where(
              (t) =>
                  t.type == TxType.expense &&
                  t.categoryId != 'transfer_out' &&
                  t.date.year == 2026 &&
                  t.date.month == 6 &&
                  t.date.day <= d,
            )
            .fold(0.0, (t, x) => t + x.amount);
        expect(byDay[d - 1], closeTo(spent, 0.001), reason: 'day $d');
      }
      // A 30-day month keeps its whole total for a 31st.
      expect(byDay[30], byDay[29]);
      expect(l['lastLabel'], 'June');
    });

    test('the balance, only while it is below zero', () async {
      expect(look().containsKey('balance'), isFalse);
      await f.setManualBalance(bank, -9200);
      expect(widgetBalance(f), lessThan(0));
      expect(look()['balance'], widgetBalance(f));
    });

    test('each account as its block', () async {
      Map<String, dynamic> row(String id) =>
          (home(look: true)['accounts'] as List)
              .cast<Map<String, dynamic>>()
              .singleWhere((r) => r['id'] == id);
      final bankAccount = f.accounts.singleWhere((a) => a.id == bank);
      expect(row(bank)['fill'], 'yours');
      expect(row(bank)['figure'], fmtMoneyTidy(f.accountBalance(bankAccount)));
      expect(row(bank)['weight'], f.accountBalance(bankAccount));
      final cardAccount = f.accounts.singleWhere((a) => a.id == card);
      expect(row(card)['fill'], 'owed');
      expect(row(card)['figure'], fmtMoneyTidy(f.cardDue(cardAccount)!));
      expect(row(card)['weight'], f.cardDue(cardAccount));
      expect(row(cash)['low'], isNot(isTrue));
      await f.setManualBalance(cash, -50);
      expect(row(cash)['low'], isTrue);
      // Paid off: neither yours nor owed.
      await f.setManualBalance(card, 0);
      final paid = accountBlock(f, f.accounts.singleWhere((a) => a.id == card));
      expect(paid.fill, AccountFill.plain);
      expect(paid.figure, 'Nothing due');
    });

    test('what is left of each budget, or how far over', () {
      final e = buildWidgetSnapshot(f, s, now, look: true).cast<Map>();
      final overall = e.singleWhere((e) => e['id'] == '_overall');
      expect(
        overall['amountLabel'],
        fmtMoneyTidy(60000 - f.budgetSpentInMonth(month)),
      );
      final shopping = e.singleWhere((e) => e['name'] == 'Shopping');
      expect(shopping['over'], isTrue);
      expect(
        shopping['amountLabel'],
        fmtMoneyTidy((shopping['spent'] as double) - 900),
      );
      // The planet the budget's own page shows; the star has none.
      expect(shopping['planet'], worldOf('shopping'));
      expect(overall.containsKey('planet'), isFalse);
    });

    test('a budget for all but some categories has the star', () async {
      await f.addBudget(
        name: 'All but food',
        limit: 40000,
        mode: BudgetMode.exclude,
        categoryIds: const {'food'},
      );
      final e = buildWidgetSnapshot(f, s, now, look: true).cast<Map>();
      final but = e.singleWhere((e) => e['name'] == 'All but food');
      expect(but.containsKey('planet'), isFalse);
      expect(but['fill'], kAllBudgetColor.toARGB32());
    });

    test('an account no payments use weighs less than nothing', () async {
      final left = await f.addAccount(
        name: 'Heron Bank',
        type: AccountType.bank,
      );
      // A number an alert made, not one typed in, which would only wait.
      await f.addAccountKey(left, 'HERON:0000', byHand: false);
      await f.setManualBalance(left, 900);
      expect(f.isOrphanedAccount(f.accountById(left)!), isTrue);
      final shown = (home(look: true)['accounts'] as List)
          .cast<Map<String, dynamic>>()
          .singleWhere((r) => r['id'] == left);
      expect((shown['weight'] as num) < 0, isTrue);
      expect(shown['fill'], 'plain');
    });

    test('a tall list goes on after the rows Classic has', () async {
      final h = home(look: true);
      final recent = [
        ...(h['recent'] as List).cast<Map<String, dynamic>>(),
        ...((h['look'] as Map)['recent'] as List).cast<Map<String, dynamic>>(),
      ];
      expect(h['recent'], hasLength(kRecentWidgetRows));
      expect(recent, hasLength(kLookWidgetRows));
      // The newest twelve, none twice and none left out, dressed alike.
      expect(recent.map((r) => (r['label'], r['day'])).toList(), [
        for (final t in f.transactions.take(kLookWidgetRows))
          (t.category.label, epochDay(t.date)),
      ]);
      for (final r in recent) {
        expect(r.keys, containsAll(['fill', 'cat', 'planet']));
      }

      // Seven bills: five for Classic, two more for a tall widget. A new
      // reminder starts on the day it is made, so these are dated from today.
      final today = DateTime.now();
      for (var i = 0; i < 7; i++) {
        await f.addReminder(
          name: 'Bill $i',
          dayOfMonth: DateTime(today.year, today.month, today.day + 1 + i).day,
          expectedAmount: 100.0 + i,
          categoryId: 'bills',
        );
      }
      final bills = buildHomeWidgetSnapshot(f, s, today, const [], look: true);
      final due = [
        ...(bills['upcoming'] as List).cast<Map<String, dynamic>>(),
        ...((bills['look'] as Map)['upcoming'] as List)
            .cast<Map<String, dynamic>>(),
      ].map((r) => r['label']).where((l) => '$l'.startsWith('Bill'));
      expect(bills['upcoming'], hasLength(kUpcomingWidgetRows));
      expect(due.toList(), [for (var i = 0; i < 7; i++) 'Bill $i']);
    });

    test('hidden income is masked in every block', () async {
      expect(jsonEncode(home(look: true)), contains('5,000'));
      await s.setHideIncome(true);
      expect(jsonEncode(home(look: true)), isNot(contains('5,000')));
    });
  });

  group('changing the look', () {
    const channel = MethodChannel('expense_tracker/sms');
    late List<(String, String?)> pings;

    setUp(() {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      pings = [];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            // What Kotlin would read at this moment.
            final prefs = await SharedPreferences.getInstance();
            pings.add((call.method, prefs.getString(kWidgetLookKey)));
            return null;
          });
    });
    tearDown(() {
      debugDefaultTargetPlatformOverride = null;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    test('redraws every widget once, with the look stored first', () async {
      final home = HomeWidgetsService(headless: true);
      final budget = BudgetWidgetService(headless: true);
      Future<List<(String, String?)>> sync() async {
        pings = [];
        await budget.sync(f, s);
        await home.sync(f, s);
        return pings;
      }

      String skin(String? stored) =>
          (jsonDecode(stored!) as Map<String, dynamic>)['skin'] as String;

      var got = await sync();
      expect(got.map((p) => p.$1), [
        'updateBudgetWidgets',
        'updateHomeWidgets',
      ]);
      expect(got.map((p) => skin(p.$2)), ['classic', 'classic']);
      expect(await sync(), isEmpty, reason: 'nothing changed');

      await s.setLook(AppLook.map);
      got = await sync();
      expect(got.map((p) => p.$1), [
        'updateBudgetWidgets',
        'updateHomeWidgets',
      ]);
      expect(got.map((p) => skin(p.$2)), ['map', 'map']);
      expect(await sync(), isEmpty);

      // Another look, or another choice of widgets: every one is drawn again.
      Future<void> becomes(String want, Future<void> Function() change) async {
        await change();
        final got = await sync();
        expect(got.map((p) => p.$1), [
          'updateBudgetWidgets',
          'updateHomeWidgets',
        ], reason: want);
        expect(got.map((p) => skin(p.$2)), [want, want]);
        expect(await sync(), isEmpty, reason: 'nothing changed');
      }

      await becomes('space', () => s.setLook(AppLook.space));
      await becomes('map', () => s.setWidgetChoice(WidgetChoice.map));
      await becomes('space', () => s.setWidgetChoice(WidgetChoice.space));
      // The same widgets with the app on the map: nothing to draw.
      await s.setLook(AppLook.map);
      expect(await sync(), isEmpty);
      await becomes('map', () => s.setWidgetChoice(WidgetChoice.app));
      // The planets over the map change the app, not the widgets.
      s.setPlanetsOpen(true);
      expect(await sync(), isEmpty);

      await s.setLook(AppLook.classic);
      got = await sync();
      expect(got.map((p) => skin(p.$2)), ['classic', 'classic']);
      await s.setWidgetChoice(WidgetChoice.space);
      expect(await sync(), isEmpty, reason: 'Classic has its own');
    });
  });

  testWidgets('Appearance has the Widgets choice, and Classic says why not', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 7000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    Future<void> settle() async {
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    for (final look in AppLook.values) {
      for (final text in [1.0, 2.0]) {
        tester.platformDispatcher.textScaleFactorTestValue = text;
        await s.setLook(look);
        await s.setWidgetChoice(WidgetChoice.app);
        await tester.pumpWidget(
          MultiProvider(
            providers: [
              ChangeNotifierProvider.value(value: f),
              ChangeNotifierProvider.value(value: s),
              Provider<DriveBackupService>(create: (_) => DriveBackupService()),
            ],
            child: MaterialApp(
              theme: appThemeFor(s.theme, Brightness.dark),
              home: const SettingsScreen(),
            ),
          ),
        );
        await settle();
        await tester.tap(find.text('Appearance'));
        await settle();
        expect(find.text('Widgets'), findsOneWidget);
        if (look == AppLook.classic) {
          expect(
            find.textContaining('Home screen widgets are Classic too.'),
            findsOneWidget,
          );
          expect(find.text('Same as the app'), findsNothing);
        } else {
          for (final c in [
            WidgetChoice.space,
            WidgetChoice.map,
            WidgetChoice.app,
          ]) {
            await tester.tap(find.text(c.label));
            await settle();
            expect(s.widgetChoice, c);
          }
          expect(find.textContaining('follow the look above'), findsOneWidget);
        }
        expect(tester.takeException(), isNull, reason: '$look $text');
        await tester.pumpWidget(const SizedBox());
      }
    }
  });

  test('blocks share their room on the phone as Kotlin shares it', () {
    // LookMap.shareOut is this function in Kotlin; both read these cases.
    final cases =
        (jsonDecode(File('test/fixtures/share_out.json').readAsStringSync())
                as List)
            .cast<Map<String, dynamic>>();
    expect(cases, isNotEmpty);
    List<double> of(Object? l) => [
      for (final v in l! as List) (v as num).toDouble(),
    ];
    for (final c in cases) {
      final got = shareOut(
        (c['room'] as num).toDouble(),
        of(c['money']),
        of(c['least']),
      );
      final want = of(c['out']);
      expect(got, hasLength(want.length));
      for (var i = 0; i < want.length; i++) {
        expect(got[i], closeTo(want[i], 0.01), reason: '$c');
      }
      expect(
        got.reduce((a, b) => a + b),
        closeTo(math.max((c['room'] as num).toDouble(), 0), 0.01),
      );
    }
  });
}
