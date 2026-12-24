import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/favourite.dart';
import '../providers/finance_provider.dart';
import '../services/sms_parser.dart';
import '../utils/format.dart';
import '../utils/text_scale.dart';
import 'dispose_scope.dart';
import 'editor_sheet.dart';
import 'info_tip.dart';
import 'one_field_dialog.dart';

/// Asks [f]'s name and amount under [title]; an empty amount is typed each
/// time.
/// Completes with the favourite to save, or null when cancelled.
Future<Favourite?> showFavouriteDialog(
  BuildContext context,
  Favourite f, {
  required String title,
}) async {
  final finance = context.read<FinanceProvider>();
  final amountCtrl = TextEditingController(
    text: f.amount == null ? '' : fmtFieldNumber(f.amount!),
  );
  String? problem() {
    final text = amountCtrl.text.trim();
    if (text.isEmpty) return null;
    final v = parseAmount(text);
    if (v == null || v < 0.01) return 'Enter an amount, or leave it empty';
    // A backup holding a larger one could not be restored.
    return v > SmsTxnParser.maxAmount ? 'That amount is too large' : null;
  }

  double? amount;
  final name = await showOneFieldDialog(
    context,
    title: title,
    label: 'Name',
    tip: const InfoTip(
      title: 'Favourites',
      message:
          'A favourite is a button above a new entry. A tap fills in its '
          'category, payee, account, tags, note and amount; nothing is saved '
          'until you tap Add.',
    ),
    keyboard: TextInputType.text,
    capitalization: TextCapitalization.sentences,
    initial: f.name,
    requireChange: false,
    problem: (t) {
      final name = t.trim().toLowerCase();
      if (name.isEmpty) return 'Enter a name';
      return finance.favourites.any(
            (o) => o.id != f.id && o.name.toLowerCase() == name,
          )
          ? 'That name is taken'
          : null;
    },
    readyToSave: (_) {
      if (problem() != null) return false;
      amount = parseAmount(amountCtrl.text);
      return true;
    },
    below: (_) => DisposeScope(
      disposables: [amountCtrl],
      child: Padding(
        padding: const EdgeInsets.only(top: 16),
        child: ListenableBuilder(
          listenable: amountCtrl,
          builder: (context, _) => TextField(
            controller: amountCtrl,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: InputDecoration(
              labelText: 'Amount',
              prefixText: '₹ ',
              helperText: amountCtrl.text.trim().isEmpty
                  ? 'Leave empty to type it each time'
                  : null,
              errorText: problem(),
            ),
          ),
        ),
      ),
    ),
  );
  if (name == null) return null;
  return f.copyWith(
    name: name.trim(),
    amount: amount,
    clearAmount: amount == null,
  );
}

/// The favourites, each with Edit and Delete.
Future<void> showFavouritesSheet(BuildContext context) =>
    showEditorSheet<void>(context, builder: (_) => const _FavouritesList());

class _FavouritesList extends StatelessWidget {
  const _FavouritesList();

  Future<void> _edit(BuildContext context, Favourite f) async {
    final finance = context.read<FinanceProvider>();
    final edited = await showFavouriteDialog(
      context,
      f,
      title: 'Edit favourite',
    );
    if (edited != null) await finance.saveFavourite(edited);
  }

  Future<void> _delete(BuildContext context, Favourite f) async {
    final finance = context.read<FinanceProvider>();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete favourite'),
        content: Text('Removes "${f.name}". No payment changes.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(ctx).colorScheme.error,
              foregroundColor: Theme.of(ctx).colorScheme.onError,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (ok == true) await finance.deleteFavourite(f.id);
  }

  /// A tap edits. Above [kLargeTextScale] the menu sits under the text, as
  /// on a saved filter's row.
  Widget _row(BuildContext context, Favourite f) {
    final theme = Theme.of(context);
    final large = isLargeTextScale(context);
    final text = Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            f.name,
            maxLines: large ? 3 : 2,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodyLarge,
          ),
          Text(
            '${f.category.label} · '
            '${f.amount == null ? 'Amount typed each time' : fmtMoneyTidy(f.amount!)}',
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
    final menu = PopupMenuButton<VoidCallback>(
      tooltip: 'Favourite actions',
      icon: const Icon(Icons.more_vert),
      onSelected: (run) => run(),
      itemBuilder: (_) => [
        PopupMenuItem(
          value: () => _edit(context, f),
          child: const Text('Edit'),
        ),
        PopupMenuItem(
          value: () => _delete(context, f),
          child: const Text('Delete'),
        ),
      ],
    );
    return Semantics(
      button: true,
      child: InkWell(
        key: ValueKey('favourite-row-${f.id}'),
        onTap: () => _edit(context, f),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: large
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    text,
                    Align(
                      alignment: AlignmentDirectional.centerEnd,
                      child: menu,
                    ),
                  ],
                )
              : Row(
                  children: [
                    Expanded(child: text),
                    menu,
                  ],
                ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final favourites = context.watch<FinanceProvider>().favourites;
    return EditorSheetBody(
      title: 'Favourites',
      footerLabel: 'Done',
      onSave: () => Navigator.pop(context),
      children: [
        if (favourites.isEmpty)
          Text(
            'No favourites. Open a payment and pick Save as favourite from '
            'its ⋮ menu.',
            style: Theme.of(context).textTheme.bodyMedium,
          ),
        for (final f in favourites) _row(context, f),
      ],
    );
  }
}
