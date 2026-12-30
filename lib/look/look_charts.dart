import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../services/comparison_series.dart' show referenceBy;
import '../utils/format.dart';
import 'look_colors.dart';
import 'look_parts.dart';
import 'look_theme.dart';
import 'space_paint.dart' show drawComet;

/// Money over time, where it is not one category's.
const Color kLookViolet = Color(0xFFA7A5FF);

/// The mint the new look draws money in with.
const Color kLookMint = Color(0xFF7FDDB6);

/// One column of [LookColumns].
class LookColumn {
  /// Under it: "Jul", "Mon".
  final String label;

  /// Over it; empty for a day still to come.
  final String figure;
  final double value;

  /// Money in, beside it.
  final double? income;

  /// The one the page is about; null where none is picked.
  final bool? on;
  final String spoken;
  final VoidCallback? onTap;

  /// In [onTap]'s place, with the column that was tapped: what opens points
  /// at it.
  final void Function(BuildContext column)? onTapAt;

  const LookColumn({
    required this.label,
    required this.figure,
    required this.value,
    this.income,
    this.on,
    required this.spoken,
    this.onTap,
    this.onTapAt,
  });
}

/// Columns on one scale from zero, up to seven in a row: more stand in two
/// rows of six, the oldest first.
class LookColumns extends StatelessWidget {
  final List<LookColumn> columns;
  final Color color;
  final double height;

  const LookColumns(
    this.columns, {
    super.key,
    this.color = kLookViolet,
    this.height = 120,
  });

  static const _figure = TextStyle(fontSize: 15, fontWeight: FontWeight.w600);
  static const _label = TextStyle(fontSize: 14, fontWeight: FontWeight.w500);

  @override
  Widget build(BuildContext context) {
    final look = LookColors.of(context);
    final top = columns.fold(
      0.0,
      (m, c) => math.max(m, math.max(c.value, c.income ?? 0)),
    );
    final across = columns.length <= 7 ? columns.length : 6;
    final rows = [
      for (var end = columns.length; end > 0; end -= across)
        columns.sublist(math.max(0, end - across), end),
    ].reversed;
    return Padding(
      // The columns touch: each is a full tap wide on most phones.
      padding: const EdgeInsets.symmetric(horizontal: kLookSide / 2),
      child: LayoutBuilder(
        builder: (context, box) {
          final width = box.maxWidth / across;
          // One size for all of them, small enough for the widest.
          double size(TextStyle style, String Function(LookColumn c) of) {
            final wide = columns.fold(
              1.0,
              (m, c) => math.max(m, lookTextSize(context, of(c), style).width),
            );
            return MediaQuery.textScalerOf(context).scale(style.fontSize!) *
                math.min(1.0, (width - 4) / wide * kLookHair);
          }

          final figure = size(_figure, (c) => c.figure);
          final label = size(_label, (c) => c.label);
          return Column(
            spacing: 12,
            children: [
              for (final row in rows)
                Row(
                  children: [
                    // Months before the records start.
                    for (var i = row.length; i < across; i++)
                      SizedBox(width: width),
                    for (final c in row)
                      SizedBox(
                        width: width,
                        child: _column(look, c, top, figure, label),
                      ),
                  ],
                ),
            ],
          );
        },
      ),
    );
  }

  Widget _column(
    LookColors look,
    LookColumn c,
    double top,
    double figure,
    double label,
  ) {
    final dim = c.on == false;
    double tall(double v) =>
        v <= 0 || top <= 0 ? 0 : math.max(3, v / top * height);
    Widget bar(double v, Color color) => Expanded(
      child: Container(
        height: tall(v),
        decoration: BoxDecoration(
          color: look.isSpace
              ? null
              : dim
              ? color.withValues(alpha: 0.5)
              : color,
          // A beam in space, brightest at its top.
          gradient: look.isSpace
              ? LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    color.withValues(alpha: dim ? 0.5 : 1),
                    color.withValues(alpha: dim ? 0.12 : 0.24),
                  ],
                )
              : null,
          borderRadius: BorderRadius.circular(look.isSpace ? 9 : 4),
        ),
      ),
    );
    Text words(String text, double size, TextStyle style, Color color) => Text(
      text,
      maxLines: 1,
      softWrap: false,
      textScaler: TextScaler.noScaling,
      style: style.copyWith(
        fontSize: size,
        height: kLookLine,
        letterSpacing: 0,
        color: color,
        fontFeatures: const [FontFeature.tabularFigures()],
      ),
    );
    final child = Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Column(
        children: [
          words(c.figure, figure, _figure, look.ink),
          const SizedBox(height: 4),
          SizedBox(
            height: height,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 3),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                spacing: 2,
                children: [
                  if (c.income case final income?) bar(income, kLookMint),
                  bar(c.value, color),
                ],
              ),
            ),
          ),
          // Every column stands on one line, an empty one too.
          Container(height: 1, color: look.thin),
          const SizedBox(height: 4),
          words(
            c.label,
            label,
            c.on == true
                ? _label.copyWith(fontWeight: FontWeight.w700)
                : _label,
            c.on == true ? look.ink : look.mute,
          ),
        ],
      ),
    );
    return Builder(
      builder: (context) {
        final onTap = switch (c.onTapAt) {
          null => c.onTap,
          final at => () => at(context),
        };
        return Semantics(
          container: true,
          button: onTap != null,
          selected: c.on,
          label: c.spoken,
          onTap: onTap,
          excludeSemantics: true,
          child: InkWell(
            borderRadius: BorderRadius.circular(kLookRadius),
            onTap: onTap,
            child: child,
          ),
        );
      },
    );
  }
}

