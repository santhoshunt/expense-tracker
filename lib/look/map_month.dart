import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/dashboard_layout.dart';
import '../models/transaction.dart';
import '../providers/finance_provider.dart';
import '../providers/settings_provider.dart';
import '../services/weekly_digest.dart' show weekClock;
import '../utils/format.dart';
import '../widgets/balance_breakdown.dart';
import '../widgets/motion.dart';
import 'look_colors.dart';
import 'look_parts.dart';
import 'map_layout.dart';
import 'month_facts.dart';
import 'month_layout.dart' show MonthPartPage;
import 'month_player.dart';
import 'month_tab.dart';
import 'new_look_note.dart';
import 'planets_month.dart' show balanceShown;
import 'space_dress.dart' show spaceCategoryPicture;
import 'space_paint.dart' show PlanetSpot, SpaceBlockPainter;
import 'split_page.dart';

// The map and its player are one feature to whoever draws them.
export 'month_player.dart';

/// How long a block takes to reach a new size while the month stands still.
const Duration kMapSettle = Duration(milliseconds: 500);

const double _side = 12;

/// A [LookHeading]'s name.
const _partStyle = TextStyle(fontSize: 18, fontWeight: FontWeight.w600);

/// This month's money as a map: a block per category sized by what it
/// spent, a striped one for what the budget has left, and what waits for
/// an answer. Under them the page goes on with [monthTabParts].
class MapMonth extends StatefulWidget {
  final DateTime month;

  /// The day the map stands at; the whole month without one.
  final MonthPlayer? player;

  /// Opens the dashboard on [month], on [section] when given.
  final void Function({DashboardSection? section}) onOpenDetails;

  /// A block's tap.
  final void Function(String categoryId, DateTime month) onViewCategory;

  const MapMonth({
    super.key,
    required this.month,
    required this.onOpenDetails,
    required this.onViewCategory,
    this.player,
  });

  @override
  State<MapMonth> createState() => _MapMonthState();
}

class _MapMonthState extends State<MapMonth> with MonthFacts<MapMonth> {
  @override
  DateTime get factsMonth => widget.month;

