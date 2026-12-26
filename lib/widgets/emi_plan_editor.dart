import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../look/look_colors.dart' show isNewLook;
import '../look/look_parts.dart';
import '../models/account.dart';
import '../models/emi_plan.dart';
import '../providers/finance_provider.dart';
import '../utils/app_theme.dart';
import '../utils/dates.dart';
import '../utils/format.dart';
import 'dispose_scope.dart';
import 'editor_sheet.dart';
import 'info_tip.dart';
import 'link_pill.dart';
import 'undo_snackbar.dart';

/// What an EMI plan is, in one sentence: the Card EMI tip's first.
const kEmiWhatItIs =
    'An EMI (equated monthly instalment) repays a card purchase in equal '
    'monthly parts.';

/// How the app counts a card EMI, for the editor's Amount field, the
/// card's EMI plans heading and Cockpit's EMIs tab.
const kEmiTip = _emiTip;
const _emiTip = InfoTip(
  title: 'Card EMI',
  message:
      '$kEmiWhatItIs The bank blocks the whole amount against the card on '
      'the day you buy, then bills a part of it each month with its '
      'interest, the processing fee on the first bill, and GST on the '
      'interest and the fee. Only what is billed counts as owed on the card '
      'and in net balance. Not billed yet is the part of the purchase price '
      'still to come; each bill adds its own interest and GST. The bills are '
      "worked out from the rate and can differ from the bank's statement by "
      'a few rupees. Closed the EMI early? Delete the plan: its whole '
      'remaining amount is owed again.',
);

/// The parts of the card tile's line about its EMI not billed yet:
/// "EMI not billed yet ₹83,001.75", then "11 months left" for one plan or
/// "2 plans" for more. Null when nothing is left out of what the card owes.
List<String>? cardEmiFacts(FinanceProvider finance, Account card) {
  final emi = finance.cardEmiUnbilled(card);
  if (emi == null || emi < 0.005) return null;
  final plans = finance.activeEmiPlans(card);
  final String tail;
  if (plans.length == 1) {
    final left = plans.single.monthsLeft(finance.figuresNow);
    tail = '$left month${left == 1 ? '' : 's'} left';
  } else {
    tail = '${plans.length} plans';
  }
  return ['EMI not billed yet ${fmtMoney(emi)}', tail];
}

/// Every active EMI plan on an open credit card, its outstanding known or
/// not, with its next bill (the first dated after today), soonest first:
/// the Ahead tab's Card EMIs line and Cockpit's EMIs tab.
List<({Account card, EmiPlan plan, EmiBill next})> openCardEmiPlans(
  FinanceProvider finance,
) {
  final now = finance.figuresNow;
  final today = DateTime(now.year, now.month, now.day);
  return [
    for (final a in finance.openAccounts)
      if (a.isCard)
        for (final p in finance.activeEmiPlans(a))
          (
            card: a,
            plan: p,
            next: p.bills.firstWhere((b) => b.date.isAfter(today)),
          ),
  ]..sort((x, y) => x.next.date.compareTo(y.next.date));
}

/// The Card EMIs line: "2 plans · next bill 20 Dec ₹4,301", the soonest
/// bill's whole total; "next bills" and their sum when several plans bill
/// that day.
String cardEmisLine(List<({Account card, EmiPlan plan, EmiBill next})> plans) {
  final n = plans.length;
  final day = plans.first.next.date;
  final bills = [
    for (final e in plans)
      if (e.next.date == day) e.next,
  ];
  final total = bills.fold(0.0, (s, b) => s + b.total);
  return '$n ${n == 1 ? 'plan' : 'plans'} · next '
      '${bills.length == 1 ? 'bill' : 'bills'} '
      '${fmtDateCompact(day)} ${fmtMoneyWhole(total)}';
}

