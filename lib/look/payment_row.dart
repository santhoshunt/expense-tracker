import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/transaction.dart';
import '../providers/finance_provider.dart';
import '../screens/add_transaction_sheet.dart';
import '../utils/format.dart';
import '../utils/money_colors.dart';
import '../widgets/status_dot.dart';
import '../widgets/transaction_tile.dart' show TxRowFacts, txPeopleLine;
import '../widgets/undo_snackbar.dart';
import 'look_colors.dart';
import 'look_parts.dart';

/// Files the rows [ids] under [categoryId] and answers with how many moved
/// and the rows as they were, the other leg of every transfer pair with
/// them: a move that breaks a pair unlinks both, so Undo needs both. Null
/// when a linked refund stops it, which a toast has then said. [looked] as
/// in [FinanceProvider.setCategoryForMany].
Future<({int changed, List<Tx> before})?> fileUnder(
  BuildContext context,
  FinanceProvider finance,
  Set<String> ids,
  String categoryId, {
  bool looked = false,
}) async {
  final all = [...finance.transactions, ...finance.pendingTransactions];
  final rows = [
    for (final t in all)
      if (ids.contains(t.id)) t,
  ];
  if (rows.any((t) => finance.refundStopsMove(t, categoryId))) {
    showAppToast(context, kRefundStopsPaidBack);
    return null;
  }
  final pairIds = {for (final t in rows) ?t.pairId};
  final before = [
    ...rows,
    if (pairIds.isNotEmpty)
      for (final t in all)
        if (!ids.contains(t.id) && pairIds.contains(t.pairId)) t,
  ];
  final changed = await finance.setCategoryForMany(
    ids,
    categoryId,
    looked: looked,
  );
  return (changed: changed, before: before);
}

/// The categories [t] can be moved to in one tap, in the order set in
/// Settings. Not money borrowed, repaid or paid back: those need a name,
/// which the payment's own page asks for.
List<TxCategory> categoriesForRow(BuildContext context, Tx t) =>
    orderedCategories(context, [
      for (final c in allCategories)
        if (c.id == t.categoryId
            ? !isToSortCategory(c.id)
            : !kPersonCategoryIds.contains(c.id) &&
                  (t.splitId == null
                      ? c.type == t.type && !isToSortCategory(c.id)
                      : isSplitPartCategory(c, t.type)))
          c,
    ]);

/// Asks where [t], called [name], goes, as tiles, and moves it with Undo.
Future<void> moveToCategory(BuildContext context, Tx t, String name) async {
  final finance = context.read<FinanceProvider>();
  final picked = await pickCategoryTile(
    context,
    title: 'Move $name to',
    categories: categoriesForRow(context, t),
    selected: t.categoryId,
  );
  if (picked == null || !context.mounted) return;
  // Its own category again answers a guess: it stands, and was looked at.
  if (picked.id == t.categoryId) {
    if (t.categoryGuessed) await finance.confirmGuess(t.id);
    return finance.markSeen(t.id);
  }
  final messenger = ScaffoldMessenger.of(context);
  final moved = await fileUnder(
    context,
    finance,
    {t.id},
    picked.id,
    looked: true,
  );
  if (moved == null || moved.changed == 0) return;
  showAppToastOn(
    messenger,
    'Moved to ${picked.label}',
    tone: AppToastTone.change,
    icon: picked.icon,
    duration: const Duration(seconds: 5),
    actionLabel: 'Undo',
    onAction: () => finance.restoreEditedTransactions(moved.before),
  );
}

/// The category on a payment's row: a tap opens the tiles. Outlined while
/// the category is a guess or still to pick.
class CategoryButton extends StatelessWidget {
  final Tx tx;
  final String name;

  const CategoryButton({super.key, required this.tx, required this.name});

  @override
  Widget build(BuildContext context) => LookChip(
    shortCategoryName(tx.category),
    outlined: tx.categoryGuessed || isToSortCategory(tx.categoryId),
    spoken: 'Category ${tx.category.label}, change for $name',
    onTap: () => moveToCategory(context, tx, name),
  );
}

/// One payment in the new look: its category's mark, who it went to, when
/// and from where, everything else a row can say on a line below, the
/// category as a button, and the amount.
class LookPaymentRow extends StatelessWidget {
  final Tx tx;
  final bool selectionMode;
  final bool selected;
  final VoidCallback? onToggleSelect;

  /// The date with the time, where no day stands above the row.
  final bool showDate;

  /// Why a search found it.
  final String? matchNote;

  /// In place of the category button: a review row's own answers.
  final Widget? trailing;
  final bool withCategory;

  /// The amount in the plain text colour: a suspected spam's may be no
  /// money at all.
  final bool plainAmount;
  final VoidCallback? onTap;

