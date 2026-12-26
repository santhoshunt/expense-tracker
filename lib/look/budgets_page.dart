part of '../screens/cockpit_tabs.dart';

// The new look's Budgets, and one budget: the monthly one, one of your own or
// a trip. What counts and every total are Classic's.

const Color _allColor = Color(0xFFA7A5FF);

/// A budget's colour on its bar: its category's when it counts only some.
Color _budgetBlock(SpendBudget b) => b.range != null
    ? const Color(0xFF7FC0FA)
    : b.mode == BudgetMode.include && b.categoryIds.isNotEmpty
    ? blockColor(
        categoryById(b.categoryIds.first, fallbackType: TxType.expense).color,
      )
    : _allColor;

/// The payments counting toward [b] in [month], over a trip's own days, in
/// one category when given.
TxFilterRequest budgetRequest(
  SpendBudget b,
  DateTime month, {
  String? categoryId,
}) => switch (b.range) {
  null => TxFilterRequest(budgetId: b.id, categoryId: categoryId, month: month),
  final range => TxFilterRequest(
    budgetId: b.id,
    categoryId: categoryId,
    range: range,
    rangeCounted: true,
    // "12 till 18 Dec", as the trip shows it.
    rangeLabel: fmtDayRange(range, DateTime.now()),
  ),
};

/// Opens Budgets.
void openLookBudgets(BuildContext context) =>
    openLookPage(context, 'budgets', (_) => const LookBudgetsPage());

/// Opens the budget [id], or the monthly one, on [month] or this month.
void openLookBudget(BuildContext context, {String? id, DateTime? month}) =>
    openLookPage(
      context,
      'budget $id $month',
      (_) => LookBudgetPage(id: id, month: month),
    );

/// What [b] counts, by name while there are one or two categories.
String _whatCounts(SpendBudget b) {
  final n = b.categoryIds.length;
  if (b.tag != null || n == 0 || n > 2) {
    return _CustomBudgetsSection._facts(b).$1;
  }
  final names = [
    for (final id in b.categoryIds)
      categoryById(id, fallbackType: TxType.expense).label,
  ].join(' and ');
  return '${b.mode == BudgetMode.include ? 'Only' : 'All except'} $names';
}

class LookBudgetsPage extends StatelessWidget {
  const LookBudgetsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final finance = context.watch<FinanceProvider>();
    final cap = context.select<SettingsProvider, double>(
      (s) => s.monthlyBudget,
    );
    final look = LookColors.of(context);
    final now = finance.figuresNow;
    final month = DateTime(now.year, now.month);
    final spent = finance.budgetSpentInMonth(month);
    final left = cap - spent;
    final toGo = daysInMonth(now.year, now.month) - now.day;

    Widget row({
      required String name,
      required String what,
      required double spent,
      required double limit,
      required Color color,
      required VoidCallback onTap,
      Key? key,
    }) {
      final over = spent > limit;
      return LookMoneyLine(
        key: key,
        title: name,
        sub: [
          '${fmtMoneyWhole(spent)} of ${fmtMoneyWhole(limit)}',
          if (what.isNotEmpty) what,
        ].join('. '),
        bar: LookBar(
          share: limit <= 0 ? 0 : spent / limit,
          color: over ? look.out : color,
          rest: true,
        ),
        figure: limit <= 0 ? '' : '${(spent / limit * 100).round()}%',
        figureColor: over ? look.out : null,
        onTap: onTap,
      );
    }

    final trips = [
      for (final b in finance.budgets)
        if (b.range != null) b,
    ]..sort((a, b) => a.stageOn(now)!.index.compareTo(b.stageOn(now)!.index));
    final running = trips.where((b) => b.stageOn(now) == TripStage.running);
    final others = trips.where((b) => b.stageOn(now) != TripStage.running);