/// The open card's line under Outstanding while an EMI plan is active:
/// "₹90,000.00 in all with EMI not billed yet", the whole outstanding the
/// bar and Available read. Null when there is none to tell, or when
/// [cardEmiCappedLine] applies instead.
String? cardEmiWholeLine(FinanceProvider finance, Account card) {
  final whole = finance.accountOutstanding(card);
  if (whole == null || finance.cardEmiPlansUnbilled(card) < 0.005) {
    return null;
  }
  if (finance.cardEmiAboveOutstanding(card)) return null;
  return '${fmtMoney(whole)} in all with EMI not billed yet';
}

/// The note in its place when the plans' amount not billed is above the
/// outstanding as it was typed or stated
/// ([FinanceProvider.cardEmiAboveOutstanding]): most likely typed without
/// the EMI. The first figure is that stated one, the "in all" the user
/// gave: the rows since can lift the running figure above the EMI while
/// the typed one stays below it. Null otherwise.
String? cardEmiCappedLine(FinanceProvider finance, Account card) {
  final source = finance.cardSourceOutstanding(card);
  if (source == null || !finance.cardEmiAboveOutstanding(card)) return null;
  return 'The ${fmtMoney(source)} set for this card is lower than its '
      '${fmtMoney(finance.cardEmiBeforeSource(card))} EMI not billed yet. '
      'If you typed it without the EMI, add it in Set outstanding.';
}

/// The first bill date a new plan starts on: the card's first statement
/// date after [purchase], else one month after it (a day past the month's
/// end on its last day).
DateTime emiDefaultFirstBill(Account card, DateTime purchase) {
  final y = purchase.year;
  final m = purchase.month;
  final stmt = card.statementDay;
  if (stmt != null) {
    return nextMonthlyOccurrence(stmt, DateTime(y, m, purchase.day + 1));
  }
  return DateTime(y, m + 1, purchase.day.clamp(1, daysInMonth(y, m + 1)));
}

/// "₹8,123 + GST on interest" ("₹8,123 a month + GST on interest" with
/// [aMonth]): the instalment, and GST on top when there is interest to
/// charge it on.
String emiMonthlyText(EmiPlan plan, {bool aMonth = false}) {
  final each = '${fmtMoneyWhole(plan.emi)}${aMonth ? ' a month' : ''}';
  return plan.ratePct > 0 && plan.gstPct > 0 ? '$each + GST on interest' : each;
}

/// Where a plan stands on [now], as parts for [FactLines]: "8 of 12
/// months left", "₹61,477.75 not billed yet"; "All 12 months billed"; or
/// before its first bill "Last bill 26 Oct 2027".
List<String> emiStatusFacts(EmiPlan plan, DateTime now) {
  final billed = plan.billed(now);
  if (billed == 0) return ['Last bill ${fmtDate(plan.lastBill)}'];
  final left = plan.months - billed;
  if (left == 0) return ['All ${plan.months} months billed'];
  return [
    '$left of ${plan.months} months left',
    '${fmtMoney(plan.unbilled(now))} not billed yet',
  ];
}

/// "Added Test phone EMI charges ₹1,562.32" for one row, "Added 3 entries
/// from card EMIs" for more, with Remove: as Add it for me reminders
/// announce their rows. A removed row is not added again.
void showEmiChargesToast(
  ScaffoldMessengerState messenger,
  FinanceProvider finance,
  List<String> ids,
) {
  if (ids.isEmpty) return;
  final wanted = ids.toSet();
  final rows = [
    for (final t in finance.transactions)
      if (wanted.contains(t.id)) t,
  ];
  showAppToastOn(
    messenger,
    rows.length == 1
        ? 'Added ${rows.single.payee} ${fmtMoney(rows.single.amount)}'
        : 'Added ${ids.length} entries from card EMIs',
    tone: AppToastTone.success,
    icon: Icons.event_repeat,
    actionLabel: 'Remove',
    onAction: () => finance.deleteTransactions(ids),
    duration: const Duration(seconds: 6),
  );
}

