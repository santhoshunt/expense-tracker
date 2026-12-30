import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../look/look_colors.dart';
import '../look/look_parts.dart';
import '../look/payment_row.dart';
import '../models/account.dart';
import '../models/transaction.dart';
import '../providers/finance_provider.dart';
import '../providers/settings_provider.dart';
import '../screens/add_transaction_sheet.dart';
import '../screens/app_nav.dart';
import '../services/refund_matching.dart';
import '../services/review_queue.dart';
import '../services/transfer_pairing.dart';
import '../utils/app_theme.dart';
import '../utils/format.dart';
import '../utils/money_colors.dart';
import '../utils/text_scale.dart';
import 'animated_fold.dart';
import 'category_tile_icon.dart';
import 'empty_state.dart';
import 'facts_text.dart';
import 'info_tip.dart';
import 'section_label.dart';
import 'undo_snackbar.dart';

part '../look/review_page.dart';

/// True while a review sheet is open: a second call (a notification tapped
/// twice, the icon and a launch action together) does nothing.
bool _reviewSheetOpen = false;

/// The review sheet: imports waiting for review grouped by why they wait
/// ([HoldReason]), each group under its name and count with its transfer,
/// refund or ATM suggestions first, and suspected spam folded at the
/// bottom. Opened from the message icon on Transactions, the review
/// notification, the This week widget's review count and the weekly digest.
Future<void> showReviewSheet(BuildContext context) async {
  if (_reviewSheetOpen) return;
  _reviewSheetOpen = true;
  // Home's messenger: the toast of an action that empties the sheet goes
  // there, since the sheet's own closes with it.
  final host = ScaffoldMessenger.of(context);
  try {
    if (isNewLook(context)) {
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => _ReviewSheet(host: host, page: true),
        ),
      );
    } else {
      await showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        showDragHandle: true,
        builder: (_) => _ReviewSheet(host: host),
      );
    }
  } catch (_) {
    _reviewSheetOpen = false;
    rethrow;
  }
}

/// How a row or suggestion offers Undo: the sheet picks the messenger.
typedef _OfferUndo =
    void Function(
      String message,
      VoidCallback undo, {
      required IconData icon,
      AppToastTone tone,
    });

/// Runs an answer given anywhere on the sheet ([_ReviewSheetState._answer]).
void _answerOn(BuildContext context, FutureOr<void> Function() run) =>
    context.findAncestorStateOfType<_ReviewSheetState>()!._answer(run);

class _ReviewSheet extends StatefulWidget {
  final ScaffoldMessengerState host;

  /// The new look's page, whose rows are answered with a tap on a category.
  final bool page;

  const _ReviewSheet({required this.host, this.page = false});

  @override
  State<_ReviewSheet> createState() => _ReviewSheetState();
}

class _ReviewSheetState extends State<_ReviewSheet> {
  /// The sheet's own messenger: toasts draw above the scrim and the pinned
  /// batch bar.
  final _messengerKey = GlobalKey<ScaffoldMessengerState>();
  late final FinanceProvider _finance;
  late final SettingsProvider _settings;
  late final ScaffoldMessengerState _host;

  /// The sheet has listed something since it opened: once empty again it
  /// closes. Opened empty, it stays open on the empty state.
  bool _hadItems = false;

  /// The line that says how to save has shown: it stays, or the rows would
  /// move up under the finger as the last of them is answered.
  bool _saidHow = false;
  bool _closing = false;

  /// Suspected spam unfolded by hand. Not persisted.
  bool _spamOpen = false;

  @override
  void initState() {
    super.initState();
    _finance = context.read<FinanceProvider>();
    _settings = context.read<SettingsProvider>();
    _host = widget.host;
  }

  /// Set while an answer on the new look's page is being saved, and for
  /// [_answerRest] after.
  bool _answering = false;
  Timer? _rested;

  /// The rows that came with no category: they keep their tiles while the
  /// one tapped is saved, so nothing changes shape under the finger.
  final _tiled = <String>{};
  static const _answerRest = Duration(milliseconds: 300);

  /// Runs an answer. On the new look's page one at a time: the rows move up
  /// as one is answered, so a second tap would file the next payment, and
  /// two answers to one row would leave an Undo for only one of them.
  Future<void> _answer(FutureOr<void> Function() run) async {
    if (!widget.page) return run();
    if (_answering) return;
    _answering = true;
    try {
      await run();
    } finally {
      if (mounted) _rested = Timer(_answerRest, () => _answering = false);
    }
  }

  @override
  void dispose() {
    _rested?.cancel();
    // Here, not after showReviewSheet's await: removeRoute never completes
    // that future.
    _reviewSheetOpen = false;
    super.dispose();
  }

