import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../look/look_colors.dart';
import '../look/look_parts.dart';
import '../look/see_saw.dart';
import '../look/space_paint.dart' show spaceBall;
import '../models/transaction.dart';
import '../providers/finance_provider.dart';
import '../utils/app_theme.dart';
import '../utils/format.dart';
import '../utils/money_colors.dart';
import '../utils/text_scale.dart';
import '../widgets/empty_state.dart';
import '../widgets/fold_section.dart';
import '../widgets/glossy.dart';
import '../widgets/grouped_surface.dart';
import '../widgets/info_tip.dart';
import '../widgets/motion.dart' show motionDuration;
import '../widgets/picker_sheet.dart';
import '../widgets/undo_snackbar.dart';
import 'add_transaction_sheet.dart';

part '../look/people_page.dart';

/// Who owes who: everyone the user split a bill with, lent to, borrowed
/// from or was paid for by, each with one net figure in words. Repayments pay off the oldest
/// debts first; tapping a person opens what is behind their figure and the
/// ways to record, link or settle.
class PeopleScreen extends StatefulWidget {
  const PeopleScreen({super.key});

  /// Whether a people page is open, so the Who owes you widget does not
  /// stack a second one.
  static bool get isOpen => _PeopleScreenState._open > 0;

  @override
  State<PeopleScreen> createState() => _PeopleScreenState();
}

class _PeopleScreenState extends State<PeopleScreen> {
  /// People pages mounted now ([PeopleScreen.isOpen]).
  static int _open = 0;

  /// Folded by default and per visit: settled people are history.
  bool _settledOpen = false;

  void _toggleSettled() => setState(() => _settledOpen = !_settledOpen);

  /// The new look's lists under the see-saw.
  final GlobalKey _listsKey = GlobalKey();

  @override
  void initState() {
    super.initState();
    _open++;
  }

  @override
  void dispose() {
    _open--;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final finance = context.watch<FinanceProvider>();
    final all = finance.peopleBalances;
    // Someone even stays in the list while a debt on either side is open.
    bool active(PersonBalance b) =>
        b.owed > 0 || b.credit > 0 || _hasOpenItems(b);
    final settled = [
      for (final b in all)
        if (!active(b)) b,
    ];
    if (watchNewLook(context)) {
      return _peoplePage([
        for (final b in all)
          if (active(b)) b,
      ], settled);
    }
    final owed = finance.totalOwed;
    final youOwe = finance.totalYouOwe;
    final muted = Theme.of(context).textTheme.bodySmall?.copyWith(
      color: Theme.of(context).colorScheme.onSurfaceVariant,
    );
    // Large text: the totals and the two buttons stack.
    final large = isLargeTextScale(context);
    Widget sideBySide(List<Widget> children) => Flex(
      direction: large ? Axis.vertical : Axis.horizontal,
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: large
          ? CrossAxisAlignment.stretch
          : CrossAxisAlignment.start,
      spacing: large ? 8 : 16,
      children: [
        for (final c in children)
          if (large) c else Expanded(child: c),
      ],
    );
    Widget start(String label, [String? categoryId]) => OutlinedButton(
      style: OutlinedButton.styleFrom(minimumSize: const Size(0, 48)),
      onPressed: () => _startLoan(context, categoryId),
      child: Text(label, textAlign: TextAlign.center),
    );

    return AmbientBackground(
      child: Scaffold(
        backgroundColor: Colors.transparent,
        appBar: AppBar(title: const Text('Who owes who')),
        body: ListView(
          // 16, the Settings and Cockpit card inset.
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 120),
          children: [
            FrostedPanel(
              radius: BorderRadius.circular(AppRadius.card),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(8, 8, 8, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // The two totals lead, in large type, each under its
                    // own words; the line above says they are net, or that
                    // nobody owes anything.
                    Padding(
                      padding: const EdgeInsets.fromLTRB(8, 4, 8, 12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        spacing: 8,
                        children: [
                          InfoLabel(
                            label: Text(
                              owed == 0 && youOwe == 0
                                  ? 'Nobody owes anything right now.'
                                  : 'After everything paid back so far',
                              style: muted,
                            ),
                            tip: const InfoTip(
                              title: 'Who owes who',
                              message:
                                  'Each person has one figure: what they owe '
                                  'you from split bills and money you lent, '
                                  'less what you owe them. Money lent, '
                                  'borrowed and paid back is never spending or '
                                  'income. Your share of something they paid '
                                  'for counts as spending on the day, so '
                                  'paying them back does not count it again. '
                                  'Repayments pay off the oldest first, '
                                  'and part payments count. If a bank alert '
                                  'already added the money, open that payment '
                                  'and pick Borrowed, Paid back, Repaid to me '
                                  'or Paid for Others instead of adding it '
                                  'again. Splits without names are not '
                                  'counted. Mark one settled when it was paid '
                                  'outside the app.',
                            ),
                          ),
                          if (owed > 0 || youOwe > 0)
                            sideBySide([
                              _Total(
                                label: "You're owed",
                                icon: Icons.south_west,
                                amount: owed,
                                color: signedMoneyColor(context, owed),
                              ),
                              _Total(
                                label: 'You owe',
                                icon: Icons.north_east,
                                amount: youOwe,
                                color: signedMoneyColor(context, -youOwe),
                              ),
                            ]),
                        ],
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
                      child: sideBySide([
                        if (FinanceProvider.canLend)
                          start('I lent', kPaidForOthersCategoryId),
                        start('I borrowed', kBorrowedCategoryId),
                      ]),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
                      child: start('Someone paid for me'),
                    ),
                    if (all.isEmpty)
                      const EmptyState(
                        compact: true,
                        icon: Icons.group_outlined,
                        message:
                            'Add money you lent or borrowed here. For a bill '
                            'you paid for others too, tick Group split payment '
                            'on the expense and add who owes what.',
                      ),
                    for (final b in all)
                      if (active(b)) _PersonTile(balance: b, page: context),
                  ],
                ),
              ),
            ),
            if (settled.isNotEmpty)
              FoldSection(
                title: 'Settled (${settled.length})',
                open: _settledOpen,
                onToggle: () => setState(() => _settledOpen = !_settledOpen),
                children: [
                  for (final b in settled)
                    _PersonTile(balance: b, page: context),
                ],
              ),
          ],
        ),
      ),
    );
  }
}

