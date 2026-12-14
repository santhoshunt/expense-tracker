import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart'
    show Brightness, DateTimeRange, ThemeMode;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:expense_tracker/models/account.dart';
import 'package:expense_tracker/models/spend_budget.dart';
import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/providers/settings_provider.dart';
import 'package:expense_tracker/services/budget_widget_service.dart';
import 'package:expense_tracker/services/card_rewards.dart';
import 'package:expense_tracker/services/home_widgets_service.dart';

/// v2.4.4: what the home screen widgets need to stop showing last month's
/// or last cycle's spend (card rows' cycle end, monthly budgets' month
/// key), and the widget theme a headless sync keeps under the System
/// theme. Names and amounts are made up.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    setCustomCategories(const []);
    setBuiltinOverrides(const {});
  });

  final now = DateTime(2026, 7, 18, 14, 30);

  Future<(FinanceProvider, SettingsProvider)> loaded() async {
    final f = FinanceProvider();
    await f.load();
    final s = SettingsProvider();
    await s.load();
    return (f, s);
  }

  group('Accounts rows', () {
    test(
      'a credit card carries its cycle end; other accounts do not',
      () async {
        final (f, s) = await loaded();
        final bank = await f.addAccount(
          name: 'Test bank',
          type: AccountType.bank,
        );
        final cycled = await f.addAccount(
          name: 'Test card one',
          type: AccountType.creditCard,
          creditLimit: 50000,
        );
        final plain = await f.addAccount(
          name: 'Test card two',
          type: AccountType.creditCard,
        );
        final debit = await f.addAccount(
          name: 'Test debit',
          type: AccountType.debitCard,
        );
        await f.setCardCycle(cycled, statementDay: 10);
        final snap =
            jsonDecode(
                  jsonEncode(
                    buildHomeWidgetSnapshot(
                      f,
                      s,
                      now,
                      const [],
                      patterns: const [],
                    ),
                  ),
                )
                as Map<String, dynamic>;
        final rows = {
          for (final r in snap['accounts'] as List)
            (r as Map<String, dynamic>)['id']: r,
        };
        // Statement on the 10th: the cycle ends 10 August. No statement day:
        // the calendar month, ending 31 July.
        expect(rows[cycled]!['cycleEnd'], epochDay(DateTime(2026, 8, 10)));
        expect(rows[plain]!['cycleEnd'], epochDay(DateTime(2026, 7, 31)));
        final card = f.accounts.firstWhere((a) => a.id == cycled);
        expect(rows[cycled]!['cycleEnd'], epochDay(cardCycleOf(card, now).end));
        // A bank and a debit card go by the snapshot's month key.
        expect(rows[bank], isNot(contains('cycleEnd')));
        expect(rows[debit], isNot(contains('cycleEnd')));
        expect(snap['monthKey'], 2026 * 12 + 7);
      },
    );
  });

  group('Budget entries', () {
    test('monthly entries carry the month key; trips never do', () async {
      final (f, s) = await loaded();
      await s.setMonthlyBudget(40000);
      await f.addBudget(
        name: 'Eating out',
        limit: 3000,
        mode: BudgetMode.include,
        categoryIds: const {'food'},
      );
      // Spans the month end: still one total for its dates.
      await f.addBudget(
        name: 'Hill trip',
        limit: 15000,
        mode: BudgetMode.include,
        categoryIds: const {'food'},
        range: DateTimeRange(
          start: DateTime(2026, 7, 28),
          end: DateTime(2026, 8, 3),
        ),
      );
      final snap =
          jsonDecode(jsonEncode(buildWidgetSnapshot(f, s, now))) as List;
      final byName = {
        for (final e in snap) (e as Map<String, dynamic>)['name'] as String: e,
      };
      expect(byName.keys, ['Monthly budget', 'Eating out', 'Hill trip']);
      expect(byName['Monthly budget']!['monthKey'], 2026 * 12 + 7);
      expect(byName['Eating out']!['monthKey'], 2026 * 12 + 7);
      expect(byName['Hill trip'], isNot(contains('monthKey')));
    });

    test('the key rises across a year end', () async {
      final (f, s) = await loaded();
      await s.setMonthlyBudget(40000);
      int key(DateTime at) =>
          (buildWidgetSnapshot(f, s, at).single)['monthKey'] as int;
      final december = key(DateTime(2026, 12, 31, 23, 59));
      final january = key(DateTime(2027, 1, 1, 0, 1));
      expect(december, 24324);
      expect(january, 24325);
    });
  });

  group('Widget theme under a headless sync', () {
    late FinanceProvider f;
    late SettingsProvider s;
    final dispatcher = TestWidgetsFlutterBinding.instance.platformDispatcher;

    setUp(() async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      (f, s) = await loaded();
      await s.setMonthlyBudget(40000);
      // A row whose glyph colour the widget bakes in for its theme.
      await f.addTransaction(
        type: TxType.expense,
        categoryId: 'food',
        amount: 250,
        note: '',
        date: DateTime.now(),
      );
    });

    tearDown(() {
      debugDefaultTargetPlatformOverride = null;
      dispatcher.clearPlatformBrightnessTestValue();
    });

    Future<Map<String, dynamic>> storedTheme() async {
      final prefs = await SharedPreferences.getInstance();
      return jsonDecode(prefs.getString('budget_widget_theme_v1')!)
          as Map<String, dynamic>;
    }

    Future<int> storedGlyph() async {
      final prefs = await SharedPreferences.getInstance();
      final data =
          jsonDecode(prefs.getString('home_widget_data_v1')!)
              as Map<String, dynamic>;
      return ((data['recent'] as List).first as Map<String, dynamic>)['color']
          as int;
    }

    int glyph({required bool light}) =>
        ((buildHomeWidgetSnapshot(
                          f,
                          s,
                          DateTime.now(),
                          const [],
                          patterns: const [],
                          light: light,
                        )['recent']
                        as List)
                    .first
                as Map<String, dynamic>)['color']
            as int;

    /// One sync from the app's engine with the phone at [phone].
    Future<void> appSync(Brightness phone) async {
      dispatcher.platformBrightnessTestValue = phone;
      await BudgetWidgetService().sync(f, s);
      await HomeWidgetsService().sync(f, s);
      dispatcher.clearPlatformBrightnessTestValue();
    }

    /// One sync from the background import's engine, in its order. The
    /// engine has no view: Flutter reports light.
    Future<void> headlessSync() async {
      dispatcher.platformBrightnessTestValue = Brightness.light;
      await BudgetWidgetService(headless: true).sync(f, s);
      await HomeWidgetsService(headless: true).sync(f, s);
      dispatcher.clearPlatformBrightnessTestValue();
    }

    test('the dark and light glyph colours differ for the test row', () {
      // Otherwise the colour checks below would prove nothing.
      expect(glyph(light: false), isNot(glyph(light: true)));
    });

    test(
      'System: keeps the dark theme and glyphs the app last wrote',
      () async {
        await s.setMode(ThemeMode.system);
        await appSync(Brightness.dark);
        expect(await storedTheme(), buildWidgetTheme(s, Brightness.dark));
        expect(await storedGlyph(), glyph(light: false));

        await headlessSync();
        expect(await storedTheme(), buildWidgetTheme(s, Brightness.dark));
        expect(await storedGlyph(), glyph(light: false));
      },
    );

    test('System: keeps a light theme the app last wrote', () async {
      await s.setMode(ThemeMode.system);
      await appSync(Brightness.light);
      await headlessSync();
      expect(await storedTheme(), buildWidgetTheme(s, Brightness.light));
      expect(await storedGlyph(), glyph(light: true));
    });

    test(
      'System with nothing stored: the platform brightness, as before',
      () async {
        await s.setMode(ThemeMode.system);
        await headlessSync();
        expect(await storedTheme(), buildWidgetTheme(s, Brightness.light));
        expect(await storedGlyph(), glyph(light: true));
      },
    );

    test('Dark and Light settings ignore what is stored', () async {
      await s.setMode(ThemeMode.system);
      await appSync(Brightness.light);
      await s.setMode(ThemeMode.dark);
      await headlessSync();
      expect(await storedTheme(), buildWidgetTheme(s, Brightness.light));
      expect((await storedTheme())['surface'], isNot(0xFFFFFFFF));
      expect(await storedGlyph(), glyph(light: false));

      await s.setMode(ThemeMode.system);
      await appSync(Brightness.dark);
      await s.setMode(ThemeMode.light);
      await headlessSync();
      expect(await storedTheme(), buildWidgetTheme(s, Brightness.dark));
      expect((await storedTheme())['surface'], 0xFFFFFFFF);
      expect(await storedGlyph(), glyph(light: true));
    });

    test("the app's engine writes the phone's brightness", () async {
      await s.setMode(ThemeMode.system);
      await appSync(Brightness.dark);
      await appSync(Brightness.light);
      expect(await storedTheme(), buildWidgetTheme(s, Brightness.light));
      expect(await storedGlyph(), glyph(light: true));
      await appSync(Brightness.dark);
      expect(await storedTheme(), buildWidgetTheme(s, Brightness.dark));
      expect(await storedGlyph(), glyph(light: false));
    });
  });
}