  /// Every toast from the sheet comes through here. When the action emptied
  /// the sheet, the toast goes to Home's messenger and the sheet closes, so
  /// Undo outlives it; otherwise it shows inside the sheet.
  void _offerUndo(
    String message,
    VoidCallback undo, {
    required IconData icon,
    AppToastTone tone = AppToastTone.change,
  }) {
    final closing =
        !mounted ||
        _closing ||
        (_hadItems &&
            _finance.reviewQueue(_settings.dismissedPairSuggestions).isEmpty);
    final target = closing ? _host : _messengerKey.currentState ?? _host;
    showUndoSnackBarOn(target, message, undo, icon: icon, tone: tone);
    if (closing && mounted && !_closing) {
      _closing = true;
      _close();
    }
  }

  /// Pops the sheet, or removes it from under the edit sheet that emptied
  /// it, so that one closes normally.
  void _close() {
    if (!mounted) return;
    final route = ModalRoute.of(context);
    if (route == null || !route.isActive) return;
    final navigator = Navigator.of(context);
    if (route.isCurrent) {
      // The tap that gave the last answer may have a second behind it.
      if (widget.page) holdTaps(navigator);
      navigator.pop();
    } else {
      navigator.removeRoute(route);
    }
  }

  // Bulk: a dialog first, then Undo, which puts the rows back in review.
  Future<void> _confirmAll(int count) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Confirm all $count transaction${count == 1 ? '' : 's'}?'),
        content: const Text(
          'They join the ledger as reviewed entries. Suspected spam stays in '
          'its own list. Undo puts them back in review.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Confirm all'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    final rows = await _finance.confirmAllPending();
    if (rows.isEmpty) return;
    // No mounted check: _offerUndo sends the toast to Home once the sheet
    // is gone.
    _offerUndo(
      'Confirmed ${rows.length} import${rows.length == 1 ? '' : 's'}',
      () => _finance.restoreEditedTransactions(rows),
      icon: Icons.done_all,
      tone: AppToastTone.success,
    );
  }

  // A group's "Confirm N": no dialog. Undo puts its rows back in review,
  // with the imports that counted once they were confirmed.
  Future<void> _confirmGroup(List<Tx> group) async {
    final confirming = _finance.confirmTransactions([
      for (final t in group) t.id,
    ]);
    // Taken before the save is awaited: the next confirm replaces them.
    final released = _finance.takeReleased();
    final rows = await confirming;
    if (rows.isEmpty) return;
    _offerUndo(
      'Confirmed ${rows.length} import${rows.length == 1 ? '' : 's'}',
      () => _finance.restoreEditedTransactions([...rows, ...released]),
      icon: Icons.done_all,
      tone: AppToastTone.success,
    );
  }

  // "Reopen <account>" under Closed accounts: the account's rows are tested
  // again and those nothing else holds count. Undo closes it again and puts
  // those rows back in review.
  Future<void> _reopen(Account account) async {
    // The account as it stands, close date and paid bill month included,
    // for an Undo that puts back exactly this. A second tap in the same
    // frame finds it open already and does nothing.
    final before = _finance.accountById(account.id);
    if (before == null || !before.isClosed) return;
    final reopening = _finance.reopenAccount(account.id);
    // Taken before the save is awaited: the next confirm replaces them.
    final released = _finance.takeReleased();
    await reopening;
    _offerUndo('Reopened ${account.displayName}', () {
      // Only what the reopen changed goes back: the close date and the
      // paid bill month. A number an import linked meanwhile stays.
      final now = _finance.accountById(account.id) ?? before;
      _finance.restoreAccount(
        now.copyWith(
          closedAt: before.closedAt,
          billPaidMonth: before.billPaidMonth,
          clearBillPaidMonth: before.billPaidMonth == null,
        ),
      );
      _finance.restoreEditedTransactions(released);
    }, icon: Icons.unarchive_outlined);
  }

  Future<void> _discardAll(int count) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Discard all $count import${count == 1 ? '' : 's'}?'),
        content: const Text(
          'They leave the review list without joining the ledger. Suspected '
          'spam stays in its own list. Undo restores them.',
        ),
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
            child: const Text('Discard all'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    final removed = await _finance.discardAllPending();
    if (removed.isEmpty) return;
    _offerUndo(
      'Discarded ${removed.length} import${removed.length == 1 ? '' : 's'}',
      () => _finance.restoreTransactions(removed),
      icon: Icons.block,
      tone: AppToastTone.removal,
    );
  }