/// One of the page's two totals: which way the money goes, in words and an
/// arrow, over the figure.
class _Total extends StatelessWidget {
  final String label;
  final IconData icon;
  final double amount;
  final Color color;

  const _Total({
    required this.label,
    required this.icon,
    required this.amount,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return MergeSemantics(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 16, color: color),
              const SizedBox(width: 4),
              Flexible(child: Text(label, style: text.titleSmall)),
            ],
          ),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: AlignmentDirectional.centerStart,
            child: Text(
              fmtMoney(amount),
              style: text.headlineSmall?.copyWith(
                fontWeight: FontWeight.w700,
                color: color,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Opens a new loan: money lent on Paid for Others, borrowed on Borrowed,
/// to or from [person] when known. With no [categoryId], a new expense
/// that [person] paid for the user.
void _startLoan(BuildContext page, String? categoryId, [String? person]) =>
    showAddTransactionSheet(
      page,
      prefill: TxPrefill(
        categoryId: categoryId,
        person: person ?? (categoryId == null ? '' : null),
        title: switch (categoryId) {
          null => null,
          kBorrowedCategoryId => 'Money I borrowed',
          _ => 'Money I lent',
        },
      ),
    );

String _initials(String name) {
  final words = name.trim().split(RegExp(r'\s+'));
  final letters = [
    for (final w in words.take(2))
      if (w.isNotEmpty) w.characters.first.toUpperCase(),
  ];
  return letters.isEmpty ? '?' : letters.join();
}

bool _hasOpenItems(PersonBalance b) => b.open.isNotEmpty || b.mine.isNotEmpty;

/// "7 Oct": the day a bill was split, without its time. The time wrapped
/// the People rows onto a third line and says nothing about who owes what.
String _day(DateTime d) => fmtDateCompact(DateUtils.dateOnly(d));

/// Where a person stands, in words: "Owes you" or "You owe", with the net
/// figure, or that nothing is left between them.
(String, double?) _standing(PersonBalance b) => b.owed > 0
    ? ('Owes you', b.owed)
    : b.credit > 0
    ? ('You owe', b.credit)
    : (_hasOpenItems(b) ? 'Even' : 'Settled up', null);

class _PersonTile extends StatelessWidget {
  final PersonBalance balance;

  /// The page itself, not this tile: the list changes when an action
  /// settles someone, which can unmount the tile before its Undo toast.
  final BuildContext page;

  const _PersonTile({required this.balance, required this.page});

  @override
  Widget build(BuildContext context) {
    final b = balance;
    final text = Theme.of(context).textTheme;
    final open = [...b.open, ...b.mine];
    final parts = [
      if (open.isNotEmpty) ...[
        '${open.length} open',
        'oldest ${_day(open.map((s) => s.bill.date).reduce((a, b) => a.isBefore(b) ? a : b))}',
      ] else if (b.owed == 0 && b.credit == 0)
        'All settled',
      if (b.paidExtra > 0) 'They paid extra',
      if (b.paidExtraToThem > 0) 'You paid extra',
    ];
    // Large text: no avatar, and the figure moves under the subtitle. Beside
    // it, the subtitle was squeezed to two letters a line at 320dp.
    final large = isLargeTextScale(context);
    final (standing, figure) = _standing(b);
    final amount = Text(
      figure == null ? standing : fmtMoney(figure),
      style: text.bodyMedium?.copyWith(
        fontWeight: FontWeight.w700,
        color: signedMoneyColor(context, b.owed - b.credit),
      ),
    );
    final words = figure == null ? null : Text(standing, style: text.bodySmall);
    final settled = figure == null && open.isEmpty;
    return ListTile(
      dense: true,
      leading: large
          ? null
          : CircleAvatar(
              radius: 18,
              child: Text(_initials(b.name), style: text.labelMedium),
            ),
      title: Text(
        b.name,
        maxLines: large ? 3 : 1,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: large && !settled
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(joinFacts(parts), style: text.bodySmall),
                const SizedBox(height: 2),
                ?words,
                amount,
              ],
            )
          : Text(joinFacts(parts), style: text.bodySmall),
      trailing: large || settled
          ? null
          : Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [?words, amount],
            ),
      onTap: () => showPersonSheet(page, b.key),
    );
  }
}

/// What is between the user and [key]: the debts each way and the
/// repayments, with the ways to record one, link one that already arrived,
/// or mark debts settled. Reads the balance live, so it follows every
/// change made from inside it.
Future<void> showPersonSheet(BuildContext context, String key) {
  if (isNewLook(context)) {
    return Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => _PersonSheet(personKey: key, page: null),
      ),
    );
  }
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    // Its own toast: an add sheet opened from a bill or repayment row
    // closes with a toast while this sheet stays open over the page.
    builder: (ctx) => ToastHost(
      child: _PersonSheet(personKey: key, page: context),
    ),
  );
}

