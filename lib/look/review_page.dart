part of '../widgets/review_sheet.dart';

// What the new look's review page draws in its own way: a row with its
// answers under it, and the imports that counted without asking. The groups,
// the suggestions and every action are the Classic sheet's.

/// How a waiting row is answered: a tap on a category, its own ringed; or,
/// for a row that may not be a payment of its own, keep it or discard it.
enum _RowAnswers { tiles, fewTiles, keepOrDrop }

extension _LookGroupHeader on _GroupHeader {
  Widget _lookHeader() => Padding(
    padding: const EdgeInsets.fromLTRB(16, 18, 16, 0),
    child: LookHeading(
      title: name,
      trailing: onConfirm == null ? '$count' : '',
      action: onConfirm == null
          ? null
          : LookButton(
              'Confirm $count',
              spoken: 'Confirm $count in $name',
              onTap: onConfirm,
            ),
    ),
  );
}

extension _LookReviewRow on _ReviewRow {
  Widget _lookRow(
    BuildContext context,
    _RowAnswers answers,
    String name,
    String? sameRef,
  ) {
    final tiles = answers != _RowAnswers.keepOrDrop;
    void answer(FutureOr<void> Function() run) => _answerOn(context, run);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        LookPaymentRow(
          tx: tx,
          // With no tiles under it the row says where it would go.
          matchNote: tiles
              ? sameRef
              : [
                  ?sameRef,
                  isToSortCategory(tx.categoryId)
                      ? 'No category yet'
                      : 'Goes under ${tx.category.label}',
                ].join(' · '),
          withCategory: false,
          plainAmount: spam,
          trailing: tiles
              ? LookButton(
                  'Discard',
                  spoken: 'Discard $name',
                  onTap: () => answer(() => _discard(context)),
                )
              // Its answers stand under it; the row still says when it was
              // and from which account.
              : const SizedBox.shrink(),
          // Undo offers made as the payment's page closes go through this
          // page's routing too.
          onTap: () => showAddTransactionSheet(
            context,
            existing: tx,
            onUndoable: offerUndo,
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 14),
          child: tiles
              ? CategoryTiles(
                  categories: _choices(context),
                  selected: isToSortCategory(tx.categoryId)
                      ? null
                      : tx.categoryId,
                  action: 'Save $name as',
                  most: answers == _RowAnswers.fewTiles ? 4 : 8,
                  onMore: () => answer(() async {
                    final picked = await pickCategoryTile(
                      context,
                      title: 'Save $name as',
                      categories: _choices(context),
                      selected: tx.categoryId,
                    );
                    if (picked != null && context.mounted) {
                      await _saveAs(context, picked, name);
                    }
                  }),
                  onPick: (c) => answer(() => _saveAs(context, c, name)),
                )
              : Row(
                  spacing: 6,
                  children: [
                    Expanded(
                      child: LookButton(
                        spam ? 'Discard' : 'Discard this one',
                        spoken: 'Discard $name',
                        onTap: () => answer(() => _discard(context)),
                      ),
                    ),
                    Expanded(
                      child: LookButton(
                        spam ? 'It is a payment' : 'Keep both',
                        spoken: 'Confirm $name',
                        onTap: () => answer(() => _confirm(context)),
                      ),
                    ),
                  ],
                ),
        ),
      ],
    );
  }

  /// The row's own category first, a guess or a rule's answer to agree
  /// with, then the rest of its side.
  List<TxCategory> _choices(BuildContext context) {
    final all = categoriesForRow(context, tx);
    return [
      for (final c in all)
        if (c.id == tx.categoryId) c,
      for (final c in all)
        if (c.id != tx.categoryId) c,
    ];
  }

  /// Files the row under [c] and confirms it, in one Undo with the imports
  /// that counted once it was confirmed.
  Future<void> _saveAs(BuildContext context, TxCategory c, String name) async {
    if (c.id == tx.categoryId) return _confirm(context);
    final finance = context.read<FinanceProvider>();
    final moved = await fileUnder(
      context,
      finance,
      {tx.id},
      c.id,
      looked: true,
    );
    if (moved == null || moved.changed == 0) return;
    final confirming = finance.confirmTransaction(tx.id);
    // Taken before the save is awaited: the next confirm replaces them.
    final released = finance.takeReleased();
    await confirming;
    offerUndo(
      '$name saved as ${c.label}',
      () => finance.restoreEditedTransactions([...moved.before, ...released]),
      icon: c.icon,
      tone: AppToastTone.success,
    );
  }
}

/// The imports that counted at once and nobody has looked at yet, their
/// category one tap from right. A long list opens on its newest.
class _AddedByItself extends StatefulWidget {
  const _AddedByItself();

  @override
  State<_AddedByItself> createState() => _AddedByItselfState();
}

class _AddedByItselfState extends State<_AddedByItself> {
  static const _first = 20;
  bool _all = false;

  @override
  Widget build(BuildContext context) {
    final rows = [
      for (final t in context.watch<FinanceProvider>().transactions)
        if (t.unseen) t,
    ];
    if (rows.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 24, 16, 0),
          child: LookHeading(
            title: 'Added by itself',
            trailing: '${rows.length}',
          ),
        ),
        for (final t in _all ? rows : rows.take(_first)) LookPaymentRow(tx: t),
        if (!_all && rows.length > _first)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
            child: LookButton(
              'Show all ${rows.length}',
              onTap: () => setState(() => _all = true),
            ),
          ),
      ],
    );
  }
}
