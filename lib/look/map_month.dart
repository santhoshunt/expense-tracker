import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/dashboard_layout.dart';
import '../models/transaction.dart';
import '../providers/finance_provider.dart';
import '../providers/settings_provider.dart';
import '../screens/app_nav.dart';
import '../screens/dashboard_screen.dart' show budgetVerdict, showBillsDueSheet;
import '../services/import_health.dart';
import '../services/recurring_detector.dart';
import '../services/reminder_schedule.dart';
import '../services/safe_to_spend.dart';
import '../services/subscriptions.dart' show hiddenListKey;
import '../services/upcoming_items.dart';
import '../utils/dates.dart';
import '../utils/format.dart';
import '../widgets/balance_breakdown.dart';
import '../widgets/balance_gap_card.dart';
import '../widgets/import_health_banner.dart';
import '../widgets/motion.dart';
import 'look_colors.dart';
import 'look_parts.dart';
import 'map_layout.dart';
import 'month_player.dart';

// The map and its player are one feature to whoever draws them.
export 'month_player.dart';

/// How long a block takes to reach a new size while the month stands still.
const Duration kMapSettle = Duration(milliseconds: 500);

const double _side = 12;

/// This month's money as a map: a block per category sized by what it
/// spent, a striped one for what the budget has left, and what waits for
/// an answer.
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

class _MapMonthState extends State<MapMonth> {
  /// What the review tile's import warnings are read from.
  ImportHealthState _health = ImportHealthState.empty;
  DateTime? _lastScan;

