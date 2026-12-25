import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../look/day_page.dart';
import '../look/look_colors.dart';
import '../models/heatmap_filter.dart';
import '../models/transaction.dart';
import '../providers/finance_provider.dart';
import '../screens/add_transaction_sheet.dart';
import '../services/safe_to_spend.dart';
import '../utils/contrast.dart';
import '../utils/format.dart';
import '../utils/money_colors.dart';
import 'picker_sheet.dart';
import 'reminder_editor_dialog.dart';

/// The clock the heatmap reads today from. Tests pin it; nothing else
/// should.
@visibleForTesting
DateTime Function() heatmapClock = DateTime.now;

/// A heatmap choice as it shows: its filter, its label ("Food & Dining",
/// "# Goa trip"), its bare name ("Goa trip", for running text) and its
/// colour (null for a tag with none).
typedef HeatmapChoice = ({
  HeatmapFilter filter,
  String label,
  String name,
  Color? color,
});

/// The categories the heatmap offers: spending ones, not transfers, not To
/// sort, as the reminder and Set category pickers offer them.
bool heatmapOffers(TxCategory c) =>
    c.type == TxType.expense && !c.isTransfer && !isToSortCategory(c.id);

/// [stored] ([SettingsProvider.heatmapFilter]) as the heatmap shows it, or
/// null for All spending: also when its category is gone or no longer one
/// [heatmapOffers], or no row the heatmap counts carries its tag any more
/// ([FinanceProvider.heatmapTagKeys], the picker's own test).
HeatmapChoice? heatmapChoice(FinanceProvider finance, String? stored) {
  final filter = HeatmapFilter.parse(stored);
  if (filter == null) return null;
  if (filter.categoryId case final id?) {
    final c = allCategories.where((c) => c.id == id).firstOrNull;
    if (c == null || !heatmapOffers(c)) return null;
    return (filter: filter, label: c.label, name: c.label, color: c.color);
  }
  if (!finance.heatmapTagKeys.contains(filter.tag)) return null;
  // The spelling every other place shows.
  final tag = finance.allTags
      .where((u) => tagKey(u.tag) == filter.tag)
      .firstOrNull
      ?.tag;
  if (tag == null) return null;
  return (
    filter: filter,
    label: '# $tag',
    name: tag,
    color: finance.tagColor(tag),
  );
}

/// The tags the heatmap offers: only those it can count
/// ([FinanceProvider.heatmapTagKeys]), in the Tags list's order and
/// spelling. The pill's sheet and the home screen widget's setup list them.
List<TagUse> heatmapOfferedTags(FinanceProvider finance) => [
  for (final u in finance.allTags)
    if (finance.heatmapTagKeys.contains(tagKey(u.tag))) u,
];

/// The line over the grid for a month's spend by day ([byDay]):
/// "₹4,820 on 9 days", or "Nothing spent". The count stays with its word
/// when the line wraps.
String heatmapTotalLine(Map<int, double> byDay) {
  final total = byDay.values.fold(0.0, (s, v) => s + v);
  final days = byDay.values.where((v) => v > 0).length;
  return total > 0
      ? '${fmtMoneyWhole(total)} on $days\u{00A0}${days == 1 ? 'day' : 'days'}'
      : 'Nothing spent';
}

/// The heatmap's choice as a thin, fully rounded outline: the choice's
/// colour dot (none for All spending), its name and a down chevron. Drawn
/// small, tapped in a 44dp tall target.
class _FilterPill extends StatelessWidget {
  final HeatmapChoice? choice;
  final VoidCallback onTap;

