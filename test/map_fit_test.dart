import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:expense_tracker/look/look_theme.dart';
import 'package:expense_tracker/look/map_month.dart';
import 'package:expense_tracker/models/account.dart';
import 'package:expense_tracker/models/reminder.dart';
import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/providers/settings_provider.dart';
import 'package:expense_tracker/utils/app_palettes.dart';
import 'package:expense_tracker/utils/format.dart';

/// What fits on the map at phone widths, laid out in the phone's own font:
/// the test font's letters are twice as wide.
Future<void> _loadRoboto() async {
  // Beside the engine that runs the test: artifacts/material_fonts.
  final artifacts = File(Platform.resolvedExecutable).parent.parent.parent;
  final loader = FontLoader('Roboto');
  for (final f in Directory('${artifacts.path}/material_fonts').listSync()) {
    final name = f.uri.pathSegments.last.toLowerCase();
    if (f is File &&
        const {
          'roboto-regular.ttf',
          'roboto-medium.ttf',
          'roboto-bold.ttf',
        }.contains(name)) {
      loader.addFont(Future.value(ByteData.sublistView(f.readAsBytesSync())));
    }
  }
  await loader.load();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(_loadRoboto);

  final today = DateTime(2026, 12, 20, 10);
  setUp(() {
    setCustomCategories(const []);
    setBuiltinOverrides(const {});
    FinanceProvider.figuresClock = () => today;
  });
  tearDown(() => FinanceProvider.figuresClock = DateTime.now);

  Future<void> pump(
    WidgetTester tester, {
    required double width,
    double text = 1,
    double budget = 0,
    DateTime? shown,
    Map<String, Object> prefs = const {},
    Future<void> Function(FinanceProvider)? seed,
    ThemeData? theme,
  }) async {
    tester.view.physicalSize = Size(width, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = text;
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    SharedPreferences.setMockInitialValues({
      'monthly_budget_v1': budget,
      ...prefs,
    });
    final finance = FinanceProvider();
    await finance.load();
    final settings = SettingsProvider();
    await settings.load();
    await seed?.call(finance);
    await tester.pumpWidget(const SizedBox());
    final player = MonthPlayer();
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: finance),
          ChangeNotifierProvider.value(value: settings),
        ],
        child: MaterialApp(
          theme: theme,
          home: Scaffold(
            appBar: AppBar(
              titleSpacing: 4,
              title: MapTitle(
                month: shown ?? DateTime(2026, 12),
                onMonth: (_) {},
                onOpenDetails: () {},
              ),
              // Settings and the overflow menu, as on Home.
              actions: const [SizedBox(width: 48), SizedBox(width: 48)],
              // On Home the player takes the title's place; here both stand.
              bottom: PreferredSize(
                preferredSize: const Size.fromHeight(56),
                child: MonthPlayerBar(
                  player: player,
                  month: shown ?? DateTime(2026, 12),
                  onClose: () {},
                ),
              ),
            ),
            body: MapMonth(
              player: player,
              month: shown ?? DateTime(2026, 12),
              onOpenDetails: ({section}) {},
              onViewCategory: (_, _) {},
            ),
          ),
        ),
      ),
    );
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> spend(
    FinanceProvider p,
    Map<String, double> by, {
    DateTime? on,
  }) async {
    for (final e in by.entries) {
      await p.addTransaction(
        type: TxType.expense,
        categoryId: e.key,
        amount: e.value,
        note: 'Test shop',
        date: on ?? DateTime(2026, 12, 2, 10),
      );
    }
  }

  /// Texts that end in dots.
  List<String> cut(WidgetTester tester) => [
    for (final p in tester.renderObjectList<RenderParagraph>(
      find.byType(RichText),
    ))
      if (p.didExceedMaxLines) p.text.toPlainText(),
  ];

  for (final width in [320.0, 360.0, 390.0]) {
    testWidgets('at $width every block fits its name and amount', (
      tester,
    ) async {
      for (final amounts in [
        [9000.0, 8000.0, 5000.0, 4000.0, 3000.0, 300.0],
        [9000.0, 8000.0, 5000.0, 4000.0, 3000.0, 2900.0],
        [9000.0, 8000.0, 5000.0, 4000.0, 300.0],
        [9000.0, 100.0, 5000.0, 90.0, 80.0],
        [90.0, 80.0, 50.0, 40.0, 30.0, 3.0],
        [9000.0, 8000.0, 5000.0, 4000.0, 3000.0, 300.0, 200.0],
        [9000.0, 300.0, 280.0, 260.0, 240.0, 220.0, 200.0, 10.0],
      ]) {
        for (final budget in [0.0, 20000.0, 1000000.0]) {
          final ids = [
            'shopping',
            'food',
            'bills',
            'education',
            'entertainment',
            'transport',
            'health',
            'other_expense',
          ];
          await pump(
            tester,
            width: width,
            budget: budget,
            seed: (p) =>
                spend(p, Map.fromIterables(ids.take(amounts.length), amounts)),
          );
          for (final (i, amount) in amounts.indexed) {
            final label = categoryById(ids[i]).label;
            final why = '$label in $amounts, budget $budget';
            final block = find.bySemanticsLabel(
              '$label, ${fmtMoneyWhole(amount)}',
            );
            expect(
              tester.getSize(block).height,
              greaterThanOrEqualTo(48),
              reason: why,
            );
            for (final words in [label, fmtMoneyWhole(amount)]) {
              expect(
                find.descendant(of: block, matching: find.text(words)),
                findsOneWidget,
                reason: why,
              );
            }
          }
          expect(cut(tester), isEmpty, reason: '$amounts, budget $budget');
          expect(tester.takeException(), isNull);
        }
      }
    });

    testWidgets('at $width the month reads beside a large balance', (
      tester,
    ) async {
      for (final month in [
        DateTime(2026, 12),
        DateTime(2026, 9),
        DateTime(2025, 9),
      ]) {
        await pump(
          tester,
          width: width,
          shown: month,
          seed: (p) async {
            final bank = await p.addAccount(
              name: 'Test bank',
              type: AccountType.bank,
            );
            await p.setManualBalance(bank, 1234567);
          },
        );
        double shownAt(Finder text, double size) =>
            size *
            tester.getRect(text).height /
            tester
                .renderObject<RenderBox>(
                  find.descendant(of: text, matching: find.byType(RichText)),
                )
                .size
                .height;
        // Its name, or the start of it where that would be too small.
        final name = find.textContaining(shortMonthFormat.format(month));
        expect(
          shownAt(name.first, 22),
          greaterThanOrEqualTo(14),
          reason: '$month',
        );
        // In full, or short beside an earlier year's month at 320.
        final balance = width == 320 && month.year == 2025
            ? find.text(fmtMoneyCompact(1234567))
            : find.text('₹12,34,567');
        expect(shownAt(balance, 18), greaterThanOrEqualTo(12));
        for (final tip in [
          'Previous month',
          if (month.month != 12) 'Next month',
        ]) {
          final arrow = tester.getSize(
            find.ancestor(
              of: find.byTooltip(tip),
              matching: find.byType(IconButton),
            ),
          );
          expect(arrow.width, greaterThanOrEqualTo(48));
          expect(arrow.height, greaterThanOrEqualTo(48));
        }
        expect(tester.takeException(), isNull);
      }
    });
  }

  testWidgets('in the look\'s own theme the month is named in full beside a '
      'usual balance', (tester) async {
    for (final (width, month, name) in [
      (390.0, DateTime(2026, 12), 'December'),
      (390.0, DateTime(2026, 9), 'September'),
      (360.0, DateTime(2026, 12), 'December'),
    ]) {
      await pump(
        tester,
        width: width,
        shown: month,
        theme: appThemeFor((
          mode: ThemeMode.light,
          accent: AppPalette.standard.colors.accent,
          palette: AppPalette.standard,
          look: AppLook.map,
        ), Brightness.light),
        seed: (p) async {
          final bank = await p.addAccount(
            name: 'Test bank',
            type: AccountType.bank,
          );
          await p.setManualBalance(bank, 72450);
        },
      );
      expect(find.text(name), findsOneWidget, reason: '$width');
      expect(find.text('₹72,450'), findsOneWidget);
    }
  });

  testWidgets('a block the short row has no room to name joins the rest', (
    tester,
  ) async {
    const by = {
      'shopping': 9000.0,
      'food': 8000.0,
      'bills': 7000.0,
      'transport': 6000.0,
      'health': 5000.0,
      'education': 2000.0,
      'entertainment': 1700.0,
      'fees': 1100.0,
      'other_expense': 850.0,
    };
    for (final width in [320.0, 412.0]) {
      await pump(tester, width: width, seed: (p) => spend(p, by));
      expect(cut(tester), isEmpty);
      expect(
        find.textContaining('smaller'),
        width == 320 ? findsOneWidget : findsNothing,
      );
    }
  });

  testWidgets('at 320 and twice the text no sentence ends in dots', (
    tester,
  ) async {
    // Stored, not added: a reminder made today owes nothing in a past month.
    final overdue = {
      'reminders_v1': jsonEncode([
        const Reminder(
          id: 'r1',
          name: 'Test society maintenance',
          dayOfMonth: 18,
          expectedAmount: 2500,
          categoryId: 'bills',
          createdOn: '2026-08-01',
          lastPaidMonth: '2026-11',
        ).toJson(),
      ]),
    };
    for (final text in [1.0, 1.3, 2.0]) {
      for (final budget in [0.0, 3000.0, 1200000.0]) {
        for (final (spent, due, shown) in [
          (false, false, null),
          (true, false, null),
          (true, true, null),
          (true, false, DateTime(2026, 9)),
        ]) {
          await pump(
            tester,
            width: 320,
            text: text,
            budget: budget,
            prefs: due ? overdue : const {},
            seed: spent ? (p) => spend(p, {'food': 400}) : null,
            shown: shown,
          );
          expect(
            find.textContaining('Overdue: Test society'),
            due ? findsOneWidget : findsNothing,
          );
          expect(cut(tester), isEmpty, reason: 'text $text, budget $budget');
          expect(tester.takeException(), isNull);
        }
      }
    }
  });

  testWidgets('play, the smaller ones and the arrows take a full tap', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await pump(
      tester,
      width: 360,
      shown: DateTime(2026, 11),
      seed: (p) async {
        for (var i = 0; i < 12; i++) {
          final id = await p.addCategory(
            label: 'Sort $i',
            type: TxType.expense,
            icon: Icons.star,
            color: Colors.indigo,
          );
          await spend(p, {id: 1200.0 - i * 90}, on: DateTime(2026, 11, 4));
        }
        await spend(p, {'food': 10});
      },
    );
    expect(find.text('3 smaller'), findsOneWidget);
    expect(find.byTooltip('Next month'), findsOneWidget);
    await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
    final play = tester.getSize(
      find.descendant(
        of: find.byTooltip('Play the month'),
        matching: find.byType(InkWell),
      ),
    );
    expect(play.width, greaterThanOrEqualTo(48));
    expect(play.height, greaterThanOrEqualTo(48));
    handle.dispose();
  });
}
