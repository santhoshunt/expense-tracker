import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/dashboard_layout.dart';
import '../models/transaction.dart';
import '../providers/finance_provider.dart';
import '../providers/settings_provider.dart';
import '../screens/add_transaction_sheet.dart';
import '../screens/app_nav.dart';
import '../screens/transactions_screen.dart'
    show TxFilterRequest, openLookPayments;
import '../services/budget.dart' show singleCategoryBudget;
import '../services/merchant_stats.dart';
import '../services/monthly_recap.dart';
import '../services/safe_to_spend.dart';
import '../services/spend_comparison.dart';
import '../services/spend_history.dart';
import '../services/weekly_digest.dart';
import '../services/year_comparison.dart';
import '../utils/fiscal_year.dart';
import '../utils/format.dart';
import '../utils/haptics.dart';
import '../widgets/chart_popup.dart';
import '../widgets/info_tip.dart';
import '../widgets/monthly_recap_card.dart' show paceWords;
import '../widgets/pdf_export_flow.dart' show exportPeriodPdf;
import '../widgets/period_picker.dart';
import '../widgets/spend_comparison_cards.dart';
import '../widgets/spending_heatmap.dart' show heatmapChoice, heatmapTotalLine;
import 'compare_page.dart';
import 'day_grid.dart';
import 'every_bill.dart' show regularPayments;
import 'history_page.dart';
import 'look_charts.dart';
import 'look_colors.dart';
import 'look_part.dart';
import 'look_parts.dart';
import 'month_layout.dart';
import 'recap_page.dart';
import 'split_page.dart';
import 'trend_map.dart';

part 'trends_page.dart';
part 'year_page.dart';

/// The three pages about a stretch of time, one tap apart.
enum LookMonthView { month, trends, year }

/// Where the Month page was left, while the app runs: the page used last and
/// how far each of the three was scrolled. Home keeps it.
class MonthSpot {
  LookMonthView view = LookMonthView.month;

  /// The places are of this month: another one starts at its top.
  DateTime? month;
  final Map<LookMonthView, double> places = {};
}

/// Opens the Month page on [month], at [part] when given. [heatmap] is what
/// the day grid shows for this visit, '' for all spending, whatever is
/// stored. With [spot] it opens as it was left, on [view] when given.
void openLookMonth(
  BuildContext context,
  DateTime month, {
  LookMonthView? view,
  MonthPart? part,
  String? heatmap,
  MonthSpot? spot,
}) => openLookPage(
  context,
  'month',
  (_) => LookMonthPage(
    month: month,
    view: view ?? spot?.view ?? LookMonthView.month,
    part: part,
    heatmap: heatmap,
    spot: spot,
  ),
);

/// A month's money: its days, categories, names and what only moved; how it
/// stands against other months; and its year.
class LookMonthPage extends StatefulWidget {
  final DateTime month;
  final LookMonthView view;
  final MonthPart? part;
  final String? heatmap;
  final MonthSpot? spot;

  const LookMonthPage({
    super.key,
    required this.month,
    this.view = LookMonthView.month,
    this.part,
    this.heatmap,
    this.spot,
  });

  @override
  State<LookMonthPage> createState() => _LookMonthPageState();
}

class _LookMonthPageState extends State<LookMonthPage> {
  late DateTime _month = DateTime(widget.month.year, widget.month.month);
  late LookMonthView _view = widget.view;

  /// The heatmap widget's own choice, until another is picked here.
  late String? _heatmap = widget.heatmap;

  /// Where a widget's tap lands, shown for this visit though it is hidden.
  final GlobalKey _landing = GlobalKey();

  /// The month of the columns whose figures show beside it.
  DateTime? _picked;

  /// Where each of the three pages stands.
  late final Map<LookMonthView, double> _places = _placesOf(widget.spot);

  Map<LookMonthView, double> _placesOf(MonthSpot? spot) {
    if (spot == null) return {};
    if (spot.month != _month) spot.places.clear();
    spot.month = _month;
    return spot.places;
  }

  late ScrollController _scroll = _scrollOf(_view);

