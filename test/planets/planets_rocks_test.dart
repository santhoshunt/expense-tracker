import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:expense_tracker/planets/planets_data.dart';
import 'package:expense_tracker/planets/planets_scene.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

import 'sample.dart';

/// v3.0.0: what floats in the belt, seen up close, stays whole and steady.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('a rock stays whole while it turns', (tester) async {
    await tester.runAsync(() async {
      final program = await ui.FragmentProgram.fromAsset(
        'shaders/planets_rock.frag',
      );
      final shader = program.fragmentShader();
      final ground = await _grey();
      shader.setImageSampler(0, ground);
      const side = 40;
      for (final (seed, ice) in [(4.21, 0.0), (17.9, 0.0), (9.32, 1.0)]) {
        final seen = <int>[];
        // Small steps, so that each of its sides is seen edge-on.
        for (var i = 0; i < 360; i++) {
          final a = i * .0061, c = math.cos(a), s = math.sin(a);
          final values = [
            side / 2, side / 2, side / 6.4, 6.4 / side, // where, how large
            ice, seed, 2.0, 1.0, 1.0,
            c, 0.0, s, 0.0, 1.0, 0.0, -s, 0.0, c, // its turn
            0.0, 0.0, 1.0, // the light, from here
            .8, .8, .8, 1.0, 1.0, 1.0,
          ];
          for (final (at, v) in values.indexed) {
            shader.setFloat(at, v);
          }
          final recorder = ui.PictureRecorder();
          ui.Canvas(recorder).drawRect(
            ui.Rect.fromLTWH(0, 0, side * 1.0, side * 1.0),
            ui.Paint()..shader = shader,
          );
          final picture = recorder.endRecording();
          final image = await picture.toImage(side, side);
          final px = (await image.toByteData())!;
          image.dispose();
          picture.dispose();
          var n = 0;
          for (var p = 3; p < px.lengthInBytes; p += 4) {
            if (px.getUint8(p) > 127) n++;
          }
          seen.add(n);
        }
        expect(seen.first, greaterThan(40));
        for (var i = 1; i < seen.length; i++) {
          expect(
            (seen[i] - seen[i - 1]).abs(),
            lessThan(seen[i - 1] * .15 + 4),
            reason: 'seed $seed, turn $i: ${seen[i - 1]} to ${seen[i]} pixels',
          );
        }
      }
      shader.dispose();
      ground.dispose();
    });
  });

  test('the payments circle outside the rocks, however many there are', () {
    for (final m in [
      sampleMonth(),
      _few([2800]),
      _few([1500, 1200]),
      _few([700, 701, 702, 703, 704]),
    ]) {
      final scene = PlanetsScene(m)..fit(390, 790);
      _run(scene, 6);
      for (final id in [for (final b in scene.belt) b.cat.id]) {
        scene.visit(id);
        _run(scene, 5);
        final rocks = [
          for (final r in scene.rocks)
            if (r.of.cat.id == id) r,
        ];
        expect(scene.moons, isNotEmpty);
        for (var s = 0; s < 30; s++) {
          _run(scene, 1);
          for (final moon in scene.moons) {
            for (final r in rocks) {
              expect(
                (moon.at - V3(r.x, r.y, r.z)).length,
                greaterThan(moon.r + r.reach - .02),
                reason: '$id with ${rocks.length} rocks after $s seconds',
              );
            }
          }
        }
        scene.visit(null);
        _run(scene, 3);
      }
      scene.dispose();
    }
  });

  test('no two of a swarm ever touch', () {
    for (final c in december.where((c) => c.amount < 400)) {
      final scene = PlanetsScene(sampleMonth())..fit(390, 844);
      _run(scene, 6);
      scene.visit(c.id);
      _run(scene, 5);
      final rocks = [
        for (final r in scene.rocks)
          if (r.of.cat.id == c.id && r.shown > .02) r,
      ];
      expect(rocks.length, greaterThan(1), reason: c.name);
      for (var s = 0; s < 40; s++) {
        _run(scene, 1);
        for (var i = 0; i < rocks.length; i++) {
          for (var j = i + 1; j < rocks.length; j++) {
            final a = rocks[i], b = rocks[j];
            final apart = (V3(a.x, a.y, a.z) - V3(b.x, b.y, b.z)).length;
            expect(
              apart,
              greaterThan((a.reach + b.reach) * .97),
              reason: '${c.name}: $i and $j after $s seconds',
            );
          }
        }
      }
      debugPrint('${c.name}: ${rocks.length} rocks');
      scene.dispose();
    }
  });
}

/// A month whose few small categories have all the belt's rocks to themselves.
PlanetsMonth _few(List<double> small) => PlanetsMonth(
  key: '2026-12',
  balance: 5000,
  categories: [
    for (var i = 0; i < 9; i++)
      PlanetCategory(
        id: 'p$i',
        name: 'Large $i',
        color: const ui.Color(0xFFA7A5FF),
        amount: 9000.0 - i * 500,
      ),
    for (final (i, a) in small.indexed)
      PlanetCategory(
        id: 's$i',
        name: 'Small $i',
        color: const ui.Color(0xFFC9A58A),
        amount: a,
        latest: [
          for (var k = 0; k < 4; k++)
            PlanetPayment(id: '$i/$k', name: 'Shop $k', amount: a / (k + 2)),
        ],
      ),
  ],
);

void _run(PlanetsScene scene, double seconds) {
  for (var i = 0; i < seconds * 20; i++) {
    scene.step(.05);
  }
}

/// A level ground, in place of the painted one.
Future<ui.Image> _grey() {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawColor(const ui.Color(0xFF808080), ui.BlendMode.src);
  return recorder.endRecording().toImage(16, 16);
}
