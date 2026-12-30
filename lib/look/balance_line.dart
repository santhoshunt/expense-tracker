import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../models/dashboard_layout.dart' show kAheadDays;
import '../services/forward_series.dart';
import '../utils/format.dart';
import '../utils/haptics.dart';
import 'every_bill.dart' show billDay;
import 'look_charts.dart' show kLookViolet, dashLine;
import 'look_colors.dart';
import 'look_parts.dart' show kLookSide;

/// Whether nothing moves the balance on any day of [series].
bool balanceStays(ForwardSeries series) {
  final all = [for (final d in series.days) d.balance];
  return all.reduce(math.max) - all.reduce(math.min) < 1;
}

/// The balance of the next [kAheadDays] days as a line, from the bills and
/// the income the app knows about: a tap or a drag along it reads any day.
/// It opens on the lowest.
class LookBalanceLine extends StatefulWidget {
  final ForwardSeries series;
  final DateTime now;
  final bool hideIncome;

  const LookBalanceLine({
    super.key,
    required this.series,
    required this.now,
    required this.hideIncome,
  });

  @override
  State<LookBalanceLine> createState() => _LookBalanceLineState();
}

class _LookBalanceLineState extends State<LookBalanceLine> {
  /// The day picked; null for the lowest.
  DateTime? _day;

  List<ForwardDay> get _days => widget.series.days;

  int get _at {
    final picked = _days.indexWhere((d) => d.date == _day);
    return picked >= 0 ? picked : _days.indexOf(widget.series.lowest);
  }

  void _pick(int i) {
    final to = i.clamp(0, _days.length - 1);
    if (to == _at) return;
    Haptics.tick();
    setState(() => _day = _days[to].date);
  }

  String _words(int i) =>
      '${billDay(_days[i].date, now: widget.now)}, '
      '${fmtMoneyWhole(_days[i].balance)}';

  /// What moves the balance that day: "₹12,600 out, ₹900 in".
  String _moves(ForwardDay d) {
    double sum(bool income) => d.items
        .where((i) => (i.kind == ForwardKind.income) == income)
        .fold(0.0, (s, i) => s + i.bill.amount);
    final out = sum(false), came = sum(true);
    final words = [
      if (out > 0) '${fmtMoneyWhole(out)} out',
      if (came > 0)
        '${widget.hideIncome ? kMaskedAmount : fmtMoneyWhole(came)} in',
    ];
    return words.isEmpty ? 'Nothing due' : words.join(', ');
  }

