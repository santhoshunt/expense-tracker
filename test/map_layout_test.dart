import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:expense_tracker/look/look_colors.dart';
import 'package:expense_tracker/look/map_layout.dart';
import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/utils/contrast.dart';

MapSpend _spend(String id, double amount) => MapEntry(
  TxCategory(
    id: id,
    label: id,
    icon: Icons.star,
    color: Colors.teal,
    type: TxType.expense,
  ),
  amount,
);

/// [n] categories, c0 the largest.
List<MapSpend> _month(int n) => [
  for (var i = 0; i < n; i++) _spend('c$i', 1000.0 * (n - i)),
];

/// The rows as counts, a stacked column after a plus: "2,2+1".
String _shape(List<MapRow> rows) => [
  for (final r in rows)
    r.side.isEmpty
        ? '${r.blocks.length}'
        : '${r.blocks.length}+${r.side.length}',
].join(',');

Map<String, double> _at(List<MapSpend> spend) => {
  for (final e in spend) e.key.id: e.value,
};

void main() {
  const size = Size(366, 536);

  group('mapRows', () {
    test('two, two and the rest beside them, up to six', () {
      expect(_shape(mapRows(_month(0))), '');
      expect(_shape(mapRows(_month(1))), '1');
      expect(_shape(mapRows(_month(2))), '2');
      expect(_shape(mapRows(_month(3))), '2,1');
      expect(_shape(mapRows(_month(4))), '2,2');
      expect(_shape(mapRows(_month(5))), '2,2+1');
      expect(_shape(mapRows(_month(6))), '2,2+2');
    });

    test('two, three and four from seven, the rest in one line', () {
      expect(_shape(mapRows(_month(7))), '2,3,2');
      expect(_shape(mapRows(_month(8))), '2,3,3');
      expect(_shape(mapRows(_month(9))), '2,3,4');
      expect(mapRows(_month(9)).last.kind, MapRowKind.strip);

      final rows = mapRows(_month(14));
      expect(_shape(rows), '2,3,4,5');
      expect(rows.last.kind, MapRowKind.smaller);
      expect(
        [for (final e in rows.last.blocks) e.key.id],
        ['c9', 'c10', 'c11', 'c12', 'c13'],
      );
    });

    test('with tight names two in the middle, the rest under them', () {
      expect(_shape(mapRows(_month(5), tight: true)), '2,2,1');
      expect(_shape(mapRows(_month(6), tight: true)), '2,2,2');
      expect(_shape(mapRows(_month(8), tight: true)), '2,2,4');
      expect(_shape(mapRows(_month(8), tight: true, two: true)), '2,2,2,2');
      expect(_shape(mapRows(_month(11), tight: true, two: true)), '2,2,2,3,2');
    });

    test('a category at or below zero has no block', () {
      final rows = mapRows([
        _spend('food', 900),
        _spend('rent', 0),
        _spend('refunded', -200),
      ]);
      expect(_shape(rows), '1');
      expect(rows.single.blocks.single.key.id, 'food');
    });
  });

  group('placeMap', () {
    test('every block is inside the map and none overlaps another', () {
      for (var n = 1; n <= 14; n++) {
        final spend = _month(n);
        final rows = mapRows(spend);
        for (final grown in [0.0, 0.02, 0.4, 1.0]) {
          final p = placeMap(
            rows,
            at: {for (final e in spend) e.key.id: e.value * grown},
            left: 20000,
            size: size,
            grown: grown,
          );
          final all = [...p.blocks.values, ?p.smaller, p.left];
          expect(p.blocks, hasLength(n.clamp(0, kMapBlocks)));
          for (final (i, a) in all.indexed) {
            expect(a.width, greaterThanOrEqualTo(0));
            expect(a.height, greaterThanOrEqualTo(0));
            expect(a.left, greaterThanOrEqualTo(-0.01));
            expect(a.top, greaterThanOrEqualTo(-0.01));
            expect(a.right, lessThanOrEqualTo(size.width + 0.01));
            expect(a.bottom, lessThanOrEqualTo(size.height + 0.01));
            for (final b in all.skip(i + 1)) {
              expect(
                a.deflate(0.01).overlaps(b),
                isFalse,
                reason: '$n categories at $grown: $a and $b',
              );
            }
          }
        }
      }
    });

    test('a tiny category keeps enough width for its name', () {
      final spend = [_spend('rent', 50000), _spend('tea', 10)];
      final p = placeMap(mapRows(spend), at: _at(spend), left: 0, size: size);
      // 28% of the two together, against the larger.
      final share = p.blocks['tea']!.width / p.blocks['rent']!.width;
      expect(share, closeTo(0.28 * 50010 / 50000, 0.001));
    });

    test('a big budget left does not squeeze the blocks out of reading', () {
      final spend = [
        for (final e in _month(9)) _spend(e.key.id, e.value / 100),
      ];
      final p = placeMap(
        mapRows(spend),
        at: _at(spend),
        left: 500000,
        size: size,
      );
      expect(p.blocks['c0']!.height, greaterThanOrEqualTo(88));
      expect(p.blocks['c2']!.height, greaterThanOrEqualTo(76));
      expect(p.left.height, greaterThan(p.blocks['c0']!.height));
    });

    test('over the budget the striped block keeps a height', () {
      final spend = _month(9);
      final p = placeMap(
        mapRows(spend),
        at: _at(spend),
        left: -12000,
        size: size,
      );
      expect(p.left.height, greaterThanOrEqualTo(124));
    });

    test('with nothing spent the striped block fills the map', () {
      final p = placeMap(const [], at: const {}, left: 0, size: size);
      expect(p.left, Offset.zero & size);
      expect(p.blocks, isEmpty);
    });

    test('a month played from nothing starts flat and only grows', () {
      final spend = _month(12);
      final rows = mapRows(spend);
      var before = -1.0;
      for (final grown in [0.0, 0.1, 0.3, 0.6, 1.0]) {
        final p = placeMap(
          rows,
          at: {for (final e in spend) e.key.id: e.value * grown},
          left: 60000 - 78000 * grown * 0.5,
          size: size,
          grown: grown,
        );
        final h = p.blocks['c0']!.height;
        expect(h, greaterThan(before));
        if (grown == 0) expect(h, 0);
        before = h;
      }
    });

    test('the least height holds every row at large text', () {
      final spend = _month(14);
      final rows = mapRows(spend);
      final h = mapMinHeight(rows, text: 2);
      final p = placeMap(
        rows,
        at: _at(spend),
        left: 0,
        size: Size(366, h),
        text: 2,
      );
      expect(p.blocks['c0']!.height, greaterThanOrEqualTo(176 - 0.01));
      expect(p.left.height, greaterThanOrEqualTo(248 - 0.01));
      expect(h, mapMinHeight(rows) * 2 - rows.length * kMapGap);
      // Tight, the striped block goes by its words and the line of the
      // smaller ones is 38 high at normal size, never under a tap's 48.
      expect(
        mapMinHeight(rows, text: 2, leftLeast: 180, tight: true),
        h - (248 - 180) - (96 - 76),
      );
      expect(
        mapMinHeight(rows, leftLeast: 124, tight: true),
        mapMinHeight(rows),
      );
    });
  });

  test('at rest no block is larger than one with more money', () {
    final random = math.Random(11);
    var bent = 0;
    for (var run = 0; run < 300; run++) {
      final n = 1 + random.nextInt(12);
      final spend = [
        for (var i = 0; i < n; i++)
          _spend(
            'c$i',
            50 + math.pow(random.nextDouble(), 1 + run % 3) * 20000,
          ),
      ]..sort((a, b) => b.value.compareTo(a.value));
      final rows = mapRows(spend);
      final names = {
        for (final e in spend) e.key.id: 58 + random.nextDouble() * 34,
      };
      final left = [0.0, 20000.0, 400000.0][run % 3];
      MapBend? bend;
      var tall = 480.0;
      while (bend == null) {
        tall += 40;
        expect(tall, lessThan(900), reason: 'no room for run $run');
        bend = bendFor(rows, left: left, size: Size(366, tall), names: names);
      }
      if (!identical(bend, MapBend.none)) bent++;
      MapPlaces at(double grown) => placeMap(
        rows,
        at: {for (final e in spend) e.key.id: e.value * grown},
        left: left,
        size: Size(366, tall),
        grown: grown,
        names: names,
        bend: bend!,
      );
      final whole = at(1);
      expect(
        inMoneyOrder([
          for (final e in spend.take(whole.blocks.length))
            whole.blocks[e.key.id]!.width * whole.blocks[e.key.id]!.height,
        ]),
        isTrue,
        reason: 'run $run',
      );
      // The day before the last is a small step from the whole month.
      for (final MapEntry(key: id, value: r) in at(0.98).blocks.entries) {
        expect((r.width - whole.blocks[id]!.width).abs(), lessThan(8));
        expect((r.height - whole.blocks[id]!.height).abs(), lessThan(14));
      }
    }
    // Both kinds of month came up.
    expect(bent, inInclusiveRange(30, 270));
  });
  test('every built-in category and a near-black one read on their block', () {
    for (final c in [
      for (final c in allCategories) c.color,
      const Color(0xFF000022),
      const Color(0xFF1E3A8A),
      const Color(0xFF7F1D1D),
      const Color(0xFFFFFFFF),
    ]) {
      expect(contrastRatio(blockColor(c), kBlockInk), greaterThanOrEqualTo(7));
    }
    // One light enough already keeps its own colour.
    expect(blockColor(const Color(0xFFFFB572)), const Color(0xFFFFB572));
  });
}
