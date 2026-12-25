import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../look/look_colors.dart' show watchNewLook;
import '../look/look_parts.dart';
import '../look/look_sheets.dart';
import '../providers/finance_provider.dart';
import '../providers/settings_provider.dart';
import '../screens/add_transaction_sheet.dart';
import '../services/balance_gap.dart';
import '../utils/format.dart';
import 'editor_sheet.dart';
import 'info_tip.dart';
import 'undo_snackbar.dart';

/// The missing payment check's open gaps, newest first. Call where a widget
/// builds: it follows the ledger and the ignored ones.
List<BalanceGap> watchBalanceGaps(BuildContext context) {
  context.select<SettingsProvider, int>((s) => s.ignoredGaps.length);
  return context.watch<FinanceProvider>().balanceGaps(
    ignored: context.read<SettingsProvider>().ignoredGaps,
  );
}

/// A gap in one line: its card's heading.
String balanceGapTitle(BalanceGap gap) => gap.isOut
    ? '${fmtMoneyTidy(gap.amount)} not accounted for'
    : '${fmtMoneyTidy(gap.amount)} more than expected';

/// The Overview's missing payment notice: the newest of [gaps], and See all
/// when there are more. Empty with none.
class BalanceGapNotice extends StatelessWidget {
  final List<BalanceGap> gaps;
  const BalanceGapNotice(this.gaps, {super.key});

  @override
  Widget build(BuildContext context) {
    if (gaps.isEmpty) return const SizedBox.shrink();
    return _GapCard(
      gap: gaps.first,
      all: gaps.length == 1 ? null : gaps.length,
    );
  }
}

/// Every open gap, a card each. It stays open once the last is answered:
/// that one's Undo shows on it.
Future<void> showGapsSheet(BuildContext context) => showEditorSheet<void>(
  context,
  page: true,
  builder: (_) => Builder(
    builder: (context) {
      final gaps = watchBalanceGaps(context);
      return EditorSheetBody(
        title: 'Missing payments',
        footerLabel: 'Done',
        onSave: () => Navigator.pop(context),
        children: [
          if (gaps.isEmpty)
            Text(
              'Nothing left to check.',
              style: Theme.of(context).textTheme.bodyMedium,
            ),
          for (final g in gaps)
            _GapCard(key: ValueKey(g.key), gap: g, margin: EdgeInsets.zero),
        ],
      );
    },
  ),
);

/// One gap: the amount, where and when, Add it and Ignore. Its toasts show
/// on the nearest messenger: the page's, or the sheet's own.
class _GapCard extends StatelessWidget {
  final BalanceGap gap;

  /// How many there are, for the button that lists them.
  final int? all;

  /// Null is a Card's own, as the notices beside it have.
  final EdgeInsets? margin;
  const _GapCard({super.key, required this.gap, this.all, this.margin});

  static const _tip =
      'Two alerts from this bank state balances that the '
      'payments between them do not add up to. A payment '
      'you deleted, or whose amount you changed, shows '
      'here too. One you entered twice does not. Only '
      'banks whose SMS states a balance are checked, for '
      'the last 30 days. Turn it off from ';

  void _add(BuildContext context) {
    final messenger = ScaffoldMessenger.of(context);
    showAddTransactionSheet(
      context,
      income: !gap.isOut,
      prefill: TxPrefill(
        amount: gap.amount,
        accountId: gap.accountId,
        exactDate: gap.addAt,
      ),
      onUndoable: (message, undo, {required icon, required tone}) =>
          showUndoSnackBarOn(messenger, message, undo, icon: icon, tone: tone),
    );
  }

  void _ignore(BuildContext context) {
    final settings = context.read<SettingsProvider>();
    settings.setGapIgnored(gap.key, true);
    showUndoSnackBar(
      context,
      '${fmtMoneyTidy(gap.amount)} ignored',
      () => settings.setGapIgnored(gap.key, false),
      icon: Icons.visibility_off_outlined,
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final account = context
        .read<FinanceProvider>()
        .accountById(gap.accountId)
        ?.displayName;
    // "18 Dec" and "10:00 AM" each stay on one line.
    String whole(String words) =>
        words.replaceAll(' ', '\u{00A0}').replaceAll(',\u{00A0}', ', ');
    final from = whole(fmtDateCompact(gap.start));
    final till = whole(fmtDateCompact(gap.end));
    final when = from == till
        ? 'on $from'
        : DateUtils.isSameDay(gap.start, gap.end)
        ? 'between $from and ${whole(fmtTime(gap.end))}'
        : 'between $from and $till';
    final what =
        '${account ?? 'Bank'}, $when. The bank\'s balance is '
        '${gap.isOut ? 'lower' : 'higher'} than the payments here '
        'add up to.';
    if (watchNewLook(context)) {
      return LookNotice(
        title: balanceGapTitle(gap),
        text: what,
        buttons: [
          LookButton('Add it', main: true, onTap: () => _add(context)),
          LookButton(
            'Ignore',
            onTap: () {
              // The card goes, and what is under it moves up.
              holdTaps(Navigator.of(context));
              _ignore(context);
            },
          ),
          if (all case final n?)
            LookButton('See all $n', onTap: () => showGapsSheet(context)),
        ],
        children: const [
          LookFold(
            title: 'How this is found',
            text: '${_tip}Edit on the account\'s page.',
          ),
        ],
      );
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Card(
        margin: margin,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 4, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 14, right: 8),
                    child: Icon(Icons.rule, size: 20, color: scheme.primary),
                  ),
                  Expanded(
                    child: Padding(
                      // Level with the 48dp tip; more lines grow downwards.
                      padding: const EdgeInsets.only(top: 12, bottom: 4),
                      child: Text(
                        balanceGapTitle(gap),
                        style: text.titleMedium,
                      ),
                    ),
                  ),
                  const InfoTipTarget(
                    size: 48,
                    child: InfoTip(
                      title: 'Missing payment check',
                      message: '${_tip}More on the account.',
                    ),
                  ),
                ],
              ),
              Padding(
                padding: const EdgeInsets.only(right: 12),
                child: Text(
                  what,
                  style: text.bodyMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Padding(
                padding: const EdgeInsets.only(right: 12),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FilledButton(
                      onPressed: () => _add(context),
                      child: const Text('Add it'),
                    ),
                    OutlinedButton(
                      onPressed: () => _ignore(context),
                      child: const Text('Ignore'),
                    ),
                    if (all case final n?)
                      TextButton(
                        onPressed: () => showGapsSheet(context),
                        child: Text('See all ($n)'),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
