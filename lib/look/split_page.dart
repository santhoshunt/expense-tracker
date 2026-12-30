import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/transaction.dart';
import '../providers/finance_provider.dart';
import '../providers/settings_provider.dart';
import '../screens/app_nav.dart';
import '../screens/transactions_screen.dart'
    show TxFilterRequest, kUngroupedFilterKey, openLookPayments;
import '../services/budget.dart' show singleCategoryBudget;
import '../services/spend_comparison.dart' show buildMonthComparison;
import '../services/spend_history.dart';
import '../utils/fiscal_year.dart';
import '../utils/format.dart';
import '../widgets/tag_editor_dialog.dart';
import 'history_page.dart';
import 'look_colors.dart';
import 'look_parts.dart';

/// What part of [total] a category is, and what its own [limit] says:
/// "9% of the month, budget ₹12,000" or "12% of the month, ₹427 over its
/// ₹12,000 budget".
String shareWords(
  double amount,
  double total, {
  String of = 'month',
  double? limit,
}) {
  final share = total <= 0 ? 0 : (amount / total * 100).round();
  final over = limit == null ? 0.0 : asShown(amount - limit, fmtMoneyWhole);
  return [
    if (total > 0)
      share < 1 && amount > 0 ? 'Under 1% of the $of' : '$share% of the $of',
    if (limit != null)
      over > 0
          ? '${fmtMoneyWhole(over)} over its ${fmtMoneyWhole(limit)} budget'
          : 'budget ${fmtMoneyWhole(limit)}',
  ].join(', ');
}

/// One way to split a month's money.
enum LookSplit { few, groups, tags, moved }

/// Opens [month]'s money split by [kind], or with [yearly] that of the year
/// holding it. For [LookSplit.few], [only] says which categories, and
/// [tillToday] counts them as Trends does.
void openLookSplit(
  BuildContext context,
  LookSplit kind,
  DateTime month, {
  bool yearly = false,
  Set<String> only = const {},
  bool tillToday = false,
}) => openLookPage(
  context,
  kind.name,
  (_) => LookSplitPage(
    kind: kind,
    month: month,
    yearly: yearly,
    only: only,
    tillToday: tillToday,
  ),
);

/// A month's smaller categories, or its money by group, by tag, or only moved
/// between accounts: the figure, then a line for each.
class LookSplitPage extends StatelessWidget {
  final LookSplit kind;
  final DateTime month;
  final bool yearly;
  final Set<String> only;
  final bool tillToday;

  const LookSplitPage({
    super.key,
    required this.kind,
    required this.month,
    this.yearly = false,
    this.only = const {},
    this.tillToday = false,
  });

