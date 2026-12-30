import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:provider/provider.dart';

import '../models/dashboard_layout.dart';
import '../models/transaction.dart';
import '../planets/planets_art.dart' show WorldLook;
import '../planets/planets_view.dart';
import '../providers/finance_provider.dart';
import '../providers/settings_provider.dart';
import '../screens/add_transaction_sheet.dart' show showAddTransactionSheet;
import '../screens/app_nav.dart' show goBills;
import '../services/budget.dart' show singleCategoryBudget;
import '../services/safe_to_spend.dart';
import '../utils/format.dart';
import '../widgets/balance_breakdown.dart' show showBalanceBreakdownSheet;
import '../widgets/glow_tilt.dart';
import '../widgets/motion.dart';
import 'look_colors.dart';
import 'look_parts.dart';
import 'look_theme.dart' show kLookRadius;
import 'month_facts.dart';
import 'month_page.dart' show openLookMonth;
import 'month_player.dart';
import 'planets_month.dart';
import 'split_page.dart';

/// What the app says when the planets cannot be drawn and the map comes back.
const String kPlanetsFailed =
    'The planets could not start on this phone. '
    'The map shows the same month.';

/// How long the planets go on turning with nobody touching them.
const Duration kPlanetsRest = Duration(seconds: 20);

/// Behind the words and icons of the clear top bar, as behind the names in
/// the scene: a star can pass under them.
const List<Shadow> kPlanetsShade = [
  Shadow(color: Color(0xFF05060C), blurRadius: 3),
  Shadow(color: Color(0xFF05060C), blurRadius: 5),
  Shadow(color: Color(0xFF05060C), blurRadius: 10),
];

/// What Home asks of the planets from outside: Back, and the menu.
class PlanetsPageController {
  _PlanetsPageState? _page;

  /// Whether something is visited, so that Back leaves it first.
  bool get isCloseUp => _page?._closeUp != null;

  /// Leaves what is visited. False when nothing was.
  bool back() {
    if (!isCloseUp) return false;
    _page!._leave();
    return true;
  }

  /// Whether there is a burst to see again.
  bool get canReplay => _page?._canReplay ?? false;

  /// Shows the star burst once more.
  void replay() => _page?._replay();
}

/// [PlanetsPage] on the ledger, as [MapMonth] is the map on it: the same
/// words from [MonthFacts], and every tap where the map's goes.
class MonthPlanets extends StatefulWidget {
  final DateTime month;
  final MonthPlayer? player;
  final PlanetsPageController? controller;

  /// How much of the top something else covers: the clear app bar.
  final double top;

  /// A planet's page.
  final void Function(String categoryId, DateTime month) onViewCategory;

  /// The planets cannot be drawn. Show the map and say [kPlanetsFailed].
  final VoidCallback onFailed;

  /// Whether the star bursts now that the page opens. Read once.
  final bool playBurst;

  /// The star has burst: it has played for this month.
  final VoidCallback? onBurst;

  const MonthPlanets({
    super.key,
    required this.month,
    required this.onViewCategory,
    required this.onFailed,
    this.player,
    this.controller,
    this.top = 0,
    this.playBurst = false,
    this.onBurst,
  });

  @override
  State<MonthPlanets> createState() => _MonthPlanetsState();
}

class _MonthPlanetsState extends State<MonthPlanets>
    with MonthFacts<MonthPlanets> {
  @override
  DateTime get factsMonth => widget.month;

  @override
  void openDetails({DashboardSection? section}) =>
      openLookMonth(context, widget.month);

  @override
  void initState() {
    super.initState();
    widget.player?.addListener(_onDay);
  }

  @override
  void didUpdateWidget(MonthPlanets old) {
    super.didUpdateWidget(old);
    if (widget.player == old.player) return;
    old.player?.removeListener(_onDay);
    widget.player?.addListener(_onDay);
  }

  @override
  void dispose() {
    widget.player?.removeListener(_onDay);
    super.dispose();
  }

  void _onDay() => setState(() {});

  @override
  Widget build(BuildContext context) {
    final finance = context.watch<FinanceProvider>();
    final (cap, rests, tilts) = context
        .select<SettingsProvider, (double, bool, bool)>(
          (s) => (s.monthlyBudget, s.planetsRest, s.planetsTilt),
        );
    final now = finance.figuresNow, month = widget.month;
    final day = dayShown(widget.player, month, now);
    final bills = watchMonthBills(finance, now);
    final (review, due, more) = monthTiles(finance, now);
    return PlanetsPage(
      month: month,
      player: widget.player,
      controller: widget.controller,
      left: leftOf(
        cap: cap,
        spent: day == null
            ? finance.budgetSpentInMonth(month)
            : finance.expenseInMonthThrough(month, day),
        day: day,
        now: now,
      ),
      review: review,
      due: due,
      more: more,
      bills: bills,
      budgetOf: (id) => singleCategoryBudget(finance.budgets, id)?.limit,
      top: widget.top,
      onViewCategory: widget.onViewCategory,
      onOpenPayment: (id) {
        final tx = finance.transactions.where((t) => t.id == id).firstOrNull;
        if (tx != null) showAddTransactionSheet(context, existing: tx);
      },
      onOpenBalance: () => showBalanceBreakdownSheet(context, finance),
      onOpenBills: () => goBills(context),
      onOpenSmaller: (ids, month) =>
          openLookSplit(context, LookSplit.few, month, only: ids),
      playBurst: widget.playBurst,
      onBurst: widget.onBurst,
      rests: rests,
      tilt: tilts ? GlowTilt.of(context) : null,
      onFailed: widget.onFailed,
    );
  }
}

