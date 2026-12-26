import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../models/transaction.dart';
import '../services/spend_comparison.dart' show negligibleDelta;
import '../utils/format.dart';
import 'look_charts.dart';
import 'look_colors.dart';
import 'look_parts.dart';
import 'map_layout.dart';
import 'space_paint.dart' show SpaceBlockPainter;

/// One category on the Trends map: what the month spent, its months up to it
/// (oldest first, this one last) and how far it is from its usual, null with
/// no usual to speak of.
typedef TrendBlock = ({
  TxCategory category,
  double amount,
  List<double> months,
  double? change,
});

/// The rows of a trend map: how many blocks each holds, largest first, its
/// height and the widths in it.
typedef TrendRows = List<({double height, List<double> widths})>;

/// [money] (largest first) as a map [size] large, no block smaller than its
/// [least]. Areas follow the money as closely as the least sizes allow, and
/// none is ever larger than one with more money. Rows of up to [across].
/// Null where the least sizes need more height or width than there is.
TrendRows? trendRows(
  List<double> money, {
  required List<Size> least,
  required Size size,
  int across = 4,
}) {
  final n = money.length;
  final sum = money.fold(0.0, (s, m) => s + m);
  TrendRows? best;
  var bestOff = double.infinity;

  // The money itself, then ever flatter copies of it: blocks of one size are
  // the last resort.
  const powers = [1.0, 0.75, 0.5, 0.25, 0.0];
  double sumOf(Iterable<double> all) => all.fold(0.0, (s, v) => s + v);

  void lay(List<int> counts) {
    final rows = counts.length;
    final starts = [for (var r = 0, at = 0; r < rows; at += counts[r++]) at];
    final tall = [
      for (var r = 0; r < rows; r++)
        [
          for (final s in least.skip(starts[r]).take(counts[r])) s.height,
        ].reduce(math.max),
    ];
    final room = size.height - kMapGap * (rows - 1);
    if (sumOf(tall) > room + 0.01) return;
    // Each row's widths, flatter and flatter.
    final widths = <List<List<double>>>[];
    for (var r = 0; r < rows; r++) {
      final wide = size.width - kMapGap * (counts[r] - 1);
      final need = [
        for (final s in least.skip(starts[r]).take(counts[r])) s.width,
      ];
      if (sumOf(need) > wide + 0.01) return;
      final row = money.skip(starts[r]).take(counts[r]);
      widths.add([
        for (final p in counts[r] == 1 ? const [1.0] : powers)
          shareOut(wide, [
            for (final m in row) math.pow(m, p).toDouble(),
          ], need),
      ]);
    }
    for (final p in powers) {
      final heights = shareOut(room, [
        for (var r = 0; r < rows; r++)
          sumOf([
            for (final m in money.skip(starts[r]).take(counts[r]))
              math.pow(m, p).toDouble(),
          ]),
      ], tall);
      final whole = [
        for (var r = 0; r < rows; r++)
          heights[r] * (size.width - kMapGap * (counts[r] - 1)),
      ];
      final area = sumOf(whole);
      // Row by row, dropping a choice as soon as a block is larger than the
      // one before it or the map is further off than the best so far.
      void place(int r, double last, double off, List<List<double>> picked) {
        if (off >= bestOff - 0.001) return;
        if (r == rows) {
          bestOff = off;
          best = [
            for (var i = 0; i < rows; i++)
              (height: heights[i], widths: picked[i]),
          ];
          return;
        }
        for (final choice in widths[r]) {
          var before = last;
          var by = off;
          var fits = true;
          for (final (i, w) in choice.indexed) {
            final a = w * heights[r];
            if (a > before * 1.001) {
              fits = false;
              break;
            }
            before = a;
            by += (a / area - money[starts[r] + i] / sum).abs();
          }
          if (fits) place(r + 1, before, by, [...picked, choice]);
        }
      }

      place(0, double.infinity, 0, const []);
    }
  }

  // Every way to cut the run into rows, each a row no shorter than the one
  // above it.
  void cut(List<int> counts, int left) {
    if (left == 0) return lay(counts);
    final from = counts.isEmpty ? 1 : counts.last;
    for (var c = from; c <= math.min(across, left); c++) {
      cut([...counts, c], left - c);
    }
  }

  cut(const [], n);
  return best;
}

