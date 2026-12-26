import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'look_colors.dart';
import 'look_parts.dart';
import 'map_layout.dart' show kMapGap, shareOut;
import 'space_paint.dart' show SpaceBlockPainter;

/// One block of [LookBlocks]: a name, its figure and a line under it.
/// Striped on the page's own colour, or filled with [color], a light one.
typedef LookTile = ({
  Key key,
  String name,
  String figure,
  String sub,
  double weight,

  /// Null: a plain panel.
  Color? color,

  /// The category or tag whose planet it has in space, on a dark block. Null
  /// keeps [color] there too: money you owe.
  String? planet,
  bool striped,
  String spoken,
  VoidCallback onTap,
});

/// Where [LookBlocks] puts its blocks, largest first: each row's height and
/// the widths in it.
typedef LookRows = List<({double height, List<double> widths})>;

/// Blocks as one map, the one with the most money first, none drawn larger
/// than one with more. The first row takes what is over, so that every row
/// after it is full.
class LookBlocks extends StatelessWidget {
  final List<LookTile> tiles;

  const LookBlocks(this.tiles, {super.key});

  static const _pad = 13.0;
  static const _high = 96.0;
  static const _name = TextStyle(fontSize: 16, fontWeight: FontWeight.w500);
  static const _money = TextStyle(fontSize: 21, fontWeight: FontWeight.w700);
  static const _sub = TextStyle(fontSize: 14);

  static List<(String, TextStyle)> _words(LookTile t) => [
    (t.name, _name),
    (t.figure, _money),
    if (t.sub.isNotEmpty) (t.sub, _sub),
  ];

  /// The narrowest [t] can be with no word of it broken.
  double _least(BuildContext context, LookTile t) => [
    for (final (text, style) in _words(t))
      // A figure is one word.
      for (final word in text.split(' '))
        lookTextSize(context, word, style).width / kLookHair + _pad * 2,
  ].fold(0.0, math.max);

  /// The least height of [t] at [width], its amount on one line.
  double _height(BuildContext context, LookTile t, double width) => [
    for (final (text, style) in _words(t))
      lookTextSize(
        context,
        text,
        style,
        width: identical(style, _money)
            ? double.infinity
            : math.max(1, (width - _pad * 2) * kLookHair),
      ).height.ceilToDouble(),
  ].fold(_pad * 2 + 1, (s, h) => s + h);

  /// Up to [across] blocks in a row; null when their words need more room.
  LookRows? _rows(
    BuildContext context,
    List<LookTile> all,
    List<double> money,
    double width,
    int across,
  ) {
    final n = all.length;
    if (across > n) return null;
    double room(int count) => width - kMapGap * (count - 1);
    final column = room(across) / across;
    // No narrower than any after it.
    final least = [for (final t in all) math.min(width, _least(context, t))];
    for (var i = n - 2; i >= 0; i--) {
      least[i] = math.max(least[i], least[i + 1]);
    }
    final top = (n - 1) % across + 1;
    if (n > top) {
      if (across > 1 && least[top] > column) return null;
      for (var i = 0; i < top; i++) {
        least[i] = math.max(least[i], column);
      }
    }
    if (across > 1 &&
        least.take(top).fold(0.0, (s, v) => s + v) > room(top) + 0.01) {
      return null;
    }

    double grown(int i) => 1 + 0.5 * math.sqrt(money[i] / money.first);
    final starts = [0, for (var i = top; i < n; i += across) i];
    final rows = <({double height, List<double> widths})>[];
    for (final (r, from) in starts.indexed) {
      final to = r + 1 < starts.length ? starts[r + 1] : n;
      final scale = grown(from) / grown(starts.last);
      if (r > 0 && to < n) {
        rows.add((
          height: scale,
          widths: [for (var i = from; i < to; i++) column],
        ));
        continue;
      }
      // By the money, the last row's blocks no wider than those above: a
      // lower one that is wider reads as the larger.
      final cap = r == 0 ? width : rows.last.widths.last;
      final widths = <double>[];
      var left = room(to - from);
      for (var i = from; i < to; i++) {
        final share = shareOut(
          left,
          money.sublist(i, to),
          least.sublist(i, to),
        ).first;
        widths.add(math.min(share, cap));
        left -= widths.last;
      }
      rows.add((height: scale, widths: widths));
    }
    // One measure for every row, or words on two lines would make a lower
    // row the higher one.
    final widths = rows.expand((r) => r.widths).toList();
    var high = _high;
    for (final (i, t) in all.indexed) {
      high = math.max(high, _height(context, t, widths[i]));
    }
    return [for (final r in rows) (height: r.height * high, widths: r.widths)];
  }

