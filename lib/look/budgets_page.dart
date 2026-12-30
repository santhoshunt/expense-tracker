part of '../screens/cockpit_tabs.dart';

// The new look's Budgets, and one budget: the monthly one, one of your own or
// a trip. What counts and every total are Classic's.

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

/// Opens Budgets, on [month] or this month.
void openLookBudgets(BuildContext context, {DateTime? month}) =>
    openLookPage(context, 'budgets', (_) => LookBudgetsPage(month: month));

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

/// From this share of its limit on, a budget is said to be nearly used up:
/// the second of the two alerts before it is over.
const double kBudgetNearly = 0.9;

/// The budgets of a month: the trips running now, then the monthly ones and
/// the other trips, the one nearest its limit first.
typedef MonthBudgets = ({List<SpendBudget> trips, List<SpendBudget> others});

/// The budgets to show for [month], as Classic's Overview picks them: a trip
/// under this month from the day it is planned till a week after it ended,
/// under another one while its days touch it.
MonthBudgets monthBudgets(
  FinanceProvider finance,
  DateTime month,
  DateTime now,
) {
  final thisMonth = month.year == now.year && month.month == now.month;
  final shown = [
    for (final b in finance.budgets)
      if (b.range == null ||
          (b.stageOn(now) != TripStage.gone &&
              (thisMonth || b.touchesMonth(month))))
        b,
  ];
  double used(SpendBudget b) =>
      b.limit <= 0 ? 0 : finance.budgetSpentFor(b, month) / b.limit;
  bool running(SpendBudget b) => b.stageOn(now) == TripStage.running;
  final shares = {for (final b in shown) b: used(b)};
  return (
    trips: [
      for (final b in shown)
        if (running(b)) b,
    ],
    others: [
      for (final b in shown)
        if (!running(b)) b,
    ]..sort((a, b) => shares[b]!.compareTo(shares[a]!)),
  );
}

/// "2 over, 1 nearly used up" of [month]'s budgets; empty when none is. A
/// trip that is over or has not begun has nothing to watch.
String budgetsWatched(FinanceProvider finance, DateTime month, DateTime now) {
  final all = monthBudgets(finance, month, now);
  return _watched([
    for (final b in [
      ...all.trips,
      for (final b in all.others)
        if (b.range == null) b,
    ])
      (finance.budgetSpentFor(b, month), b.limit),
  ]);
}

/// The same of any budgets, each as what is spent and its limit.
String _watched(List<(double, double)> budgets) {
  var over = 0, nearly = 0;
  for (final (spent, limit) in budgets) {
    if (asShown(limit - spent, fmtMoneyWhole) < 0) {
      over++;
    } else if (limit > 0 && spent / limit >= kBudgetNearly) {
      nearly++;
    }
  }
  return [
    if (over > 0) '$over over',
    if (nearly > 0) '$nearly nearly used up',
  ].join(', ');
}

/// "₹568 left" or "₹854 over".
String _budgetFigure(double spent, double limit) {
  final left = asShown(limit - spent, fmtMoneyWhole);
  return '${fmtMoneyWhole(left.abs())} ${left < 0 ? 'over' : 'left'}';
}

/// "₹13,432 of ₹14,000, 96%", and what no colour alone should say.
String _budgetWords(double spent, double limit, {String what = ''}) {
  final share = limit <= 0 ? 0.0 : spent / limit;
  final left = asShown(limit - spent, fmtMoneyWhole);
  return [
    '${fmtMoneyWhole(spent)} of ${fmtMoneyWhole(limit)}, '
        '${(share * 100).round()}%',
    if (left >= 0 && share >= kBudgetNearly)
      left == 0 ? 'Used\u{00A0}up' : 'Nearly\u{00A0}used\u{00A0}up',
    if (what.isNotEmpty) what,
  ].join('. ');
}

/// A budget in a list: its name, what is used of it as words and a bar, and
/// what is left, or how far over it is.
class LookBudgetRow extends StatelessWidget {
  final String name;
  final double spent;
  final double limit;
  final Color color;

  /// What it counts, or where a trip stands.
  final String what;
  final VoidCallback onTap;

  const LookBudgetRow({
    super.key,
    required this.name,
    required this.spent,
    required this.limit,
    required this.color,
    this.what = '',
    required this.onTap,
  });

  /// [b] in [month]. [counts] adds which payments it counts; a trip always
  /// says where it stands.
  LookBudgetRow.of(
    BuildContext context,
    FinanceProvider finance,
    SpendBudget b,
    DateTime month, {
    super.key,
    bool counts = false,
  }) : name = b.name,
       spent = finance.budgetSpentFor(b, month),
       limit = b.limit,
       color = budgetBlock(b),
       what = b.range != null
           ? _tripWhen(b, finance.figuresNow)
           : counts
           ? _whatCounts(b)
           : '',
       onTap = (() => openLookBudget(
         context,
         id: b.id,
         month: b.range != null || _isThisMonth(month, finance.figuresNow)
             ? null
             : month,
       ));

