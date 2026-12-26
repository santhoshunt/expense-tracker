import 'dart:math' as math;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:provider/provider.dart';

import '../look/look_colors.dart' show isNewLook;
import '../look/look_parts.dart' show lookTextSize;
import '../models/account.dart';
import '../models/card_rewards.dart';
import '../models/transaction.dart';
import '../providers/finance_provider.dart';
import '../screens/app_nav.dart';
import '../screens/transactions_screen.dart' show TxFilterRequest;
import '../services/card_rewards.dart';
import '../utils/app_theme.dart';
import '../utils/format.dart';
import '../utils/haptics.dart';
import '../utils/money_colors.dart';
import 'dashboard_fold.dart' show DashboardFoldScope;
import 'info_tip.dart';

/// A credit card tile's spending: "Spent this cycle" (or this month) with
/// its tip, a Month or Cycle toggle on a card with a statement day, the
/// current cycle's dates, a readout of the chosen period that opens its
/// payments, six bars of periods, a caption and Older or Newer buttons.
/// Every figure counts rows by the date they happened.
class CardSpendSection extends StatefulWidget {
  final Account account;

  /// Opens this card's transactions (the Spent tip's link).
  final void Function(String accountId) onView;

  const CardSpendSection({
    super.key,
    required this.account,
    required this.onView,
  });

  @override
  State<CardSpendSection> createState() => _CardSpendSectionState();
}

class _CardSpendSectionState extends State<CardSpendSection> {
  /// Month or Cycle, the paging and the chosen bar, as an account card's
  /// fold keeps them while it is folded ([DashboardFoldScope]): the section
  /// is not built then, and would come back on Cycle and the newest bars.
  (bool, int, int?)? get _kept =>
      DashboardFoldScope.memoryOf(context)?[CardSpendSection]
          as (bool, int, int?)?;

  late bool _byMonth = _kept?.$1 ?? false;
  late int _skip = _kept?.$2 ?? 0;
  late int? _selectedBack = _kept?.$3;

  /// [setState] for a change of the kept choices.
  void _change(VoidCallback fn) {
    setState(fn);
    DashboardFoldScope.memoryOf(context)?[CardSpendSection] = (
      _byMonth,
      _skip,
      _selectedBack,
    );
  }