  @override
  Widget build(BuildContext context) {
    final look = LookColors.of(context);
    final text = MediaQuery.textScalerOf(context).scale(13) / 13;
    final at = _at, day = _days[at];
    final painter = _LinePainter(
      balances: [for (final d in _days) d.balance],
      first: fmtDateCompact(_days.first.date),
      last: fmtDateCompact(_days.last.date),
      at: at,
      look: look,
      text: math.min(text, 1.6),
      font: DefaultTextStyle.of(context).style.fontFamily,
    );
    final figure = TextStyle(
      fontSize: 17,
      fontWeight: FontWeight.w600,
      color: asShown(day.balance, fmtMoneyWhole) < 0 ? look.out : look.ink,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    return Semantics(
      container: true,
      slider: true,
      label: 'Balance on each of the next $kAheadDays days',
      value: '${_words(at)}, ${_moves(day)}',
      increasedValue: at < _days.length - 1 ? _words(at + 1) : null,
      decreasedValue: at > 0 ? _words(at - 1) : null,
      onIncrease: at < _days.length - 1 ? () => _pick(at + 1) : null,
      onDecrease: at > 0 ? () => _pick(at - 1) : null,
      excludeSemantics: true,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(kLookSide, 14, kLookSide, 0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // One line each, whatever day is read: the line under them never
            // moves away from the finger.
            _OneLine(
              billDay(day.date, now: widget.now),
              TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w500,
                color: look.ink,
              ),
              end: fmtMoneyWhole(day.balance),
              endStyle: figure,
            ),
            _OneLine(
              _moves(day),
              TextStyle(fontSize: 14, color: look.mute),
              end: balanceStays(widget.series)
                  ? 'no change'
                  : day == widget.series.lowest
                  ? 'the lowest'
                  : 'after that',
              endStyle: TextStyle(fontSize: 14, color: look.mute),
            ),
            const SizedBox(height: 6),
            LayoutBuilder(
              builder: (context, box) {
                void read(Offset where) =>
                    _pick(painter.dayAt(where.dx, box.maxWidth));
                return GestureDetector(
                  key: const ValueKey('balance-line'),
                  behavior: HitTestBehavior.opaque,
                  onTapUp: (d) => read(d.localPosition),
                  // Only sideways: up and down is the page's.
                  onHorizontalDragStart: (d) => read(d.localPosition),
                  onHorizontalDragUpdate: (d) => read(d.localPosition),
                  child: CustomPaint(
                    size: Size(box.maxWidth, 112 + painter.foot),
                    painter: painter,
                  ),
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}

/// [start] and [end] on one line, both smaller before either is cut.
class _OneLine extends StatelessWidget {
  final String start;
  final TextStyle style;
  final String end;
  final TextStyle endStyle;

  const _OneLine(
    this.start,
    this.style, {
    required this.end,
    required this.endStyle,
  });

  @override
  Widget build(BuildContext context) => SizedBox(
    height: MediaQuery.textScalerOf(context).scale(style.fontSize!) * 1.35,
    child: Row(
      spacing: 10,
      children: [
        Expanded(
          child: FittedBox(
            fit: BoxFit.scaleDown,
            alignment: AlignmentDirectional.centerStart,
            child: Text(start, maxLines: 1, style: style),
          ),
        ),
        ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: MediaQuery.sizeOf(context).width * 0.5,
          ),
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(end, maxLines: 1, style: endStyle),
          ),
        ),
      ],
    ),
  );
}

class _LinePainter extends CustomPainter {
  final List<double> balances;
  final String first;
  final String last;
  final int at;
  final LookColors look;
  final double text;
  final String? font;

  const _LinePainter({
    required this.balances,
    required this.first,
    required this.last,
    required this.at,
    required this.look,
    required this.text,
    required this.font,
  });

  /// Room for the dot at the end.
  static const _right = 7.0;
  double get _left => 52 * text;

  /// Under the line: the first and the last day.
  double get foot => 22 * text;

  double _x(int i, double width) => balances.length <= 1
      ? _left
      : _left + i / (balances.length - 1) * (width - _left - _right);

  int dayAt(double dx, double width) => balances.length <= 1
      ? 0
      : ((dx - _left) / (width - _left - _right) * (balances.length - 1))
            .round()
            .clamp(0, balances.length - 1);

  TextPainter _words(String words) => TextPainter(
    text: TextSpan(
      text: words,
      style: TextStyle(fontSize: 13 * text, color: look.mute, fontFamily: font),
    ),
    textDirection: TextDirection.ltr,
  )..layout();

  @override
  void paint(Canvas canvas, Size size) {
    var low = balances.reduce(math.min), high = balances.reduce(math.max);
    // A flat line stands in the middle, with its one figure beside it.
    final flat = high - low < 1, all = high;
    if (flat) {
      low -= 1;
      high += 1;
    }
    const top = 9.0;
    final floor = size.height - foot - 8;
    double y(double v) => top + (high - v) / (high - low) * (floor - top);

    // The highest and the lowest it gets, and nothing at all between them.
    final marks = [
      if (flat) all else ...[high, low],
      if (!flat && low < 0 && high > 0) 0.0,
    ];
    final taken = <double>[];
    for (final v in marks) {
      canvas.drawLine(
        Offset(_left, y(v)),
        Offset(size.width, y(v)),
        Paint()
          ..color = v == 0 ? look.line : look.thin
          ..strokeWidth = v == 0 ? 1.5 : 1,
      );
      final words = _words(fmtMoneyCompact(v));
      final under = y(v) - words.height / 2;
      if (taken.every((t) => (t - under).abs() >= words.height)) {
        taken.add(under);
        words.paint(canvas, Offset(0, under));
      }
      words.dispose();
    }
    for (final (words, right) in [(first, false), (last, true)]) {
      final painter = _words(words);
      painter.paint(
        canvas,
        Offset(
          right ? size.width - painter.width : _left,
          size.height - painter.height,
        ),
      );
      painter.dispose();
    }

    final points = [
      for (final (i, v) in balances.indexed) Offset(_x(i, size.width), y(v)),
    ];
    final path = Path()..moveTo(points.first.dx, points.first.dy);
    for (final p in points.skip(1)) {
      path.lineTo(p.dx, p.dy);
    }
    canvas.drawPath(
      Path.from(path)
        ..lineTo(points.last.dx, floor)
        ..lineTo(points.first.dx, floor)
        ..close(),
      Paint()..color = kLookViolet.withValues(alpha: look.isSpace ? 0.2 : 0.16),
    );
    canvas.drawPath(
      path,
      Paint()
        ..color = kLookViolet
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.5
        ..strokeJoin = StrokeJoin.round
        ..strokeCap = StrokeCap.round,
    );

    final dot = points[at];
    dashLine(
      canvas,
      [Offset(dot.dx, 2), Offset(dot.dx, floor)],
      Paint()
        ..color = look.ink
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5,
      on: 3,
      off: 4,
    );
    canvas.drawCircle(dot, 7, Paint()..color = look.page);
    canvas.drawCircle(dot, 5, Paint()..color = look.ink);
  }

  @override
  bool shouldRepaint(_LinePainter old) =>
      old.at != at ||
      old.text != text ||
      old.look != look ||
      old.first != first ||
      old.last != last ||
      old.balances.length != balances.length ||
      Iterable<int>.generate(
        balances.length,
      ).any((i) => old.balances[i] != balances[i]);
}
