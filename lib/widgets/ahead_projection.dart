import 'dart:math' as math;
import 'dart:ui' show PathMetric;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/dashboard_layout.dart' show kAheadDays;
import '../providers/finance_provider.dart';
import '../providers/settings_provider.dart';
import '../services/forward_series.dart';
import '../services/recurring_detector.dart';
import '../services/safe_to_spend.dart' show DueBill;
import '../services/subscriptions.dart';
import '../utils/app_theme.dart';
import '../utils/format.dart';
import '../utils/haptics.dart';
import 'dashboard_fold.dart';
import 'emi_plan_editor.dart';
import 'motion.dart';
import 'reminder_editor_dialog.dart';
import 'section_label.dart';

/// The clock the Ahead section reads today from. Tests move it across
/// midnight; nothing else should.
@visibleForTesting
DateTime Function() aheadClock = DateTime.now;

/// The Ahead tab's Expected balance section: the balance each of the next
/// [kAheadDays] days leaves, from the headline net balance less spend
/// waiting for review, with the bills, subscriptions, savings and income
/// the app knows about laid out day by day. Rolling from today whatever
/// month the other tabs show.
class AheadProjection extends StatefulWidget {
  final FinanceProvider finance;

  /// The dashboard's detected patterns (normal mode).
  final List<RecurringHit> patterns;

  /// A detected payment's actions, by its [RecurringHit.key], as the
  /// dashboard opens them; null when it has none to open.
  final VoidCallback? Function(BuildContext context, String key)?
  detectedActions;

  const AheadProjection({
    super.key,
    required this.finance,
    required this.patterns,
    this.detectedActions,
  });

  @override
  State<AheadProjection> createState() => _AheadProjectionState();
}

class _AheadProjectionState extends State<AheadProjection> {
  /// Today. The PageView disposes Ahead on leaving it, so every visit
  /// starts on today. Its fold keeps the chosen day while folded: the
  /// section is not built then, and would come back on today.
  late int _selected =
      (DashboardFoldScope.memoryOf(context)?[AheadProjection] as int?) ?? 0;
  bool _dragging = false;
  final List<GlobalKey> _rowKeys = [];

  ForwardSeries? _series;
  double _headline = 0;
  double _waiting = 0;
  ({Object rev, String hidden, DateTime day})? _seriesKey;

  ForwardSeries _seriesFor(String hiddenKey) {
    final finance = widget.finance;
    final now = aheadClock();
    final day = DateTime(now.year, now.month, now.day);
    final k = _seriesKey;
    final cached = _series;
    if (cached != null &&
        k != null &&
        identical(k.rev, finance.revision) &&
        k.hidden == hiddenKey &&
        k.day == day) {
      return cached;
    }
    final ahead = aheadSeries(
      finance,
      patterns: widget.patterns,
      hidden: context.read<SettingsProvider>().hiddenUpcoming,
      now: now,
    );
    final series = ahead.series;
    _series = series;
    _headline = ahead.headline;
    _waiting = ahead.waiting;
    _seriesKey = (rev: finance.revision, hidden: hiddenKey, day: day);
    while (_rowKeys.length < series.days.length) {
      _rowKeys.add(GlobalKey());
    }
    return series;
  }

