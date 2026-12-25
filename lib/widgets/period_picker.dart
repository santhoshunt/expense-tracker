import 'package:flutter/material.dart';

import '../providers/finance_provider.dart';
import '../utils/contrast.dart';
import '../utils/fiscal_year.dart';
import '../utils/format.dart';

/// The month after which there is nothing to step to: the running one, or a
/// later one a payment is dated into.
DateTime latestMonthWithData(FinanceProvider finance, DateTime now) {
  var latest = DateTime(now.year, now.month);
  for (final m in finance.monthsWithData) {
    if (m.isAfter(latest)) latest = m;
  }
  return latest;
}

/// Jumps straight to any month with data, plus the current one, or with
/// [yearStart] (a year's first month) to any such year. Answers with a
/// month: a year's keeps [month]'s own place in it, so switching back to a
/// month lands on the same month of the picked year.
Future<DateTime?> pickPeriod(
  BuildContext context,
  FinanceProvider finance, {
  required DateTime month,
  required DateTime now,
  int? yearStart,
}) {
  final current = DateTime(now.year, now.month);
  final months = finance.monthsWithData;
  final List<DateTime> options;
  if (yearStart case final sm?) {
    final years = <int>{
      yearStartOf(now, sm),
      for (final m in months) yearStartOf(m, sm),
    }.toList()..sort((a, b) => b.compareTo(a));
    final offset = (month.month - sm) % 12;
    options = [for (final y in years) DateTime(y, sm + offset)];
  } else {
    options = [if (!months.contains(current)) current, ...months];
  }
  // An option can sit in the next calendar year (February of FY 2026-27 is
  // 2027), so years compare by their first calendar year.
  bool isCurrent(DateTime m) => yearStart == null
      ? m == month
      : yearStartOf(m, yearStart) == yearStartOf(month, yearStart);
  return showModalBottomSheet<DateTime>(
    context: context,
    useSafeArea: true,
    showDragHandle: true,
    constraints: BoxConstraints(
      maxHeight: MediaQuery.sizeOf(context).height * 0.6,
    ),
    builder: (ctx) => ListView(
      padding: const EdgeInsets.only(bottom: 16),
      children: [
        for (final m in options)
          ListTile(
            leading: Icon(
              Icons.calendar_month,
              color: isCurrent(m)
                  ? Theme.of(ctx).colorScheme.primary
                  : Theme.of(ctx).colorScheme.onSurfaceVariant,
            ),
            title: Text(
              yearStart == null
                  ? fmtMonth(m)
                  : yearLabel(yearStartOf(m, yearStart), yearStart),
            ),
            selected: isCurrent(m),
            selectedColor: accentTextColor(ctx),
            onTap: () => Navigator.pop(ctx, m),
          ),
      ],
    ),
  );
}
