import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../look/look_colors.dart' show watchNewLook;
import '../look/look_parts.dart';
import '../look/look_sheets.dart';
import '../models/account.dart';
import '../providers/finance_provider.dart';
import '../providers/settings_provider.dart';
import '../screens/accounts_screen.dart' show showCreditLimitDialog;
import '../utils/format.dart';
import 'undo_snackbar.dart';

/// The cards whose entered limit is lower than their alerts allow. Call where
/// a widget builds: it follows the ledger and the ones answered.
List<Account> watchLowLimits(BuildContext context) {
  context.select<SettingsProvider, int>((s) => s.ignoredGaps.length);
  return context.watch<FinanceProvider>().cardLimitsTooLow(
    ignored: context.read<SettingsProvider>().ignoredGaps,
  );
}

/// A low limit in one line: its card's heading.
String lowLimitTitle(Account card) => 'Check the limit of ${card.displayName}';

/// A limit entered too low makes a card show less owed than it owes, and the
/// balance too high: what proves it, Set the limit, and It's right. Empty
/// with none; the first of several, the next once that is answered.
class CardLimitNotice extends StatelessWidget {
  final List<Account> cards;
  const CardLimitNotice(this.cards, {super.key});

  void _keep(BuildContext context, Account card) {
    final settings = context.read<SettingsProvider>();
    final key = FinanceProvider.cardLimitKey(card);
    settings.setGapIgnored(key, true);
    showUndoSnackBar(
      context,
      'Limit of ${card.displayName} kept',
      () => settings.setGapIgnored(key, false),
      icon: Icons.credit_card,
    );
  }

  @override
  Widget build(BuildContext context) {
    final card = cards.firstOrNull;
    if (card == null) return const SizedBox.shrink();
    final least = context.read<FinanceProvider>().cardLimitAtLeast(card)!;
    final limit = card.creditLimit!;
    final what =
        'Its limit is set to ${fmtMoneyTidy(limit)}, but on '
        '${fmtDateCompact(least.on)} it had ${fmtMoneyTidy(least.amount)} '
        'available. If the limit is too low, the app shows '
        '${fmtMoneyTidy(least.amount - limit)} or more too little owed, and '
        'your balance that much too high. If you paid ahead or the bank '
        "lowered the limit, tap It's right.";
    void set() => showCreditLimitDialog(context, card);
    if (watchNewLook(context)) {
      return LookNotice(
        title: lowLimitTitle(card),
        text: what,
        buttons: [
          LookButton('Set the limit', main: true, onTap: set),
          LookButton(
            "It's right",
            onTap: () {
              // The card goes, and what is under it moves up.
              holdTaps(Navigator.of(context));
              _keep(context, card);
            },
          ),
        ],
      );
    }
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(lowLimitTitle(card), style: theme.textTheme.titleMedium),
              const SizedBox(height: 8),
              Text(
                what,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton(
                    onPressed: set,
                    child: const Text('Set the limit'),
                  ),
                  OutlinedButton(
                    onPressed: () => _keep(context, card),
                    child: const Text("It's right"),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