class _PersonSheet extends StatefulWidget {
  final String personKey;

  /// The page under the sheet: toasts and the add sheet open from it, since
  /// the actions close this sheet first. Null on the new look's person page,
  /// which stays open under them.
  final BuildContext? page;

  const _PersonSheet({required this.personKey, required this.page});

  @override
  State<_PersonSheet> createState() => _PersonSheetState();
}

/// What can be done about a person's balance, over [page].
class _PersonActions {
  final BuildContext page;
  const _PersonActions(this.page);

  /// Records money [b] paid back, or with [out] that the user paid them
  /// back, starting at the net while it is owed that way, else at what is
  /// open that way.
  Future<void> record(PersonBalance b, {bool out = false}) async {
    final finance = page.read<FinanceProvider>();
    final net = out ? b.credit : b.owed;
    final near = net > 0
        ? net
        : (out ? b.mine : b.open).fold(0.0, (s, e) => s + e.left);
    final id = await showAddTransactionSheet(
      page,
      // Its own "Recorded a repayment" toast below says it better.
      announceAdd: false,
      prefill: TxPrefill(
        categoryId: out ? kPaidBackCategoryId : kRepaidToMeCategoryId,
        amount: near > 0 ? near : null,
        person: b.name,
        title: out ? 'Pay back' : 'Record repayment',
      ),
    );
    if (id == null || !page.mounted) return;
    // As saved: the sheet can change the name, and the category with it.
    final saved = finance.transactions.firstWhere((t) => t.id == id);
    showUndoSnackBar(
      page,
      saved.repaidBy == null
          ? addedMessage(saved)
          : 'Recorded a repayment '
                '${saved.categoryId == kPaidBackCategoryId ? 'to' : 'from'} '
                '${saved.repaidBy}',
      () => finance.deleteTransaction(id),
      icon: Icons.payments_outlined,
      tone: AppToastTone.success,
    );
  }