  @override
  Widget build(BuildContext context) {
    final finance = context.watch<FinanceProvider>();
    final scheme = Theme.of(context).colorScheme;
    final a = widget.account;
    final hasCycle = a.statementDay != null;
    final byMonth = _byMonth && hasCycle;
    final basis = byMonth ? a.copyWith(clearStatementDay: true) : a;
    final w = finance.cardSpendWindow(basis, skip: _skip);
    final monthWords = basis.statementDay == null;
    final muted = TextStyle(color: scheme.onSurfaceVariant, fontSize: 12);
    final spendColor = moneyColor(context, type: TxType.expense);
    final headline = monthWords ? 'Spent this month' : 'Spent this cycle';
    final figure = fmtMoney(w.current.spent);
    final figureStyle = TextStyle(
      color: spendColor,
      fontWeight: FontWeight.w600,
    );

    final spent = InfoLabel(
      // The label muted, the figure red: it is money out.
      label: Text.rich(
        TextSpan(
          text: '$headline ',
          children: [TextSpan(text: figure, style: figureStyle)],
        ),
        style: muted,
      ),
      tip: InfoTip(
        title: headline,
        message: monthWords
            ? 'Spending on this card in the current calendar month, '
                  'by the date each payment happened, whatever month '
                  '${isNewLook(context) ? 'the month map' : 'the dashboard'} '
                  'shows. Transfers are left out.'
            : 'Spending on this card from the day after its last '
                  'statement to its next statement day, by the date '
                  'each payment happened. Transfers are left out.',
        link: InfoLink(
          prompt: 'See what makes it up?',
          label: "This card's transactions",
          onTap: (_) => widget.onView(a.id),
        ),
      ),
    );
    final toggle = !hasCycle
        ? null
        : _PeriodToggle(
            byMonth: _byMonth,
            onChanged: (v) => _change(() {
              _byMonth = v;
              _skip = 0;
              _selectedBack = null;
            }),
          );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        LayoutBuilder(
          builder: (context, box) =>
              // Large text leaves no room beside the toggle: it goes under.
              // The new look asks for the whole amount, never parted.
              toggle != null &&
                  _PeriodToggle.widthOf(context) +
                          8 +
                          (isNewLook(context)
                              ? lookTextSize(
                                  context,
                                  figure,
                                  muted.merge(figureStyle),
                                ).width
                              : 0) >
                      box.maxWidth
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [spent, toggle],
                )
              : Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Flexible(child: spent),
                    if (toggle != null) ...[const SizedBox(width: 8), toggle],
                  ],
                ),
        ),
        if (!a.isClosed) ...[
          const SizedBox(height: 2),
          Text(
            '${fmtDayRange(DateTimeRange(start: w.current.cycle.start, end: w.current.cycle.end), DateTime.now())} · day ${w.day} of ${w.days}',
            style: muted,
          ),
        ],
        if (finance.transactionCountForAccount(a.id) > 0)
          ..._history(context, w, a, monthWords, byMonth, muted, spendColor),
      ],
    );
  }

  /// The readout, the bars, the caption and the Older or Newer buttons.
  List<Widget> _history(
    BuildContext context,
    CardSpendWindow w,
    Account a,
    bool monthWords,
    bool byMonth,
    TextStyle muted,
    Color spendColor,
  ) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final newest = w.bars.last.back;
    final sel = _selectedBack ?? (newest == 0 ? 1 : newest);
    var selectedIndex = w.bars.indexWhere((q) => q.back == sel);
    if (selectedIndex < 0) selectedIndex = w.bars.length - 1;
    final p = w.bars[selectedIndex];
    final runningIndex = w.bars.indexWhere((q) => q.back == 0);
    String rangeText(CardPeriod q) => monthWords
        ? fmtMonth(q.cycle.start)
        : fmtDayRange(
            DateTimeRange(start: q.cycle.start, end: q.cycle.end),
            DateTime.now(),
          );
    final unit = monthWords ? 'months' : 'cycles';

    void select(int i) {
      Haptics.tick();
      _change(() => _selectedBack = w.bars[i].back);
    }

    void page(int by) => _change(() {
      _skip += by;
      _selectedBack = null;
    });

    String? rewardText() {
      final r = p.rewards;
      // A Month view of a card with a statement day does not line up with
      // its reward cycle; a card with no statement day earns by month.
      if (byMonth || r == null) return null;
      final approx = p.back == 0 ? '≈ ' : '';
      return a.rewards?.unit == RewardUnit.points
          ? ' · $approx${fmtPoints(r.earned)}'
          : ' · cashback $approx${fmtMoneyWhole(r.earned)}';
    }

    final rewards = rewardText();
    final lead = _skip == 0 ? 'Last 6' : '6 earlier';
    const tap = 'Tap a bar for its total, then the readout for its payments.';
    final d = a.statementDay;
    final String caption;
    if (d == null) {
      caption = '$lead months. $tap';
    } else if (byMonth) {
      caption =
          '$lead calendar months. $tap Cycle shows the last 6 statement '
          'cycles.';
    } else {
      caption =
          '$lead cycles, each ending on the ${_ordinal(d)}'
          "${d >= 29 ? " or the month's last day" : ''}. $tap Month shows "
          'the last 6 calendar months.';
    }

    return [
      const SizedBox(height: 8),
      Align(
        alignment: Alignment.centerRight,
        child: InkWell(
          borderRadius: BorderRadius.circular(AppRadius.control),
          onTap: () => AppNav.instance.openTransactions(
            context,
            TxFilterRequest(
              type: TxType.expense,
              accountId: a.id,
              range: DateTimeRange(start: p.cycle.start, end: p.cycle.end),
              rangeLabel: monthWords
                  ? fmtMonth(p.cycle.start)
                  : 'Cycle ${rangeText(p)}',
            ),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(
                      child: Text.rich(
                        TextSpan(
                          text: rangeText(p),
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: scheme.onSurface,
                          ),
                          children: [
                            TextSpan(
                              text: p.payments == 1
                                  ? ' · 1 payment'
                                  : ' · ${p.payments} payments',
                              style: muted,
                            ),
                          ],
                        ),
                      ),
                    ),
                    Icon(
                      Icons.chevron_right,
                      size: 16,
                      color: scheme.onSurfaceVariant,
                    ),
                  ],
                ),
                Text.rich(
                  TextSpan(
                    text: 'Spent ',
                    children: [
                      TextSpan(
                        text: fmtMoneyWhole(p.spent),
                        style: TextStyle(
                          fontWeight: FontWeight.w600,
                          color: p.spent > 0 ? spendColor : scheme.onSurface,
                        ),
                      ),
                      if (rewards != null) TextSpan(text: rewards),
                    ],
                  ),
                  style: muted,
                ),
              ],
            ),
          ),
        ),
      ),
      SizedBox(
        height: 104,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final width = constraints.maxWidth;
            final count = w.bars.length;
            final painter = _CardBarsPainter(
              values: [for (final q in w.bars) q.spent],
              labels: [
                for (final q in w.bars)
                  q.back == 0
                      ? 'Now'
                      : monthWords
                      ? shortMonthFormat.format(q.cycle.start)
                      : fmtDateCompact(q.cycle.end),
              ],
              spoken: [
                for (final q in w.bars)
                  '${rangeText(q)}: spent ${fmtMoneyWhole(q.spent)}',
              ],
              selected: selectedIndex,
              running: runningIndex < 0 ? null : runningIndex,
              spendColor: scheme.error,
              runningColor: scheme.primary,
              outlineColor: scheme.onSurface,
              labelStyle: (text.bodySmall ?? const TextStyle()).copyWith(
                fontSize: 10,
                color: scheme.onSurfaceVariant,
              ),
              textScaler: MediaQuery.textScalerOf(context),
              emptyText: 'No spending in these $unit',
              fewer: isNewLook(context),
              onTapBar: select,
            );
            return GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapUp: (details) {
                if (width <= 0 || count == 0) return;
                select(painter.indexAt(details.localPosition.dx, width));
              },
              child: CustomPaint(size: Size(width, 104), painter: painter),
            );
          },
        ),
      ),
      const SizedBox(height: 4),
      Text(caption, style: muted),
      if (w.hasOlder || _skip > 0)
        // Side by side, or under each other where large text has no room.
        OverflowBar(
          alignment: w.hasOlder
              ? MainAxisAlignment.spaceBetween
              : MainAxisAlignment.end,
          children: [
            if (w.hasOlder)
              TextButton(
                onPressed: () => page(6),
                child: Text(monthWords ? 'Older months' : 'Older cycles'),
              ),
            if (_skip > 0)
              TextButton(
                onPressed: () => page(-6),
                child: Text(monthWords ? 'Newer months' : 'Newer cycles'),
              ),
          ],
        ),
    ];
  }
}