/// What the colours of [LookColumns] with money in are, and which of the two
/// the figure over them is. It stays whatever month is picked.
class LookColumnsKey extends StatelessWidget {
  final bool withIncome;

  const LookColumnsKey({super.key, required this.withIncome});

  @override
  Widget build(BuildContext context) {
    final look = LookColors.of(context);
    Widget key(Color color, String words) => Row(
      mainAxisSize: MainAxisSize.min,
      spacing: 6,
      children: [
        Container(
          width: 14,
          height: 14,
          decoration: BoxDecoration(
            color: color,
            borderRadius: BorderRadius.circular(4),
          ),
        ),
        Flexible(
          child: Text(words, style: TextStyle(fontSize: 14, color: look.mute)),
        ),
      ],
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(kLookSide, 8, kLookSide, 0),
      child: Wrap(
        spacing: 16,
        runSpacing: 4,
        children: [
          key(kLookViolet, 'Spent, with its figure on top'),
          if (withIncome) key(kLookMint, 'Came in'),
        ],
      ),
    );
  }
}

/// A category's months as one line across its block, from zero to its highest
/// month, with a dot on the last. [running]: that month is not over, so the
/// way to it is dashed.
class SparkPainter extends CustomPainter {
  final List<double> values;
  final bool running;
  final Color ink;

  const SparkPainter(
    this.values, {
    required this.running,
    this.ink = kBlockInk,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (values.isEmpty || size.width < 8 || size.height < 6) return;
    final top = values.reduce(math.max);
    // Room for the pen and the dot.
    final area = Rect.fromLTRB(1.5, 4, size.width - 5, size.height - 4);
    Offset at(int i) => Offset(
      values.length < 2
          ? area.right
          : area.left + area.width * i / (values.length - 1),
      area.bottom - (top <= 0 ? 0 : math.max(0, values[i]) / top * area.height),
    );
    final pen = Paint()
      ..color = ink
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.5
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final last = values.length - 1;
    final whole = running ? last - 1 : last;
    if (whole > 0) {
      final path = Path()..moveTo(at(0).dx, at(0).dy);
      for (var i = 1; i <= whole; i++) {
        path.lineTo(at(i).dx, at(i).dy);
      }
      canvas.drawPath(path, pen);
    }
    if (running && last > 0) {
      dashLine(canvas, [at(last - 1), at(last)], pen, on: 3, off: 5);
    }
    canvas.drawCircle(at(last), 4.5, Paint()..color = ink);
  }

  @override
  bool shouldRepaint(SparkPainter old) =>
      old.running != running || old.ink != ink || !_same(old.values, values);
}

bool _same(List<double>? a, List<double>? b) =>
    a == b ||
    (a != null &&
        b != null &&
        a.length == b.length &&
        Iterable<int>.generate(a.length).every((i) => a[i] == b[i]));

/// [points] as one line of dashes [on] long, [off] apart, running on across
/// the joins.
void dashLine(
  Canvas canvas,
  List<Offset> points,
  Paint pen, {
  required double on,
  required double off,
}) {
  final path = Path()..moveTo(points.first.dx, points.first.dy);
  for (final p in points.skip(1)) {
    path.lineTo(p.dx, p.dy);
  }
  for (final part in path.computeMetrics()) {
    for (var at = 0.0; at < part.length; at += on + off) {
      canvas.drawPath(part.extractPath(at, at + on), pen);
    }
  }
}

/// The dots of the other month where this one is a comet.
const Color kSpaceDots = Color(0xFF98A3D2);

/// A month's spending day by day, filled under its line, against another's in
/// dots, with the picked [day] marked on both. In space the month is a comet
/// that has come [flown] of its way.
class DayByDayPainter extends CustomPainter {
  /// Running totals: entry 0 is the 1st.
  final List<double> actual;
  final List<double>? other;

  /// Days in the month drawn.
  final int days;
  final int day;
  final LookColors look;
  final double text;

  /// 0 to 1.
  final double flown;

