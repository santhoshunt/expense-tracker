import 'dart:io';
import 'dart:ui' as ui;

import 'package:expense_tracker/look/planets_page.dart';
import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/planets/planets_view.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import 'harness.dart';
import 'home_host.dart';
import 'page_host.dart';

/// Pictures of the page to look at, with the worlds really painted. Only run
/// by hand:
/// `--dart-define=planets_pictures=<folder of worlds> --dart-define=shots=<folder>`.
void main() {
  const out = String.fromEnvironment('shots');
  final month = PageHost.month;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadFont();
    keepPictures();
    PlanetsKeeper.instance.take();
  });

  void shots(
    String what,
    Future<void> Function(
      PageHost host,
      PlanetsController hand,
      Future<void> Function(String name) shot,
    )
    body, {
    void Function(PageHost host)? set,
    double balance = 72450,
  }) => testWidgets(
    what,
    skip: out.isEmpty || kPlanetPictures.isEmpty,
    timeout: const Timeout(Duration(minutes: 30)),
    (tester) async {
      final host = PageHost(tester)
        ..size = const Size(390, 790)
        ..dpr = 3;
      set?.call(host);
      // A long ledger is read on another isolate, in real time.
      await tester.runAsync(
        () => host.seed((p) => PageHost.usual(p, balance: balance)),
      );
      final key = GlobalKey();
      host.frame = (child) => RepaintBoundary(key: key, child: child);
      await host.show();
      final hand = tester
          .widget<PlanetsView>(find.byType(PlanetsView))
          .controller!;
      await body(host, hand, (name) async {
        await tester.runAsync(() async {
          final box =
              key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
          final img = await box.toImage(pixelRatio: 3);
          final png = await img.toByteData(format: ui.ImageByteFormat.png);
          img.dispose();
          File('$out/$name.png')
            ..createSync(recursive: true)
            ..writeAsBytesSync(png!.buffer.asUint8List());
        });
      });
      expect(tester.takeException(), isNull);
      await host.gone();
    },
  );

  shots('the month', (host, hand, shot) async {
    await host.pass(9);
    await shot('01_month');
    hand.visit('food');
    await host.pass(4);
    await shot('02_food');
    hand.visit(PlanetsView.smaller);
    await host.pass(4);
    await shot('03_belt');
    final m = host.tester.widget<PlanetsView>(find.byType(PlanetsView)).month;
    for (final c in PlanetsView.smallOf(m)) {
      hand.visit(c.id);
      await host.pass(4);
      await shot('06_small_${c.name}');
    }
    hand.visit(PlanetsView.billKey(m.bills.first.id));
    await host.pass(4);
    await shot('04_bill');
    hand.leave();
    await host.pass(5);
    host.player.pick(month, 9, 20);
    await host.pass(3);
    await shot('05_ninth');
  });

  shots('below zero', balance: -8250, set: (h) => h.burst = true, (
    host,
    hand,
    shot,
  ) async {
    await host.pass(5.6);
    await shot('10_burst');
    await host.pass(3);
    await shot('11_thrown');
    await host.pass(16);
    await shot('12_hole');
    // From two other sides.
    for (var i = 1; i <= 2; i++) {
      hand.debugScene!.turn(2.1, 0);
      await host.pass(9);
      await shot('14_hole_turn_$i');
    }
    hand.visit('shopping');
    await host.pass(4);
    await shot('13_hole_shopping');
  });

  // The two steepnesses, a while apart, to choose between.
  shots('round it', (host, hand, shot) async {
    for (var i = 1; i <= 5; i++) {
      await host.pass(8);
      await shot('50_round_$i');
    }
  });

  shots('last month', set: (h) => h.shown = PageHost.before, (
    host,
    hand,
    shot,
  ) async {
    await host.pass(9);
    await shot('20_last_month');
  });

  // How long this PC takes to build, lay out and record a frame of the whole
  // page, not what a phone's graphics chip takes to draw it.
  shots(
    'what a frame costs',
    set: (h) => h.rows = [
      for (var i = 0; i < 4000; i++)
        Tx(
          id: 'r$i',
          type: TxType.expense,
          categoryId: const ['food', 'shopping', 'transport', 'health'][i % 4],
          amount: 10.0 + i % 90,
          note: 'Shop ${i % 40}',
          date: PageHost.on(
            1 + i % 19,
            DateTime(month.year, month.month - i % 24),
          ),
        ),
    ],
    (host, hand, shot) async {
      await host.pass(9);
      Future<void> cost(String what, int frames, Duration step) async {
        final took = <int>[];
        for (var i = 0; i < frames; i++) {
          final w = Stopwatch()..start();
          await host.tester.pump(step);
          took.add(w.elapsedMicroseconds);
        }
        took.sort();
        debugPrint(
          'cost of $what: middle ${took[frames ~/ 2] / 1000} ms, '
          'slowest tenth ${took[frames * 9 ~/ 10] / 1000} ms, '
          'worst ${took.last / 1000} ms',
        );
      }

      const frame = Duration(microseconds: 16667);
      await cost('a frame', 200, frame);
      host.player.open(month, 20, still: false);
      await cost('a frame while the days play', 200, frame);
      hand.visit('food');
      await cost('a frame of a visit', 200, frame);
      host.shown = PageHost.before;
      final w = Stopwatch()..start();
      await host.tester.pumpWidget(host.app(host.page()));
      debugPrint(
        'cost of another month, first frame: ${w.elapsedMilliseconds} ms',
      );
    },
  );

  shots(
    'one more line',
    set: (h) => h
      ..size = const Size(360, 640)
      ..more = (words: 'Plover Bank alerts stopped', onTap: () {}),
    (host, hand, shot) async {
      await host.pass(9);
      await shot('30_360_line');
    },
  );

  for (final (w, t) in [
    (320.0, 1.0),
    (320.0, 1.3),
    (320.0, 2.0),
    (390.0, 2.0),
  ]) {
    shots(
      '$w at $t',
      set: (h) => h
        ..size = Size(w, 640)
        ..text = t,
      (host, hand, shot) async {
        await host.pass(9);
        await shot('40_${w.toInt()}_$t');
        hand.visit('food');
        await host.pass(4);
        await shot('41_${w.toInt()}_${t}_food');
      },
    );
  }

  /// The same of the whole of Home: both faces, the bars, the player.
  void home(
    String what,
    Future<void> Function(HomeHost h, Future<void> Function(String) shot)
    body, {
    void Function(HomeHost h)? set,
    double balance = 72450,
    Map<String, Object> prefs = const {'theme_mode_v1': 'dark'},
  }) => testWidgets(
    'Home: $what',
    skip: out.isEmpty || kPlanetPictures.isEmpty,
    timeout: const Timeout(Duration(minutes: 30)),
    (tester) async {
      final h = HomeHost(tester)..dpr = 3;
      set?.call(h);
      await h.seed(balance: balance, prefs: prefs);
      final key = GlobalKey();
      h.frame = (child) => RepaintBoundary(key: key, child: child);
      await h.show();
      await body(h, (name) async {
        await tester.runAsync(() async {
          final box =
              key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
          final img = await box.toImage(pixelRatio: 3);
          final png = await img.toByteData(format: ui.ImageByteFormat.png);
          img.dispose();
          File('$out/$name.png')
            ..createSync(recursive: true)
            ..writeAsBytesSync(png!.buffer.asUint8List());
        });
      });
      expect(tester.takeException(), isNull);
      await h.gone();
    },
  );

  home('both faces', (h, shot) async {
    await shot('home_1_map');
    await h.open3D();
    await h.pass(8);
    await shot('home_2_planets');
    await h.menu('Play the month');
    while ((h.view!.month.day ?? 0) < 9) {
      await h.tester.pump(const Duration(milliseconds: 40));
    }
    await shot('home_3_player');
    await h.back();
    await h.pass(1);
    h.view!.controller!.visit('food');
    await h.pass(4);
    await shot('home_4_close_up');
  });

  home('below zero', balance: -8250, (h, shot) async {
    await h.open3D();
    await h.pass(5);
    await shot('home_5_burst');
    await h.pass(20);
    await shot('home_6_below_zero');
  });

  home('light', prefs: const {'theme_mode_v1': 'light'}, (h, shot) async {
    await shot('home_7_light_map');
    await h.open3D();
    await h.pass(8);
    await shot('home_8_light_planets');
  });

  home(
    'small phone, large text',
    set: (h) => h
      ..size = const Size(320, 640)
      ..text = 2,
    (h, shot) async {
      await shot('home_9_large_map');
      await h.open3D();
      await h.pass(8);
      await shot('home_10_large_planets');
    },
  );
}