  @override
  void openDetails({DashboardSection? section}) =>
      widget.onOpenDetails(section: section);

  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onHide: () => widget.player?.settle());
    widget.player?.addListener(_onDay);
  }

  final _scroll = ScrollController();

  /// Whether the player's bar was up when it was last heard.
  bool _open = false;

  void _onDay() {
    final open = widget.player?.isOpen ?? false;
    // The month plays on the map: further down the page nothing would show.
    if (open && !_open && _scroll.hasClients && _scroll.offset > 0) {
      final time = motionDuration(context, const Duration(milliseconds: 250));
      time == Duration.zero
          ? _scroll.jumpTo(0)
          : _scroll.animateTo(0, duration: time, curve: Curves.easeOutCubic);
    }
    setState(() => _open = open);
  }

  /// What stands under the map, made again only when it can have changed:
  /// playing the month changes none of it.
  final _parts = Kept<List<Widget>>();

  List<Widget> _partsOf(FinanceProvider finance, DateTime now) {
    final settings = context.read<SettingsProvider>();
    final shown = context.select<SettingsProvider, String>(
      (s) => !s.isNewLook
          ? ''
          : [for (final p in s.monthParts(MonthPartPage.tab)) p.name].join('|'),
    );
    if (shown.isEmpty) return const [];
    DateTime day(DateTime d) => DateTime(d.year, d.month, d.day);
    return _parts.of(
      (finance.revision, widget.month, day(now), day(weekClock()), shown),
      () => monthTabParts(
        context,
        finance: finance,
        settings: settings,
        month: widget.month,
        now: now,
      ),
    );
  }

  @override
  void didUpdateWidget(MapMonth old) {
    super.didUpdateWidget(old);
    if (widget.player != old.player) {
      old.player?.removeListener(_onDay);
      widget.player?.addListener(_onDay);
    }
    if (widget.month != old.month) widget.player?.settle(picked: true);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Another tab or page is in front: come back to the whole month, not to
    // a day that would read as today's figures.
    if (!TickerMode.valuesOf(context).enabled) {
      widget.player?.settle(picked: true);
    }
    // A sheet covers it.
    if (ModalRoute.isCurrentOf(context) == false) widget.player?.settle();
  }

  @override
  void dispose() {
    widget.player
      ?..removeListener(_onDay)
      ..settle(picked: true);
    _scroll.dispose();
    _lifecycle.dispose();
    super.dispose();
  }

  final _bend = Kept<(MapBend, double)>();

  /// How [rows] bend at [size] to keep every block in the order of its money,
  /// and how much taller they need the map for it, in large text. The whole
  /// month's, whatever day shows, so playing it never jumps.
  (MapBend, double) _bendOf(
    List<MapRow> rows, {
    required Object revision,
    required double left,
    required Size size,
    required double text,
    required double leftLeast,
    required bool tight,
    required Map<String, double> names,
  }) => _bend.of(
    (revision, widget.month, size, text, left, leftLeast, tight),
    () {
      for (var more = 0.0; more <= 800; more += 40) {
        final bend = bendFor(
          rows,
          left: left,
          size: Size(size.width, size.height + more),
          text: text,
          leftLeast: leftLeast,
          tight: tight,
          names: names,
        );
        if (bend != null) return (bend, more);
      }
      return (MapBend.none, 0);
    },
  );

  /// The month's rows, with no more blocks in the short row than [width] has
  /// room to name: the rest join the "N smaller" line. Nor three in the
  /// middle one where they have none.
  static List<MapRow> _rowsIn(
    BuildContext context,
    List<MapSpend> spend,
    double width,
  ) {
    double needed(List<double> least) =>
        nonRising(least).fold(-kMapGap, (s, w) => s + w + kMapGap);
    final tight = mapRows(spend).any(
      (r) =>
          r.kind == MapRowKind.medium &&
          needed([
                for (final e in r.blocks)
                  _Block.leastWidth(context, e, small: false),
                if (r.side.isNotEmpty)
                  r.side
                      .map((e) => _Block.leastWidth(context, e, small: true))
                      .reduce(math.max),
              ]) >
              width,
    );
    for (var most = kMapBlocks; ; most--) {
      for (final two in [false, if (tight) true]) {
        final rows = mapRows(spend, most: most, tight: tight, two: two);
        final fits = rows.every(
          (r) =>
              r.kind != MapRowKind.strip ||
              // One alone is as wide as the map: only the last category.
              (r.blocks.length > 1 || r == rows.last) &&
                  needed([
                        for (final e in r.blocks)
                          _Block.leastWidth(context, e, small: true),
                      ]) <=
                      width,
        );
        if (fits) return rows;
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final finance = context.watch<FinanceProvider>();
    final cap = context.select<SettingsProvider, double>(
      (s) => s.monthlyBudget,
    );
    final look = LookColors.of(context);
    final now = finance.figuresNow;
    final month = widget.month;
    final last = MonthPlayer.lastDay(month, now);
    final asked = widget.player?.dayIn(month);
    final day = (asked ?? last) >= last ? null : asked;

    final whole = finance.expenseByCategory(month);
    final total = finance.budgetSpentInMonth(month);
    final spent = day == null
        ? total
        : finance.expenseInMonthThrough(month, day);
    Map<String, double> amountsOn(int? day) => {
      for (final e
          in day == null ? whole : finance.expenseByCategoryThrough(month, day))
        e.key.id: e.value,
    };
    watchMonthBills(finance, now);
    final (reviewTile, dueTile, line) = monthTiles(finance, now);
    final review = _Tile(look, reviewTile), due = _Tile(look, dueTile);
    final more = line == null ? null : _MoreLine(look, line);
    final note = context.select<SettingsProvider, bool>(
      (s) => s.isNewLook && s.lookNote,
    );
    _LeftBlock leftOn(int? day, double spent) =>
        _LeftBlock(look, leftOf(cap: cap, spent: spent, day: day, now: now));
    final leftBlock = leftOn(day, spent);
    final parts = _partsOf(finance, now);
    // With no budget the striped block is measured against the whole month,
    // so the blocks still grow in it.
    double leftAt(double spent) => cap > 0 ? cap - spent : total * 0.42;

    return ColoredBox(
      color: look.page,
      child: SafeArea(
        child: LayoutBuilder(
          builder: (context, box) {
            final scaler = MediaQuery.textScalerOf(context);
            final text = math.max(1.0, scaler.scale(16) / 16);
            final width = box.maxWidth - _side * 2;
            final rows = _rowsIn(context, whole, width);
            // Two lines under the title, more where the words need them; side
            // by side while the words fit.
            final beside = width / 2 >= 125 * text;
            final tileWidth = beside ? (width - 6) / 2 : width;
            final tileHeight = [
              86 * text,
              review.heightAt(context, tileWidth),
              due.heightAt(context, tileWidth),
            ].reduce(math.max);
            final tiles = beside ? tileHeight : tileHeight * 2 + 6;
            final leftLeast = leftBlock.leastHeight(context, width, text);
            final moreHeight = more?.heightAt(context, width) ?? 0;
            final room =
                box.maxHeight -
                tiles -
                12 -
                (more == null ? 0 : moreHeight + 6) -
                // The next part's name stays in sight, so the page is seen
                // to go on.
                (parts.isEmpty
                    ? 0
                    : 18 + lookTextSize(context, 'Budgets', _partStyle).height);
            final restLeast = day == null
                ? leftLeast
                : leftOn(null, total).leastHeight(context, width, text);
            // For that name the map gives up what its words can
            // spare: in large text there is no other room.
            final tight =
                parts.isNotEmpty &&
                mapMinHeight(rows, text: text, leftLeast: restLeast) > room;
            double heightFor(double leftLeast) => math.max(
              mapMinHeight(
                rows,
                text: text,
                leftLeast: leftLeast,
                tight: tight,
              ),
              room,
            );
            final names = {
              for (final (e, small) in _MapBoardState._blocksOf(rows))
                e.key.id: _Block.leastWidth(context, e, small: small),
            };
            final (bend, taller) = _bendOf(
              rows,
              revision: finance.revision,
              left: leftAt(total),
              size: Size(width, heightFor(restLeast)),
              text: text,
              leftLeast: restLeast,
              tight: tight,
              names: names,
            );
            final mapHeight = heightFor(leftLeast) + taller;
            // What the map shows on a day, null for all of the month.
            _MapDay dayOf(int? day) {
              final spent = day == null
                  ? total
                  : finance.expenseInMonthThrough(month, day);
              final least = leftOn(
                day,
                spent,
              ).leastHeight(context, width, text);
              return (
                at: amountsOn(day),
                left: leftAt(spent),
                leftLeast: least,
                size: Size(width, heightFor(least) + taller),
                grown: day == null || total <= 0 ? 1.0 : spent / total,
              );
            }

            final top = Padding(
              padding: const EdgeInsets.symmetric(horizontal: _side),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (note) const NewLookNote(),
                  SizedBox(
                    height: mapHeight,
                    // Another month's blocks take over in place; only one
                    // month's own sizes move.
                    child: AnimatedSwitcher(
                      duration: motionDuration(
                        context,
                        const Duration(milliseconds: 220),
                      ),
                      child: _MapBoard(
                        key: ValueKey(month),
                        rows: rows,
                        day: day,
                        last: last,
                        dayOf: dayOf,
                        revision: finance.revision,
                        text: text,
                        playing: widget.player?.playsIn(month) ?? false,
                        names: names,
                        bend: bend,
                        tight: tight,
                        leftBlock: leftBlock,
                        onTap: (id) => widget.onViewCategory(id, month),
                        onSmaller: () => isNewLook(context)
                            ? openLookSplit(
                                context,
                                LookSplit.few,
                                month,
                                // The line's own, as many as this width has.
                                only: {
                                  for (final r in rows)
                                    if (r.kind == MapRowKind.smaller)
                                      for (final e in r.blocks) e.key.id,
                                },
                              )
                            : widget.onOpenDetails(
                                section: DashboardSection.donut,
                              ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 6),
                  if (beside)
                    SizedBox(
                      height: tileHeight,
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Expanded(child: review),
                          const SizedBox(width: 6),
                          Expanded(child: due),
                        ],
                      ),
                    )
                  else ...[
                    SizedBox(height: tileHeight, child: review),
                    const SizedBox(height: 6),
                    SizedBox(height: tileHeight, child: due),
                  ],
                  if (more != null) ...[
                    const SizedBox(height: 6),
                    SizedBox(height: moreHeight, child: more),
                  ],
                ],
              ),
            );
            // All of it at once, not as it comes into sight: the map keeps
            // its state and every planet its place however far the page goes.
            return SingleChildScrollView(
              controller: _scroll,
              padding: EdgeInsets.only(bottom: parts.isEmpty ? 6 : 24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // Its own layer: scrolling draws no block again.
                  RepaintBoundary(child: top),
                  if (parts.isNotEmpty)
                    RepaintBoundary(
                      child: Column(
                        key: ValueKey(month),
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: parts,
                      ),
                    ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}

/// The amounts of a day of the month, what is left on it and how high that
/// block has to be, the size of the map and how much of the month is spent.
typedef _MapDay = ({
  Map<String, double> at,
  double left,
  double leftLeast,
  Size size,
  double grown,
});

/// One month's blocks. They ease to each new size from the one they have,
/// at one even pace while the month plays.
class _MapBoard extends StatefulWidget {
  final List<MapRow> rows;

  /// The day shown, null for all of the month, and its [last].
  final int? day;
  final int last;
  final _MapDay Function(int? day) dayOf;

  /// Of the payments all this comes from.
  final Object revision;
  final double text;
  final Map<String, double> names;
  final MapBend bend;
  final bool tight;
  final bool playing;
  final Widget leftBlock;
  final void Function(String categoryId) onTap;
  final VoidCallback onSmaller;

  const _MapBoard({
    super.key,
    required this.rows,
    required this.day,
    required this.last,
    required this.dayOf,
    required this.revision,
    required this.text,
    required this.names,
    required this.bend,
    required this.tight,
    required this.playing,
    required this.leftBlock,
    required this.onTap,
    required this.onSmaller,
  });

  @override
  State<_MapBoard> createState() => _MapBoardState();
}

class _MapBoardState extends State<_MapBoard> {
  /// False until the first blocks are placed: those stand at their size,
  /// one that joins later grows from its own middle.
  bool _placed = false;

  /// Where each block's planet stands in space: while blocks move it only
  /// grows, shrinks and fades with its own. Another corner is for a month at
  /// rest, and for a planet that does not show ([_planet]).
  final _spots = <String, PlanetSpot>{};

  /// Each planet's radius as it was drawn last.
  final _drawn = <String, double>{};

  /// Each planet's radius on each day but the last, and what they are for.
  /// The planets of a month that plays never shrink or go: each is as large
  /// as its block lets it be from that day on.
  final _radii = <String, List<double>>{};
  Object? _radiiOf;

  MapPlaces _places(_MapDay d) => placeMap(
    widget.rows,
    at: d.at,
    left: d.left,
    size: d.size,
    grown: d.grown,
    text: widget.text,
    leftLeast: d.leftLeast,
    tight: widget.tight,
    names: widget.names,
    bend: widget.bend,
  );

  /// [e]'s planet in its block of [size], clear of all it will have cost. At
  /// [rest], where another corner has room for one at least twice as large, it
  /// fades out and comes back there: never seen to jump, and never for a
  /// little more room.
  (PlanetSpot, double) _planet(
    MapSpend e,
    Size size, {
    required bool small,
    bool rest = false,
  }) {
    const least = SpaceBlockPainter.least;
    final id = e.key.id, spot = _spots[id];
    final words = _Block.words(context, e.key, e.value, size, small: small);
    final room = spot == null
        ? 0.0
        : SpaceBlockPainter.roomAt(spot, size, words);
    if (spot != null && !rest) return (spot, room);
    final best = SpaceBlockPainter.best(size, words);
    if (spot != null) {
      if (best.$2 < math.max(least + 2, room * 2)) return (spot, room);
      if ((_drawn[id] ?? 0) > least &&
          motionDuration(context, kMapSettle) > Duration.zero) {
        return (spot, 0);
      }
      // What [_radii] has is for the corner it leaves.
      _radiiOf = null;
    }
    _spots[id] = best.$1;
    return best;
  }

  /// [_planet] on the day shown; [size] is the block's on that day.
  (PlanetSpot, double) _planetNow(
    MapSpend e,
    Size size, {
    required bool small,
  }) {
    final w = widget;
    final day = w.day;
    if (day == null) return _planet(e, size, small: small, rest: !w.playing);
    final key = (w.revision, w.last, w.dayOf(null).size, w.text);
    if (key != _radiiOf) {
      _radiiOf = key;
      _radii.clear();
      final least = <String, double>{};
      for (int? d = w.last; d != null; d = d > 1 ? d - 1 : null) {
        final places = _places(w.dayOf(d == w.last ? null : d));
        for (final (e, small) in _blocksOf(w.rows)) {
          final id = e.key.id;
          final room = _planet(e, places.blocks[id]!.size, small: small).$2;
          least[id] = math.min(least[id] ?? room, room);
          (_radii[id] ??= []).add(least[id]!);
        }
      }
    }
    return (_spots[e.key.id]!, _radii[e.key.id]![w.last - day]);
  }

  /// Every block of [rows] and whether it is one of the small ones.
  static Iterable<(MapSpend, bool)> _blocksOf(List<MapRow> rows) => [
    for (final r in rows)
      if (r.kind != MapRowKind.smaller) ...[
        for (final e in r.blocks) (e, r.kind == MapRowKind.strip),
        for (final e in r.side) (e, true),
      ],
  ];

  /// A planet that has just gone may have a corner to come back in.
  void _gone() {
    if (widget.day != null || !LookColors.of(context).isSpace) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() {});
    });
  }

  @override
  Widget build(BuildContext context) {
    final w = widget;
    final look = LookColors.of(context);
    final now = w.dayOf(w.day), places = _places(now);
    final joins = _placed;
    _placed = true;
    // A category that comes back stands where it is best then.
    final here = {for (final (e, _) in _blocksOf(w.rows)) e.key.id};
    _spots.removeWhere((id, _) => !here.contains(id));
    _drawn.removeWhere((id, _) => !here.contains(id));
    final time = motionDuration(context, w.playing ? kMapDay : kMapSettle);
    // The mockup's ease: quick off the mark, a long settle, no overshoot.
    final curve = w.playing ? Curves.linear : const Cubic(0.2, 0.8, 0.2, 1);

    Widget placed(String id, Rect rect, Widget child) =>
        TweenAnimationBuilder<Rect?>(
          key: ValueKey(id),
          tween: RectTween(
            begin: joins
                ? Rect.fromCenter(center: rect.center, width: 0, height: 0)
                : null,
            end: rect,
          ),
          duration: time,
          curve: curve,
          child: child,
          builder: (_, r, child) =>
              Positioned.fromRect(rect: r!, child: child!),
        );

    Widget block(MapSpend e, {required bool small}) {
      final rect = places.blocks[e.key.id]!;
      final planet = look.isSpace
          ? _planetNow(e, rect.size, small: small)
          : null;
      return placed(
        'block-${e.key.id}',
        rect,
        TweenAnimationBuilder<double>(
          tween: Tween(begin: joins ? 0 : null, end: planet?.$2 ?? 0),
          duration: time,
          curve: curve,
          onEnd: planet?.$2 == 0 ? _gone : null,
          builder: (_, radius, _) {
            _drawn[e.key.id] = radius;
            return _Block(
              category: e.key,
              amount: now.at[e.key.id] ?? 0,
              small: small,
              planet: planet == null ? null : (planet.$1, radius),
              onTap: () => w.onTap(e.key.id),
            );
          },
        ),
      );
    }

    return Stack(
      clipBehavior: Clip.hardEdge,
      children: [
        placed('left', places.left, w.leftBlock),
        for (final r in w.rows)
          if (r.kind == MapRowKind.smaller)
            placed(
              'smaller',
              places.smaller!,
              _Smaller(
                look: look,
                categories: r.blocks,
                amount: r.blocks.fold(
                  0.0,
                  (s, e) => s + (now.at[e.key.id] ?? 0),
                ),
                onTap: w.onSmaller,
              ),
            )
          else
            for (final (e, small) in _blocksOf([r])) block(e, small: small),
      ],
    );
  }
}

/// One category: its name over its amount. Too low for both it drops the
/// name, and too low for the amount that too; a screen reader always gets
/// the two.
class _Block extends StatelessWidget {
  final TxCategory category;
  final double amount;
  final bool small;

  /// In space: where its planet is and its radius now.
  final (PlanetSpot, double)? planet;
  final VoidCallback onTap;

  const _Block({
    required this.category,
    required this.amount,
    required this.small,
    required this.planet,
    required this.onTap,
  });

  /// What a block of [size] has room for, and the height of its amount.
  static ({
    bool amount,
    bool name,
    ({double size, int lines}) fit,
    double amountLine,
  })
  _room(
    BuildContext context,
    TxCategory category,
    Size size, {
    required bool small,
  }) {
    final line =
        MediaQuery.textScalerOf(context).scale(_amountStyle(small).fontSize!) *
        kLookLine;
    final h = size.height - _padY(small) * 2 - line - 2;
    final wide = size.width - _padX(small) * 2;
    final fit = fitLookName(
      context,
      category.label,
      size: _nameSize(small),
      // 2dp spare: a line's height rounds up.
      room: Size(math.max(0, wide), h),
    );
    return (
      // A line as it is drawn is a whole number of pixels high.
      amount: size.height >= line.ceil() + 4 && wide >= 24,
      name: h >= fit.size * kLookLine,
      fit: fit,
      amountLine: line,
    );
  }

  /// Where the words of a block of [size] stand: what its planet keeps clear
  /// of.
  static List<Rect> words(
    BuildContext context,
    TxCategory category,
    double amount,
    Size size, {
    required bool small,
  }) {
    final room = _room(context, category, size, small: small);
    if (!room.amount) return const [Rect.largest];
    final (size: name, :lines) = room.fit;
    final padX = _padX(small), padY = _padY(small);
    final wide = size.width - padX * 2;
    // As it is drawn: a name with room for two lines may take one.
    final drawn = TextPainter(
      text: TextSpan(
        text: category.label,
        style: DefaultTextStyle.of(
          context,
        ).style.merge(_nameStyle(name, kBlockInk)),
      ),
      textDirection: TextDirection.ltr,
      maxLines: lines,
      ellipsis: '\u2026',
      textWidthBasis: TextWidthBasis.longestLine,
    )..layout(maxWidth: math.max(0, wide));
    final nameRoom = drawn.size;
    drawn.dispose();
    return [
      if (room.name) Offset(padX, padY) & nameRoom,
      Rect.fromLTWH(
        padX,
        room.name
            ? size.height - padY - room.amountLine
            : (size.height - room.amountLine) / 2,
        math.min(
          wide,
          lookTextSize(
            context,
            fmtMoneyWhole(amount),
            _amountStyle(small),
          ).width,
        ),
        room.amountLine,
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final look = LookColors.of(context), planet = this.planet;
    final ink = look.isSpace ? look.ink : kBlockInk;
    final color = blockColor(category.color);
    final figure = fmtMoneyWhole(amount);
    return LookBlock(
      color: look.isSpace ? look.panel : color,
      label: '${category.label}, $figure',
      onTap: onTap,
      child: CustomPaint(
        painter: planet == null
            ? null
            : SpaceBlockPainter(id: category.id, color: color, planet: planet),
        child: LayoutBuilder(
          builder: (context, box) {
            final room = _room(context, category, box.biggest, small: small);
            if (!room.amount) return const SizedBox.expand();
            return Padding(
              padding: EdgeInsets.symmetric(
                horizontal: _padX(small),
                vertical: room.name ? _padY(small) : 2,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: room.name
                    ? MainAxisAlignment.spaceBetween
                    : MainAxisAlignment.center,
                children: [
                  if (room.name)
                    Text(
                      category.label,
                      maxLines: room.fit.lines,
                      overflow: TextOverflow.ellipsis,
                      textScaler: TextScaler.noScaling,
                      style: _nameStyle(room.fit.size, ink),
                    ),
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Text(
                      figure,
                      maxLines: 1,
                      style: _amountStyle(small).copyWith(color: ink),
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  static double _padY(bool small) => small ? 8 : 10;
  static double _padX(bool small) => small ? 9 : 12;
  static double _nameSize(bool small) => small ? 14 : 15;

  static TextStyle _nameStyle(double size, Color ink) => TextStyle(
    fontSize: size,
    height: kLookLine,
    fontWeight: FontWeight.w500,
    // None, so a smaller size is narrower in proportion.
    letterSpacing: 0,
    color: ink,
  );

  /// The width [e]'s block needs for its name at its smallest and its amount
  /// at 14. The [small] blocks are low: one line there, two in the others.
  static double leastWidth(
    BuildContext context,
    MapSpend e, {
    required bool small,
  }) {
    final scaler = MediaQuery.textScalerOf(context);
    final size = _nameSize(small);
    final name =
        lookNameWidth(context, e.key.label, size, two: !small) *
        kLeastName /
        scaler.scale(size) /
        kLookHair;
    final style = _amountStyle(small);
    final amount =
        lookTextSize(context, fmtMoneyWhole(e.value), style).width *
        math.min(1, 14 / scaler.scale(style.fontSize!));
    return math.max(name, amount) + _padX(small) * 2 + 1;
  }

  static TextStyle _amountStyle(bool small) => TextStyle(
    fontSize: small ? 17 : 21,
    height: kLookLine,
    fontWeight: FontWeight.w700,
    letterSpacing: -0.3,
    color: kBlockInk,
    fontFeatures: const [FontFeature.tabularFigures()],
  );
}

/// Every category past the ninth in one line, opening Breakdown's list.
class _Smaller extends StatelessWidget {
  final LookColors look;
  final List<MapSpend> categories;
  final double amount;
  final VoidCallback onTap;

  const _Smaller({
    required this.look,
    required this.categories,
    required this.amount,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final n = categories.length;
    final figure = fmtMoneyWhole(amount);
    final scaler = MediaQuery.textScalerOf(context);
    final line = scaler.scale(17) * kLookLine;
    // Clear while it is too low for its words: an empty strip of grey would
    // read as something broken.
    return LayoutBuilder(
      builder: (context, box) => LookBlock(
        color: Colors.transparent,
        label: '$n smaller ${n == 1 ? 'category' : 'categories'}, $figure',
        onTap: onTap,
        child: box.maxHeight < line + 8
            ? const SizedBox.expand()
            // Drawn 2dp inside its tap area, above and below.
            : Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: Ink(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  decoration: BoxDecoration(
                    color: look.panel,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.centerLeft,
                          child: Text(
                            '$n smaller',
                            maxLines: 1,
                            style: TextStyle(
                              fontSize: 15,
                              height: kLookLine,
                              fontWeight: FontWeight.w500,
                              color: look.ink,
                            ),
                          ),
                        ),
                      ),
                      // Large text needs their room.
                      for (final e in categories.take(
                        scaler.scale(15) > 20 ? 0 : 6,
                      ))
                        Container(
                          width: 14,
                          height: 14,
                          margin: const EdgeInsets.only(left: 4),
                          decoration: look.isSpace
                              ? null
                              : BoxDecoration(
                                  color: blockColor(e.key.color),
                                  borderRadius: BorderRadius.circular(4),
                                ),
                          child: look.isSpace
                              ? spaceCategoryPicture(context, e.key, size: 14)
                              : null,
                        ),
                      const SizedBox(width: 8),
                      ConstrainedBox(
                        constraints: BoxConstraints(
                          maxWidth: box.maxWidth * 0.4,
                        ),
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            figure,
                            maxLines: 1,
                            style: TextStyle(
                              fontSize: 17,
                              height: kLookLine,
                              fontWeight: FontWeight.w600,
                              color: look.ink,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
      ),
    );
  }
}

/// The striped block under the map.
class _LeftBlock extends StatelessWidget {
  final LookColors look;
  final MonthLeft left;

  const _LeftBlock(this.look, this.left);

  static const double _padX = 18;
  static const double _padY = 12;
  static const _wordsStyle = TextStyle(
    fontSize: 16,
    height: kLookLine,
    fontWeight: FontWeight.w500,
  );
  static const _verdictStyle = TextStyle(
    fontSize: 14,
    height: kLookLine,
    fontWeight: FontWeight.w400,
  );

  /// The height that shows every line at [width], with a figure still large
  /// at [text] times the normal size.
  double leastHeight(BuildContext context, double width, double text) {
    double lines(String words, TextStyle style) =>
        lookTextSize(context, words, style, width: width - _padX * 2).height;
    final verdict = left.verdict;
    return _padY * 2 +
        40 * text +
        lines(left.words, _wordsStyle) +
        (verdict == null ? 0 : lines(verdict, _verdictStyle));
  }

  /// [child] at the height its words need, also while the block still eases
  /// up to it: a larger text setting, or a line more to say.
  Widget _whole(BuildContext context, Widget child) => LayoutBuilder(
    builder: (context, box) {
      final text = math.max(
        1.0,
        MediaQuery.textScalerOf(context).scale(16) / 16,
      );
      final height = math.max(
        box.maxHeight,
        leastHeight(context, box.maxWidth, text),
      );
      return ClipRect(
        child: OverflowBox(
          alignment: Alignment.bottomLeft,
          minHeight: height,
          maxHeight: height,
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: _padX,
              vertical: _padY,
            ),
            child: child,
          ),
        ),
      );
    },
  );

  @override
  Widget build(BuildContext context) {
    final (
      :amount,
      :words,
      :verdict,
      :verdictOver,
      :over,
      hasBudget: _,
      :onTap,
    ) = left;
    final color = over ? look.out : look.ink;
    return LookBlock(
      color: Colors.transparent,
      label: verdict == null ? '$amount $words' : '$amount $words. $verdict',
      onTap: onTap,
      child: CustomPaint(
        painter: lookYours(look, over: over, dashed: !over),
        child: _whole(
          context,
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              Flexible(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.bottomLeft,
                  child: Text(
                    amount,
                    maxLines: 1,
                    style: TextStyle(
                      fontSize: 52,
                      height: 1.05,
                      fontWeight: FontWeight.w700,
                      letterSpacing: -1.5,
                      color: color,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              ),
              Text(words, style: _wordsStyle.copyWith(color: color)),
              if (verdict != null)
                Text(
                  verdict,
                  style: _verdictStyle.copyWith(
                    color: verdictOver ? look.out : look.ink,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// One of the two tiles under the map.
class _Tile extends StatelessWidget {
  final LookColors look;
  final MonthTile tile;

  const _Tile(this.look, this.tile);

  static const double _padX = 14;
  static const double _padY = 9;
  static const _titleStyle = TextStyle(fontSize: 19, height: kLookLine);
  static const _wordsStyle = TextStyle(fontSize: 14, height: kLookLine);

  /// The height that shows every word at [width].
  double heightAt(BuildContext context, double width) =>
      lookTextSize(context, tile.title, _titleStyle).height +
      lookTextSize(
        context,
        tile.words,
        _wordsStyle,
        width: width - _padX * 2,
      ).height +
      _padY * 2 +
      2;

  @override
  Widget build(BuildContext context) => LookBlock(
    color: look.panel,
    label: '${tile.title}. ${tile.words}',
    onTap: tile.onTap,
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: _padX, vertical: _padY),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              tile.title,
              maxLines: 1,
              style: _titleStyle.copyWith(
                fontWeight: tile.quiet ? FontWeight.w500 : FontWeight.w600,
                color: tile.quiet ? look.mute : look.ink,
              ),
            ),
          ),
          Text(tile.words, style: _wordsStyle.copyWith(color: look.mute)),
        ],
      ),
    ),
  );
}

/// One more thing to say, under the two tiles.
class _MoreLine extends StatelessWidget {
  final LookColors look;
  final MonthLine line;

  const _MoreLine(this.look, this.line);

  static const double _pad = 14;
  static const _style = TextStyle(
    fontSize: 16,
    height: kLookLine,
    fontWeight: FontWeight.w500,
  );

  double heightAt(BuildContext context, double width) => math.max(
    48,
    lookTextSize(
          context,
          line.words,
          _style,
          width: width - _pad * 2 - 30,
        ).height +
        18,
  );

  @override
  Widget build(BuildContext context) => LookBlock(
    color: look.panel,
    label: line.words,
    onTap: line.onTap,
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: _pad),
      child: Row(
        spacing: 6,
        children: [
          Expanded(
            child: Text(line.words, style: _style.copyWith(color: look.ink)),
          ),
          Icon(Icons.chevron_right, color: look.mute),
        ],
      ),
    ),
  );
}

/// The map's app bar title: the month between its arrows, a tap on it
/// opening its page, and today's balance at the end.
class MapTitle extends StatelessWidget {
  final DateTime month;
  final ValueChanged<DateTime> onMonth;
  final VoidCallback onOpenDetails;

  const MapTitle({
    super.key,
    required this.month,
    required this.onMonth,
    required this.onOpenDetails,
  });

  @override
  Widget build(BuildContext context) {
    final look = LookColors.of(context);
    final finance = context.watch<FinanceProvider>();
    final now = finance.figuresNow;
    // As far as data goes, as the dashboard's own arrow: rows can be dated
    // into next month.
    final canNext =
        month.isBefore(DateTime(now.year, now.month)) ||
        finance.monthsWithData.any((m) => m.isAfter(month));
    // The Overview's own balance, the same rule included.
    final balance = balanceShown(finance);
    final name = month.year == now.year
        ? monthFormat.format(month)
        : shortMonthYearFormat.format(month);
    final nameStyle = TextStyle(
      fontSize: 22,
      fontWeight: FontWeight.w600,
      color: look.ink,
    );
    final labelStyle = TextStyle(
      fontSize: 14,
      height: kLookLine,
      fontWeight: FontWeight.w400,
      color: look.mute,
    );
    final figureStyle = TextStyle(
      fontSize: 18,
      height: kLookLine,
      fontWeight: FontWeight.w600,
      color: balance < 0 ? look.out : look.ink,
      fontFeatures: const [FontFeature.tabularFigures()],
    );

    Widget arrow(IconData icon, String tip, int by) => IconButton(
      tooltip: tip,
      constraints: const BoxConstraints.tightFor(width: 48, height: 48),
      color: look.ink,
      onPressed: () => onMonth(DateTime(month.year, month.month + by)),
      icon: Icon(icon),
    );

    final figure = fmtMoneyWhole(balance);

    return LayoutBuilder(
      builder: (context, box) {
        const gap = 6.0;
        final room = box.maxWidth - gap - (canNext ? 96 : 48) - kLookPick;
        double wide(String text, TextStyle style) =>
            lookTextSize(context, text, style).width;
        // The month and the balance share what the arrows leave and shrink
        // alike in it. Where that would take the balance under 13, first the
        // month is written short, then the balance too ("₹1.2M").
        var shownName = name;
        var shownFigure = figure;
        var figureWidth = 0.0;
        final short = month.year == now.year
            ? shortMonthFormat.format(month)
            : name;
        for (final (n, f) in [
          (name, figure),
          (short, figure),
          (short, fmtMoneyCompact(balance)),
        ]) {
          final width = math.max(
            wide(f, figureStyle),
            wide('Balance', labelStyle),
          );
          final k = math.min(1.0, room / (wide(n, nameStyle) + width));
          shownName = n;
          shownFigure = f;
          figureWidth = width * k;
          if (MediaQuery.textScalerOf(context).scale(18) * k >= 13) break;
        }
        return Row(
          children: [
            arrow(Icons.chevron_left, 'Previous month', -1),
            Expanded(
              child: Row(
                children: [
                  Flexible(
                    child: Semantics(
                      button: true,
                      hint: 'Opens the month',
                      child: InkWell(
                        borderRadius: BorderRadius.circular(12),
                        onTap: onOpenDetails,
                        child: SizedBox(
                          height: 48,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Flexible(
                                child: FittedBox(
                                  fit: BoxFit.scaleDown,
                                  alignment: Alignment.centerLeft,
                                  child: Text(
                                    shownName,
                                    maxLines: 1,
                                    semanticsLabel: name,
                                    style: nameStyle,
                                  ),
                                ),
                              ),
                              const LookPickMark(),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                  if (canNext) arrow(Icons.chevron_right, 'Next month', 1),
                ],
              ),
            ),
            const SizedBox(width: gap),
            Semantics(
              button: true,
              child: InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: () => showBalanceBreakdownSheet(context, finance),
                child: SizedBox(
                  // At least a full tap wide, whatever the figure.
                  width: math.max(48, figureWidth),
                  height: 48,
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      for (final (text, style, said) in [
                        ('Balance', labelStyle, null),
                        (shownFigure, figureStyle, figure),
                      ])
                        Flexible(
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(
                              text,
                              maxLines: 1,
                              semanticsLabel: said,
                              style: style,
                            ),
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
    );
  }
}
