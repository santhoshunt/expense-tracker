import 'dart:collection';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:expense_tracker/look/look_colors.dart';
import 'package:expense_tracker/look/look_nav_bar.dart';
import 'package:expense_tracker/look/look_parts.dart';
import 'package:expense_tracker/look/map_month.dart';
import 'package:expense_tracker/look/planets_month.dart';
import 'package:expense_tracker/look/planets_page.dart' show PlanetsKeeper;
import 'package:expense_tracker/look/space_paint.dart';
import 'package:expense_tracker/look/widget_look.dart' show widgetBalance;
import 'package:expense_tracker/models/account.dart';
import 'package:expense_tracker/models/spend_budget.dart';
import 'package:expense_tracker/planets/planets_art.dart' show WorldLook;
import 'package:expense_tracker/planets/planets_view.dart';
import 'package:expense_tracker/providers/settings_provider.dart';
import 'package:expense_tracker/screens/accounts_screen.dart';
import 'package:expense_tracker/screens/app_nav.dart';
import 'package:expense_tracker/screens/cockpit_tabs.dart' show openLookBudget;
import 'package:expense_tracker/screens/home_screen.dart';
import 'package:expense_tracker/screens/settings_screen.dart';
import 'package:expense_tracker/services/launch_actions.dart';
import 'package:expense_tracker/utils/format.dart';
import 'package:expense_tracker/widgets/balance_breakdown.dart';
import 'package:expense_tracker/widgets/emi_plan_editor.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';

import 'planets/harness.dart';
import 'planets/home_host.dart';
import 'planets/page_host.dart';

/// Throws when shader number [at] is made.
class _Failing extends ListBase<ui.FragmentShader> {
  _Failing(this.at);
  final int at;
  final _all = <ui.FragmentShader>[];

  @override
  int get length => _all.length;
  @override
  set length(int n) => _all.length = n;
  @override
  ui.FragmentShader operator [](int i) => _all[i];
  @override
  void operator []=(int i, ui.FragmentShader s) => _all[i] = s;
  @override
  void add(ui.FragmentShader s) {
    _all.add(s);
    if (_all.length < at) return;
    s.dispose();
    throw StateError('no shader $at');
  }
}