/// How far the blocks of [rows] are from the shares of [money]: 0 where each
/// is exactly as large as its share.
double trendOff(List<double> money, TrendRows rows) => moneyOff(money, [
  for (final r in rows)
    for (final w in r.widths) w * r.height,
]);

/// [trendRows] at [height] or, where the words leave the money too little
/// say in the sizes there, taller: large text, a narrow phone.
TrendRows trendRowsFrom(
  double height,
  List<double> money, {
  required List<Size> least,
  required double width,
}) {
  TrendRows? best;
  var bestOff = double.infinity;
  double? fits;
  for (
    var tall = height;
    fits == null || (bestOff > 0.35 && tall <= fits + 320);
    tall += 40
  ) {
    final rows = trendRows(money, least: least, size: Size(width, tall));
    if (rows == null) continue;
    fits ??= tall;
    final off = trendOff(money, rows);
    if (off < bestOff - 0.01) {
      best = rows;
      bestOff = off;
    }
  }
  return best!;
}

/// The month map again, each block with its own last six months drawn in it.
class TrendMap extends StatelessWidget {
  /// Largest first.
  final List<TrendBlock> blocks;

  /// The height to fill; taller where the words need it.
  final double height;

  /// The month still runs: the way to its point is dashed.
  final bool running;

  /// "usual by the 24th", for a screen reader.
  final String against;
  final void Function(TxCategory category) onTap;

  const TrendMap({
    super.key,
    required this.blocks,
    required this.height,
    required this.running,
    required this.against,
    required this.onTap,
  });

  static const _side = 12.0;

  static double _pad(bool small) => small ? 9 : 12;
  static TextStyle _name(bool small) => TextStyle(
    fontSize: small ? 14 : 15,
    height: kLookLine,
    fontWeight: FontWeight.w500,
    letterSpacing: 0,
    color: kBlockInk,
  );
  static TextStyle _amount(bool small) => TextStyle(
    fontSize: small ? 17 : 21,
    height: kLookLine,
    fontWeight: FontWeight.w700,
    letterSpacing: -0.3,
    color: kBlockInk,
    fontFeatures: const [FontFeature.tabularFigures()],
  );
  static const _change = TextStyle(
    fontSize: 14,
    height: kLookLine,
    fontWeight: FontWeight.w500,
    color: kBlockInk,
    fontFeatures: [FontFeature.tabularFigures()],
  );

  static String _signed(double change) => negligibleDelta(change)
      ? 'As usual'
      : '${change > 0 ? '+' : '−'}${fmtMoneyWhole(change.abs())}';

