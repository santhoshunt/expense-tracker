import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:expense_tracker/models/spend_budget.dart';
import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/providers/settings_provider.dart';
import 'package:expense_tracker/services/budget_widget_service.dart';
import 'package:expense_tracker/utils/app_palettes.dart';
import 'package:expense_tracker/utils/app_theme.dart';
import 'package:expense_tracker/utils/contrast.dart';
import 'package:expense_tracker/utils/figma_palette.dart';

/// The Android budget widget renders whatever [buildWidgetSnapshot] writes —
/// these tests pin the snapshot's contents; the native side is display-only.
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

  test(
    'overall cap appears only when set; zero-limit budgets excluded',
    () async {
      final (f, s) = await loaded();
      expect(buildWidgetSnapshot(f, s, now), isEmpty);

      await s.setMonthlyBudget(60000);
      await f.addBudget(
        name: 'Personal',
        limit: 10000,
        mode: BudgetMode.exclude,
        categoryIds: const {},
      );
      await f.addBudget(
        name: 'Disabled',
        limit: 0,
        mode: BudgetMode.exclude,
        categoryIds: const {},
      );

      final snapshot = buildWidgetSnapshot(f, s, now);
      expect(snapshot.map((e) => e['name']), ['Monthly budget', 'Personal']);
      expect(snapshot.first['id'], kOverallBudgetWidgetId);
    },
  );

  test('spent figures match the app math, split share included', () async {
    final (f, s) = await loaded();
    await s.setMonthlyBudget(60000);
    // ₹500 bill, own share ₹125: only the share is spend.
    await f.addTransaction(
      type: TxType.expense,
      categoryId: 'food',
      amount: 500,
      note: '',
      date: DateTime(2026, 7, 5, 21),
      myShare: 125,
    );
    await f.addTransaction(
      type: TxType.expense,
      categoryId: 'transport',
      amount: 300,
      note: '',
      date: DateTime(2026, 7, 6, 9),
    );

    final overall = buildWidgetSnapshot(f, s, now).first;
    expect(overall['spent'], 425);
    expect(overall['limit'], 60000);
    expect(overall['spentLabel'], '₹425');
    expect(overall['limitLabel'], '₹60,000');
    expect(overall['statusLabel'], '₹59,575 left');
    expect(overall['monthLabel'], 'July 2026');
    expect(overall['updatedLabel'], '18 Jul 2026');
  });

  test('over-budget entries say so; paise survive when present', () async {
    final (f, s) = await loaded();
    await s.setMonthlyBudget(100);
    await f.addTransaction(
      type: TxType.expense,
      categoryId: 'food',
      amount: 250.50,
      note: '',
      date: DateTime(2026, 7, 5, 21),
    );
    final overall = buildWidgetSnapshot(f, s, now).first;
    expect(overall['spentLabel'], '₹250.50');
    expect(overall['statusLabel'], 'Over by ₹150.50');
  });

  test('snapshot is valid JSON the native side can parse', () async {
    final (f, s) = await loaded();
    await s.setMonthlyBudget(60000);
    final json = jsonEncode(buildWidgetSnapshot(f, s, now));
    final decoded = jsonDecode(json) as List;
    expect(decoded.single, containsPair('id', kOverallBudgetWidgetId));
    expect(decoded.single, contains('spent'));
    expect(decoded.single, contains('limit'));
  });

  test('the widget theme follows the dark palette and accent', () async {
    final (_, s) = await loaded();
    await s.setPalette(AppPalette.amoled);
    await s.setAccent(FigmaPalette.green);

    final dark = buildWidgetTheme(s, Brightness.dark);
    expect(dark['surface'], AppPalette.amoled.colors.surface.toARGB32());
    expect(dark['text'], AppPalette.amoled.colors.textPrimary.toARGB32());
    // The budget bar is coloured by budget use; the accent is for the
    // Month pace widget's bar.
    expect(dark['accent'], FigmaPalette.green.toARGB32());
    expect(dark['safe'], FigmaPalette.green.toARGB32());
    expect(dark['warn'], FigmaPalette.orange.toARGB32());
    expect(dark['over'], FigmaPalette.pink.toARGB32());

    // System mode on a light phone, and forced light, use the light kit.
    await s.setMode(ThemeMode.system);
    expect(
      buildWidgetTheme(s, Brightness.light)['surface'],
      FigmaPaletteLight.surface.toARGB32(),
    );
    expect(
      buildWidgetTheme(s, Brightness.dark)['surface'],
      AppPalette.amoled.colors.surface.toARGB32(),
    );
    await s.setMode(ThemeMode.light);
    expect(
      buildWidgetTheme(s, Brightness.dark)['text'],
      FigmaPaletteLight.textPrimary.toARGB32(),
    );
  });

  test('the widget card matches the app card: fill, hairline and the '
      'label on the accent', () async {
    final (_, s) = await loaded();
    // Mint is a light accent: the app writes dark ink on it.
    for (final accent in [s.accent, FigmaPalette.green]) {
      for (final palette in [
        AppPalette.standard,
        AppPalette.midnight,
        AppPalette.amoled,
      ]) {
        // A palette brings its own accent; the swatch is picked after.
        await s.setPalette(palette);
        await s.setAccent(accent);
        for (final mode in [ThemeMode.dark, ThemeMode.light]) {
          await s.setMode(mode);
          final brightness = mode == ThemeMode.light
              ? Brightness.light
              : Brightness.dark;
          final app = buildAppTheme(
            brightness: brightness,
            accent: accent,
            palette: palette,
          );
          final colors = app.extension<AppColors>()!;
          final w = buildWidgetTheme(s, brightness);
          final why = '$palette $mode $accent';
          expect(w['cardFill'], colors.cardFill!.toARGB32(), reason: why);
          expect(w['border'], colors.cardOutline?.toARGB32(), reason: why);
          expect(
            w['onAccent'],
            app.colorScheme.onPrimary.toARGB32(),
            reason: why,
          );
          expect(w['bg'], app.scaffoldBackgroundColor.toARGB32(), reason: why);
          // The Spending heatmap widget shades its tiles between these.
          expect(
            w['heatCell'],
            app.colorScheme.surfaceContainerHigh.toARGB32(),
            reason: why,
          );
          expect(w['heatHot'], app.colorScheme.error.toARGB32(), reason: why);
        }
      }
    }
  });

  testWidgets('accent text on the widgets matches the app\'s '
      'accentTextColor', (tester) async {
    final s = SettingsProvider();
    await tester.runAsync(s.load);
    for (final accent in [FigmaPalette.blue, FigmaPalette.green]) {
      await tester.runAsync(() => s.setAccent(accent));
      for (final mode in [ThemeMode.dark, ThemeMode.light]) {
        await tester.runAsync(() => s.setMode(mode));
        final brightness = mode == ThemeMode.light
            ? Brightness.light
            : Brightness.dark;
        late Color expected;
        await tester.pumpWidget(
          Theme(
            data: buildAppTheme(brightness: brightness, accent: accent),
            child: Builder(
              builder: (context) {
                expected = accentTextColor(context);
                return const SizedBox();
              },
            ),
          ),
        );
        expect(
          buildWidgetTheme(s, brightness)['accentText'],
          expected.toARGB32(),
          reason: '$mode $accent',
        );
      }
    }
  });

  test(
    'entries carry the left or over line, the month and the ring icon',
    () async {
      final (f, s) = await loaded();
      await s.setMonthlyBudget(1000);
      await f.addBudget(
        name: 'Eating out',
        limit: 200,
        mode: BudgetMode.include,
        categoryIds: const {'food'},
      );
      await f.addBudget(
        name: 'Everything else',
        limit: 5000,
        mode: BudgetMode.exclude,
        categoryIds: const {'food'},
      );
      await f.addTransaction(
        type: TxType.expense,
        categoryId: 'food',
        amount: 250,
        note: '',
        date: DateTime(2026, 7, 5, 21),
      );
      final snap = buildWidgetSnapshot(f, s, now);
      expect(
        [for (final e in snap) e['leftLabel']],
        ['₹750 left', '₹50 over', '₹5,000 left'],
      );
      expect([for (final e in snap) e['over']], [false, true, false]);
      expect(
        [for (final e in snap) e['icon']],
        [kWalletWidgetIcon, 'food', kWalletWidgetIcon],
      );
      expect(snap.first['monthName'], 'July');
      expect(snap.first['updatedShort'], '18 Jul');
    },
  );
}