  @override
  Widget build(BuildContext context) {
    final look = LookColors.of(context);
    final finance = context.watch<FinanceProvider>();
    final sm = context.select<SettingsProvider, int>((s) => s.yearStart.month);
    final year = yearStartOf(month, sm);
    final when = yearly ? yearLabel(year, sm) : fmtMonth(month);
    void open(TxFilterRequest request) => openLookPayments(context, request);

    LookPage page(
      String title,
      double figure,
      String sub,
      List<Widget> lines,
      List<Widget> foot,
    ) => LookPage(
      title: title,
      body: ListView(
        padding: const EdgeInsets.only(bottom: 24),
        children: [
          LookFigure(
            art: LookArt.system,
            figure: fmtMoneyWhole(figure),
            sub: sub,
          ),
          LookSection(
            children: lines.isEmpty
                ? [LookNote('Nothing here in $when any more.')]
                : lines,
          ),
          if (foot.isNotEmpty) LookSection(children: foot),
        ],
      ),
    );

    switch (kind) {
      case LookSplit.few:
        final all = tillToday
            ? ([
                for (final c in buildMonthComparison(
                  finance,
                  month,
                  now: finance.figuresNow,
                ).categories)
                  if (c.actual > 0) MapEntry(c.category, c.actual),
              ]..sort((a, b) => b.value.compareTo(a.value)))
            : finance.expenseByCategory(month);
        final few = [
          for (final e in all)
            if (only.contains(e.key.id)) e,
        ];
        final total = few.fold(0.0, (s, e) => s + e.value);
        // Of all the month's money, not of these: a small one looks small.
        final whole = all.fold(0.0, (s, e) => s + e.value);
        Widget line(TxCategory c, double v) {
          final limit = singleCategoryBudget(finance.budgets, c.id)?.limit;
          return LookMoneyLine(
            leading: CategoryMark(c),
            title: c.label,
            sub: shareWords(v, whole, limit: limit),
            bar: LookBar(
              share: whole <= 0 ? 0 : v / whole,
              color: blockColor(c.color),
            ),
            figure: fmtMoneyWhole(v),
            figureColor: limit != null && asShown(v - limit, fmtMoneyWhole) > 0
                ? look.out
                : null,
            onTap: () => openLookHistory(
              context,
              HistorySubject.category(c.id, c.label),
              month,
            ),
          );
        }

        return page('Smaller categories', total, 'in $when', [
          for (final MapEntry(key: c, value: v) in few) line(c, v),
        ], const []);

      case LookSplit.groups:
        final groups = finance.groupSpendInMonth(month);
        final total = groups.fold(0.0, (s, g) => s + g.$2);
        return page(
          'By group',
          total,
          'in groups in $when',
          [
            for (final (g, v) in groups)
              LookMoneyLine(
                leading: _Mark(
                  g?.color,
                  g == null ? Icons.category : Icons.workspaces_outlined,
                ),
                title: g?.label ?? 'Other',
                sub: total <= 0 ? '' : '${(v / total * 100).round()}%',
                bar: LookBar(
                  share: total <= 0 ? 0 : v / total,
                  color: g == null ? look.line : blockColor(g.color),
                ),
                figure: fmtMoneyWhole(v),
                onTap: () => open(
                  TxFilterRequest(
                    groupId: g?.id ?? kUngroupedFilterKey,
                    month: month,
                  ),
                ),
              ),
          ],
          [
            const LookNote(
              'Categories with no group count under Other. Money-out '
              'transfers in a grouped category count toward its group; other '
              'transfers are left out.',
            ),
            LookLine(
              title: 'Change what is in each group',
              sub: "A category's group is set where the category is edited",
              opens: true,
              onTap: () => goCockpitCategories(context),
            ),
          ],
        );

      case LookSplit.tags:
        final tags = yearly
            ? finance.expenseByTagInYear(year, startMonth: sm)
            : finance.expenseByTagInMonth(month);
        // Tags count money-out transfers, so their shares are of all of it.
        final out = yearly
            ? finance.expenseInYear(year, startMonth: sm) +
                  finance.transferOutInYear(year, startMonth: sm)
            : finance.expenseInMonth(month) + finance.transferOutInMonth(month);
        final bounds = yearBounds(year, sm);
        return page(
          'By tag',
          out,
          'went out in $when, tagged or not',
          [
            for (final t in tags)
              LookMoneyLine(
                leading: _Mark(finance.tagColor(t.tag), Icons.label_outline),
                title: t.tag,
                sub: out <= 0 ? '' : '${(t.spent / out * 100).round()}%',
                bar: LookBar(
                  share: out <= 0 ? 0 : t.spent / out,
                  color: switch (finance.tagColor(t.tag)) {
                    null => look.line,
                    final c => blockColor(c),
                  },
                ),
                figure: fmtMoneyWhole(t.spent),
                button: LookButton(
                  'Edit',
                  spoken: 'Edit tag ${t.tag}',
                  onTap: () => showTagEditor(context, t.tag),
                ),
                onTap: () => open(
                  yearly
                      ? TxFilterRequest(
                          tag: t.tag,
                          range: DateTimeRange(
                            start: bounds.first,
                            end: bounds.last,
                          ),
                          rangeCounted: true,
                          rangeLabel: when,
                        )
                      : TxFilterRequest(tag: t.tag, month: month),
                ),
              ),
          ],
          [
            const LookNote(
              'Shares are of all money out, transfers included. A payment '
              'with two tags counts under both, so they can add up to more '
              'than the figure above.',
            ),
            LookLine(
              title: 'All tags, all time',
              opens: true,
              onTap: () => goCockpitTags(context),
            ),
          ],
        );

      case LookSplit.moved:
        final out = finance.transferOutInMonth(month);
        final came = finance.transferInInMonth(month);
        final rows = finance.transfersByCategoryInMonth(month);
        return page(
          'Money that only moved',
          out,
          'out in $when, ${fmtMoneyWhole(came)} in',
          [
            for (final MapEntry(key: c, value: v) in rows)
              LookMoneyLine(
                leading: CategoryMark(c),
                title: c.label,
                sub: moneyWay(c) ?? '',
                figure:
                    '${c.type == TxType.income ? '+' : '−'}'
                    '${fmtMoneyWhole(v)}',
                figureColor: c.type == TxType.income ? look.income : null,
                onTap: () =>
                    open(TxFilterRequest(categoryId: c.id, month: month)),
              ),
          ],
          [
            const LookNote(
              'Money moved between your own accounts: neither spending nor '
              "income. Out also includes friends' shares of split bills, "
              'which have no payment of their own.',
            ),
            LookLine(
              title: 'Change which categories only move money',
              opens: true,
              onTap: () => goCockpitCategories(context),
            ),
          ],
        );
    }
  }
}

/// A group's or tag's mark, as [CategoryMark] draws a category's.
class _Mark extends StatelessWidget {
  /// Null: a plain panel.
  final Color? color;
  final IconData icon;

  const _Mark(this.color, this.icon);

  @override
  Widget build(BuildContext context) {
    final look = LookColors.of(context);
    return Container(
      width: 38,
      height: 38,
      decoration: BoxDecoration(
        color: color == null ? look.panel : blockColor(color!),
        borderRadius: BorderRadius.circular(look.isSpace ? 19 : 10),
      ),
      child: Icon(icon, size: 21, color: color == null ? look.ink : kBlockInk),
    );
  }
}
