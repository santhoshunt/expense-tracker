import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:expense_tracker/planets/planets_art.dart' show WorldLook;
import 'package:expense_tracker/planets/planets_names.dart';
import 'package:expense_tracker/planets/planets_scene.dart';
import 'package:expense_tracker/planets/planets_view.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'harness.dart';
import 'sample.dart';

/// What the app needed of the planets beyond the version that was accepted on
/// the phone.
void main() {
  const phone = Size(390, 844);
  late PlanetArt art;
  late PlanetsController hand;
  late List<String> heard;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadFont();
    keepPictures();
    art = await PlanetArt.load({
      ...PlanetsScene.looksFor(sampleMonth()),
      ...PlanetsScene.looksFor(sampleMonth(month: 11)),
    });
  });

  setUp(() {
    heard = [];
    hand = PlanetsController();
  });

  Future<void> put(
    WidgetTester tester, {
    PlanetsMonth? month,
    bool on = true,
    bool own = false,
    bool still = false,
    Duration? rest,
    double bottom = 179,
  }) async {
    tester.view.physicalSize = phone;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MediaQuery(
        data: MediaQueryData(size: phone, disableAnimations: still),
        child: Directionality(
          textDirection: TextDirection.ltr,
          child: TickerMode(
            enabled: on,
            child: DefaultTextStyle(
              style: const TextStyle(fontFamily: 'Roboto'),
              child: PlanetsView(
                month: month ?? sampleMonth(),
                art: own ? null : art,
                controller: hand,
                stepsDown: false,
                bottom: bottom,
                restAfter: rest,
                load: own
                    ? (worlds, shaders) async {
                        final a = await PlanetArt.load(
                          worlds,
                          onShaders: shaders,
                        );
                        heard.add('art ${a.hashCode}');
                        return a;
                      }
                    : null,
                onCloseUp: (v) => heard.add('close-up $v'),
                onTapBalance: () => heard.add('balance'),
                onFailed: (e) => heard.add('failed'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  Future<void> pass(WidgetTester tester, double seconds) async {
    for (var i = 0; i < seconds * 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  void life(WidgetTester tester, List<AppLifecycleState> states) =>
      states.forEach(tester.binding.handleAppLifecycleStateChanged);
  const away = [
    AppLifecycleState.inactive,
    AppLifecycleState.hidden,
    AppLifecycleState.paused,
  ];
  const back = [
    AppLifecycleState.hidden,
    AppLifecycleState.inactive,
    AppLifecycleState.resumed,
  ];
  int ticking() => SchedulerBinding.instance.transientCallbackCount;

  testWidgets(
    'stays stopped under a page when the app comes back from the background',
    (tester) async {
      await put(tester);
      await pass(tester, 1);
      await put(tester, on: false);
      life(tester, away);
      life(tester, back);
      await pass(tester, .3);
      expect(ticking(), 0, reason: 'something covers it');
      final at = hand.debugScene!.time;
      await pass(tester, 1);
      expect(hand.debugScene!.time, at);
      await put(tester);
      await pass(tester, .3);
      expect(ticking(), 1);
      expect(hand.debugScene!.time, greaterThan(at));
    },
  );

  testWidgets('painting waits while the app is out of sight, and does the '
      'pass it was left in again', (tester) async {
    // The app is left just as the sheet of dots comes out of its pass.
    var sheets = 0;
    ui.Image.onCreate = (i) {
      if (i.width == 80 && i.height == 32 && ++sheets == 1) life(tester, away);
    };
    addTearDown(() => ui.Image.onCreate = null);
    PlanetArt? painted;
    await tester.runAsync(() async {
      final load = PlanetArt.load({}).then((a) => painted = a);
      await Future<void>.delayed(const Duration(milliseconds: 600));
      final (whileAway, soFar) = (painted, sheets);
      life(tester, back);
      await tester.pump();
      await load;
      expect(whileAway, isNull, reason: 'out of sight');
      expect((soFar, sheets), (1, 2), reason: 'done again, back in sight');
    });
    painted!.dispose();
  });
  testWidgets('two that ask for one world both wait for it', (tester) async {
    final was = PlanetArt.debugKeep!;
    addTearDown(() => PlanetArt.debugKeep = was);
    const look = WorldLook(2, 1, Color(0xFF654321));
    await tester.runAsync(() async {
      final gate = Completer<void>();
      PlanetArt.debugKeep = (name, paint) =>
          gate.future.then((_) => was(name, paint));
      final first = art.want({look});
      var done = false;
      final second = art.want({look}).then((_) => done = true);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(done, isFalse);
      gate.complete();
      await Future.wait([first, second]);
    });
    expect(art.world(look), isNotNull);
  });

  testWidgets('hands the pictures it loaded over and lets them live', (
    tester,
  ) async {
    await tester.runAsync(() async {
      await put(tester, own: true);
      for (var i = 0; i < 200 && heard.isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    });
    expect(heard.single, startsWith('art '));
    await tester.pump();
    final kept = hand.debugPainter!.art;
    await tester.pumpWidget(const SizedBox());
    expect(kept.sky.debugDisposed, isFalse);
    kept.dispose();
    expect(kept.sky.debugDisposed, isTrue);
  });

  test('a category keeps its world on any orbit', () {
    PlanetCategory cat(String id, int? world) => PlanetCategory(
      id: id,
      name: id,
      color: const Color(0xFFF28D7B),
      amount: 100,
      world: world,
    );
    Planet of(List<PlanetCategory> all, String id) => PlanetsScene(
      PlanetsMonth(key: 'm', balance: 1, categories: all),
    ).planets.firstWhere((p) => p.cat.id == id);
    final first = of([cat('food', 1), cat('ride', 3)], 'food');
    final later = of([cat('ride', 3), cat('food', 1)], 'food');
    expect((first.slot, later.slot), (0, 1));
    expect(later.look, first.look);
    expect(first.look.kind, 3, reason: 'the lava of the accepted pictures');
    // Without one, the orbit decides, as before.
    expect(of([cat('ride', null), cat('food', null)], 'food').look.kind, 3);
    expect(of([cat('food', null)], 'food').look.kind, 0);
    expect(cat('food', 1), isNot(cat('food', 2)));
  });

  testWidgets('pictures that come out empty are a failure, not a black sky', (
    tester,
  ) async {
    final was = PlanetArt.debugKeep;
    addTearDown(() => PlanetArt.debugKeep = was);
    Future<ui.Image> empty() {
      final r = ui.PictureRecorder();
      ui.Canvas(r);
      return r.endRecording().toImage(32, 32);
    }

    PlanetArt.debugKeep = (name, paint) =>
        name == 'sky' ? empty() : was!(name, paint);
    await tester.runAsync(() async {
      await put(tester, own: true);
      for (var i = 0; i < 200 && heard.isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    });
    expect(heard, ['failed']);
    expect(tester.takeException(), isNull);
  });

  group('rest', () {
    const rest = Duration(seconds: 20);

    /// Until it has come to rest; how long that took.
    Future<double> untilStill(WidgetTester tester) async {
      var t = 0.0;
      while (ticking() > 0 && t < 60) {
        await tester.pump(const Duration(milliseconds: 100));
        t += .1;
      }
      return t;
    }

    testWidgets('eases to a stop without a jerk, and a touch wakes it', (
      tester,
    ) async {
      await put(tester, rest: rest);
      final s = hand.debugScene!;
      final steps = <double>[];
      var last = s.time;
      while (ticking() > 0 && steps.length < 4000) {
        await tester.pump(const Duration(milliseconds: 16));
        steps.add(s.time - last);
        last = s.time;
      }
      expect(s.time, inInclusiveRange(20, 23));
      for (var i = 2; i < steps.length; i++) {
        expect((steps[i] - steps[i - 1]).abs(), lessThan(.0016));
      }
      expect(steps.last, lessThan(.001));
      await tester.pump(const Duration(seconds: 5));
      expect(s.time, last);
      final finger = await tester.startGesture(const Offset(60, 600));
      await pass(tester, 1);
      expect(s.time, greaterThan(last + .6));
      await finger.up();
      expect(heard, isEmpty, reason: 'nothing stands there');
    });

    testWidgets('Back, a list, new money, a day and a month wake it', (
      tester,
    ) async {
      final calls = <String, Future<void> Function()>{
        'a visit': () async => hand.visit('Coffee'),
        'leaving': () async => hand.leave(),
        'new money': () => put(
          tester,
          rest: rest,
          month: PlanetsMonth(
            key: '2026-12',
            balance: 72000,
            today: 24,
            categories: [
              for (final c in december)
                c.id == 'Health'
                    ? PlanetCategory(
                        id: c.id,
                        name: c.name,
                        color: c.color,
                        amount: c.amount + 450,
                      )
                    : c,
            ],
          ),
        ),
        'a day': () => put(tester, rest: rest, month: sampleMonth(day: 9)),
        'a month': () => put(tester, rest: rest, month: sampleMonth(month: 11)),
        'more room': () =>
            put(tester, rest: rest, month: sampleMonth(month: 11), bottom: 300),
      };
      await put(tester, rest: rest);
      for (final MapEntry(key: what, value: call) in calls.entries) {
        expect(await untilStill(tester), greaterThan(15), reason: what);
        await call();
        await pass(tester, .3);
        expect(ticking(), 1, reason: what);
      }
      expect(hand.debugScene!.month.key, isNot('2026-12'));
    });

    testWidgets('never without being asked', (tester) async {
      await put(tester);
      await tester.pump(const Duration(seconds: 1));
      for (var i = 0; i < 60; i++) {
        await tester.pump(const Duration(seconds: 1));
      }
      expect(ticking(), 1);
    });
  });

  testWidgets('more of it covered moves the scene there, not at once', (
    tester,
  ) async {
    await put(tester);
    await pass(tester, 6);
    final s = hand.debugScene!..drifts = false;
    double star() => s.project(V3.zero).$2;
    var last = star();
    final before = last;
    await put(tester, bottom: 360);
    var most = 0.0;
    for (var i = 0; i < 90; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      most = most > (star() - last).abs() ? most : (star() - last).abs();
      last = star();
    }
    expect(before - last, greaterThan(60));
    expect(most, lessThan(14));
    expect(s.bottom, closeTo(360, 1));
  });

  testWidgets('a world that could not be painted is painted the next time', (
    tester,
  ) async {
    final was = PlanetArt.debugKeep!;
    addTearDown(() => PlanetArt.debugKeep = was);
    const look = WorldLook(0, 1, Color(0xFF123456));
    await tester.runAsync(() async {
      PlanetArt.debugKeep = (_, _) => throw StateError('not now');
      await expectLater(art.want({look}), throwsStateError);
      PlanetArt.debugKeep = was;
      await art.want({look});
    });
    expect(art.world(look), isNotNull);
  });

  testWidgets('a month changed while the star is lit gets its worlds', (
    tester,
  ) async {
    final was = PlanetArt.debugKeep!, gate = Completer<void>();
    addTearDown(() => PlanetArt.debugKeep = was);
    PlanetArt.debugKeep = (name, paint) =>
        gate.future.then((_) => was(name, paint));
    PlanetsMonth of(String key, Color color) => PlanetsMonth(
      key: key,
      balance: 5000,
      categories: [
        PlanetCategory(id: 'food', name: 'Food', color: color, amount: 900),
      ],
    );
    await tester.runAsync(() async {
      await put(tester, own: true, month: of('a', const Color(0xFFF28D7B)));
      await Future<void>.delayed(const Duration(milliseconds: 300));
      await put(tester, own: true, month: of('b', const Color(0xFF7FC0FA)));
      gate.complete();
      for (var i = 0; i < 200 && heard.isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 50));
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    });
    final look = hand.debugScene!.planets.single.look;
    expect(look.color, const Color(0xFF7FC0FA));
    expect(hand.debugPainter!.art.world(look), isNotNull);
  });

  test('a planet all behind another cannot be tapped', () {
    final s = PlanetsScene(sampleMonth())..fit(390, 844);
    for (var i = 0; i < 360; i++) {
      s.step(1 / 60);
    }
    var hidden = 0;
    for (var i = 0; i < 20000; i++) {
      s.turn(.02, .003);
      s.step(1 / 60);
      for (final b in s.planets) {
        final c = s.project(b.at), r = b.r * s.lens / c.$3;
        final covered = s.planets.any((a) {
          final f = s.project(a.at);
          return a != b &&
              f.$3 < c.$3 &&
              (Offset(f.$1, f.$2) - Offset(c.$1, c.$2)).distance + r <
                  a.r * s.lens / f.$3 * .98;
        });
        if (!covered) continue;
        hidden++;
        expect(s.hit(c.$1, c.$2), isNot('c:${b.cat.id}'));
      }
    }
    expect(hidden, greaterThan(10));
  });

  group('the angle it is looked at from', () {
    /// How far from level the orbits are tipped towards the eye.
    double lean(PlanetsScene s) => math.asin(s.fw.y.clamp(-1, 1));

    void run(PlanetsScene s, double seconds) {
      for (var i = 0; i < seconds * 60; i++) {
        s.step(1 / 60);
      }
    }

    test('comes back after a finger, a pinch, a visit and a burst', () {
      final s = PlanetsScene(sampleMonth())..fit(390, 844);
      run(s, 8);
      final home = lean(s);
      expect(home, closeTo(kLean, .12));
      for (final (dx, dy) in [(.9, .5), (-1.4, -.6), (.2, -1.0)]) {
        s.held = true;
        for (var i = 0; i < 30; i++) {
          s.turn(dx / 30, dy / 30);
          s.step(1 / 60);
        }
        s.held = false;
        final left = lean(s);
        expect((left - home).abs(), greaterThan(.1));
        // For a moment it stays as it was left, then it goes gently.
        run(s, 1);
        expect(lean(s), closeTo(left, .02));
        var last = lean(s), most = 0.0;
        for (var i = 0; i < 480; i++) {
          s.step(1 / 60);
          most = math.max(most, (lean(s) - last).abs());
          last = lean(s);
        }
        expect(lean(s), closeTo(home, .06));
        expect(most, lessThan(.03));
      }
      s.pinch(.8);
      run(s, 4);
      expect(lean(s), closeTo(home, .06));
      s.visit('Food & Dining');
      run(s, 5);
      s.turn(.5, .7);
      run(s, 2);
      s.visit(null);
      run(s, 8);
      expect(lean(s), closeTo(home, .06));
      final b = PlanetsScene(sampleMonth(low: true), burst: true)
        ..fit(390, 844);
      run(b, 3.4 + 1.25 + 10);
      expect(b.gone, lessThan(.5));
      run(b, 8);
      expect(b.gone, 0);
      expect(lean(b), closeTo(kHoleLean, .06));
    });

    /// The most the camera tips and any planet moves in one frame.
    (double, double) most(PlanetsScene s, double seconds) {
      var tip = 0.0, move = 0.0;
      for (var i = 0; i < seconds * 60; i++) {
        final was = lean(s), at = {for (final p in s.planets) p: p.at};
        s.step(1 / 60);
        tip = math.max(tip, (lean(s) - was).abs());
        for (final p in s.planets) {
          if (at[p] case final o?) move = math.max(move, (p.at - o).length);
        }
      }
      return (tip, move);
    }

    test('is lower for the black hole, and reached without a jump', () {
      // Opened below zero with nothing to burst, it is there at once.
      final low = PlanetsScene(sampleMonth(low: true))..fit(390, 844);
      low.step(1 / 60);
      expect(lean(low), closeTo(kHoleLean, .06));
      run(low, 8);
      expect(lean(low), closeTo(kHoleLean, .06));

      // Pulled together at any moment after the burst.
      for (final after in [.3, 1.5, 2.4, 3.0, 6.0]) {
        final s = PlanetsScene(sampleMonth(low: true), burst: true)
          ..fit(390, 844);
        while (!s.blown || s.since < after) {
          s.step(1 / 60);
        }
        s.gather();
        final (tip, move) = most(s, 12);
        debugPrint(
          'PULL | $after | ${tip.toStringAsFixed(4)} | ${move.toStringAsFixed(3)}',
        );
        expect(tip, lessThan(.03));
        expect(move, lessThan(.12));
        expect(s.gone, 0);
        expect(lean(s), closeTo(kHoleLean, .06));
      }

      // To another month and back, and money coming in and going out.
      final s = PlanetsScene(sampleMonth(month: 11))..fit(390, 844);
      run(s, 8);
      expect(lean(s), closeTo(kLean, .12));
      for (final (month, angle) in [
        (sampleMonth(low: true), kHoleLean),
        (sampleMonth(), kLean),
        (sampleMonth(low: true), kHoleLean),
        (sampleMonth(month: 11), kLean),
      ]) {
        s.show(month);
        final (tip, _) = most(s, 10);
        debugPrint(
          'MONTH | $angle | ${tip.toStringAsFixed(4)} | ${lean(s).toStringAsFixed(3)}',
        );
        expect(tip, lessThan(.03));
        expect(lean(s), closeTo(angle, .06));
      }
    });

    test('below zero nothing jumps in a visit or under a finger', () {
      final s = PlanetsScene(sampleMonth(low: true))..fit(390, 844);
      run(s, 8);
      for (final id in ['Shopping', 'Education', Tag.smaller, 'Gifts']) {
        s.visit(id);
        final (_, there) = most(s, 6);
        // What is visited holds still for the camera.
        final p = s.planets.where((p) => p.cat.id == id).firstOrNull;
        if (p != null) {
          final c = s.project(p.at);
          expect(
            (Offset(c.$1, c.$2) - Offset(s.cx, s.cy)).distance,
            lessThan(60),
          );
        }
        s.visit(null);
        final (_, back) = most(s, 8);
        debugPrint(
          'VISIT | $id | ${there.toStringAsFixed(3)} | ${back.toStringAsFixed(3)}',
        );
        expect(there, lessThan(.15));
        expect(back, lessThan(.15));
        expect(lean(s), closeTo(kHoleLean, .06));
      }
      s.held = true;
      var move = 0.0;
      for (var i = 0; i < 60; i++) {
        s.turn(3 / 60, 1 / 60);
        move = math.max(move, most(s, 1 / 60).$2);
      }
      s.held = false;
      move = math.max(move, most(s, 10).$2);
      debugPrint('FINGER | ${move.toStringAsFixed(3)}');
      expect(move, lessThan(.2));
      expect(lean(s), closeTo(kHoleLean, .06));
    });

    testWidgets('and without motion, with one fade', (tester) async {
      await put(tester, still: true);
      await tester.pump(const Duration(milliseconds: 500));
      final s = hand.debugScene!, home = lean(s);
      await tester.dragFrom(const Offset(120, 500), const Offset(20, 90));
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump(const Duration(milliseconds: 500));
      expect(lean(s), closeTo(home, .01));
      expect(ticking(), 0);
    });
  });

  testWidgets('rests only when every name has found its place', (tester) async {
    await put(tester, rest: const Duration(seconds: 3));
    for (var i = 0; i < 60 * 20 && ticking() > 0; i++) {
      await tester.pump(const Duration(microseconds: 16667));
    }
    expect(ticking(), 0);
    // None stopped half way, and none half faded in or out.
    expect(hand.debugNames.settled, isTrue);
    await tester.tapAt(const Offset(60, 600));
    await pass(tester, 1);
    expect(ticking(), 1);
  });

  test('no plain white ice beside the star in a close-up', () {
    for (final id in ['Food & Dining', 'Shopping', 'Transport']) {
      final s = PlanetsScene(sampleMonth())..fit(390, 844);
      for (var i = 0; i < 360; i++) {
        s.step(1 / 60);
      }
      final before = s.rocks.where((r) => r.shown > .5).length;
      s.visit(id);
      for (var i = 0; i < 1800; i++) {
        s.step(1 / 60);
        if (s.close < .97) continue;
        final m = s.project(V3.zero), star = s.starR * s.lens / m.$3;
        for (final r in s.rocks.where((r) => r.shown > .1)) {
          final c = s.project(V3(r.x, r.y, r.z));
          expect(
            (Offset(c.$1, c.$2) - Offset(m.$1, m.$2)).distance,
            greaterThan(star * 1.4),
          );
        }
      }
      s.visit(null);
      for (var i = 0; i < 360; i++) {
        s.step(1 / 60);
      }
      expect(s.rocks.where((r) => r.shown > .5).length, before);
    }
  });

  group('turning with the phone', () {
    PlanetsScene at(Offset tilt, {double seconds = 6}) {
      final s = PlanetsScene(sampleMonth())
        ..fit(390, 844)
        ..drifts = false;
      for (var i = 0; i < seconds * 60; i++) {
        if (i == 240) s.tilt = tilt;
        s.step(1 / 60);
      }
      return s;
    }

    test('moves the view a little, about what is in the middle', () {
      final flat = at(Offset.zero), side = at(const Offset(1, 0));
      double x(PlanetsScene s, Planet p) => s.project(p.at).$1;
      final moved = [
        for (final (i, p) in flat.planets.indexed)
          (x(flat, p) - x(side, side.planets[i])).abs(),
      ];
      expect(moved.reduce((a, b) => a > b ? a : b), inInclusiveRange(3, 40));
      final star = side.project(V3.zero);
      expect(star.$1, closeTo(195, .01));
      expect(
        (side.starR, side.planets.first.r),
        (flat.starR, flat.planets.first.r),
      );
      // Level again, nothing is left of it.
      side.tilt = Offset.zero;
      flat.tilt = Offset.zero;
      for (var i = 0; i < 240; i++) {
        side.step(1 / 60);
        flat.step(1 / 60);
      }
      for (final (i, p) in flat.planets.indexed) {
        expect(x(side, side.planets[i]), closeTo(x(flat, p), .05));
      }
    });

    test('a hand that shakes does not make the names tremble', () {
      // Readings fifteen times a second, never quite the same.
      final names = <double>[];
      for (final shakes in [false, true]) {
        final s = PlanetsScene(sampleMonth())..fit(390, 844);
        final board = NameBoard();
        final sizes = {
          for (final c in s.month.categories)
            'c:${c.id}': Size(c.name.length * 7.2 + 12, 38),
        };
        final was = <String, List<Offset>>{};
        var back = 0.0;
        for (var i = 0; i < 1200; i++) {
          if (shakes && i % 4 == 0) {
            s.tilt = Offset(
              .5 * (rnd(i) - .5) * .12,
              .5 * (rnd(i + 9) - .5) * .12,
            );
          }
          s.step(1 / 60);
          s.fit(390, 844);
          board.keepUp(s, sizes);
          if (i < 480) continue;
          for (final k in sizes.keys) {
            final n = board[k];
            if (n == null || n.opacity < .95) {
              was.remove(k);
              continue;
            }
            final path = was[k] ??= [];
            path.add(n.at);
            if (path.length < 3) continue;
            // Going one way and back again within two frames is a tremble.
            final a = path[path.length - 2] - path[path.length - 3];
            final b = path.last - path[path.length - 2];
            if (a.dx * b.dx < 0) {
              final t = a.dx.abs() < b.dx.abs() ? a.dx.abs() : b.dx.abs();
              if (t > back) back = t;
            }
          }
        }
        names.add(back);
      }
      debugPrint('largest step back of a name: still $names');
      // Under a third of a pixel on a phone with three to the point.
      expect(names.last, lessThan(.11));
    });
  });

  testWidgets('nothing is tapped behind "Lighting the star"', (tester) async {
    await put(tester);
    await pass(tester, 6);
    // Painting waits, so that it is looked at while it goes on.
    final was = PlanetArt.debugKeep!, gate = Completer<void>();
    addTearDown(() => PlanetArt.debugKeep = was);
    PlanetArt.debugKeep = (name, paint) =>
        gate.future.then((_) => was(name, paint));
    await tester.runAsync(() async {
      await art.remember();
      await art.debugLose();
      life(tester, away);
      life(tester, back);
      for (var i = 0; i < 300; i++) {
        await tester.pump(const Duration(milliseconds: 10));
        if (find.text('Lighting the star').evaluate().isNotEmpty) break;
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
    });
    expect(find.text('Lighting the star'), findsOneWidget);
    for (var y = 100.0; y < 640; y += 60) {
      for (var x = 40.0; x < 380; x += 60) {
        await tester.tapAt(Offset(x, y));
      }
    }
    expect(heard, isEmpty);
    gate.complete();
    await tester.runAsync(() async {
      for (var i = 0; i < 300; i++) {
        await tester.pump(const Duration(milliseconds: 50));
        if (find.text('Lighting the star').evaluate().isEmpty) break;
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    });
    expect(find.text('Lighting the star'), findsNothing);
    await tester.tapAt(const Offset(60, 600));
    await pass(tester, 5);
    await tester.tapAt(tester.getCenter(find.text('Food & Dining')));
    expect(heard, ['close-up Food & Dining']);
  });

  test('what the star or the hole hides cannot be tapped', () {
    for (final low in [false, true]) {
      final s = PlanetsScene(sampleMonth(low: low))..fit(390, 844);
      var hidden = 0;
      for (var i = 0; i < 360; i++) {
        s.step(1 / 60);
      }
      for (var i = 0; i < 4000; i++) {
        s.turn(.02, .003);
        s.step(1 / 60);
        for (final p in s.planets) {
          if (!s.behindStar(p.at, p.r)) continue;
          hidden++;
          final c = s.project(p.at);
          expect(s.hit(c.$1, c.$2), isNot('c:${p.cat.id}'));
        }
      }
      expect(hidden, greaterThan(20), reason: 'below zero: $low');
    }
  });
}