    return LookPage(
      title: 'Budgets',
      actions: [
        LookButton(
          'Add',
          spoken: 'Add a budget',
          onTap: () => showBudgetDialog(context),
        ),
      ],
      body: ListView(
        padding: const EdgeInsets.only(bottom: 24),
        children: [
          LookFigure(
            art: LookArt.star(cap > 0 ? left : 0),
            figure: fmtMoneyWhole(cap > 0 ? left.abs() : spent),
            bad: cap > 0 && left < 0,
            sub: cap <= 0
                ? 'spent this month. No monthly budget yet.'
                : left < 0
                ? 'over the ${fmtMoneyWhole(cap)} budget'
                : 'left of ${fmtMoneyWhole(cap)}',
          ),
          LookSection(
            title: monthFormat.format(month),
            trailing: toGo == 0
                ? 'last day'
                : '$toGo ${toGo == 1 ? 'day' : 'days'} to go',
            children: [
              if (cap > 0)
                row(
                  key: const ValueKey('budget-monthly'),
                  name: 'Everything',
                  what: '',
                  spent: spent,
                  limit: cap,
                  color: _allColor,
                  onTap: () => openLookBudget(context),
                )
              else
                LookLine(
                  title: 'Set a monthly budget',
                  sub: 'One limit for everything you spend in a month',
                  opens: true,
                  onTap: () => openLookBudget(context),
                ),
              for (final b in finance.budgets)
                if (b.range == null)
                  row(
                    key: ValueKey('budget-${b.id}'),
                    name: b.name,
                    what: _whatCounts(b),
                    spent: finance.budgetSpentFor(b, month),
                    limit: b.limit,
                    color: _budgetBlock(b),
                    onTap: () => openLookBudget(context, id: b.id),
                  ),
            ],
          ),
          if (trips.isNotEmpty)
            LookSection(
              title: trips.length == 1 ? 'Trip' : 'Trips',
              children: [
                for (final b in [...running, ...others])
                  row(
                    key: ValueKey('budget-${b.id}'),
                    name: b.name,
                    what: _tripWhen(b, now),
                    spent: finance.budgetSpentFor(b, month),
                    limit: b.limit,
                    color: _budgetBlock(b),
                    onTap: () => openLookBudget(context, id: b.id),
                  ),
              ],
            ),
          LookSection(
            children: [
              LookLine(
                title: 'Budget alerts',
                sub: 'When you are told about a limit',
                opens: true,
                onTap: () => goNotificationSettings(context),
              ),
              if (cap > 0 || finance.budgets.isNotEmpty)
                if (!LookColors.of(context).isSpace)
                  const LookNote('Striped is what you still have.'),
            ],
          ),
        ],
      ),
    );
  }
}

/// Where a trip stands: "till 31 Dec", "Starts in 3 days", "Ended 12 Nov".
String _tripWhen(SpendBudget b, DateTime now) {
  final r = b.range!;
  String day(DateTime d) => fmtDayRange(DateTimeRange(start: d, end: d), now);
  return switch (b.stageOn(now)!) {
    TripStage.upcoming =>
      '${fmtDayRange(r, now)}. Starts '
          '${fmtInDays(calendarDaysBetween(now, r.start))}',
    TripStage.running => 'Till ${day(r.end)}',
    TripStage.ended || TripStage.gone => 'Ended ${day(r.end)}',
  };
}

/// One budget: its limit, this month against it, what it went on and the
/// months before. [id] null is the monthly budget. On an earlier [month] it
/// is that month alone.
class LookBudgetPage extends StatefulWidget {
  final String? id;
  final DateTime? month;

  const LookBudgetPage({super.key, this.id, this.month});

  @override
  State<LookBudgetPage> createState() => _LookBudgetPageState();
}

class _LookBudgetPageState extends State<LookBudgetPage> {
  /// How many earlier months are listed.
  int _months = 6;

  /// This month against the cap, with the bills due: once per ledger, cap
  /// and hidden list.
  Object? _safeKey;
  SafeToSpend? _safe;