/// The top bar's title over the planets: the map's own ([MapTitle]) without
/// the balance, which stands under the scene in full size.
class PlanetsTitle extends StatelessWidget {
  final DateTime month;
  final ValueChanged<DateTime> onMonth;
  final VoidCallback onOpenDetails;

  const PlanetsTitle({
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
    // As far as the map goes.
    final canNext =
        month.isBefore(DateTime(now.year, now.month)) ||
        finance.monthsWithData.any((m) => m.isAfter(month));
    final name = month.year == now.year
        ? monthFormat.format(month)
        : shortMonthYearFormat.format(month);

    Widget arrow(IconData icon, String tip, int by) => IconButton(
      tooltip: tip,
      constraints: const BoxConstraints.tightFor(width: 48, height: 48),
      color: look.ink,
      onPressed: () => onMonth(DateTime(month.year, month.month + by)),
      icon: Icon(icon),
    );

    return Row(
      children: [
        arrow(Icons.chevron_left, 'Previous month', -1),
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
                          name,
                          maxLines: 1,
                          semanticsLabel: name,
                          style: TextStyle(
                            fontSize: 22,
                            fontWeight: FontWeight.w600,
                            color: look.ink,
                          ),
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
    );
  }
}

/// The month as planets: the other face of the map, with everything the map
/// says and does. It holds no rule of its own: what is left, the two tiles
/// and the bills come from whoever builds it, worked out once for both faces.
class PlanetsPage extends StatefulWidget {
  final DateTime month;
  final MonthPlayer? player;
  final PlanetsPageController? controller;

  final MonthLeft left;
  final MonthTile review;
  final MonthTile due;

  /// One more thing to say, over the scene.
  final MonthLine? more;

  /// Every bill still due this month, the ones [due] counts.
  final List<DueBill> bills;

  /// A category's own monthly limit, or null.
  final double? Function(String categoryId) budgetOf;

  /// How much of the top something else covers: the clear app bar.
  final double top;

  final void Function(String categoryId, DateTime month) onViewCategory;
  final void Function(String transactionId) onOpenPayment;
  final VoidCallback onOpenBalance;
  final VoidCallback onOpenBills;

  /// The smaller categories as a list, exactly these.
  final void Function(Set<String> categoryIds, DateTime month) onOpenSmaller;

  /// Whether the star bursts now that the page opens. Read once.
  final bool playBurst;

  /// The star has burst: it has played for this month.
  final VoidCallback? onBurst;

  /// Comes to rest when nobody touches it: Save battery.
  final bool rests;

  /// How the phone is held, for the scene to turn a little with it; null
  /// while that is switched off.
  final ValueListenable<Offset>? tilt;

  /// The planets cannot be drawn. Show the map and say [kPlanetsFailed].
  final VoidCallback onFailed;

  const PlanetsPage({
    super.key,
    required this.month,
    required this.left,
    required this.review,
    required this.due,
    required this.bills,
    required this.budgetOf,
    required this.onViewCategory,
    required this.onOpenPayment,
    required this.onOpenBalance,
    required this.onOpenBills,
    required this.onOpenSmaller,
    required this.onFailed,
    this.player,
    this.controller,
    this.more,
    this.top = 0,
    this.playBurst = false,
    this.onBurst,
    this.rests = true,
    this.tilt,
  });

  @override
  State<PlanetsPage> createState() => _PlanetsPageState();
}

class _PlanetsPageState extends State<PlanetsPage> {
  final _hand = PlanetsController();
  final _ledger = PlanetsLedger();
  final _scroll = ScrollController();
  late final AppLifecycleListener _lifecycle;

  /// Another one mounts the view anew.
  GlobalKey _view = GlobalKey();

  /// Whether the star bursts, for as long as it has not. Only on opening, in
  /// this month, below zero.
  late bool _burst;

  /// The planets are thrown off and can be called back.
  bool _thrown = false;

  String? _closeUp;
  PlanetsMonth? _shown;

  /// The heights of what stands over the scene, null until laid out.
  double? _foot, _more;

  /// The foot's height with the whole month in it. The days have shorter
  /// words, and a foot that changed with each would push the scene about.
  double _footLeast = 0;
  Object? _footFor;

  /// The scene is scrolled off the page, and where that begins.
  bool _scrolledOut = false;
  double _sceneEnd = double.infinity;

  @override
  void initState() {
    super.initState();
    _burst = widget.playBurst;
    widget.controller?._page = this;
    PlanetsKeeper.instance.take();
    widget.player?.addListener(_onDay);
    _scroll.addListener(_onScroll);
    _lifecycle = AppLifecycleListener(onHide: () => widget.player?.settle());
  }

  void _onDay() => setState(() {});

  @override
  void didUpdateWidget(PlanetsPage old) {
    super.didUpdateWidget(old);
    if (widget.controller != old.controller) {
      if (old.controller?._page == this) old.controller?._page = null;
      widget.controller?._page = this;
    }
    if (widget.player != old.player) {
      old.player?.removeListener(_onDay);
      widget.player?.addListener(_onDay);
    }
    if (widget.month != old.month) {
      widget.player?.settle(picked: true);
      // It plays on opening, never on coming back to this month.
      _burst = _thrown = false;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // As the map: another tab or page, or a sheet, ends a play.
    if (!TickerMode.valuesOf(context).enabled) {
      widget.player?.settle(picked: true);
    }
    if (ModalRoute.isCurrentOf(context) == false) widget.player?.settle();
  }

  @override
  void dispose() {
    if (widget.controller?._page == this) widget.controller?._page = null;
    widget.player
      ?..removeListener(_onDay)
      ..settle(picked: true);
    _lifecycle.dispose();
    _scroll.dispose();
    PlanetsKeeper.instance.leave();
    super.dispose();
  }

  void _onScroll() {
    final out = _scroll.hasClients && _scroll.offset >= _sceneEnd;
    if (mounted && out != _scrolledOut) setState(() => _scrolledOut = out);
  }

  // ---- what is visited ----

  void _onCloseUp(String? id) {
    if (id == _closeUp) return;
    // The foot and the card change places under the finger.
    final navigator = Navigator.maybeOf(context);
    if (navigator != null) holdTaps(navigator);
    setState(() => _closeUp = id);
  }

  void _leave() => _hand.leave();

  bool get _canReplay =>
      (_shown?.balance ?? 0) < 0 &&
      _shown?.today != null &&
      PlanetsKeeper.instance.art != null &&
      PlanetsKeeper.instance.quality != PlanetsQuality.still &&
      !(MediaQuery.maybeDisableAnimationsOf(context) ?? false);

  void _replay() {
    if (!_canReplay) return;
    widget.player?.close();
    setState(() {
      _view = GlobalKey();
      _burst = true;
      _thrown = false;
      _closeUp = null;
    });
  }

  // ---- the page ----

  @override
  Widget build(BuildContext context) => _InSpace(
    child: Builder(
      builder: (context) => _build(context, LookColors.of(context)),
    ),
  );

  Widget _build(BuildContext context, LookColors look) {
    final finance = context.watch<FinanceProvider>();
    final now = finance.figuresNow, month = widget.month;
    final day = dayShown(widget.player, month, now);
    final shown = _shown = _ledger.read(
      finance,
      month,
      now: now,
      day: day,
      bills: widget.bills,
      budgetOf: widget.budgetOf,
    );
    // A balance that drops while the page is open bursts nothing.
    if (shown.balance >= 0 || shown.today == null) _burst = false;
    final scaler = MediaQuery.textScalerOf(context);

    return ColoredBox(
      color: look.bg,
      // Clear of the phone's side insets, as the map; the top is [top]'s.
      child: SafeArea(
        top: false,
        bottom: false,
        child: Semantics(
          container: true,
          explicitChildNodes: true,
          child: LayoutBuilder(
            builder: (context, box) {
              // In large text the names would not fit in the scene, and in a
              // low window the foot would cover it: then the page scrolls.
              final list =
                  scaler.scale(10) > 13.01 ||
                  box.maxWidth / (scaler.scale(100) / 100) < 290 ||
                  box.maxHeight - widget.top < 420;
              final front = _front(
                context,
                look,
                finance,
                shown,
                now,
                box,
                list,
              );
              final more = widget.more;
              final line = more == null
                  ? null
                  : _Measured(
                      onHeight: (h) => setState(() => _more = h),
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(12, 0, 12, 4),
                        child: _MoreLine(more.words, more.onTap),
                      ),
                    );
              final over = widget.top + (more == null ? 0 : _more ?? 52);
              return list
                  ? _scrolling(context, look, shown, now, box, front, line)
                  : _whole(shown, front, line, over);
            },
          ),
        ),
      ),
    );
  }

  /// The scene over the whole page, the foot over the scene.
  Widget _whole(PlanetsMonth shown, Widget front, Widget? line, double over) {
    final foot = _foot;
    // Nothing scrolls here, and the next page that does starts at its top.
    _scrolledOut = false;
    return Stack(
      fit: StackFit.expand,
      children: [
        if (foot != null)
          Positioned.fill(
            child: _scene(shown, top: over, bottom: foot),
          ),
        // The app bar's own height is the app bar's.
        Positioned(
          left: 0,
          right: 0,
          top: 0,
          height: widget.top,
          child: const _Solid(child: SizedBox.expand()),
        ),
        if (line != null)
          Positioned(left: 0, right: 0, top: widget.top, child: line),
        Positioned(left: 0, right: 0, bottom: 0, child: front),
        Positioned(left: 0, top: 0, child: _title()),
      ],
    );
  }

  /// The scene, the foot and every name at its full size, one under the other.
  Widget _scrolling(
    BuildContext context,
    LookColors look,
    PlanetsMonth shown,
    DateTime now,
    BoxConstraints box,
    Widget front,
    Widget? line,
  ) {
    final room = box.maxHeight - widget.top;
    // The scene takes every drag on it, so some of the page always stays free
    // to scroll by.
    final scene = math.max(
      120.0,
      math.min(math.max(260.0, room * .5), room - 110),
    );
    final end = (line == null ? 0 : _more ?? 52) + scene;
    if (end != _sceneEnd) {
      // The page has not moved, but the scene may be back in sight.
      _sceneEnd = end;
      SchedulerBinding.instance.addPostFrameCallback((_) => _onScroll());
    }
    // Under the clear app bar, never behind its words.
    return Padding(
      padding: EdgeInsets.only(top: widget.top),
      child: SingleChildScrollView(
        controller: _scroll,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _title(),
            ?line,
            SizedBox(height: scene, child: _scene(shown, top: 4, bottom: 4)),
            front,
            if (_closeUp == null)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                child: _All(
                  shown,
                  bills: _ledger.billsById,
                  onCategory: (id) => widget.onViewCategory(id, widget.month),
                  onBill: widget.onOpenBills,
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// Heard, not seen: the app bar has the month's name.
  Widget _title() => Semantics(
    header: true,
    liveRegion: true,
    label: '${monthFormat.format(widget.month)} as planets',
    child: const SizedBox(height: 1, width: 1),
  );

  Widget _scene(
    PlanetsMonth shown, {
    required double top,
    required double bottom,
  }) {
    final keeper = PlanetsKeeper.instance;
    return TickerMode(
      // A sheet, a dialog or a menu covers it, or it is scrolled away.
      enabled: ModalRoute.isCurrentOf(context) != false && !_scrolledOut,
      child: PlanetsView(
        key: _view,
        month: shown,
        playBurst: _burst,
        top: top,
        bottom: bottom,
        quality: keeper.quality,
        onQuality: (q) => keeper.quality = q,
        art: keeper.art,
        load: keeper.load,
        textScaler: MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 1.3),
        formatAmount: fmtMoneyWhole,
        controller: _hand,
        restAfter: widget.rests ? kPlanetsRest : null,
        tilt: widget.tilt,
        onCloseUp: _onCloseUp,
        onTapCategory: (id) => widget.onViewCategory(id, widget.month),
        onTapPayment: (_, id) => widget.onOpenPayment(id),
        onTapBill: (_) => widget.onOpenBills(),
        onTapBalance: widget.onOpenBalance,
        onBurst: () {
          widget.onBurst?.call();
          setState(() {
            _burst = false;
            _thrown = true;
          });
        },
        onGathered: () => setState(() => _thrown = false),
        onFailed: (_) => widget.onFailed(),
      ),
    );
  }

  /// The foot, or the card of what is visited.
  Widget _front(
    BuildContext context,
    LookColors look,
    FinanceProvider finance,
    PlanetsMonth shown,
    DateTime now,
    BoxConstraints box,
    bool list,
  ) {
    final card = _card(context, shown, now);
    final whole = shown.day == null;
    // Its height counts for one month in one shape; the card has its own.
    final kind = (shown.key, box.maxWidth, MediaQuery.textScalerOf(context));
    if (_footFor != kind) {
      _footFor = kind;
      _footLeast = 0;
    }
    final Widget body;
    if (card != null) {
      body = Padding(
        padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
        child: list
            ? card
            : ConstrainedBox(
                // What is visited stays in sight above it.
                constraints: BoxConstraints(
                  maxHeight: (box.maxHeight - widget.top) * .56,
                ),
                child: card,
              ),
      );
    } else {
      body = ConstrainedBox(
        constraints: BoxConstraints(minHeight: whole ? 0 : _footLeast),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: _Foot(
            finance: finance,
            month: widget.month,
            day: shown.day,
            now: now,
            left: widget.left,
            review: widget.review,
            due: widget.due,
            onBalance: widget.onOpenBalance,
            onGather: _thrown ? _hand.gather : null,
          ),
        ),
      );
    }
    final solid = _Solid(
      child: _Measured(
        onHeight: (h) {
          if (card == null && whole) _footLeast = h;
          setState(() => _foot = h);
        },
        child: TweenAnimationBuilder<double>(
          key: ValueKey(_closeUp),
          tween: Tween(begin: 0, end: 1),
          duration: motionDuration(context, const Duration(milliseconds: 220)),
          curve: Curves.easeOut,
          builder: (context, v, child) => Opacity(opacity: v, child: child),
          child: body,
        ),
      ),
    );
    if (list) {
      return Padding(padding: const EdgeInsets.only(top: 8), child: solid);
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // The sky darkens towards the words. It lets every touch through.
        const IgnorePointer(
          child: SizedBox(
            height: 36,
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Color(0x0005060C), Color(0xD905060C)],
                ),
              ),
            ),
          ),
        ),
        ColoredBox(color: const Color(0xD905060C), child: solid),
      ],
    );
  }

  Widget? _card(BuildContext context, PlanetsMonth shown, DateTime now) {
    final id = _closeUp;
    if (id == null) return null;
    final when = _spentWhen(widget.month, shown.day, now);
    if (id == PlanetsView.smaller) {
      final small = [...PlanetsView.smallOf(shown)]
        ..sort((a, b) => b.amount.compareTo(a.amount));
      if (small.isEmpty) return null;
      return _Card(
        title:
            '${small.length} smaller '
            '${small.length == 1 ? 'category' : 'categories'}',
        figure: fmtMoneyWhole(small.fold(0.0, (s, c) => s + c.at(shown.day))),
        sub: when,
        lines: [
          for (final c in small)
            (
              title: c.name,
              figure: fmtMoneyWhole(c.at(shown.day)),
              onTap: () => _hand.visit(c.id),
            ),
        ],
        onBack: _leave,
        action: 'See as a list',
        onAction: () =>
            widget.onOpenSmaller({for (final c in small) c.id}, widget.month),
      );
    }
    if (PlanetsView.billOf(id) case final key?) {
      final b = _ledger.billsById[key];
      if (b == null) return null;
      final days = shown.daysTo(shown.bills.firstWhere((p) => p.id == key));
      return _Card(
        title: b.label,
        figure: b.amount > 0 ? fmtMoneyWhole(b.amount) : 'No amount set',
        sub: planetsDueWords(b.due, days),
        onBack: _leave,
        action: 'See all bills',
        onAction: widget.onOpenBills,
      );
    }
    for (final c in shown.categories) {
      if (c.id != id) continue;
      final spent = c.at(shown.day), over = spent - c.budget;
      return _Card(
        title: c.name,
        figure: fmtMoneyWhole(spent),
        sub: when,
        budget: c.budget <= 0
            ? 'No budget yet'
            : over > 0
            ? '${fmtMoneyWhole(over)} over its ${fmtMoneyWhole(c.budget)} budget'
            : '${fmtMoneyWhole(-over)} left of ${fmtMoneyWhole(c.budget)}',
        over: c.budget > 0 && over > 0,
        lines: [
          for (final p in c.latest.take(3))
            (
              title: p.name,
              figure: fmtMoneyWhole(p.amount),
              onTap: () => widget.onOpenPayment(p.id),
            ),
        ],
        onBack: _leave,
        action: 'Open',
        spokenAction: 'Open ${c.name}',
        onAction: () => widget.onViewCategory(c.id, widget.month),
      );
    }
    return null;
  }
}