/// [facts] joined by " · " on one line when they fit it, else one fact a
/// line, so no line ends on a dot.
class FactLines extends StatelessWidget {
  final List<String> facts;
  final TextStyle? style;

  const FactLines(this.facts, {super.key, this.style});

  @override
  Widget build(BuildContext context) {
    final joined = facts.join(' · ');
    return LayoutBuilder(
      builder: (context, constraints) {
        final painter = TextPainter(
          text: TextSpan(
            text: joined,
            style: DefaultTextStyle.of(context).style.merge(style),
          ),
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
          maxLines: 1,
        )..layout(maxWidth: constraints.maxWidth);
        final fits = !painter.didExceedMaxLines;
        painter.dispose();
        if (fits || facts.length == 1) return Text(joined, style: style);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [for (final f in facts) Text(f, style: style)],
        );
      },
    );
  }
}

/// A label on the left and its amount on the right, every amount ending on
/// the same edge.
class _FigureRow extends StatelessWidget {
  final String label;
  final String amount;
  final bool bold;

  const _FigureRow(this.label, this.amount, {this.bold = false});

  @override
  Widget build(BuildContext context) {
    final style = TextStyle(fontWeight: bold ? FontWeight.w700 : null);
    // Side by side while both fit; on a narrow screen the amount takes the
    // next line, still ending at the right edge, rather than squeezing the
    // label.
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final base = DefaultTextStyle.of(context).style.merge(style);
          double widthOf(String s) {
            final painter = TextPainter(
              text: TextSpan(text: s, style: base),
              textDirection: Directionality.of(context),
              textScaler: MediaQuery.textScalerOf(context),
              maxLines: 1,
            )..layout();
            final w = painter.width;
            painter.dispose();
            return w;
          }

          final fits =
              widthOf(label) + 12 + widthOf(amount) <= constraints.maxWidth;
          if (fits) {
            return Row(
              children: [
                Expanded(child: Text(label, style: style)),
                const SizedBox(width: 12),
                Text(amount, style: style),
              ],
            );
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(label, style: style),
              Text(amount, style: style, textAlign: TextAlign.end),
            ],
          );
        },
      ),
    );
  }
}

/// The card's active EMI plans on its open tile, its outstanding known or
/// not: each opens its editor.
class EmiPlansSection extends StatelessWidget {
  final Account card;

  const EmiPlansSection({super.key, required this.card});

  @override
  Widget build(BuildContext context) {
    final finance = context.watch<FinanceProvider>();
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final muted = TextStyle(color: scheme.onSurfaceVariant, fontSize: 12);
    final now = finance.figuresNow;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        InfoLabel(
          // The tip title's dotted underline, which the heading style
          // would otherwise drop.
          label: Text(
            'EMI plans',
            style: text.titleSmall?.copyWith(
              decoration: TextDecoration.underline,
              decorationStyle: TextDecorationStyle.dotted,
              decorationColor: scheme.onSurfaceVariant,
            ),
          ),
          tip: _emiTip,
        ),
        for (final p in finance.activeEmiPlans(card))
          InkWell(
            key: ValueKey('emi-plan-${p.id}'),
            borderRadius: BorderRadius.circular(AppRadius.control),
            onTap: () => showEmiPlanEditor(context, card: card, existing: p),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 48),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            p.label.trim().isEmpty ? 'EMI' : p.label.trim(),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          FactLines([
                            emiMonthlyText(p, aMonth: true),
                            '${p.monthsLeft(now)} of ${p.months} months left',
                          ], style: muted),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Text(
                          fmtMoney(p.unbilled(now)),
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                        Text('not billed yet', style: muted),
                      ],
                    ),
                    Icon(
                      Icons.chevron_right,
                      size: 18,
                      color: scheme.onSurfaceVariant,
                    ),
                  ],
                ),
              ),
            ),
          ),
        const SizedBox(height: 4),
        LinkPill(
          label: 'Add EMI plan',
          onTap: () => showEmiPlanEditor(context, card: card),
        ),
      ],
    );
  }
}