  ScrollController _scrollOf(LookMonthView view) {
    widget.spot?.view = view;
    final scroll = ScrollController(initialScrollOffset: _places[view] ?? 0);
    return scroll..addListener(() => _places[view] = scroll.offset);
  }

  /// Another of the three pages, as it was left; at its [top] when it is
  /// about something else now.
  void _turn(LookMonthView view, {bool top = false}) {
    if (top) _places.remove(view);
    if (view == _view) return;
    final old = _scroll;
    setState(() {
      _view = view;
      _picked = null;
      _scroll = _scrollOf(view);
    });
    // The page it moved is still on screen in this frame.
    WidgetsBinding.instance.addPostFrameCallback((_) => old.dispose());
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  final _comparison = Kept<MonthComparison>();
  final _yearComparison = Kept<YearComparison?>();
  final _names = Kept<List<MerchantSpend>>();
  final _bills = Kept<List<DueBill>>();

  /// The page under its three choices, built and laid out again only when
  /// something it shows has changed ([_shown]).
  final _body = Kept<Widget>();

  /// Everything [_body] is made from.
  Object _shown(
    FinanceProvider finance,
    SettingsProvider settings,
    DateTime now,
    double height,
  ) => (
    finance.revision,
    _day(now),
    _day(weekClock()),
    _day(recapClock()),
    _view,
    _month,
    _picked,
    _heatmap,
    LookColors.of(context),
    // Only the Trends map is drawn to the page's height.
    _view == LookMonthView.trends ? height : 0,
    AppNav.instance.canImportSms,
    settings.hideIncome,
    settings.yearStart,
    settings.categorySort,
    settings.heatmapFilter,
    settings.hiddenUpcoming.join('|'),
    [
      for (final page in MonthPartPage.values)
        for (final part in settings.monthParts(page)) part.name,
    ].join('|'),
  );

  @override
  void initState() {
    super.initState();
    if (widget.part == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final at = _landing.currentContext;
      if (at != null) Scrollable.ensureVisible(at);
    });
  }

  /// Another month, or the same one of another year, never past the latest
  /// there is: that year may not have come so far. The map behind follows,
  /// so Back never lands on a month this page has left.
  void _show(DateTime month) {
    final finance = context.read<FinanceProvider>();
    final latest = latestMonthWithData(finance, finance.figuresNow);
    if (month.isAfter(latest)) month = latest;
    widget.spot?.month = month;
    setState(() {
      _month = month;
      _picked = null;
    });
    AppNav.instance.showDashboardMonth(month);
  }

  /// The figures of [month]'s columns beside the one that was tapped, so
  /// nothing moves and nothing has to be scrolled to.
  Future<void> _pick(
    BuildContext column,
    DateTime month, {
    required List<(String, String)> rows,
  }) async {
    final box = column.findRenderObject()! as RenderBox;
    Haptics.tick();
    setState(() => _picked = month);
    await showAnchoredBubble(
      context,
      anchor: chartAnchor(column, box.size.center(Offset.zero)),
      maxWidth: kChartPopupWidth,
      content: (_) => ChartPopup(
        title: fmtMonth(month),
        rows: rows,
        link: InfoLink(
          label: 'Open ${fmtMonth(month)}',
          onTap: (_) => _openPicked(month),
        ),
        host: context,
      ),
    );
    if (mounted && _picked == month) setState(() => _picked = null);
  }

  /// A column's month as the page's own.
  void _openPicked(DateTime month) {
    _turn(LookMonthView.month, top: true);
    _show(month);
  }

  void _open(TxFilterRequest request) => openLookPayments(context, request);

  /// The day the ledger's sums are kept for.
  static DateTime _day(DateTime d) => DateTime(d.year, d.month, d.day);

  MonthComparison _compared(FinanceProvider finance, DateTime now) =>
      _comparison.of((
        finance.revision,
        _month,
        _day(now),
      ), () => buildMonthComparison(finance, _month, now: now));