/// "1st", "2nd", "3rd", "11th", "15th", "22nd".
String _ordinal(int n) {
  final teen = n % 100;
  if (teen >= 11 && teen <= 13) return '${n}th';
  return switch (n % 10) {
    1 => '${n}st',
    2 => '${n}nd',
    3 => '${n}rd',
    _ => '${n}th',
  };
}

/// The largest 1, 2 or 5 times a power of ten not above [max]; 0 below 1,
/// where no gridline is drawn.
double _gridValue(double max) {
  if (max < 1) return 0;
  var power = 1.0;
  while (power * 10 <= max) {
    power *= 10;
  }
  for (final m in const [5, 2]) {
    if (power * m <= max) return power * m;
  }
  return power;
}

/// Month then Cycle, the chosen one outlined in the accent colour with no
/// fill.
class _PeriodToggle extends StatelessWidget {
  final bool byMonth;
  final ValueChanged<bool> onChanged;

  const _PeriodToggle({required this.byMonth, required this.onChanged});

  static const double _padX = 10, _edge = 1.5;

  /// The most it can take: its words in bold, their padding, the border of
  /// the chosen one and its own.
  static double widthOf(BuildContext context) =>
      lookTextSize(
        context,
        'MonthCycle',
        const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
      ).width +
      _padX * 4 +
      _edge * 2 +
      2;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final radius = BorderRadius.circular(AppRadius.control);

