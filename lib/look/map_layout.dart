import 'dart:math' as math;
import 'dart:ui' show Rect, Size;

import '../models/transaction.dart' show TxCategory;

/// One category on the map and what the month spent in it.
typedef MapSpend = MapEntry<TxCategory, double>;

/// The space between blocks.
const double kMapGap = 4;

/// The most categories that get a block of their own.
const int kMapBlocks = 9;

enum MapRowKind {
  /// The two biggest categories.
  large,

  /// The next ones, three across, or two with the rest stacked beside them.
  medium,

  /// The seventh to ninth, a row of one fixed height.
  strip,

  /// Every category past the ninth, in one line.
  smaller,
}

/// One row of the map. The rows hold the whole month's order, so playing
/// the month changes sizes and never places.
class MapRow {
  final MapRowKind kind;
  final List<MapSpend> blocks;

  /// Blocks stacked in one column at the row's end: the fifth and sixth
  /// category of a month with no more than six.
  final List<MapSpend> side;

  const MapRow(this.kind, this.blocks, {this.side = const []});
}

/// The rows of a month's [spend] (largest first). A category at or below
/// zero after refunds has no block, nor one past the [most] that get theirs.
List<MapRow> mapRows(List<MapSpend> spend, {int most = kMapBlocks}) {
  final shown = [
    for (final e in spend)
      if (e.value > 0) e,
  ];
  List<MapSpend> cut(int from, int to) =>
      shown.sublist(math.min(from, shown.length), math.min(to, shown.length));
  final wide = shown.length > 6;
  final rows = [
    MapRow(MapRowKind.large, cut(0, 2)),
    MapRow(
      MapRowKind.medium,
      cut(2, wide ? 5 : 4),
      side: wide ? const [] : cut(4, 6),
    ),
    if (wide) MapRow(MapRowKind.strip, cut(5, most)),
    MapRow(MapRowKind.smaller, cut(most, shown.length)),
  ];
  return [
    for (final r in rows)
      if (r.blocks.isNotEmpty) r,
  ];
}

/// Where everything on the map sits: each category's block by its id, the
/// "N smaller" line, and the striped block at the bottom.
class MapPlaces {
  final Map<String, Rect> blocks;
  final Rect? smaller;
  final Rect left;

  const MapPlaces({required this.blocks, this.smaller, required this.left});
}

// Heights at normal text size. The two flexible rows never go below theirs,
// so a month that has hardly started against a big budget still reads.
const double _largeMin = 88;
const double _mediumMin = 76;
const double _sideBlock = 56;
const double _sideMin = _sideBlock * 2 + kMapGap;
const double _stripHeight = 62;
const double _smallerHeight = 48;
const double _leftMin = 124;

/// The least height the map can take with [rows], with text [text] times
/// its normal size and the striped block at least [leftLeast] high.
/// Shorter than this, the page scrolls.
double mapMinHeight(
  List<MapRow> rows, {
  double text = 1,
  double leftLeast = 0,
}) =>
    math.max(_leftMin * text, leftLeast) +
    rows.fold(0.0, (sum, r) => sum + _least(r) * text + kMapGap);

double _least(MapRow r) => switch (r.kind) {
  MapRowKind.large => _largeMin,
  MapRowKind.medium => r.side.length > 1 ? _sideMin : _mediumMin,
  MapRowKind.strip => _stripHeight,
  MapRowKind.smaller => _smallerHeight,
};