/// "spent this month", "spent in November", "spent by 9 December".
String _spentWhen(DateTime month, int? day, DateTime now) => day != null
    ? 'spent by $day ${monthFormat.format(month)}'
    : month.year == now.year && month.month == now.month
    ? 'spent this month'
    : 'spent in ${monthFormat.format(month)}';

/// "Due Mon 28 Dec, in 4 days", counted from the day that is shown, as the
/// name beside the bill counts it.
String planetsDueWords(DateTime due, int days) => switch (days) {
  < 0 =>
    '${-days} ${days == -1 ? 'day' : 'days'} overdue, '
        'due ${_date(due)}',
  0 => 'Due today, ${_date(due)}',
  _ => 'Due ${_date(due)}, ${fmtInDays(days)}',
};

/// The weekday and date, never "Today", which the days beside it say.
String _date(DateTime d) =>
    fmtDayHeading(d, now: DateTime(d.year, d.month == 6 ? 1 : 6, 15));

/// Everything the foot says: the balance or what was spent, what the budget
/// has left, and the two things that may wait for an answer.
class _Foot extends StatelessWidget {
  final FinanceProvider finance;
  final DateTime month;
  final int? day;
  final DateTime now;
  final MonthLeft left;
  final MonthTile review;
  final MonthTile due;
  final VoidCallback onBalance;
  final VoidCallback? onGather;