/// v3.0.0: a list of known small faults, each shown here first.
void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadFont();
    keepPictures();
  });

  BuildContext home(WidgetTester tester) =>
      tester.element(find.byType(HomeScreen, skipOffstage: false));

  group('a picture that cannot be painted leaves none behind:', () {
    var images = 0;
    Future<void> lost(WidgetTester tester) async {
      images = 0;
      ui.Image.onCreate = (_) => images++;
      ui.Image.onDispose = (_) => images--;
      addTearDown(() => ui.Image.onCreate = ui.Image.onDispose = null);
      PlanetArt? early;
      Object? why;
      await tester.runAsync(() async {
        try {
          await PlanetArt.load([
            const WorldLook(0, 3, Color(0xFF4488CC)),
          ], onShaders: (a) => early = a);
        } catch (e) {
          why = e;
        }
      });
      expect(why, isStateError);
      expect(images, 0);
      // Whoever waits for the pictures may still get the shaders ready.
      final r = ui.PictureRecorder();
      early!.warm(Canvas(r), 1);
      r.endRecording().dispose();
    }

    for (final what in ['sky', 'clouds', 'world1', 'world0']) {
      testWidgets(what, (tester) async {
        final was = PlanetArt.debugKeep!;
        addTearDown(() => PlanetArt.debugKeep = was);
        PlanetArt.debugKeep = (name, paint) => name.startsWith(what)
            ? throw StateError('no $name')
            : was(name, paint);
        await lost(tester);
      });
    }

    // 17 are made to warm the programs. The sky is 8 strips, a world 2 for
    // its heights, 2 for its colours and one for its slopes.
    for (final (what, at) in [('sky', 17 + 3), ('world1', 17 + 4)]) {
      testWidgets('$what, half way', (tester) async {
        final was = PlanetArt.debugKeep!;
        addTearDown(() {
          PlanetArt.debugKeep = was;
          PlanetArt.debugShaders = null;
        });
        PlanetArt.debugKeep = (name, paint) =>
            name.startsWith(what) ? paint() : was(name, paint);
        PlanetArt.debugShaders = _Failing(at);
        await lost(tester);
      });
    }
  });

  testWidgets('another tab with Remove animations on', (tester) async {
    final h = HomeHost(tester)..still = true;
    await h.seed();
    await h.show();
    LaunchActions.instance.pending.value = LaunchAction.openAccounts;
    await h.pass(1);
    expect(tester.takeException(), isNull);
    expect(find.byType(MapMonth).hitTestable(), findsNothing);
    expect(
      find.byType(MapMonth),
      findsNothing,
      reason: 'the tab left is still drawn',
    );
    AppNav.instance.openHomeTab(home(tester), kHomeTabDashboard);
    await h.pass(1);
    expect(tester.takeException(), isNull);
    expect(HomeHost.map, findsOneWidget);
    await h.gone();
  });

  group('the planets of the map in Space', () {
    const some = [
      'shopping', 'food', 'bills', 'transport', 'health', //
      'education', 'entertainment', 'fees', 'other_expense',
    ];
    Map<String, (PlanetSpot, double)> now(WidgetTester tester) => {
      for (final w in tester.widgetList<CustomPaint>(find.byType(CustomPaint)))
        if (w.painter case final SpaceBlockPainter p) p.id: p.planet!,
    };
    double shown((PlanetSpot, double) p) => SpaceBlockPainter.shown(p.$2);

    /// Another corner only for a planet nobody sees, and never a leap.
    Future<int> watch(WidgetTester tester, int frames, [String? when]) async {
      var before = now(tester), moved = 0;
      for (var i = 0; i < frames; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        final after = now(tester);
        for (final MapEntry(key: id, value: a) in after.entries) {
          final b = before[id];
          if (b == null) continue;
          final where = '$when, $id, frame $i: $b to $a';
          if (a.$1 != b.$1) {
            moved++;
            expect(shown(b), 0, reason: where);
          }
          expect((a.$2 - b.$2).abs(), lessThan(6), reason: where);
        }
        before = after;
      }
      return moved;
    }

    /// None is small where a map drawn anew has one twice as large.
    Future<void> roomy(WidgetTester tester, HomeHost h, String when) async {
      final at = now(tester);
      await tester.pumpWidget(const SizedBox());
      await h.show();
      final fresh = now(tester);
      for (final MapEntry(key: id, value: f) in fresh.entries) {
        final a = at[id]!;
        expect(
          f.$2 >= 8 && f.$2 > a.$2 * 2 + 0.1,
          isFalse,
          reason: '$when: $id has $a and could have $f',
        );
      }
    }

    for (final seed in [1, 2, 3, 4, 5, 6]) {
      testWidgets('go to a corner with room once they have faded, $seed', (
        tester,
      ) async {
        final random = math.Random(seed);
        final h = HomeHost(tester);
        await h.seed(
          prefs: {'look_v1': 'space'},
          fill: (p) async {
            for (final (i, c) in some.take(4 + seed).indexed) {
              for (var k = 0; k < 3; k++) {
                final more = random.nextDouble() * 6000 / (1 + i);
                await PageHost.spend(
                  p,
                  c,
                  (90 + more).roundToDouble(),
                  1 + random.nextInt(18),
                );
              }
            }
          },
        );
        await h.show();
        var moved = 0;
        for (var i = 0; i < 7; i++) {
          final f = h.finance;
          late String when;
          switch (i % 4) {
            case 0 || 1:
              when = 'edit $i';
              await tester.runAsync(
                () => PageHost.spend(
                  f,
                  some[random.nextInt(9)],
                  300.0 + random.nextInt(15000),
                  4,
                ),
              );
            case 2:
              when = 'turned $i';
              h.size = Size(h.size.height, h.size.width);
              h.look();
            case 3:
              when = 'one gone $i';
              final gone = f.transactions.first.categoryId;
              await tester.runAsync(() async {
                for (final t in f.transactions.toList()) {
                  if (t.categoryId == gone) await f.deleteTransaction(t.id);
                }
              });
          }
          // Now and then something else comes while one still fades.
          moved += await watch(tester, i.isEven ? 80 : 12, when);
          if (i.isEven) await roomy(tester, h, when);
        }
        expect(tester.takeException(), isNull);
        debugPrint('seed $seed: $moved changes of corner');
        await h.gone();
      });
    }

    testWidgets('stay steady when the month is played while one fades', (
      tester,
    ) async {
      final h = HomeHost(tester);
      await h.seed(
        prefs: {'look_v1': 'space'},
        fill: (p) async {
          for (final (i, c) in some.take(6).indexed) {
            await PageHost.spend(p, c, 5200.0 - i * 700, 2 + i);
          }
        },
      );
      await h.show();
      var moved = 0;
      for (final (c, amount) in [
        ('education', 9000.0),
        ('health', 14000.0),
        ('bills', 21000.0),
        ('transport', 30000.0),
      ]) {
        await tester.runAsync(() => PageHost.spend(h.finance, c, amount, 9));
        await tester.pump(const Duration(milliseconds: 100));
        final player = tester.widget<MapMonth>(find.byType(MapMonth)).player!;
        player.open(PageHost.month, 20, still: false);
        await tester.pump();
        final spots = now(tester);
        for (var i = 0; i < 200; i++) {
          await tester.pump(const Duration(milliseconds: 16));
          for (final MapEntry(key: id, value: a) in now(tester).entries) {
            expect(a.$1, spots[id]!.$1, reason: '$id, $c, frame $i');
          }
        }
        player.close();
        moved += await watch(tester, 100, c);
      }
      await roomy(tester, h, 'at the end');
      debugPrint('played: $moved changes of corner');
      await h.gone();
    });
  });

  for (final (look, size, text) in [
    (AppLook.map, const Size(320, 640), 1.3),
    (AppLook.space, const Size(320, 640), 1.3),
    (AppLook.map, const Size(360, 760), 1.0),
  ]) {
    testWidgets('no block is too low for its words while the month plays, '
        '${look.name} $size $text', (tester) async {
      for (final seed in [1, 2, 3]) {
        final random = math.Random(seed);
        final h = HomeHost(tester)
          ..size = size
          ..text = text;
        await h.seed(
          prefs: {'look_v1': look.name},
          fill: (p) async {
            for (final c in [
              'shopping', 'food', 'bills', 'transport', 'health', //
              'education', 'entertainment', 'fees', 'other_expense',
            ]) {
              for (var k = 0; k < 4; k++) {
                await PageHost.spend(
                  p,
                  c,
                  60.0 + random.nextInt(4000),
                  1 + random.nextInt(18),
                );
              }
            }
          },
        );
        await h.show();
        final player = tester.widget<MapMonth>(find.byType(MapMonth)).player!;
        player.open(PageHost.month, 20, still: false);
        for (var i = 0; i < 1500; i++) {
          await tester.pump(const Duration(milliseconds: 4));
          expect(tester.takeException(), isNull, reason: '$seed, frame $i');
        }
        await h.gone();
      }
    });
  }

  group('what shows as ₹0 is not below zero:', () {
    Color ink(WidgetTester tester, Finder f) =>
        tester.widget<Text>(f.first).style!.color!;
    LookColors look(WidgetTester tester) =>
        LookColors.of(tester.element(find.byType(LookFigure).last));
    List<String> stars(WidgetTester tester) => [
      for (final w in tester.widgetList<CustomPaint>(find.byType(CustomPaint)))
        if (w.painter case final SpacePicturePainter p)
          if (p.name == 'star' || p.name == 'ember') p.name,
    ];

    for (final (owed, below) in [(-0.3, false), (-0.49, false), (-0.6, true)]) {
      testWidgets('a balance of $owed', (tester) async {
        final h = HomeHost(tester);
        await h.seed(prefs: {'look_v1': 'space'}, balance: owed);
        PlanetsKeeper.instance.quality = PlanetsQuality.full;
        expect(balanceShown(h.finance) < 0, below);
        expect(balanceShown(h.finance).isNegative, below);
        expect(widgetBalance(h.finance) < 0, below);
        await h.show();
        final title = find.descendant(
          of: find.byType(MapTitle),
          matching: find.text(fmtMoneyWhole(owed)),
        );
        final colors = LookColors.of(tester.element(find.byType(MapTitle)));
        expect(ink(tester, title), below ? colors.out : colors.ink);
        await h.open3D();
        expect(h.view!.playBurst, below);
        expect(h.view!.controller!.debugScene!.below, below);
        await h.gone();
        await tester.pump(const Duration(minutes: 1));
      });
    }

    testWidgets('a balance page and an account say it of what they show', (
      tester,
    ) async {
      for (final (balance, figure, below) in [
        (-0.3, '−₹0.30', true),
        (-0.001, '₹0', false),
      ]) {
        final h = HomeHost(tester);
        await h.seed(prefs: {'look_v1': 'space'}, balance: balance);
        await h.show();
        for (final open in [
          () => showBalanceBreakdownSheet(home(tester), h.finance),
          () => showLookAccount(home(tester), h.finance.accounts.first.id),
          () => AppNav.instance.openHomeTab(home(tester), kHomeTabAccounts),
        ]) {
          open();
          await h.pass(1);
          final top = tester.widget<LookFigure>(find.byType(LookFigure).first);
          expect((top.figure, top.bad), (figure, below));
          expect(stars(tester).toSet(), {below ? 'ember' : 'star'});
          for (final t in tester.widgetList<Text>(find.text('₹0'))) {
            expect(t.style?.color, isNot(look(tester).out));
          }
          Navigator.of(home(tester)).popUntil((r) => r.isFirst);
          await h.pass(1);
        }
        await h.gone();
      }
    });

    testWidgets('the lowest balance ahead', (tester) async {
      for (final (balance, below) in [(-0.3, false), (-0.6, true)]) {
        final h = HomeHost(tester);
        await h.seed(
          prefs: {'look_v1': 'map'},
          fill: (p) => PageHost.bank(p, balance),
        );
        await h.show();
        goBills(home(tester));
        await h.pass(1);
        final top = tester.widget<LookFigure>(find.byType(LookFigure).first);
        expect((top.figure, top.bad), (fmtMoneyWhole(balance), below));
        await h.gone();
      }
    });

    testWidgets('a budget passed by 30 paise', (tester) async {
      final h = HomeHost(tester);
      await h.seed(
        prefs: {'look_v1': 'space', 'monthly_budget_v1': 5000.0},
        fill: (p) async {
          await PageHost.bank(p, 9000);
          await PageHost.spend(p, 'food', 5000.3, 3);
          await p.addBudget(
            name: 'Test some',
            limit: 5000,
            mode: BudgetMode.exclude,
            categoryIds: {'health'},
          );
        },
      );
      await h.show();
      expect(find.textContaining('over the'), findsNothing);
      for (final open in [
        () => goCockpitBudgets(home(tester)),
        () => openLookBudget(home(tester)),
        () => openLookBudget(home(tester), id: h.finance.budgets.first.id),
      ]) {
        open();
        await h.pass(1);
        expect(stars(tester).toSet(), {'star'});
        expect(find.textContaining('₹0 over'), findsNothing);
        expect(find.textContaining('over the'), findsNothing);
        for (final t in tester.widgetList<Text>(find.textContaining('₹0'))) {
          expect(t.style?.color, isNot(look(tester).out), reason: t.data);
        }
        Navigator.of(home(tester)).popUntil((r) => r.isFirst);
        await h.pass(1);
      }
      await h.gone();
    });
  });

  for (final width in [320.0, 360.0, 390.0]) {
    for (final text in [1.0, 1.3, 2.0]) {
      testWidgets('the widget choices are equally high, $width, text $text', (
        tester,
      ) async {
        final h = HomeHost(tester)
          ..size = Size(width, 1600)
          ..text = text;
        await h.seed();
        await h.show();
        Navigator.of(
          home(tester),
        ).push(MaterialPageRoute<void>(builder: (_) => const SettingsScreen()));
        await h.pass(1);
        await tester.ensureVisible(find.text('Appearance'));
        await h.tap(find.text('Appearance'));
        for (final on in WidgetChoice.values) {
          await tester.runAsync(() => h.settings.setWidgetChoice(on));
          await h.pass(.4);
          final sizes = {
            for (final c in WidgetChoice.values)
              tester.getSize(find.widgetWithText(LookChip, c.label)),
          };
          expect(sizes, hasLength(1), reason: '$on: $sizes');
          expect(sizes.single.height, greaterThanOrEqualTo(48));
          // As high as its words need, none cut.
          for (final c in WidgetChoice.values) {
            final words = tester.renderObject<RenderBox>(find.text(c.label));
            expect(
              words.size.height,
              greaterThanOrEqualTo(
                words.getMinIntrinsicHeight(words.size.width),
              ),
            );
            expect(words.size.height + 15.9, lessThan(sizes.single.height));
          }
        }
        expect(tester.takeException(), isNull);
        await h.gone();
      });
    }
  }

  for (final width in [320.0, 360.0, 390.0]) {
    for (final text in [1.0, 1.3]) {
      testWidgets('the names of a new EMI\'s fields are whole, $width, text '
          '$text', (tester) async {
        final h = HomeHost(tester)
          ..size = Size(width, 1200)
          ..text = text;
        late String card;
        await h.seed(
          fill: (p) async => card = await p.addAccount(
            name: 'Kestrel Card',
            type: AccountType.creditCard,
          ),
        );
        await h.show();
        showEmiPlanEditor(
          home(tester),
          card: h.finance.accounts.firstWhere((a) => a.id == card),
        );
        await h.pass(1);
        for (final label in ['Months', 'Interest a year', 'Processing fee']) {
          final p = tester.renderObject<RenderParagraph>(
            find.descendant(
              of: find.text(label),
              matching: find.byType(RichText),
            ),
          );
          expect(
            p.getMaxIntrinsicWidth(double.infinity),
            lessThanOrEqualTo(p.size.width + 0.1),
            reason: label,
          );
        }
        await h.gone();
      });

      testWidgets('the bottom bar\'s words have one size, $width, text $text', (
        tester,
      ) async {
        final h = HomeHost(tester)
          ..size = Size(width, 700)
          ..text = text;
        await h.seed();
        await h.show();
        Rect of(String label) => tester.getRect(
          find.descendant(
            of: find.byType(LookNavBar),
            matching: find.text(label),
          ),
        );
        final words = [
          for (final label in ['Month', 'Payments', 'Search', 'Accounts'])
            of(label),
        ];
        expect({for (final w in words) (w.top, w.height)}, hasLength(1));
        final add = tester.getRect(find.byType(LookAddButton));
        expect(words[1].right, lessThan(add.left - 1));
        expect(words[2].left, greaterThan(add.right + 1));
        expect(words[0].right, lessThan(words[1].left - 1));
        expect(words[2].right, lessThan(words[3].left - 1));
        await h.gone();
      });
    }
  }

  for (final look in AppLook.values) {
    testWidgets('a card\'s spending has room at 320 and text 2, ${look.name}', (
      tester,
    ) async {
      final h = HomeHost(tester)
        ..size = const Size(320, 5000)
        ..text = 2;
      late String card;
      await h.seed(
        prefs: {'look_v1': look.name},
        fill: (p) async {
          card = await p.addAccount(
            name: 'Kestrel Card',
            type: AccountType.creditCard,
            creditLimit: 100000,
          );
          await p.setCardCycle(card, statementDay: 12, dueDay: 28);
          for (var m = 0; m < 16; m++) {
            final id = await PageHost.spend(
              p,
              'food',
              12345,
              3,
              of: DateTime(PageHost.month.year, PageHost.month.month - m),
            );
            await p.assignAccount(id, card);
          }
        },
      );
      await h.show();
      if (look == AppLook.classic) {
        AppNav.instance.openHomeTab(home(tester), kHomeTabAccounts);
        await h.pass(1);
        await tester.ensureVisible(find.text('Kestrel Card').first);
        await h.tap(find.text('Kestrel Card').first);
      } else {
        showLookAccount(home(tester), card);
      }
      await h.pass(1);
      expect(tester.takeException(), isNull);
      if (look != AppLook.classic) {
        final spent = find.textContaining('Spent this cycle');
        final p = tester.renderObject<RenderParagraph>(
          find.descendant(of: spent, matching: find.byType(RichText)).first,
        );
        final said = p.text.toPlainText();
        final lines = p.getBoxesForSelection(
          TextSelection(
            baseOffset: said.indexOf('₹'),
            extentOffset: said.length,
          ),
        );
        expect({for (final b in lines) b.top}, hasLength(1), reason: said);
      }
      final older = find.textContaining('Older');
      await tester.ensureVisible(older);
      await h.tap(older);
      expect(find.textContaining('Newer'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await h.gone();
    });
  }
}
