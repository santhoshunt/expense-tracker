import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/transaction.dart';
import '../providers/finance_provider.dart';
import '../providers/settings_provider.dart';
import '../screens/cockpit_tabs.dart' show openLookBudget;
import '../screens/transactions_screen.dart'
    show TxFilterRequest, openLookPayments;
import '../services/monthly_recap.dart';
import '../services/spend_history.dart';
import '../utils/dates.dart' show monthKey;
import '../utils/format.dart';
import '../widgets/monthly_recap_card.dart' show recapChange;
import '../widgets/pdf_export_flow.dart' show exportPeriodPdf;
import '../widgets/recap_sheet.dart' show hideRecap;
import 'block_rows.dart';
import 'history_page.dart';
import 'look_colors.dart';
import 'look_parts.dart';
import 'month_page.dart' show LookChange;
import 'split_page.dart';

/// Opens the recap of [month].
void openLookRecap(BuildContext context, DateTime month) =>
    openLookPage(context, 'recap', (_) => LookRecapPage(month: month));

/// The month whose recap stands under the map in the first days of the next
/// one, until Done; null for none.
DateTime? recapOnMap(FinanceProvider finance, SettingsProvider settings) {
  final today = recapClock();
  final month = DateTime(today.year, today.month - 1);
  return showsRecap(today) &&
          settings.recapDismissed != monthKey(month) &&
          finance.monthsWithData.contains(month)
      ? month
      : null;
}

/// A month that has ended, in one page: what it cost, where it went, what was
/// put aside and which budgets went over.
class LookRecapPage extends StatefulWidget {
  final DateTime month;

  const LookRecapPage({super.key, required this.month});

  @override
  State<LookRecapPage> createState() => _LookRecapPageState();
}

class _LookRecapPageState extends State<LookRecapPage> {
  late DateTime _month = DateTime(widget.month.year, widget.month.month);