    Widget segment(String label, bool month) {
      final selected = byMonth == month;
      return Semantics(
        button: true,
        selected: selected,
        child: InkWell(
          borderRadius: radius,
          onTap: selected
              ? null
              : () {
                  Haptics.tick();
                  onChanged(month);
                },
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: _padX, vertical: 6),
            decoration: selected
                ? BoxDecoration(
                    borderRadius: radius,
                    border: Border.all(color: scheme.primary, width: _edge),
                  )
                : null,
            child: Text(
              label,
              style: TextStyle(
                fontSize: 12,
                color: selected ? scheme.onSurface : scheme.onSurfaceVariant,
                fontWeight: selected ? FontWeight.w600 : null,
              ),
            ),
          ),
        ),
      );
    }

    return Material(
      type: MaterialType.transparency,
      child: Container(
        decoration: BoxDecoration(
          borderRadius: radius,
          border: Border.all(color: scheme.outlineVariant),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [segment('Month', true), segment('Cycle', false)],
        ),
      ),
    );
  }
}

/// Six period bars, oldest first: past bars in the spend colour, the
/// running period dashed in the accent colour, the selected bar outlined.
class _CardBarsPainter extends CustomPainter {
  final List<double> values;
  final List<String> labels;
  final List<String> spoken;
  final int selected;
  final int? running;
  final Color spendColor;
  final Color runningColor;
  final Color outlineColor;
  final TextStyle labelStyle;
  final TextScaler textScaler;
  final String emptyText;
  final ValueChanged<int> onTapBar;

  /// Where the labels have no room side by side, every second or third has
  /// one, counted from the newest. Classic leaves out the wide ones instead.
  final bool fewer;

  _CardBarsPainter({
    required this.values,
    required this.labels,
    required this.spoken,
    required this.selected,
    required this.running,
    required this.spendColor,
    required this.runningColor,
    required this.outlineColor,
    required this.labelStyle,
    required this.textScaler,
    required this.emptyText,
    required this.onTapBar,
    required this.fewer,
  });

  double _labelHeight() => textScaler.scale(10) * 1.4 + 6;

  double get _top => values.fold(0.0, (m, v) => math.max(m, v));

  // Labels are laid out once for this painter, which paint, hit testing and
  // semantics share, and paints are reused across bars: paint ran the grid
  // label's layout twice and every label's once on each call.

  /// The gridline's value label, or null when no gridline is drawn.
  late final TextPainter? _gridLabel = () {
    final grid = _gridValue(_top);
    return grid > 0 ? _text(fmtMoneyCompact(grid), labelStyle) : null;
  }();

  late final List<TextPainter> _barLabels = [
    for (final (i, label) in labels.indexed)
      _text(
        label,
        i == selected ? labelStyle.copyWith(color: outlineColor) : labelStyle,
      ),
  ];

  late final TextPainter _emptyLabel = _text(
    emptyText,
    labelStyle.copyWith(fontSize: 12),
  );

  late final Paint _rule = Paint()
    ..color = outlineColor.withValues(alpha: 0.2)
    ..strokeWidth = 1;
  final Paint _fill = Paint();
  final Paint _outline = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1.5;

  /// Each bar's slot: the gridline label keeps a gutter at the right, so
  /// it never sits on a bar.
  double _slot(double width) {
    final label = _gridLabel;
    final gutter = label == null ? 0.0 : label.width + 4;
    return math.max(0.0, width - gutter) / values.length;
  }

  /// The bar under [dx] on a chart [width] wide.
  int indexAt(double dx, double width) {
    final slot = _slot(width);
    if (slot <= 0) return values.length - 1;
    return (dx / slot).floor().clamp(0, values.length - 1);
  }