  /// Brings the chosen day's row into view after the frame. Only the page's
  /// own vertical list scrolls, never the dashboard's PageView.
  void _scrollToSelected() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _selected >= _rowKeys.length) return;
      final ctx = _rowKeys[_selected].currentContext;
      final box = ctx?.findRenderObject();
      if (ctx == null || box == null) return;
      final scrollable = Scrollable.maybeOf(ctx);
      if (scrollable == null) return;
      scrollable.position.ensureVisible(
        box,
        alignment: 0.1,
        duration: motionDuration(context, const Duration(milliseconds: 250)),
        curve: Curves.easeOutCubic,
      );
    });
  }

  void _select(int i) {
    if (i == _selected) return;
    setState(() => _selected = i);
    DashboardFoldScope.memoryOf(context)?[AheadProjection] = i;
  }

  @override
  Widget build(BuildContext context) {
    final hiddenKey = context.select<SettingsProvider, String>(
      (s) => hiddenListKey(s.hiddenUpcoming),
    );
    final hideIncome = context.select<SettingsProvider, bool>(
      (s) => s.hideIncome,
    );
    final calendar = context.select<SettingsProvider, bool>(
      (s) => s.aheadCalendar,
    );
    final series = _seriesFor(hiddenKey);
    final selected = _selected.clamp(0, series.days.length - 1);
    final muted = Theme.of(context).textTheme.bodySmall?.copyWith(
      color: Theme.of(context).colorScheme.onSurfaceVariant,
    );
    final view = (series: series, hideIncome: hideIncome, selected: selected);

    // The fold heading's and the other cards' inset: the fold adds none.
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: AppSpace.card),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _Headline(series: series),
          const SizedBox(height: 12),
          SegmentedButton<bool>(
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(
                value: false,
                icon: Icon(Icons.show_chart),
                label: Text('Chart'),
              ),
              ButtonSegment(
                value: true,
                icon: Icon(Icons.calendar_month),
                label: Text('Calendar'),
              ),
            ],
            selected: {calendar},
            onSelectionChanged: (s) =>
                context.read<SettingsProvider>().setAheadCalendar(s.first),
          ),
          const SizedBox(height: 8),
          if (calendar) ...[
            _DayCalendar(
              view: view,
              onSelect: (i) {
                Haptics.tick();
                _select(i);
                _scrollToSelected();
              },
            ),
            const SizedBox(height: 4),
            Text('Tap a day. The list below follows it.', style: muted),
          ] else ...[
            _BalanceChart(
              height: 132,
              view: view,
              dragging: _dragging,
              onDragStart: () => setState(() => _dragging = true),
              onSelect: _select,
              onDragEnd: () {
                setState(() => _dragging = false);
                _scrollToSelected();
              },
              // Also called for every tap or swipe that never became a long
              // press, so it only clears a drag and never scrolls the list.
              onDragCancel: () {
                if (_dragging) setState(() => _dragging = false);
              },
            ),
            const SizedBox(height: 4),
            Text(
              'Press and hold, then drag. The list below follows the day.',
              style: muted,
            ),
          ],
          const Divider(height: 24),
          _Totals(
            series: series,
            headline: _headline,
            waiting: _waiting,
            hideIncome: hideIncome,
          ),
          const Divider(height: 24),
          const SectionLabel('Day by day'),
          _DayRows(
            view: view,
            rowKeys: _rowKeys,
            finance: widget.finance,
            detectedActions: widget.detectedActions,
          ),
        ],
      ),
    );
  }
}

typedef _View = ({ForwardSeries series, bool hideIncome, int selected});

/// "Today, Fri 30 Oct" on day 0, "Sat 31 Oct" after.
String _dayLabel(ForwardSeries s, int i) {
  final d = fmtCountIn(s.days[i].date);
  return i == 0 ? 'Today, $d' : d;
}

/// "+₹85,000" for money in, "−₹5,000" otherwise; masked income when Hide
/// income is on.
String _signedText(ForwardItem item, bool hideIncome) {
  if (item.kind == ForwardKind.income) {
    return hideIncome ? kMaskedAmount : '+${fmtMoneyWhole(item.bill.amount)}';
  }
  return fmtMoneyWhole(-item.bill.amount);
}

Color _signedColor(BuildContext context, ForwardItem item) =>
    switch (item.kind) {
      ForwardKind.spend => Theme.of(context).colorScheme.error,
      ForwardKind.income => AppColors.of(context).green,
      ForwardKind.savings => Theme.of(context).colorScheme.onSurface,
    };

Color _balanceColor(BuildContext context, double v) => v < 0
    ? Theme.of(context).colorScheme.error
    : Theme.of(context).colorScheme.onSurface;

Color _lowestColor(BuildContext context, double v) =>
    v < 0 ? Theme.of(context).colorScheme.error : AppColors.of(context).orange;

/// The balance on the last day, and the lowest one on the way.
class _Headline extends StatelessWidget {
  final ForwardSeries series;