  @override
  Widget build(BuildContext context) {
    final look = LookColors.of(context);
    final finance = context.watch<FinanceProvider>();
    final settings = context.watch<SettingsProvider>();
    // The neighbours by date, not by place: the arrows still work when an
    // edit empties the month shown.
    final months = recapMonths(finance.monthsWithData, recapClock());
    final earlier = months.where((m) => m.isBefore(_month)).firstOrNull;
    final later = months.where((m) => m.isAfter(_month)).lastOrNull;
    final recap = buildRecapFor(finance, settings, _month);
    final name = monthFormat.format(_month);
    void show(DateTime month) => setState(() => _month = month);
    void open(TxFilterRequest request) => openLookPayments(context, request);

    final top = recap?.topCategories ?? const [];
    final rest = recap == null
        ? 0.0
        : recap.spent - top.fold(0.0, (s, e) => s + e.value);
    final others = {
      for (final e in finance.expenseByCategory(_month))
        if (!top.any((t) => t.key.id == e.key.id)) e.key.id,
    };
    final merchant = recap?.topMerchant;
    final cap = settings.monthlyBudget;
    final left = cap - finance.budgetSpentInMonth(_month);
    return LookPage(
      title: '$name recap',
      lead: LookPeriodTitle(
        '$name recap',
        short: '${shortMonthFormat.format(_month)} recap',
      ),
      actions: lookSteps(
        context,
        what: 'recap',
        onPrevious: earlier == null ? null : () => show(earlier),
        onNext: later == null ? null : () => show(later),
      ),
      dock: [
        // Only the recap that stands on the map has anything to put away.
        if (recapOnMap(finance, settings) == _month)
          LookButton(
            'Done',
            main: true,
            onTap: () {
              final navigator = Navigator.of(context);
              // A second tap would land on what the map has there.
              holdTaps(navigator);
              hideRecap(context, settings, _month);
              navigator.pop();
            },
          ),
      ],
      body: SingleChildScrollView(
        padding: const EdgeInsets.only(bottom: 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (recap == null)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: kLookSide),
                child: LookNote('No payments in ${fmtMonth(_month)}'),
              )
            else ...[
              LookFigure(
                art: LookArt.system,
                figure: fmtMoneyWhole(recap.spent),
                sub: 'spent in ${fmtMonth(_month)}',
              ),
              if (recapChange(recap) case final change?)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: kLookSide),
                  child: LookChange(change, recap.vsPrevious.delta),
                ),
              const SizedBox(height: 12),
              LookBlocks([
                for (final MapEntry(key: c, value: v) in top)
                  (
                    key: ValueKey('recap-${c.id}'),
                    name: c.label,
                    figure: fmtMoneyWhole(v),
                    sub: '',
                    weight: v,
                    color: blockColor(c.color),
                    planet: c.id,
                    striped: false,
                    spoken: '${c.label}, ${fmtMoneyWhole(v)}',
                    onTap: () => openLookHistory(
                      context,
                      HistorySubject.category(c.id, c.label),
                      _month,
                    ),
                  ),
                if (others.isNotEmpty)
                  (
                    key: const ValueKey('recap-rest'),
                    name: 'The rest',
                    figure: fmtMoneyWhole(rest),
                    sub:
                        '${others.length} '
                        '${others.length == 1 ? 'category' : 'categories'}',
                    weight: rest,
                    color: null,
                    planet: null,
                    striped: false,
                    spoken:
                        'The rest, ${fmtMoneyWhole(rest)} in ${others.length} '
                        '${others.length == 1 ? 'category' : 'categories'}',
                    onTap: () => openLookSplit(
                      context,
                      LookSplit.few,
                      _month,
                      only: others,
                    ),
                  ),
              ]),
              LookSection(
                children: [
                  if (!settings.hideIncome)
                    LookMoneyLine(
                      title: 'Came in',
                      figure: fmtMoneyWhole(finance.incomeInMonth(_month)),
                      onTap: () => open(
                        TxFilterRequest(type: TxType.income, month: _month),
                      ),
                    ),
                  LookMoneyLine(
                    title: 'Moved to savings',
                    figure: fmtMoneyWhole(recap.saved),
                    onTap: () => open(
                      TxFilterRequest(
                        categoryId: kSavingsTransferCategoryId,
                        month: _month,
                      ),
                    ),
                  ),
                  if (merchant != null)
                    LookMoneyLine(
                      title: merchant.label,
                      sub:
                          'Biggest name, ${merchant.count} '
                          '${merchant.count == 1 ? 'payment' : 'payments'}',
                      figure: fmtMoneyWhole(merchant.total),
                      onTap: () => openLookHistory(
                        context,
                        HistorySubject.merchant(merchant.key, merchant.label),
                        _month,
                      ),
                    ),
                  // Over it, it is among the budgets that went over.
                  if (cap > 0 && left >= 0)
                    LookMoneyLine(
                      title: 'Left of the budget',
                      sub: 'Monthly budget, ${fmtMoneyWhole(cap)}',
                      figure: fmtMoneyWhole(left),
                      onTap: () => openLookBudget(context, month: _month),
                    ),
                  for (final b in recap.budgetsOver)
                    LookMoneyLine(
                      title: b.label,
                      sub:
                          '${fmtMoneyWhole(b.spent)} of '
                          '${fmtMoneyWhole(b.limit)}',
                      figure: '${fmtMoneyWhole(b.spent - b.limit)} over',
                      figureColor: look.out,
                      onTap: () => openLookBudget(
                        context,
                        id: b.budgetId,
                        month: _month,
                      ),
                    ),
                  LookLine(
                    title: 'Month report (PDF)',
                    opens: true,
                    onTap: () =>
                        exportPeriodPdf(context, finance, month: _month),
                  ),
                ],
              ),
              const LookSection(
                title: 'How it counts',
                children: [
                  LookNote(
                    'Confirmed payments of the whole month, against the whole '
                    'month before it. It changes when you edit a payment of '
                    'that month. For the first $kRecapDays days of a month, '
                    "the last one's recap stands under the month map; after "
                    'that it is in the menu there.',
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}