  const _Foot({
    required this.finance,
    required this.month,
    required this.day,
    required this.now,
    required this.left,
    required this.review,
    required this.due,
    required this.onBalance,
    required this.onGather,
  });

  @override
  Widget build(BuildContext context) {
    final look = LookColors.of(context);
    final balance = balanceShown(finance), day = this.day;
    final thisMonth = month.year == now.year && month.month == now.month;
    // No balance is known for a day that is past, so there it is what was
    // spent.
    final asBalance = thisMonth && day == null;
    final spent = day == null
        ? finance.budgetSpentInMonth(month)
        : finance.expenseInMonthThrough(month, day);
    final low = asBalance && balance < 0;
    final figure = fmtMoneyWhole(asBalance ? balance : spent);
    final caption = asBalance
        ? low
              ? 'Balance, below zero'
              : 'Balance'
        : _spentWhen(month, day, now);

    Widget words(String text, {bool out = false, bool small = false}) => Text(
      text,
      style: TextStyle(
        fontSize: small ? 14 : 16,
        height: kLookLine,
        fontWeight: small ? FontWeight.w400 : FontWeight.w500,
        color: out ? look.out : look.ink,
      ),
    );
    final big = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Text(
            figure,
            maxLines: 1,
            style: TextStyle(
              fontSize: 46,
              height: 1.05,
              letterSpacing: -1.5,
              fontWeight: FontWeight.w700,
              color: low ? look.out : look.ink,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ),
        Text(
          caption,
          style: TextStyle(fontSize: 14, height: kLookLine, color: look.mute),
        ),
      ],
    );
    // With no budget the map's line is the spending itself, which already
    // stands in large above in every month but this one.
    final line = left.hasBudget || asBalance
        ? '${left.amount} ${left.words}'
        : 'Tap to set a budget.';

