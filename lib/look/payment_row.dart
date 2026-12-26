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

/// The category on a payment's row: a tap opens the tiles. An outlined button
/// while it is a guess or still to pick, quiet words with an arrow after.
class CategoryButton extends StatelessWidget {
  final Tx tx;
  final String name;

  /// False while rows are being chosen: a tap there chooses the row.
  final bool active;

  const CategoryButton({
    super.key,
    required this.tx,
    required this.name,
    this.active = true,
  });

  static bool asks(Tx tx) =>
      tx.categoryGuessed || isToSortCategory(tx.categoryId);

  @override
  Widget build(BuildContext context) {
    final label = tx.category.label;
    void move() => moveToCategory(context, tx, name);
    final spoken = 'Category $label, change for $name';
    final button = asks(tx)
        ? LookChip(
            shortCategoryName(tx.category),
            outlined: true,
            spoken: spoken,
            onTap: move,
          )
        : LookArrowWords(
            label,
            spoken: active ? spoken : null,
            onTap: active ? move : null,
          );
    return active
        ? button
        : Semantics(
            label: label,
            excludeSemantics: true,
            child: IgnorePointer(child: button),
          );
  }
}

/// One payment in the new look: its category's mark, who it went to, the
/// category and everything else a row can say, and at the right the amount
/// alone. When it was and from which account is on the payment's own page; a
/// row to review says both, beside its answers.
class LookPaymentRow extends StatelessWidget {
  final Tx tx;
  final bool selectionMode;
  final bool selected;
  final VoidCallback? onToggleSelect;

  /// The day, where none stands above the row.
  final bool showDate;

  /// Why a search found it.
  final String? matchNote;

  /// A review row's own answers, in place of the category.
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
    final trailing = this.trailing;
    final share = facts.share;
    final more = [
      if (showDate && trailing == null) fmtDayHeading(tx.date),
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
    final small = TextStyle(fontSize: 14, height: 1.3, color: look.mute);
    final mark = CategoryMark(
      tx.category,
      checked: selectionMode ? selected : null,
      icon: facts.refundFor != null ? Icons.undo : null,
    );
    final name = Row(
      spacing: 6,
      children: [
        if (tx.unseen) StatusDot(color: look.ink, size: 8),
        Flexible(
          child: LookWords(
            facts.title,
            maxLines: 2,
            style: TextStyle(
              fontSize: 17,
              height: kLookLine,
              fontWeight: FontWeight.w500,
              color: look.ink,
            ),
          ),
        ),
      ],
    );
    final figure = FittedBox(
      fit: BoxFit.scaleDown,
      child: Text(
        '${tx.type == TxType.income ? '+' : '−'}'
        '${fmtMoneyTidy(tx.amount)}',
        maxLines: 1,
        style: TextStyle(
          fontSize: 17,
          height: kLookLine,
          fontWeight: FontWeight.w600,
          color: color,
          decoration: facts.struck ? TextDecoration.lineThrough : null,
          decorationColor: color,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      ),
    );
    final said = more.isEmpty
        ? null
        : LookWords(
            more,
            maxLines: 12,
            style: small,
            keep: [for (final t in tx.tags) '# $t'],
            // TalkBack would read each "#" as "number".
            spoken: more.replaceAll('# ', 'tag '),
          );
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
            decoration: BoxDecoration(
              border: Border(bottom: BorderSide(color: look.thin)),
            ),
            child: trailing == null
                ? LookFigureRow(
                    mark: mark,
                    name: name,
                    figure: figure,
                    // A linked refund stands for its purchase, whose category
                    // counts.
                    button: withCategory && facts.refundFor == null
                        ? CategoryButton(
                            tx: tx,
                            name: facts.title,
                            active: !selectionMode,
                          )
                        : null,
                    chip: CategoryButton.asks(tx),
                    more: said,
                    moreWide: said == null
                        ? 0
                        : lookTextSize(context, more, small).width + 1,
                    large: MediaQuery.textScalerOf(context).scale(16) > 21,
                  )
                : LookTwoLines(
                    mark: mark,
                    name: name,
                    figure: figure,
                    sub: LookWords(_when(context), maxLines: 12, style: small),
                    // Its place is kept while rows are being chosen: no row
                    // moves under the finger that holds one.
                    button: Visibility(
                      visible: !selectionMode,
                      maintainState: true,
                      maintainAnimation: true,
                      maintainSize: true,
                      child: trailing,
                    ),
                    more: said,
                  ),
          ),
        ),
      ),
    );
  }

  /// When it was and from which account.
  String _when(BuildContext context) => [
    if (showDate)
      fmtDateCompact(tx.date)
    else if (tx.date.hour != 0 || tx.date.minute != 0)
      fmtTime(tx.date),
    ?context.select<FinanceProvider, String?>(
      (f) => f.accountForKey(tx.acctKey)?.displayName,
    ),
  ].join(', ');
}