  /// How far the blocks' shares of the map are from their shares of the
  /// money.
  static double _off(LookRows rows, List<double> money) {
    final areas = [
      for (final r in rows)
        for (final w in r.widths) w * r.height,
    ];
    final area = areas.fold(0.0, (s, a) => s + a);
    final sum = money.fold(0.0, (s, m) => s + m);
    return [
      for (final (i, a) in areas.indexed) (a / area - money[i] / sum).abs(),
    ].fold(0.0, (s, d) => s + d);
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 12),
    child: LayoutBuilder(
      builder: (context, box) {
        if (tiles.isEmpty) return const SizedBox.shrink();
        final order = [for (var i = 0; i < tiles.length; i++) i]
          ..sort((a, b) {
            final by = tiles[b].weight.compareTo(tiles[a].weight);
            return by == 0 ? a - b : by;
          });
        final all = [for (final i in order) tiles[i]];
        final most = all.first.weight;
        final money = [
          for (final t in all) most <= 0 ? 1.0 : math.max(t.weight, most / 50),
        ];
        LookRows? best;
        for (final across in [3, 2]) {
          final rows = _rows(context, all, money, box.maxWidth, across);
          if (rows == null) continue;
          if (best == null || _off(rows, money) < _off(best, money) - 0.001) {
            best = rows;
          }
        }
        best ??= _rows(context, all, money, box.maxWidth, 1)!;
        var i = 0;
        return Column(
          children: [
            for (final r in best)
              Padding(
                padding: const EdgeInsets.only(bottom: kMapGap),
                child: Row(
                  spacing: kMapGap,
                  children: [
                    for (final w in r.widths)
                      SizedBox(
                        width: w,
                        height: r.height,
                        child: _tile(context, all[i++]),
                      ),
                  ],
                ),
              ),
          ],
        );
      },
    ),
  );

  Widget _tile(BuildContext context, LookTile t) {
    final look = LookColors.of(context);
    final color = t.color;
    final planet = look.isSpace && color != null ? t.planet : null;
    final ink = color == null || planet != null ? look.ink : kBlockInk;
    final words = Padding(
      padding: const EdgeInsets.all(_pad),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final (text, style) in _words(t))
            // An amount is made smaller, never broken over two lines.
            if (identical(style, _money))
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text(
                  text,
                  maxLines: 1,
                  style: style.copyWith(color: ink),
                ),
              )
            else
              Text(text, style: style.copyWith(color: ink)),
        ],
      ),
    );
    return LookBlock(
      key: t.key,
      color: t.striped
          ? look.page
          : planet != null
          ? look.panel
          : color ?? look.panel,
      label: t.spoken,
      onTap: t.onTap,
      child: t.striped
          ? CustomPaint(painter: lookYours(look), child: words)
          : planet != null
          ? LayoutBuilder(
              builder: (context, box) => CustomPaint(
                painter: SpaceBlockPainter(
                  id: planet,
                  color: color!,
                  words: _places(context, t, box.maxWidth - _pad * 2),
                ),
                child: words,
              ),
            )
          : words,
    );
  }

  /// Where [t]'s words stand on its block, in lines [width] wide.
  List<Rect> _places(BuildContext context, LookTile t, double width) {
    var y = _pad;
    return [
      for (final (text, style) in _words(t))
        () {
          final size = lookTextSize(
            context,
            text,
            style,
            width: identical(style, _money) ? double.infinity : width,
          );
          final at = Rect.fromLTWH(
            _pad,
            y,
            math.min(width, size.width),
            size.height,
          );
          y += size.height;
          return at;
        }(),
    ];
  }
}