  SafeToSpend? _safeToSpend(FinanceProvider finance, double cap) {
    final settings = context.read<SettingsProvider>();
    final now = finance.figuresNow;
    final key = (
      finance.revision,
      cap,
      hiddenListKey(settings.hiddenUpcoming),
      DateTime(now.year, now.month, now.day),
    );
    if (_safeKey == key) return _safe;
    _safeKey = key;
    return _safe = computeSafeToSpend(
      finance,
      cap: cap,
      patterns: regularPayments(finance, now),
      hidden: settings.hiddenUpcoming,
      now: now,
    );
  }

  /// Sets the limit in one tap, or to what was typed; 0 turns the monthly
  /// budget off.
  void _setLimit(double value, double before) {
    final finance = context.read<FinanceProvider>();
    final settings = context.read<SettingsProvider>();
    Future<void> write(double v) async {
      final id = widget.id;
      if (id == null) return settings.setMonthlyBudget(v);
      final b = finance.budgets.where((b) => b.id == id).firstOrNull;
      if (b != null) await finance.updateBudget(b.copyWith(limit: v));
    }

    if (value == before) return;
    holdTaps(Navigator.of(context));
    write(value);
    showUndoSnackBar(
      context,
      value <= 0
          ? 'Monthly budget turned off'
          : 'Budget set to ${fmtMoneyTidy(value)}',
      () => write(before),
      icon: Icons.task_alt,
      tone: AppToastTone.success,
    );
  }

  Future<void> _type(double before) async {
    final monthly = widget.id == null;
    final text = await showOneFieldDialog(
      context,
      title: monthly ? 'Monthly budget' : 'Limit a month',
      label: 'Amount',
      prefix: '₹ ',
      initial: before <= 0 ? '' : fmtFieldNumber(before),
      helperOf: (_) => monthly ? 'Leave blank to turn it off' : null,
      problem: (t) {
        if (t.trim().isEmpty) return monthly ? null : 'Enter a limit above ₹0';
        final v = parseAmount(t);
        return v == null || v < 0 || (!monthly && v == 0)
            ? 'Enter a number, e.g. 45000'
            : null;
      },
      tip: const InfoTip(
        title: 'Budget',
        message:
            'Counts confirmed spending only. Pending imports, transfers and '
            'card bill payments are left out, and a split bill counts only '
            'your share.',
      ),
    );
    if (text == null || !mounted) return;
    _setLimit(text.trim().isEmpty ? 0 : parseAmount(text) ?? before, before);
  }

