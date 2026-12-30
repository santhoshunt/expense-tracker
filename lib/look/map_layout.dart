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

  /// The sixth to ninth, a row of one fixed height.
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
/// With [tight] names the middle row has two and the rest go under it, in
/// [two] rows where one has no room for them.
List<MapRow> mapRows(
  List<MapSpend> spend, {
  int most = kMapBlocks,
  bool tight = false,
  bool two = false,
}) {
  final shown = [
    for (final e in spend)
      if (e.value > 0) e,
  ];
  List<MapSpend> cut(int from, int to) =>
      shown.sublist(math.min(from, shown.length), math.min(to, shown.length));
  final wide = tight || shown.length > 6;
  final middle = tight ? 4 : 5;
  final low = cut(middle, most);
  final half = two ? low.length ~/ 2 : 0;
  final rows = [
    MapRow(MapRowKind.large, cut(0, 2)),
    MapRow(
      MapRowKind.medium,
      cut(2, wide ? middle : 4),
      side: wide ? const [] : cut(4, 6),
    ),
    if (wide) MapRow(MapRowKind.strip, low.sublist(0, half)),
    if (wide) MapRow(MapRowKind.strip, low.sublist(half)),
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
  bool tight = false,
}) =>
    math.max(tight ? 0 : _leftMin * text, leftLeast) +
    rows.fold(0.0, (sum, r) => sum + _least(r, text, tight) + kMapGap);

double _least(MapRow r, double text, bool tight) => switch (r.kind) {
  MapRowKind.large => _largeMin * text,
  MapRowKind.medium => (r.side.length > 1 ? _sideMin : _mediumMin) * text,
  MapRowKind.strip => _stripHeight * text,
  // Tight, it is one line of words in a full tap.
  MapRowKind.smaller =>
    tight ? math.max(_smallerHeight, 38 * text) : _smallerHeight * text,
};

/// How far [areas] are from the shares of [money]: 0 where each is exactly
/// as large as its share.
double moneyOff(List<double> money, List<double> areas) {
  final area = areas.fold(0.0, (s, a) => s + a);
  final sum = money.fold(0.0, (s, m) => s + m);
  if (area <= 0 || sum <= 0) return 0;
  var off = 0.0;
  for (final (i, a) in areas.indexed) {
    off += (a / area - money[i] / sum).abs();
  }
  return off;
}

/// Whether no area is larger than one before it, a hair for rounding aside:
/// the rule of every map, whose blocks stand with the most money first.
bool inMoneyOrder(List<double> areas) {
  for (var i = 1; i < areas.length; i++) {
    if (areas[i] > areas[i - 1] * 1.001) return false;
  }
  return true;
}

/// How a month's map bends where heights and widths that names need would
/// draw a block larger than one with more money ([bendFor]): the powers its
/// rows' heights and each row's widths take of the money, 1 for the money
/// itself and 0 for all alike, and the share of the striped block's spare
/// height the rows take. It is the whole month's, so its days play without
/// a jump.
class MapBend {
  final double heights;
  final List<double> widths;
  final double taken;

  const MapBend({this.heights = 1, this.widths = const [], this.taken = 0});

  static const none = MapBend();
}

const _powers = [1.0, 0.6, 0.3, 0.0];

/// The least [MapBend] that draws no block of the whole month larger than
/// one with more money, the one closest to the money among equals; null
/// where [size] has no room for it.
MapBend? bendFor(
  List<MapRow> rows, {
  required double left,
  required Size size,
  double text = 1,
  double leftLeast = 0,
  bool tight = false,
  Map<String, double> names = const {},
}) {
  final blocks = [
    for (final r in rows)
      if (r.kind != MapRowKind.smaller) ...[...r.blocks, ...r.side],
  ];
  if (blocks.length < 2) return MapBend.none;
  final money = [for (final e in blocks) e.value];
  final at = {
    for (final r in rows)
      for (final e in [...r.blocks, ...r.side]) e.key.id: e.value,
  };
  // How far off [bend] is from the money, null where it breaks the order.
  double? off(MapBend bend) {
    final p = placeMap(
      rows,
      at: at,
      left: left,
      size: size,
      text: text,
      leftLeast: leftLeast,
      tight: tight,
      names: names,
      bend: bend,
    );
    final areas = [
      for (final e in blocks)
        switch (p.blocks[e.key.id]!) {
          final r => r.width * r.height,
        },
    ];
    return inMoneyOrder(areas) ? moneyOff(money, areas) : null;
  }

  if (off(MapBend.none) != null) return MapBend.none;
  final many = rows.where((r) => r.kind != MapRowKind.smaller).length;
  final widths = [
    for (var n = 0; n < math.pow(_powers.length, many); n++)
      [
        for (var i = 0, rest = n; i < many; i++, rest ~/= _powers.length)
          _powers[rest % _powers.length],
      ],
  ];
  for (var tenths = 0; tenths <= 10; tenths++) {
    MapBend? best;
    var bestOff = double.infinity;
    for (final h in _powers) {
      for (final w in widths) {
        final bend = MapBend(heights: h, widths: w, taken: tenths / 10);
        final by = off(bend);
        if (by != null && by < bestOff - 0.001) {
          best = bend;
          bestOff = by;
        }
      }
    }
    if (best != null) return best;
  }
  return null;
}

