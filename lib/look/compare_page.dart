import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../providers/finance_provider.dart';
import '../screens/app_nav.dart' show goReview;
import '../services/comparison_series.dart';
import '../services/spend_comparison.dart';
import '../utils/format.dart';
import '../utils/haptics.dart';
import '../widgets/motion.dart';
import 'look_charts.dart';
import 'look_colors.dart';
import 'look_parts.dart';
import 'month_page.dart' show ordinalDay, signedMoney;
import 'space_paint.dart' show drawComet;

/// What a month is set against.
enum LookAgainst { lastMonth, usual, lastYear }

/// Opens [month] day by day beside another one.
void openLookCompare(
  BuildContext context,
  DateTime month, {
  LookAgainst against = LookAgainst.lastMonth,
}) => openLookPage(
  context,
  'compare',
  (_) => LookComparePage(month: month, against: against),
);

class LookComparePage extends StatelessWidget {
  final DateTime month;
  final LookAgainst against;

  const LookComparePage({
    super.key,
    required this.month,
    required this.against,
  });

  @override
  Widget build(BuildContext context) => LookPage(
    title: 'Day by day',
    body: SingleChildScrollView(
      padding: const EdgeInsets.only(bottom: 24),
      child: LookDayByDay(month: month, against: against, withFigure: true),
    ),
  );
}

/// A month's spending day by day beside last month's, a usual month's or last
/// year's, on the day a drag on the chart or the slider picks. Confirmed
/// payments only, as Trends counts; what waits for review is named. The day's
/// change stands over it, large, where [withFigure].
class LookDayByDay extends StatefulWidget {
  final DateTime month;
  final LookAgainst against;
  final bool withFigure;

  const LookDayByDay({
    super.key,
    required this.month,
    this.against = LookAgainst.lastMonth,
    required this.withFigure,
  });

  @override
  State<LookDayByDay> createState() => _LookDayByDayState();
}

class _LookDayByDayState extends State<LookDayByDay> {
  late LookAgainst _against = widget.against;

  /// The picked day; null is the last one with figures.
  int? _day;

  final _series = Kept<ComparisonSeries>();

  void _pick(int day) {
    if (day == _day) return;
    Haptics.tick();
    setState(() => _day = day);
  }