  @override
  Widget build(BuildContext context) {
    final finance = context.watch<FinanceProvider>();
    final cap = context.select<SettingsProvider, double>(
      (s) => s.monthlyBudget,
    );
    context.select<SettingsProvider, String>(
      (s) => hiddenListKey(s.hiddenUpcoming),
    );
    final look = LookColors.of(context);
    final id = widget.id;
    final b = finance.budgets.where((b) => b.id == id).firstOrNull;
    if (id != null && b == null) return const LookGone();
    final now = finance.figuresNow;
    final current = DateTime(now.year, now.month);
    final month = widget.month ?? current;
    final range = b?.range;
    // A trip is one total for its days, whatever month opened it.
    final past = range == null && month != current;
    final limit = b?.limit ?? cap;
    double spentIn(DateTime m) => b == null
        ? finance.budgetSpentInMonth(m)
        : finance.budgetSpentFor(b, m);
    final spent = spentIn(month);
    final over = limit > 0 && spent > limit;
    final color = over
        ? look.out
        : b == null
        ? _allColor
        : _budgetBlock(b);
    final split = b == null
        ? finance.expenseByCategory(month)
        : finance.budgetBreakdownFor(b, month);
    final safe = b == null && !past && cap > 0
        ? _safeToSpend(finance, cap)
        : null;
    void view(TxFilterRequest request) => openLookPayments(context, request);
    // Neither figure of the monthly budget counts these yet.
    final waiting = b == null && cap > 0
        ? pendingSpendCountIn(finance, month)
        : 0;
    final waits = waiting == 0
        ? null
        : LookMoneyLine(
            title: 'Waiting for review',
            sub: '$waiting ${waiting == 1 ? 'payment' : 'payments'}',
            figure: fmtMoneyWhole(pendingSpendIn(finance, month)),
            onTap: () => goReview(context),
          );

    final first = finance.firstTransactionDate;
    final earlier =
        [
          for (var i = 1; i <= _months; i++)
            DateTime(current.year, current.month - i),
        ].where(
          (m) =>
              first != null && !m.isBefore(DateTime(first.year, first.month)),
        );

    // Round figures either side of a limit that holds; without one, a little
    // above what the month has cost so far.
    final step = limit <= 5000
        ? 500.0
        : limit <= 20000
        ? 1000.0
        : limit <= 100000
        ? 5000.0
        : 10000.0;
    final chips = limit > 0 && !over
        ? {
            for (final v in [
              ((limit / step).ceil() - 1) * step,
              ((limit / step).floor() + 1) * step,
              ((limit / step).floor() + 2) * step,
            ])
              if (v > 0 && v >= spent) v,
          }
        : {
            for (final k in const [1.0, 1.15, 1.3])
              if (spent > 0) (spent * k / 500).ceil() * 500.0,
          };

    final name = b?.name ?? 'Monthly';
    // The planet of the first category it counts; for all but some, the star.
    final art =
        b == null || b.mode != BudgetMode.include || b.categoryIds.isEmpty
        ? LookArt.star(limit > 0 ? limit - spent : 0)
        : LookArt.planet(b.categoryIds.first, _budgetBlock(b));
    return LookPage(
      title: past
          ? '$name, ${fmtMonth(month)}'
          : range != null || name.toLowerCase().contains('budget')
          ? name
          : '$name budget',
      actions: [
        if (b != null && !past)
          LookButton(
            'Edit',
            spoken: 'Edit $name',
            onTap: () =>
                showBudgetDialog(context, existing: b, allowDelete: true),
          ),
      ],
      body: ListView(
        padding: const EdgeInsets.only(bottom: 24),
        children: [
          if (past)
            LookFigure(
              art: art,
              figure: fmtMoneyWhole(spent),
              bad: over,
              sub: limit <= 0
                  ? 'spent in ${fmtMonth(month)}'
                  : over
                  ? 'spent, ${fmtMoneyWhole(spent - limit)} over the '
                        '${fmtMoneyWhole(limit)} limit'
                  : 'spent of ${fmtMoneyWhole(limit)}',
            )
          else
            LookFigure(
              art: art,
              figure: limit > 0 ? fmtMoneyTidy(limit) : 'None',
              sub: limit <= 0
                  ? 'Tap an amount to set one'
                  : range == null
                  ? 'a month'
                  : 'for ${fmtDayRange(range, now)}, everything tagged '
                        '${b!.tag}',
            ),
          if (past && waits != null) LookSection(children: [waits]),
          if (!past)
            LookSection(
              title: range == null ? 'This month' : _tripWhen(b!, now),
              children: [
                LookMoneyLine(
                  title: limit <= 0
                      ? '${fmtMoneyWhole(spent)} spent'
                      : over
                      ? '${fmtMoneyWhole(spent - limit)} over'
                      : '${fmtMoneyWhole(limit - spent)} left',
                  sub: limit <= 0
                      ? ''
                      : '${fmtMoneyWhole(spent)} of ${fmtMoneyWhole(limit)}',
                  figure: limit <= 0 ? '' : '${(spent / limit * 100).round()}%',
                  figureColor: over ? look.out : null,
                  bar: limit <= 0
                      ? null
                      : LookBar(share: spent / limit, color: color, rest: true),
                ),
                ?waits,
                if (safe != null && safe.billsDue > 0)
                  LookMoneyLine(
                    title: 'Bills due',
                    sub:
                        '${safe.bills.length} '
                        '${safe.bills.length == 1 ? 'bill' : 'bills'} this '
                        'month',
                    figure: fmtMoneyWhole(safe.billsDue),
                    onTap: () => goBills(context),
                  ),
                if (safe == null ? null : afterBills(safe) case final words?)
                  LookLine(
                    title: words,
                    sub: 'See the bills',
                    opens: true,
                    onTap: () => goBills(context),
                  ),
              ],
            ),
          if (!past && range == null)
            LookSection(
              title: 'Set to',
              children: [
                LookChoices(
                  [
                    for (final v in chips)
                      LookChip(
                        fmtMoneyWhole(v),
                        on: v == limit,
                        spoken: 'Set the budget to ${fmtMoneyWhole(v)} a month',
                        onTap: () => _setLimit(v, limit),
                      ),
                    if (chips.isEmpty)
                      LookChip('Type it', onTap: () => _type(limit)),
                  ],
                  end: chips.isEmpty
                      ? null
                      : LookChip('Type it', onTap: () => _type(limit)),
                ),
              ],
            ),
          LookSection(
            title: 'Where it went',
            children: [
              for (final e in split)
                LookMoneyLine(
                  leading: CategoryMark(e.key),
                  title: e.key.label,
                  bar: LookBar(
                    share: spent <= 0 ? 0 : e.value / spent,
                    color: blockColor(e.key.color),
                  ),
                  figure: fmtMoneyWhole(e.value),
                  // A tag budget counts only its tagged payments, so a whole
                  // category would not add up to this figure.
                  onTap: () => view(
                    b?.tag != null
                        ? budgetRequest(b!, month, categoryId: e.key.id)
                        : TxFilterRequest(
                            type: TxType.expense,
                            categoryId: e.key.id,
                            month: month,
                          ),
                  ),
                ),
              if (split.isEmpty)
                const LookNote('Nothing counted here yet.')
              else
                LookLine(
                  title: 'Payments',
                  sub: 'Everything counted here',
                  opens: true,
                  onTap: () => view(
                    b == null
                        ? TxFilterRequest(type: TxType.expense, month: month)
                        : budgetRequest(b, month),
                  ),
                ),
            ],
          ),
          if (range != null) _byDay(finance, b!, range),
          if (!past && range == null && earlier.isNotEmpty)
            LookSection(
              title: 'Past months',
              children: [
                for (final m in earlier)
                  LookMoneyLine(
                    key: ValueKey('past-${monthKey(m)}'),
                    title: fmtMonth(m),
                    bar: LookBar(
                      share: limit <= 0 ? 0 : spentIn(m) / limit,
                      color: limit > 0 && spentIn(m) > limit
                          ? look.out
                          : b == null
                          ? _allColor
                          : _budgetBlock(b),
                    ),
                    figure: fmtMoneyWhole(spentIn(m)),
                    figureColor: limit > 0 && spentIn(m) > limit
                        ? look.out
                        : null,
                    onTap: () => openLookBudget(context, id: id, month: m),
                  ),
                if (earlier.length == _months)
                  LookLine(
                    title: 'Earlier months',
                    onTap: () => setState(() => _months += 6),
                  ),
              ],
            ),
          LookSection(
            title: 'What counts',
            children: [
              LookNote(
                b == null
                    ? 'All confirmed spending. Payments waiting for review, '
                          'transfers and card bill payments are left out, and '
                          'a split bill counts only your share.'
                    : range != null
                    ? 'Every payment tagged ${b.tag} on these days, in any '
                          'category.'
                    : '${_whatCounts(b)}. Payments '
                          'waiting for review never count.',
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// A trip's days that cost something.
  Widget _byDay(FinanceProvider finance, SpendBudget b, DateTimeRange range) {
    final byDay = finance.budgetSpendByDay(b);
    final most = byDay.fold(0.0, (m, v) => v > m ? v : m);
    if (most <= 0) return const SizedBox.shrink();
    return LookSection(
      title: 'Day by day',
      children: [
        for (final (i, v) in byDay.indexed)
          if (v > 0)
            LookMoneyLine(
              title: fmtDayHeading(
                DateTime(
                  range.start.year,
                  range.start.month,
                  range.start.day + i,
                ),
                now: finance.figuresNow,
              ),
              bar: LookBar(share: v / most, color: _budgetBlock(b)),
              figure: fmtMoneyWhole(v),
            ),
      ],
    );
  }
}