/// Places [rows] in [size].
///
/// [at] is what each category had spent by the shown day (missing: nothing
/// yet) and [grown] the share of the month's spending done by then, 1 for
/// the whole month: the rows start from nothing and grow with it. [left] is
/// the striped block's weight against the rupees in the rows, [leftLeast]
/// the height its words need. [names] is the width each category's name
/// needs, which its block gets while its row has the room.
MapPlaces placeMap(
  List<MapRow> rows, {
  required Map<String, double> at,
  required double left,
  required Size size,
  double grown = 1,
  double text = 1,
  double leftLeast = 0,
  Map<String, double> names = const {},
}) {
  // Quick at first, as the mockup plays it: the first payments already
  // give the rows some height.
  final thick = math.pow(grown.clamp(0.0, 1.0), 0.7).toDouble();
  final gap = kMapGap * math.min(1.0, thick * 4);
  double spent(MapSpend e) => math.max(0, at[e.key.id] ?? 0);
  double sum(List<MapSpend> l) => l.fold(0.0, (s, e) => s + spent(e));

  // The strip and the "N smaller" line have heights of their own; the other
  // rows and the striped block share what remains by their rupees.
  final heights = <double>[];
  final weights = <double>[];
  final least = <double>[];
  var room = size.height - gap * rows.length;
  for (final r in rows) {
    final h = _least(r) * text * thick;
    heights.add(h);
    if (r.kind == MapRowKind.strip || r.kind == MapRowKind.smaller) {
      room -= h;
      continue;
    }
    weights.add(sum(r.blocks) + sum(r.side));
    least.add(h);
  }
  weights.add(math.max(0, left));
  least.add(math.max(_leftMin * text, leftLeast));
  final flexible = shareOut(room, weights, least);

  final blocks = <String, Rect>{};
  Rect? smaller;
  var y = 0.0;
  var next = 0;
  for (final (i, r) in rows.indexed) {
    final fixed = r.kind == MapRowKind.strip || r.kind == MapRowKind.smaller;
    final h = fixed ? heights[i] : flexible[next++];
    if (r.kind == MapRowKind.smaller) {
      smaller = Rect.fromLTWH(0, y, size.width, h);
      y += h + gap;
      continue;
    }
    final stacked = r.side.isNotEmpty;
    double named(MapSpend e) => names[e.key.id] ?? 0;
    final widths = _split(
      size.width,
      [for (final e in r.blocks) spent(e), if (stacked) sum(r.side)],
      least: [
        for (final e in r.blocks) named(e),
        if (stacked) r.side.map(named).reduce(math.max),
      ],
      even: r.kind == MapRowKind.strip,
    );
    var x = 0.0;
    for (final (n, e) in r.blocks.indexed) {
      blocks[e.key.id] = Rect.fromLTWH(x, y, widths[n], h);
      x += widths[n] + kMapGap;
    }
    if (stacked) {
      // Hardly started, the row is lower than a full gap.
      final between = math.min(gap, h);
      final tall = _split(
        h,
        [for (final e in r.side) spent(e)],
        least: [for (final _ in r.side) _sideBlock * text * thick],
        even: true,
        gap: between,
      );
      var sy = y;
      for (final (n, e) in r.side.indexed) {
        blocks[e.key.id] = Rect.fromLTWH(x, sy, widths.last, tall[n]);
        sy += tall[n] + between;
      }
    }
    y += h + gap;
  }
  return MapPlaces(
    blocks: blocks,
    smaller: smaller,
    left: Rect.fromLTWH(0, y, size.width, math.max(0, size.height - y)),
  );
}

/// [length] cut into a part per value, with [gap] between, none under its
/// [least] while there is room. No part counts for less than 28% of the two
/// largest together; [even] parts (the short row of small blocks) none less
/// than half of the largest. All zero, the parts are equal.
List<double> _split(
  double length,
  List<double> values, {
  required List<double> least,
  bool even = false,
  double gap = kMapGap,
}) {
  final top = [...values]..sort((a, b) => b.compareTo(a));
  final two = top.first + (top.length > 1 ? top[1] : 0);
  final floor = math.max(two * 0.28, even ? top.first * 0.5 : 0.0);
  return shareOut(math.max(0.0, length - gap * (values.length - 1)), [
    for (final v in values) top.first <= 0 ? 1 : math.max(v, floor),
  ], least);
}

/// [room] shared by [weights], none getting less than its [least]. With no
/// weight at all the last one takes the spare; without room for every
/// least, they shrink together.
List<double> shareOut(double room, List<double> weights, List<double> least) {
  final need = least.fold(0.0, (s, v) => s + v);
  if (room <= need) {
    final k = need <= 0 ? 0.0 : math.max(0.0, room) / need;
    return [for (final m in least) m * k];
  }
  final held = <int>{};
  while (true) {
    var free = room;
    var weight = 0.0;
    for (var i = 0; i < weights.length; i++) {
      if (held.contains(i)) {
        free -= least[i];
      } else {
        weight += weights[i];
      }
    }
    if (weight <= 0) {
      final out = [...least];
      out[out.length - 1] += room - need;
      return out;
    }
    final short = [
      for (var i = 0; i < weights.length; i++)
        if (!held.contains(i) && free * weights[i] / weight < least[i]) i,
    ];
    if (short.isEmpty) {
      return [
        for (var i = 0; i < weights.length; i++)
          held.contains(i) ? least[i] : free * weights[i] / weight,
      ];
    }
    held.addAll(short);
  }
}
