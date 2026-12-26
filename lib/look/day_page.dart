import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../providers/finance_provider.dart';
import '../screens/add_transaction_sheet.dart';
import '../services/safe_to_spend.dart';
import '../utils/format.dart';
import '../widgets/reminder_editor_dialog.dart';
import '../widgets/spending_heatmap.dart' show HeatmapChoice;
import 'look_colors.dart';
import 'look_parts.dart';
import 'payment_row.dart';

/// Opens [day], as its cell on the month's grid shows it.
void openLookDay(
  BuildContext context,
  DateTime day, {
  required DateTime now,
  List<DueBill> bills = const [],
  bool ahead = false,
  HeatmapChoice? choice,
}) => openLookPage(
  context,
  'day $day',
  (_) => LookDayPage(
    now: now,
    day: day,
    bills: bills,
    ahead: ahead,
    choice: choice,
  ),
);

/// One day of the month: what it cost, large, its payments, the bills due
/// on it, and a payment to add there, or a reminder on a day still [ahead].
/// With a [choice] of the heatmap, only its rows.
class LookDayPage extends StatelessWidget {
  final DateTime day;
  final List<DueBill> bills;
  final bool ahead;
  final HeatmapChoice? choice;

  /// The heatmap's own today, as it opened the page.
  final DateTime now;

  const LookDayPage({
    super.key,
    required this.now,
    required this.day,
    required this.bills,
    required this.ahead,
    required this.choice,
  });

  @override
  Widget build(BuildContext context) {
    final look = LookColors.of(context);
    final finance = context.watch<FinanceProvider>();
    final rows = finance.expensesOnDay(day, only: choice?.filter);
    final total = rows.fold(0.0, (s, t) => s + finance.netSpendOf(t));
    return LookPage(
      title: fmtDayHeading(day),
      dock: [
        ahead
            ? LookButton(
                'Set a reminder',
                main: true,
                onTap: () {
                  final navigator = Navigator.of(context)..pop();
                  showReminderEditor(navigator.context, onDate: day);
                },
              )
            : LookButton(
                'Add an expense on this day',
                main: true,
                onTap: () => showAddTransactionSheet(
                  context,
                  prefill: TxPrefill(
                    categoryId: choice?.filter.categoryId ?? 'other_expense',
                    date: day,
                  ),
                ),
              ),
      ],
      body: ListView(
        padding: const EdgeInsets.only(bottom: 24),
        children: [
          if (!ahead || total > 0)
            LookFigure(
              art: LookArt.system,
              figure: fmtMoneyWhole(total),
              sub: choice == null
                  ? 'spent on this day'
                  : 'on ${choice!.label} on this day',
            ),
          const SizedBox(height: 10),
          for (final t in rows)
            LookPaymentRow(key: ValueKey(t.id), tx: t, showDate: false),
          if (bills.isNotEmpty)
            LookSection(
              title: 'Due',
              children: [
                for (final (b, reminder) in bills.map(
                  (b) => (
                    b,
                    finance.reminders
                        .where((r) => r.id == b.reminderId)
                        .firstOrNull,
                  ),
                ))
                  LookLine(
                    title: b.label,
                    leading: Icon(Icons.event_outlined, color: look.mute),
                    // A reminder saved with no amount comes with 0.
                    trailing: b.amount == 0
                        ? null
                        : Text(
                            fmtMoneyWhole(b.amount),
                            style: TextStyle(
                              fontSize: 17,
                              fontWeight: FontWeight.w600,
                              color: look.ink,
                            ),
                          ),
                    // A reminder's row opens its actions; a detected
                    // payment's stays plain.
                    onTap: reminder == null
                        ? null
                        : () {
                            final navigator = Navigator.of(context)..pop();
                            // Paying off while an earlier date of it is still
                            // owed, as on the Ahead tab.
                            showReminderActions(
                              navigator.context,
                              reminder,
                              b.due,
                              earlierOwed: reminderEarlierOwed(
                                reminder,
                                b.due,
                                now,
                              ),
                            );
                          },
                  ),
              ],
            )
          else if (ahead)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: kLookSide),
              child: Text(
                'Nothing due on this day',
                style: TextStyle(fontSize: 16, color: look.mute),
              ),
            ),
        ],
      ),
    );
  }
}
