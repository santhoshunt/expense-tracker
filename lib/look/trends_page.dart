part of 'month_page.dart';

// Trends: the month against others. Every figure is the Classic cards' own.

/// "24th".
String ordinalDay(int day) =>
    '$day${day ~/ 10 == 1 ? 'th' : switch (day % 10) {
            1 => 'st',
            2 => 'nd',
            3 => 'rd',
            _ => 'th',
          }}';

/// "+₹869" or "−₹869".
String signedMoney(double v) => '${v < 0 ? '−' : '+'}${fmtMoneyWhole(v.abs())}';

/// A change in words, red for more spent and green for less.
class LookChange extends StatelessWidget {
  final String text;
  final double change;

  const LookChange(this.text, this.change, {super.key});

  @override
  Widget build(BuildContext context) {
    final look = LookColors.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 16,
          fontWeight: FontWeight.w600,
          color: negligibleDelta(change)
              ? look.ink
              : change > 0
              ? look.out
              : look.income,
        ),
      ),
    );
  }
}

extension _Trends on _LookMonthPageState {
  /// The last six months to the shown one, those on record.
  List<DateTime> _sixMonths(FinanceProvider finance) => historyMonths(finance, [
    for (var i = 5; i >= 0; i--) DateTime(_month.year, _month.month - i),
  ]);