  @override
  Widget build(BuildContext context) {
    context.watch<FinanceProvider>();
    context.select<SettingsProvider, int>(
      (s) => s.dismissedPairSuggestions.length,
    );
    final q = _finance.reviewQueue(_settings.dismissedPairSuggestions);
    if (!q.isEmpty) _hadItems = true;
    if (widget.page) {
      for (final t in q.pending) {
        if (isToSortCategory(t.categoryId)) _tiled.add(t.id);
      }
    }
    if (_hadItems && q.isEmpty && !_closing) {
      _closing = true;
      WidgetsBinding.instance.addPostFrameCallback((_) => _close());
    }
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;

    final spamLine = q.spam.isEmpty ? null : '${q.spam.length} suspected spam';
    final subtitle = q.isEmpty
        ? null
        : q.reviewCount == 0
        ? spamLine
        : ['${q.reviewCount} to review', ?spamLine].join(' · ');
    const tip = InfoTip(
      title: 'Imported from SMS',
      message:
          'These imports need a look: the app was not sure of '
          'their account, category or whether they are a '
          'transfer. They count once you confirm them. Other '
          'imports already count and show as new in the list.',
      link: InfoLink(
        prompt: 'Imports classified wrong?',
        label: 'Set up transaction rules',
        onTap: goCockpitRules,
      ),
    );

    final header = Padding(
      padding: const EdgeInsets.fromLTRB(AppSpace.card, 0, 4, 4),
      child: Row(
        children: [
          Icon(Icons.sms, size: 18, color: scheme.primary),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                InfoLabel(
                  icon: true,
                  label: Text('Imported from SMS', style: text.titleMedium),
                  tip: tip,
                ),
                if (subtitle != null)
                  Text(
                    subtitle,
                    style: text.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
              ],
            ),
          ),
          IconButton(
            tooltip: 'Close',
            icon: const Icon(Icons.close),
            onPressed: () => Navigator.pop(context),
          ),
        ],
      ),
    );

    // The batch bar sits in a SafeArea; without it (spam or suggestions
    // only, or nothing) the list keeps clear of the system nav bar itself.
    // The new look's page does that for every list.
    final navInset = q.pending.isEmpty && !widget.page
        ? MediaQuery.viewPaddingOf(context).bottom
        : 0.0;
    final Widget body;
    if (q.isEmpty && _hadItems) {
      // Sliding away after its last item: no flash of the empty state.
      body = const SizedBox.shrink();
    } else if (q.isEmpty) {
      final canImport = AppNav.instance.canImportSms;
      // Scrollable so the empty state survives a short sheet at large text.
      final empty = Center(
        child: SingleChildScrollView(
          padding: EdgeInsets.only(bottom: navInset),
          child: EmptyState(
            icon: Icons.inbox_outlined,
            message:
                'Nothing to review. New alerts land here when the app is '
                'unsure.',
            actionLabel: canImport ? 'Import from SMS' : null,
            actionIcon: Icons.sms_outlined,
            onAction: canImport
                ? () => AppNav.instance.importSms(context)
                : null,
          ),
        ),
      );
      if (widget.page) {
        body = ListView(
          padding: const EdgeInsets.only(bottom: 24),
          children: [empty, const _AddedByItself()],
        );
      } else {
        body = empty;
      }
    } else {
      // The rows waiting for one reason, newest first.
      // In the new look, a category answers a row; with many waiting, one
      // line of them each.
      _RowAnswers? answers(HoldReason reason) => !widget.page
          ? null
          : reason == HoldReason.duplicate
          ? _RowAnswers.keepOrDrop
          : q.reviewCount > 3
          ? _RowAnswers.fewTiles
          : _RowAnswers.tiles;
      List<Widget> rows(HoldReason reason) => [
        for (final tx in q.held[reason] ?? const <Tx>[])
          _ReviewRow(
            tx: tx,
            sameRef: q.sameRefAs[tx.id],
            answers: answers(reason),
            tiled: _tiled.contains(tx.id),
            offerUndo: _offerUndo,
          ),
      ];
      // A group under its name and count; nothing when it is empty.
      // [confirm] names the rows its "Confirm N" confirms.
      List<Widget> group(
        String name,
        List<Widget> items, {
        HoldReason? confirm,
      }) => [
        if (items.isNotEmpty) ...[
          _GroupHeader(
            name: name,
            count: items.length,
            onConfirm: confirm == null
                ? null
                : () =>
                      _answer(() => _confirmGroup(q.held[confirm] ?? const [])),
          ),
          ...items,
        ],
      ];
      // Rows for accounts the user closed: each with its account's name,
      // then a Reopen button for each of those accounts. Confirm N counts
      // them on the closed accounts, as the user's own choice.
      List<Widget> closedGroup() {
        final held = q.held[HoldReason.closedAccount] ?? const <Tx>[];
        if (held.isEmpty) return const [];
        final closed = <String, Account>{};
        for (final t in held) {
          final a = _finance.accountForKey(t.acctKey);
          if (a != null && a.isClosed) closed.putIfAbsent(a.id, () => a);
        }
        return [
          _GroupHeader(
            name: 'Closed accounts',
            count: held.length,
            onConfirm: () => _answer(() => _confirmGroup(held)),
          ),
          Padding(
            // Level with the group header's label (16 plus SectionLabel's 4).
            padding: const EdgeInsets.fromLTRB(20, 0, 16, 4),
            child: Text(
              "These arrived for accounts you closed. They don't count until "
              'you choose.',
              style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ),
          for (final tx in held)
            _ReviewRow(
              tx: tx,
              accountName: _finance.accountForKey(tx.acctKey)?.displayName,
              answers: answers(HoldReason.closedAccount),
              tiled: _tiled.contains(tx.id),
              offerUndo: _offerUndo,
            ),
          Padding(
            // The buttons end where the header's Confirm N ends.
            padding: const EdgeInsets.fromLTRB(AppSpace.card, 0, 16, 4),
            child: Wrap(
              alignment: WrapAlignment.end,
              spacing: 8,
              children: [
                for (final a in closed.values)
                  TextButton(
                    onPressed: () => _answer(() => _reopen(a)),
                    child: Text('Reopen ${a.displayName}'),
                  ),
              ],
            ),
          ),
        ];
      }

      body = ListView(
        padding: EdgeInsets.only(bottom: 16 + navInset),
        children: [
          // Cash taken out of an ATM is a move to cash in hand, not spend.
          ...group('Cash withdrawals', [
            for (final t in q.atm)
              _AtmSuggestionRow(tx: t, offerUndo: _offerUndo),
          ]),
          // Two legs of one own-account move arrive as an expense and an
          // income; pairing books both as transfers so neither inflates
          // Spent or Income. A leg whose suggestion was dismissed follows.
          ...group('Possible transfer', [
            for (final s in q.pairs)
              _TransferSuggestionRow(suggestion: s, offerUndo: _offerUndo),
            ...rows(HoldReason.transferLeg),
          ]),
          // A refund linked to its purchase takes that spend down instead
          // of counting as income.
          ...group('Possible refund', [
            for (final s in q.refunds)
              _RefundSuggestionRow(suggestion: s, offerUndo: _offerUndo),
            ...rows(HoldReason.refund),
          ]),
          ...group('Possible duplicates', rows(HoldReason.duplicate)),
          ...closedGroup(),
          ...group(
            'New account',
            rows(HoldReason.newAccount),
            confirm: HoldReason.newAccount,
          ),
          ...group(
            'No account number',
            rows(HoldReason.noAccount),
            confirm: HoldReason.noAccount,
          ),
          ...group(
            'Transfers',
            rows(HoldReason.transfer),
            confirm: HoldReason.transfer,
          ),
          // Rows nothing holds any more: sent back to review by an Undo.
          ...group('To review', rows(HoldReason.other)),
          if (q.spam.isNotEmpty)
            _SpamFold(
              suspects: q.spam,
              open: _spamOpen || !q.hasReview,
              canFold: q.hasReview,
              onToggle: () => setState(() => _spamOpen = !_spamOpen),
              offerUndo: _offerUndo,
            ),
          if (widget.page) ...[
            if (q.pending.length > 1)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 20, 16, 0),
                child: LookButton(
                  'Discard all',
                  onTap: () => _answer(() => _discardAll(q.pending.length)),
                ),
              ),
            const _AddedByItself(),
          ],
        ],
      );
    }

    if (widget.page) {
      return ScaffoldMessenger(
        key: _messengerKey,
        child: LookPage(
          title: 'To review',
          actions: [
            if (q.pending.isNotEmpty)
              LookButton(
                'Confirm all',
                onTap: () => _answer(() => _confirmAll(q.pending.length)),
              ),
          ],
          body: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (subtitle != null)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: InfoLabel(
                    icon: true,
                    label: Text(
                      subtitle,
                      style: text.bodyMedium?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    tip: tip,
                  ),
                ),
              // Not for possible duplicates alone: they are kept or not.
              if (_saidHow =
                  _saidHow ||
                  q.held.entries.any(
                    (h) => h.key != HoldReason.duplicate && h.value.isNotEmpty,
                  ))
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Text(
                    'Tap a category to save',
                    style: text.bodyMedium?.copyWith(
                      color: LookColors.of(context).ink,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              Expanded(child: body),
            ],
          ),
        ),
      );
    }

    // Pinned under the list while imports wait; toasts sit above it.
    final Widget? batchBar = q.pending.isEmpty
        ? null
        : SafeArea(
            top: false,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Divider(height: 1),
                Padding(
                  key: const ValueKey('review-bulk-actions'),
                  padding: const EdgeInsets.fromLTRB(8, 4, 16, 4),
                  child: OverflowBar(
                    alignment: MainAxisAlignment.end,
                    overflowAlignment: OverflowBarAlignment.end,
                    spacing: 8,
                    children: [
                      // Plain text: the dialog's red button carries the
                      // warning.
                      TextButton(
                        style: TextButton.styleFrom(
                          foregroundColor: scheme.onSurface,
                        ),
                        onPressed: () => _discardAll(q.pending.length),
                        child: const Text('Discard all'),
                      ),
                      FilledButton(
                        onPressed: () => _confirmAll(q.pending.length),
                        child: const Text('Confirm all'),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          );

    return ScaffoldMessenger(
      key: _messengerKey,
      child: Scaffold(
        backgroundColor: Colors.transparent,
        resizeToAvoidBottomInset: false,
        body: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            header,
            Expanded(child: body),
          ],
        ),
        bottomNavigationBar: batchBar,
      ),
    );
  }
}