  /// The ledger they were last read with.
  Object? _importsRev;

  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(
      onHide: () => widget.player?.settle(),
      // An import in the background may have written since.
      onShow: _readImports,
    );
    widget.player?.addListener(_onDay);
    importHealthChanged.addListener(_readImports);
    _readImports();
  }

  Future<void> _readImports({bool fromStorage = true}) async {
    final (health, lastScan) = await loadImportHealth(fromStorage: fromStorage);
    if (!mounted) return;
    setState(() {
      _health = health;
      _lastScan = lastScan;
    });
  }

  void _onDay() => setState(() {});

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
    _lifecycle.dispose();
    importHealthChanged.removeListener(_readImports);
    super.dispose();
  }

  bool _isThisMonth(DateTime now) =>
      widget.month.year == now.year && widget.month.month == now.month;

  /// This month against the cap, null without one, as the dashboard's budget
  /// card has it, and every bill still due. Worked out once per ledger, cap,
  /// hidden bills and day: finding the regular payments reads the whole
  /// ledger, and playing the month rebuilds every day.
  Object? _billsKey;
  SafeToSpend? _safe;
  List<DueBill> _bills = const [];

  void _workOutBills(FinanceProvider finance, DateTime now) {
    final settings = context.read<SettingsProvider>();
    final key = (
      finance.revision,
      settings.monthlyBudget,
      hiddenListKey(settings.hiddenUpcoming),
      DateTime(now.year, now.month, now.day),
    );
    // Out of sight the last answer does: coming back rebuilds.
    final seen = TickerMode.valuesOf(context).enabled;
    if (_billsKey == key || (!seen && _billsKey != null)) return;
    _billsKey = key;
    final cap = settings.monthlyBudget;
    final safe = computeSafeToSpend(
      finance,
      // The bills do not depend on the cap, but without one there is no
      // answer at all.
      cap: cap > 0 ? cap : 1,
      patterns: detectRecurringPatterns(
        finance.countedTransactions,
        now: now,
        alias: finance.merchantAlias,
        pinned: finance.subscriptionPins,
      ),
      hidden: settings.hiddenUpcoming,
      now: now,
    )!;
    _safe = cap > 0 ? safe : null;
    _bills = _everyBill(finance, safe.bills, now);
  }

  static List<String> _words(String name) => [
    for (final w in name.toLowerCase().split(
      RegExp(r'[^\p{L}\p{M}\p{N}]+', unicode: true),
    ))
      if (w.isNotEmpty) w,
  ];

  /// Whether [name] is about a card but not about which: "Pay card bill".
  static bool _generalCardName(String name) {
    const general = {
      'pay', 'paid', 'payment', 'payments', 'card', 'cards', 'credit', 'cc', //
      'bill', 'bills', 'due', 'dues', 'monthly', 'my', 'the', 'of', 'for',
    };
    final words = _words(name);
    return words.isNotEmpty && words.every(general.contains);
  }

  /// The budget's [counted] bills and those it leaves out: the cards' own,
  /// reminders with no amount and reminders to move money. Soonest first,
  /// so an overdue one leads.
  static List<DueBill> _everyBill(
    FinanceProvider finance,
    List<DueBill> counted,
    DateTime now,
  ) {
    final monthEnd = DateTime(now.year, now.month + 1, 0);
    final cards = [
      for (final u in buildUpcomingItems(
        finance,
        hits: const [],
        hidden: const {},
        now: now,
      ))
        // Muted: paid, or not billed yet.
        if (u.card != null && !u.muted && !u.due.isAfter(monthEnd))
          DueBill(
            due: u.due,
            label: u.label,
            amount: u.amount!,
            cardId: u.card!.id,
          ),
    ];
    // A reminder about a card listed here, or whose bill is paid, is that
    // bill again when due within 3 days of it. It says which card by name
    // ("Quill card", not "Quill home loan"), or filed under Card bill, by
    // nothing but general words. Any other name may be a card the app does
    // not know: that one stays, since a bill shown twice beats one missed.
    // One reminder for each bill.
    final reminders = {for (final r in finance.reminders) r.id: r};
    final open = [
      for (final a in finance.openAccounts)
        if (a.isCard) a,
    ];
    String padded(String name) => ' ${_words(name).join(' ')} ';
    final taken = <String>{};
    // Reminders whose card has an overdue bill listed: the card's next bill
    // comes after it, so a later date of theirs is not due yet.
    final overdue = <String>{};
    bool cardsOwn(DueBill b) {
      final r = reminders[b.reminderId];
      if (r == null) return false;
      if (overdue.contains(r.id)) return true;
      final name = padded(r.name);
      var named = [
        for (final a in open)
          if (_words(a.name).isNotEmpty &&
              name.contains(padded(a.name)) &&
              // One called just "Credit card" is in every card's name.
              (!_generalCardName(a.name) || _generalCardName(r.name)))
            a,
      ];
      // "Quill card 2" is not Quill card.
      named = [
        for (final a in named)
          if (!named.any(
            (o) =>
                padded(o.name).length > padded(a.name).length &&
                padded(o.name).contains(padded(a.name)),
          ))
            a,
      ];
      final filed = r.categoryId == kCardBillCategoryId;
      if (named.isEmpty
          ? !filed || !_generalCardName(r.name)
          : !filed && !name.contains(' card ')) {
        return false;
      }
      if (named.any((a) => a.dueDay == null)) return false;
      for (final a in named.isEmpty ? open : named) {
        if (a.dueDay == null) continue;
        final due = nextMonthlyOccurrence(
          a.dueDay!,
          addCalendarDays(b.due, -3),
        );
        if (calendarDaysBetween(b.due, due) > 3) continue;
        final listed = cards.any((c) => c.cardId == a.id && c.due == due);
        if (!listed && (a.billPaidMonth ?? '').compareTo(monthKey(due)) < 0) {
          continue;
        }
        if (!taken.add('${a.id} $due')) continue;
        if (listed && calendarDaysBetween(due, now) > 0) overdue.add(r.id);
        return true;
      }
      return false;
    }

    return [
      ...cards,
      for (final b in [
        ...counted,
        for (final r in finance.reminders)
          if ((r.expectedAmount == null || isTransferCategory(r.categoryId)) &&
              categoryById(r.categoryId, fallbackType: TxType.expense).type ==
                  TxType.expense)
            for (final due in reminderDueDatesBetween(
              r,
              addCalendarDays(now, -kReminderGraceDays),
              monthEnd,
            ))
              if (!reminderOccurrenceDone(r, due))
                DueBill(
                  due: due,
                  label: r.name,
                  amount: r.expectedAmount ?? 0,
                  reminderId: r.id,
                ),
      ])
        if (!cardsOwn(b)) b,
    ]..sort((a, b) => a.due.compareTo(b.due));
  }

  /// The Overview's import warnings, most urgent first, worked out again
  /// when the ledger, the record or the day moves.
  Object? _warningsKey;
  List<ImportWarning> _warnings = const [];

  List<ImportWarning> _importWarnings(FinanceProvider finance, DateTime now) {
    final key = (
      finance.revision,
      _health,
      _lastScan,
      DateTime(now.year, now.month, now.day),
    );
    if (_warningsKey == key) return _warnings;
    _warningsKey = key;
    return _warnings = buildImportWarnings(
      _health,
      detectSilentBanks(
        finance.transactions.followedBy(finance.pendingTransactions),
        now,
        scannedUntil: _lastScan,
      ),
      now,
    );
  }

  /// The month's rows, with no more blocks in the short row than [width] has
  /// room to name: the rest join the "N smaller" line.
  static List<MapRow> _rowsIn(
    BuildContext context,
    List<MapSpend> spend,
    double width,
  ) {
    for (var most = kMapBlocks; ; most--) {
      final rows = mapRows(spend, most: most);
      final strip = [
        for (final r in rows)
          if (r.kind == MapRowKind.strip)
            for (final e in r.blocks)
              _Block.leastWidth(context, e, small: true) + kMapGap,
      ];
      final need = strip.fold(-kMapGap, (s, w) => s + w);
      if (strip.length < 2 || need <= width) return rows;
    }
  }

  @override
  Widget build(BuildContext context) {
    final finance = context.watch<FinanceProvider>();
    final cap = context.select<SettingsProvider, double>(
      (s) => s.monthlyBudget,
    );
    // A bill hidden or shown again changes the bills tile.
    context.select<SettingsProvider, String>(
      (s) => hiddenListKey(s.hiddenUpcoming),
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
    final at = {
      for (final e
          in day == null ? whole : finance.expenseByCategoryThrough(month, day))
        e.key.id: e.value,
    };
    _workOutBills(finance, now);
    final (review, due) = _tiles(look, finance, now);
    final leftBlock = _leftBlock(
      look,
      cap: cap,
      spent: spent,
      day: day,
      now: now,
    );

    return ColoredBox(
      color: look.bg,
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
            final mapHeight = math.max(
              mapMinHeight(rows, text: text, leftLeast: leftLeast),
              box.maxHeight - tiles - 12,
            );
            return SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(_side, 0, _side, 6),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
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
                        at: at,
                        size: Size(width, mapHeight),
                        text: text,
                        grown: day == null || total <= 0 ? 1.0 : spent / total,
                        playing: widget.player?.playsIn(month) ?? false,
                        // With no budget the striped block is measured against
                        // the whole month, so the blocks still grow in it.
                        left: cap > 0 ? cap - spent : total * 0.42,
                        leftBlock: leftBlock,
                        leftLeast: leftLeast,
                        onTap: (id) => widget.onViewCategory(id, month),
                        onSmaller: () => widget.onOpenDetails(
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
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  /// The striped block: what the budget has left, how far over it the month
  /// is, or with no budget what the month spent.
  _LeftBlock _leftBlock(
    LookColors look, {
    required double cap,
    required double spent,
    required int? day,
    required DateTime now,
  }) {
    final month = widget.month;
    final thisMonth = _isThisMonth(now);
    final when = thisMonth ? 'this month' : 'in ${monthFormat.format(month)}';
    final on = day == null ? null : '$day ${monthFormat.format(month)}';
    final budget = fmtMoneyWhole(cap);
    final left = cap - spent;
    final over = cap > 0 && left < 0;
    final safe = thisMonth && day == null ? _safe : null;
    final waiting = (safe?.pendingSpent ?? 0) > 0;
    final String words;
    if (cap <= 0) {
      words = on != null ? 'spent by $on' : 'spent $when. Tap to set a budget.';
    } else if (over) {
      words = 'over the $budget budget';
    } else if (on != null) {
      words = 'left on $on';
    } else if (month.isBefore(DateTime(now.year, now.month))) {
      words = 'was left of $budget';
    } else if (thisMonth && spent <= 0 && !waiting) {
      words = 'to spend this month. Nothing used yet.';
    } else {
      // A month ahead is reached when a row is dated into it.
      words = 'left of $budget $when';
    }
    return _LeftBlock(
      look: look,
      amount: fmtMoneyWhole(cap > 0 ? left.abs() : spent),
      words: words,
      // The figure above counts neither what waits for review nor the bills
      // due; the budget card's verdict counts both. "Budget bills": the
      // tile below also counts the cards' own, which no budget does.
      verdict: safe == null
          ? null
          : safe.billsDue > 0
          ? '${fmtMoneyWhole(safe.remainingAfterToday.abs())} '
                '${safe.over ? 'over' : 'left'} once budget bills are paid'
          : waiting
          ? '${budgetVerdict(safe)}, counting payments to review'
          : null,
      verdictOver: safe?.over ?? false,
      over: over,
      // The cap has no sheet of its own: it is the field on Cockpit's
      // Budgets tab. Once set, the dashboard's budget card has its parts.
      onTap: () => cap > 0
          ? widget.onOpenDetails(section: DashboardSection.monthlyBudget)
          : goCockpitBudgets(context),
    );
  }

  /// What waits for an answer now, whichever month shows: imports to
  /// review, or a stopped import or a missing payment, and bills due.
  (_Tile review, _Tile due) _tiles(
    LookColors look,
    FinanceProvider finance,
    DateTime now,
  ) {
    // Rebuilt when a suggestion is dismissed or restored, as Home's badge.
    context.select<SettingsProvider, int>(
      (s) => s.dismissedPairSuggestions.length,
    );
    final reviews = finance.reviewCount(
      context.read<SettingsProvider>().dismissedPairSuggestions,
    );
    final gaps = watchBalanceGaps(context);
    if (!identical(_importsRev, finance.revision)) {
      // Delete all data drops the import record with no signal of its own.
      if (_importsRev != null) _readImports(fromStorage: false);
      _importsRev = finance.revision;
    }
    final warnings = reviews > 0
        ? const <ImportWarning>[]
        : _importWarnings(finance, now);
    // A ledger with nothing in it has two ways to start instead.
    final fresh = !finance.hasTransactions;

    final _Tile review;
    if (reviews > 0) {
      review = _Tile(
        look: look,
        title: '$reviews to review',
        words: 'Check what was imported',
        onTap: () => goReview(context),
      );
    } else if (warnings.isNotEmpty) {
      review = _Tile(
        look: look,
        title: 'Not importing',
        words: importWarningTitle(warnings.first),
        // The Overview's top: its notice has Dismiss and the other answers.
        onTap: () => widget.onOpenDetails(section: DashboardSection.week),
      );
    } else if (gaps.isNotEmpty) {
      review = _Tile(
        look: look,
        title: gaps.length == 1
            ? 'Missing payment'
            : '${gaps.length} missing payments',
        words: balanceGapTitle(gaps.first),
        onTap: () => showGapsSheet(context),
      );
    } else if (fresh && AppNav.instance.canImportSms) {
      review = _Tile(
        look: look,
        title: 'Read bank SMS',
        words: 'Fills in this month by itself',
        onTap: () => AppNav.instance.importSms(context),
      );
    } else {
      review = _Tile(
        look: look,
        title: 'All reviewed',
        words: 'Nothing waiting',
        quiet: true,
        onTap: () => goReview(context),
      );
    }

    final _Tile due;
    final bills = _bills;
    if (bills.isNotEmpty) {
      final next = bills.first;
      final late = next.due.isBefore(DateTime(now.year, now.month, now.day));
      due = _Tile(
        look: look,
        title: '${bills.length} ${bills.length == 1 ? 'bill' : 'bills'} due',
        words:
            '${late ? 'Overdue' : 'Next'}: ${next.label}, '
            '${fmtDayHeading(next.due, now: now)}',
        onTap: () => showBillsDueSheet(context, bills),
      );
    } else if (fresh && finance.reminders.isEmpty) {
      due = _Tile(
        look: look,
        title: 'Add a bill',
        words: 'So it can remind you',
        onTap: () => goNewReminder(context),
      );
    } else {
      due = _Tile(
        look: look,
        title: 'No bills due',
        words: 'Nothing due in ${monthFormat.format(now)}',
        quiet: true,
        onTap: () => widget.onOpenDetails(section: DashboardSection.projection),
      );
    }

    return (review, due);
  }
}

/// One month's blocks. They ease to each new size from the one they have,
/// at one even pace while the month plays.
class _MapBoard extends StatefulWidget {
  final List<MapRow> rows;
  final Map<String, double> at;
  final Size size;
  final double text;
  final double grown;
  final double left;
  final bool playing;
  final Widget leftBlock;
  final double leftLeast;
  final void Function(String categoryId) onTap;
  final VoidCallback onSmaller;

  const _MapBoard({
    super.key,
    required this.rows,
    required this.at,
    required this.size,
    required this.text,
    required this.grown,
    required this.left,
    required this.playing,
    required this.leftBlock,
    required this.leftLeast,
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

  @override
  Widget build(BuildContext context) {
    final w = widget;
    final look = LookColors.of(context);
    final places = placeMap(
      w.rows,
      at: w.at,
      left: w.left,
      size: w.size,
      grown: w.grown,
      text: w.text,
      leftLeast: w.leftLeast,
      names: {
        for (final r in w.rows)
          if (r.kind != MapRowKind.smaller)
            for (final (blocks, small) in [
              (r.blocks, r.kind == MapRowKind.strip),
              (r.side, true),
            ])
              for (final e in blocks)
                e.key.id: _Block.leastWidth(context, e, small: small),
      },
    );
    final joins = _placed;
    _placed = true;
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

    Widget block(MapSpend e, {required bool small}) => placed(
      'block-${e.key.id}',
      places.blocks[e.key.id]!,
      _Block(
        category: e.key,
        amount: w.at[e.key.id] ?? 0,
        small: small,
        onTap: () => w.onTap(e.key.id),
      ),
    );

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
                amount: r.blocks.fold(0.0, (s, e) => s + (w.at[e.key.id] ?? 0)),
                onTap: w.onSmaller,
              ),
            )
          else ...[
            for (final e in r.blocks)
              block(e, small: r.kind == MapRowKind.strip),
            for (final e in r.side) block(e, small: true),
          ],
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
  final VoidCallback onTap;

  const _Block({
    required this.category,
    required this.amount,
    required this.small,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final amountLine =
        MediaQuery.textScalerOf(context).scale(_amountStyle(small).fontSize!) *
        kLookLine;
    final padX = _padX(small);
    final padY = small ? 8.0 : 10.0;
    final figure = fmtMoneyWhole(amount);
    return LookBlock(
      color: blockColor(category.color),
      label: '${category.label}, $figure',
      onTap: onTap,
      child: LayoutBuilder(
        builder: (context, box) {
          final h = box.maxHeight - padY * 2;
          final showAmount =
              box.maxHeight >= amountLine + 4 && box.maxWidth >= padX * 2 + 24;
          if (!showAmount) return const SizedBox.expand();
          final name = fitLookName(
            context,
            category.label,
            size: _nameSize(small),
            // 2dp spare: a line's height rounds up.
            room: Size(box.maxWidth - padX * 2, h - amountLine - 2),
          );
          final showName = h - amountLine - 2 >= name.size * kLookLine;
          return Padding(
            padding: EdgeInsets.symmetric(
              horizontal: padX,
              vertical: showName ? padY : 2,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: showName
                  ? MainAxisAlignment.spaceBetween
                  : MainAxisAlignment.center,
              children: [
                if (showName)
                  Text(
                    category.label,
                    maxLines: name.lines,
                    overflow: TextOverflow.ellipsis,
                    textScaler: TextScaler.noScaling,
                    style: TextStyle(
                      fontSize: name.size,
                      height: kLookLine,
                      fontWeight: FontWeight.w500,
                      // None, so a smaller size is narrower in proportion.
                      letterSpacing: 0,
                      color: kBlockInk,
                    ),
                  ),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(figure, maxLines: 1, style: _amountStyle(small)),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  static double _padX(bool small) => small ? 9 : 12;
  static double _nameSize(bool small) => small ? 14 : 15;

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
                          decoration: BoxDecoration(
                            color: blockColor(e.key.color),
                            borderRadius: BorderRadius.circular(4),
                          ),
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
  final String amount;
  final String words;

  /// The budget card's own verdict; null when the figure above says it all.
  final String? verdict;
  final bool verdictOver;
  final bool over;
  final VoidCallback onTap;

  const _LeftBlock({
    required this.look,
    required this.amount,
    required this.words,
    required this.verdict,
    required this.verdictOver,
    required this.over,
    required this.onTap,
  });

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
    final verdict = this.verdict;
    return _padY * 2 +
        40 * text +
        lines(words, _wordsStyle) +
        (verdict == null ? 0 : lines(verdict, _verdictStyle));
  }

  @override
  Widget build(BuildContext context) {
    final color = over ? look.out : look.ink;
    final verdict = this.verdict;
    return LookBlock(
      color: Colors.transparent,
      label: verdict == null ? '$amount $words' : '$amount $words. $verdict',
      onTap: onTap,
      child: CustomPaint(
        painter: HatchPainter(
          stripe: look.hatch,
          edge: over ? look.out : look.line,
          dashed: !over,
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: _padX,
            vertical: _padY,
          ),
          child: Column(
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
  final String title;
  final String words;

  /// Nothing to do: the title steps back.
  final bool quiet;
  final VoidCallback onTap;

  const _Tile({
    required this.look,
    required this.title,
    required this.words,
    required this.onTap,
    this.quiet = false,
  });

  static const double _padX = 14;
  static const double _padY = 9;
  static const _titleStyle = TextStyle(fontSize: 19, height: kLookLine);
  static const _wordsStyle = TextStyle(fontSize: 14, height: kLookLine);

  /// The height that shows every word at [width].
  double heightAt(BuildContext context, double width) =>
      lookTextSize(context, title, _titleStyle).height +
      lookTextSize(
        context,
        words,
        _wordsStyle,
        width: width - _padX * 2,
      ).height +
      _padY * 2 +
      2;

  @override
  Widget build(BuildContext context) => LookBlock(
    color: look.panel,
    label: '$title. $words',
    onTap: onTap,
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: _padX, vertical: _padY),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              title,
              maxLines: 1,
              style: _titleStyle.copyWith(
                fontWeight: quiet ? FontWeight.w500 : FontWeight.w600,
                color: quiet ? look.mute : look.ink,
              ),
            ),
          ),
          Text(words, style: _wordsStyle.copyWith(color: look.mute)),
        ],
      ),
    ),
  );
}

/// The map's app bar title: the month between its arrows, a tap on it
/// opening the dashboard, and today's balance at the end.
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
    final balance = finance.hasNetAccounts ? finance.netWorth : finance.balance;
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
        final room = box.maxWidth - gap - (canNext ? 96 : 48);
        double wide(String text, TextStyle style) =>
            lookTextSize(context, text, style).width;
        // The month and the balance share what the arrows leave and shrink
        // alike in it. Where that would take the balance under 14, first the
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
          if (MediaQuery.textScalerOf(context).scale(18) * k >= 14) break;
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
                      hint: 'Opens the details',
                      child: InkWell(
                        borderRadius: BorderRadius.circular(12),
                        onTap: onOpenDetails,
                        child: SizedBox(
                          height: 48,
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