  /// The least a block can be with its name, line, amount and change.
  Size _least(BuildContext context, TrendBlock b, {required bool small}) {
    final scaler = MediaQuery.textScalerOf(context);
    final asked = scaler.scale(_name(small).fontSize!);
    final name =
        lookNameWidth(context, b.category.label, _name(small).fontSize!) *
        math.min(1, kLeastName / asked) /
        kLookHair;
    double wide(String text, TextStyle style, double least) =>
        lookTextSize(context, text, style).width *
        math.min(1, least / scaler.scale(style.fontSize!));
    final change = b.change;
    return Size(
      [
            // The name may take two lines in a block with the height for it;
            // here it is one, so a short block still reads.
            math.min(name, 96.0),
            wide(fmtMoneyWhole(b.amount), _amount(small), 14),
            if (change != null) wide(_signed(change), _change, 12),
          ].reduce(math.max) +
          _pad(small) * 2 +
          1,
      scaler.scale(
                _name(small).fontSize! +
                    _amount(small).fontSize! +
                    (change == null ? 0 : _change.fontSize!),
              ) *
              kLookLine +
          26 +
          14 +
          16,
    );
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: _side),
    child: LayoutBuilder(
      builder: (context, box) {
        final money = [for (final b in blocks) b.amount];
        final least = [
          for (final (i, b) in blocks.indexed)
            switch (_least(context, b, small: i > 1)) {
              // One to a row always fits.
              final s => Size(math.min(s.width, box.maxWidth), s.height),
            },
        ];
        final rows = trendRowsFrom(
          height,
          money,
          least: least,
          width: box.maxWidth,
        );
        var i = 0;
        return Column(
          spacing: kMapGap,
          children: [
            for (final r in rows)
              Row(
                spacing: kMapGap,
                children: [
                  for (final w in r.widths)
                    SizedBox(
                      width: w,
                      height: r.height,
                      child: _block(context, blocks[i++], w),
                    ),
                ],
              ),
          ],
        );
      },
    ),
  );

  Widget _block(BuildContext context, TrendBlock b, double width) {
    final look = LookColors.of(context);
    final color = blockColor(b.category.color);
    final ink = look.isSpace ? look.ink : kBlockInk;
    final small = width < 130;
    final figure = fmtMoneyWhole(b.amount);
    final change = b.change;
    final words = change == null
        ? null
        : negligibleDelta(change)
        ? 'about your $against'
        : '${fmtMoneyWhole(change.abs())} ${change > 0 ? 'more' : 'less'} '
              'than your $against';
    Widget line(String text, TextStyle style) => FittedBox(
      fit: BoxFit.scaleDown,
      alignment: Alignment.centerLeft,
      child: Text(text, maxLines: 1, style: style.copyWith(color: ink)),
    );
    return LookBlock(
      key: ValueKey('trend-${b.category.id}'),
      color: look.isSpace ? look.panel : color,
      label: [b.category.label, figure, ?words].join(', '),
      onTap: () => onTap(b.category),
      child: _Lit(
        block: b,
        pad: _pad(small),
        top: small ? 8 : 10,
        name: _name(small),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            LayoutBuilder(
              builder: (context, box) {
                final style = _name(small);
                final name = fitLookName(
                  context,
                  b.category.label,
                  size: style.fontSize!,
                  room: Size(box.maxWidth, 0),
                );
                return Text(
                  b.category.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textScaler: TextScaler.noScaling,
                  style: style.copyWith(fontSize: name.size, color: ink),
                );
              },
            ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(1, 6, 1, 6),
                child: CustomPaint(
                  size: Size.infinite,
                  painter: SparkPainter(
                    b.months,
                    running: running,
                    ink: look.isSpace ? color : ink,
                  ),
                ),
              ),
            ),
            line(figure, _amount(small)),
            if (change != null) line(_signed(change), _change),
          ],
        ),
      ),
    );
  }
}

/// A block's words and line [pad] in from its sides, over its light and its
/// planet in space: that stands beside the name, clear of the line under it.
class _Lit extends StatelessWidget {
  final TrendBlock block;
  final double pad;
  final double top;
  final TextStyle name;
  final Widget child;

  const _Lit({
    required this.block,
    required this.pad,
    required this.top,
    required this.name,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    final words = Padding(
      padding: EdgeInsets.symmetric(horizontal: pad, vertical: top),
      child: child,
    );
    if (!LookColors.of(context).isSpace) return CustomPaint(child: words);
    return LayoutBuilder(
      builder: (context, box) {
        final size = lookTextSize(context, block.category.label, name);
        final width = math.min(size.width, box.maxWidth - pad * 2);
        return CustomPaint(
          painter: SpaceBlockPainter(
            id: block.category.id,
            color: blockColor(block.category.color),
            words: [
              Rect.fromLTWH(pad, top, width, size.height),
              Rect.fromLTRB(
                pad,
                top + size.height + 6,
                box.maxWidth - pad,
                box.maxHeight,
              ),
            ],
          ),
          child: words,
        );
      },
    );
  }
}