/// A group's name and how many items wait under it ("New account · 3"),
/// with "Confirm N" at its end when the whole group can be confirmed at
/// once. Above [kLargeTextScale] the button moves under the name, so the
/// name keeps the row's width, and the name runs to a second line rather
/// than lose its count to an ellipsis.
class _GroupHeader extends StatelessWidget {
  final String name;
  final int count;
  final VoidCallback? onConfirm;

  const _GroupHeader({required this.name, required this.count, this.onConfirm});

  @override
  Widget build(BuildContext context) {
    if (watchNewLook(context)) return _lookHeader();
    final large = isLargeTextScale(context);
    // On two lines the count stays with the name's last word: the break
    // falls inside the name ("No account / number · 1").
    final label = large
        ? SectionLabel('$name\u{00A0}·\u{00A0}$count', maxLines: 2)
        : SectionLabel('$name · $count');
    final onConfirm = this.onConfirm;
    final Widget child;
    if (onConfirm == null) {
      child = label;
    } else {
      // Compact, with a 48dp tap target, as the suggestion cards' buttons.
      final button = TextButton(
        style: TextButton.styleFrom(
          visualDensity: VisualDensity.standard,
          minimumSize: const Size(56, 32),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
          tapTargetSize: MaterialTapTargetSize.padded,
        ),
        onPressed: onConfirm,
        // Several groups can show one: a screen reader hears which group.
        child: Text(
          'Confirm $count',
          semanticsLabel: 'Confirm $count in $name',
        ),
      );
      child = large
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                label,
                Align(alignment: AlignmentDirectional.centerEnd, child: button),
              ],
            )
          // On one baseline: the name has more space above it than under
          // it, so centred the button's words sat higher than the name.
          : Row(
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                Expanded(child: label),
                button,
              ],
            );
    }
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: child,
    );
  }
}