  const _Headline({required this.series});

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final muted = text.bodySmall?.copyWith(
      color: Theme.of(context).colorScheme.onSurfaceVariant,
    );
    final last = series.last;
    final lowest = series.lowest;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Expected on ${fmtCountIn(last.date)}', style: muted),
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: AlignmentDirectional.centerStart,
                child: Text(
                  fmtMoneyWhole(last.balance),
                  style: text.headlineSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                    color: _balanceColor(context, last.balance),
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(width: 12),
        Flexible(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                'Lowest · ${fmtCountIn(lowest.date)}',
                style: muted,
                textAlign: TextAlign.end,
              ),
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: AlignmentDirectional.centerEnd,
                child: Text(
                  fmtMoneyWhole(lowest.balance),
                  style: text.titleMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                    color: _lowestColor(context, lowest.balance),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// The 31-day balance line. Only a long press selects a day, so a plain
/// swipe still turns the dashboard page; the marker stays after the finger
/// lifts, the readout bubble does not.
class _BalanceChart extends StatelessWidget {
  final double height;
  final _View view;
  final bool dragging;
  final VoidCallback onDragStart;
  final ValueChanged<int> onSelect;
  final VoidCallback onDragEnd;
  final VoidCallback onDragCancel;

  const _BalanceChart({
    required this.height,
    required this.view,
    required this.dragging,
    required this.onDragStart,
    required this.onSelect,
    required this.onDragEnd,
    required this.onDragCancel,
  });

  @override
  Widget build(BuildContext context) {
    final series = view.series;
    final n = series.days.length;
    final scheme = Theme.of(context).colorScheme;
    final colors = AppColors.of(context);
    final lowest = series.lowest;
    return Semantics(
      label:
          'Expected balance for the next $kAheadDays days, lowest '
          '${fmtMoneyWhole(lowest.balance)} on ${fmtCountIn(lowest.date)}, '
          '${fmtMoneyWhole(series.last.balance)} on '
          '${fmtCountIn(series.last.date)}',
      excludeSemantics: true,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final width = constraints.maxWidth;
          final painter = _BalanceLinePainter(
            balances: [for (final d in series.days) d.balance],
            dates: [for (final d in series.days) d.date],
            selected: view.selected,
            lowest: series.days.indexOf(lowest),
            line: scheme.primary,
            guide: scheme.onSurfaceVariant,
            grid: scheme.outlineVariant,
            ring: colors.orange,
            edge: Colors.white,
            labelStyle:
                Theme.of(context).textTheme.labelSmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ) ??
                TextStyle(color: scheme.onSurfaceVariant),
            textDirection: Directionality.of(context),
            textScaler: MediaQuery.textScalerOf(context),
          );
          // The painter's own plot, so a finger lands on the day under it.
          final plot = painter.layout(Size(width, height)).plot;
          int dayAt(double dx) => n <= 1 || plot.width <= 0
              ? 0
              : ((dx - plot.left) / plot.width * (n - 1)).round().clamp(
                  0,
                  n - 1,
                );
          var current = view.selected;
          void move(double dx) {
            final i = dayAt(dx);
            if (i == current) return;
            current = i;
            Haptics.tick();
            onSelect(i);
          }

          final x = n <= 1
              ? plot.left
              : plot.left + view.selected / (n - 1) * plot.width;
          final bubbleWidth = math.min(200.0, width * 0.6);
          final onLeft = x > width / 2;
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onLongPressStart: (d) {
              Haptics.tick();
              onDragStart();
              current = dayAt(d.localPosition.dx);
              onSelect(current);
            },
            onLongPressMoveUpdate: (d) => move(d.localPosition.dx),
            onLongPressEnd: (_) => onDragEnd(),
            // A pointer the system cancels after the press was accepted (the
            // back-edge gesture, the notification shade) ends here, not in
            // onLongPressEnd.
            onLongPressCancel: onDragCancel,
            child: SizedBox(
              height: height,
              width: width,
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  Positioned.fill(child: CustomPaint(painter: painter)),
                  if (dragging)
                    Positioned(
                      top: 0,
                      left: onLeft
                          ? null
                          : math.min(x + 10, width - bubbleWidth),
                      right: onLeft
                          ? math.min(width - x + 10, width - bubbleWidth)
                          : null,
                      width: bubbleWidth,
                      child: IgnorePointer(child: _ReadoutBubble(view: view)),
                    ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

/// The chosen day while a finger drags: its date, the balance it leaves
/// and up to three of its payments.
class _ReadoutBubble extends StatelessWidget {
  final _View view;

  const _ReadoutBubble({required this.view});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final day = view.series.days[view.selected];
    final shown = day.items.take(3).toList();
    final more = day.items.length - shown.length;
    return Container(
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(AppRadius.control),
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            _dayLabel(view.series, view.selected),
            style: text.labelMedium?.copyWith(fontWeight: FontWeight.w600),
          ),
          Text(
            'Balance after ${fmtMoneyWhole(day.balance)}',
            style: text.bodySmall?.copyWith(
              color: _balanceColor(context, day.balance),
            ),
          ),
          for (final item in shown)
            Row(
              children: [
                Expanded(
                  child: Text(
                    item.bill.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: text.bodySmall,
                  ),
                ),
                const SizedBox(width: 6),
                Text(
                  _signedText(item, view.hideIncome),
                  style: text.bodySmall?.copyWith(
                    color: _signedColor(context, item),
                  ),
                ),
              ],
            ),
          if (more > 0)
            Text(
              'and $more more',
              style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
            ),
        ],
      ),
    );
  }
}

typedef _Plot = ({
  Rect plot,
  double lo,
  double hi,
  List<(double level, double top, TextPainter label)> levels,
});

class _BalanceLinePainter extends CustomPainter {
  final List<double> balances;
  final List<DateTime> dates;
  final int selected;
  final int lowest;
  final Color line;
  final Color guide;
  final Color grid;
  final Color ring;
  final Color edge;
  final TextStyle labelStyle;
  final TextDirection textDirection;
  final TextScaler textScaler;

  _BalanceLinePainter({
    required this.balances,
    required this.dates,
    required this.selected,
    required this.lowest,
    required this.line,
    required this.guide,
    required this.grid,
    required this.ring,
    required this.edge,
    required this.labelStyle,
    required this.textDirection,
    required this.textScaler,
  });

  TextPainter _text(String s, {bool bold = false}) => TextPainter(
    text: TextSpan(
      text: s,
      style: bold
          ? labelStyle.copyWith(fontWeight: FontWeight.w700)
          : labelStyle,
    ),
    textDirection: textDirection,
    textScaler: textScaler,
    maxLines: 1,
  )..layout();

  /// Kept clear round the plot: the lowest ring's 5dp radius and half its
  /// 2dp stroke, which covers the chosen dot's 5.5dp too. A marker on the
  /// first or last day, or at the top or bottom, stays whole.
  static const _inset = 6.0;

  /// Between a grid label and the plot, and above the day labels.
  static const _gap = 6.0;

  /// [layout]'s answer and the size it was for. The chart asks for it in
  /// build, to map a finger, and paint asks again: its labels are laid out
  /// once for this painter, not on every call.
  Size? _plotSize;
  _Plot? _plot;

  /// The day labels under the plot, laid out once for this painter.
  late final TextPainter _chosenLabel = _text(
    fmtDateCompact(dates[selected]),
    bold: true,
  );
  late final TextPainter _firstLabel = _text(fmtDateCompact(dates[0]));
  late final TextPainter _lastLabel = _text(fmtDateCompact(dates.last));

  /// The plot's rect in [size], the balance range and the labelled grid
  /// levels. A left gutter as wide as the widest grid label holds the
  /// labels beside the line, not on it; the day labels sit under it. The
  /// chart maps a finger through the same rect.
  _Plot layout(Size size) {
    if (size == _plotSize) return _plot!;
    _plotSize = size;
    return _plot = _layout(size);
  }

  _Plot _layout(Size size) {
    var lo = balances.isEmpty ? 0.0 : balances.reduce(math.min);
    var hi = balances.isEmpty ? 0.0 : balances.reduce(math.max);
    if (hi - lo < 1) {
      lo -= 1;
      hi += 1;
    }
    const top = _inset;
    final bottom = size.height - _text('9 Sep').height - _gap - _inset;
    double yFor(double v) => top + (hi - v) / (hi - lo) * (bottom - top);

    // Two dashed grid lines at round rupee levels inside the range; at
    // large text a label that would overlap the other is left out.
    final span = hi - lo;
    final unit = math
        .pow(10, (math.log(span / 2) / math.ln10).floor())
        .toDouble();
    final levels = <(double, double, TextPainter)>[];
    for (final level in <double>{
      for (final share in const [0.25, 0.75])
        ((lo + span * share) / unit).round() * unit,
    }.where((v) => v >= lo && v <= hi)) {
      final label = _text(fmtMoneyCompact(level));
      final labelTop = (yFor(level) - label.height / 2)
          .clamp(0.0, math.max(0.0, bottom + _inset - label.height))
          .toDouble();
      if (levels.any(
        (g) => labelTop < g.$2 + g.$3.height && g.$2 < labelTop + label.height,
      )) {
        continue;
      }
      levels.add((level, labelTop, label));
    }
    final gutter = levels.isEmpty
        ? 0.0
        : levels.map((g) => g.$3.width).reduce(math.max) + _gap;
    return (
      plot: Rect.fromLTRB(gutter + _inset, top, size.width - _inset, bottom),
      lo: lo,
      hi: hi,
      levels: levels,
    );
  }

  @override
  void paint(Canvas canvas, Size size) {
    final n = balances.length;
    if (n == 0) return;
    final (:plot, :lo, :hi, :levels) = layout(size);
    if (plot.width <= 0 || plot.height <= 0) return;
    final top = plot.top;
    final bottom = plot.bottom;
    final gutter = plot.left - _inset;
    double xFor(int i) =>
        n <= 1 ? plot.left : plot.left + i / (n - 1) * plot.width;
    double yFor(double v) => top + (hi - v) / (hi - lo) * plot.height;

    final gridPaint = Paint()
      ..color = grid
      ..strokeWidth = 1;
    for (final (level, labelTop, label) in levels) {
      final y = yFor(level);
      _dashed(canvas, Offset(gutter, y), Offset(size.width, y), gridPaint);
      label.paint(canvas, Offset(gutter - _gap - label.width, labelTop));
    }

    // Area and line.
    final path = Path()..moveTo(xFor(0), yFor(balances[0]));
    for (var i = 1; i < n; i++) {
      path.lineTo(xFor(i), yFor(balances[i]));
    }
    final area = Path.from(path)
      ..lineTo(xFor(n - 1), bottom)
      ..lineTo(xFor(0), bottom)
      ..close();
    canvas.drawPath(area, Paint()..color = line.withValues(alpha: 0.12));
    canvas.drawPath(
      path,
      Paint()
        ..color = line
        ..strokeWidth = 2
        ..style = PaintingStyle.stroke
        ..strokeJoin = StrokeJoin.round,
    );

    // The lowest day's ring.
    canvas.drawCircle(
      Offset(xFor(lowest), yFor(balances[lowest])),
      5,
      Paint()
        ..color = ring
        ..strokeWidth = 2
        ..style = PaintingStyle.stroke,
    );

    // The chosen day: guide, dot with a white edge.
    final sx = xFor(selected);
    _dashed(
      canvas,
      Offset(sx, top),
      Offset(sx, bottom),
      Paint()
        ..color = guide
        ..strokeWidth = 1,
    );
    final dot = Offset(sx, yFor(balances[selected]));
    canvas.drawCircle(dot, 5.5, Paint()..color = edge);
    canvas.drawCircle(dot, 4, Paint()..color = line);

    // Day labels under the plot, from the gutter to the right edge: first,
    // chosen (bold) and last; an end label that would touch the chosen one
    // is left out.
    final labelY = bottom + _inset + _gap;
    final chosen = _chosenLabel;
    final chosenX = (sx - chosen.width / 2)
        .clamp(gutter, math.max(gutter, size.width - chosen.width))
        .toDouble();
    chosen.paint(canvas, Offset(chosenX, labelY));
    if (selected != 0) {
      final first = _firstLabel;
      if (gutter + first.width + 8 < chosenX) {
        first.paint(canvas, Offset(gutter, labelY));
      }
    }
    if (selected != n - 1) {
      final last = _lastLabel;
      final lastX = size.width - last.width;
      if (chosenX + chosen.width + 8 < lastX) {
        last.paint(canvas, Offset(lastX, labelY));
      }
    }
  }

  @override
  bool shouldRepaint(_BalanceLinePainter old) =>
      old.selected != selected ||
      old.lowest != lowest ||
      old.line != line ||
      old.guide != guide ||
      old.grid != grid ||
      old.ring != ring ||
      old.labelStyle != labelStyle ||
      old.textScaler != textScaler ||
      !_sameList(old.balances, balances) ||
      // The day labels: a new day with unchanged balances still moves them.
      !listEquals(old.dates, dates);

  static bool _sameList(List<double> a, List<double> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}

/// A dashed line from [a] to [b], 3 on and 3 off.
void _dashed(Canvas canvas, Offset a, Offset b, Paint paint) {
  final length = (b - a).distance;
  if (length <= 0) return;
  final dir = (b - a) / length;
  for (var d = 0.0; d < length; d += 6) {
    canvas.drawLine(a + dir * d, a + dir * math.min(d + 3, length), paint);
  }
}

/// What the 31 days add up to, and where the line starts.
class _Totals extends StatelessWidget {
  final ForwardSeries series;
  final double headline;
  final double waiting;
  final bool hideIncome;

  const _Totals({
    required this.series,
    required this.headline,
    required this.waiting,
    required this.hideIncome,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final muted = text.bodySmall?.copyWith(color: scheme.onSurfaceVariant);
    final subs = series.spendSubscriptions;
    final reminders = series.spendReminders;
    final income = series.income;
    final allSalary = series.days
        .expand((d) => d.items)
        .where((i) => i.kind == ForwardKind.income)
        .every((i) => i.categoryId == 'salary');
    final incomeText = hideIncome ? kMaskedAmount : '+${fmtMoneyWhole(income)}';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Spending subscriptions', style: muted),
                  Text(
                    fmtMoneyWhole(subs + reminders),
                    style: text.titleMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                      color: scheme.error,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(
                    'Savings subscriptions',
                    style: muted,
                    textAlign: TextAlign.end,
                  ),
                  Text(
                    fmtMoneyWhole(series.savings),
                    style: text.titleMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                      color: scheme.onSurface,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        if (subs > 0 && reminders > 0) ...[
          const SizedBox(height: 4),
          Text(
            joinFacts([
              'Subscriptions ${fmtMoneyWhole(subs)}',
              'reminders ${fmtMoneyWhole(reminders)}',
            ]),
            style: muted,
          ),
        ],
        const SizedBox(height: 4),
        Text(
          joinFacts([
            'From ${fmtMoneyWhole(headline)} today',
            if (waiting > 0) 'waiting for review ${fmtMoneyWhole(-waiting)}',
            if (series.cardEmi > 0)
              'card EMI bills ${fmtMoneyWhole(-series.cardEmi)}',
            if (income > 0) '${allSalary ? 'salary' : 'income'} $incomeText',
          ]),
          style: muted,
        ),
        const SizedBox(height: 4),
        Text(
          'Only the bills, subscriptions, savings and income the app knows '
          'about move this balance.',
          style: muted,
        ),
      ],
    );
  }
}

/// The 31 days as a Monday-first calendar with a dot per kind of payment.
class _DayCalendar extends StatelessWidget {
  final _View view;
  final ValueChanged<int> onSelect;

  const _DayCalendar({required this.view, required this.onSelect});

  @override
  Widget build(BuildContext context) {
    final series = view.series;
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final colors = AppColors.of(context);
    final lowest = series.days.indexOf(series.lowest);
    final lead = series.days.first.date.weekday - 1;
    final cells = lead + series.days.length;
    final rows = (cells / 7).ceil();
    const initials = ['M', 'T', 'W', 'T', 'F', 'S', 'S'];

    Widget cell(int i) {
      final day = series.days[i];
      final kinds = {for (final it in day.items) it.kind};
      final label = day.date.day == 1
          ? fmtDateCompact(day.date)
          : '${day.date.day}';
      final content = Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            label,
            style: text.bodyMedium?.copyWith(
              fontWeight: i == 0 ? FontWeight.w700 : null,
            ),
          ),
          Container(
            margin: const EdgeInsets.only(top: 1),
            height: 2,
            width: 14,
            color: i == 0 ? scheme.primary : Colors.transparent,
          ),
          const SizedBox(height: 3),
          SizedBox(
            height: 5,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final (kind, color) in [
                  (ForwardKind.spend, scheme.error),
                  (ForwardKind.income, colors.green),
                  (ForwardKind.savings, colors.blue),
                ])
                  if (kinds.contains(kind))
                    Container(
                      width: 5,
                      height: 5,
                      margin: const EdgeInsets.symmetric(horizontal: 1),
                      decoration: BoxDecoration(
                        color: color,
                        shape: BoxShape.circle,
                      ),
                    ),
              ],
            ),
          ),
        ],
      );
      return Semantics(
        button: true,
        selected: i == view.selected,
        label: _dayLabel(series, i),
        excludeSemantics: true,
        // excludeSemantics drops the InkWell's own tap action too, so it is
        // exposed here for screen readers.
        onTap: () => onSelect(i),
        child: CustomPaint(
          foregroundPainter: i == lowest
              ? _DashedOutline(color: colors.orange, radius: 10)
              : null,
          child: Container(
            height: 48,
            margin: const EdgeInsets.all(1),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: i == view.selected ? scheme.primary : Colors.transparent,
                width: 1.5,
              ),
            ),
            child: InkWell(
              borderRadius: BorderRadius.circular(10),
              onTap: () => onSelect(i),
              child: Center(
                child: FittedBox(fit: BoxFit.scaleDown, child: content),
              ),
            ),
          ),
        ),
      );
    }

    return Column(
      children: [
        Row(
          children: [
            for (final s in initials)
              Expanded(
                child: Center(
                  child: Text(
                    s,
                    style: text.labelSmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 4),
        for (var r = 0; r < rows; r++)
          Row(
            children: [
              for (var c = 0; c < 7; c++)
                Expanded(
                  child: () {
                    final i = r * 7 + c - lead;
                    return i < 0 || i >= series.days.length
                        ? const SizedBox(height: 50)
                        : cell(i);
                  }(),
                ),
            ],
          ),
      ],
    );
  }
}

/// A dashed rounded outline, 3dp on and 3dp off.
class _DashedOutline extends CustomPainter {
  final Color color;
  final double radius;

  const _DashedOutline({required this.color, required this.radius});

  @override
  void paint(Canvas canvas, Size size) {
    final rect = (Offset.zero & size).deflate(2);
    final path = Path()
      ..addRRect(RRect.fromRectAndRadius(rect, Radius.circular(radius)));
    final paint = Paint()
      ..color = color
      ..strokeWidth = 1.5
      ..style = PaintingStyle.stroke;
    for (final PathMetric m in path.computeMetrics()) {
      for (var d = 0.0; d < m.length; d += 6) {
        canvas.drawPath(m.extractPath(d, math.min(d + 3, m.length)), paint);
      }
    }
  }

  @override
  bool shouldRepaint(_DashedOutline old) =>
      old.color != color || old.radius != radius;
}

/// One item line of a busy day. A tap opens what the item came from, with
/// a ripple; an item with nothing behind it stays plain.
class _ItemTap extends StatelessWidget {
  final VoidCallback? onTap;
  final Widget child;

  const _ItemTap({required this.onTap, required this.child});

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 2),
    child: onTap == null
        ? child
        : InkWell(
            borderRadius: BorderRadius.circular(AppRadius.control),
            onTap: onTap,
            child: child,
          ),
  );
}