  const LookPaymentRow({
    super.key,
    required this.tx,
    this.selectionMode = false,
    this.selected = false,
    this.onToggleSelect,
    this.showDate = true,
    this.matchNote,
    this.trailing,
    this.withCategory = true,
    this.plainAmount = false,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final look = LookColors.of(context);
    final facts = TxRowFacts.of(context, tx);
    final account = context.select<FinanceProvider, String?>(
      (f) => f.accountForKey(tx.acctKey)?.displayName,
    );
    final midnight = tx.date.hour == 0 && tx.date.minute == 0;
    final sub = [
      if (showDate)
        fmtDateCompact(tx.date)
      else if (!midnight)
        fmtTime(tx.date),
      ?account,
    ].join(', ');
    final share = facts.share;
    final more = [
      ?matchNote,
      if (tx.unseen) 'New',
      if (tx.categoryGuessed) 'Category guessed',
      ?facts.note,
      if (facts.splitLabel case final part?) 'Part $part',
      if (tx.pairId != null) 'Paired transfer',
      if (share != null) 'Your share ${fmtMoneyTidy(share)}',
      ?facts.refundLine,
      if (!facts.counted) 'Not counted',
      if (tx.countIn != null && facts.counted)
        'Counts in ${fmtDateCompact(tx.countIn!)}',
      ?txPeopleLine(context, tx),
      if (tx.tags.isNotEmpty) tx.tags.map((t) => '# $t').join('  '),
    ].join(' · ');
    final color = facts.struck
        ? look.mute
        : plainAmount
        ? look.ink
        : moneyColor(
            context,
            type: tx.type,
            transfer: isTransferCategory(tx.categoryId),
            counted: facts.counted,
          );
    final small = TextStyle(fontSize: 14, color: look.mute);

    final title = Row(
      spacing: 6,
      children: [
        if (tx.unseen) StatusDot(color: look.ink, size: 8),
        Flexible(
          child: Text(
            facts.title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 17,
              fontWeight: FontWeight.w500,
              color: look.ink,
            ),
          ),
        ),
      ],
    );
    final amount = Text(
      '${tx.type == TxType.income ? '+' : '−'}${fmtMoneyTidy(tx.amount)}',
      maxLines: 1,
      style: TextStyle(
        fontSize: 17,
        fontWeight: FontWeight.w600,
        color: color,
        decoration: facts.struck ? TextDecoration.lineThrough : null,
        decorationColor: color,
        fontFeatures: const [FontFeature.tabularFigures()],
      ),
    );
    final below = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (sub.isNotEmpty)
          Text(sub, maxLines: 3, overflow: TextOverflow.ellipsis, style: small),
        if (more.isNotEmpty)
          Text(
            more,
            // TalkBack would read each "#" as "number".
            semanticsLabel: more.replaceAll('# ', 'tag '),
            maxLines: 4,
            overflow: TextOverflow.ellipsis,
            style: small,
          ),
      ],
    );
    // A linked refund stands for its purchase, whose category counts.
    final button = selectionMode
        ? null
        : trailing ??
              (withCategory && facts.refundFor == null
                  ? CategoryButton(tx: tx, name: facts.title)
                  : null);

    return Semantics(
      selected: selectionMode ? selected : null,
      onLongPressHint: onToggleSelect == null ? null : 'select',
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          onTap: selectionMode
              ? onToggleSelect
              : onTap ?? () => showAddTransactionSheet(context, existing: tx),
          onLongPress: onToggleSelect,
          child: Container(
            margin: const EdgeInsets.symmetric(horizontal: kLookSide),
            constraints: const BoxConstraints(minHeight: 64),
            padding: const EdgeInsets.symmetric(vertical: 7),
            decoration: BoxDecoration(
              border: Border(bottom: BorderSide(color: look.thin)),
            ),
            child: LayoutBuilder(
              builder: (context, box) {
                final scale = MediaQuery.textScalerOf(context).scale(16) / 16;
                final mark = CategoryMark(
                  tx.category,
                  checked: selectionMode ? selected : null,
                  icon: facts.refundFor != null ? Icons.undo : null,
                );
                final figure = ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: box.maxWidth * 0.4),
                  child: FittedBox(fit: BoxFit.scaleDown, child: amount),
                );
                // One line while the name keeps some room beside the button
                // and the amount. Narrower, the name and amount share a
                // line and the button stands under the amount; with large
                // text it goes under the words.
                if (box.maxWidth >=
                    (button == null ? 220 : 320) * math.max(1, scale)) {
                  return Row(
                    spacing: 10,
                    children: [
                      mark,
                      Expanded(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [title, below],
                        ),
                      ),
                      if (button != null)
                        ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 116),
                          child: button,
                        ),
                      figure,
                    ],
                  );
                }
                final under = scale > 1.3;
                return Row(
                  spacing: 10,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 3),
                      child: mark,
                    ),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(
                            spacing: 8,
                            children: [
                              Expanded(child: title),
                              figure,
                            ],
                          ),
                          Row(
                            spacing: 8,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(child: below),
                              if (button != null && !under)
                                ConstrainedBox(
                                  constraints: const BoxConstraints(
                                    maxWidth: 116,
                                  ),
                                  child: button,
                                ),
                            ],
                          ),
                          if (button != null && under)
                            Align(
                              alignment: AlignmentDirectional.centerStart,
                              child: button,
                            ),
                        ],
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}