  @override
  Widget build(BuildContext context) {
    final finance = context.watch<FinanceProvider>();
    final settings = context.watch<SettingsProvider>();
    final now = finance.figuresNow;
    final sm = settings.yearStart.month;
    final year = yearStartOf(_month, sm);
    final yearly = _view == LookMonthView.year;
    final latest = latestMonthWithData(finance, now);
    final more = yearly
        ? year < yearStartOf(latest, sm)
        : _month.isBefore(latest);
    DateTime step(int by) => yearly
        ? DateTime(_month.year + by, _month.month)
        : DateTime(_month.year, _month.month + by);

    final thisYear = _month.year == now.year;
    final name = thisYear ? monthFormat.format(_month) : fmtMonth(_month);
    final what = yearly ? 'year' : 'month';
    return LookPage(
      title: yearly ? yearLabel(year, sm) : name,
      lead: LookPeriodTitle(
        yearly ? yearLabel(year, sm) : name,
        short: yearly
            ? yearLabel(year, sm).replaceFirst('FY ', '')
            : (thisYear ? shortMonthFormat : shortMonthYearFormat).format(
                _month,
              ),
        hint: 'Pick a $what',
        onTap: () async {
          final picked = await pickPeriod(
            context,
            finance,
            month: _month,
            now: now,
            yearStart: yearly ? sm : null,
          );
          if (picked != null && mounted) _show(picked);
        },
      ),
      actions: [
        ...lookSteps(
          context,
          what: what,
          onPrevious: () => _show(step(-1)),
          onNext: more ? () => _show(step(1)) : null,
        ),
        LookButton(
          'PDF',
          spoken: '${yearly ? 'Year' : 'Month'} report, PDF',
          onTap: () => exportPeriodPdf(
            context,
            finance,
            month: _month,
            yearStart: yearly ? sm : null,
          ),
        ),
      ],
      body: LayoutBuilder(
        builder: (context, box) => SingleChildScrollView(
          key: ValueKey(_view),
          controller: _scroll,
          padding: const EdgeInsets.only(bottom: 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(kLookSide, 0, kLookSide, 14),
                child: LayoutBuilder(
                  builder: (context, box) {
                    // Short rather than on a line of its own.
                    final room = (box.maxWidth - 12) / 3 - LookChip.side * 2;
                    String fit(String name, String short) =>
                        lookNameWidth(
                              context,
                              name,
                              15,
                              two: true,
                              weight: FontWeight.w600,
                            ) >
                            room * kLookHair
                        ? short
                        : name;
                    return LookChoices([
                      for (final (view, name, short) in [
                        (
                          LookMonthView.month,
                          monthFormat.format(_month),
                          shortMonthFormat.format(_month),
                        ),
                        (LookMonthView.trends, 'Trends', 'Trends'),
                        (
                          LookMonthView.year,
                          yearLabel(year, sm),
                          yearLabel(year, sm).replaceFirst('FY ', ''),
                        ),
                      ])
                        LookChip(
                          fit(name, short),
                          spoken: name,
                          on: view == _view,
                          onTap: () => _turn(view),
                        ),
                    ]);
                  },
                ),
              ),
              _body.of(
                _shown(finance, settings, now, box.maxHeight),
                () => Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: switch (_view) {
                    LookMonthView.month => _monthBody(finance, settings, now),
                    LookMonthView.trends => _trendsBody(
                      finance,
                      settings,
                      now,
                      box.maxHeight,
                    ),
                    LookMonthView.year => _yearBody(
                      finance,
                      settings,
                      now,
                      year,
                      sm,
                    ),
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  List<Widget> _monthBody(
    FinanceProvider finance,
    SettingsProvider settings,
    DateTime now,
  ) {
    final running = _month == DateTime(now.year, now.month);
    final spent = finance.expenseInMonth(_month);
    final monthName = monthFormat.format(_month);
    return [
      LookFigure(
        art: LookArt.system,
        figure: fmtMoneyWhole(spent),
        sub: running ? 'spent so far' : 'spent in $monthName',
      ),
      if (finance.hasTransactions && spent <= 0)
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: kLookSide),
          child: LookNote(
            'Nothing spent in $monthName${running ? ' yet' : ''}.',
          ),
        ),
      if (!finance.hasTransactions)
        LookSection(
          title: 'Nothing here yet',
          children: [
            if (AppNav.instance.canImportSms)
              LookLine(
                title: 'Read bank SMS',
                sub: 'Fills in this month by itself',
                opens: true,
                onTap: () => AppNav.instance.importSms(context),
              ),
            LookLine(
              title: 'Add a payment',
              opens: true,
              onTap: () => showAddTransactionSheet(context),
            ),
          ],
        ),
      _boxes(
        settings,
        income: finance.incomeInMonth(_month),
        saved: finance.savingsOutflowInMonth(_month),
        onIncome: TxFilterRequest(type: TxType.income, month: _month),
        // Every kind of row: to savings is a transfer by default.
        onSaved: TxFilterRequest(
          categoryId: kSavingsTransferCategoryId,
          month: _month,
        ),
      ),
      ..._parts(settings, finance, now),
      LookSection(
        children: [
          LookLine(
            title: 'All payments',
            sub: 'Everything spent in $monthName',
            opens: true,
            onTap: () =>
                _open(TxFilterRequest(type: TxType.expense, month: _month)),
          ),
        ],
      ),
      _howItCounts(
        'Confirmed spending. Transfers and card bill payments are left out, '
        'and a split bill counts only your share. A month is measured '
        "against its own biggest day, and a dot marks a day a bill is due. "
        'Names come from the SMS or the note.',
      ),
      _whatShows(settings, MonthPartPage.month),
    ];
  }

  /// Money in, unless it is hidden, and money put aside.
  Widget _boxes(
    SettingsProvider settings, {
    required double income,
    required double saved,
    required TxFilterRequest onIncome,
    required TxFilterRequest onSaved,
  }) => Padding(
    padding: const EdgeInsets.fromLTRB(kLookSide, 14, kLookSide, 0),
    child: LookBoxes([
      if (!settings.hideIncome)
        LookBox(
          label: 'Came in',
          value: fmtMoneyWhole(income),
          onTap: () => _open(onIncome),
        ),
      LookBox(
        label: 'Moved to savings',
        value: fmtMoneyWhole(saved),
        onTap: () => _open(onSaved),
      ),
    ]),
  );

  Widget _howItCounts(String text) => LookPart(
    id: 'counts',
    title: 'How it counts',
    sub: 'What is in these figures and what is not',
    children: (_) => [
      LookSection(
        children: [
          LookNote(text),
          LookLine(
            title: 'A category looks wrong?',
            sub: 'Set up rules',
            opens: true,
            onTap: () => goCockpitRules(context),
          ),
        ],
      ),
    ],
  );

  Widget _whatShows(SettingsProvider settings, MonthPartPage page) {
    final hidden = settings.hiddenMonthParts(page);
    return LookSection(
      children: [
        LookLine(
          title: 'What shows here',
          sub: hidden == 0
              ? 'Hide a part or change the order'
              : '$hidden ${hidden == 1 ? 'part' : 'parts'} hidden',
          opens: true,
          onTap: () => goCockpitDashboard(
            context,
            page == MonthPartPage.month
                ? DashboardPage.breakdown
                : DashboardPage.trends,
          ),
        ),
      ],
    );
  }

  /// [part] folded to its answer, or open as it was left.
  Widget _part(
    MonthPart part, {
    String? title,
    required String sub,
    bool open = false,
    required List<Widget> Function() children,
  }) => LookPart(
    key: ValueKey(('part', part, _month)),
    id: part.name,
    title: title ?? part.label,
    sub: sub,
    open: open,
    visit: part == widget.part && _month == widget.month,
    children: (_) => children(),
  );

  /// The parts in the order picked for them. Those that are one line stand
  /// together while they follow each other.
  List<Widget> _parts(
    SettingsProvider settings,
    FinanceProvider finance,
    DateTime now,
  ) {
    final out = <Widget>[];
    var lines = <Widget>[];
    void close() {
      if (lines.isNotEmpty) {
        out.add(
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: kLookSide),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: lines,
            ),
          ),
        );
      }
      lines = [];
    }

    final parts = settings.monthParts(MonthPartPage.month);
    for (final part in [
      ...parts,
      // The heatmap widget asked for it.
      if (_heatmap != null && !parts.contains(MonthPart.dayByDay))
        MonthPart.dayByDay,
    ]) {
      final line = _line(part, finance, settings, now);
      if (line != null) {
        lines.add(line);
        continue;
      }
      final section = switch (part) {
        MonthPart.dayByDay => _dayByDay(finance, settings, now),
        MonthPart.byCategory => _categoriesPart(finance),
        MonthPart.topNames => _topNames(finance),
        _ => null,
      };
      if (section == null) continue;
      close();
      out.add(
        part == widget.part
            ? KeyedSubtree(key: _landing, child: section)
            : section,
      );
    }
    close();
    return out;
  }

  Widget? _dayByDay(
    FinanceProvider finance,
    SettingsProvider settings,
    DateTime now,
  ) {
    // Under other months the bills show as the spending they became.
    final bills = _month != DateTime(now.year, now.month)
        ? const <DueBill>[]
        : _bills.of(
            (finance.revision, settings.hiddenUpcoming.join('|'), _day(now)),
            () => heatmapBillsDue(
              finance,
              patterns: regularPayments(finance, now),
              hidden: settings.hiddenUpcoming,
              now: now,
            ),
          );
    // An empty month still has its days; an empty ledger has nothing yet.
    if (!finance.hasTransactions && bills.isEmpty) return null;
    final filter = _heatmap ?? settings.heatmapFilter;
    final choice = heatmapChoice(finance, filter);
    return _part(
      MonthPart.dayByDay,
      sub: [
        heatmapTotalLine(
          finance.expenseByDayInMonth(_month, only: choice?.filter),
        ),
        ?choice?.label,
      ].join(', '),
      open: true,
      children: () => [
        LookDayGrid(
          month: _month,
          bills: bills,
          filter: filter,
          onFilter: (f) {
            // A pick is the user's own choice again, and stays.
            setState(() => _heatmap = null);
            settings.setHeatmapFilter(f);
          },
        ),
      ],
    );
  }

  Widget? _categoriesPart(FinanceProvider finance) {
    final spend = finance.expenseByCategory(_month);
    if (spend.isEmpty) return null;
    final total = spend.fold(0.0, (s, e) => s + e.value);
    final MapEntry(key: top, value: most) = spend.first;
    return _part(
      MonthPart.byCategory,
      sub: [
        '${spend.length} ${spend.length == 1 ? 'category' : 'categories'}',
        if (total > 0) '${top.label} ${(most / total * 100).round()}%',
      ].join(', '),
      children: () => [_byCategory(spend, key: _month, budgets: finance)!],
    );
  }

  /// Every category of [spend], largest first. With [budgets], the limit of
  /// one that has its own. The year's has its name over it.
  Widget? _byCategory(
    List<MapEntry<TxCategory, double>> spend, {
    required Object key,
    FinanceProvider? budgets,
    bool yearly = false,
  }) {
    if (spend.isEmpty) return null;
    final look = LookColors.of(context);
    final total = spend.fold(0.0, (s, e) => s + e.value);
    return LookSection(
      title: yearly ? MonthPart.byCategory.label : '',
      trailing: yearly
          ? '${spend.length} ${spend.length == 1 ? 'category' : 'categories'}'
          : '',
      children: [
        LookShowAll(
          key: ValueKey(('categories', key)),
          noun: 'categories',
          count: spend.length,
          line: (i) {
            final MapEntry(key: c, value: v) = spend[i];
            final limit = budgets == null
                ? null
                : singleCategoryBudget(budgets.budgets, c.id)?.limit;
            final over = limit != null && v > limit;
            return LookMoneyLine(
              leading: CategoryMark(c),
              title: c.label,
              sub: shareWords(
                v,
                total,
                of: yearly ? 'year' : 'month',
                limit: limit,
              ),
              bar: LookBar(
                share: total <= 0 ? 0 : v / total,
                color: blockColor(c.color),
              ),
              figure: fmtMoneyWhole(v),
              figureColor: over ? look.out : null,
              onTap: () => openLookHistory(
                context,
                HistorySubject.category(c.id, c.label),
                _month,
                yearly: yearly,
              ),
            );
          },
        ),
      ],
    );
  }

  Widget? _topNames(FinanceProvider finance) {
    final names = _names.of((finance.revision, _month), () {
      return topMerchants(
        finance.countedTransactions,
        month: _month,
        limit: 1 << 20,
        alias: finance.merchantAlias,
        spendOf: finance.netSpendOf,
      );
    });
    // Said rather than left out: an empty start of a month reads as a fault.
    if (names.isEmpty && finance.expenseInMonth(_month) <= 0) return null;
    return _part(
      MonthPart.topNames,
      sub: names.isEmpty
          ? 'No names yet'
          : '${names.length} ${names.length == 1 ? 'name' : 'names'}, '
                '${names.first.label} ${fmtMoneyWhole(names.first.total)}',
      children: () => [
        LookSection(
          children: [
            if (names.isEmpty)
              LookNote(
                'No identifiable merchants in ${fmtMonth(_month)} yet. '
                'Payments to phone numbers, VPAs without a name and bank '
                'references are left out; add a note to a payment to name it.',
              ),
            LookShowAll(
              key: ValueKey(('names', _month)),
              noun: 'names',
              count: names.length,
              line: (i) => LookMoneyLine(
                title: names[i].label,
                sub:
                    '${names[i].count} '
                    '${names[i].count == 1 ? 'payment' : 'payments'}',
                figure: fmtMoneyWhole(names[i].total),
                onTap: () => openLookHistory(
                  context,
                  HistorySubject.merchant(names[i].key, names[i].label),
                  _month,
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }

  /// A part that is one line opening a page; null for the others, and for
  /// one with nothing behind it.
  Widget? _line(
    MonthPart part,
    FinanceProvider finance,
    SettingsProvider settings,
    DateTime now,
  ) {
    LookLine line(String title, String sub, VoidCallback onTap) =>
        LookLine(title: title, sub: sub, opens: true, onTap: onTap);
    void split(LookSplit kind) => openLookSplit(context, kind, _month);
    switch (part) {
      case MonthPart.byTag:
        final tags = finance.expenseByTagInMonth(_month);
        if (tags.isEmpty) return null;
        return line(
          part.label,
          '${tags.first.tag} ${fmtMoneyWhole(tags.first.spent)}'
          '${tags.length > 1 ? ', ${tags.length - 1} more' : ''}',
          () => split(LookSplit.tags),
        );
      case MonthPart.byGroup:
        final groups = finance.groupSpendInMonth(_month);
        final total = groups.fold(0.0, (s, g) => s + g.$2);
        if (finance.groups.isEmpty || total <= 0) return null;
        final top = groups.reduce((a, b) => b.$2 > a.$2 ? b : a);
        return line(
          part.label,
          '${top.$1?.label ?? 'Other'} ${(top.$2 / total * 100).round()}%',
          () => split(LookSplit.groups),
        );
      case MonthPart.moved:
        if (finance.transfersByCategoryInMonth(_month).isEmpty) return null;
        return line(
          part.label,
          '${fmtMoneyWhole(finance.transferOutInMonth(_month))} out, '
          '${fmtMoneyWhole(finance.transferInInMonth(_month))} in',
          () => split(LookSplit.moved),
        );
      case MonthPart.recap:
        // The month shown once it has ended, else the newest that has.
        final months = recapMonths(finance.monthsWithData, recapClock());
        final month = months.contains(_month) ? _month : months.firstOrNull;
        if (month == null) return null;
        return line(
          '${monthFormat.format(month)} recap',
          '${fmtMoneyWhole(finance.expenseInMonth(month))} spent',
          () => openLookRecap(context, month),
        );
      default:
        return null;
    }
  }
}