    final said = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        asBalance
            ? _Tappable(
                label: '$caption, $figure',
                onTap: onBalance,
                child: big,
              )
            : Semantics(
                container: true,
                label: '$figure $caption',
                excludeSemantics: true,
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: big,
                ),
              ),
        // Below zero the balance says nothing of the month: this does.
        if (low && left.hasBudget)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: words('${fmtMoneyWhole(spent)} spent this month'),
          ),
        _Tappable(
          label: left.verdict == null ? line : '$line. ${left.verdict}',
          onTap: left.onTap,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              words(line, out: left.over),
              if (left.verdict case final v?)
                words(v, out: left.verdictOver, small: true),
            ],
          ),
        ),
        if (!thisMonth)
          _Tappable(
            label: 'Balance today, ${fmtMoneyWhole(balance)}',
            onTap: onBalance,
            child: Align(
              alignment: Alignment.centerLeft,
              child: words(
                'Balance today ${fmtMoneyWhole(balance)}',
                out: balance < 0,
                small: true,
              ),
            ),
          ),
      ],
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      // A day's words are shorter: the buttons stay where they are.
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        said,
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 6),
            if (onGather != null) ...[
              LookButton('Pull it together', main: true, onTap: onGather),
              const SizedBox(height: 8),
            ],
            Row(
              children: [
                Expanded(child: _FootButton(review)),
                const SizedBox(width: 8),
                Expanded(child: _FootButton(due)),
              ],
            ),
          ],
        ),
      ],
    );
  }
}

