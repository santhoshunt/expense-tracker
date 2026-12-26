import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:expense_tracker/look/compare_page.dart';
import 'package:expense_tracker/look/look_charts.dart' show DayByDayPainter;
import 'package:expense_tracker/look/look_colors.dart';
import 'package:expense_tracker/look/look_parts.dart';
import 'package:expense_tracker/look/look_theme.dart';
import 'package:expense_tracker/look/month_page.dart';
import 'package:expense_tracker/look/planets_month.dart' show worldOf;
import 'package:expense_tracker/look/see_saw.dart';
import 'package:expense_tracker/look/space_paint.dart';
import 'package:expense_tracker/models/account.dart';
import 'package:expense_tracker/models/spend_budget.dart';
import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/providers/settings_provider.dart';
import 'package:expense_tracker/screens/app_nav.dart';
import 'package:expense_tracker/screens/cockpit_tabs.dart' show openLookBudget;
import 'package:expense_tracker/screens/home_screen.dart';
import 'package:expense_tracker/services/drive_backup_service.dart';
import 'package:expense_tracker/widgets/balance_breakdown.dart';
import 'package:expense_tracker/widgets/lock_gate.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// v2.15.0: what space draws says the same as the figures beside it, and
/// stays steady while the month plays.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final today = DateTime(2026, 12, 28, 10);
  DateTime on(int day, [int back = 0]) => DateTime(2026, 12 - back, day, 9);

  late FinanceProvider finance;
  late SettingsProvider settings;

  setUp(() {
    appLocked.value = false;
    FinanceProvider.figuresClock = () => today;
  });
  tearDown(() {
    appLocked.value = true;
    FinanceProvider.figuresClock = DateTime.now;
  });

  Future<void> settle(WidgetTester tester, [int tenths = 16]) async {
    for (var i = 0; i < tenths; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> spend(String category, double amount, DateTime date) =>
      finance.addTransaction(
        type: TxType.expense,
        categoryId: category,
        amount: amount,
        note: '',
        payee: 'Test Shop',
        date: date,
      );

  Future<void> start(
    WidgetTester tester, {
    AppLook look = AppLook.space,
    Size size = const Size(390, 844),
    double budget = 60000,
    List<Tx> waiting = const [],
    required Future<void> Function() seed,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({
      'look_v1': look.name,
      'theme_mode_v1': 'dark',
      'monthly_budget_v1': budget,
      'transactions_v1': jsonEncode([for (final t in waiting) t.toJson()]),
    });
    finance = FinanceProvider();
    settings = SettingsProvider();
    await tester.runAsync(() async {
      await finance.load();
      await settings.load();
      await seed();
    });
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: finance),
          ChangeNotifierProvider.value(value: settings),
          Provider<DriveBackupService>(create: (_) => DriveBackupService()),
        ],
        child: MaterialApp(
          theme: appThemeFor(settings.theme, Brightness.light),
          darkTheme: appThemeFor(settings.theme, Brightness.dark),
          themeMode: settings.mode,
          home: const HomeScreen(),
        ),
      ),
    );
    await settle(tester);
  }

  Future<void> stop(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 9));
  }

  BuildContext home(WidgetTester tester) =>
      tester.element(find.byType(HomeScreen, skipOffstage: false));

  /// The painters of [T] on screen.
  List<T> painters<T extends CustomPainter>(WidgetTester tester) => [
    for (final w in tester.widgetList<CustomPaint>(find.byType(CustomPaint)))
      if (w.painter case final T p) p,
  ];

  Widget dressed(Widget child, [LookColors look = LookColors.space]) =>
      MaterialApp(
        theme: ThemeData(extensions: [look]),
        home: Material(child: child),
      );

  Future<List<int>> pixels(
    WidgetTester tester,
    Size size,
    void Function(Canvas canvas) draw,
  ) async => (await tester.runAsync(() async {
    final recorder = ui.PictureRecorder();
    draw(Canvas(recorder));
    final image = await recorder.endRecording().toImage(
      size.width.ceil(),
      size.height.ceil(),
    );
    return (await image.toByteData())!.buffer.asUint8List().toList();
  }))!;

  group('the month map', () {
    const categories = [
      'shopping',
      'food',
      'bills',
      'transport',
      'health',
      'education',
      'entertainment',
      'fees',
      'other_expense',
    ];

    for (final (seed, size, budget) in const [
      (1, Size(390, 844), 60000.0),
      (8, Size(360, 760), 0.0),
      (15, Size(412, 915), 60000.0),
      (22, Size(390, 844), 0.0),
    ]) {
      testWidgets('a planet keeps its place, frame by frame, while month $seed '
          'plays and after an edit', (tester) async {
        final random = math.Random(seed);
        await start(
          tester,
          size: size,
          budget: budget,
          seed: () async {
            for (final (i, c) in categories.indexed) {
              for (var k = random.nextInt(6); k >= 0; k--) {
                final more = math.pow(random.nextDouble(), 3) * 9000;
                await spend(
                  c,
                  (40 + more / (1 + i * 0.3)).roundToDouble(),
                  on(1 + random.nextInt(27)),
                );
              }
            }
          },
        );
        Map<String, (PlanetSpot, double)> now() => {
          for (final p in painters<SpaceBlockPainter>(tester)) p.id: p.planet!,
        };
        double shown((PlanetSpot, double) p) => SpaceBlockPainter.shown(p.$2);
        // Another spot only for a planet nobody sees, and never a leap.
        Future<void> watch(int frames, {int? growsFrom}) async {
          var before = now();
          for (var i = 0; i < frames; i++) {
            await tester.pump(const Duration(milliseconds: 16));
            final after = now();
            for (final MapEntry(key: id, value: a) in after.entries) {
              final b = before[id];
              if (b == null) continue;
              final where = '$id, frame $i: $b to $a';
              if (a.$1 != b.$1) expect(shown(b), 0, reason: where);
              expect((a.$2 - b.$2).abs(), lessThan(6), reason: where);
              if (growsFrom != null && i >= growsFrom) {
                expect(a.$2, greaterThan(b.$2 - 0.01), reason: where);
              }
            }
            before = after;
          }
        }

        final rest = now();
        expect(rest.values.where((p) => shown(p) == 1), isNotEmpty);
        await tester.tap(find.byTooltip('More').first);
        await settle(tester, 6);
        await tester.tap(find.text('Play the month').last);
        await tester.pump();
        // Down to the first day at once, then each only grows.
        await watch(400, growsFrom: 13);
        expect(now(), rest);

        for (var i = 0; i < 4; i++) {
          await tester.runAsync(
            () => spend(
              categories[random.nextInt(9)],
              800.0 + random.nextInt(9000),
              on(5),
            ),
          );
          await watch(60);
        }
        expect(tester.takeException(), isNull);
        await stop(tester);
      });
    }

    testWidgets('a planet is clear of the words as they are drawn, also of a '
        'name that only just fits one line', (tester) async {
      await start(
        tester,
        size: const Size(560, 915),
        budget: 0,
        seed: () async {
          await spend('shopping', 3000, on(2));
          await spend('bills', 2990, on(3));
        },
      );
      var one = 0;
      // The test font is wide: a pixel at a time past where it fits.
      for (var width = 560.0; width < 640; width++) {
        tester.view.physicalSize = Size(width, 915);
        await settle(tester, 9);
        for (final e in find.byType(CustomPaint).evaluate()) {
          final painter = (e.widget as CustomPaint).painter;
          if (painter is! SpaceBlockPainter) continue;
          final (spot, r) = painter.planet!;
          final box = e.renderObject! as RenderBox;
          final at = SpaceBlockPainter.centre(spot, r, box.size);
          void look(RenderObject o) {
            if (o is RenderParagraph) {
              final text = o.text.toPlainText();
              final lines = o.getBoxesForSelection(
                TextSelection(baseOffset: 0, extentOffset: text.length),
              );
              if (painter.id == 'bills' && text.startsWith('Bills')) {
                if (lines.map((b) => b.top).toSet().length == 1) one++;
              }
              for (final b in lines) {
                final w = MatrixUtils.transformRect(
                  o.getTransformTo(box),
                  b.toRect(),
                );
                final near = Offset(
                  at.dx.clamp(w.left, w.right),
                  at.dy.clamp(w.top, w.bottom),
                );
                if (SpaceBlockPainter.shown(r) > 0) {
                  expect(
                    (at - near).distance,
                    greaterThan(r - 1),
                    reason: '"$text" in ${box.size}, planet $r at $spot',
                  );
                }
              }
            }
            o.visitChildren(look);
          }

          look(box);
        }
      }
      expect(one, greaterThan(0));
      await stop(tester);
    });

    testWidgets('each category has a planet of its own', (tester) async {
      await start(
        tester,
        seed: () async {
          for (final (i, c) in categories.indexed) {
            await spend(c, 4000.0 - i * 300, on(3));
          }
        },
      );
      final ids = [for (final p in painters<SpaceBlockPainter>(tester)) p.id];
      expect(ids.toSet(), hasLength(ids.length));
      expect(ids, containsAll(['shopping', 'food', 'bills', 'transport']));
      AppNav.instance.openHomeTab(home(tester), kHomeTabTransactions);
      await settle(tester);
      final marks = {for (final p in painters<PlanetPainter>(tester)) p.id};
      expect(marks, containsAll(['shopping', 'food', 'bills', 'transport']));
      await stop(tester);
      // And they look it: the same colour, another world.
      SpacePictures.instance.forget();
      await tester.runAsync(SpacePictures.instance.read);
      final seen = <String>{};
      final some = {for (final c in categories) worldOf(c): c}.values;
      expect(some.length, greaterThan(6));
      for (final id in some) {
        final drawn = await pixels(
          tester,
          const Size(60, 60),
          (c) => drawPlanet(
            c,
            const Offset(30, 30),
            24,
            id: id,
            color: const Color(0xFFA7A5FF),
          ),
        );
        expect(seen.add('$drawn'), isTrue, reason: id);
      }
    });

    testWidgets('what is left is blue, and dark once the budget is passed', (
      tester,
    ) async {
      for (final (budget, over) in [(60000.0, false), (2000.0, true)]) {
        await start(
          tester,
          budget: budget,
          seed: () => spend('food', 5000, on(3)),
        );
        expect(painters<SpaceYoursPainter>(tester).single.bad, over);
        await stop(tester);
      }
      Future<List<int>> middle({required bool bad}) async {
        final all = await pixels(
          tester,
          const Size(100, 60),
          (c) => SpaceYoursPainter(bad: bad).paint(c, const Size(100, 60)),
        );
        const at = (30 * 100 + 80) * 4;
        return all.sublist(at, at + 3);
      }

      final yours = await middle(bad: false), over = await middle(bad: true);
      expect(yours[2] - yours[0], greaterThan(60));
      expect(over[2] - over[0], lessThan(30));
    });
  });

  testWidgets('people are planets sized by their amounts, one measure for '
      'both sides', (tester) async {
    const left = [
      (name: 'Nila', amount: 12000.0),
      (name: 'Tara', amount: 6000.0),
      (name: 'Asha', amount: 3200.0),
      (name: 'Dev', amount: 900.0),
    ];
    const right = [
      (name: 'Meera', amount: 1850.0),
      (name: 'Kiran', amount: 800.0),
    ];
    final many = [
      for (var i = 0; i < 11; i++) (name: 'P$i', amount: 5000.0 - i * 400),
    ];
    for (final (l, r) in [
      (left, right),
      (right, left),
      (many, right),
      (many, left),
      (right, many),
    ]) {
      for (final width in [288.0, 328.0, 358.0]) {
        await tester.pumpWidget(
          dressed(
            Center(
              child: SizedBox(
                width: width,
                child: SeeSaw(
                  key: UniqueKey(),
                  left: l,
                  right: r,
                  onPerson: (_) {},
                  onMore: () {},
                ),
              ),
            ),
          ),
        );
        await settle(tester);
        final amounts = {
          for (final p in [...l, ...r]) p.name: p.amount,
        };
        final sizes = [
          for (final e in find.byType(CustomPaint).evaluate())
            if ((e.widget as CustomPaint).painter case final PlanetPainter p)
              if (amounts[p.id] case final amount?)
                (amount, e.size!.shortestSide),
        ]..sort((a, b) => a.$1.compareTo(b.$1));
        expect(sizes.length, greaterThanOrEqualTo(4));
        // Each side keeps to its half of the beam.
        for (final e in find.byType(CustomPaint).evaluate()) {
          if ((e.widget as CustomPaint).painter case final PlanetPainter p) {
            final at = e.findAncestorWidgetOfExactType<Positioned>()!;
            l.any((x) => x.name == p.id)
                ? expect(at.left! + at.width!, lessThanOrEqualTo(width / 2))
                : r.any((x) => x.name == p.id)
                ? expect(at.left!, greaterThanOrEqualTo(width / 2))
                : null;
          }
        }
        for (var i = 1; i < sizes.length; i++) {
          expect(
            sizes[i].$2,
            greaterThanOrEqualTo(sizes[i - 1].$2 - 0.01),
            reason: '$sizes at $width',
          );
        }
        // Nor does a name lean off the page, which is 16 wider at each side.
        for (final e in find.byType(Text).evaluate()) {
          final box = e.renderObject! as RenderBox;
          final corners = [
            box.localToGlobal(Offset.zero).dx,
            box.localToGlobal(box.size.topRight(Offset.zero)).dx,
          ];
          expect(corners.reduce(math.min), greaterThan((800 - width) / 2 - 16));
          expect(corners.reduce(math.max), lessThan((800 + width) / 2 + 16));
        }
        expect(tester.takeException(), isNull);
      }
      if (identical(l, left)) {
        final e = find
            .byType(CustomPaint)
            .evaluate()
            .where((e) => (e.widget as CustomPaint).painter is PlanetPainter);
        double of(String name) => e
            .firstWhere(
              (e) =>
                  ((e.widget as CustomPaint).painter! as PlanetPainter).id ==
                  name,
            )
            .size!
            .shortestSide;
        expect(of('Nila'), greaterThan(of('Kiran') * 1.2));
      }
    }
  });

  group('beside a figure', () {
    testWidgets('a budget has the planet of what it counts, one for all but '
        'some the star', (tester) async {
      await start(
        tester,
        seed: () async {
          await spend('food', 5000, on(3));
          for (final (mode, limit) in [
            (BudgetMode.include, 9000.0),
            (BudgetMode.exclude, 9000.0),
          ]) {
            await finance.addBudget(
              name: 'Test ${mode.name}',
              limit: limit,
              mode: mode,
              categoryIds: {'food'},
            );
          }
        },
      );
      for (final b in finance.budgets) {
        openLookBudget(home(tester), id: b.id);
        await settle(tester);
        final art = find.descendant(
          of: find.byType(LookBeside),
          matching: find.byType(CustomPaint),
        );
        final painter = tester.widgetList<CustomPaint>(art).single.painter!;
        if (b.mode == BudgetMode.include) {
          expect((painter as PlanetPainter).id, 'food');
        } else {
          expect((painter as SpacePicturePainter).name, 'star');
        }
        Navigator.of(home(tester)).popUntil((r) => r.isFirst);
        await settle(tester, 6);
      }
      await stop(tester);
    });

    testWidgets('the star is dark for a balance below zero and a budget that '
        'is passed', (tester) async {
      for (final (balance, budget, name) in [
        (9000.0, 60000.0, 'star'),
        (100.0, 2000.0, 'ember'),
      ]) {
        await start(
          tester,
          // The test font is wide.
          size: const Size(700, 900),
          budget: budget,
          seed: () async {
            final bank = await finance.addAccount(
              name: 'Test Bank',
              type: AccountType.bank,
            );
            final card = await finance.addAccount(
              name: 'Test Card',
              type: AccountType.creditCard,
            );
            await finance.setManualBalance(bank, balance);
            await finance.setManualBalance(card, 5000);
            await spend('food', 5000, on(3));
          },
        );
        for (final open in <void Function(BuildContext)>[
          (c) => AppNav.instance.openHomeTab(c, kHomeTabAccounts),
          (c) => showBalanceBreakdownSheet(c, finance),
          (c) => openLookBudget(c),
        ]) {
          open(home(tester));
          await settle(tester);
          expect(painters<SpacePicturePainter>(tester).single.name, name);
          Navigator.of(home(tester)).popUntil((r) => r.isFirst);
          await settle(tester, 6);
        }
        await stop(tester);
      }
    });

    testWidgets('a picture comes up once, not at each scroll back', (
      tester,
    ) async {
      await tester.pumpWidget(
        dressed(
          ListView(
            children: [
              LookFigure(figure: '₹5', sub: '', art: LookArt.star()),
              for (var i = 0; i < 60; i++) const SizedBox(height: 60),
            ],
          ),
        ),
      );
      double shown() => tester
          .widget<Opacity>(
            find.descendant(
              of: find.byType(LookBeside),
              matching: find.byType(Opacity),
            ),
          )
          .opacity;
      expect(shown(), 0);
      await settle(tester);
      expect(shown(), 1);
      final list = tester.state<ScrollableState>(find.byType(Scrollable));
      list.position.jumpTo(2400);
      await tester.pump();
      expect(find.byType(LookBeside), findsNothing);
      list.position.jumpTo(0);
      await tester.pump();
      expect(shown(), 1);
    });

    testWidgets('a picture ends above a long line under a short figure', (
      tester,
    ) async {
      const sub = 'spent this month so far, a line that runs under the picture';
      await tester.pumpWidget(
        dressed(
          Align(
            alignment: Alignment.topLeft,
            child: LookFigure(
              figure: '\u20b90',
              sub: sub,
              art: LookArt.planet('food', const Color(0xFFF08E7C)),
            ),
          ),
        ),
      );
      await settle(tester);
      final picture = find.byWidgetPredicate(
        (w) => w is CustomPaint && w.painter is PlanetPainter,
      );
      // Its glow reaches past its box.
      expect(
        tester.getBottomLeft(picture).dy + 4,
        lessThan(tester.getTopLeft(find.textContaining('spent')).dy),
      );
    });

    testWidgets('a picture goes past the edge of the page only where the page '
        'reaches the edge of the phone', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(844, 390);
      addTearDown(tester.view.reset);
      for (final inset in [0.0, 48.0]) {
        tester.view.padding = FakeViewPadding(right: inset);
        tester.view.viewPadding = FakeViewPadding(right: inset);
        await tester.pumpWidget(
          dressed(
            SafeArea(
              key: ValueKey(inset),
              child: LookFigure(figure: '₹5', sub: '', art: LookArt.star()),
            ),
          ),
        );
        await settle(tester);
        final right = tester
            .getTopRight(
              find.byWidgetPredicate(
                (w) => w is CustomPaint && w.painter is SpacePicturePainter,
              ),
            )
            .dx;
        inset == 0
            ? expect(right, greaterThan(844))
            : expect(right, lessThanOrEqualTo(844 - inset));
      }
    });
  });

  group('the comet', () {
    testWidgets('leaves out what waits for review and has the other month', (
      tester,
    ) async {
      await start(
        tester,
        waiting: [
          Tx(
            id: 'waits',
            type: TxType.expense,
            categoryId: 'food',
            amount: 5000,
            note: '',
            date: on(10),
            pending: true,
          ),
        ],
        seed: () async {
          await spend('food', 700, on(3));
          await spend('food', 300, on(9));
          await spend('food', 1100, on(4, 1));
          await spend('food', 400, on(20, 1));
          await spend('food', 90, on(20, 2));
        },
      );
      openLookCompare(home(tester), DateTime(2026, 12));
      await settle(tester, 20);
      var chart = painters<DayByDayPainter>(tester).single;
      expect(chart.actual.last, 1000);
      expect(chart.actual[2], 700);
      expect(chart.other!.last, 1500);
      Navigator.of(home(tester)).popUntil((r) => r.isFirst);
      openLookMonth(
        home(tester),
        DateTime(2026, 12),
        view: LookMonthView.trends,
      );
      await settle(tester, 20);
      chart = painters<DayByDayPainter>(tester).single;
      expect(chart.actual.last, 1000);
      expect(chart.other!.last, 1500);
      await stop(tester);
    });

    testWidgets('is drawn with the other month in dots', (tester) async {
      Future<List<int>> drawn(List<double>? other) => pixels(
        tester,
        const Size(300, 220),
        (c) => DayByDayPainter(
          actual: const [100, 200, 300],
          other: other,
          days: 30,
          day: 3,
          look: LookColors.space,
          text: 1,
        ).paint(c, const Size(300, 220)),
      );
      // The dots alone: the scale is the comet's own in both.
      int dots(List<int> p) {
        var n = 0;
        for (var i = 0; i < p.length; i += 4) {
          // Right of the comet and its day, where nothing else is that light.
          final x = i ~/ 4 % 300, y = i ~/ 4 ~/ 300;
          if (x > 120 && y > 20 && y < 180 && p[i + 2] > 150) n++;
        }
        return n;
      }

      expect(dots(await drawn(null)), 0);
      expect(
        dots(await drawn([for (var i = 1; i <= 30; i++) i * 8.0])),
        greaterThan(40),
      );
    });
  });

  group('days', () {
    /// How much each day of the grid is drawn as, by its number.
    Map<int, double> shares(WidgetTester tester) => {
      for (final e in find.byType(CustomPaint).evaluate())
        if ((e.widget as CustomPaint).painter case final DayStarPainter p)
          if (e.findAncestorWidgetOfExactType<Stack>() case final Stack stack
              when find
                  .descendant(
                    of: find.byWidget(stack),
                    matching: find.byType(Text),
                  )
                  .evaluate()
                  .isNotEmpty)
            int.parse(
              (find
                          .descendant(
                            of: find.byWidget(stack),
                            matching: find.byType(Text),
                          )
                          .evaluate()
                          .first
                          .widget
                      as Text)
                  .data!,
            ): p.share,
    };

    testWidgets('the day that cost most is the largest star', (tester) async {
      await start(
        tester,
        size: const Size(390, 3000),
        seed: () async {
          await spend('food', 4000, on(6));
          await spend('food', 1000, on(9));
          await spend('food', 100, on(12));
        },
      );
      openLookMonth(home(tester), DateTime(2026, 12));
      await settle(tester);
      final all = shares(tester);
      expect(all[6], 1);
      expect(all[9], closeTo(0.25, 0.01));
      expect(all[12], inExclusiveRange(0, 0.1));
      expect(all[13], 0);
      expect(all.containsKey(30), isFalse, reason: 'still to come');
      await stop(tester);

      // Larger and warmer for more.
      Future<int> lit(double share) async {
        final p = await pixels(
          tester,
          const Size(48, 48),
          (c) => DayStarPainter(share).paint(c, const Size(48, 48)),
        );
        return [
          for (var i = 3; i < p.length; i += 4)
            if (p[i] > 100) i,
        ].length;
      }

      expect(await lit(1), greaterThan(await lit(0.25) * 1.5));
      expect(await lit(0.25), greaterThan(await lit(0.02)));
      expect(
        DayStarPainter.warmth(1).r - DayStarPainter.warmth(1).b,
        greaterThan(0.4),
      );
      expect(
        DayStarPainter.warmth(0).b,
        greaterThan(DayStarPainter.warmth(0).r),
      );
    });

    testWidgets('a bill with no amount is a star on the calendar too', (
      tester,
    ) async {
      final now = DateTime.now();
      final water = now.add(const Duration(days: 3));
      final power = now.add(const Duration(days: 6));
      FinanceProvider.figuresClock = DateTime.now;
      await start(
        tester,
        size: const Size(390, 3000),
        seed: () async {
          await finance.addReminder(
            name: 'Water',
            dayOfMonth: water.day,
            categoryId: 'bills',
          );
          await finance.addReminder(
            name: 'Power',
            dayOfMonth: power.day,
            expectedAmount: 1450,
            categoryId: 'bills',
          );
        },
      );
      goBills(home(tester));
      await settle(tester);
      await tester.tap(find.text('Show as a calendar'));
      await settle(tester);
      final all = painters<DayStarPainter>(tester).map((p) => p.share);
      expect(all.where((s) => s == 1), hasLength(1));
      expect(all.where((s) => s > 0 && s < 1), hasLength(1));
      expect(all.where((s) => s == 0), isNotEmpty);
      await stop(tester);
    });
  });

  testWidgets('a card you owe is a solid block, what is yours a blue one', (
    tester,
  ) async {
    await start(
      tester,
      seed: () async {
        for (final (name, type) in [
          ('Test Bank', AccountType.bank),
          ('Test Card', AccountType.creditCard),
        ]) {
          final id = await finance.addAccount(name: name, type: type);
          await finance.setManualBalance(id, 5000);
        }
      },
    );
    AppNav.instance.openHomeTab(home(tester), kHomeTabAccounts);
    await settle(tester);
    LookBlock block(String name) => tester.widget<LookBlock>(
      find.ancestor(of: find.text(name), matching: find.byType(LookBlock)),
    );
    expect(block('Test Card').color.computeLuminance(), greaterThan(0.3));
    expect(block('Test Bank').color.a, 0);
    expect(painters<SpaceYoursPainter>(tester), hasLength(1));
    expect(painters<SpaceBlockPainter>(tester), isEmpty);
    await stop(tester);
  });

  group('the pictures', () {
    testWidgets('draw anew all that waits for them, and are asked for again '
        'after a failed read', (tester) async {
      final messenger = tester.binding.defaultBinaryMessenger;
      addTearDown(
        () => messenger.setMockMessageHandler('flutter/assets', null),
      );
      SpacePictures.instance.forget();
      messenger.setMockMessageHandler('flutter/assets', (_) async => null);
      await tester.runAsync(SpacePictures.instance.read);
      expect(SpacePictures.instance['planets'], isNull);
      messenger.setMockMessageHandler('flutter/assets', null);

      SpacePictures.instance.forget();
      messenger.setMockMessageHandler('flutter/assets', (_) async => null);
      final waiting = {
        'sky': SkyPainter(),
        'planet': PlanetPainter('food', Colors.orange),
        'block': SpaceBlockPainter(id: 'food', color: Colors.orange),
        'star': StarPainter(),
        'picture': SpacePicturePainter('system'),
      };
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Column(
            children: [
              for (final MapEntry(:key, value: painter) in waiting.entries)
                RepaintBoundary(
                  child: CustomPaint(
                    key: ValueKey(key),
                    size: const Size(80, 80),
                    painter: painter,
                  ),
                ),
            ],
          ),
        ),
      );
      await tester.runAsync(SpacePictures.instance.read);
      await tester.pump();
      messenger.setMockMessageHandler('flutter/assets', null);
      // The next time something draws, or the start-up asks.
      await tester.runAsync(SpacePictures.instance.read);
      for (final n in ['planets', 'sky', 'star', 'ember', 'system']) {
        expect(SpacePictures.instance[n], isNotNull, reason: n);
      }
      for (final key in waiting.keys) {
        expect(
          tester.renderObject(find.byKey(ValueKey(key))).debugNeedsPaint,
          isTrue,
          reason: key,
        );
      }
      await tester.pump();
    });

    test('of the sky is kept without loss: squares would show on it', () {
      final bytes = File('assets/space/sky.webp').readAsBytesSync();
      expect(String.fromCharCodes(bytes.sublist(12, 16)), 'VP8L');
    });
  });

  testWidgets('the map look has its own shapes, none of space', (tester) async {
    for (final (look, chip, ball) in [
      (LookColors.dark, 12.0, false),
      (LookColors.light, 12.0, false),
      (LookColors.space, 24.0, true),
    ]) {
      await tester.pumpWidget(
        dressed(
          Column(
            children: [
              LookChip('Test', onTap: () {}),
              const LookBar(share: 0.4, color: Colors.orange),
            ],
          ),
          look,
        ),
      );
      await tester.pumpAndSettle();
      final shape =
          tester
                  .widget<Material>(
                    find
                        .descendant(
                          of: find.byType(LookChip),
                          matching: find.byType(Material),
                        )
                        .first,
                  )
                  .shape!
              as RoundedRectangleBorder;
      expect(shape.borderRadius, BorderRadius.circular(chip));
      final bar =
          tester
                  .widget<CustomPaint>(
                    find.descendant(
                      of: find.byType(LookBar),
                      matching: find.byType(CustomPaint),
                    ),
                  )
                  .painter!
              as dynamic;
      expect(bar.ball, ball);
      expect(bar.track, ball ? look.thin : look.panel);
    }
    await start(
      tester,
      look: AppLook.map,
      seed: () => spend('food', 5000, on(3)),
    );
    for (final w in tester.widgetList<CustomPaint>(find.byType(CustomPaint))) {
      expect(
        w.painter,
        isNot(
          anyOf(
            isA<SkyPainter>(),
            isA<SpaceBlockPainter>(),
            isA<SpaceYoursPainter>(),
            isA<StarPainter>(),
            isA<PlanetPainter>(),
          ),
        ),
      );
    }
    await stop(tester);
  });
}