/// Places [rows] in [size].
///
/// [at] is what each category had spent by the shown day (missing: nothing
/// yet) and [grown] the share of the month's spending done by then, 1 for
/// the whole month: the rows start from nothing and grow with it. [left] is
/// the striped block's weight against the rupees in the rows, [leftLeast]
/// the height its words need. [tight] takes from the striped block and the
/// line of the smaller ones what their words can spare. [names] is the width
/// each category's name needs, which its block gets while its row has the
/// room. [bend] is the month's own.
MapPlaces placeMap(
  List<MapRow> rows, {
  required Map<String, double> at,
  required double left,
  required Size size,
  double grown = 1,
  double text = 1,
  double leftLeast = 0,
  bool tight = false,
  Map<String, double> names = const {},
  MapBend bend = MapBend.none,
}) {
  // Quick at first, as the mockup plays it: the first payments already
  // give the rows some height.
  final thick = math.pow(grown.clamp(0.0, 1.0), 0.7).toDouble();
  final gap = kMapGap * math.min(1.0, thick * 4);
  double spent(MapSpend e) => math.max(0, at[e.key.id] ?? 0);
  // By the whole month's money, so a day's growth stays even.
  double bent(MapSpend e, double power) =>
      power == 1 ? spent(e) : spent(e) * math.pow(e.value, power - 1);
  double sum(List<MapSpend> l, [double power = 1]) =>
      l.fold(0.0, (s, e) => s + bent(e, power));

  // The strip and the "N smaller" line have heights of their own; the other
  // rows and the striped block share what remains by their rupees.
  final heights = <double>[];
  final weights = <double>[];
  final least = <double>[];
  var room = size.height - gap * rows.length;
  for (final r in rows) {
    final h = _least(r, text, tight) * thick;
    heights.add(h);
    if (r.kind == MapRowKind.strip || r.kind == MapRowKind.smaller) {
      room -= h;
      continue;
    }
    weights.add(sum(r.blocks) + sum(r.side));
    least.add(h);
  }
  weights.add(math.max(0, left));
  least.add(math.max(tight ? 0 : _leftMin * text, leftLeast));
  final flexible = shareOut(room, weights, least);
  if (bend.heights != 1 || bend.taken > 0) {
    final own = [
      for (final r in rows)
        if (r.kind == MapRowKind.large || r.kind == MapRowKind.medium) r,
    ];
    final striped = flexible.removeLast();
    final taken = math.max(0.0, striped - least.last) * bend.taken * thick;
    final total = flexible.fold(taken, (s, h) => s + h);
    final by = shareOut(total, [
      for (final r in own)
        sum(r.blocks, bend.heights) + sum(r.side, bend.heights),
    ], least.sublist(0, own.length));
    flexible
      ..clear()
      ..addAll(by);
  }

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
    final power = i < bend.widths.length ? bend.widths[i] : 1.0;
    final widths = _split(
      size.width,
      [
        for (final e in r.blocks) bent(e, power),
        if (stacked) sum(r.side, power),
      ],
      // A longer name after it widens a block too: of one height, the wider
      // is the larger.
      least: nonRising([
        for (final e in r.blocks) named(e),
        if (stacked) r.side.map(named).reduce(math.max),
      ]),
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
        [for (final e in r.side) bent(e, power)],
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

/// [least], each no less than any after it.
List<double> nonRising(List<double> least) {
  final out = [...least];
  for (var i = out.length - 2; i >= 0; i--) {
    out[i] = math.max(out[i], out[i + 1]);
  }
  return out;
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