/// A suggestion side's account: its name, else the SMS sender.
String _side(FinanceProvider finance, Tx t) =>
    finance.accountForKey(t.acctKey)?.name ??
    (t.sender.isNotEmpty ? t.sender : 'Unknown account');

/// One "Looks like a transfer" suggestion: pair the two legs, or dismiss
/// the guess for good.
class _TransferSuggestionRow extends StatelessWidget {
  final PairSuggestion suggestion;
  final _OfferUndo offerUndo;

  const _TransferSuggestionRow({
    required this.suggestion,
    required this.offerUndo,
  });

  @override
  Widget build(BuildContext context) {
    final finance = context.read<FinanceProvider>();
    final s = suggestion;
    final kindLabel = switch (s.kind) {
      PairKind.cardPayment => 'card payment',
      PairKind.savings => 'savings deposit',
      PairKind.transfer => 'transfer',
    };
    return _SuggestionCard(
      icon: Icons.sync_alt,
      kind: 'Looks like a $kindLabel',
      sides: [
        (label: _side(finance, s.out), tx: s.out),
        (label: _side(finance, s.incoming), tx: s.incoming),
      ],
      dismissLabel: 'Not a transfer',
      onDismiss: () {
        final settings = context.read<SettingsProvider>();
        final key = s.key;
        // Dismissed first: offerUndo belongs to the sheet and stays valid
        // when this card leaves, and it reads the queue after the change.
        settings.dismissPairSuggestion(key);
        offerUndo(
          'Marked not a $kindLabel',
          () => settings.restorePairSuggestion(key),
          icon: Icons.link_off,
        );
      },
      acceptLabel: 'Pair',
      onAccept: () async {
        // Pairing confirms both legs and rewrites their categories; Undo
        // puts the rows back as they were, a pending leg back in review.
        final before = [s.out, s.incoming];
        final pairId = await finance.pairTransactions(s.out.id, s.incoming.id);
        if (pairId == null) return;
        offerUndo(
          'Paired as $kindLabel',
          () => finance.restoreEditedTransactions(before),
          icon: Icons.link,
        );
      },
    );
  }
}

/// One "Looks like a refund" suggestion: link the refund to the purchase
/// it gives money back for, or dismiss the guess for good.
class _RefundSuggestionRow extends StatelessWidget {
  final RefundSuggestion suggestion;
  final _OfferUndo offerUndo;

  const _RefundSuggestionRow({
    required this.suggestion,
    required this.offerUndo,
  });

  @override
  Widget build(BuildContext context) {
    final finance = context.read<FinanceProvider>();
    final s = suggestion;
    return _SuggestionCard(
      icon: Icons.undo,
      kind: 'Looks like a refund',
      sides: [
        (
          label:
              finance.merchantLabelFor(s.purchase) ?? s.purchase.category.label,
          tx: s.purchase,
        ),
        (label: _side(finance, s.refund), tx: s.refund),
      ],
      dismissLabel: 'Not a refund',
      onDismiss: () {
        final settings = context.read<SettingsProvider>();
        final key = s.key;
        final refundId = s.refund.id;
        final past = !s.refund.pending;
        settings.dismissPairSuggestion(key);
        // A counted refund the one-time pass offered stops being looked at.
        if (past) finance.dropRefundReviewId(refundId);
        offerUndo('Marked not a refund', () {
          settings.restorePairSuggestion(key);
          if (past) finance.restoreRefundReviewId(refundId);
        }, icon: Icons.link_off);
      },
      acceptLabel: 'Link',
      onAccept: () async {
        final before = s.refund;
        final linked = await finance.linkRefund(before.id, s.purchase.id);
        if (!linked) return;
        // Putting the row back as it was also returns a refund that was
        // in review to the sheet, which unlinking alone would not; a past
        // refund goes back on the one-time pass's list.
        offerUndo('Linked as a refund', () {
          finance.restoreEditedTransactions([before]);
          if (!before.pending) finance.restoreRefundReviewId(before.id);
        }, icon: Icons.link);
      },
    );
  }
}