/// Words that open something, a full tap high.
class _Tappable extends StatelessWidget {
  final String label;
  final VoidCallback onTap;
  final Widget child;

  const _Tappable({
    required this.label,
    required this.onTap,
    required this.child,
  });

  @override
  Widget build(BuildContext context) => Semantics(
    container: true,
    button: true,
    label: label,
    onTap: onTap,
    excludeSemantics: true,
    child: Material(
      type: MaterialType.transparency,
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: child,
          ),
        ),
      ),
    ),
  );
}

class _FootButton extends StatelessWidget {
  final MonthTile tile;
  const _FootButton(this.tile);

  @override
  Widget build(BuildContext context) {
    final look = LookColors.of(context);
    return LookBlock(
      color: look.panel,
      label: '${tile.title}. ${tile.words}',
      onTap: tile.onTap,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 48),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10),
          child: Center(
            widthFactor: 1,
            heightFactor: 1,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                tile.title,
                maxLines: 1,
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: tile.quiet ? FontWeight.w500 : FontWeight.w600,
                  color: tile.quiet ? look.mute : look.ink,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _MoreLine extends StatelessWidget {
  final String words;
  final VoidCallback onTap;
  const _MoreLine(this.words, this.onTap);

  @override
  Widget build(BuildContext context) {
    final look = LookColors.of(context);
    return LookBlock(
      color: look.panel,
      label: words,
      onTap: onTap,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 48),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 6, 6, 6),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  words,
                  style: TextStyle(
                    fontSize: 16,
                    height: kLookLine,
                    fontWeight: FontWeight.w500,
                    color: look.ink,
                  ),
                ),
              ),
              Icon(Icons.chevron_right, color: look.mute),
            ],
          ),
        ),
      ),
    );
  }
}

