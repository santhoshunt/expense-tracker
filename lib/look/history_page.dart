import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/transaction.dart';
import '../providers/finance_provider.dart';
import '../providers/settings_provider.dart';
import '../screens/transactions_screen.dart'
    show TxFilterRequest, openLookPayments;
import '../services/spend_comparison.dart' show kUsualWindowMonths;
import '../services/spend_history.dart';
import '../utils/fiscal_year.dart';
import '../utils/format.dart';
import '../widgets/budget_dialog.dart' show showCategoryBudget;
import '../widgets/rename_merchant_dialog.dart';
import '../widgets/spend_history_sheet.dart' show detectedMerchantLabel;
import 'look_charts.dart';
import 'look_colors.dart';
import 'look_parts.dart';
import 'payment_row.dart';

/// Opens what [subject] cost over the 12 months to [month], or with [yearly]
/// over the year holding it.
void openLookHistory(
  BuildContext context,
  HistorySubject subject,
  DateTime month, {
  bool yearly = false,
}) => openLookPage(
  context,
  'history',
  (_) => LookHistoryPage(subject: subject, month: month, yearly: yearly),
);

/// One category or name: what the month spent on it, its usual month, a
/// column a month, and the payments of the month picked among them.
class LookHistoryPage extends StatefulWidget {
  final HistorySubject subject;
  final DateTime month;
  final bool yearly;

  const LookHistoryPage({
    super.key,
    required this.subject,
    required this.month,
    this.yearly = false,
  });

  @override
  State<LookHistoryPage> createState() => _LookHistoryPageState();
}

class _LookHistoryPageState extends State<LookHistoryPage> {
  /// The month whose figure and payments show; null is the whole year.
  late DateTime? _picked = widget.yearly
      ? null
      : DateTime(widget.month.year, widget.month.month);

  /// A name's identity in the SMS (the key after "kind|"), for Rename.
  late final String? _identity = switch (widget.subject.merchantKey) {
    null => null,
    final key => key.substring(key.indexOf('|') + 1),
  };

  /// The name it had on opening was the user's own: once Rename resets it,
  /// the one found in the SMS shows, not that old one.
  late final bool _ownName =
      _identity != null &&
      context.read<FinanceProvider>().merchantAlias(_identity) != null;

  @override
  Widget build(BuildContext context) {
    final finance = context.watch<FinanceProvider>();
    final sm = context.select<SettingsProvider, int>((s) => s.yearStart.month);
    final now = finance.figuresNow;
    final subject = widget.subject;
    final month = DateTime(widget.month.year, widget.month.month);
    final year = yearStartOf(month, sm);
    final months = historyMonths(
      finance,
      widget.yearly
          ? yearMonths(year, sm)
          : [
              for (var i = 11; i >= 0; i--)
                DateTime(month.year, month.month - i),
            ],
    );
    final h = buildSpendHistory(
      finance,
      subject: subject,
      months: months,
      now: now,
    );
    final identity = _identity;
    final title = identity == null
        ? subject.label
        : finance.merchantAlias(identity) ??
              (_ownName
                  ? detectedMerchantLabel(
                      finance,
                      subject.merchantKey!,
                      identity,
                    )
                  : subject.label);
    final category = subject.categoryId == null
        ? null
        : categoryById(subject.categoryId!, fallbackType: TxType.expense);
    final picked = _picked;
    final at = picked == null ? -1 : h.months.indexOf(picked);
    final amount = at < 0 ? h.total : h.amounts[at];
    final running = picked != null && picked == DateTime(now.year, now.month);
    final rows = historyRows(
      finance,
      subject,
      picked == null ? h.months : [picked],
    );
    final bounds = yearBounds(year, sm);
    final request = TxFilterRequest(
      type: TxType.expense,
      categoryId: subject.categoryId,
      query: identity,
      month: picked,
      range: picked == null
          ? DateTimeRange(start: bounds.first, end: bounds.last)
          : null,
      rangeCounted: picked == null,
      rangeLabel: picked == null ? yearLabel(year, sm) : null,
    );
    final usual = h.usual;
    final biggest = h.biggestMonth;
    return LookPage(
      title: title,
      actions: [
        if (identity != null)
          LookButton(
            'Rename',
            onTap: () => showRenameMerchantDialog(
              context,
              identity: identity,
              currentLabel: title,
            ),
          )
        // An id no category has any more has nothing to budget.
        else if (category != null && category.id == subject.categoryId)
          LookButton(
            'Budget',
            spoken: 'Budget for $title',
            onTap: () => showCategoryBudget(context, category),
          ),
      ],
      body: SingleChildScrollView(
        padding: const EdgeInsets.only(bottom: 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            LookFigure(
              art: category == null
                  ? LookArt.planet(title, kLookViolet)
                  : LookArt.category(category),
              figure: fmtMoneyWhole(amount),
              sub: picked == null
                  ? 'spent in ${yearLabel(year, sm)}'
                  : running
                  ? 'spent this month so far'
                  : 'spent in ${fmtMonth(picked)}',
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: kLookSide),
              child: LookNote(
                usual == null
                    ? 'Not enough months yet for a usual month'
                    : 'Usually ${fmtMoneyWhole(usual)} a month, the middle of '
                          'up to $kUsualWindowMonths full months on record',
              ),
            ),
            const SizedBox(height: 8),
            if (h.empty)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: kLookSide),
                child: LookNote('Nothing spent on $title in these months.'),
              )
            else ...[
              LookColumns(
                color: category == null
                    ? kLookViolet
                    : blockColor(category.color),
                [
                  for (final (i, m) in h.months.indexed)
                    LookColumn(
                      label: shortMonthFormat.format(m),
                      figure: fmtMoneyCompact(h.amounts[i]),
                      value: h.amounts[i],
                      on: picked == null ? null : m == picked,
                      spoken: '${fmtMonth(m)}, ${fmtMoneyWhole(h.amounts[i])}',
                      // Of a year, a second tap brings the whole back.
                      onTap: () => setState(
                        () => _picked = widget.yearly && m == picked ? null : m,
                      ),
                    ),
                ],
              ),
              LookSection(
                children: [
                  LookNote(
                    [
                      if (h.months.length > 1)
                        '${shortMonthYearFormat.format(h.months.first)} till '
                            '${fmtMonth(h.months.last)}.',
                      if (biggest != null)
                        'Most: ${fmtMoneyWhole(h.biggest)} in '
                            '${fmtMonth(biggest)}.',
                    ].join(' '),
                  ),
                ],
              ),
            ],
            if (rows.isNotEmpty) ...[
              LookSection(
                title: 'Payments',
                trailing: rows.length > _shown
                    ? 'Last $_shown of ${rows.length}'
                    : '${rows.length}',
                children: const [],
              ),
              for (final t in rows.take(_shown))
                LookPaymentRow(
                  key: ValueKey(t.id),
                  tx: t,
                  showDate: true,
                  withCategory: category == null,
                ),
              LookSection(
                children: [
                  LookLine(
                    title: 'All payments',
                    sub: picked == null
                        ? yearLabel(year, sm)
                        : fmtMonth(picked),
                    opens: true,
                    onTap: () => openLookPayments(context, request),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  static const _shown = 5;
}
