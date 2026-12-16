import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:flutter/material.dart';

import '../models/transaction.dart';
import '../utils/format.dart';
import '../utils/haptics.dart';
import 'chart_popup.dart';
import 'info_tip.dart';
import 'motion.dart';

/// Donut chart of spending by category, drawn with CustomPaint (no chart
/// dependency), with a wrap legend below unless [showLegend] is false.
///
/// Tapping a slice lifts it, dims the rest and opens its figures in a popup.
/// When the figures change (another month), the slices ease from the old
/// shares to the new ones; the first appearance does not animate.
class CategoryDonutChart extends StatefulWidget {
  final List<MapEntry<TxCategory, double>> data;

  /// Tapping a legend entry deep-links to that category's transactions —
  /// for sub-degree slices the legend is the only usable target. The slice
  /// popup offers the same link.
  final void Function(String categoryId)? onCategoryTap;

  /// When set, the legend and the slice popup open the category's history
  /// instead (its sheet offers the transactions), and [onCategoryTap] is
  /// left to the caller.
  final void Function(String categoryId)? onCategoryHistory;

  /// Shown instead of the chart when nothing was spent.
  final String emptyText;

  /// When nothing was spent, draw a grey ring with "₹0" at the chart's
  /// usual size and put [emptyText] under it, instead of the shorter text
  /// alone, so a sheet stepping through months keeps its height.
  final bool emptyRing;

  /// False leaves the legend out: a host that lists every category below
  /// the chart (the dashboard's By category) needs no second list.
  final bool showLegend;

  /// The ring's height in dp.
  final double chartHeight;

  const CategoryDonutChart({
    super.key,
    required this.data,
    this.onCategoryTap,
    this.onCategoryHistory,
    this.emptyText = 'No spending this month',
    this.emptyRing = false,
    this.showLegend = true,
    this.chartHeight = 180,
  });

  @override
  State<CategoryDonutChart> createState() => _CategoryDonutChartState();
}

/// One slice as painted: its category id, colour, and where it sits on the
/// ring (radians clockwise from the top), possibly mid-morph.
typedef _Slice = ({String id, Color color, double start, double sweep});

const _stroke = 26.0;

int _centerLayouts = 0;

/// How many times a donut has laid out its centre text: once per label,
/// style and text scale, never per animation frame.
@visibleForTesting
int get debugDonutCenterLayouts => _centerLayouts;