typedef _Line = ({String title, String figure, VoidCallback onTap});

/// What is visited, in words, with the way back and the way on. Its middle
/// scrolls when there is no room for all of it; the buttons always show.
class _Card extends StatelessWidget {
  final String title;
  final String figure;
  final String sub;
  final String? budget;
  final bool over;
  final List<_Line> lines;
  final VoidCallback onBack;
  final String action;
  final String? spokenAction;
  final VoidCallback onAction;

  const _Card({
    required this.title,
    required this.figure,
    required this.sub,
    required this.onBack,
    required this.action,
    required this.onAction,
    this.budget,
    this.over = false,
    this.lines = const [],
    this.spokenAction,
  });

  @override
  Widget build(BuildContext context) {
    final look = LookColors.of(context);
    final mute = TextStyle(fontSize: 15, height: 1.3, color: look.mute);
    return Material(
      color: look.panel,
      borderRadius: BorderRadius.circular(kLookRadius + 4),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Flexible(
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    MergeSemantics(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          // Side by side while both fit, else one under the
                          // other: neither is ever cut.
                          Wrap(
                            alignment: WrapAlignment.spaceBetween,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            spacing: 12,
                            children: [
                              Semantics(
                                header: true,
                                child: Text(
                                  title,
                                  style: TextStyle(
                                    fontSize: 20,
                                    height: kLookLine,
                                    fontWeight: FontWeight.w600,
                                    color: look.ink,
                                  ),
                                ),
                              ),
                              FittedBox(
                                fit: BoxFit.scaleDown,
                                child: Text(
                                  figure,
                                  maxLines: 1,
                                  style: TextStyle(
                                    fontSize: 24,
                                    height: kLookLine,
                                    fontWeight: FontWeight.w700,
                                    color: look.ink,
                                    fontFeatures: const [
                                      FontFeature.tabularFigures(),
                                    ],
                                  ),
                                ),
                              ),
                            ],
                          ),
                          Text(sub, style: mute),
                          if (budget case final b?)
                            Text(
                              b,
                              style: over
                                  ? mute.copyWith(color: look.out)
                                  : mute,
                            ),
                        ],
                      ),
                    ),
                    if (lines.isNotEmpty) const SizedBox(height: 6),
                    for (final l in lines) _CardLine(l),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(child: _CardButton('Back to orbit', onTap: onBack)),
                const SizedBox(width: 8),
                Expanded(
                  child: _CardButton(
                    action,
                    main: true,
                    spoken: spokenAction,
                    onTap: onAction,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// [LookButton] on a panel, where its own colour would not show.
class _CardButton extends StatelessWidget {
  final String label;
  final String? spoken;
  final bool main;
  final VoidCallback onTap;

  const _CardButton(
    this.label, {
    required this.onTap,
    this.main = false,
    this.spoken,
  });

  @override
  Widget build(BuildContext context) {
    final look = LookColors.of(context);
    final button = LookButton(label, main: main, spoken: spoken, onTap: onTap);
    if (main) return button;
    return DecoratedBox(
      position: DecorationPosition.foreground,
      decoration: BoxDecoration(
        border: Border.all(color: look.line),
        borderRadius: BorderRadius.circular(12),
      ),
      child: button,
    );
  }
}

class _CardLine extends StatelessWidget {
  final _Line line;
  const _CardLine(this.line);

  @override
  Widget build(BuildContext context) {
    final look = LookColors.of(context);
    final style = TextStyle(fontSize: 16, height: kLookLine, color: look.ink);
    return Semantics(
      container: true,
      button: true,
      label: '${line.title}, ${line.figure}',
      onTap: line.onTap,
      excludeSemantics: true,
      child: InkWell(
        onTap: line.onTap,
        child: DecoratedBox(
          decoration: BoxDecoration(
            border: Border(top: BorderSide(color: look.line, width: .5)),
          ),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48),
            child: Row(
              spacing: 12,
              children: [
                Expanded(
                  child: Text(
                    line.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: style,
                  ),
                ),
                Text(
                  line.figure,
                  style: style.copyWith(
                    fontWeight: FontWeight.w600,
                    fontFeatures: const [FontFeature.tabularFigures()],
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

/// Every category and every bill by name at the full text size, under the
/// scene when its own names cannot be that large.
class _All extends StatelessWidget {
  final PlanetsMonth shown;
  final Map<String, DueBill> bills;
  final void Function(String id) onCategory;
  final VoidCallback onBill;

  const _All(
    this.shown, {
    required this.bills,
    required this.onCategory,
    required this.onBill,
  });

  @override
  Widget build(BuildContext context) {
    final spent = [
      for (final c in shown.categories)
        if (c.amount > 0) c,
    ]..sort((a, b) => b.amount.compareTo(a.amount));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final c in spent)
          LookMoneyLine(
            title: c.name,
            leading: CategoryMark(
              categoryById(c.id, fallbackType: TxType.expense),
            ),
            figure: fmtMoneyWhole(c.at(shown.day)),
            onTap: () => onCategory(c.id),
          ),
        for (final b in shown.bills)
          LookMoneyLine(
            title: b.name,
            sub: shown.whenDue(b),
            figure: b.amount == null
                ? 'No amount set'
                : fmtMoneyWhole(b.amount!),
            onTap: onBill,
          ),
      ],
    );
  }
}

/// The page in the colours of space whatever theme is on: in the app the
/// theme is space already, and its accent colour is kept.
class _InSpace extends StatefulWidget {
  final Widget child;
  const _InSpace({required this.child});

  @override
  State<_InSpace> createState() => _InSpaceState();
}

class _InSpaceState extends State<_InSpace> {
  ThemeData? _from, _space;

  @override
  Widget build(BuildContext context) {
    final from = Theme.of(context);
    if (from.extension<LookColors>()?.isSpace ?? false) {
      return Theme(data: from, child: widget.child);
    }
    if (!identical(from, _from)) {
      _from = from;
      _space = from.copyWith(
        brightness: Brightness.dark,
        extensions: [
          for (final e in from.extensions.values)
            if (e is! LookColors) e,
          LookColors.space,
        ],
      );
    }
    return Theme(data: _space!, child: widget.child);
  }
}

/// Takes every touch on it, on its bare parts too: under it the scene would
/// answer with something that cannot be seen.
class _Solid extends StatelessWidget {
  final Widget child;
  const _Solid({required this.child});

  @override
  Widget build(BuildContext context) =>
      Listener(behavior: HitTestBehavior.opaque, child: child);
}

/// Tells its height after each layout that changed it.
class _Measured extends SingleChildRenderObjectWidget {
  final ValueChanged<double> onHeight;
  const _Measured({required this.onHeight, required super.child});

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderMeasured(onHeight);

  @override
  void updateRenderObject(BuildContext context, _RenderMeasured box) =>
      box.onHeight = onHeight;
}

class _RenderMeasured extends RenderProxyBox {
  _RenderMeasured(this.onHeight);
  ValueChanged<double> onHeight;
  double? _told;

  @override
  void performLayout() {
    super.performLayout();
    final h = size.height;
    if (h == _told) return;
    _told = h;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (attached && _told == h) onHeight(h);
    });
  }
}

/// Holds the planets' painted pictures, about 75 MB of graphics memory, for
/// the whole app: kept while the planets show, let go a minute after, or at
/// once when the phone is short of memory or the app leaves the screen. Never
/// under a page that still draws with them.
class PlanetsKeeper with WidgetsBindingObserver {
  PlanetsKeeper._();
  static final instance = PlanetsKeeper._();

  static const _after = Duration(minutes: 1);

  PlanetArt? _art;
  PlanetArt? get art => _art;

  /// The level a slow phone has stepped down to. For this run of the app
  /// only: one hot day does not lower the picture for good.
  PlanetsQuality quality = PlanetsQuality.full;

  int _users = 0;
  Timer? _timer;

  void take() {
    _users++;
    _timer?.cancel();
    _timer = null;
  }

  void leave() {
    _users--;
    if (_users == 0) _wait();
  }

  /// The one load under way, for everyone who asks while it runs: a page left
  /// and opened again waits for the same pictures.
  Future<PlanetArt>? _loading;

  Future<PlanetArt> load(
    Set<WorldLook> worlds,
    ValueChanged<PlanetArt> onShaders,
  ) async => _art ?? await (_loading ??= _load(worlds, onShaders));

  Future<PlanetArt> _load(
    Set<WorldLook> worlds,
    ValueChanged<PlanetArt> onShaders,
  ) async {
    try {
      final art = _art = await PlanetArt.load(worlds, onShaders: onShaders);
      WidgetsBinding.instance.addObserver(this);
      // Whoever asked may have gone.
      if (_users == 0) _wait();
      return art;
    } finally {
      _loading = null;
    }
  }

  void _wait() {
    _timer?.cancel();
    _timer = null;
    if (_art != null) _timer = Timer(_after, drop);
  }

  /// Lets go of the pictures, unless a page draws with them.
  void drop() {
    if (_users > 0) return;
    _timer?.cancel();
    _timer = null;
    if (_art == null) return;
    WidgetsBinding.instance.removeObserver(this);
    _art!.dispose();
    _art = null;
  }

  @override
  void didHaveMemoryPressure() => drop();

  // Out of sight the phone may throw them away, and nobody would look: a
  // page that shows them paints lost ones again by itself.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.hidden) drop();
  }
}