/// One ATM withdrawal waiting for review: move it to Cash, so only the cash
/// payments after it count as spending, or keep it as spending. The first
/// Move turns on automatic moves for later withdrawals
/// ([FinanceProvider.atmAutoMove]); its Undo turns them off again.
class _AtmSuggestionRow extends StatelessWidget {
  final Tx tx;
  final _OfferUndo offerUndo;

  const _AtmSuggestionRow({required this.tx, required this.offerUndo});

  @override
  Widget build(BuildContext context) {
    final finance = context.read<FinanceProvider>();
    return _SuggestionCard(
      icon: Icons.currency_rupee,
      kind: '${fmtMoneyTidy(tx.amount)} ATM withdrawal: move it to Cash?',
      sides: [(label: _side(finance, tx), tx: tx)],
      dismissLabel: 'Keep as spending',
      onDismiss: () {
        final before = tx;
        final saved = finance.confirmTransaction(before.id);
        // Imports that counted once this one was confirmed go back too.
        final released = finance.takeReleased();
        offerUndo(
          'Kept as spending',
          () => finance.restoreEditedTransactions([before, ...released]),
          icon: Icons.done_all,
          tone: AppToastTone.success,
        );
        return saved;
      },
      acceptLabel: 'Move',
      onAccept: () async {
        final wasAuto = finance.atmAutoMove;
        final m = await finance.moveToCash(tx.id);
        if (m == null) return;
        if (!wasAuto) await finance.setAtmAutoMove(true);
        final name =
            finance.accountById(m.cashAccountId)?.displayName ?? 'Cash';
        offerUndo(
          'Moved ${fmtMoneyTidy(m.bankLegBefore.amount)} to $name'
          '${wasAuto ? '' : '. Later ATM withdrawals move on their own'}',
          () async {
            await finance.undoCashMoves([m]);
            if (!wasAuto) await finance.setAtmAutoMove(false);
          },
          icon: Icons.currency_rupee,
        );
      },
    );
  }
}

/// A suggestion as its own outlined card: what the match looks like, one
/// line per side (its account or merchant and date on the left, its signed
/// amount on the right), then dismiss and accept.
class _SuggestionCard extends StatelessWidget {
  final IconData icon;
  final String kind;
  final List<({String label, Tx tx})> sides;
  final String dismissLabel;
  final FutureOr<void> Function() onDismiss;
  final String acceptLabel;
  final FutureOr<void> Function() onAccept;