/// What a tap on [b] opens: a reminder's actions, a detected payment's, or
/// the card EMI plan's entry screen. Null when nothing stands behind it any
/// more.
VoidCallback? billOpens(
  BuildContext context,
  FinanceProvider finance,
  DueBill b,
  VoidCallback? Function(BuildContext context, String key)? detectedActions,
) {
  if (b.reminderId case final id?) {
    final r = finance.reminders.where((r) => r.id == id).firstOrNull;
    if (r == null) return null;
    // A later row must not pay while an earlier date is still owed: the
    // sheet says so.
    return () => showReminderActions(
      context,
      r,
      b.due,
      earlierOwed: reminderEarlierOwed(r, b.due, aheadClock()),
    );
  }
  if (b.emiPlanId case final id?) {
    final e = finance.activeCardEmiPlans
        .where((e) => e.plan.id == id)
        .firstOrNull;
    return e == null
        ? null
        : () => showEmiPlanEditor(context, card: e.card, existing: e.plan);
  }
  if (b.patternKey case final key?) return detectedActions?.call(context, key);
  return null;
}

/// One row per day with payments, quiet runs merged into one muted line;
/// the chosen day's row is outlined.
class _DayRows extends StatelessWidget {
  final _View view;

  /// One per day. A merged run carries every key of its days, so each day
  /// scrolls to the row that shows it.
  final List<GlobalKey> rowKeys;