  @override
  Widget build(BuildContext context) {
    final look = LookColors.of(context);
    final over = asShown(limit - spent, fmtMoneyWhole) < 0;
    return LookMoneyLine(
      title: name,
      sub: _budgetWords(spent, limit, what: what),
      bar: LookBar(
        share: limit <= 0 ? 0 : spent / limit,
        color: over ? look.out : color,
        rest: true,
      ),
      figure: _budgetFigure(spent, limit),
      figureColor: over ? look.out : null,
      onTap: onTap,
    );
  }
}

bool _isThisMonth(DateTime month, DateTime now) =>
    month.year == now.year && month.month == now.month;

/// The trip that is on now: what is left of it, how many days it still has,
/// and a column for each day it has had.
class LookTripCard extends StatelessWidget {
  final SpendBudget budget;

  const LookTripCard(this.budget, {super.key});

  @override
  Widget build(BuildContext context) {
    final look = LookColors.of(context);
    final finance = context.watch<FinanceProvider>();
    final now = finance.figuresNow, range = budget.range!;
    final spent = finance.budgetSpentFor(budget, now);
    final over = asShown(budget.limit - spent, fmtMoneyWhole) < 0;
    final toGo = calendarDaysBetween(now, range.end);
    final figure = _budgetFigure(spent, budget.limit);
    final words = _budgetWords(
      spent,
      budget.limit,
      what: toGo <= 0
          ? 'Trip, last day'
          : 'Trip, $toGo ${toGo == 1 ? 'day' : 'days'} left',
    );
    final byDay = finance.budgetSpendByDay(budget);
    Text words14(String text) =>
        Text(text, style: TextStyle(fontSize: 14, color: look.mute));
    String on(DateTime d) => dayMonthFormat.format(d);
    const strong = TextStyle(fontSize: 17, fontWeight: FontWeight.w600);
    return Padding(
      padding: const EdgeInsets.only(top: 4, bottom: 8),
      child: LookBlock(
        color: look.panel,
        label: '${budget.name}, $figure. $words',
        onTap: () => openLookBudget(context, id: budget.id),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(
                alignment: WrapAlignment.spaceBetween,
                spacing: 10,
                children: [
                  Text(budget.name, style: strong.copyWith(color: look.ink)),
                  Text(
                    figure,
                    style: strong.copyWith(
                      color: over ? look.out : look.ink,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ),
              words14(words),
              LookBar(
                share: budget.limit <= 0 ? 0 : spent / budget.limit,
                color: over ? look.out : budgetBlock(budget),
                rest: true,
              ),
              const SizedBox(height: 10),
              CustomPaint(
                size: const Size(double.infinity, 34),
                painter: _TripDays(
                  byDay,
                  gone: daysCovered(range.start, now),
                  color: budgetBlock(budget),
                  line: look.line,
                ),
              ),
              const SizedBox(height: 2),
              Wrap(
                alignment: WrapAlignment.spaceBetween,
                spacing: 10,
                children: [words14(on(range.start)), words14(on(range.end))],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A column for each day of a trip, as high as what it cost; a day to come is
/// a dot on the line.
class _TripDays extends CustomPainter {
  final List<double> byDay;

  /// How many of them have begun.
  final int gone;
  final Color color;
  final Color line;

  const _TripDays(
    this.byDay, {
    required this.gone,
    required this.color,
    required this.line,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (byDay.isEmpty) return;
    final most = byDay.fold(0.0, math.max);
    final step = size.width / byDay.length, wide = math.min(step * 0.7, 18.0);
    for (final (i, v) in byDay.indexed) {
      final x = step * (i + 0.5);
      if (v > 0) {
        final tall = math.max(4.0, v / most * size.height);
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(x - wide / 2, size.height - tall, wide, tall),
            const Radius.circular(3),
          ),
          Paint()..color = color,
        );
      } else {
        canvas.drawRect(
          i < gone
              ? Rect.fromLTWH(x - wide / 2, size.height - 2, wide, 2)
              : Rect.fromCircle(center: Offset(x, size.height - 2), radius: 1),
          Paint()..color = line,
        );
      }
    }
  }

  @override
  bool shouldRepaint(_TripDays old) =>
      old.gone != gone ||
      old.color != color ||
      old.line != line ||
      old.byDay.length != byDay.length ||
      Iterable<int>.generate(byDay.length).any((i) => old.byDay[i] != byDay[i]);
}

/// Every budget of a month against its limit, the month picked with the
/// arrows.
class LookBudgetsPage extends StatefulWidget {
  /// The month it opens on; this one when null.
  final DateTime? month;

  const LookBudgetsPage({super.key, this.month});

  @override
  State<LookBudgetsPage> createState() => _LookBudgetsPageState();
}

class _LookBudgetsPageState extends State<LookBudgetsPage> {
  /// Null is this month, whichever that is by now.
  late DateTime? _month = widget.month;

  @override
  Widget build(BuildContext context) {
    final finance = context.watch<FinanceProvider>();
    final cap = context.select<SettingsProvider, double>(
      (s) => s.monthlyBudget,
    );
    final look = LookColors.of(context);
    final now = finance.figuresNow;
    final current = DateTime(now.year, now.month);
    final month = _month ?? current;
    final running = month == current;
    final spent = finance.budgetSpentInMonth(month);
    final left = asShown(cap - spent, fmtMoneyWhole);
    final toGo = daysInMonth(now.year, now.month) - now.day;
    final first = finance.firstTransactionDate;
    void show(int by) {
      final next = DateTime(month.year, month.month + by);
      setState(() => _month = next == current ? null : next);
    }

    // Under this month every trip there is, the ended ones last; under
    // another the ones with a day in it.
    final trips = [
      for (final b in finance.budgets)
        if (b.range != null && (running || b.touchesMonth(month))) b,
    ]..sort((a, b) => a.stageOn(now)!.index.compareTo(b.stageOn(now)!.index));
    final onNow = trips.where((b) => b.stageOn(now) == TripStage.running);
    final others = trips.where((b) => b.stageOn(now) != TripStage.running);
    // The rows under the heading, and no others.
    final watched = _watched([
      if (cap > 0) (spent, cap),
      for (final b in finance.budgets)
        if (b.range == null) (finance.budgetSpentFor(b, month), b.limit),
    ]);
    final when = running ? 'this month' : 'in ${fmtMonth(month)}';

    return LookPage(
      title: 'Budgets',
      actions: [
        LookButton(
          'Add',
          spoken: 'Add a budget',
          onTap: () => showBudgetDialog(context),
        ),
      ],
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.only(left: kLookSide, right: 10),
            child: Row(
              children: [
                Expanded(
                  child: Semantics(
                    header: true,
                    child: Text(
                      month.year == now.year
                          ? monthFormat.format(month)
                          : fmtMonth(month),
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w600,
                        color: look.ink,
                      ),
                    ),
                  ),
                ),
                ...lookSteps(
                  context,
                  what: 'month',
                  onPrevious:
                      first == null ||
                          !month.isAfter(DateTime(first.year, first.month))
                      ? null
                      : () => show(-1),
                  onNext: month.isBefore(current) ? () => show(1) : null,
                ),
              ],
            ),
          ),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.only(bottom: 24),
              children: [
                LookFigure(
                  art: LookArt.star(cap > 0 ? left : 0),
                  figure: fmtMoneyWhole(cap > 0 ? left.abs() : spent),
                  bad: cap > 0 && left < 0,
                  sub: cap <= 0
                      ? 'spent $when. No monthly budget yet.'
                      : left < 0
                      ? 'over the ${fmtMoneyWhole(cap)} budget'
                      : '${running ? '' : 'was '}left of ${fmtMoneyWhole(cap)}',
                ),
                LookSection(
                  title: watched.isEmpty ? 'Each month' : watched,
                  trailing: !running
                      ? ''
                      : toGo == 0
                      ? 'last day'
                      : '$toGo ${toGo == 1 ? 'day' : 'days'} to go',
                  children: [
                    if (cap > 0)
                      LookBudgetRow(
                        key: const ValueKey('budget-monthly'),
                        name: 'Everything',
                        spent: spent,
                        limit: cap,
                        color: kAllBudgetColor,
                        onTap: () => openLookBudget(
                          context,
                          month: running ? null : month,
                        ),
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
                        LookBudgetRow.of(
                          context,
                          finance,
                          b,
                          month,
                          key: ValueKey('budget-${b.id}'),
                          counts: true,
                        ),
                  ],
                ),
                if (trips.isNotEmpty)
                  LookSection(
                    title: trips.length == 1 ? 'Trip' : 'Trips',
                    children: [
                      for (final b in onNow)
                        LookTripCard(b, key: ValueKey('budget-${b.id}')),
                      for (final b in others)
                        LookBudgetRow.of(
                          context,
                          finance,
                          b,
                          month,
                          key: ValueKey('budget-${b.id}'),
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
                      if (!look.isSpace)
                        const LookNote('Striped is what you still have.'),
                  ],
                ),
              ],
            ),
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
    final left = asShown(limit - spent, fmtMoneyWhole);
    final over = limit > 0 && left < 0;
    final color = over
        ? look.out
        : b == null
        ? kAllBudgetColor
        : budgetBlock(b);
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
        ? LookArt.star(limit > 0 ? left : 0)
        : LookArt.planet(b.categoryIds.first, budgetBlock(b));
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
          // The rest of them: only here can the monthly one lead on.
          if (b == null && finance.budgets.isNotEmpty)
            LookSection(
              children: [
                LookLine(
                  title: 'All budgets',
                  sub: switch (budgetsWatched(finance, month, now)) {
                    '' => '${finance.budgets.length} more',
                    final watched => watched,
                  },
                  opens: true,
                  onTap: () =>
                      openLookBudgets(context, month: past ? month : null),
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
                          ? kAllBudgetColor
                          : budgetBlock(b),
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
              bar: LookBar(share: v / most, color: budgetBlock(b)),
              figure: fmtMoneyWhole(v),
            ),
      ],
    );
  }
}
