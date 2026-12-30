import 'package:flutter/material.dart';

import '../providers/finance_provider.dart';
import '../providers/settings_provider.dart';
import '../screens/app_nav.dart' show goPeople;
import '../screens/cockpit_tabs.dart'
    show
        LookBudgetRow,
        LookTripCard,
        budgetsWatched,
        monthBudgets,
        openLookBudgets;
import '../services/spend_comparison.dart' show negligibleDelta;
import '../services/weekly_digest.dart';
import '../utils/format.dart';
import 'look_parts.dart';
import 'month_layout.dart';
import 'week_page.dart';

/// What stands under the map of [month]: its budgets and, under this month,
/// the week and who owes who. A part with nothing in it is left out, one
/// hidden in Page layout too.
List<Widget> monthTabParts(
  BuildContext context, {
  required FinanceProvider finance,
  required SettingsProvider settings,
  required DateTime month,
  required DateTime now,
}) {
  final week = weekClock();
  final out = <Widget>[];
  var lines = <Widget>[];
  void close() {
    if (lines.isNotEmpty) out.add(LookSection(children: lines));
    lines = [];
  }

  for (final part in settings.monthParts(MonthPartPage.tab)) {
    switch (part) {
      case MonthPart.budgets:
        final all = monthBudgets(finance, month, now);
        if (all.trips.isEmpty && all.others.isEmpty) continue;
        close();
        out.add(
          LookSection(
            title: part.label,
            trailing: budgetsWatched(finance, month, now),
            children: [
              for (final b in all.trips)
                LookTripCard(b, key: ValueKey('tab-${b.id}')),
              LookShowAll(
                key: ValueKey(('tab budgets', month)),
                noun: 'budgets',
                shown: 8,
                count: all.others.length,
                line: (i) => LookBudgetRow.of(
                  context,
                  finance,
                  all.others[i],
                  month,
                  key: ValueKey('tab-${all.others[i].id}'),
                ),
              ),
              LookLine(
                title: 'All budgets',
                opens: true,
                onTap: () => openLookBudgets(
                  context,
                  month: month == DateTime(now.year, now.month) ? null : month,
                ),
              ),
            ],
          ),
        );
      case MonthPart.week:
        // Under another month's figures it would read as that month's.
        if (month != DateTime(week.year, week.month) ||
            finance.firstTransactionDate == null) {
          continue;
        }
        final d = buildWeekDigest(finance, weekStartOf(week), now: week);
        lines.add(
          LookLine(
            title: part.label,
            sub: switch (d.usual) {
              null => '${fmtMoneyWhole(d.spent)} so far',
              final usual when negligibleDelta(d.spent - usual) =>
                '${fmtMoneyWhole(d.spent)}, about usual',
              final usual =>
                '${fmtMoneyWhole(d.spent)}, '
                    '${fmtMoneyWhole((d.spent - usual).abs())} '
                    '${d.spent > usual ? 'over' : 'under'} usual',
            },
            opens: true,
            onTap: () => openLookWeek(context, weekStartOf(week)),
          ),
        );
      case MonthPart.owed:
        final get = finance.totalOwed, pay = finance.totalYouOwe;
        if (month != DateTime(now.year, now.month) || (get <= 0 && pay <= 0)) {
          continue;
        }
        lines.add(
          LookLine(
            title: part.label,
            sub: [
              if (get > 0) '${fmtMoneyWhole(get)} to get',
              if (pay > 0) '${fmtMoneyWhole(pay)} to pay',
            ].join(', '),
            opens: true,
            onTap: () => goPeople(context),
          ),
        );
      default:
        break;
    }
  }
  close();
  return out;
}
