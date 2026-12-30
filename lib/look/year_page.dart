part of 'month_page.dart';

// The year holding the month: its months, and itself against the one before.

extension _Year on _LookMonthPageState {
  List<Widget> _yearBody(
    FinanceProvider finance,
    SettingsProvider settings,
    DateTime now,
    int year,
    int sm,
  ) {
    final bounds = yearBounds(year, sm);
    // Everything the year's figure counted, by the day each counts in.
    TxFilterRequest rows({TxType? type, String? categoryId}) => TxFilterRequest(
      type: type,
      categoryId: categoryId,
      range: DateTimeRange(start: bounds.first, end: bounds.last),
      rangeCounted: true,
      rangeLabel: yearLabel(year, sm),
    );
    final running = year == yearStartOf(now, sm);
    final first = finance.firstTransactionDate;
    final since = first != null && first.isAfter(bounds.first)
        ? ' since ${monthFormat.format(first)}'
        : running
        ? ' so far'
        : ' in ${yearLabel(year, sm)}';
    final compared = _yearComparison.of(
      (finance.revision, year, sm, _LookMonthPageState._day(now)),
      () => buildYearComparison(
        finance,
        startYear: year,
        startMonth: sm,
        now: now,
      ),
    );
    final spend = finance.expenseByCategoryInYear(year, startMonth: sm);
    final tags = finance.expenseByTagInYear(year, startMonth: sm);
    bool shows(MonthPart part) => !settings.monthPartHidden(part);
    return [
      LookFigure(
        art: LookArt.system,
        figure: fmtMoneyWhole(finance.expenseInYear(year, startMonth: sm)),
        sub: 'spent$since',
      ),
      _boxes(
        settings,
        income: finance.incomeInYear(year, startMonth: sm),
        saved: finance.savingsOutflowInYear(year, startMonth: sm),
        onIncome: rows(type: TxType.income),
        onSaved: rows(categoryId: kSavingsTransferCategoryId),
      ),
      LookSection(
        title: 'Months of ${yearLabel(year, sm)}',
        trailing: switch (_average(finance, yearMonths(year, sm), now)) {
          null => '',
          final average => '${fmtMoneyCompact(average)} a month',
        },
        children: const [],
      ),
      ..._monthColumns(finance, settings, yearMonths(year, sm)),
      if (shows(MonthPart.years) &&
          compared != null &&
          !(compared.total.empty && compared.categories.isEmpty))
        _againstLastYear(compared),
      if (shows(MonthPart.byCategory))
        ?_byCategory(spend, key: (year, sm), yearly: true),
      LookSection(
        children: [
          if (shows(MonthPart.byTag) && tags.isNotEmpty)
            LookLine(
              title: MonthPart.byTag.label,
              sub: '${tags.first.tag} ${fmtMoneyWhole(tags.first.spent)}',
              opens: true,
              onTap: () =>
                  openLookSplit(context, LookSplit.tags, _month, yearly: true),
            ),
          LookLine(
            title: 'All payments',
            sub: 'Everything spent in ${yearLabel(year, sm)}',
            opens: true,
            onTap: () => _open(rows(type: TxType.expense)),
          ),
        ],
      ),
      LookSection(
        title: 'Year starts in',
        children: [
          LookChoices([
            for (final y in YearStart.values)
              LookChip(
                y.label,
                on: y == settings.yearStart,
                onTap: () => settings.setYearStart(y),
              ),
          ]),
          const LookNote(
            'The 12 months from the one you pick. April gives the financial '
            'year, April till March. While the year runs, it is measured '
            'against the same days of last year.',
          ),
        ],
      ),
    ];
  }

  Widget _againstLastYear(YearComparison c) {
    final words = yearWords(c);
    final figures = words.figures;
    return LookSection(
      title: MonthPart.years.label,
      children: [
        if (figures == null)
          LookNote(words.headline)
        else ...[
          LookChange(words.headline, c.total.delta),
          LookNote(figures),
          LookShowAll(
            key: ValueKey(('years', c.startYear, c.startMonth)),
            noun: 'categories',
            count: c.categories.length,
            line: (i) => _compareLine(
              c.categories[i],
              lastYearLine(c.categories[i]),
              yearly: true,
            ),
          ),
        ],
      ],
    );
  }
}
