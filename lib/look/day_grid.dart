import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../providers/finance_provider.dart';
import '../services/safe_to_spend.dart';
import '../utils/contrast.dart';
import '../utils/format.dart';
import '../widgets/spending_heatmap.dart';
import 'day_page.dart';
import 'look_charts.dart';
import 'look_colors.dart';
import 'look_part.dart';
import 'look_parts.dart';
import 'space_dress.dart';

const _weekdays = [
  'Monday',
  'Tuesday',
  'Wednesday',
  'Thursday',
  'Friday',
  'Saturday',
  'Sunday',
];

/// The month day by day, each shaded by what it cost, and what each weekday
/// usually costs: the Spending heatmap's figures, clock and choice.
class LookDayGrid extends StatelessWidget {
  final DateTime month;

  /// Still to pay this month, none on any other.
  final List<DueBill> bills;

  /// What it counts, as [heatmapChoice] reads it.
  final String? filter;
  final ValueChanged<String?> onFilter;

  const LookDayGrid({
    super.key,
    required this.month,
    required this.bills,
    required this.filter,
    required this.onFilter,
  });

  @override
  Widget build(BuildContext context) {
    final look = LookColors.of(context);
    final finance = context.watch<FinanceProvider>();
    final choice = heatmapChoice(finance, filter);
    final byDay = finance.expenseByDayInMonth(month, only: choice?.filter);
    final most = byDay.values.fold(0.0, math.max);
    final days = DateTime(month.year, month.month + 1, 0).day;
    final leading = DateTime(month.year, month.month).weekday - 1;
    final now = heatmapClock();
    final today = DateTime(now.year, now.month, now.day);
    final average = finance.avgExpenseByWeekday(only: choice?.filter);
    final top = average.fold(0.0, math.max);
    final small = TextStyle(fontSize: 14, color: look.mute);

    Color shade(double share) =>
        Color.lerp(look.panel, kLookViolet, 0.25 + 0.75 * share)!;

    Widget cell(int day) {
      final date = DateTime(month.year, month.month, day);
      final spent = byDay[day] ?? 0;
      final due = [
        for (final b in bills)
          if (DateUtils.isSameDay(b.due, date)) b,
      ];
      final ahead = date.isAfter(today);
      // A day gone by with nothing on it has nothing to show.
      final open = spent == 0 && due.isEmpty && !ahead
          ? null
          : () => openLookDay(
              context,
              date,
              now: now,
              bills: due,
              ahead: ahead,
              choice: choice,
            );
      final share = most <= 0 ? 0.0 : (spent / most).clamp(0.0, 1.0);
      // A day still to come has no star and no ring yet.
      final picture = look.isSpace && (spent != 0 || !ahead)
          ? spaceDayPicture(context, share: share)
          : null;
      final fill = spent == 0 ? look.panel : shade(share);
      final ink = picture != null
          ? look.ink
          : spent == 0
          ? look.mute
          : contrastRatio(fill, kBlockInk) >= contrastRatio(fill, look.ink)
          ? kBlockInk
          : look.ink;
      return Semantics(
        container: true,
        button: open != null,
        label: [
          '$day ${fmtMonth(month)}',
          if (spent != 0) 'spent ${fmtMoneyWhole(spent)}',
          if (due.isNotEmpty)
            '${due.length} ${due.length == 1 ? 'bill' : 'bills'} due',
        ].join(', '),
        onTap: open,
        excludeSemantics: true,
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: open,
          child: Padding(
            padding: const EdgeInsets.all(2),
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: picture != null || (ahead && spent == 0) ? null : fill,
                borderRadius: BorderRadius.circular(look.isSpace ? 16 : 8),
                border: date == today
                    ? Border.all(color: look.ink, width: 2)
                    : ahead && spent == 0 && !look.isSpace
                    ? Border.all(color: look.thin)
                    : null,
              ),
              child: lookDayWords(
                picture,
                Padding(
                  padding: const EdgeInsets.all(3),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          '$day',
                          style: TextStyle(
                            fontSize: 14,
                            height: kLookLine,
                            fontWeight: FontWeight.w600,
                            color: ink,
                          ),
                        ),
                        if (spent != 0)
                          Text(
                            fmtMoneyCompact(spent),
                            maxLines: 1,
                            style: TextStyle(
                              fontSize: 11,
                              height: kLookLine,
                              color: ink,
                            ),
                          ),
                        if (due.isNotEmpty)
                          Container(
                            width: 6,
                            height: 6,
                            margin: const EdgeInsets.only(top: 2),
                            decoration: BoxDecoration(
                              color: spent == 0 ? look.ink : ink,
                              shape: BoxShape.circle,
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
      );
    }

    final busiest = average.indexOf(top);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        LookSection(
          children: [
            Row(
              children: [
                Flexible(
                  child: LookChip(
                    choice?.label ?? 'All spending',
                    spoken:
                        'Days show '
                        '${choice?.label.replaceFirst('# ', 'tag ') ?? 'all spending'}'
                        ', change',
                    leading: choice?.color == null
                        ? null
                        : CircleAvatar(
                            radius: 6,
                            backgroundColor: blockColor(choice!.color!),
                          ),
                    onTap: () => pickHeatmapFilter(
                      context,
                      choice: choice,
                      onPick: onFilter,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
        Padding(
          // The gaps are inside the cells: each is as wide a tap as fits.
          padding: const EdgeInsets.fromLTRB(
            kLookSide / 2,
            10,
            kLookSide / 2,
            0,
          ),
          child: LayoutBuilder(
            builder: (context, box) => Column(
              children: [
                Row(
                  children: [
                    for (final d in _weekdays)
                      Expanded(
                        child: Text(
                          d[0],
                          textAlign: TextAlign.center,
                          style: small,
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 4),
                for (var from = 1 - leading; from <= days; from += 7)
                  Row(
                    children: [
                      for (var day = from; day < from + 7; day++)
                        SizedBox(
                          width: box.maxWidth / 7,
                          height: math.max(48, box.maxWidth / 7),
                          child: day < 1 || day > days ? null : cell(day),
                        ),
                    ],
                  ),
                const SizedBox(height: 8),
                ExcludeSemantics(
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    spacing: 4,
                    children: [
                      Text('Less', style: small),
                      for (final share in const [0.0, 0.5, 1.0])
                        Container(
                          width: 14,
                          height: 14,
                          decoration: look.isSpace
                              ? null
                              : BoxDecoration(
                                  color: shade(share),
                                  borderRadius: BorderRadius.circular(4),
                                ),
                          child: look.isSpace
                              ? spaceDayPicture(context, share: share)
                              : null,
                        ),
                      Text('More', style: small),
                      const SizedBox(width: 4),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        if (top > 0)
          LookPart(
            id: 'weekday',
            title: 'By weekday',
            sub: 'Busiest on ${_weekdays[busiest]}s',
            children: (_) => [
              LookSection(
                children: [
                  LookNote(
                    choice == null
                        ? 'Average per weekday, all history.'
                        : 'Average per weekday on ${choice.name}, all history.',
                  ),
                ],
              ),
              LookColumns(height: 80, [
                for (final (i, v) in average.indexed)
                  LookColumn(
                    label: _weekdays[i].substring(0, 3),
                    figure: fmtMoneyCompact(v),
                    value: v,
                    spoken: '${_weekdays[i]}, ${fmtMoneyWhole(v)} on average',
                  ),
              ]),
            ],
          ),
      ],
    );
  }
}