  /// Files a payment already here as a repayment from [b], or with [out] as
  /// one to them.
  Future<void> link(PersonBalance b, {required bool out}) async {
    final finance = page.read<FinanceProvider>();
    // Closest to what is owed first: the first three lead.
    final near = out ? b.credit : b.owed;
    final candidates = finance.repaymentCandidates(near: near, out: out);
    PickerItem<String> item(Tx t) => PickerItem(
      value: t.id,
      label: '${out ? '−' : '+'}${fmtMoney(t.amount)} · ${t.category.label}',
      subtitle: [
        fmtDateCompact(t.date),
        ?finance.rowTitleFor(t),
        if (t.pending) 'to review',
      ].join(' · '),
    );
    final result = await showPickerSheet<String>(
      context: page,
      title: out
          ? 'Which payment went to ${b.name}?'
          : 'Which payment was from ${b.name}?',
      subtitle: out
          ? 'Money out from the last 90 days. It moves to Paid back, so it '
                'stops counting as spending.'
          : 'Money in from the last 90 days. It moves to Repaid to me.',
      // Nothing owed has nothing to be close to: one plain list.
      items: near > 0
          ? [
              PickerItem.header('Closest to ${fmtMoney(near)}'),
              for (final t in candidates.take(3)) item(t),
              if (candidates.length > 3) ...[
                PickerItem.header(out ? 'Other money out' : 'Other money in'),
                for (final t in candidates.skip(3)) item(t),
              ],
            ]
          : [for (final t in candidates) item(t)],
    );
    final pickedId = result?.value;
    if (pickedId == null || !page.mounted) return;
    final picked = candidates.firstWhere((t) => t.id == pickedId);
    final before = await finance.linkRepayment(picked.id, b.name);
    if (before == null || !page.mounted) return;
    showUndoSnackBar(
      page,
      'Linked ${fmtMoney(picked.amount)} ${out ? 'to' : 'from'} ${b.name}',
      () => finance.restoreEditedTransactions([before]),
      icon: Icons.link,
    );
  }

  /// Marks [bill] settled, or lets go of what was paid [extra], or both on
  /// every line.
  Future<void> settle(PersonBalance b, {Tx? bill, bool extra = false}) async {
    final finance = page.read<FinanceProvider>();
    final before = await finance.settleShares(
      b.name,
      billId: bill?.id,
      extraOnly: extra,
    );
    if (before.isEmpty || !page.mounted) return;
    // Owed both ways, the row shows only the difference: New names both.
    double left(List<ShareLeft> open) => open.fold(0.0, (s, e) => s + e.left);
    final theirs = left(b.open) + b.paidExtraToThem;
    final mine = left(b.mine) + b.paidExtra;
    final both =
        bill == null &&
        !extra &&
        theirs > 0.005 &&
        mine > 0.005 &&
        isNewLook(page);
    showUndoSnackBar(
      page,
      both
          ? 'Settled ${fmtMoneyTidy(theirs)} ${b.name} owed you and '
                '${fmtMoneyTidy(mine)} you owed ${b.name}'
          : extra
          ? b.paidExtra > 0
                ? 'Settled the extra ${b.name} paid'
                : 'Settled the extra you paid ${b.name}'
          : bill == null
          ? 'Marked ${b.name} settled'
          : bill.owedTo == null
          ? 'Marked ${b.name}\'s share settled'
          : 'Marked what you owed ${b.name} settled',
      () => finance.restoreEditedTransactions(before),
      icon: Icons.task_alt,
    );
  }
}

class _PersonSheetState extends State<_PersonSheet> {
  bool _settledOpen = false;

  void _toggleSettled() => setState(() => _settledOpen = !_settledOpen);

  /// Closes the sheet, not the page of the new look, before an action.
  _PersonActions _closed() {
    final page = widget.page;
    if (page != null) Navigator.pop(context);
    return _PersonActions(page ?? context);
  }