  const DayByDayPainter({
    required this.actual,
    required this.other,
    required this.days,
    required this.day,
    required this.look,
    required this.text,
    this.flown = 1,
  });

  /// Room for the comet's head too.
  static const right = 6.0;

  double get left => 44 * text;
  double get _bottom => 22 * text;

  double _x(int day, double width) =>
      days <= 1 ? left : left + (day - 1) / (days - 1) * (width - left - right);

  /// The day nearest [dx] on a chart [width] wide.
  int dayAt(double dx, double width) => days <= 1
      ? 1
      : (1 + (dx - left) / (width - left - right) * (days - 1)).round().clamp(
          1,
          days,
        );

  void _words(Canvas canvas, String words, Offset at, {bool centre = false}) {
    final painter = TextPainter(
      text: TextSpan(
        text: words,
        style: TextStyle(fontSize: 13 * text, color: look.mute),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    painter.paint(canvas, at - Offset(centre ? painter.width / 2 : 0, 0));
    painter.dispose();
  }

  @override
  void paint(Canvas canvas, Size size) {
    final top = [...actual, ...?other].fold(0.0, math.max) * 1.06;
    final floor = size.height - _bottom;
    if (top <= 0) {
      _words(
        canvas,
        'Nothing spent yet',
        Offset(size.width / 2, size.height / 2),
        centre: true,
      );
      return;
    }
    double y(double v) => 8 + (floor - 8) * (1 - v / top);
    final grid = Paint()
      ..color = look.thin
      ..strokeWidth = 1;
    for (final f in const [0.0, 0.5, 1.0]) {
      canvas.drawLine(
        Offset(left, y(top * f)),
        Offset(size.width, y(top * f)),
        grid,
      );
      _words(
        canvas,
        fmtMoneyCompact(top * f),
        Offset(0, y(top * f) - 8 * text),
      );
    }
    for (final d in {1, 10, 20, days}) {
      _words(canvas, '$d', Offset(_x(d, size.width), floor + 4), centre: true);
    }

    final points = [
      for (final (i, v) in actual.indexed) Offset(_x(i + 1, size.width), y(v)),
    ];
    void dots() {
      final other = this.other;
      if (other == null || other.isEmpty) return;
      dashLine(
        canvas,
        [
          for (var d = 1; d <= days; d++)
            Offset(_x(d, size.width), y(referenceBy(other, d, days)!)),
        ],
        Paint()
          ..color = look.isSpace ? kSpaceDots : look.ink
          ..strokeCap = StrokeCap.round
          ..style = PaintingStyle.stroke
          ..strokeWidth = look.isSpace ? 2 : 2.5,
        on: 0.5,
        off: 6,
      );
    }

    final x = _x(day, size.width);
    void line() => canvas.drawLine(
      Offset(x, 4),
      Offset(x, floor),
      Paint()
        ..color = look.line
        ..strokeWidth = 1.5,
    );

    if (look.isSpace) {
      // Behind the comet's head.
      line();
      dots();
      if (points.isNotEmpty) {
        final way = (points.length - 1) * flown, whole = way.floor();
        drawComet(canvas, [
          ...points.take(whole + 1),
          if (whole + 1 < points.length)
            Offset.lerp(points[whole], points[whole + 1], way - whole)!,
        ]);
      }
    } else if (points.isNotEmpty) {
      final way = Path()..moveTo(points.first.dx, points.first.dy);
      for (final p in points.skip(1)) {
        way.lineTo(p.dx, p.dy);
      }
      canvas
        ..drawPath(
          Path.from(way)
            ..lineTo(points.last.dx, floor)
            ..lineTo(points.first.dx, floor)
            ..close(),
          Paint()..color = kLookViolet.withValues(alpha: 0.35),
        )
        ..drawPath(
          way,
          Paint()
            ..color = look.ink
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2.5
            ..strokeJoin = StrokeJoin.round
            ..strokeCap = StrokeCap.round,
        );
    }
    if (!look.isSpace) {
      dots();
      line();
    }
    for (final (v, filled) in [
      (referenceBy(other, day, days), false),
      (day > actual.length ? null : actual[day - 1], true),
    ]) {
      // The comet's own head marks the day it has come to.
      if (v == null || (filled && look.isSpace && day == actual.length)) {
        continue;
      }
      canvas
        ..drawCircle(Offset(x, y(v)), 6, Paint()..color = look.ink)
        ..drawCircle(
          Offset(x, y(v)),
          filled ? 3.5 : 4.5,
          Paint()
            ..color = !filled
                ? look.bg
                : look.isSpace
                ? look.star
                : kLookViolet,
        );
    }
  }

  @override
  bool shouldRepaint(DayByDayPainter old) =>
      old.day != day ||
      old.days != days ||
      old.look != look ||
      old.text != text ||
      old.flown != flown ||
      !_same(old.actual, actual) ||
      !_same(old.other, other);
}