/// Create or edit sheet for an EMI plan on [card]: What was bought,
/// Amount, Months and Interest a year, Processing fee and GST, First bill
/// on, then what the plan comes to, worked out as it is typed, with every
/// bill a tap away. A new plan takes [label], [amount] and [sourceTxId]
/// from the purchase row it is made from, and its first bill date from
/// [purchaseDate] ([emiDefaultFirstBill]). A first bill in the past sets up
/// an EMI already running. Editing, ⋮ deletes it with Undo. A save
/// records any charges due today ([FinanceProvider.postDueEmiCharges]).
/// Toasts go to [messenger], the caller's own by default. Returns whether
/// the plan was saved or deleted.
Future<bool> showEmiPlanEditor(
  BuildContext context, {
  required Account card,
  EmiPlan? existing,
  String? label,
  double? amount,
  DateTime? purchaseDate,
  String? sourceTxId,
  ScaffoldMessengerState? messenger,
}) async {
  final finance = context.read<FinanceProvider>();
  final toasts = messenger ?? ScaffoldMessenger.of(context);
  final now = finance.figuresNow;
  final today = DateTime(now.year, now.month, now.day);
  String field(double? v) => v == null ? '' : fmtFieldNumber(v);
  final labelCtrl = TextEditingController(text: existing?.label ?? label ?? '');
  final amountCtrl = TextEditingController(
    text: field(existing?.principal ?? amount),
  );
  final monthsCtrl = TextEditingController(
    text: existing == null ? '' : '${existing.months}',
  );
  final rateCtrl = TextEditingController(text: field(existing?.ratePct));
  // No fee is a blank field, not a typed 0.
  final feeCtrl = TextEditingController(
    text: existing == null || existing.fee == 0 ? '' : field(existing.fee),
  );
  final gstCtrl = TextEditingController(
    text: field(existing?.gstPct ?? EmiPlan.defaultGstPct),
  );
  var firstBill =
      existing?.firstBill ?? emiDefaultFirstBill(card, purchaseDate ?? now);
  var deleteRequested = false;
  EmiPlan? saved;

  Object fields() => (
    labelCtrl.text.trim(),
    amountCtrl.text.trim(),
    monthsCtrl.text.trim(),
    rateCtrl.text.trim(),
    feeCtrl.text.trim(),
    gstCtrl.text.trim(),
    firstBill,
  );
  final opened = fields();

  /// [t] read as a number from [min] (exclusive when [above]) to [max].
  double? number(String t, double min, double max, {bool above = false}) {
    final v = parseAmount(t.trim());
    if (v == null || v > max) return null;
    return (above ? v > min : v >= min) ? v : null;
  }

  int? monthsOf(String t) {
    final v = int.tryParse(t.trim());
    return v != null && v >= EmiPlan.minMonths && v <= EmiPlan.maxMonths
        ? v
        : null;
  }

  const helper = 'For an EMI already running, pick the date of its first bill.';

  await showEditorSheet<void>(
    context,
    page: true,
    builder: (ctx) => DisposeScope(
      disposables: [
        labelCtrl,
        amountCtrl,
        monthsCtrl,
        rateCtrl,
        feeCtrl,
        gstCtrl,
      ],
      child: StatefulBuilder(
        builder: (ctx, setState) {
          final theme = Theme.of(ctx);
          final scheme = theme.colorScheme;
          final muted = theme.textTheme.bodyMedium?.copyWith(
            color: scheme.onSurfaceVariant,
          );
          final principal = number(
            amountCtrl.text,
            0,
            EmiPlan.maxAmount,
            above: true,
          );
          final months = monthsOf(monthsCtrl.text);
          final rate = number(rateCtrl.text, 0, EmiPlan.maxRatePct);
          // No fee typed is no fee.
          final fee = feeCtrl.text.trim().isEmpty
              ? 0.0
              : number(feeCtrl.text, 0, EmiPlan.maxAmount);
          final gst = number(gstCtrl.text, 0, EmiPlan.maxGstPct);
          bool bad(TextEditingController c, Object? v) =>
              c.text.trim().isNotEmpty && v == null;
          final amountTyped = parseAmount(amountCtrl.text.trim());
          final String? amountError = !bad(amountCtrl, principal)
              ? null
              : amountTyped != null && amountTyped > EmiPlan.maxAmount
              ? 'Enter a smaller amount'
              : 'Enter a positive number';
          final anyBad =
              bad(amountCtrl, principal) ||
              bad(monthsCtrl, months) ||
              bad(rateCtrl, rate) ||
              bad(feeCtrl, fee) ||
              bad(gstCtrl, gst);
          // A field in red is named first, so Save is never grey without a
          // reason.
          final String? reason = anyBad
              ? 'Fix the field marked in red'
              : labelCtrl.text.trim().isEmpty
              ? 'Enter what was bought'
              : amountCtrl.text.trim().isEmpty
              ? 'Enter the amount'
              : monthsCtrl.text.trim().isEmpty
              ? 'Enter the months'
              : rateCtrl.text.trim().isEmpty
              ? 'Enter the interest a year, 0 if none'
              : gstCtrl.text.trim().isEmpty
              ? 'Enter the GST'
              : null;
          final draft =
              principal == null ||
                  months == null ||
                  rate == null ||
                  fee == null ||
                  gst == null
              ? null
              : EmiPlan(
                  id: existing?.id ?? '',
                  label: labelCtrl.text.trim(),
                  principal: principal,
                  months: months,
                  ratePct: rate,
                  fee: fee,
                  gstPct: gst,
                  firstBill: firstBill,
                  // An existing plan keeps its own source, none included.
                  sourceTxId: existing != null
                      ? existing.sourceTxId
                      : sourceTxId,
                  // Edits never change the setup day; the charged date is
                  // read again at save.
                  setupDay: existing?.setupDay ?? today,
                );
          final page = isEditorPage(ctx);
          // Stacked at large text and on a narrow phone, where half a row
          // cuts the labels, as the reminder editor does.
          final stacked =
              MediaQuery.textScalerOf(ctx).scale(1) > 1.3 ||
              MediaQuery.sizeOf(ctx).width < 360 ||
              // The new look's page measures them: 16 at each side of it and
              // of a field.
              page &&
                  ['Interest a year', 'Processing fee'].any(
                    (label) =>
                        lookTextSize(
                          ctx,
                          label,
                          Theme.of(ctx).textTheme.bodyLarge!,
                        ).width >
                        (MediaQuery.sizeOf(ctx).width - 40) / 2 - 32,
                  );
          Widget pair(Widget a, Widget b) => stacked
              ? Column(children: [a, const SizedBox(height: 16), b])
              : Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(child: a),
                    const SizedBox(width: 8),
                    Expanded(child: b),
                  ],
                );

          Future<void> pickDate() async {
            final picked = await showDatePicker(
              context: ctx,
              initialDate: firstBill,
              // Back far enough for an EMI already running, and always
              // holding the plan's own date.
              firstDate: DateTime(math.min(now.year - 6, firstBill.year)),
              lastDate: DateTime(
                math.max(now.year + 5, firstBill.year),
                12,
                31,
              ),
            );
            if (picked == null || !ctx.mounted) return;
            setState(() => firstBill = picked);
          }

          return EditorSheetBody(
            title: existing != null
                ? 'Edit EMI plan'
                : page
                ? 'New EMI'
                : 'New EMI plan',
            menu: existing == null
                ? null
                : [
                    PopupMenuItem(
                      value: 'delete',
                      child: Text(
                        'Delete EMI plan',
                        style: TextStyle(color: scheme.error),
                      ),
                    ),
                  ],
            menuTooltip: 'EMI plan actions',
            // The plan then goes with Undo, once the sheet is closed.
            onMenu: (_) {
              deleteRequested = true;
              Navigator.pop(ctx);
            },
            footerLabel: existing == null ? 'Create' : 'Save',
            footerReason: reason,
            onSave: reason == null && draft != null
                ? () {
                    saved = draft;
                    Navigator.pop(ctx);
                  }
                : null,
            dirty: fields() != opened,
            children: [
              Text(card.displayName, style: muted),
              const SizedBox(height: 12),
              TextField(
                key: const ValueKey('emi-label'),
                controller: labelCtrl,
                autofocus: existing == null && labelCtrl.text.isEmpty,
                textCapitalization: TextCapitalization.sentences,
                textInputAction: TextInputAction.next,
                decoration: const InputDecoration(
                  labelText: 'What was bought',
                  hintText: 'e.g. Phone, Fridge',
                ),
                onChanged: (_) => setState(() {}),
              ),
              const SizedBox(height: 16),
              TextField(
                key: const ValueKey('emi-amount'),
                controller: amountCtrl,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                textInputAction: TextInputAction.next,
                decoration: InputDecoration(
                  labelText: 'Amount',
                  prefixText: '₹ ',
                  suffixIcon: _emiTip,
                  errorText: amountError,
                  errorMaxLines: 2,
                ),
                onChanged: (_) => setState(() {}),
              ),
              const SizedBox(height: 16),
              pair(
                TextField(
                  key: const ValueKey('emi-months'),
                  controller: monthsCtrl,
                  keyboardType: TextInputType.number,
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                  textInputAction: TextInputAction.next,
                  decoration: InputDecoration(
                    labelText: 'Months',
                    errorText: bad(monthsCtrl, months)
                        ? 'Enter 2 till 60 months'
                        : null,
                    errorMaxLines: 2,
                  ),
                  onChanged: (_) => setState(() {}),
                ),
                TextField(
                  key: const ValueKey('emi-rate'),
                  controller: rateCtrl,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  textInputAction: TextInputAction.next,
                  decoration: InputDecoration(
                    labelText: 'Interest a year',
                    suffixText: '%',
                    errorText: bad(rateCtrl, rate) ? 'Enter 0 till 60' : null,
                    errorMaxLines: 2,
                  ),
                  onChanged: (_) => setState(() {}),
                ),
              ),
              const SizedBox(height: 16),
              pair(
                TextField(
                  key: const ValueKey('emi-fee'),
                  controller: feeCtrl,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  textInputAction: TextInputAction.next,
                  decoration: InputDecoration(
                    labelText: page
                        ? 'Processing fee'
                        : 'Processing fee (optional)',
                    helperText: page ? 'If there was one' : null,
                    prefixText: '₹ ',
                    errorText: bad(feeCtrl, fee)
                        ? 'Enter 0 or more, or leave it blank'
                        : null,
                    errorMaxLines: 2,
                  ),
                  onChanged: (_) => setState(() {}),
                ),
                TextField(
                  key: const ValueKey('emi-gst'),
                  controller: gstCtrl,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  textInputAction: TextInputAction.done,
                  decoration: InputDecoration(
                    labelText: 'GST',
                    suffixText: '%',
                    // A hint only while the figure differs from it.
                    helperText: gst == EmiPlan.defaultGstPct
                        ? null
                        : 'Usually 18%',
                    errorText: bad(gstCtrl, gst) ? 'Enter 0 till 40' : null,
                    errorMaxLines: 2,
                  ),
                  onChanged: (_) => setState(() {}),
                ),
              ),
              const SizedBox(height: 16),
              // One button for a screen reader, its helper included: the
              // field's label, value and icon would otherwise read as
              // three parts.
              Semantics(
                button: true,
                label: 'First bill on, ${fmtDate(firstBill)}. $helper',
                excludeSemantics: true,
                onTap: pickDate,
                child: InkWell(
                  key: const ValueKey('emi-first-bill'),
                  borderRadius: BorderRadius.circular(AppRadius.control),
                  onTap: pickDate,
                  child: InputDecorator(
                    decoration: const InputDecoration(
                      labelText: 'First bill on',
                      helperText: helper,
                      helperMaxLines: 2,
                      suffixIcon: Icon(Icons.calendar_today, size: 18),
                    ),
                    child: Text(fmtDate(firstBill), maxLines: 1),
                  ),
                ),
              ),
              if (draft != null) ...[
                const SizedBox(height: 16),
                _FigureRow('Each month', emiMonthlyText(draft)),
                _FigureRow(
                  'First bill',
                  fmtMoneyWhole(draft.bills.first.total),
                ),
                _FigureRow(
                  'Interest, fee and GST in all',
                  fmtMoneyWhole(draft.bills.fold(0.0, (s, b) => s + b.charges)),
                ),
                const SizedBox(height: 6),
                FactLines(
                  emiStatusFacts(draft, now),
                  key: const ValueKey('emi-summary'),
                  style: muted,
                ),
                const SizedBox(height: 6),
                Text(
                  existing == null && firstBill.isBefore(today)
                      ? "The app adds each bill's interest, fee and GST as "
                            'spending on its bill date. Bills before today '
                            'are not added.'
                      : "The app adds each bill's interest, fee and GST as "
                            'spending on its bill date, from today on.',
                  style: muted,
                ),
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: TextButton.icon(
                    key: const ValueKey('emi-every-bill'),
                    style: flushTextButtonStyle,
                    onPressed: () => showEmiBillsSheet(ctx, draft, now: now),
                    icon: const Icon(Icons.receipt_long_outlined, size: 18),
                    label: const Text('See every bill'),
                  ),
                ),
              ],
            ],
          );
        },
      ),
    ),
  );
  final plan = saved;
  if (plan != null) {
    // The charged date as stored now: a run may have landed while the sheet
    // was open, and the editor never writes it.
    final stored = existing == null
        ? null
        : finance.emiPlanById(existing.id)?.plan ?? existing;
    await finance.saveEmiPlan(
      card.id,
      EmiPlan(
        id: existing?.id ?? finance.newEmiPlanId(),
        label: plan.label,
        principal: plan.principal,
        months: plan.months,
        ratePct: plan.ratePct,
        fee: plan.fee,
        gstPct: plan.gstPct,
        firstBill: plan.firstBill,
        sourceTxId: plan.sourceTxId,
        chargedThrough: stored?.chargedThrough,
        setupDay: plan.setupDay,
      ),
    );
    // A bill dated today is recorded at once.
    if (finance.loadWarnings.isEmpty) {
      showEmiChargesToast(
        toasts,
        finance,
        await finance.postDueEmiCharges(now),
      );
    }
    return true;
  }
  if (deleteRequested && existing != null) {
    await deleteEmiPlanWithUndo(finance, toasts, card.id, existing.id);
    return true;
  }
  return false;
}