  const _FilterPill({required this.choice, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final label = choice?.label ?? 'All spending';
    final dot = choice?.color;
    return Semantics(
      button: true,
      // TalkBack would read the "#" of a tag as "number".
      label: 'Show on the heatmap: ${label.replaceFirst('# ', 'tag ')}',
      excludeSemantics: true,
      onTap: onTap,
      child: InkWell(
        customBorder: const StadiumBorder(),
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 44),
          child: Center(
            widthFactor: 1,
            child: DecoratedBox(
              decoration: ShapeDecoration(
                shape: StadiumBorder(
                  side: BorderSide(color: scheme.outlineVariant),
                ),
              ),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(10, 4, 6, 4),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (dot != null) ...[
                      CircleAvatar(radius: 4, backgroundColor: dot),
                      const SizedBox(width: 6),
                    ],
                    Flexible(
                      child: Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.labelMedium
                            ?.copyWith(color: scheme.onSurface),
                      ),
                    ),
                    const SizedBox(width: 2),
                    Icon(
                      Icons.expand_more,
                      size: 18,
                      color: scheme.onSurfaceVariant,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Calendar heatmap of money-out for one month (which DATES were hot) plus
/// the recurring weekday pattern underneath (which DAYS are usually hot).
/// Day cells tint toward the error colour with spend; tapping a day lists
/// its transactions. Cells show the day's spend, and a dot marks days a
/// bill falls due ([bills]); tapping one lists its payments and its bills.
/// A pill over the grid picks one category or tag ([filter]) to shade by.
/// Hour-of-day is deliberately not shown: midnight is the
/// app's "time unknown" sentinel and would fake a spike.
class SpendingHeatmap extends StatelessWidget {
  final DateTime month;

  /// Unpaid bills to mark, from [billsDue] plus reminders with no amount
  /// (amount 0); the dashboard passes today to the month's end for the
  /// current month and nothing for others. Never filtered.
  final List<DueBill> bills;

  /// The stored choice ([SettingsProvider.heatmapFilter]), read through
  /// [heatmapChoice]; null is All spending.
  final String? filter;

  /// A pick from the pill's sheet, null for All spending.
  final ValueChanged<String?>? onFilterChanged;

  const SpendingHeatmap({
    super.key,
    required this.month,
    this.bills = const [],
    this.filter,
    this.onFilterChanged,
  });

  static const _weekdayLabels = ['M', 'T', 'W', 'T', 'F', 'S', 'S'];
  static const _weekdayNames = [
    'Mon',
    'Tue',
    'Wed',
    'Thu',
    'Fri',
    'Sat',
    'Sun',
  ];

  @override
  Widget build(BuildContext context) {
    final finance = context.watch<FinanceProvider>();
    final scheme = Theme.of(context).colorScheme;
    final choice = heatmapChoice(finance, filter);
    final byDay = finance.expenseByDayInMonth(month, only: choice?.filter);
    final maxDay = byDay.values.fold(0.0, (m, v) => v > m ? v : m);
    final daysInMonth = DateTime(month.year, month.month + 1, 0).day;
    // Column index (0 = Monday) of the month's first day.
    final leading = DateTime(month.year, month.month, 1).weekday - 1;
    final weeks = ((leading + daysInMonth) / 7).ceil();
    final weekdayAvg = finance.avgExpenseByWeekday(only: choice?.filter);
    final maxAvg = weekdayAvg.fold(0.0, (m, v) => v > m ? v : m);
    final billsByDay = <int, List<DueBill>>{};
    for (final b in bills) {
      if (b.due.year != month.year || b.due.month != month.month) continue;
      (billsByDay[b.due.day] ??= []).add(b);
    }

    final now = heatmapClock();
    final today = DateTime(now.year, now.month, now.day);

    Widget dayCell(int day) {
      final spend = byDay[day] ?? 0;
      final dayBills = billsByDay[day] ?? const <DueBill>[];
      final date = DateTime(month.year, month.month, day);
      // A day still ahead opens too, to set a reminder on it; a past day
      // with nothing on it has nothing to show.
      final ahead = date.isAfter(today);
      final VoidCallback? open = spend == 0 && dayBills.isEmpty && !ahead
          ? null
          : () => _showDaySheet(
              context,
              date,
              spend,
              dayBills,
              ahead: ahead,
              choice: choice,
            );
      // A day still to come draws as an outline only, unlike a day gone by
      // with nothing spent; a row dated ahead still shades it.
      final outlined = ahead && spend == 0;
      final intensity = maxDay == 0 ? 0.0 : (spend / maxDay).clamp(0.0, 1.0);
      // Zero-spend days stay neutral; hot days deepen toward the error
      // tint. Once the fill is strong enough that the default text colour
      // would wash out, the date flips to whichever of black/white actually
      // reads on THAT fill — hardcoded white measured 2.4:1 on the hottest
      // dark-mode cell (the fill is exactly scheme.error there).
      final fill = spend == 0
          ? scheme.surfaceContainerHigh
          : Color.lerp(
              scheme.surfaceContainerHigh,
              scheme.error,
              0.25 + 0.75 * intensity,
            )!;
      final textColor = spend == 0
          ? scheme.onSurfaceVariant
          : intensity >= 0.35
          // Opaque black, not onSwatch's black87: the 10sp amount sits on
          // mid-hot fills where 87% black measured 4.2:1, under AA.
          ? (onSwatch(fill).computeLuminance() < 0.5
                ? Colors.black
                : onSwatch(fill))
          : scheme.onSurface;
      return Expanded(
        child: AspectRatio(
          aspectRatio: 1,
          child: Padding(
            padding: const EdgeInsets.all(2),
            child: Semantics(
              label:
                  '$day ${fmtMonth(month)}'
                  '${spend == 0 ? '' : ', spent ${fmtMoney(spend)}'}'
                  '${dayBills.isEmpty ? '' : ', ${dayBills.length} '
                            '${dayBills.length == 1 ? 'bill' : 'bills'} due'}',
              button: open != null,
              // The InkWell's own semantics are excluded with the label's
              // children, so the tap is exposed here for screen readers.
              onTap: open,
              excludeSemantics: true,
              child: InkWell(
                borderRadius: BorderRadius.circular(8),
                onTap: open,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: outlined ? null : fill,
                    borderRadius: BorderRadius.circular(8),
                    // Today in the accent, over a day ahead's outline.
                    border: date == today
                        ? Border.all(color: scheme.primary, width: 1.5)
                        : outlined
                        ? Border.all(color: scheme.outlineVariant)
                        : null,
                  ),
                  // Shrunk, never wrapped: a square about 40dp wide holds
                  // the date, the amount and the bill dot at large fonts.
                  child: Padding(
                    padding: const EdgeInsets.all(2),
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            '$day',
                            style: Theme.of(context).textTheme.labelSmall
                                ?.copyWith(
                                  color: textColor,
                                  fontWeight: spend == 0
                                      ? FontWeight.w400
                                      : FontWeight.w600,
                                ),
                          ),
                          if (spend > 0)
                            Text(
                              fmtMoneyCompact(spend),
                              maxLines: 1,
                              style: Theme.of(context).textTheme.labelSmall
                                  ?.copyWith(color: textColor, fontSize: 10),
                            ),
                          if (dayBills.isNotEmpty)
                            Padding(
                              padding: const EdgeInsets.only(top: 1),
                              child: Container(
                                width: 5,
                                height: 5,
                                decoration: BoxDecoration(
                                  color: textColor,
                                  shape: BoxShape.circle,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    Widget blank() => const Expanded(child: SizedBox.shrink());

    final muted = Theme.of(
      context,
    ).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant);
    // The legend's steps, as the cells shade: no spending, the least, half
    // way, the most.
    final legend = [
      scheme.surfaceContainerHigh,
      for (final t in const [0.25, 0.625, 1.0])
        Color.lerp(scheme.surfaceContainerHigh, scheme.error, t)!,
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // The pill at its own width on the right, up to six tenths of the
        // row; the line takes the rest.
        LayoutBuilder(
          builder: (context, constraints) => Row(
            children: [
              Expanded(
                child: Text(heatmapTotalLine(byDay), style: muted),
              ),
              const SizedBox(width: 8),
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: constraints.maxWidth * 0.6,
                ),
                child: _FilterPill(
                  choice: choice,
                  onTap: () => _pickFilter(context, finance, choice),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            for (final l in _weekdayLabels)
              Expanded(
                child: Center(
                  child: Text(
                    l,
                    style: Theme.of(context).textTheme.labelSmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 4),
        for (var w = 0; w < weeks; w++)
          Row(
            children: [
              for (var col = 0; col < 7; col++)
                switch (w * 7 + col - leading + 1) {
                  final d when d >= 1 && d <= daysInMonth => dayCell(d),
                  _ => blank(),
                },
            ],
          ),
        const SizedBox(height: 8),
        // Muted words beside the swatches, never on one.
        ExcludeSemantics(
          child: Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              Text('Less', style: muted),
              const SizedBox(width: 6),
              for (final (i, c) in legend.indexed)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 2),
                  child: Container(
                    width: 12,
                    height: 12,
                    decoration: BoxDecoration(
                      color: c,
                      borderRadius: BorderRadius.circular(3),
                      // No spending is close to the card itself: outlined
                      // as a day ahead is.
                      border: i == 0
                          ? Border.all(color: scheme.outlineVariant)
                          : null,
                    ),
                  ),
                ),
              const SizedBox(width: 6),
              Text('More', style: muted),
            ],
          ),
        ),
        // No history yet (only bills due): seven empty bars say nothing.
        if (maxAvg > 0) ...[
          const SizedBox(height: 16),
          Text('By weekday', style: Theme.of(context).textTheme.titleSmall),
          const SizedBox(height: 2),
          Text(
            choice == null
                ? 'Average per weekday, all history.'
                : 'Average per weekday on ${choice.name}, all history.',
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const SizedBox(height: 8),
          for (var wd = 0; wd < 7; wd++)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 3),
              child: Row(
                children: [
                  // Both label boxes scale with the text: an unbreakable
                  // "Wed" in a fixed 36px box wraps mid-word ("We"/"d") at
                  // large system font sizes.
                  SizedBox(
                    width: MediaQuery.textScalerOf(context).scale(36),
                    child: Text(
                      _weekdayNames[wd],
                      style: Theme.of(context).textTheme.labelSmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                  Expanded(
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(4),
                      child: LinearProgressIndicator(
                        value: maxAvg == 0 ? 0 : weekdayAvg[wd] / maxAvg,
                        minHeight: 8,
                        color: scheme.error,
                        backgroundColor: scheme.error.withValues(alpha: 0.15),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  SizedBox(
                    width: MediaQuery.textScalerOf(context).scale(64),
                    child: Text(
                      fmtMoneyCompact(weekdayAvg[wd]),
                      textAlign: TextAlign.right,
                      style: Theme.of(context).textTheme.labelSmall,
                    ),
                  ),
                ],
              ),
            ),
        ],
      ],
    );
  }

  /// The pill's sheet: All spending, the spending categories, then the
  /// tags (when there are any), the current choice marked.
  Future<void> _pickFilter(
    BuildContext context,
    FinanceProvider finance,
    HeatmapChoice? choice,
  ) async {
    final tags = heatmapOfferedTags(finance);
    final result = await showPickerSheet<String>(
      context: context,
      title: 'Show on the heatmap',
      items: [
        // The icons' width, so its name lines up with the rest.
        const PickerItem(
          label: 'All spending',
          leading: SizedBox(width: 20),
        ),
        const PickerItem.header('Categories'),
        for (final c in allCategories)
          if (heatmapOffers(c))
            PickerItem(
              value: HeatmapFilter.category(c.id).stored,
              label: c.label,
              leading: Icon(c.icon, color: c.color, size: 20),
            ),
        if (tags.isNotEmpty) ...[
          const PickerItem.header('Tags'),
          for (final u in tags)
            PickerItem(
              value: HeatmapFilter.tag(u.tag).stored,
              label: '# ${u.tag}',
              // Its colour dot, as the Filters sheet shows a tag, in the
              // icons' width so the names line up.
              leading: SizedBox(
                width: 20,
                child: switch (finance.tagColor(u.tag)) {
                  null => null,
                  final c => Center(
                    child: CircleAvatar(radius: 5, backgroundColor: c),
                  ),
                },
              ),
            ),
        ],
      ],
      selected: choice?.filter.stored,
      // All spending is the null-valued row.
      selectedIsSet: choice == null,
    );
    if (result != null) onFilterChanged?.call(result.value);
  }

  /// One day's money-out rows, then the bills due that day; a row tap
  /// opens the normal edit sheet, a reminder's bill its actions. A day
  /// still [ahead] lists its bills, or says none are due, and offers a
  /// one-time reminder on it; a day gone by offers an expense on it. With a
  /// [choice], only its rows, and the expense starts in its category.
  void _showDaySheet(
    BuildContext context,
    DateTime day,
    double total,
    List<DueBill> dayBills, {
    required bool ahead,
    required HeatmapChoice? choice,
  }) {
    if (isNewLook(context)) {
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => LookDayPage(
            now: heatmapClock(),
            day: day,
            bills: dayBills,
            ahead: ahead,
            choice: choice,
          ),
        ),
      );
      return;
    }
    final finance = context.read<FinanceProvider>();
    showModalBottomSheet<void>(
      context: context,
      useSafeArea: true,
      showDragHandle: true,
      // As tall as its rows, up to six tenths of the screen: a day with
      // one line left most of a fixed-height sheet empty.
      isScrollControlled: true,
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * 0.6,
      ),
      builder: (ctx) {
        final rows = finance.expensesOnDay(day, only: choice?.filter);
        // The choice's name kept whole: the title wraps before it, never
        // inside it.
        final what = choice == null
            ? 'spent'
            : 'on ${choice.label.replaceAll(' ', '\u{00A0}')}';
        return SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.only(bottom: 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                  child: Text(
                    total > 0
                        ? '${fmtDate(day)} · ${fmtMoneyWhole(total)} $what'
                        : fmtDate(day),
                    style: Theme.of(ctx).textTheme.titleLarge,
                  ),
                ),
                for (final (t, name) in rows.map(
                  (t) => (t, finance.rowTitleFor(t)),
                ))
                  ListTile(
                    dense: true,
                    leading: Icon(
                      t.category.icon,
                      color: t.category.color,
                      size: 20,
                    ),
                    title: Text(
                      name ?? t.category.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    // The header total counts only the user's own share of a
                    // split bill — say so on the row, or a ₹125 header over a
                    // single −₹500 row doesn't add up (same annotation as the
                    // main transaction tile).
                    // Left out when it would repeat the title (no name).
                    // A refunded purchase counts net in the header, likewise.
                    subtitle: t.isSplit
                        ? Text(
                            '${t.category.label} · your share '
                            '${fmtMoney(t.myShare!)}',
                          )
                        : finance.refundedFor(t) > 0
                        ? Text(
                            '${t.category.label} · '
                            '${fmtMoney(finance.refundedFor(t))} refunded',
                          )
                        : name == null
                        ? null
                        : Text(t.category.label),
                    trailing: Text(
                      '−${fmtMoney(t.amount)}',
                      style: TextStyle(
                        fontWeight: FontWeight.w600,
                        color: moneyColor(ctx, type: TxType.expense),
                      ),
                    ),
                    onTap: () {
                      Navigator.pop(ctx);
                      showAddTransactionSheet(context, existing: t);
                    },
                  ),
                if (dayBills.isNotEmpty) ...[
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 12, 20, 4),
                    child: Text(
                      'Due',
                      style: Theme.of(ctx).textTheme.titleSmall,
                    ),
                  ),
                  for (final (b, reminder) in dayBills.map(
                    (b) => (
                      b,
                      finance.reminders
                          .where((r) => r.id == b.reminderId)
                          .firstOrNull,
                    ),
                  ))
                    ListTile(
                      dense: true,
                      // A reminder's row opens its actions; a detected
                      // payment's stays plain.
                      onTap: reminder == null
                          ? null
                          : () {
                              Navigator.pop(ctx);
                              // Paying off while an earlier date of it is
                              // still owed, as on the Ahead tab.
                              showReminderActions(
                                context,
                                reminder,
                                b.due,
                                earlierOwed: reminderEarlierOwed(
                                  reminder,
                                  b.due,
                                  heatmapClock(),
                                ),
                              );
                            },
                      leading: const Icon(Icons.event_outlined, size: 20),
                      title: Text(
                        b.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      // A reminder saved with no amount comes with 0: no
                      // figure to show. Plain, as every bill amount is on
                      // the Dashboard: it is owed, not yet spent.
                      trailing: b.amount == 0
                          ? null
                          : Text(
                              fmtMoneyWhole(b.amount),
                              style: TextStyle(
                                fontWeight: FontWeight.w600,
                                color: Theme.of(ctx).colorScheme.onSurface,
                              ),
                            ),
                    ),
                ] else if (ahead)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 4, 20, 4),
                    child: Text(
                      'Nothing due on this day',
                      style: Theme.of(ctx).textTheme.bodySmall?.copyWith(
                        color: Theme.of(ctx).colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                if (ahead)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: FilledButton.tonalIcon(
                        icon: const Icon(Icons.add_alert_outlined, size: 18),
                        label: const Text('Set a reminder'),
                        onPressed: () {
                          Navigator.pop(ctx);
                          showReminderEditor(context, onDate: day);
                        },
                      ),
                    ),
                  )
                else
                  // Gone by: a payment missed on the day is added there.
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 8, 20, 0),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton.icon(
                        icon: const Icon(Icons.add),
                        label: const Text('Add an expense on this day'),
                        onPressed: () {
                          Navigator.pop(ctx);
                          showAddTransactionSheet(
                            context,
                            prefill: TxPrefill(
                              categoryId:
                                  choice?.filter.categoryId ?? 'other_expense',
                              date: day,
                            ),
                          );
                        },
                      ),
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}
