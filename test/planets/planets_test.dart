import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:expense_tracker/planets/planets_names.dart';
import 'package:expense_tracker/planets/planets_pace.dart';
import 'package:expense_tracker/planets/planets_paint.dart';
import 'package:expense_tracker/planets/planets_scene.dart';
import 'package:expense_tracker/planets/planets_view.dart';

import 'harness.dart';
import 'sample.dart';

const _phone = Size(390, 844);

List<PlanetCategory> _many(int n, [double Function(int i)? amount]) => [
  for (var i = 0; i < n; i++)
    PlanetCategory(
      id: 'c$i',
      name: 'Category $i',
      color: Color(0xFF000000 | (0x556677 * (i + 3)) & 0xFFFFFF),
      amount: amount?.call(i) ?? 100.0 + i * 37,
    ),
];
PlanetsMonth _of(
  List<PlanetCategory> c, {
  double balance = 5000,
  String key = 'm',
  int? day,
}) => PlanetsMonth(key: key, balance: balance, categories: c, day: day);

/// Steps a scene and its names without drawing, as the view does each frame.
class _Run {
  _Run(PlanetsMonth m, {bool burst = false})
    : scene = PlanetsScene(m, burst: burst) {
    scene.fit(_phone.width, _phone.height);
  }
  final PlanetsScene scene;
  final board = NameBoard();

  Map<String, Size> get sizes => {
    for (final c in scene.month.categories)
      'c:${c.id}': Size(c.name.length * 7.2 + 12, 38),
    for (final b in scene.month.bills)
      'b:${b.id}': Size(b.name.length * 7.2 + 12, 38),
    Tag.smaller: const Size(70, 38),
  };
  void frame([double dt = 1 / 60]) {
    scene.step(dt);
    scene.fit(_phone.width, _phone.height);
    board.keepUp(scene, sizes);
  }

  void run(double seconds) {
    for (var i = 0; i < seconds * 60; i++) {
      frame();
    }
  }
}

FrameTiming _frame(int ms) => FrameTiming(
  vsyncStart: ms * 1000,
  buildStart: ms * 1000,
  buildFinish: ms * 1000 + 2000,
  rasterStart: ms * 1000 + 2000,
  rasterFinish: ms * 1000 + 9000,
  rasterFinishWallTime: ms * 1000 + 9000,
);