  const _SuggestionCard({
    required this.icon,
    required this.kind,
    required this.sides,
    required this.dismissLabel,
    required this.onDismiss,
    required this.acceptLabel,
    required this.onAccept,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final muted = text.bodySmall?.copyWith(color: scheme.onSurfaceVariant);
    return Container(
      margin: const EdgeInsets.fromLTRB(AppSpace.card, 4, AppSpace.card, 4),
      padding: const EdgeInsets.fromLTRB(12, 8, 4, 0),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(AppRadius.control),
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(icon, size: 18, color: scheme.primary),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  kind,
                  style: text.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          for (final side in sides)
            Padding(
              padding: const EdgeInsets.only(top: 2, right: 8),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Two lines before a long account name is cut.
                  Expanded(
                    flex: 3,
                    child: Text.rich(
                      TextSpan(
                        children: [
                          TextSpan(text: side.label),
                          // The day alone: with the time the line wrapped
                          // at 360dp, and the two sides are hours apart.
                          TextSpan(
                            text:
                                ' · ${fmtDateCompact(DateUtils.dateOnly(side.tx.date))}',
                            style: muted,
                          ),
                        ],
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: text.bodySmall,
                    ),
                  ),
                  const SizedBox(width: 8),
                  // At most 2/5 of the line: a large figure at a large
                  // text scale shrinks rather than push the name out.
                  Flexible(
                    flex: 2,
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: AlignmentDirectional.centerEnd,
                      child: Text(
                        '${side.tx.type == TxType.income ? '+' : '−'}'
                        '${fmtMoneyTidy(side.tx.amount)}',
                        style: text.bodySmall?.copyWith(
                          fontWeight: FontWeight.w600,
                          color: moneyColor(
                            context,
                            type: side.tx.type,
                            transfer: isTransferCategory(side.tx.categoryId),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          // Stacks, right-aligned, when the two buttons do not fit side by
          // side (320dp with large text). Compact-sized buttons with a 48dp
          // tap target: compact density would shrink the target to 40.
          OverflowBar(
            alignment: MainAxisAlignment.end,
            overflowAlignment: OverflowBarAlignment.end,
            children: [
              TextButton(
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.standard,
                  minimumSize: const Size(56, 32),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 4,
                  ),
                  tapTargetSize: MaterialTapTargetSize.padded,
                ),
                onPressed: () => _answerOn(context, onDismiss),
                child: Text(dismissLabel),
              ),
              FilledButton.tonal(
                style: FilledButton.styleFrom(
                  visualDensity: VisualDensity.standard,
                  minimumSize: const Size(56, 32),
                  tapTargetSize: MaterialTapTargetSize.padded,
                ),
                onPressed: () => _answerOn(context, onAccept),
                child: Text(acceptLabel),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Suspected spam at the bottom of the sheet: a red-outlined fold, folded
/// while anything else waits and held open (no fold control) once spam is
/// all that is left. Reviewed one at a time only: no batch action.
class _SpamFold extends StatelessWidget {
  final List<Tx> suspects;
  final bool open;
  final bool canFold;
  final VoidCallback onToggle;
  final _OfferUndo offerUndo;

  const _SpamFold({
    required this.suspects,
    required this.open,
    required this.canFold,
    required this.onToggle,
    required this.offerUndo,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final title = Text(
      'Suspected spam · ${suspects.length}',
      style: text.titleSmall,
    );
    // The warning lives on the outline and icon, not a pink fill under text.
    return Card(
      // The new look's buttons inside are in a card's own colour.
      color: isNewLook(context) ? LookColors.of(context).page : null,
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.card),
        side: BorderSide(color: scheme.error.withValues(alpha: 0.6)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            onTap: canFold ? onToggle : null,
            // A 48dp row, folded or open, so the fold and the "i" each
            // take a full tap.
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: AppSpace.card),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 48),
                child: Row(
                  children: [
                    Icon(
                      Icons.warning_amber_rounded,
                      size: 18,
                      color: scheme.error,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Align(
                        alignment: Alignment.centerLeft,
                        // The "i" only while open; folded, the title alone.
                        // 48dp: a near miss would fold the card.
                        child: !open
                            ? title
                            : InfoTipTarget(
                                size: 48,
                                child: InfoLabel(
                                  icon: true,
                                  label: title,
                                  tip: const InfoTip(
                                    title: 'Suspected spam',
                                    message:
                                        'Messages containing one of the '
                                        'Flagged as spam phrases on the '
                                        "Cockpit's Import tab wait here. "
                                        'Confirm or discard each one; there '
                                        'is no batch confirm for these.',
                                    link: InfoLink(
                                      prompt: 'Want fewer false flags?',
                                      label: 'Edit import rules',
                                      onTap: goCockpitImport,
                                    ),
                                  ),
                                ),
                              ),
                      ),
                    ),
                    if (canFold)
                      AnimatedRotation(
                        turns: open ? 0 : 0.5,
                        duration: AnimatedFold.duration,
                        curve: Curves.easeOutCubic,
                        child: Icon(
                          Icons.expand_less,
                          size: 20,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
          // Built only while open: the sheet rebuilds its rows on every
          // data change, and folded suspects need none of that.
          AnimatedFold.lazy(
            collapsed: !open,
            builder: (_) => Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(
                    AppSpace.card,
                    0,
                    AppSpace.card,
                    4,
                  ),
                  child: Text(
                    'Confirm all and Discard all skip these.',
                    style: text.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
                for (final tx in suspects)
                  _ReviewRow(
                    tx: tx,
                    spam: true,
                    answers: isNewLook(context) ? _RowAnswers.keepOrDrop : null,
                    offerUndo: offerUndo,
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// One import waiting for review: the merchant (or the category when the
/// row names none) over the signed amount, its day and time, and the
/// category, with Confirm and Discard. Above [kLargeTextScale] the two buttons
/// move under the text, so the text keeps the row's width. The sender
/// stays in the edit sheet.
class _ReviewRow extends StatelessWidget {
  final Tx tx;

  /// A suspected spam row: its amount is plain text, not money green or
  /// red, since it may be no money at all, and line two gives its day
  /// with no time.
  final bool spam;

  /// The row whose bank reference holds this one as a possible duplicate
  /// ([ReviewQueue.sameRefAs]), named on a line of its own under the rest.
  final Tx? sameRef;

  /// The account the row is on, shown after its day: rows under Closed
  /// accounts name theirs.
  final String? accountName;
  final _OfferUndo offerUndo;

  /// How the new look's page answers it; null in Classic.
  final _RowAnswers? answers;

  /// There, it is answered with tiles, not with the category it has.
  final bool tiled;

  const _ReviewRow({
    required this.tx,
    required this.offerUndo,
    this.spam = false,
    this.sameRef,
    this.accountName,
    this.answers,
    this.tiled = false,
  });

  /// "the sender" part of a toast: the SMS sender, or "SMS".
  String get _from => tx.sender.isEmpty ? 'SMS' : tx.sender;

  /// [d]'s day for the "Same bank reference as" line, with its year when
  /// that differs from this row's, never split across lines ("5 Dec").
  String _sameRefDay(DateTime d) {
    final day = DateUtils.dateOnly(d);
    return (day.year == tx.date.year ? fmtDateCompact(day) : fmtDate(day))
        .replaceAll(' ', '\u{00A0}');
  }

  @override
  Widget build(BuildContext context) {
    final cat = tx.category;
    final isIncome = tx.type == TxType.income;
    final large = isLargeTextScale(context);
    final finance = context.read<FinanceProvider>();
    final title = finance.rowTitleFor(tx) ?? cat.label;
    // Midnight is "no time known": the day alone.
    final timed = tx.date.hour != 0 || tx.date.minute != 0;
    final time = fmtTime(tx.date);
    // The amount, the day, then the category. A line breaks only after a
    // dot ([FactsText]), so none starts with a dot or holds "PM" alone.
    // Up to three lines: beside the two buttons the amount and the day
    // seldom share one, and at two the category was cut to a few
    // letters. Past three the cut takes the category, which the icon
    // already shows. The amount is in its money colour, as on the ledger
    // rows; plain on a spam suspect.
    final facts = FactsText(
      [
        '${isIncome ? '+' : '−'}${fmtMoney(tx.amount)}',
        spam
            ? fmtDateCompact(DateUtils.dateOnly(tx.date))
            : '${fmtDayHeading(tx.date)}${timed ? ' $time' : ''}',
        ?accountName,
        if (title != cat.label) cat.label,
      ],
      firstStyle: TextStyle(
        color: spam
            ? Theme.of(context).colorScheme.onSurface
            : moneyColor(
                context,
                type: tx.type,
                transfer: isTransferCategory(tx.categoryId),
              ),
      ),
      maxLines: 3,
    );
    final sameRef = this.sameRef;
    // A split payment at its total, as its alert gave it.
    final sameRefText = sameRef == null
        ? null
        : 'Same bank reference as '
              '${fmtMoneyTidy(finance.splitTotalOf(sameRef))} on '
              '${_sameRefDay(sameRef.date)}';
    if (answers case final answers?) {
      return _lookRow(context, answers, title, sameRefText);
    }
    final warn = AppColors.of(context).orange;
    final tile = ListTile(
      dense: true,
      contentPadding: EdgeInsetsDirectional.only(
        start: AppSpace.card,
        end: large ? AppSpace.card : 24,
      ),
      // The edit sheet's Undo offers made as it closes (a delete, Unpair, a
      // confirming save) go through this sheet's routing too, tone and all.
      onTap: () =>
          showAddTransactionSheet(context, existing: tx, onUndoable: offerUndo),
      leading: CategoryTileIcon(category: cat),
      title: Text(
        title,
        // Two lines at every size: SMS merchant names run long.
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontWeight: FontWeight.w600),
      ),
      // A copy held by its bank reference names the row it may repeat, on
      // a line of its own in the warning colour, wrapping rather than cut.
      subtitle: sameRef == null
          ? facts
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                facts,
                Text.rich(
                  TextSpan(
                    children: [
                      WidgetSpan(
                        alignment: PlaceholderAlignment.middle,
                        child: Icon(Icons.content_copy, size: 14, color: warn),
                      ),
                      TextSpan(text: ' $sameRefText'),
                    ],
                  ),
                  style: TextStyle(color: warn),
                ),
              ],
            ),
      trailing: large ? null : _actions(context),
    );
    if (!large) return tile;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        tile,
        Padding(
          padding: const EdgeInsetsDirectional.only(end: 8),
          child: Align(
            alignment: AlignmentDirectional.centerEnd,
            child: _actions(context),
          ),
        ),
      ],
    );
  }

  Widget _actions(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      IconButton(
        tooltip: 'Confirm',
        icon: Icon(
          Icons.check_circle_outline,
          color: AppColors.of(context).green,
        ),
        onPressed: () => _confirm(context),
      ),
      IconButton(
        tooltip: 'Discard',
        icon: const Icon(Icons.cancel_outlined),
        onPressed: () => _discard(context),
      ),
    ],
  );

  // Symmetric with Discard below: Undo puts the captured pending copy back
  // in review, with the imports that counted once it was confirmed.
  Future<void> _confirm(BuildContext context) {
    final finance = context.read<FinanceProvider>();
    final confirmed = tx;
    final saved = finance.confirmTransaction(confirmed.id);
    final released = finance.takeReleased();
    offerUndo(
      'Confirmed ${fmtMoney(confirmed.amount)} from $_from',
      () => finance.restoreEditedTransactions([confirmed, ...released]),
      icon: Icons.done_all,
      tone: AppToastTone.success,
    );
    return saved;
  }

  Future<void> _discard(BuildContext context) {
    final finance = context.read<FinanceProvider>();
    final discarded = tx;
    final saved = finance.deleteTransaction(discarded.id);
    // Restoring keeps pending: true, so the row returns to review rather
    // than silently joining the ledger.
    offerUndo(
      'Discarded ${fmtMoney(discarded.amount)} from $_from',
      () => finance.restoreTransaction(discarded),
      icon: Icons.block,
      tone: AppToastTone.removal,
    );
    return saved;
  }
}