  @override
  void paint(Canvas canvas, Size size) {
    final count = values.length;
    if (count == 0 || size.width <= 0) return;
    final labelHeight = _labelHeight();
    final chartHeight = size.height - labelHeight;
    final slot = _slot(size.width);
    final barWidth = math.min(slot * 0.6, 36.0);
    final top = _top;
    final room = math.max(0.0, chartHeight - 14);

    canvas.drawLine(
      Offset(0, chartHeight),
      Offset(size.width, chartHeight),
      _rule,
    );

    if (top > 0) {
      final grid = _gridValue(top);
      if (grid > 0) {
        final y = chartHeight - grid / top * room;
        for (var x = 0.0; x < size.width; x += 7) {
          canvas.drawLine(
            Offset(x, y),
            Offset(math.min(x + 3, size.width), y),
            _rule,
          );
        }
        final tp = _gridLabel!;
        tp.paint(canvas, Offset(size.width - tp.width, y - tp.height - 1));
      }
    }

    final widest = _barLabels.fold(0.0, (m, l) => math.max(m, l.width));
    final each = fewer && slot > 0 ? ((widest + 4) / slot).ceil() : 1;
    for (var i = 0; i < count; i++) {
      final v = values[i];
      final left = slot * i + (slot - barWidth) / 2;
      if (top > 0 && v > 0) {
        final h = math.max(2.0, v / top * room);
        final rrect = RRect.fromRectAndRadius(
          Rect.fromLTWH(left, chartHeight - h, barWidth, h),
          const Radius.circular(5),
        );
        final isRunning = i == running;
        final isSelected = i == selected;
        if (isRunning) {
          canvas.drawRRect(
            rrect,
            _fill..color = runningColor.withValues(alpha: 0.35),
          );
          final stroke = _outline
            ..color = isSelected ? outlineColor : runningColor;
          if (isSelected) {
            canvas.drawRRect(rrect, stroke);
          } else {
            _dashedPath(canvas, Path()..addRRect(rrect), stroke);
          }
        } else {
          canvas.drawRRect(
            rrect,
            _fill
              ..color = isSelected
                  ? spendColor
                  : spendColor.withValues(alpha: 0.45),
          );
          if (isSelected) {
            canvas.drawRRect(rrect, _outline..color = outlineColor);
          }
        }
      }

      final tp = _barLabels[i];
      if (fewer ? (count - 1 - i) % each == 0 : tp.width <= slot) {
        final at = slot * i + (slot - tp.width) / 2;
        tp.paint(canvas, Offset(fewer ? math.max(0, at) : at, chartHeight + 4));
      }
    }

    if (top <= 0) {
      final tp = _emptyLabel;
      tp.paint(
        canvas,
        Offset((size.width - tp.width) / 2, (chartHeight - tp.height) / 2),
      );
    }
  }

  TextPainter _text(String text, TextStyle style) => TextPainter(
    text: TextSpan(text: text, style: style),
    textDirection: TextDirection.ltr,
    textScaler: textScaler,
    maxLines: 1,
  )..layout();

  /// [path] stroked 4dp on, 3dp off.
  static void _dashedPath(Canvas canvas, Path path, Paint paint) {
    for (final metric in path.computeMetrics()) {
      for (var d = 0.0; d < metric.length; d += 7) {
        canvas.drawPath(
          metric.extractPath(d, math.min(d + 4, metric.length)),
          paint,
        );
      }
    }
  }

  @override
  SemanticsBuilderCallback get semanticsBuilder => (size) {
    final count = values.length;
    if (count == 0) return const [];
    final slot = _slot(size.width);
    return [
      for (var i = 0; i < count; i++)
        CustomPainterSemantics(
          rect: Rect.fromLTWH(slot * i, 0, slot, size.height),
          properties: SemanticsProperties(
            label: spoken[i],
            button: true,
            selected: i == selected,
            onTap: () => onTapBar(i),
            textDirection: TextDirection.ltr,
          ),
        ),
    ];
  };

  @override
  bool shouldRebuildSemantics(covariant _CardBarsPainter old) =>
      shouldRepaint(old);

  @override
  bool shouldRepaint(covariant _CardBarsPainter old) =>
      !listEquals(old.values, values) ||
      !listEquals(old.labels, labels) ||
      !listEquals(old.spoken, spoken) ||
      old.selected != selected ||
      old.running != running ||
      old.spendColor != spendColor ||
      old.runningColor != runningColor ||
      old.outlineColor != outlineColor ||
      old.labelStyle != labelStyle ||
      old.textScaler != textScaler ||
      old.fewer != fewer ||
      old.emptyText != emptyText;
}