class _CategoryDonutChartState extends State<CategoryDonutChart>
    with TickerProviderStateMixin {
  late final AnimationController _select = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 180),
  );
  late final AnimationController _morph = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 450),
    value: 1,
  );

  late final Listenable _ticks = Listenable.merge([_select, _morph]);

  /// Slices at the start of the running morph (empty: nothing to ease from).
  List<_Slice> _from = const [];

  /// [_from] by id, and the part of it the new figures no longer hold: made
  /// once per morph, not on each of its frames.
  Map<String, _Slice> _fromById = const {};
  List<_Slice> _fromGone = const [];
  String? _selected;

  /// The centre's two lines, laid out for [_centerKey]; disposed with it.
  TextPainter? _title;
  TextPainter? _sub;
  (String, TextStyle, TextStyle, TextScaler)? _centerKey;

  /// The centre text for [label], laid out again only when it or its
  /// styles or scale change, so an animating ring reuses it every frame.
  (TextPainter, TextPainter) _centerText(
    String label,
    TextStyle style,
    TextStyle subStyle,
    TextScaler textScaler,
  ) {
    final key = (label, style, subStyle, textScaler);
    if (key != _centerKey) {
      _title?.dispose();
      _sub?.dispose();
      _title = TextPainter(
        text: TextSpan(text: label, style: style),
        textScaler: textScaler,
        textDirection: TextDirection.ltr,
      )..layout();
      _sub = TextPainter(
        text: TextSpan(text: 'spent', style: subStyle),
        textScaler: textScaler,
        textDirection: TextDirection.ltr,
      )..layout();
      _centerKey = key;
      _centerLayouts++;
    }
    return (_title!, _sub!);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _select.duration = motionDuration(
      context,
      const Duration(milliseconds: 180),
    );
    _morph.duration = motionDuration(
      context,
      const Duration(milliseconds: 450),
    );
  }

  @override
  void didUpdateWidget(CategoryDonutChart old) {
    super.didUpdateWidget(old);
    if (_sameValues(old.data, widget.data)) return;
    // Ease from whatever is on screen now, even mid-morph.
    _from = _slicesAt(_layout(_colorsFor(old.data), old.data));
    _fromById = {for (final s in _from) s.id: s};
    final total = widget.data.fold(0.0, (s, e) => s + e.value);
    final ids = {if (total > 0) for (final e in widget.data) e.key.id};
    _fromGone = [
      for (final f in _from)
        if (!ids.contains(f.id)) f,
    ];
    _morph.forward(from: 0);
    if (_selected != null && !widget.data.any((e) => e.key.id == _selected)) {
      _selected = null;
      _select.value = 0;
    }
  }

  static bool _sameValues(
    List<MapEntry<TxCategory, double>> a,
    List<MapEntry<TxCategory, double>> b,
  ) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i].key.id != b[i].key.id || a[i].value != b[i].value) return false;
    }
    return true;
  }

  @override
  void dispose() {
    _select.dispose();
    _morph.dispose();
    _title?.dispose();
    _sub?.dispose();
    super.dispose();
  }

  /// Slice colours with duplicates nudged apart: the 8-colour palette across
  /// arbitrarily many categories means two slices can render identically,
  /// leaving the donut and its legend ambiguous. Duplicates shift stepwise
  /// toward white (dark theme) or black (light theme), same rule for arc and
  /// legend dot so they always match. Ranked by id, not position, so a
  /// category keeps its shade when the order changes between months.
  List<Color> _colorsFor(List<MapEntry<TxCategory, double>> data) {
    final toward = Theme.of(context).brightness == Brightness.dark
        ? Colors.white
        : Colors.black;
    final byColor = <int, List<String>>{};
    for (final e in data) {
      (byColor[e.key.color.toARGB32()] ??= []).add(e.key.id);
    }
    for (final ids in byColor.values) {
      ids.sort();
    }
    return [
      for (final e in data)
        switch (byColor[e.key.color.toARGB32()]!.indexOf(e.key.id)) {
          0 => e.key.color,
          final n => Color.lerp(e.key.color, toward, math.min(0.18 * n, 0.45))!,
        },
    ];
  }

  /// [data] laid round the ring, largest share first.
  static List<_Slice> _layout(
    List<Color> colors,
    List<MapEntry<TxCategory, double>> data,
  ) {
    final total = data.fold(0.0, (s, e) => s + e.value);
    final slices = <_Slice>[];
    if (total <= 0) return slices;
    var start = 0.0;
    for (final (i, e) in data.indexed) {
      final sweep = e.value / total * 2 * math.pi;
      slices.add((id: e.key.id, color: colors[i], start: start, sweep: sweep));
      start += sweep;
    }
    return slices;
  }

  /// What is on screen: [target], the figures' layout ([_layout]), eased
  /// from [_from]. Each category moves and resizes from where it was, so a
  /// change of order slides slices round instead of jumping; a new one grows
  /// in place and a gone one shrinks where it stood. At rest, [target]
  /// itself.
  List<_Slice> _slicesAt(List<_Slice> target) {
    final t = Curves.easeOutCubic.transform(_morph.value);
    if (_from.isEmpty || t >= 1) return target;
    return [
      for (final s in target)
        switch (_fromById[s.id]) {
          final f? => (
            id: s.id,
            color: s.color,
            start: lerpDouble(f.start, s.start, t)!,
            sweep: lerpDouble(f.sweep, s.sweep, t)!,
          ),
          null => (
            id: s.id,
            color: s.color,
            start: s.start,
            sweep: s.sweep * t,
          ),
        },
      for (final f in _fromGone)
        (id: f.id, color: f.color, start: f.start, sweep: f.sweep * (1 - t)),
    ];
  }

  Future<void> _onTap(
    TapUpDetails d,
    Size size,
    List<_Slice> slices,
    BuildContext paintContext,
  ) async {
    if (slices.isEmpty) return;
    final center = size.center(Offset.zero);
    final mid = math.min(size.width, size.height) / 2 - 8 - _stroke / 2;
    final v = d.localPosition - center;
    // Only the ring itself (with a little slack), not its hole or corners.
    if ((v.distance - mid).abs() > _stroke / 2 + 10) return;
    var angle = math.atan2(v.dy, v.dx) + math.pi / 2;
    if (angle < 0) angle += 2 * math.pi;
    for (final s in slices) {
      if (angle >= s.start && angle < s.start + s.sweep) {
        await _open(s, s.start + s.sweep / 2, mid, center, paintContext);
        return;
      }
    }
  }

  Future<void> _open(
    _Slice slice,
    double midAngle,
    double mid,
    Offset center,
    BuildContext paintContext,
  ) async {
    final entry = widget.data.where((e) => e.key.id == slice.id).firstOrNull;
    if (entry == null) return;
    final total = widget.data.fold(0.0, (s, e) => s + e.value);
    final share = total <= 0 ? 0 : entry.value / total * 100;
    Haptics.tick();
    // A different slice starts from flat, not from the last one's lift.
    if (_selected != slice.id) _select.value = 0;
    setState(() => _selected = slice.id);
    _select.forward();
    final dir = Offset(
      math.cos(midAngle - math.pi / 2),
      math.sin(midAngle - math.pi / 2),
    );
    // The link pops the popup's route before calling back, so a history
    // sheet opens over a closed popup.
    final history = widget.onCategoryHistory;
    final onTap = history ?? widget.onCategoryTap;
    await showAnchoredBubble(
      context,
      anchor: chartAnchor(paintContext, center + dir * (mid + _stroke / 2)),
      maxWidth: kChartPopupWidth,
      content: (_) => ChartPopup(
        title: entry.key.label,
        swatch: slice.color,
        headline: fmtMoneyWhole(entry.value),
        footnote: '${share.toStringAsFixed(0)}% of spending',
        link: onTap == null
            ? null
            : InfoLink(
                label: history != null ? 'See history' : 'See transactions',
                onTap: (_) => onTap(entry.key.id),
              ),
        host: context,
      ),
    );
    if (!mounted || _selected != slice.id) return;
    await _select.reverse();
    if (mounted && _selected == slice.id && _select.value == 0) {
      setState(() => _selected = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final data = widget.data;
    final total = data.fold(0.0, (s, e) => s + e.value);
    final theme = Theme.of(context);
    // Painted text bypasses widget-level scaling; honour it.
    (TextPainter, TextPainter) centerText(String label) => _centerText(
      label,
      theme.textTheme.titleMedium!.copyWith(fontWeight: FontWeight.bold),
      theme.textTheme.bodySmall!,
      MediaQuery.textScalerOf(context),
    );
    if (total <= 0 && widget.emptyRing) {
      final label = fmtMoneyCompact(0);
      final (title, sub) = centerText(label);
      return Column(
        children: [
          SizedBox(
            height: widget.chartHeight,
            child: CustomPaint(
              size: Size.infinite,
              painter: _DonutPainter(
                // One closed ring: the painter trims 0.03 off each sweep
                // for the gap between slices, so this one adds it back.
                slices: [
                  (
                    id: '',
                    color: theme.colorScheme.surfaceContainerHigh,
                    start: 0,
                    sweep: 2 * math.pi + 0.03,
                  ),
                ],
                selected: null,
                lift: 0,
                centerLabel: label,
                title: title,
                sub: sub,
                textScaler: MediaQuery.textScalerOf(context),
              ),
            ),
          ),
          const SizedBox(height: 12),
          Text(
            widget.emptyText,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall,
          ),
        ],
      );
    }
    if (total <= 0) {
      return SizedBox(
        height: widget.chartHeight - 20,
        child: Center(child: Text(widget.emptyText)),
      );
    }
    final colors = _colorsFor(data);
    // Everything a frame does not change is made here, once per build: the
    // layout the slices ease to, the centre text and its scale. A frame of
    // the lift or the morph only builds the painter.
    final target = _layout(colors, data);
    final label = fmtMoneyCompact(total);
    final (title, sub) = centerText(label);
    final textScaler = MediaQuery.textScalerOf(context);
    return Column(
      children: [
        SizedBox(
          height: widget.chartHeight,
          child: LayoutBuilder(
            builder: (paintContext, constraints) {
              final size = constraints.biggest;
              return GestureDetector(
                behavior: HitTestBehavior.opaque,
                // The slices as they stand when tapped.
                onTapUp: (d) =>
                    _onTap(d, size, _slicesAt(target), paintContext),
                child: AnimatedBuilder(
                  animation: _ticks,
                  builder: (context, _) => CustomPaint(
                    size: Size.infinite,
                    painter: _DonutPainter(
                      slices: _slicesAt(target),
                      selected: _selected,
                      lift: Curves.easeOutCubic.transform(_select.value),
                      centerLabel: label,
                      title: title,
                      sub: sub,
                      textScaler: textScaler,
                    ),
                  ),
                ),
              );
            },
          ),
        ),
        if (widget.showLegend) ...[
          const SizedBox(height: 12),
          // Two columns, largest first, read across: the shares line up on the
          // right of each column, so they compare at a glance. A long label
          // wraps onto a second line rather than being cut, and a narrow card
          // (large text) drops to one column. Rows are 28dp, a target a finger
          // can hit without spreading eleven categories down the card.
          LayoutBuilder(
            builder: (context, constraints) {
              const gap = 16.0;
              // The 280dp threshold grows with the text: at 1.3x on a 320dp
              // phone two columns broke "Education" mid-word.
              final scale = MediaQuery.textScalerOf(context).scale(1);
              final columns = constraints.maxWidth >= 280 * scale ? 2 : 1;
              final width = columns == 1
                  ? constraints.maxWidth
                  : (constraints.maxWidth - gap) / 2;
              return Wrap(
                spacing: gap,
                children: [
                  for (final (i, e) in data.indexed)
                    SizedBox(
                      width: width,
                      child: InkWell(
                        borderRadius: BorderRadius.circular(8),
                        onTap: switch (widget.onCategoryHistory ??
                            widget.onCategoryTap) {
                          final open? => () => open(e.key.id),
                          null => null,
                        },
                        child: Container(
                          constraints: const BoxConstraints(minHeight: 28),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 4,
                            vertical: 4,
                          ),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              // Centred on the first line of a wrapped label.
                              Padding(
                                padding: const EdgeInsets.only(top: 4),
                                child: Container(
                                  width: 10,
                                  height: 10,
                                  decoration: BoxDecoration(
                                    color: colors[i],
                                    shape: BoxShape.circle,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 6),
                              Expanded(
                                child: Text(
                                  e.key.label,
                                  style: theme.textTheme.bodySmall,
                                ),
                              ),
                              const SizedBox(width: 8),
                              Text(
                                '${(e.value / total * 100).toStringAsFixed(0)}%',
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: theme.colorScheme.onSurface,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                ],
              );
            },
          ),
        ],
      ],
    );
  }
}

class _DonutPainter extends CustomPainter {
  final List<_Slice> slices;
  final String? selected;

  /// 0 to 1: how far the [selected] slice has lifted and the rest dimmed.
  final double lift;
  final String centerLabel;

  /// [centerLabel] and "spent", laid out by the chart ([_centerText]).
  final TextPainter title;
  final TextPainter sub;
  final TextScaler textScaler;

  _DonutPainter({
    required this.slices,
    required this.selected,
    required this.lift,
    required this.centerLabel,
    required this.title,
    required this.sub,
    this.textScaler = TextScaler.noScaling,
  });

  /// One stroke for every slice, its colour set per slice: a draw call
  /// copies the paint as it stands.
  static final Paint _arc = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = _stroke
    ..strokeCap = StrokeCap.butt;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = math.min(size.width, size.height) / 2 - 8;
    final rect = Rect.fromCircle(center: center, radius: radius - _stroke / 2);
    for (final s in slices) {
      // A slice mid-way through shrinking away can reach nothing.
      if (s.sweep <= 0.001) continue;
      final start = s.start - math.pi / 2;
      final sweep = s.sweep;
      final isSelected = s.id == selected;
      final out = isSelected
          ? Offset(math.cos(start + sweep / 2), math.sin(start + sweep / 2)) *
                (8 * lift)
          : Offset.zero;
      final alpha = selected == null || isSelected
          ? 1.0
          : lerpDouble(1, 0.3, lift)!;
      canvas.drawArc(
        isSelected ? rect.shift(out) : rect,
        start,
        // Small gap between segments for readability.
        math.max(sweep - 0.03, 0.01),
        false,
        _arc
          ..color = alpha == 1.0
              ? s.color
              : s.color.withValues(alpha: s.color.a * alpha),
      );
    }

    title.paint(canvas, center - Offset(title.width / 2, title.height / 2 + 7));
    sub.paint(canvas, center - Offset(sub.width / 2, -title.height / 2 + 7));
  }

  // Records compare by value, so the slice lists compare what the painter
  // actually draws (the provider mints new entry objects on every notify,
  // which used to force a repaint even when the numbers were unchanged).
  @override
  bool shouldRepaint(covariant _DonutPainter old) {
    if (old.selected != selected ||
        old.lift != lift ||
        old.centerLabel != centerLabel ||
        old.textScaler != textScaler ||
        old.slices.length != slices.length) {
      return true;
    }
    for (var i = 0; i < slices.length; i++) {
      if (old.slices[i] != slices[i]) return true;
    }
    return false;
  }
}
