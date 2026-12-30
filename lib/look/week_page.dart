import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/transaction.dart';
import '../providers/finance_provider.dart';
import '../providers/settings_provider.dart';
import '../screens/add_transaction_sheet.dart';
import '../screens/app_nav.dart';
import '../screens/transactions_screen.dart'
    show TxFilterRequest, openLookPayments;
import '../services/recurring_detector.dart'
    show RecurringHit, detectRecurringPatterns;
import '../services/upcoming_items.dart';
import '../services/weekly_digest.dart';
import '../utils/format.dart';
import '../widgets/weekly_digest_sheet.dart'
    show firstWeekOf, weekAgainstUsual, weekDue, weekTitle;
import 'day_page.dart';
import 'look_charts.dart';
import 'look_colors.dart';
import 'look_parts.dart';
import 'month_page.dart' show LookChange;

/// Opens the week [week] falls in.
void openLookWeek(BuildContext context, DateTime week) =>
    openLookPage(context, 'week', (_) => LookWeekPage(week: week));

/// A week: what it cost against a usual one, a column a day, where it went,
/// what comes next and what waits for review.
class LookWeekPage extends StatefulWidget {
  final DateTime week;

  const LookWeekPage({super.key, required this.week});

  @override
  State<LookWeekPage> createState() => _LookWeekPageState();
}

class _LookWeekPageState extends State<LookWeekPage> {
  late DateTime _week = weekStartOf(widget.week);
  final _hits = Kept<List<RecurringHit>>();

  @override
  Widget build(BuildContext context) {
    final look = LookColors.of(context);
    final finance = context.watch<FinanceProvider>();
    final settings = context.watch<SettingsProvider>();
    final now = weekClock();
    final current = weekStartOf(now);
    final first = firstWeekOf(finance, now);
    // Never past this week, never before the records start.
    final week = _week.isAfter(current)
        ? current
        : _week.isBefore(first)
        ? first
        : _week;
    DateTime step(int weeks) =>
        DateTime(week.year, week.month, week.day + 7 * weeks);
    final running = week == current;
    final which = running ? 'this' : 'that';
    final d = buildWeekDigest(finance, week, now: now);
    final usual = d.usual;
    final against = weekAgainstUsual(d, current: running);
    final due = running || step(1) == current
        ? weekDue(
            finance,
            hits: _hits.of(
              (finance.revision, DateTime(now.year, now.month, now.day)),
              () => detectRecurringPatterns(
                finance.countedTransactions,
                now: now,
                alias: finance.merchantAlias,
                pinned: finance.subscriptionPins,
              ),
            ),
            hidden: settings.hiddenUpcoming,
            now: now,
          )
        : const <UpcomingItem>[];
    void open({TxType? type, String? categoryId}) => openLookPayments(
      context,
      TxFilterRequest(
        type: type,
        categoryId: categoryId,
        range: DateTimeRange(start: d.start, end: d.end),
        rangeCounted: true,
      ),
    );

    final title = weekTitle(week, now);
    return LookPage(
      title: title,
      lead: LookPeriodTitle(title, short: dayMonthFormat.format(week)),
      actions: lookSteps(
        context,
        what: 'week',
        onPrevious: week.isAfter(first)
            ? () => setState(() => _week = step(-1))
            : null,
        onNext: running ? null : () => setState(() => _week = step(1)),
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.only(bottom: 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            LookFigure(
              art: LookArt.system,
              figure: fmtMoneyWhole(d.spent),
              sub:
                  'spent${running ? ' so far' : ''}, '
                  '${weekRangeLabel(week, withWeekday: true)}',
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(kLookSide, 2, kLookSide, 0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  usual == null
                      ? LookNote(against)
                      : LookChange(against, d.spent - usual),
                  const SizedBox(height: 8),
                  LookBoxes([
                    if (!settings.hideIncome)
                      LookBox(
                        label: 'Came in',
                        value: fmtMoneyWhole(d.income),
                        onTap: () => open(type: TxType.income),
                      ),
                    LookBox(
                      label: 'Payments',
                      value: '${d.count}',
                      onTap: open,
                    ),
                  ]),
                  if (d.spent <= 0)
                    LookNote(
                      d.count == 0
                          ? 'No payments $which week'
                          : 'Nothing spent $which week',
                    ),
                  const SizedBox(height: 14),
                ],
              ),
            ),
            if (d.spent > 0) ...[
              LookColumns([
                for (var i = 0; i < 7; i++)
                  () {
                    final day = DateTime(week.year, week.month, week.day + i);
                    final gone = i < d.daysShown;
                    return LookColumn(
                      label: shortWeekdayFormat.format(day),
                      figure: gone ? fmtMoneyCompact(d.byDay[i]) : '',
                      value: d.byDay[i],
                      spoken: gone
                          ? '${weekdayFormat.format(day)}, '
                                '${fmtMoneyWhole(d.byDay[i])}'
                          : '${weekdayFormat.format(day)}, still to come',
                      onTap: gone && finance.expensesOnDay(day).isNotEmpty
                          ? () => openLookDay(context, day, now: now)
                          : null,
                    );
                  }(),
              ]),
              LookSection(
                title: 'Top categories',
                children: [
                  for (final MapEntry(key: c, value: v) in d.topCategories)
                    LookMoneyLine(
                      leading: CategoryMark(c),
                      title: c.label,
                      bar: LookBar(
                        share: v / d.spent,
                        color: blockColor(c.color),
                      ),
                      figure: fmtMoneyWhole(v),
                      onTap: () => open(type: TxType.expense, categoryId: c.id),
                    ),
                ],
              ),
              LookSection(
                title: 'Biggest payments',
                children: [
                  for (final t in d.biggest)
                    () {
                      final c = categoryById(
                        t.categoryId,
                        fallbackType: TxType.expense,
                      );
                      final name = finance.merchantLabelFor(t);
                      return LookMoneyLine(
                        leading: CategoryMark(c),
                        title: name ?? c.label,
                        sub: [
                          if (name != null) c.label,
                          shortWeekdayFormat.format(t.effectiveDate),
                        ].join(', '),
                        // Net of linked refunds, as the week's figures.
                        figure: fmtMoneyWhole(finance.netSpendOf(t)),
                        onTap: () =>
                            showAddTransactionSheet(context, existing: t),
                      );
                    }(),
                ],
              ),
            ],
            if (due.isNotEmpty)
              LookSection(
                title: 'Coming up',
                trailing: 'next 7 days',
                children: [
                  for (final u in due)
                    LookMoneyLine(
                      leading: u.categoryId == null
                          ? SizedBox(
                              width: 38,
                              child: Icon(Icons.credit_card, color: look.mute),
                            )
                          : CategoryMark(
                              categoryById(u.categoryId!, fallbackType: u.type),
                            ),
                      title: u.label,
                      sub: u.days < 0 ? 'Overdue' : 'Due ${fmtInDays(u.days)}',
                      // Money in is income, and hides as income does.
                      figure: u.amount == null
                          ? ''
                          : u.type == TxType.income && settings.hideIncome
                          ? kMaskedAmount
                          : fmtMoneyWhole(u.amount!),
                      figureColor: u.type == TxType.income ? look.income : null,
                      onTap: () => goBills(context),
                    ),
                ],
              ),
            if (d.toReview > 0)
              LookSection(
                children: [
                  LookLine(
                    title: d.toReview == 1
                        ? '1 import to review'
                        : '${d.toReview} imports to review',
                    sub: 'Dated $which week',
                    opens: true,
                    onTap: () => goReview(context),
                  ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}