  List<Widget> _trendsBody(
    FinanceProvider finance,
    SettingsProvider settings,
    DateTime now,
    double height,
  ) {
    final c = _compared(finance, now);
    final prev = c.vsPrevious;
    final before = monthFormat.format(c.previousMonth);
    final by = c.partial ? ' by the ${ordinalDay(c.throughDay)}' : '';
    final words = paceWords(c);
    // A change to lead with, or what was spent and why there is none.
    final changed = words.marked && !prev.negligible;
    final hasUsual = c.usualMonths >= kMinUsualMonths;

    final months = _sixMonths(finance);
    final byMonth = [
      for (final m in months)
        {for (final e in finance.expenseByCategory(m)) e.key.id: e.value},
    ];
    final spent = [
      for (final e in c.categories)
        if (e.actual > 0) e,
    ]..sort((a, b) => b.actual.compareTo(a.actual));
    final rest = spent.skip(kTrendBlocks).toList();
    final parts = [
      for (final part in settings.monthParts(MonthPartPage.trends))
        ?switch (part) {
          MonthPart.soFar => _soFar(c, words),
          MonthPart.usual => _usual(c),
          MonthPart.categories => _categories(c, settings),
          MonthPart.sixMonths => _monthColumns(
            finance,
            settings,
            now,
            months,
            title: _month == DateTime(now.year, now.month)
                ? part.label
                : '6 months till ${fmtMonth(_month)}',
          ),
          _ => null,
        },
    ];
    return [
      LookFigure(
        art: LookArt.system,
        figure: changed ? signedMoney(prev.delta) : fmtMoneyWhole(prev.actual),
        sub: changed ? 'against $before$by' : 'spent$by',
      ),
      if (!changed && words.note != null)
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: kLookSide),
          child: LookNote(words.note!),
        ),
      const SizedBox(height: 14),
      // In space the month as a comet against another one, over the map.
      if (LookColors.of(context).isSpace && spent.isNotEmpty) ...[
        LookDayByDay(
          key: ValueKey(('day by day', _month)),
          month: _month,
          withFigure: false,
        ),
        const SizedBox(height: 18),
      ],
      if (spent.isEmpty)
        const Padding(
          padding: EdgeInsets.symmetric(horizontal: kLookSide),
          child: LookNote('Nothing spent yet, so there is no map to draw.'),
        )
      else
        RepaintBoundary(
          child: TrendMap(
            // The first screen, less the figure above and the line below.
            height: (height - 250).clamp(380, 520),
            running: c.partial,
            against:
                'usual${c.partial ? ' by the ${ordinalDay(c.throughDay)}' : ''}',
            onTap: (category) => openLookHistory(
              context,
              HistorySubject.category(category.id, category.label),
              _month,
            ),
            blocks: [
              for (final e in spent.take(kTrendBlocks))
                (
                  category: e.category,
                  amount: e.actual,
                  // The last point is the block's own figure.
                  months: [
                    for (final m in byMonth.take(byMonth.length - 1))
                      m[e.category.id] ?? 0,
                    e.actual,
                  ],
                  change: hasUsual ? e.delta : null,
                ),
            ],
          ),
        ),
      LookSection(
        children: [
          if (rest.isNotEmpty)
            LookMoneyLine(
              title:
                  '${rest.length} smaller '
                  '${rest.length == 1 ? 'category' : 'categories'}',
              figure: fmtMoneyWhole(rest.fold(0.0, (s, e) => s + e.actual)),
              onTap: () => openLookSplit(
                context,
                LookSplit.few,
                _month,
                only: {for (final e in rest) e.category.id},
                tillToday: true,
              ),
            ),
          LookLine(
            title: 'Day by day against $before',
            opens: true,
            onTap: () => openLookCompare(context, _month),
          ),
          // Here and nowhere else: the parts it leaves empty are left out.
          if (spent.isNotEmpty || !hasUsual)
            LookNote(
              [
                if (spent.isNotEmpty && months.length > 1)
                  'Each line runs from ${monthFormat.format(months.first)} to '
                      '${monthFormat.format(_month)}, from ₹0 to that '
                      "category's highest month.",
                hasUsual
                    ? 'The small figure is against your usual$by.'
                    : usualShortfallNote(c.usualMonths),
              ].join(' '),
            ),
        ],
      ),
      ...parts,
      _howItCounts(
        'Spending from the 1st till today, against the same days of other '
        'months, so a half-finished month is not measured against a whole '
        'one. Your usual is the middle of up to $kUsualWindowMonths complete '
        'months before this one, so one unusual month does not move it. A '
        'month with under a quarter of the middle spend counts as missing '
        'records, and only the months after it are used.',
      ),
      _whatShows(settings, MonthPartPage.trends),
    ];
  }

  Widget _soFar(
    MonthComparison c,
    ({String window, String? note, bool marked, String? full}) words,
  ) {
    final prev = c.vsPrevious;
    final compared = prev.state != CompareState.notEnoughHistory;
    final top = compared && prev.reference > prev.actual
        ? prev.reference
        : prev.actual;
    final look = LookColors.of(context);
    Widget month(DateTime m, double v, Color color) => LookMoneyLine(
      title: monthFormat.format(m),
      figure: fmtMoneyWhole(v),
      bar: LookBar(share: top <= 0 ? 0 : v / top, color: color),
    );
    return LookSection(
      title: c.partial
          ? MonthPart.soFar.label
          : '${monthFormat.format(c.month)} and the month before',
      children: [
        LookNote(words.window),
        month(c.month, prev.actual, kLookViolet),
        if (compared) month(c.previousMonth, prev.reference, look.line),
        if (words.note case final note?)
          words.marked ? LookChange(note, prev.delta) : LookNote(note),
        if (words.full case final full?) LookNote(full),
      ],
    );
  }

  Widget? _usual(MonthComparison c) {
    final u = c.vsUsual;
    if (u.state == CompareState.notEnoughHistory) return null;
    final words = usualWords(c);
    final top = u.actual > u.reference ? u.actual : u.reference;
    return LookSection(
      title: MonthPart.usual.label,
      children: [
        LookNote(usualSource(c.usualMonths)),
        if (!u.empty) ...[
          LookMoneyLine(
            title: monthFormat.format(c.month),
            figure: fmtMoneyWhole(u.actual),
            bar: LookBar(
              share: top <= 0 ? 0 : u.actual / top,
              color: kLookViolet,
            ),
          ),
          if (u.reference > 0)
            LookMoneyLine(
              title: c.partial ? 'Usual by this day' : 'Usual month',
              figure: fmtMoneyWhole(u.reference),
              bar: LookBar(
                share: u.reference / top,
                color: LookColors.of(context).line,
              ),
            ),
        ],
        if (u.state == CompareState.ok && !u.empty)
          LookChange(deltaPhrase(u), u.delta)
        else
          LookNote(words.line),
        if (words.full case final full?) LookNote(full),
        LookLine(
          title: 'Day by day against a usual month',
          opens: true,
          onTap: () =>
              openLookCompare(context, _month, against: LookAgainst.usual),
        ),
      ],
    );
  }

  Widget? _categories(MonthComparison c, SettingsProvider settings) {
    if (c.usualMonths < kMinUsualMonths) return null;
    if (c.categories.isEmpty) {
      return LookSection(
        title: MonthPart.categories.label,
        children: const [LookNote('No category spending to compare yet.')],
      );
    }
    final sort = settings.categorySort;
    final rows = sortCategoryCompares(c.categories, sort);
    return LookSection(
      title: MonthPart.categories.label,
      children: [
        LookChoices([
          for (final s in CategorySort.values)
            LookChip(
              s.label,
              on: s == sort,
              onTap: () => settings.setCategorySort(s),
            ),
        ]),
        LookNote(sort.subtitle),
        LookShowAll(
          key: ValueKey(('compared', _month)),
          noun: 'categories',
          count: rows.length,
          line: (i) => _compareLine(rows[i], usualLine(rows[i])),
        ),
      ],
    );
  }

  /// A category against its usual month, or last year with [yearly]: the
  /// change at the end, what was spent in the words.
  Widget _compareLine(CategoryCompare c, String words, {bool yearly = false}) {
    final look = LookColors.of(context);
    final change = signedChange(c);
    return LookMoneyLine(
      leading: CategoryMark(c.category),
      title: c.category.label,
      sub: c.actual > 0 ? '${fmtMoneyWhole(c.actual)}. $words' : words,
      figure: change ?? '',
      figureColor: c.delta > 0 ? look.out : look.income,
      onTap: () => openLookHistory(
        context,
        HistorySubject.category(c.category.id, c.category.label),
        _month,
        yearly: yearly,
      ),
    );
  }

  /// Money out of each month, and in unless it is hidden. A tap on one says
  /// its figures under them.
  Widget _monthColumns(
    FinanceProvider finance,
    SettingsProvider settings,
    DateTime now,
    List<DateTime> months, {
    required String title,
  }) {
    final hide = settings.hideIncome;
    final average = averageOfFinishedMonths(
      finance,
      months,
      thisMonth: DateTime(now.year, now.month),
    );
    final picked = _picked;
    double out(DateTime m) => finance.expenseInMonth(m);
    double came(DateTime m) => finance.incomeInMonth(m);
    final none = months.every((m) => out(m) <= 0 && (hide || came(m) <= 0));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        LookSection(
          title: title,
          trailing: average == null
              ? ''
              : '${fmtMoneyCompact(average)} a month',
          children: [if (none) const LookNote('No payments in these months')],
        ),
        if (!none) ...[
          LookColumns([
            for (final m in months)
              LookColumn(
                label: shortMonthFormat.format(m),
                figure: fmtMoneyCompact(out(m)),
                value: out(m),
                income: hide ? null : came(m),
                on: picked == null ? null : m == picked,
                spoken: [
                  fmtMonth(m),
                  if (!hide) 'came in ${fmtMoneyWhole(came(m))}',
                  'spent ${fmtMoneyWhole(out(m))}',
                ].join(', '),
                onTap: () => _pick(m == picked ? null : m),
              ),
          ]),
          LookSection(
            children: [
              if (picked == null)
                LookNote(
                  hide
                      ? 'Spending by month. Tap one for its figures.'
                      : 'Violet went out, mint came in. Tap a month for its '
                            'figures.',
                )
              else ...[
                LookMoneyLine(
                  title: 'Spent in ${fmtMonth(picked)}',
                  figure: fmtMoneyWhole(out(picked)),
                ),
                LookMoneyLine(
                  title: 'Came in',
                  figure: hide ? kMaskedAmount : fmtMoneyWhole(came(picked)),
                ),
                LookMoneyLine(
                  title: 'Left over',
                  figure: hide
                      ? kMaskedAmount
                      : '${came(picked) < out(picked) ? '−' : ''}'
                            '${fmtMoneyWhole((came(picked) - out(picked)).abs())}',
                ),
                LookLine(
                  title: 'Open ${fmtMonth(picked)}',
                  opens: true,
                  onTap: () => _openPicked(picked),
                ),
              ],
            ],
          ),
        ],
      ],
    );
  }
}

/// The most categories with a block of their own on the Trends map, as on the
/// month's.
const int kTrendBlocks = 9;