  final FinanceProvider finance;

  /// [AheadProjection.detectedActions].
  final VoidCallback? Function(BuildContext context, String key)?
  detectedActions;

  const _DayRows({
    required this.view,
    required this.rowKeys,
    required this.finance,
    required this.detectedActions,
  });

  VoidCallback? _openOf(BuildContext context, ForwardItem item) =>
      billOpens(context, finance, item.bill, detectedActions);

  @override
  Widget build(BuildContext context) {
    final series = view.series;
    final days = series.days;
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final muted = text.bodySmall?.copyWith(color: scheme.onSurfaceVariant);
    final lowest = days.indexOf(series.lowest);
    // Set from the list's width below. A row's trailing figure scales down
    // past this, so at large text it never pushes the row past the card.
    var figureMax = double.infinity;
    Widget figure(Text t) => ConstrainedBox(
      constraints: BoxConstraints(maxWidth: figureMax),
      child: FittedBox(
        fit: BoxFit.scaleDown,
        alignment: AlignmentDirectional.centerEnd,
        child: t,
      ),
    );

    Widget frame(int from, int to, Widget child) {
      final chosen = view.selected >= from && view.selected <= to;
      Widget out = Container(
        margin: const EdgeInsets.only(bottom: 4),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(AppRadius.control),
          border: Border.all(
            color: chosen ? scheme.primary : Colors.transparent,
            width: 1.5,
          ),
        ),
        child: child,
      );
      for (var i = to; i >= from; i--) {
        if (i < rowKeys.length) out = KeyedSubtree(key: rowKeys[i], child: out);
      }
      return out;
    }