  @override
  Widget build(BuildContext context) {
    final look = LookColors.of(context);
    final finance = context.watch<FinanceProvider>();
    final now = finance.figuresNow;
    final s = _series.of(
      (finance.revision, DateTime(now.year, now.month, now.day)),
      () => buildComparisonSeries(
        finance,
        widget.month,
        now: now,
        lastMonthOnRecord:
            buildMonthComparison(
              finance,
              widget.month,
              now: now,
            ).vsPrevious.state !=
            CompareState.notEnoughHistory,
      ),
    );
    final before = monthFormat.format(s.previousMonth);
    final yearBefore = DateTime(s.month.year - 1, s.month.month);
    final choices = <LookAgainst, (String, List<double>?, String)>{
      LookAgainst.lastMonth: (
        before,
        s.lastMonth,
        '$before is not fully on record.',
      ),
      LookAgainst.usual: (
        'Usual',
        s.usual,
        'A usual month needs two complete months on record.',
      ),
      LookAgainst.lastYear: (
        fmtMonth(yearBefore),
        s.lastYear,
        '${fmtMonth(yearBefore)} is not fully on record.',
      ),
    };
    // The one asked for, else one there is.
    final against = choices[_against]!.$2 != null
        ? _against
        : choices.keys.where((k) => choices[k]!.$2 != null).firstOrNull;
    final (other, reference, _) = choices[against] ?? ('', null, '');

    final month = monthFormat.format(s.month);
    final day = (_day ?? s.today).clamp(1, s.days);
    final spent = day > s.today ? null : s.confirmed[day - 1];
    final then = referenceBy(reference, day, s.days);
    // The other month taken whole on the last day, as the cards compare.
    String by(String name) =>
        day >= s.days ? 'all of $name' : '$name by the ${ordinalDay(day)}';
    final otherBy = against == LookAgainst.usual
        ? day >= s.days
              ? 'a usual month'
              : 'your usual by the ${ordinalDay(day)}'
        : by(other);
    String capital(String text) => text[0].toUpperCase() + text.substring(1);

    final text = MediaQuery.textScalerOf(context).scale(1).clamp(1.0, 1.3);
    DayByDayPainter painterAt(double flown) => DayByDayPainter(
      actual: s.confirmed,
      other: reference,
      days: s.days,
      day: day,
      look: look,
      text: text,
      flown: flown,
    );
    final painter = painterAt(1);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!widget.withFigure)
          const SizedBox.shrink()
        else if (spent != null && then != null)
          LookFigure(
            figure: negligibleDelta(spent - then)
                ? 'The same'
                : signedMoney(spent - then),
            sub: 'in $month, against $otherBy',
          )
        else
          LookFigure(
            figure: fmtMoneyWhole(spent ?? then ?? 0),
            sub: spent == null && then != null
                ? otherBy
                : 'spent in ${by(month)}',
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(kLookSide, 14, kLookSide, 0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              LookChoices([
                for (final MapEntry(:key, value: (name, values, _))
                    in choices.entries)
                  LookChip(
                    name,
                    on: key == against,
                    onTap: values == null
                        ? null
                        : () => setState(() => _against = key),
                  ),
              ]),
              for (final (_, values, why) in choices.values)
                if (values == null) LookNote(why),
              const SizedBox(height: 14),
              LayoutBuilder(
                builder: (context, box) => Semantics(
                  label: [
                    '$month, ${fmtMoneyWhole(s.confirmed.lastOrNull ?? 0)} '
                        'by the ${ordinalDay(s.today)}',
                    if (reference != null)
                      '$other, ${fmtMoneyWhole(reference.last)} in all',
                  ].join(', '),
                  excludeSemantics: true,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTapUp: (d) =>
                        _pick(painter.dayAt(d.localPosition.dx, box.maxWidth)),
                    onHorizontalDragStart: (d) =>
                        _pick(painter.dayAt(d.localPosition.dx, box.maxWidth)),
                    onHorizontalDragUpdate: (d) =>
                        _pick(painter.dayAt(d.localPosition.dx, box.maxWidth)),
                    child: RepaintBoundary(
                      // In space the comet flies in, once.
                      child: TweenAnimationBuilder<double>(
                        tween: Tween(begin: look.isSpace ? 0 : 1, end: 1),
                        duration: motionDuration(
                          context,
                          const Duration(milliseconds: 1400),
                        ),
                        curve: Curves.easeInOutCubic,
                        builder: (_, flown, _) => CustomPaint(
                          size: Size(box.maxWidth, 220),
                          painter: painterAt(flown),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              SizedBox(
                height: 48,
                child: Slider(
                  // The day under its place on the chart.
                  padding: EdgeInsets.only(
                    left: painter.left,
                    right: DayByDayPainter.right,
                  ),
                  value: day.toDouble(),
                  min: 1,
                  max: s.days.toDouble(),
                  semanticFormatterCallback: (v) => fmtDayHeading(
                    DateTime(s.month.year, s.month.month, v.round()),
                  ),
                  onChanged: (v) => _pick(v.round()),
                ),
              ),
            ],
          ),
        ),
        LookSection(
          children: [
            LookMoneyLine(
              leading: const _Key(kLookViolet),
              title: capital(by(month)),
              sub: spent == null ? 'No figures after today' : '',
              figure: spent == null ? '' : fmtMoneyWhole(spent),
            ),
            if (then != null)
              LookMoneyLine(
                leading: const _Key(null),
                title: capital(otherBy),
                figure: fmtMoneyWhole(then),
              ),
            if (reference != null && day < s.days)
              LookNote(
                against == LookAgainst.usual
                    ? 'A usual month ${fmtMoneyWhole(reference.last)}'
                    : 'All of $other ${fmtMoneyWhole(reference.last)}',
              ),
            if (s.waiting > 0)
              LookLine(
                title: '${fmtMoneyWhole(s.waiting)} more waits for review',
                sub: 'It counts once you confirm it',
                opens: true,
                onTap: () => goReview(context),
              ),
          ],
        ),
      ],
    );
  }
}

/// How a line of the chart is drawn: filled in its colour, or dots.
class _Key extends StatelessWidget {
  final Color? color;

  const _Key(this.color);

  @override
  Widget build(BuildContext context) {
    final look = LookColors.of(context);
    final ink = look.isSpace && color == null ? kSpaceDots : look.ink;
    return ExcludeSemantics(
      child: SizedBox(
        width: 26,
        child: color == null
            ? Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  for (var i = 0; i < 4; i++)
                    CircleAvatar(radius: 1.6, backgroundColor: ink),
                ],
              )
            : look.isSpace
            ? CustomPaint(size: const Size(26, 14), painter: _CometKey())
            : Container(
                height: 14,
                decoration: BoxDecoration(
                  color: color,
                  border: Border(top: BorderSide(color: ink, width: 2.5)),
                ),
              ),
      ),
    );
  }
}

class _CometKey extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    // The chart's own comet, half its size.
    canvas.scale(0.5);
    drawComet(canvas, [
      Offset(4, size.height * 1.5),
      Offset(size.width * 2 - 12, size.height * 0.7),
    ]);
  }

  @override
  bool shouldRepaint(_CometKey old) => false;
}
