import 'dart:math' as math;

import 'package:expense_tracker/planets/planets_names.dart';
import 'package:expense_tracker/planets/planets_scene.dart';
import 'package:expense_tracker/planets/planets_view.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'harness.dart';
import 'sample.dart';

/// How much light gets past the black hole and its disk at [x], [y], counted
/// in its own radius: what main() of planets_hole.frag works out, with the
/// clouds of the disk at their middle strength.
double through(double x, double y, V3 n) {
  if (x * x + y * y >= 49) return 1;
  var p = V3(x, y, 11), v = const V3(0, 0, -1), left = 1.0;
  final h = p.cross(v), h2 = h.dot(h);
  double smooth(double a, double b, double x) {
    final t = ((x - a) / (b - a)).clamp(0.0, 1.0);
    return t * t * (3 - 2 * t);
  }

  for (var i = 0; i < 64; i++) {
    final r = p.length;
    if (r < 1.02) return 0;
    if (left < .03 || (r > 6.8 && p.dot(v) > 0)) break;
    final dt = ((r - .8) * .2).clamp(.045, 1.2);
    v = (v - p * (1.5 * h2 / (r * r * r * r * r) * dt)).unit;
    final w = p + v * dt, a = p.dot(n), b = w.dot(n);
    if (a * b < 0) {
      final d = (p + (w - p) * (a / (a - b))).length;
      if (d > 2.3 && d < 6.7) {
        final body = smooth(2.35, 2.95, d) * (1 - smooth(4.6, 6.6, d));
        left *= 1 - (body * .85).clamp(0.0, .96);
      }
    }
    p = w;
  }
  return left;
}