    Widget busy(int i) {
      final day = days[i];
      return frame(
        i,
        i,
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    _dayLabel(series, i),
                    style: text.titleSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                if (i == lowest) ...[
                  Flexible(
                    child: Text(
                      'Lowest ${fmtMoneyWhole(day.balance)}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: text.labelSmall?.copyWith(
                        color: _lowestColor(context, day.balance),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                ],
                figure(
                  Text(
                    fmtMoneyWhole(day.balance),
                    style: text.bodyMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                      color: _balanceColor(context, day.balance),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            for (final item in day.items)
              _ItemTap(
                onTap: _openOf(context, item),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        item.bill.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: text.bodyMedium,
                      ),
                    ),
                    if (item.kind == ForwardKind.savings) ...[
                      const SizedBox(width: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 1,
                        ),
                        decoration: BoxDecoration(
                          border: Border.all(color: AppColors.of(context).blue),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          'Savings',
                          style: text.labelSmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ],
                    const SizedBox(width: 8),
                    figure(
                      Text(
                        _signedText(item, view.hideIncome),
                        style: text.bodyMedium?.copyWith(
                          color: _signedColor(context, item),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      );
    }

    Widget quiet(int from, int to) {
      final label = from == to
          ? '${_dayLabel(series, from)} · nothing due'
          : '${_dayLabel(series, from)} till ${_dayLabel(series, to)} · '
                'nothing due';
      final balance = days[to].balance;
      return frame(
        from,
        to,
        Row(
          children: [
            Expanded(child: Text(label, style: muted)),
            const SizedBox(width: 8),
            figure(
              Text(
                fmtMoneyWhole(balance),
                style: muted?.copyWith(
                  color: balance < 0 ? scheme.error : null,
                ),
              ),
            ),
          ],
        ),
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        // Inside the frame's 10dp padding and 1.5dp border on each side.
        figureMax = math.max(0, (constraints.maxWidth - 23) * 0.6);
        final children = <Widget>[];
        var i = 0;
        while (i < days.length) {
          if (days[i].items.isNotEmpty) {
            children.add(busy(i));
            i++;
            continue;
          }
          var j = i;
          while (j + 1 < days.length && days[j + 1].items.isEmpty) {
            j++;
          }
          children.add(quiet(i, j));
          i = j + 1;
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: children,
        );
      },
    );
  }
}