  /// Closes this sheet and opens a new loan to or from [b], or with no
  /// [categoryId] an expense they paid.
  void _start(PersonBalance b, [String? categoryId]) =>
      _startLoan(_closed().page, categoryId, b.name);

  Future<void> _record(PersonBalance b, {bool out = false}) =>
      _closed().record(b, out: out);

  Future<void> _link(PersonBalance b, {required bool out}) =>
      _closed().link(b, out: out);

  // Closed first: the Undo toast shows on the page, under this sheet.
  Future<void> _settle(PersonBalance b, {Tx? bill, bool extra = false}) =>
      _closed().settle(b, bill: bill, extra: extra);

  @override
  Widget build(BuildContext context) {
    final finance = context.watch<FinanceProvider>();
    final b = finance.peopleBalances
        .where((p) => p.key == widget.personKey)
        .firstOrNull;
    if (widget.page == null) return _personPage(finance, b);
    final text = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    if (b == null) {
      return const SafeArea(
        child: EmptyState(
          compact: true,
          icon: Icons.group_outlined,
          message: 'Nothing on record for this person any more.',
        ),
      );
    }
    // The footer follows the net: they owe, the user owes, or, with debts
    // open both ways that cancel out, settling them.
    final iOwe = b.credit > 0;
    final (standing, figure) = _standing(b);
    final even = figure == null && _hasOpenItems(b);
    final canLink = finance
        .repaymentCandidates(near: iOwe ? b.credit : b.owed, out: iOwe)
        .isNotEmpty;
    String billTitle(Tx t) =>
        finance.rowTitleFor(t) ?? (t.isLent ? 'Lent' : t.category.label);
    // One GroupedSurface row per item, the list's first and last rounded.
    List<Widget> rows(List<Widget> items) => [
      for (final (i, item) in items.indexed)
        GroupedSurface(first: i == 0, last: i == items.length - 1, child: item),
    ];
    Widget heading(String label) => Padding(
      padding: const EdgeInsets.only(top: 16, bottom: 8),
      child: Text(label, style: text.titleSmall),
    );
    final bothWays =
        (b.open.isNotEmpty || b.paidExtraToThem > 0) &&
        (b.mine.isNotEmpty || b.paidExtra > 0);
    // One side of the balance: its open debts, each settled on its own, and
    // what the other side overpaid. They add up to the heading's sum, shown
    // when the header's net is not that sum already.
    List<Widget> side(
      String label,
      List<ShareLeft> open,
      double extra,
      String extraTitle,
      String extraNote,
    ) {
      if (open.isEmpty && extra <= 0) return const [];
      final sum = open.fold(extra, (s, e) => s + e.left);
      return [
        heading(bothWays ? '$label ${fmtMoney(sum)}' : label),
        ...rows([
          for (final s in open)
            ListTile(
              dense: true,
              title: Text(
                billTitle(s.bill),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              // What is left sits in the subtitle so Settle has the
              // trailing slot to itself at large text.
              subtitle: Text(
                '${_day(s.bill.date)} · ${fmtMoney(s.left)} '
                'left of ${fmtMoney(s.share)}',
              ),
              trailing: TextButton(
                onPressed: () => _settle(b, bill: s.bill),
                child: const Text('Settle'),
              ),
              onTap: () => showAddTransactionSheet(context, existing: s.bill),
            ),
          if (extra > 0)
            ListTile(
              dense: true,
              title: Text(extraTitle),
              subtitle: Text('${fmtMoney(extra)} $extraNote'),
              trailing: TextButton(
                onPressed: () => _settle(b, extra: true),
                child: const Text('Settle'),
              ),
            ),
        ]),
      ];
    }

    return SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Pinned header: who, and where they stand, above the scroll.
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 8, 0),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        b.name,
                        style: text.titleLarge,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 2),
                      Text(
                        [
                          standing,
                          if (figure != null) fmtMoney(figure),
                        ].join(' '),
                        style: text.titleMedium?.copyWith(
                          color: signedMoneyColor(context, b.owed - b.credit),
                        ),
                      ),
                    ],
                  ),
                ),
                PopupMenuButton<VoidCallback>(
                  tooltip: 'Person actions',
                  icon: const Icon(Icons.more_vert),
                  onSelected: (run) => run(),
                  itemBuilder: (_) => [
                    // The repayment the footer does not offer.
                    if (iOwe || even)
                      PopupMenuItem(
                        value: () => _record(b),
                        child: const Text('Record repayment'),
                      ),
                    if (!iOwe)
                      PopupMenuItem(
                        value: () => _record(b, out: true),
                        child: const Text('Pay back'),
                      ),
                    if (FinanceProvider.canLend)
                      PopupMenuItem(
                        value: () => _start(b, kPaidForOthersCategoryId),
                        child: const Text('Lend'),
                      ),
                    PopupMenuItem(
                      value: () => _start(b, kBorrowedCategoryId),
                      child: const Text('Borrow'),
                    ),
                    PopupMenuItem(
                      value: () => _start(b),
                      child: const Text('They paid for me'),
                    ),
                    if (_hasOpenItems(b) || figure != null)
                      PopupMenuItem(
                        value: () => _settle(b),
                        child: const Text('Mark all settled'),
                      ),
                  ],
                ),
              ],
            ),
          ),
          Flexible(
            child: ListView(
              shrinkWrap: true,
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              children: [
                // The debts first: they are what the figure is made of.
                ...side(
                  'They owe you',
                  b.open,
                  b.paidExtraToThem,
                  'You paid extra',
                  'more than you owed them',
                ),
                ...side(
                  'You owe them',
                  b.mine,
                  b.paidExtra,
                  'They paid extra',
                  'more than they owed you',
                ),
                // A bank SMS for the same money would import it again, so
                // the cash path says so. In the scroll, under the bills:
                // pinned, it took four lines at 2x on a small phone and
                // left the bills little room.
                if (!even)
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Text(
                      '${iOwe ? 'Pay back' : 'Record repayment'} is for cash. '
                      'Paid by UPI or bank? Use Link a payment.',
                      style: text.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                if (b.repayments.isNotEmpty) ...[
                  heading('Repayments'),
                  ...rows([
                    for (final r in b.repayments)
                      ListTile(
                        dense: true,
                        title: Text(
                          r.categoryId == kPaidBackCategoryId
                              ? 'You paid them ${fmtMoney(r.amount)}'
                              : 'They paid you ${fmtMoney(r.amount)}',
                        ),
                        subtitle: Text(
                          [
                            _day(r.date),
                            if (r.letGo > 0)
                              '${fmtMoney(r.letGo)} extra settled',
                          ].join(' · '),
                        ),
                        onTap: () =>
                            showAddTransactionSheet(context, existing: r),
                      ),
                  ]),
                ],
                if (b.settled.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  FoldSection(
                    title: 'Settled (${b.settled.length})',
                    open: _settledOpen,
                    onToggle: () =>
                        setState(() => _settledOpen = !_settledOpen),
                    children: rows([
                      for (final s in b.settled.reversed)
                        ListTile(
                          dense: true,
                          title: Text(
                            billTitle(s.bill),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(
                            joinFacts([
                              _day(s.bill.date),
                              if (s.bill.owedTo != null)
                                'you owed them'
                              else
                                'they owed you',
                            ]),
                          ),
                          trailing: Text(fmtMoney(s.share)),
                          onTap: () => showAddTransactionSheet(
                            context,
                            existing: s.bill,
                          ),
                        ),
                    ]),
                  ),
                ],
              ],
            ),
          ),
          // Pinned footer: the two ways a repayment is made.
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (!canLink && !even) ...[
                  Text(
                    'No money ${iOwe ? 'out' : 'in'} from the last 90 days '
                    'to link',
                    style: text.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 4),
                ],
                FilledButton(
                  key: const ValueKey('person-record'),
                  style: FilledButton.styleFrom(
                    minimumSize: const Size.fromHeight(48),
                  ),
                  onPressed: () => even ? _settle(b) : _record(b, out: iOwe),
                  child: Text(
                    even
                        ? 'Mark all settled'
                        : iOwe
                        ? 'Pay back'
                        : 'Record repayment',
                  ),
                ),
                if (!even) ...[
                  const SizedBox(height: 8),
                  OutlinedButton(
                    key: const ValueKey('person-link'),
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size.fromHeight(48),
                    ),
                    onPressed: canLink ? () => _link(b, out: iOwe) : null,
                    child: const Text('Link a payment'),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}