/// Every bill of [plan]: date and total, what the total is made of, and
/// what is left to bill after it; bills on or before [now] say Billed.
/// Then the totals.
Future<void> showEmiBillsSheet(
  BuildContext context,
  EmiPlan plan, {
  required DateTime now,
}) {
  final today = DateTime(now.year, now.month, now.day);
  double sum(double Function(EmiBill) of) =>
      plan.bills.fold(0.0, (s, b) => s + of(b));
  // The split the charges row's note uses: the fee on its own, GST as the
  // bill's whole GST.
  List<String> madeOf(EmiBill b) => [
    'EMI ${fmtMoneyWhole(b.emi)} '
        '(interest ${fmtMoneyWhole(b.interest)})',
    'GST ${fmtMoneyWhole(b.gst)}',
    if (b.fee > 0) 'fee ${fmtMoneyWhole(b.fee)}',
  ];
  final totals = [
    ('Purchase', plan.principal),
    ('Interest', sum((b) => b.interest)),
    ('Processing fee', plan.fee),
    ('GST', sum((b) => b.gst)),
    ('Cost in all', sum((b) => b.total)),
  ];
  if (isNewLook(context)) {
    return Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => LookPage(
          title: 'Every bill',
          body: ListView(
            padding: const EdgeInsets.fromLTRB(kLookSide, 0, kLookSide, 24),
            children: [
              if (plan.label.trim().isNotEmpty) LookNote(plan.label.trim()),
              for (final b in plan.bills)
                LookMoneyLine(
                  key: ValueKey('emi-bill-${b.number}'),
                  title: b.date.isAfter(today)
                      ? fmtDate(b.date)
                      : '${fmtDate(b.date)}, billed',
                  sub:
                      '${madeOf(b).join(', ')}\n'
                      'Not billed after this ${fmtMoneyWhole(b.balanceAfter)}',
                  figure: fmtMoneyWhole(b.total),
                ),
              const SizedBox(height: 18),
              const LookHeading(title: 'In all'),
              for (final (label, value) in totals)
                LookMoneyLine(title: label, figure: fmtMoneyWhole(value)),
            ],
          ),
        ),
      ),
    );
  }
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (ctx) {
      final theme = Theme.of(ctx);
      final scheme = theme.colorScheme;
      final muted = theme.textTheme.bodySmall?.copyWith(
        color: scheme.onSurfaceVariant,
      );
      return DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.85,
        maxChildSize: 1,
        builder: (ctx, scroll) => ListView(
          controller: scroll,
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
          children: [
            Text('Every bill', style: theme.textTheme.titleLarge),
            if (plan.label.trim().isNotEmpty)
              Text(plan.label.trim(), style: muted),
            const SizedBox(height: 12),
            for (final b in plan.bills)
              Padding(
                key: ValueKey('emi-bill-${b.number}'),
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Text(
                          fmtDate(b.date),
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                        if (!b.date.isAfter(today)) ...[
                          const SizedBox(width: 8),
                          // An outlined tag, plain text: no colour on
                          // colour.
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 1,
                            ),
                            decoration: BoxDecoration(
                              border: Border.all(color: scheme.outline),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text('Billed', style: muted),
                          ),
                        ],
                        const Spacer(),
                        Text(
                          fmtMoneyWhole(b.total),
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                      ],
                    ),
                    Text(joinFacts(madeOf(b)), style: muted),
                    Text(
                      'Not billed after this ${fmtMoneyWhole(b.balanceAfter)}',
                      style: muted,
                    ),
                  ],
                ),
              ),
            const Divider(height: 24),
            for (final (i, (label, value)) in totals.indexed)
              _FigureRow(
                label,
                fmtMoneyWhole(value),
                bold: i == totals.length - 1,
              ),
          ],
        ),
      );
    },
  );
}

/// Deletes plan [planId] from card [cardId] and offers Undo on
/// [messenger], which puts it back where it was in the card's list, with
/// its count of bills dealt with. The rows it recorded stay.
Future<void> deleteEmiPlanWithUndo(
  FinanceProvider finance,
  ScaffoldMessengerState messenger,
  String cardId,
  String planId,
) async {
  final gone = await finance.deleteEmiPlan(cardId, planId);
  if (gone == null) return;
  final name = gone.plan.label.trim();
  showUndoSnackBarOn(
    messenger,
    name.isEmpty ? 'Deleted EMI plan' : 'Deleted EMI plan "$name"',
    () => finance.saveEmiPlan(cardId, gone.plan, index: gone.index),
    icon: Icons.delete_outline,
    tone: AppToastTone.removal,
  );
}