/// Whether every name can be read and is seen to belong to its planet, while
/// the month goes round once.
void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadFont();
  });

  double wide(String text, double size, FontWeight weight) {
    final p = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
          fontFamily: 'Roboto',
          fontSize: size,
          fontWeight: weight,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    final w = p.width;
    p.dispose();
    return w;
  }

  /// As the view measures them: 6 more on each side of the letters, 3 more
  /// above and below.
  Map<String, Size> sizesOf(PlanetsMonth m) {
    Size of(String name, String under) => Size(
      math.max(
            wide(name, 13, FontWeight.w500),
            wide(under, 15, FontWeight.w600),
          ) +
          12,
      38,
    );
    final small = PlanetsView.smallOf(m);
    return {
      for (final c in m.categories)
        'c:${c.id}': of(c.name, planetRupees(c.amount)),
      for (final b in m.bills) 'b:${b.id}': of(b.name, m.whenDue(b)),
      Tag.smaller: of(
        '${small.length} smaller',
        planetRupees(small.fold(0, (a, c) => a + c.amount)),
      ),
    };
  }

  final equal = PlanetsMonth(
    key: 'equal',
    balance: 41000,
    today: 24,
    bills: sampleBills,
    categories: [
      for (final (i, c) in december.indexed)
        PlanetCategory(
          id: c.id,
          name: c.name,
          color: c.color,
          amount: i < 9 ? 3400 - i * 45 : c.amount,
          world: c.world,
        ),
    ],
  );
  final months = {
    'sample': sampleMonth(),
    'nine near equal': equal,
    'below zero': sampleMonth(low: true),
    'below zero, near equal': PlanetsMonth(
      key: 'low equal',
      balance: -8250,
      today: 24,
      bills: const [],
      categories: equal.categories,
    ),
  };
  // A phone as tall as it is wide allows, the app bar and the foot over it.
  const phones = [
    (Size(320, 640), 56.0, 190.0),
    (Size(360, 720), 56.0, 190.0),
    (Size(390, 790), 56.0, 190.0),
  ];

  /// How much of [p] is seen, 1 being all of it: past the black hole, whose
  /// light is followed here as its shader does it, and past nearer planets.
  double shows(PlanetsScene s, Planet p) {
    final at = s.project(p.at), px = p.r * s.lens / at.$3;
    final m = s.project(V3.zero), hole = holeSize * s.lens / m.$3;
    final behind = s.ember && s.hole > .5 && at.$3 > m.$3;
    final n = s.view(diskN);
    final front = [
      for (final o in s.planets)
        if (s.project(o.at) case final c when o != p && c.$3 < at.$3)
          (Offset(c.$1, c.$2), o.r * s.lens / c.$3),
    ];
    var seen = 0.0, all = 0;
    for (var i = -3; i <= 3; i++) {
      for (var j = -3; j <= 3; j++) {
        if (i * i + j * j > 10) continue;
        all++;
        final to = Offset(at.$1 + i * px / 3.3, at.$2 + j * px / 3.3);
        if (front.any((c) => (to - c.$1).distance < c.$2)) continue;
        seen += behind
            ? through((to.dx - m.$1) / hole, (m.$2 - to.dy) / hole, n)
            : 1;
      }
    }
    return seen / all;
  }

  /// What is wrong with [board] now: names over names, names over other
  /// planets, names farther from their own planet than it is wide, and
  /// planets with no name. Then named planets of which less than two thirds
  /// shows.
  List<String> wrong(PlanetsScene s, NameBoard board, Iterable<String> keys) {
    Rect letters(NamePlace n) => Rect.fromCenter(
      center: n.at,
      width: n.halfW * 2 - 12,
      height: n.halfH * 2 - 6,
    );
    double gap(Rect r, (Offset, double) d) {
      final x = d.$1.dx.clamp(r.left, r.right);
      final y = d.$1.dy.clamp(r.top, r.bottom);
      return (Offset(x, y) - d.$1).distance - d.$2;
    }

    final shown = [
      for (final k in keys)
        if (board[k] case final n? when n.opacity > .5) n,
    ];
    final discs = {
      for (final p in s.planets)
        'c:${p.cat.id}': (
          Offset(s.project(p.at).$1, s.project(p.at).$2),
          p.r * s.lens / s.project(p.at).$3,
        ),
    };
    final hidden = {
      for (final p in s.planets)
        if (s.behindStar(p.at, p.r)) 'c:${p.cat.id}',
    };
    return [
      for (final (i, a) in shown.indexed)
        for (final b in shown.skip(i + 1))
          if (letters(a).intersect(letters(b)) case final x
              when x.width > 1 && x.height > 1)
            'over: ${a.key} and ${b.key}',
      for (final a in shown)
        for (final MapEntry(key: k, value: d) in discs.entries)
          if (k != a.key && !hidden.contains(k) && gap(letters(a), d) < -1.5)
            'covers: ${a.key} on $k',
      for (final MapEntry(key: k, value: d) in discs.entries)
        if (board[k] case final n? when n.opacity > .5)
          if (gap(letters(n), d) > d.$2 * 2) 'far: $k' else ...[]
        else
          'missing: $k',
      for (final p in s.planets)
        if (board['c:${p.cat.id}'] case final n? when n.opacity > .5)
          if (shows(s, p) < 2 / 3) 'hides: c:${p.cat.id}',
    ];
  }

  for (final MapEntry(key: what, value: month) in months.entries) {
    for (final (size, top, bottom) in phones) {
      test('$what, ${size.width.toInt()} wide', () {
        final low = month.balance < 0;
        final s = PlanetsScene(month)
          ..top = top
          ..bottom = low ? bottom + 25 : bottom
          ..fit(size.width, size.height);
        final board = NameBoard(), sizes = sizesOf(month);
        final turning = <String, int>{}, still = <String, int>{};
        var looks = 0, stills = 0, bad = 0, badStill = 0, fades = 0;
        var jump = 0.0;
        final gone = <String, int>{};
        final was = <String, Offset>{}, up = <String>{};
        // Once round at the pace it turns by itself, after it has opened. The
        // orbits of a month below zero go against the camera's own drift.
        for (var i = 0; i < 60 * (low ? 560 : 136); i++) {
          s.step(1 / 60);
          s.fit(size.width, size.height);
          board.keepUp(s, sizes);
          if (i < 60 * 10) continue;
          for (final k in sizes.keys) {
            final n = board[k];
            if (n == null || n.opacity < .3) {
              if (up.remove(k)) {
                fades++;
                gone.update(k, (n) => n + 1, ifAbsent: () => 1);
              }
              was.remove(k);
              continue;
            }
            up.add(k);
            if (was[k] case final o?) {
              jump = math.max(jump, (n.at - o).distance);
            }
            was[k] = n.at;
          }
          if (i % 10 == 0) {
            looks++;
            final found = wrong(s, board, sizes.keys);
            if (found.isNotEmpty) bad++;
            for (final w in found) {
              turning.update(w, (n) => n + 1, ifAbsent: () => 1);
            }
          }
          if (i % 60 == 0) {
            // the picture this moment comes to rest at
            stills++;
            final rest = NameBoard()..keepUp(s, sizes, still: true);
            final found = wrong(s, rest, sizes.keys);
            if (found.isNotEmpty) badStill++;
            for (final w in found) {
              still.update(w, (n) => n + 1, ifAbsent: () => 1);
            }
          }
        }
        double each(Map<String, int> of, int n, [String kind = '']) =>
            of.entries
                .where((e) => e.key.startsWith(kind))
                .fold(0, (a, e) => a + e.value) /
            n;
        String row(Map<String, int> of, int n, int bad) => [
          for (final kind in ['over', 'covers', 'far', 'missing', 'hides'])
            (of.entries
                        .where((e) => e.key.startsWith('$kind:'))
                        .fold(0, (a, e) => a + e.value) /
                    n)
                .toStringAsFixed(2),
          '${(bad / n * 100).toStringAsFixed(0)}%',
        ].join(' | ');
        debugPrint(
          'CROWD | $what | ${size.width.toInt()} | still ${row(still, stills, badStill)} | turning ${row(turning, looks, bad)} | step ${jump.toStringAsFixed(1)} | $fades faded: $gone',
        );
        if (const bool.fromEnvironment('why')) {
          for (final (of, n) in [(still, stills), (turning, looks)]) {
            final list = of.entries.toList()..sort((a, b) => b.value - a.value);
            debugPrint(
              '   ${[for (final e in list.take(6)) '${e.key} ${(e.value / n * 100).toStringAsFixed(1)}%'].join('; ')}',
            );
          }
        }
        // On the narrowest screen nine names and nine planets of one size
        // do not all have room at every moment.
        final narrow = size.width < 360;
        expect(each(still, stills), lessThan(narrow ? .28 : .04));
        expect(each(turning, looks), lessThan(narrow ? .4 : .14));
        expect(each(turning, looks, 'far'), 0);
        if (low) {
          // Nor does one hide behind the hole or its disk.
          expect(badStill / stills, lessThanOrEqualTo(narrow ? .05 : .01));
          expect(each(turning, looks), lessThan(.02));
        }
        // It slides, it does not jump, and no category ever goes unnamed.
        expect(jump, lessThan(9));
        expect(gone.keys.where((k) => k.startsWith('c:')), isEmpty);
      });
    }
  }

  // From when the names are back, one second after the burst, until the
  // planets are home again.
  for (final (size, top, bottom) in phones) {
    test('thrown off by the burst, ${size.width.toInt()} wide', () {
      final month = sampleMonth(low: true);
      final s = PlanetsScene(month, burst: true)
        ..top = top
        ..bottom = bottom + 80
        ..fit(size.width, size.height);
      final board = NameBoard(), sizes = sizesOf(month);
      final found = <String, int>{};
      var looks = 0, bad = 0;
      for (var i = 0; i < 60 * 20; i++) {
        s.step(1 / 60);
        s.fit(size.width, size.height);
        board.keepUp(s, sizes);
        if (!s.blown || s.since < 2 || i % 10 != 0) continue;
        looks++;
        final w = wrong(s, board, sizes.keys);
        if (w.isNotEmpty) bad++;
        for (final w in w) {
          found.update(w, (n) => n + 1, ifAbsent: () => 1);
        }
      }
      final list = found.entries.toList()..sort((a, b) => b.value - a.value);
      debugPrint(
        'THROWN | ${size.width.toInt()} | ${(found.values.fold(0, (a, b) => a + b) / looks).toStringAsFixed(2)} at a time | ${(bad / looks * 100).toStringAsFixed(0)}% | ${[for (final e in list.take(6)) '${e.key} ${(e.value / looks * 100).toStringAsFixed(1)}%'].join('; ')}',
      );
      expect(found.values.fold(0, (a, b) => a + b) / looks, lessThan(.12));
    });
  }
}