void main() {
  late PlanetArt art;
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadFont();
    keepPictures();
    // not in a test of its own: another part of a split run has its own first
    art = await PlanetArt.load({
      ...PlanetsScene.looksFor(sampleMonth()),
      ...PlanetsScene.looksFor(sampleMonth(month: 11)),
    });
  });

  group('money', () {
    test('rupees are grouped the Indian way', () {
      expect(planetRupees(1), '₹1');
      expect(planetRupees(8200), '₹8,200');
      expect(planetRupees(9999999), '₹99,99,999');
      expect(planetRupees(-8250), '−₹8,250');
    });

    test('nine biggest are planets, a category keeps its orbit next month', () {
      final s = PlanetsScene(sampleMonth());
      final before = {for (final p in s.planets) p.cat.id: p.slot};
      expect(before.length, 9);
      expect(s.belt.map((b) => b.cat.id), [
        'Coffee',
        'Laundry',
        'Parking',
        'Donations',
        'Stationery',
      ]);
      s.show(sampleMonth(month: 11));
      for (var i = 0; i < 70; i++) {
        s.step(1 / 60);
      }
      expect(s.month.key, '2026-11');
      expect({for (final p in s.planets) p.cat.id: p.slot}, before);
    });

    test('one that moves up takes a freed orbit, the others stay', () {
      final a = _many(12, (i) => 1000.0 - i * 10), s = PlanetsScene(_of(a));
      final b = [
        for (final c in a)
          c.id == 'c4'
              ? PlanetCategory(
                  id: c.id,
                  name: c.name,
                  color: c.color,
                  amount: 1,
                )
              : (c.id == 'c11'
                    ? PlanetCategory(
                        id: c.id,
                        name: c.name,
                        color: c.color,
                        amount: 5000,
                      )
                    : c),
      ];
      s.show(_of(b));
      expect(s.planets.firstWhere((p) => p.cat.id == 'c11').slot, 4);
      expect(s.planets.firstWhere((p) => p.cat.id == 'c7').slot, 7);
    });

    test('nothing, one and forty categories, from ₹1 to ₹99,99,999', () {
      for (final c in [
        <PlanetCategory>[],
        _many(1, (_) => 1),
        _many(1, (_) => 9999999),
        _many(9, (_) => 0),
        _many(40),
        _many(40, (i) => i.isEven ? 1 : 9999999),
        _many(40, (_) => 9999999),
      ]) {
        for (final balance in [0.0, 1.0, 9999999.0, -9999999.0]) {
          final r = _Run(_of(c, balance: balance), burst: balance < 0)..run(6);
          expect(
            r.scene.planets.length,
            math.min(9, c.where((c) => c.amount > 0).length),
          );
          expect(r.scene.rocks.length, lessThanOrEqualTo(380));
          for (final p in r.scene.planets) {
            expect(p.r, inInclusiveRange(.039, .46), reason: '${p.cat.amount}');
            expect(p.at.length.isFinite, isTrue);
          }
          // every smaller category has at least one object of its own
          for (final b in r.scene.belt) {
            expect(
              r.scene.rocks.where((k) => k.of == b && k.shown > .5),
              isNotEmpty,
              reason: '${c.length} ${b.cat.name}',
            );
          }
        }
      }
    });

    test(
      'the planets grow with the days, and a day never changes who is a planet',
      () {
        final s = PlanetsScene(sampleMonth(day: 1));
        double size() => s.planets.fold(0, (a, p) => a + p.r);
        var last = 0.0;
        for (final d in [1, 6, 12, 18, 23]) {
          s.show(sampleMonth(day: d));
          for (var i = 0; i < 240; i++) {
            s.step(1 / 60);
          }
          expect(size(), greaterThan(last));
          expect(s.planets.length, 9);
          expect(
            s.flights,
            isEmpty,
            reason: 'only new money flies, not a moved slider',
          );
          last = size();
        }
        s.show(sampleMonth());
        expect(s.planets.length, 9);
      },
    );

    test('new money flies from the star to its category', () {
      final s = PlanetsScene(sampleMonth());
      final c = [
        for (final c in december)
          c.id == 'Health'
              ? PlanetCategory(
                  id: c.id,
                  name: c.name,
                  color: c.color,
                  amount: c.amount + 500,
                )
              : c,
      ];
      s.show(PlanetsMonth(key: '2026-12', balance: 71950, categories: c));
      expect(s.flights.single.id, 'Health');
    });
  });

  group('below zero', () {
    test('bursts once, throws the planets out and calls them back', () {
      var told = 0;
      final r = _Run(sampleMonth(low: true), burst: true);
      var back = 0;
      r.scene.onBurst = () => told++;
      r.scene.onGathered = () => back++;
      r.run(4.5);
      expect(r.scene.blown, isFalse);
      r.run(2);
      expect((r.scene.blown, told), (true, 1));
      expect(
        r.scene.planets.map((p) => p.at.length).reduce(math.max),
        greaterThan(2.5),
      );
      r.run(18);
      expect((told, back), (1, 1));
      expect(r.scene.gone, 0);
      for (final p in r.scene.planets) {
        expect(
          p.at.length,
          greaterThan(2.3),
          reason: 'clear of the glowing disk',
        );
        expect(p.at.length, lessThan(3.6));
      }
    });

    test('without the burst it is a black hole from the start, and heals', () {
      final r = _Run(sampleMonth(low: true))..run(1);
      expect((r.scene.hole, r.scene.blown, r.scene.starR), (1, false, 0));
      r.scene.show(sampleMonth());
      r.run(4);
      expect(r.scene.hole, 0);
      expect(r.scene.starR, greaterThan(.7));
    });
  });

  group('names', () {
    // The user saw names blink and jump on the phone.
    test('do not jump while turning at a steady hand speed', () {
      final r = _Run(sampleMonth())..run(8);
      final was = <String, Offset>{};
      var fades = 0, worst = 0.0;
      final shown = <String>{};
      for (var i = 0; i < 480; i++) {
        r.scene.turn(.9 / 60, .12 / 60);
        r.frame();
        for (final k in r.sizes.keys) {
          final n = r.board[k];
          if (n == null || n.opacity < .3) {
            if (shown.remove(k)) fades++;
            was.remove(k);
            continue;
          }
          shown.add(k);
          if (was[k] case final o?) {
            worst = math.max(worst, (n.at - o).distance);
          }
          was[k] = n.at;
        }
      }
      debugPrint(
        'largest step of a name in one frame: ${worst.toStringAsFixed(1)} px, $fades faded out in 8 s',
      );
      expect(worst, lessThan(22));
      expect(fades, lessThan(20));
    });

    test('do not fade while the month plays', () {
      final r = _Run(sampleMonth())..run(8);
      r.scene.drifts = false;
      final start = {
        for (final p in r.scene.planets)
          if (r.board['c:${p.cat.id}']!.opacity > .95) 'c:${p.cat.id}',
      };
      expect(start.length, greaterThan(5));
      var least = 1.0;
      for (var d = 1; d <= 24; d++) {
        r.scene.show(sampleMonth(day: d == 24 ? null : d));
        for (var i = 0; i < 12; i++) {
          r.frame();
          for (final k in start) {
            least = math.min(least, r.board[k]!.opacity);
          }
        }
      }
      expect(least, greaterThan(.9));
    });

    test('never stay on top of each other', () {
      for (final m in [
        sampleMonth(),
        sampleMonth(month: 11),
        _of(_many(40)),
        sampleMonth(low: true),
      ]) {
        final r = _Run(m)..run(9), since = <String, int>{};
        var longest = 0, pair = '';
        for (var f = 0; f < 1200; f++) {
          r.frame();
          final up = [
            for (final k in r.sizes.keys)
              if (r.board[k] case final n? when n.opacity > .5) n,
          ];
          expect(up.length, greaterThan(4));
          for (final a in up) {
            for (final b in up) {
              if (a.key.compareTo(b.key) >= 0) continue;
              // more than the clear edge round the letters
              final k = '${a.key} ${b.key}',
                  x = a.halfW + b.halfW - (a.at.dx - b.at.dx).abs(),
                  y = a.halfH + b.halfH - (a.at.dy - b.at.dy).abs();
              final n = since[k] = x > 14 && y > 11 ? (since[k] ?? 0) + 1 : 0;
              if (n > longest) {
                longest = n;
                pair = k;
              }
            }
          }
        }
        debugPrint(
          '${m.categories.length} categories: longest touch $longest frames ($pair)',
        );
        expect(longest, lessThan(45), reason: pair);
      }
    });
  });

  group('bills', () {
    test(
      'count their days from the day that is shown, and are farther away on an earlier one',
      () {
        final s = PlanetsScene(sampleMonth());
        double far(int i) => math.sqrt(
          math.pow(s.comets[i].at.x, 2) + math.pow(s.comets[i].at.z, 2),
        );
        void stand(int? day) {
          s.show(sampleMonth(day: day));
          for (var i = 0; i < 300; i++) {
            s.step(1 / 60);
          }
        }

        String when(PlanetsMonth m, int i) => m.whenDue(m.bills[i]);
        stand(null);
        expect(
          [for (var i = 0; i < 3; i++) when(s.month, i)],
          ['2 days', '4 days', '6 days'],
        );
        final now = [for (var i = 0; i < 3; i++) far(i)];
        expect(now, [
          closeTo(4.22, .01),
          closeTo(4.54, .01),
          closeTo(4.86, .01),
        ]);
        stand(9);
        expect(
          [for (var i = 0; i < 3; i++) when(s.month, i)],
          ['17 days', '19 days', '21 days'],
        );
        expect(far(0), closeTo(5.02, .01));
        stand(23);
        expect(when(s.month, 0), '3 days');
        expect(far(0), closeTo(4.38, .01));
        // playing on never moves one at once
        for (var d = 1, last = far(0); d <= 24; d++) {
          s.show(sampleMonth(day: d));
          for (var i = 0; i < 12; i++) {
            s.step(1 / 60);
            if (d > 1) expect((far(0) - last).abs(), lessThan(.09));
            last = far(0);
          }
        }
      },
    );

    test('tomorrow, today and overdue', () {
      PlanetBill due(int days) =>
          PlanetBill(id: '$days', name: 'Bill', daysLeft: days, amount: 100);
      final m = sampleMonth(bills: [due(1), due(0), due(-1), due(-40)]);
      expect(
        [for (final b in m.bills) m.whenDue(b)],
        ['Tomorrow', 'Today', 'Overdue', 'Overdue'],
      );
      final s = PlanetsScene(m, still: true);
      expect(
        {for (final c in s.comets) c.bill.daysLeft: c.warm},
        {-40: 1, -1: 1, 0: 0, 1: 0},
      );
      // the same without amounts for each day
      final plain = PlanetsScene(
        PlanetsMonth(
          key: 'm',
          balance: 1,
          today: 24,
          categories: _many(3),
          bills: [due(-1), due(2)],
        ),
      );
      for (var i = 0; i < 600; i++) {
        plain.step(1 / 60);
      }
      expect([for (final c in plain.comets) c.warm], [1, 0]);
      expect(
        [
          for (final c in plain.comets)
            math.sqrt(c.at.x * c.at.x + c.at.z * c.at.z),
        ],
        [closeTo(3.9, .01), closeTo(4.22, .01)],
      );
      // an app that does not say what today is gets the days it sent
      expect(
        PlanetsMonth(
          key: 'm',
          balance: 1,
          day: 3,
          bills: [due(5)],
        ).whenDue(due(5)),
        '5 days',
      );
    });

    test(
      'one that is paid, or a category that is deleted, while visited is left',
      () {
        final s = PlanetsScene(sampleMonth());
        void run() {
          for (var i = 0; i < 240; i++) {
            s.step(1 / 60);
          }
        }

        run();
        s.visit(PlanetsScene.billKey('card'));
        run();
        expect(s.close, greaterThan(.95));
        s.show(sampleMonth(bills: sampleBills.take(1).toList()));
        expect(s.focus, isNull);
        run();
        s.visit('Coffee');
        run();
        s.show(
          PlanetsMonth(
            key: '2026-12',
            balance: 72450,
            categories: [
              for (final c in december)
                if (c.id != 'Coffee') c,
            ],
          ),
        );
        expect(s.focus, isNull);
        run();
        s.visit('no such thing');
        expect(s.focus, isNull);
      },
    );
  });

  group('visiting', () {
    final places = {
      for (final c in december) c.id: c.id,
      for (final b in sampleBills) b.name: PlanetsScene.billKey(b.id),
      'the belt': Tag.smaller,
    };

    /// Where everything on the screen is and how large.
    Map<String, (double, double, double)> all(PlanetsScene s) {
      (double, double, double) of(V3 at, double r) {
        final c = s.project(at);
        return (c.$1, c.$2, r * s.lens / c.$3);
      }

      return {
        for (final p in s.planets) p.cat.id: of(p.at, p.r),
        for (final c in s.comets)
          'bill ${c.bill.id}': of(
            c.at,
            c.r * mix(1 - s.close, 1, math.min(1, c.near * 3)),
          ),
        for (final r in s.rocks)
          if (r.shown > .05)
            'rock ${r.id}': of(V3(r.x, r.y, r.z), r.wide * r.shown),
        'star': of(V3.zero, s.starR),
      };
    }

    test('nothing jumps on the way in, out, or from one place to the next', () {
      final worst = <String, double>{}, what = <String, String>{};
      final list = places.entries.toList();
      for (var n = 0; n < list.length; n++) {
        final s = PlanetsScene(sampleMonth())..fit(_phone.width, _phone.height);
        for (var i = 0; i < 360; i++) {
          s.step(1 / 60);
        }
        for (final (leg, to) in [
          ('to', list[n].value),
          ('on from', list[(n + 5) % list.length].value),
          ('home from', null),
        ]) {
          s.visit(to);
          var last = all(s), before = <String, Offset>{};
          // In steps of an eighth of a frame: what is only fast becomes small,
          // and what jumps does not.
          for (var f = 0; f < 240 * 8; f++) {
            s.step(1 / 480);
            s.fit(_phone.width, _phone.height);
            final now = all(s), moved = <String, Offset>{};
            for (final MapEntry(:key, value: a) in now.entries) {
              final b = last[key];
              // what is under a third of a pixel is not drawn
              if (b == null ||
                  (a.$3 < .3 && b.$3 < .3) ||
                  a.$1 < -40 ||
                  a.$1 > 430 ||
                  a.$2 < -40 ||
                  a.$2 > 884) {
                continue;
              }
              // it may move fast, but its speed may not change at once
              final v = moved[key] = Offset(a.$1 - b.$1, a.$2 - b.$2),
                  had = before[key];
              if (had == null && f > 0) continue;
              final d = math.max(
                (v - (had ?? Offset.zero)).distance,
                (a.$3 - b.$3).abs() * .6,
              );
              if (d > (worst[leg] ?? 0)) {
                worst[leg] = d;
                what[leg] =
                    '$key of ${a.$3.toStringAsFixed(1)} px moving ${v.distance.toStringAsFixed(0)} px, ${list[n].key}, frame ${f / 8}, depth ${(s.project(s.planets.where((p) => p.cat.id == key).firstOrNull?.at ?? V3.zero).$3 / s.far).toStringAsFixed(2)}';
              }
            }
            last = now;
            before = moved;
          }
        }
      }
      for (final leg in worst.keys) {
        debugPrint(
          'largest change of speed in an eighth of a frame, $leg: ${worst[leg]!.toStringAsFixed(1)} px (${what[leg]})',
        );
      }
      expect(worst.values.reduce(math.max), lessThan(3));
    });

    test('a comet can be tapped from above as well', () {
      final s = PlanetsScene(sampleMonth())..fit(_phone.width, _phone.height);
      for (var i = 0; i < 360; i++) {
        s.step(1 / 60);
      }
      s.visit(Tag.smaller);
      final tapped = <String>{};
      for (var i = 0; i < 6000; i++) {
        s.step(1 / 60);
        s.fit(_phone.width, _phone.height);
        for (final c in s.comets) {
          final p = s.project(c.at);
          if (s.hit(p.$1, p.$2) == 'b:${c.bill.id}') tapped.add(c.bill.id);
        }
      }
      expect(tapped, {'broadband', 'card', 'insurance'});
    });

    test('from above the whole belt is on the screen', () {
      for (final (size, top, bottom) in [
        (const Size(390, 844), 14.0, 179.0),
        (const Size(320, 640), 56.0, 190.0),
        (const Size(430, 932), 56.0, 190.0),
        (const Size(390, 844), 56.0, 190.0),
      ]) {
        final s = PlanetsScene(sampleMonth())
          ..top = top
          ..bottom = bottom
          ..fit(size.width, size.height);
        for (var i = 0; i < 360; i++) {
          s.step(1 / 60);
        }
        s.visit(Tag.smaller);
        for (var i = 0; i < 300; i++) {
          s.step(1 / 60);
        }
        for (var i = 0; i < 1200; i++) {
          s.step(1 / 60);
          s.fit(size.width, size.height);
          for (final r in s.rocks) {
            final c = s.project(V3(r.x, r.y, r.z));
            expect(c.$1, inInclusiveRange(0, size.width), reason: '$size');
            expect(
              c.$2,
              inInclusiveRange(top, size.height - bottom),
              reason: '$size',
            );
          }
        }
      }
    });
  });

  test(
    'steps down after two slow windows, not in the opening seconds or for one',
    () {
      final p = FramePace();
      int frames(double gap, int n) =>
          [for (var i = 0; i < n; i++) p.add(gap)].where((v) => v).length;
      expect(frames(40, 120), 0, reason: 'the first five seconds do not count');
      p.rest();
      frames(16, 320);
      expect(frames(40, 60), 0, reason: 'one slow window');
      expect(frames(16, 120), 0);
      expect(frames(40, 160), 1);
      expect(frames(40, 100), 0, reason: 'starts over after a step');
      p.rest();
      expect(frames(16.7, 5000), 0);
      expect(frames(400, 500), 0, reason: 'a pause is not slowness');
    },
  );

  group('pictures', () {
    testWidgets('what one frame costs the app itself', (tester) async {
      for (final (name, m, visit) in [
        ('overview', sampleMonth(), null),
        ('close-up', sampleMonth(), 'Shopping'),
        ('small category', sampleMonth(), 'Coffee'),
        ('bill', sampleMonth(), PlanetsScene.billKey('card')),
        ('burst', sampleMonth(low: true), null),
      ]) {
        {
          final r = _Run(m, burst: m.balance < 0)..run(5);
          r.scene.visit(visit);
          final p = ScenePainter(r.scene, art);
          final took = <int>[];
          for (var i = 0; i < 200; i++) {
            final w = Stopwatch()..start(), rec = ui.PictureRecorder();
            r.frame();
            p.paint(Canvas(rec), _phone, 3);
            rec.endRecording().dispose();
            took.add(w.elapsedMicroseconds);
          }
          took.sort();
          debugPrint(
            '$name: middle ${took[100] / 1000} ms, slowest tenth ${took[180] / 1000} ms, ${p.dotCount} dots',
          );
          p.dispose();
        }
      }
    });

    // On the phone the star's rim flickered: two layers at one depth.
    testWidgets(
      'the rim of the star changes only smoothly',
      skip: kPlanetPictures.isEmpty,
      (tester) async {
        await tester.runAsync(() async {
          final s = PlanetsScene(sampleMonth()), painter = ScenePainter(s, art);
          for (var i = 0; i < 480; i++) {
            s.step(1 / 60);
          }
          s.drifts = false;
          Future<ByteData> shot() async {
            final img = painter.picture(_phone, 1), b = await img.toByteData();
            img.dispose();
            return b!;
          }

          var last = await shot();
          final c = s.project(V3.zero), r = s.starR * s.lens / c.$3;
          var most = 0, sum = 0, n = 0, big = 0;
          for (var f = 0; f < 10; f++) {
            s.step(.016);
            final now = await shot();
            for (var a = 0; a < 720; a++) {
              for (final k in const [.94, .97, .985, 1.0, 1.015, 1.03, 1.08]) {
                final x = (c.$1 + math.cos(a * math.pi / 360) * r * k).round(),
                    y = (c.$2 + math.sin(a * math.pi / 360) * r * k).round(),
                    i = (y * 390 + x) * 4;
                for (var q = 0; q < 3; q++) {
                  final int d = (now.getUint8(i + q) - last.getUint8(i + q))
                      .abs();
                  most = math.max(most, d);
                  sum += d;
                  n++;
                  if (d > 40) big++;
                }
              }
            }
            last = now;
          }
          debugPrint(
            'rim: largest change $most of 255, mean ${(sum / n).toStringAsFixed(2)}, ${(big / n * 100).toStringAsFixed(2)}% above 40',
          );
          expect(sum / n, lessThan(3));
          expect(big / n, lessThan(.01));
          painter.dispose();
          s.dispose();
        });
      },
    );

    // The star's light reaches past the inner orbits. A planet that passes the
    // star's distance must not get it, or lose it, all in one frame.
    testWidgets(
      'no light jumps when a planet passes the distance of the star',
      skip: kPlanetPictures.isEmpty,
      (tester) async {
        await tester.runAsync(() async {
          for (final (id, visit) in [
            ('Shopping', true),
            ('Shopping', false),
            ('Food & Dining', false),
            ('Transport', true),
          ]) {
            final s = PlanetsScene(sampleMonth()),
                painter = ScenePainter(s, art);
            for (var i = 0; i < 360; i++) {
              s.step(1 / 60);
            }
            if (visit) s.visit(id);
            for (var i = 0; i < 360; i++) {
              s.step(1 / 60);
            }
            s.drifts = false;
            final p = s.planets.firstWhere((p) => p.cat.id == id);
            double ahead() => p.at.dot(s.fw);
            // to just before the two are equally far, whichever way is shorter
            s.turn(.002, 0);
            final a = ahead();
            s.step(0);
            final way = (ahead() - a) * a < 0 ? 1.0 : -1.0;
            for (var i = 0; i < 4000 && ahead().abs() > .02; i++) {
              s.turn(.002 * way, 0);
              s.step(0);
            }
            expect(ahead().abs(), lessThan(.03), reason: id);
            Future<ByteData> shot() async {
              final img = painter.picture(_phone, 1),
                  b = await img.toByteData();
              img.dispose();
              return b!;
            }

            var last = await shot();
            final ball = <double>[], ring = <double>[];
            var sign = ahead().sign, crossed = false;
            for (var f = 0; f < 24; f++) {
              s.turn(.002 * way, 0);
              s.step(0);
              if (ahead().sign != sign) crossed = true;
              sign = ahead().sign;
              final now = await shot(),
                  c = s.project(p.at),
                  r = p.r * s.lens / c.$3;
              var inside = 0, n1 = 0, outside = 0, n2 = 0;
              for (
                var y = math.max(0, c.$2 - r * 2).round();
                y < math.min(_phone.height, c.$2 + r * 2);
                y++
              ) {
                for (
                  var x = math.max(0, c.$1 - r * 2).round();
                  x < math.min(_phone.width, c.$1 + r * 2);
                  x++
                ) {
                  final d =
                          math.sqrt(
                            math.pow(x - c.$1, 2) + math.pow(y - c.$2, 2),
                          ) /
                          r,
                      i = (y * 390 + x) * 4;
                  var v = 0;
                  for (var q = 0; q < 3; q++) {
                    v += (now.getUint8(i + q) - last.getUint8(i + q)).abs();
                  }
                  if (d < .95) {
                    inside += v;
                    n1 += 3;
                  } else if (d > 1.05 && d < 2) {
                    outside += v;
                    n2 += 3;
                  }
                }
              }
              ball.add(inside / n1);
              ring.add(outside / n2);
              last = now;
            }
            expect(crossed, isTrue);
            (double, double) of(List<double> v) =>
                (([...v]..sort())[v.length ~/ 2], v.reduce(math.max));
            final (m1, x1) = of(ball);
            final (m2, x2) = of(ring);
            debugPrint(
              '$id${visit ? ' visited' : ''}: ball usual ${m1.toStringAsFixed(2)} most ${x1.toStringAsFixed(2)}, round it usual ${m2.toStringAsFixed(2)} most ${x2.toStringAsFixed(2)}',
            );
            expect(x1, lessThan(m1 * 1.6 + .4), reason: '$id, inside the ball');
            expect(x2, lessThan(m2 * 1.6 + .4), reason: '$id, round the ball');
            painter.dispose();
            s.dispose();
          }
        });
      },
    );

    late List<String> heard;
    late PlanetsController hand;
    Future<void> put(
      WidgetTester tester,
      PlanetsMonth m, {
      bool still = false,
      bool burst = false,
      PlanetsQuality q = PlanetsQuality.full,
      bool steps = true,
      bool on = true,
    }) async {
      await tester.pumpWidget(
        MediaQuery(
          data: MediaQueryData(size: _phone, disableAnimations: still),
          child: Directionality(
            textDirection: TextDirection.ltr,
            child: TickerMode(
              enabled: on,
              child: DefaultTextStyle(
                style: const TextStyle(fontFamily: 'Roboto'),
                child: PlanetsView(
                  month: m,
                  art: art,
                  playBurst: burst,
                  quality: q,
                  stepsDown: steps,
                  controller: hand,
                  onCloseUp: (v) => heard.add('close-up $v'),
                  onTapCategory: (v) => heard.add('category $v'),
                  onTapPayment: (c, p) => heard.add('payment $p'),
                  onTapBill: (v) => heard.add('bill $v'),
                  onTapBalance: () => heard.add('balance'),
                  onBurst: () => heard.add('burst'),
                  onQuality: (v) => heard.add('quality ${v.name}'),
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

    void phone(WidgetTester tester) {
      tester.view.physicalSize = _phone;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      heard = [];
      hand = PlanetsController();
    }

    Future<void> tapName(WidgetTester tester, String name) =>
        tester.tapAt(tester.getCenter(find.text(name)));

    testWidgets(
      'taps on a planet, its name, a moon, a bill, the star and space',
      (tester) async {
        phone(tester);
        await put(tester, sampleMonth());
        await pass(tester, 5);
        await tapName(tester, 'Food & Dining');
        expect(heard, ['close-up Food & Dining']);
        await pass(tester, 4);
        expect(hand.closeUp, 'Food & Dining');
        // it goes round the planet: when it stands in front
        for (
          var i = 0;
          i < 200 && (hand.debugNames['p:1']?.opacity ?? 0) < .9;
          i++
        ) {
          await pass(tester, .1);
        }
        await tapName(tester, 'Noodle Bar');
        expect(heard.last, 'payment Food & Dining/1');
        final middle = Offset(195, 14 + (844 - 14 - 179) * .3671);
        await tester.tapAt(middle);
        expect(heard.last, 'category Food & Dining');
        await tester.tapAt(const Offset(200, 640));
        expect(heard.last, 'close-up null');
        await pass(tester, 5);
        await tapName(tester, 'Card bill');
        expect(heard.last, 'close-up bill:card');
        expect(
          (
            PlanetsView.billOf(hand.closeUp),
            PlanetsView.billOf('Coffee'),
            PlanetsView.billOf(null),
          ),
          ('card', null, null),
        );
        await pass(tester, 4);
        await tester.tapAt(middle);
        expect(heard.last, 'bill card');
        await tester.tapAt(const Offset(200, 640));
        expect(heard.last, 'close-up null');
        await pass(tester, 6);
        // on the star, clear of every name
        final s = hand.debugScene!;
        final star =
            [
              for (var y = -30.0; y <= 30; y += 3)
                for (var x = -30.0; x <= 30; x += 3)
                  Offset(s.cx + x, s.project(V3.zero).$2 + y),
            ].firstWhere(
              (o) =>
                  tester
                      .widgetList(find.byType(Text))
                      .every(
                        (t) => !tester
                            .getRect(find.byWidget(t))
                            .inflate(12)
                            .contains(o),
                      ) &&
                  s.hit(o.dx, o.dy) == Tag.star,
            );
        await tester.tapAt(star);
        expect(heard.last, 'balance');
        await tapName(tester, '5 smaller');
        expect(heard.last, 'close-up *');
        await pass(tester, 3);
        hand.leave();
        await tester.pump();
        expect(heard.last, 'close-up null');
        expect(tester.takeException(), isNull);
      },
    );

    /// How many pixels change when [hide] takes something away.
    Future<int> pixelsOf(
      WidgetTester tester,
      void Function() hide,
      void Function() back,
    ) async => (await tester.runAsync(() async {
      Future<ByteData> shot() async {
        final img = hand.debugPainter!.picture(_phone, 1),
            b = await img.toByteData();
        img.dispose();
        return b!;
      }

      final whole = await shot();
      hide();
      final without = await shot();
      back();
      var n = 0;
      for (var i = 0; i < whole.lengthInBytes; i += 4) {
        if ((whole.getUint8(i) - without.getUint8(i)).abs() +
                (whole.getUint8(i + 1) - without.getUint8(i + 1)).abs() +
                (whole.getUint8(i + 2) - without.getUint8(i + 2)).abs() >
            30) {
          n++;
        }
      }
      return n;
    }))!;

    // The user tapped the belt and a bill and was shown nothing.
    testWidgets('a tap on a rock of each small category shows its rocks', (
      tester,
    ) async {
      phone(tester);
      for (final c in december.skip(9)) {
        for (final fromBelt in [true, false]) {
          await tester.pumpWidget(const SizedBox());
          heard.clear();
          await put(tester, sampleMonth());
          await pass(tester, 6);
          final s = hand.debugScene!;
          if (fromBelt) {
            await tapName(tester, '5 smaller');
            await pass(tester, 4);
          }
          // the one of its rocks that stands most clear of everything else
          Offset? at;
          for (final r in s.rocks.where(
            (r) => r.of.cat.id == c.id && r.shown > .5,
          )) {
            final p = s.project(V3(r.x, r.y, r.z)), o = Offset(p.$1, p.$2);
            if (o.dx > 4 &&
                o.dx < 386 &&
                o.dy > 20 &&
                o.dy < 640 &&
                s.hit(o.dx, o.dy) == 'c:${c.id}' &&
                hand.debugNames.hit(o) == null) {
              at = o;
            }
          }
          if (at == null) {
            // from the side its stretch can be behind names: its rocks are tapped from above
            expect(fromBelt, isFalse, reason: c.name);
            debugPrint(
              '${c.name}: no rock of it stands clear from the side at this moment',
            );
            continue;
          }
          await tester.tapAt(at);
          expect(heard.last, 'close-up ${c.id}');
          await pass(tester, 5);
          final all = s.rocks.where((r) => r.of.cat.id == c.id).toList(),
              n = hand.debugPainter!.drawn['c:${c.id}'] ?? 0;
          final pixels = await pixelsOf(tester, () {
            for (final r in all) {
              r.shown = 0;
            }
          }, () => s.step(0));
          debugPrint(
            '${c.name}${fromBelt ? ' from above' : ''}: $n of its ${all.length} objects drawn, $pixels pixels',
          );
          expect(
            n,
            greaterThanOrEqualTo((all.length * .7).ceil()),
            reason: c.name,
          );
          expect(pixels, greaterThan(300 + all.length * 60), reason: c.name);
          // its payments go round it, and at least one says its name
          expect(s.moons.length, c.latest.length);
          expect([
            for (final p in c.latest)
              if (tester.widgetList<Text>(find.text(p.name)).isNotEmpty) p.name,
          ], isNotEmpty);
          await tester.tapAt(at = Offset(s.cx, s.cy));
          expect(
            heard.last,
            anyOf(
              'category ${c.id}',
              'close-up null',
              startsWith('payment ${c.id}/'),
            ),
          );
        }
      }
    });

    testWidgets('a tap on each comet or its name shows its heart of ice', (
      tester,
    ) async {
      phone(tester);
      for (final b in sampleBills) {
        for (final byName in [true, false]) {
          await tester.pumpWidget(const SizedBox());
          heard.clear();
          await put(tester, sampleMonth());
          await pass(tester, 6);
          final s = hand.debugScene!,
              c = s.comets.firstWhere((c) => c.bill.id == b.id);
          Offset there() {
            final p = s.project(c.at);
            return Offset(p.$1, p.$2 + 6);
          }

          // the outer orbits are wider than the screen: until it is on it and
          // no rock is in front
          for (
            var i = 0;
            i < 300 &&
                (s.hit(there().dx, there().dy) != 'b:${b.id}' ||
                    hand.debugPainter!.drawn['b:${b.id}'] == null ||
                    there().dy < 30 ||
                    (byName &&
                        (hand.debugNames['b:${b.id}']?.opacity ?? 0) < .9));
            i++
          ) {
            s.turn(.03, 0);
            await tester.pump(const Duration(milliseconds: 100));
          }
          expect(
            c.r * s.lens / s.project(c.at).$3,
            inInclusiveRange(1.2, 5),
            reason: 'a small heart in the overview',
          );
          if (byName) {
            await tapName(tester, b.name);
          } else {
            await tester.tapAt(there());
          }
          expect(
            heard.last,
            'close-up bill:${b.id}',
            reason: '${b.name} ${byName ? 'by name' : 'itself'}',
          );
          await pass(tester, 5);
          final at = s.project(c.at),
              px = c.r * s.lens / at.$3,
              comets = s.comets;
          final pixels = await pixelsOf(
            tester,
            () => s.comets = const [],
            () => s.comets = comets,
          );
          debugPrint(
            '${b.name}: heart of ${px.toStringAsFixed(1)} px, $pixels pixels of it and its light',
          );
          expect(
            (Offset(at.$1, at.$2) - Offset(s.cx, s.cy)).distance,
            lessThan(12),
          );
          expect(px, greaterThan(18));
          expect(pixels, greaterThan(20000));
          expect(s.moons, isEmpty);
          await tester.tapAt(Offset(at.$1, at.$2));
          expect(heard.last, 'bill ${b.id}');
        }
      }
    });

    testWidgets(
      'names on the 9th of December, and no bills in a month that is over',
      (tester) async {
        phone(tester);
        await put(tester, sampleMonth(day: 9));
        await pass(tester, 6);
        expect(find.text('17 days'), findsOneWidget);
        expect(find.text('19 days'), findsOneWidget);
        expect(find.text('21 days'), findsOneWidget);
        expect(
          tester.getCenter(find.text('Broadband')).dy,
          inInclusiveRange(14, 665),
        );
        await put(tester, sampleMonth(day: 23));
        await pass(tester, 1);
        expect(find.text('3 days'), findsOneWidget);
        await put(tester, sampleMonth(month: 11));
        await pass(tester, 6);
        for (final b in sampleBills) {
          expect(find.text(b.name), findsNothing);
        }
        expect(hand.debugScene!.comets, isEmpty);
        expect(
          hand.debugPainter!.drawn.keys.where((k) => k.startsWith('b:')),
          isEmpty,
        );
        hand.visit(PlanetsView.billKey('card'));
        expect(hand.closeUp, isNull);
        expect(heard, isEmpty);
      },
    );

    testWidgets(
      'no picture jumps while a close-up is left',
      skip: kPlanetPictures.isEmpty,
      (tester) async {
        await tester.runAsync(() async {
          for (final from in [
            'Coffee',
            'Laundry',
            PlanetsScene.billKey('card'),
            'Shopping',
            Tag.smaller,
          ]) {
            final s = PlanetsScene(sampleMonth()),
                painter = ScenePainter(s, art);
            for (var i = 0; i < 360; i++) {
              s.step(1 / 60);
            }
            s.visit(from);
            for (var i = 0; i < 360; i++) {
              s.step(1 / 60);
            }
            Future<ByteData> shot() async {
              final img = painter.picture(_phone, .5),
                  b = await img.toByteData();
              img.dispose();
              return b!;
            }

            var last = await shot();
            s.visit(null);
            final change = <double>[];
            for (var f = 0; f < 150; f++) {
              s.step(1 / 60);
              final now = await shot();
              var sum = 0;
              for (var i = 0; i < now.lengthInBytes; i++) {
                sum += (now.getUint8(i) - last.getUint8(i)).abs();
              }
              change.add(sum / now.lengthInBytes);
              last = now;
            }
            // one frame may not differ far more than the ones round it
            var worst = 0.0, at = 0;
            for (var i = 0; i < change.length; i++) {
              final round = [
                for (
                  var k = math.max(0, i - 3);
                  k < math.min(change.length, i + 4);
                  k++
                )
                  if (k != i) change[k],
              ]..sort();
              final over = change[i] - round[round.length ~/ 2];
              if (over > worst) {
                worst = over;
                at = i;
              }
            }
            debugPrint(
              'leaving $from: first frame ${change.first.toStringAsFixed(2)}, most ${change.reduce(math.max).toStringAsFixed(2)}, largest jump ${worst.toStringAsFixed(2)} of 255 at frame $at',
            );
            expect(worst, lessThan(1.6), reason: from);
            painter.dispose();
            s.dispose();
          }
        });
      },
    );

    testWidgets('pictures lost in the background are painted again', (
      tester,
    ) async {
      phone(tester);
      // drawing in software is slow enough to step down
      await put(tester, sampleMonth(), steps: false);
      await pass(tester, 6);
      Future<(double, List<int>)> look() async =>
          (await tester.runAsync(() async {
            final img = hand.debugPainter!.picture(_phone, 1),
                b = (await img.toByteData())!.buffer.asUint8List();
            img.dispose();
            return (b.fold(0, (a, v) => a + v) / b.length, b.toList());
          }))!;
      final s = hand.debugScene!;
      s.held = true;
      final before = await look();
      await tester.runAsync(() async {
        await art.remember();
        expect(await art.heal(), isFalse, reason: 'nothing was lost');
        await art.debugLose();
      });
      expect(
        (await look()).$1,
        lessThan(before.$1 - 3),
        reason: 'what a lost picture looks like',
      );
      for (final s in [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(s);
      }
      var lighting = false;
      await tester.runAsync(() async {
        for (final s in [
          AppLifecycleState.hidden,
          AppLifecycleState.inactive,
          AppLifecycleState.resumed,
        ]) {
          tester.binding.handleAppLifecycleStateChanged(s);
        }
        for (
          var i = 0;
          i < 600 &&
              !(lighting && find.text('Lighting the star').evaluate().isEmpty);
          i++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
          await tester.pump(const Duration(milliseconds: 50));
          if (find.text('Lighting the star').evaluate().isNotEmpty) {
            lighting = true;
          }
        }
      });
      expect(lighting, isTrue);
      final after = await look();
      expect(after.$1, closeTo(before.$1, 2.5));
      expect(heard, isEmpty);
      expect(tester.takeException(), isNull);
    }, timeout: const Timeout(Duration(minutes: 9)));

    testWidgets('a drag turns it and goes on turning, and is no tap', (
      tester,
    ) async {
      phone(tester);
      await put(tester, sampleMonth());
      await pass(tester, 5);
      final before = tester.getCenter(find.text('Shopping'));
      await tester.flingFrom(
        const Offset(120, 330),
        const Offset(140, 10),
        900,
      );
      await tester.pump();
      final after = tester.getCenter(find.text('Shopping'));
      expect((after - before).distance, greaterThan(20));
      await pass(tester, .3);
      expect(
        (tester.getCenter(find.text('Shopping')) - after).distance,
        greaterThan(8),
      );
      expect(heard, isEmpty);
    });

    Future<void> pinch(WidgetTester tester, double from, double to) async {
      final a = await tester.startGesture(Offset(195 - from, 330)),
          b = await tester.startGesture(Offset(195 + from, 330));
      for (var i = 1; i <= 10; i++) {
        final d = from + (to - from) * i / 10;
        await a.moveTo(Offset(195 - d, 330));
        await b.moveTo(Offset(195 + d, 330));
        await tester.pump(const Duration(milliseconds: 16));
      }
      await a.up();
      await tester.pump(const Duration(milliseconds: 16));
      await b.up();
      await tester.pump(const Duration(milliseconds: 16));
    }

    double spread(WidgetTester tester) =>
        (tester.getCenter(find.text('Health')) -
                tester.getCenter(find.text('Education')))
            .distance;

    testWidgets('a pinch zooms and never visits or leaves a planet', (
      tester,
    ) async {
      phone(tester);
      await put(tester, sampleMonth());
      await pass(tester, 5);
      final far = spread(tester);
      await pinch(tester, 40, 90);
      expect(spread(tester), greaterThan(far * 1.2));
      await pinch(tester, 90, 40);
      await pinch(tester, 5, 3);
      expect(heard, isEmpty);
      expect(hand.closeUp, isNull);
      hand.visit('Transport');
      await pass(tester, 4);
      heard.clear();
      await pinch(tester, 40, 110);
      await pinch(tester, 110, 40);
      await pinch(tester, 60, 60);
      expect(heard, isEmpty);
      expect(hand.closeUp, 'Transport');
      hand.leave();
      await pass(tester, 5);
      expect(heard, ['close-up null']);
    });

    testWidgets('another month is flown to, and its names are there after', (
      tester,
    ) async {
      phone(tester);
      await put(tester, sampleMonth());
      await pass(tester, 5);
      expect(find.text('₹8,200'), findsOneWidget);
      await put(tester, sampleMonth(month: 11));
      await pass(tester, .5);
      expect(find.text('₹8,200'), findsOneWidget);
      await pass(tester, 1);
      expect(find.text('₹9,640'), findsOneWidget);
    });

    testWidgets(
      'playing the days keeps every name and only changes its amount',
      (tester) async {
        phone(tester);
        await put(tester, sampleMonth());
        await pass(tester, 5);
        final was = tester.element(find.text('Health'));
        for (var d = 1; d < 24; d++) {
          await put(tester, sampleMonth(day: d));
          await tester.pump(const Duration(milliseconds: 100));
          expect(tester.element(find.text('Health')), same(was));
        }
        expect(heard, isEmpty);
      },
    );

    testWidgets(
      'without motion nothing ticks, a visit fades, a drag still turns',
      (tester) async {
        phone(tester);
        await put(tester, sampleMonth(low: true), still: true, burst: true);
        await tester.pump(const Duration(milliseconds: 500));
        expect(tester.binding.transientCallbackCount, 0);
        await put(tester, sampleMonth(), still: true);
        await tester.pump(const Duration(milliseconds: 500));
        expect(tester.binding.transientCallbackCount, 0);
        final before = tester.getCenter(find.text('Shopping'));
        // a finger on it, slowly
        await tester.dragFrom(const Offset(120, 330), const Offset(80, 0));
        await tester.pump(const Duration(milliseconds: 500));
        final after = tester.getCenter(find.text('Shopping'));
        expect((after - before).distance, greaterThan(10));
        await tester.pump(const Duration(milliseconds: 500));
        expect(
          tester.getCenter(find.text('Shopping')),
          after,
          reason: 'no momentum',
        );
        hand.visit('Shopping');
        await tester.pump();
        expect(tester.binding.transientCallbackCount, greaterThan(0));
        await tester.pump(const Duration(milliseconds: 200));
        await tester.pump(const Duration(milliseconds: 400));
        await tester.pump(const Duration(milliseconds: 100));
        expect(tester.binding.transientCallbackCount, 0);
        expect(find.text('Linen House'), findsOneWidget);
        expect(heard, ['close-up Shopping']);
        await tester.tapAt(const Offset(200, 640));
        await tester.pump(const Duration(milliseconds: 500));
        expect(heard.last, 'close-up null');
        await tester.pump(const Duration(milliseconds: 500));
        expect(tester.binding.transientCallbackCount, 0);
        // the same data again draws nothing again
        await put(tester, sampleMonth(), still: true);
        expect(tester.binding.transientCallbackCount, 0);
      },
    );

    testWidgets(
      'a slow phone steps down level by level to a picture that can be tapped',
      (tester) async {
        phone(tester);
        await put(tester, sampleMonth());
        await pass(tester, 5);
        var at = 0;
        void slow() {
          for (var i = 0; i < 30; i++) {
            tester.binding.platformDispatcher.onReportTimings!([
              for (var k = 0; k < 10; k++) _frame(at += 40),
            ]);
          }
        }

        slow();
        expect(heard, ['quality softer']);
        await pass(tester, .3);
        slow();
        expect(heard, ['quality softer', 'quality light']);
        await pass(tester, .3);
        slow();
        expect(heard.last, 'quality still');
        await tester.pump(const Duration(milliseconds: 500));
        expect(tester.binding.transientCallbackCount, 0);
        await tapName(tester, 'Transport');
        await tester.pump(const Duration(milliseconds: 500));
        expect(heard.last, 'close-up Transport');
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('stops when hidden and in the background, lets go when gone', (
      tester,
    ) async {
      phone(tester);
      await put(tester, sampleMonth());
      await pass(tester, 1);
      expect(tester.binding.transientCallbackCount, 1);
      await put(tester, sampleMonth(), on: false);
      expect(tester.binding.transientCallbackCount, 0);
      await put(tester, sampleMonth());
      expect(tester.binding.transientCallbackCount, 1);
      for (final s in [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(s);
      }
      expect(tester.binding.transientCallbackCount, 0);
      for (final s in [
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(s);
      }
      await tester.pump();
      expect(tester.binding.transientCallbackCount, 1);
      await tester.pumpWidget(const SizedBox());
      expect(tester.binding.transientCallbackCount, 0);
      expect(hand.closeUp, isNull);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'a screen reader hears every planet with its amount, and can act',
      (tester) async {
        phone(tester);
        final sound = tester.ensureSemantics();
        await put(tester, sampleMonth());
        await pass(tester, 5);
        expect(find.bySemanticsLabel('Your balance, ₹72,450'), findsOneWidget);
        for (final c in december) {
          expect(
            find.bySemanticsLabel('${c.name}, ${planetRupees(c.amount)} spent'),
            findsOneWidget,
          );
        }
        expect(
          find.bySemanticsLabel('Broadband, bill, 2 days'),
          findsOneWidget,
        );
        final n = find.semantics.byLabel('Transport, ₹4,150 spent');
        final where = tester.getSemantics(
          find.bySemanticsLabel('Transport, ₹4,150 spent'),
        );
        expect(where.rect.width, greaterThan(40));
        tester.semantics.tap(n);
        await tester.pump();
        expect(heard, ['close-up Transport']);
        sound.dispose();
      },
    );

    testWidgets(
      'its own pictures are let go of with it, even while still painting',
      (tester) async {
        phone(tester);
        await tester.runAsync(() async {
          await tester.pumpWidget(
            MediaQuery(
              data: const MediaQueryData(size: _phone),
              child: Directionality(
                textDirection: TextDirection.ltr,
                child: PlanetsView(month: sampleMonth()),
              ),
            ),
          );
          expect(find.text('Lighting the star'), findsOneWidget);
          await tester.pumpWidget(const SizedBox());
          await Future<void>.delayed(const Duration(seconds: 3));
        });
        expect(tester.takeException(), isNull);
      },
    );
  });
}
