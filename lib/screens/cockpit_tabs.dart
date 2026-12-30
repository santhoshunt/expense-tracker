import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:intl/intl.dart' show NumberFormat;
import 'package:provider/provider.dart';

import '../look/balance_line.dart';
import '../look/budget_colour.dart';
import '../look/day_page.dart';
import '../look/every_bill.dart';
import '../look/look_colors.dart';
import '../look/look_parts.dart';
import '../look/space_dress.dart' show lookDayWords, spaceDayPicture;
import '../look/look_sheets.dart' show LookFold, pickLookAction;
import '../look/look_theme.dart' show kLookRadius;
import '../models/account.dart';
import '../models/dashboard_layout.dart' show kAheadDays;
import '../models/emi_plan.dart';
import '../models/reminder.dart';
import '../models/spend_budget.dart';
import '../models/subscription_cycle.dart';
import '../models/transaction.dart';
import '../providers/finance_provider.dart';
import '../providers/settings_provider.dart';
import '../services/big_bills.dart' show buildBigBillsPlan, reminderIsBigBill;
import '../services/forward_series.dart';
import '../services/recurring_detector.dart';
import '../services/reminder_schedule.dart';
import '../services/safe_to_spend.dart';
import '../services/subscriptions.dart';
import '../services/upcoming_items.dart';
import '../utils/app_theme.dart';
import '../utils/contrast.dart';
import '../utils/dates.dart';
import '../utils/format.dart';
import '../widgets/ahead_projection.dart' show billOpens;
import '../widgets/big_bills_sheet.dart' show BigBillsStrip;
import '../widgets/budget_dialog.dart';
import '../widgets/emi_plan_editor.dart';
import '../widgets/empty_state.dart';
import '../widgets/fold_section.dart';
import '../widgets/info_tip.dart';
import '../widgets/link_pill.dart';
import '../widgets/one_field_dialog.dart';
import '../widgets/picker_sheet.dart';
import '../widgets/rename_merchant_dialog.dart';
import '../widgets/reminder_editor_dialog.dart';
import '../widgets/row_chevron.dart';
import '../widgets/tag_editor_dialog.dart';
import '../utils/text_scale.dart';
import '../widgets/glossy.dart';
import '../widgets/undo_snackbar.dart';
import 'accounts_screen.dart' show showLookAccount;
import 'app_nav.dart';
import 'dashboard_screen.dart'
    show
        BillMarks,
        BillUndo,
        markCardUnpaid,
        showDetectedActions,
        showsInNext7Days;
import 'transactions_screen.dart' show TxFilterRequest, openLookPayments;

part '../look/bills_page.dart';
part '../look/budgets_page.dart';
part '../look/tags_page.dart';

/// The Budgets and Reminders tabs of the Cockpit screen. The sections moved
/// here from Settings (2026-09) so all recurring money management lives in
/// one place; the editors stay in widgets/ because the dashboard shares them.
/// The alert switches live on Settings, Notifications.

class BudgetsTab extends StatelessWidget {
  const BudgetsTab({super.key});

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 120),
      children: [
        Text('Monthly cap', style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 4),
        Text(
          'Set a monthly spending cap. Budget alerts for the cap and custom '
          'budgets are on the Notifications page in Settings.',
          style: Theme.of(context).textTheme.bodySmall,
        ),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            // Starts on the heading's left edge.
            style: flushTextButtonStyle,
            icon: const Icon(Icons.notifications_outlined),
            label: const Text('Notification settings'),
            onPressed: () => goNotificationSettings(context),
          ),
        ),
        const SizedBox(height: 4),
        const _MonthlyCapSection(),
        const SizedBox(height: 24),
        Text('Monthly budgets', style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 4),
        Text(
          'Monthly limits beside the overall cap, and trips. Progress shows '
          'on the dashboard.',
          style: Theme.of(context).textTheme.bodySmall,
        ),
        const SizedBox(height: 12),
        const _CustomBudgetsSection(),
      ],
    );
  }
}

/// A tab's title that is its own tip. Left-aligned: stretched across the
/// list, the whole row would open the tip.
class _TabHeading extends StatelessWidget {
  final Widget label;
  final InfoTip tip;

  const _TabHeading({required this.label, required this.tip});

  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.centerLeft,
    child: InfoLabel(label: label, tip: tip),
  );
}

class RemindersTab extends StatelessWidget {
  const RemindersTab({super.key});

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 120),
      children: [
        _TabHeading(
          label: Text(
            'Reminders',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          tip: const InfoTip(
            title: 'Reminders',
            message:
                'Reminders notify only when Payment reminders is on, on the '
                'Notifications page in Settings.',
            link: InfoLink(
              prompt: 'Notifications not arriving?',
              label: 'Check Payment reminders',
              onTap: goNotificationSettings,
            ),
          ),
        ),
        const SizedBox(height: 4),
        Text(
          'Bills the app cannot detect from SMS: cash, a new payee, '
          'money to send home. They show in Next 7 days and notify from 2 '
          'days before they are due.',
          style: Theme.of(context).textTheme.bodySmall?.copyWith(
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 12),
        const _RemindersSection(),
      ],
    );
  }
}

/// Every tag with its all-time spend, transaction count and date span, and
/// tags made with New tag that no payment carries yet. A tap opens the tag
/// editor: rename, merge into an existing tag, colour, delete, or see its
/// transactions.
class TagsTab extends StatelessWidget {
  const TagsTab({super.key});

  @override
  Widget build(BuildContext context) {
    final finance = context.watch<FinanceProvider>();
    final summaries = finance.tagSummaries;
    final empty = finance.emptyTags;
    // By key: a saved tag's spelling can differ from the waiting rows'.
    final waiting = {
      for (final e in finance.pendingTagCounts.entries) tagKey(e.key): e.value,
    };
    if (watchNewLook(context)) {
      return _look(context, finance, summaries, waiting);
    }
    final text = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 120),
      children: [
        Row(
          children: [
            Expanded(
              child: _TabHeading(
                label: Text('Tags', style: text.titleMedium),
                tip: const InfoTip(
                  title: 'Tags',
                  message:
                      'Labels that cut across categories, like a trip or '
                      '"Reimbursable". A transaction can carry up to 5. Spent '
                      'counts money out as the dashboard does: your share of a '
                      'split bill, and no transfers. Tap a tag to rename it, '
                      'give it a colour, delete it or see its transactions. '
                      'Renaming to an existing tag merges the two.',
                ),
              ),
            ),
            TextButton.icon(
              onPressed: () => showNewTagDialog(context),
              icon: const Icon(Icons.add),
              label: const Text('New tag'),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          'Totals since the first tagged transaction, across every month.',
          style: text.bodySmall?.copyWith(
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 12),
        FrostedPanel(
          radius: BorderRadius.circular(AppRadius.card),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(8, 8, 8, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (summaries.isEmpty && empty.isEmpty)
                  const EmptyState(
                    compact: true,
                    icon: Icons.label_outline,
                    message:
                        'Add tags when you add or edit a transaction, or '
                        'with New tag.',
                  ),
                for (final tag in empty)
                  ListTile(
                    dense: true,
                    leading: Icon(
                      Icons.sell,
                      size: 20,
                      color: finance.tagColor(tag) ?? scheme.tertiary,
                    ),
                    title: Text(tag),
                    // A tag only imports in review carry: no spend until
                    // they are confirmed.
                    subtitle: Text(switch (waiting[tagKey(tag)]) {
                      final n? => '$n waiting in review',
                      null => 'No payments yet',
                    }, style: text.bodySmall),
                    trailing: rowChevron(context),
                    onTap: () => showTagEditor(context, tag),
                  ),
                for (final s in summaries)
                  ListTile(
                    dense: true,
                    leading: Icon(
                      Icons.sell,
                      size: 20,
                      color: finance.tagColor(s.tag) ?? scheme.tertiary,
                    ),
                    title: Text(s.tag),
                    trailing: rowChevron(context),
                    // Each fact stays whole when the line wraps.
                    subtitle: Text(
                      joinFacts([
                        '${fmtMoneyTidy(s.spent)} spent',
                        '${s.count} '
                            '${s.count == 1 ? 'transaction' : 'transactions'}',
                        fmtDateRange(
                          DateTimeRange(start: s.first, end: s.last),
                        ),
                      ]),
                      style: text.bodySmall,
                    ),
                    // The editor also opens the tag's transactions.
                    onTap: () => showTagEditor(context, s.tag),
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// Regular payments: the monthly ones the app spotted, plus the merchants
/// the user marked (from a transaction's sheet or the selection bar), with
/// what each costs, price rises, and the ones that stopped; the header
/// totals them a month and a year. Hiding shares the Upcoming card's list,
/// so a hidden income pattern can be unhidden here too.
class SubscriptionsTab extends StatefulWidget {
  const SubscriptionsTab({super.key});

  @override
  State<SubscriptionsTab> createState() => _SubscriptionsTabState();
}

class _SubscriptionsTabState extends State<SubscriptionsTab> {
  /// Folded by default and per visit: they are history, not the list.
  bool _stoppedOpen = false;
  bool _hiddenOpen = false;

  @override
  Widget build(BuildContext context) {
    final finance = context.watch<FinanceProvider>();
    // Selected by content, so other settings changes don't rebuild this.
    context.select<SettingsProvider, String>(
      (s) => hiddenListKey(s.hiddenUpcoming),
    );
    // Shared with the hub and the dashboard: one detection per change.
    final summary = cachedSubscriptions(
      finance,
      context.read<SettingsProvider>().hiddenUpcoming,
    );
    final text = Theme.of(context).textTheme;
    final muted = text.bodySmall?.copyWith(
      color: Theme.of(context).colorScheme.onSurfaceVariant,
    );
    final count = summary.active.length;

    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 120),
      children: [
        _TabHeading(
          label: Text('Subscriptions', style: text.titleMedium),
          tip: const InfoTip(
            title: 'Subscriptions',
            message:
                'Payments the app spotted repeating (3 or more to the same '
                'merchant about a month apart, from SMS or your notes), and '
                'merchants you marked as a subscription in a transaction or '
                'from the selection bar, monthly, quarterly, half-yearly or '
                'yearly. A '
                'yearly cost is the usual amount over a year. "Up" means the '
                'last payment was more than the one before. A payment more '
                'than a week past its date moves to Stopped. Hiding one here '
                'also hides it from Upcoming. A transfer you mark, such as a '
                'chit paid To savings, shows as Savings and keeps its own '
                'total.',
          ),
        ),
        const SizedBox(height: 4),
        Text(
          count == 0
              ? 'Regular payments show here once the app spots them or you '
                    'mark one.'
              : summary.active.any((i) => i.isSavings)
              ? '$count regular ${count == 1 ? 'payment' : 'payments'} · '
                    '${fmtMoneyTidy(summary.monthlyTotal)} spending + '
                    '${fmtMoneyTidy(summary.savingsMonthlyTotal)} savings a '
                    'month · ${fmtMoneyTidy(summary.yearlyTotal)} + '
                    '${fmtMoneyTidy(summary.savingsYearlyTotal)} a year'
              : '$count regular ${count == 1 ? 'payment' : 'payments'} · '
                    '${fmtMoneyTidy(summary.monthlyTotal)} a month · '
                    '${fmtMoneyTidy(summary.yearlyTotal)} a year',
          style: muted,
        ),
        const SizedBox(height: 12),
        FrostedPanel(
          radius: BorderRadius.circular(AppRadius.card),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(8, 8, 8, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (summary.active.isEmpty)
                  const EmptyState(
                    compact: true,
                    icon: Icons.autorenew,
                    message: 'No regular payments spotted yet.',
                  ),
                for (final item in summary.active)
                  _SubscriptionTile(item: item, kind: _SubKind.active),
              ],
            ),
          ),
        ),
        if (summary.stopped.isNotEmpty)
          FoldSection(
            title: 'Stopped (${summary.stopped.length})',
            open: _stoppedOpen,
            onToggle: () => setState(() => _stoppedOpen = !_stoppedOpen),
            children: [
              for (final item in summary.stopped)
                _SubscriptionTile(item: item, kind: _SubKind.stopped),
            ],
          ),
        if (summary.hidden.isNotEmpty)
          FoldSection(
            title: 'Hidden (${summary.hidden.length})',
            open: _hiddenOpen,
            onToggle: () => setState(() => _hiddenOpen = !_hiddenOpen),
            children: [
              for (final item in summary.hidden)
                _SubscriptionTile(item: item, kind: _SubKind.hidden),
            ],
          ),
      ],
    );
  }
}

enum _SubKind { active, stopped, hidden }

class _SubscriptionTile extends StatelessWidget {
  final SubscriptionItem item;
  final _SubKind kind;

  const _SubscriptionTile({required this.item, required this.kind});

  @override
  Widget build(BuildContext context) {
    final hit = item.hit;
    final category = categoryById(hit.categoryId, fallbackType: hit.type);
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    // No-break spaces: at large text "next 5 Nov" wraps whole rather than
    // leaving "Nov" alone on the next line.
    String keep(String s) => s.replaceAll(' ', ' ');
    final when = kind == _SubKind.active
        ? keep('next ${fmtDateCompact(hit.nextDue)}')
        : hit.type == TxType.expense
        ? 'last paid ${keep(fmtDateCompact(hit.lastDate))}'
        : 'last received ${keep(fmtDateCompact(hit.lastDate))}';
    final rise = item.priceRise;
    final cycle = context.select<FinanceProvider, SubscriptionCycle?>(
      (f) => f.subscriptionPinOf(hit.key),
    );
    // The yearly cost sits in the tab's header line, so a row keeps to its
    // amount and date.
    final details = Text.rich(
      TextSpan(
        text:
            '${fmtMoneyTidy(hit.expectedAmount)} '
            '${(cycle ?? SubscriptionCycle.monthly).label.toLowerCase()} · '
            '$when',
        children: [
          if (cycle != null)
            WidgetSpan(
              alignment: PlaceholderAlignment.middle,
              child: Padding(
                padding: const EdgeInsets.only(left: 6),
                child: Tooltip(
                  message: 'Marked by you',
                  child: Icon(
                    Icons.push_pin_outlined,
                    size: 14,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
            ),
        ],
      ),
      style: text.bodySmall,
    );
    final Widget? extra = kind == _SubKind.hidden
        ? TextButton(
            onPressed: () =>
                context.read<SettingsProvider>().unhideUpcoming(hit.key),
            child: const Text('Unhide'),
          )
        : item.isSavings
        // Colour on the border only: the text stays muted.
        ? Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(
              border: Border.all(color: AppColors.of(context).green),
              borderRadius: BorderRadius.circular(6),
            ),
            child: Text(
              'Savings',
              style: text.labelSmall?.copyWith(color: scheme.onSurfaceVariant),
            ),
          )
        : rise == null || kind != _SubKind.active
        ? null
        // Colour on the border and text only, never a filled badge.
        : Tooltip(
            message:
                'Up ${fmtMoneyTidy(rise.amount)} since '
                '${fmtDateCompact(rise.since)}',
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                border: Border.all(color: scheme.error),
                borderRadius: BorderRadius.circular(6),
              ),
              child: Text(
                'Up ${fmtMoneyTidy(rise.amount)}',
                style: text.labelSmall?.copyWith(color: scheme.error),
              ),
            ),
          );
    // At large text, Unhide or the badge takes a line under the subtitle
    // so the name keeps its width at 320dp.
    final stacked = isLargeTextScale(context);

    return ListTile(
      dense: true,
      // Tap opens the actions sheet, which also lists its transactions.
      onTap: () => _actions(context),
      leading: CircleAvatar(
        radius: 16,
        backgroundColor: category.color.withValues(alpha: 0.15),
        child: Icon(
          category.icon,
          color: categoryGlyphColor(context, category.color),
          size: 18,
        ),
      ),
      title: Text(hit.label),
      subtitle: stacked && extra != null
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [details, const SizedBox(height: 4), extra],
            )
          : details,
      trailing: stacked
          ? null
          : Row(
              mainAxisSize: MainAxisSize.min,
              children: [?extra, ?rowChevron(context)],
            ),
    );
  }

  /// The new look's page of the same actions.
  Future<String?> _pickLook(
    BuildContext context, {
    required String title,
    required bool paidByHand,
    required bool marked,
  }) => pickLookAction(
    context,
    title: title,
    actions: [
      (value: 'see', title: 'See its payments', sub: ''),
      if (!item.isSavings) (value: 'rename', title: 'Rename', sub: ''),
      if (item.hit.type == TxType.expense)
        (
          value: 'reminder',
          title: 'Make a reminder',
          sub: 'For bills that may stop showing in SMS',
        ),
      if (paidByHand)
        (
          value: 'unpaid',
          title: 'Mark unpaid',
          sub: 'Its latest payment is due again',
        ),
      if (marked) ...[
        (
          value: 'cycle',
          title: 'Change cycle',
          sub: 'Monthly, quarterly, half-yearly or yearly',
        ),
        (
          value: 'unmark',
          title: 'Not a subscription',
          sub: 'Removes your mark',
        ),
      ],
      if (kind != _SubKind.hidden)
        (value: 'hide', title: 'Hide', sub: 'Also hides it from the bills due'),
    ],
  );

  /// Tap: see its transactions, rename the payee, turn it into a reminder,
  /// or hide it; one marked paid by hand can be marked unpaid; a merchant
  /// the user marked can also change its cycle or be unmarked.
  Future<void> _actions(BuildContext context) async {
    final hit = item.hit;
    final marked = hit.pinned;
    // Marked paid by hand from Upcoming or the heatmap: the lasting way
    // back once that toast is gone.
    final paidByHand = hitMarkedPaid(context.read<FinanceProvider>(), hit);
    // The cycle the row shows.
    final shownCycle =
        context.read<FinanceProvider>().subscriptionPinOf(hit.key) ??
        SubscriptionCycle.monthly;
    final choice = isNewLook(context)
        ? await _pickLook(
            context,
            title: hit.label,
            paidByHand: paidByHand,
            marked: marked,
          )
        : await showModalBottomSheet<String>(
            context: context,
            useSafeArea: true,
            showDragHandle: true,
            // Scrolls: a marked merchant has six actions, more than the sheet's
            // height holds on a short screen or at large text.
            builder: (ctx) => SafeArea(
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    // What the actions are for, as the reminder actions sheet
                    // heads its own. One string, so the name is not found twice.
                    ListTile(
                      title: Text(
                        '${hit.label} · ${shownCycle.label}',
                        style: Theme.of(ctx).textTheme.titleMedium,
                      ),
                    ),
                    ListTile(
                      leading: const Icon(Icons.list_alt),
                      title: const Text('See transactions'),
                      onTap: () => Navigator.pop(ctx, 'see'),
                    ),
                    if (!item.isSavings)
                      ListTile(
                        leading: const Icon(Icons.edit_outlined),
                        title: const Text('Rename'),
                        onTap: () => Navigator.pop(ctx, 'rename'),
                      ),
                    // Reminders are for money going out; a hidden income pattern
                    // has no bill to remind of.
                    if (hit.type == TxType.expense)
                      ListTile(
                        leading: const Icon(Icons.add_alert_outlined),
                        title: const Text('Make a reminder'),
                        subtitle: const Text(
                          'For bills that may stop showing in SMS',
                        ),
                        onTap: () => Navigator.pop(ctx, 'reminder'),
                      ),
                    if (paidByHand)
                      ListTile(
                        leading: const Icon(Icons.undo),
                        title: const Text('Mark unpaid'),
                        subtitle: const Text('Its latest payment is due again'),
                        onTap: () => Navigator.pop(ctx, 'unpaid'),
                      ),
                    if (marked) ...[
                      ListTile(
                        leading: const Icon(Icons.autorenew),
                        title: const Text('Change cycle'),
                        subtitle: const Text(
                          'Monthly, quarterly, half-yearly or yearly',
                        ),
                        onTap: () => Navigator.pop(ctx, 'cycle'),
                      ),
                      ListTile(
                        leading: const Icon(Icons.remove_circle_outline),
                        title: const Text('Not a subscription'),
                        subtitle: const Text('Removes your mark'),
                        onTap: () => Navigator.pop(ctx, 'unmark'),
                      ),
                    ],
                    if (kind != _SubKind.hidden)
                      ListTile(
                        leading: const Icon(Icons.visibility_off_outlined),
                        title: const Text('Hide'),
                        subtitle: const Text('Also hides it from Upcoming'),
                        onTap: () => Navigator.pop(ctx, 'hide'),
                      ),
                  ],
                ),
              ),
            ),
          );
    if (!context.mounted || choice == null) return;
    switch (choice) {
      case 'see':
        AppNav.instance.openTransactions(
          context,
          // The subscription's own tab: All would also list uncounted wallet
          // rows that its figures leave out.
          TxFilterRequest(
            type: item.isSavings ? null : hit.type,
            categoryId: item.isSavings ? hit.categoryId : null,
            query: item.identity,
          ),
        );
      case 'rename':
        await showRenameMerchantDialog(
          context,
          identity: item.identity,
          currentLabel: hit.label,
        );
      case 'reminder':
        await showReminderEditor(
          context,
          name: hit.label,
          dayOfMonth: hit.nextDue.day,
          amount: hit.expectedAmount,
          categoryId: hit.categoryId,
          // Reminders repeat like the plan, in the month it is next due.
          cycle: hit.cycle ?? SubscriptionCycle.monthly,
          anchorMonth: hit.nextDue.month,
        );
      case 'hide':
        final settings = context.read<SettingsProvider>();
        // The toast first: hiding rebuilds the list, which can unmount this
        // very tile before the preference write returns.
        showUndoSnackBar(
          context,
          'Hid "${hit.label}"',
          () => settings.unhideUpcoming(hit.key),
          icon: Icons.visibility_off_outlined,
          tone: AppToastTone.removal,
        );
        await settings.hideUpcoming(hit.key);
      case 'unpaid':
        final finance = context.read<FinanceProvider>();
        final before = finance.patternPaidThrough(hit.key);
        showUndoSnackBar(
          context,
          'Marked "${hit.label}" unpaid',
          () => finance.restorePatternPaid(hit.key, before),
          icon: Icons.undo,
        );
        await finance.restorePatternPaid(hit.key, hitMarkBefore(finance, hit));
      case 'cycle':
        final finance = context.read<FinanceProvider>();
        final current = finance.subscriptionPinOf(hit.key);
        // Four rows: the picker leaves its search out.
        final picked = await showPickerSheet<SubscriptionCycle>(
          context: context,
          title: 'Billing cycle',
          subtitle: hit.label,
          items: [
            for (final c in SubscriptionCycle.values)
              PickerItem(value: c, label: c.label),
          ],
          selected: current,
        );
        final next = picked?.value;
        if (next == null || next == current || !context.mounted) return;
        final before = finance.subscriptionPinsBefore([hit.key]);
        await finance.setSubscriptionPins({hit.key: next});
        if (!context.mounted) return;
        showUndoSnackBar(
          context,
          '"${hit.label}" is now ${next.label.toLowerCase()}',
          () => finance.setSubscriptionPins(before),
          icon: Icons.autorenew,
        );
      case 'unmark':
        final finance = context.read<FinanceProvider>();
        final settings = context.read<SettingsProvider>();
        final messenger = ScaffoldMessenger.of(context);
        final before = finance.subscriptionPinsBefore([hit.key]);
        final wasHidden = settings.hiddenUpcoming.contains(hit.key);
        // A merchant the app would still spot on its own is hidden too,
        // or it would stay on the list as a detected subscription.
        final spotted = detectRecurringPatterns(
          finance.countedTransactions,
          now: DateTime.now(),
        ).any((h) => h.key == hit.key);
        // Both writes first, then the toast: an Undo tapped mid-write would
        // otherwise be overtaken by the hide that followed it.
        await finance.setSubscriptionPins({hit.key: null});
        if (spotted) await settings.hideUpcoming(hit.key);
        showAppToastOn(
          messenger,
          '"${hit.label}" is no longer a subscription',
          tone: AppToastTone.removal,
          icon: Icons.remove_circle_outline,
          actionLabel: 'Undo',
          duration: const Duration(seconds: 5),
          onAction: () async {
            await finance.setSubscriptionPins(before);
            if (!wasHidden) await settings.unhideUpcoming(hit.key);
          },
        );
    }
  }
}

/// Every card EMI plan still running, across the open credit cards: what
/// the bills in the Ahead window come to and what is not billed yet, then
/// one row a plan, soonest bill first. A row opens the plan's editor, as
/// the card's own EMI plans section does; Add EMI plan asks which card
/// when there are several. Finished plans are not listed.
class EmisTab extends StatelessWidget {
  const EmisTab({super.key});

  @override
  Widget build(BuildContext context) {
    final finance = context.watch<FinanceProvider>();
    final text = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    final muted = text.bodySmall?.copyWith(color: scheme.onSurfaceVariant);
    final plans = openCardEmiPlans(finance);
    final cards = [
      for (final a in finance.openAccounts)
        if (a.isCard) a,
    ];
    final (:coming, :notBilled) = _emiTotals(finance, plans);
    final add = TextButton.icon(
      onPressed: () => _addEmiPlan(context, cards),
      icon: const Icon(Icons.add),
      label: const Text('Add EMI plan'),
    );
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 120),
      children: [
        Row(
          children: [
            Expanded(
              child: _TabHeading(
                label: Text('Card EMIs', style: text.titleMedium),
                tip: kEmiTip,
              ),
            ),
            if (plans.isNotEmpty) add,
          ],
        ),
        const SizedBox(height: 12),
        if (plans.isEmpty)
          FrostedPanel(
            radius: BorderRadius.circular(AppRadius.card),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('No EMI plans', style: text.titleSmall),
                  const SizedBox(height: 4),
                  Text(
                    '$kEmiWhatItIs Add one to see each bill on the Ahead tab '
                    'and keep the part not billed yet out of net balance.',
                    style: muted,
                  ),
                  const SizedBox(height: 8),
                  if (cards.isEmpty) ...[
                    Text(
                      'No open credit card yet. Add one on Accounts first.',
                      style: muted,
                    ),
                    const SizedBox(height: 8),
                    LinkPill(
                      label: 'Open Accounts',
                      onTap: () => goAccounts(context),
                    ),
                  ] else
                    // Starts on the text's left edge.
                    TextButton.icon(
                      style: flushTextButtonStyle,
                      onPressed: () => _addEmiPlan(context, cards),
                      icon: const Icon(Icons.add),
                      label: const Text('Add EMI plan'),
                    ),
                ],
              ),
            ),
          )
        else ...[
          FrostedPanel(
            radius: BorderRadius.circular(AppRadius.card),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: _EmiFigures(coming: coming, notBilled: notBilled),
            ),
          ),
          const SizedBox(height: 12),
          FrostedPanel(
            radius: BorderRadius.circular(AppRadius.card),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(8, 8, 8, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final e in plans)
                    _EmiPlanRow(card: e.card, plan: e.plan, next: e.next),
                ],
              ),
            ),
          ),
        ],
      ],
    );
  }
}

/// What [plans] bill in the Ahead window, and what of them is not billed yet.
({double coming, double notBilled}) _emiTotals(
  FinanceProvider finance,
  List<({Account card, EmiPlan plan, EmiBill next})> plans,
) {
  final now = finance.figuresNow;
  final today = DateTime(now.year, now.month, now.day);
  final end = DateTime(today.year, today.month, today.day + kAheadDays - 1);
  var coming = 0.0;
  var notBilled = 0.0;
  for (final e in plans) {
    notBilled += e.plan.unbilled(now);
    for (final b in e.plan.bills) {
      if (b.date.isAfter(today) && !b.date.isAfter(end)) coming += b.total;
    }
  }
  return (coming: coming, notBilled: notBilled);
}

/// Add EMI plan: the editor on the one open credit card, or on the card
/// picked when there are several.
Future<void> _addEmiPlan(BuildContext context, List<Account> cards) async {
  if (cards.isEmpty) return;
  var card = cards.first;
  if (cards.length > 1) {
    final picked = await showPickerSheet<String>(
      context: context,
      title: 'Which card?',
      items: [for (final c in cards) PickerItem(value: c.id, label: c.name)],
    );
    final id = picked?.value;
    if (id == null || !context.mounted) return;
    card = cards.firstWhere((c) => c.id == id);
  }
  await showEmiPlanEditor(context, card: card);
}

/// The EMIs tab's two figures, each a label over its amount: side by side,
/// or one under the other at large text or on a narrow screen.
class _EmiFigures extends StatelessWidget {
  final double coming;
  final double notBilled;

  const _EmiFigures({required this.coming, required this.notBilled});

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    final muted = text.bodySmall?.copyWith(color: scheme.onSurfaceVariant);
    final amount = text.titleMedium?.copyWith(fontWeight: FontWeight.w600);
    Widget figure(String label, double value, CrossAxisAlignment align) =>
        Column(
          crossAxisAlignment: align,
          children: [
            Text(label, style: muted),
            // Whole rupees, as the rows below and the Ahead tab show bills.
            Text(fmtMoneyWhole(value), style: amount),
          ],
        );
    return LayoutBuilder(
      builder: (context, constraints) {
        if (isLargeTextScale(context) || constraints.maxWidth < 300) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              figure(
                'Bills in the next $kAheadDays days',
                coming,
                CrossAxisAlignment.start,
              ),
              const SizedBox(height: 8),
              figure(
                'Not billed yet, all plans',
                notBilled,
                CrossAxisAlignment.start,
              ),
            ],
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: figure(
                'Bills in the next $kAheadDays days',
                coming,
                CrossAxisAlignment.start,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: figure(
                'Not billed yet, all plans',
                notBilled,
                CrossAxisAlignment.end,
              ),
            ),
          ],
        );
      },
    );
  }
}

/// One plan on the EMIs tab: its name, its card and months left, its next
/// bill's date, and that bill's whole amount on the right edge.
class _EmiPlanRow extends StatelessWidget {
  final Account card;
  final EmiPlan plan;
  final EmiBill next;

  const _EmiPlanRow({
    required this.card,
    required this.plan,
    required this.next,
  });

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    final muted = text.bodySmall?.copyWith(color: scheme.onSurfaceVariant);
    final now = context.read<FinanceProvider>().figuresNow;
    final label = plan.label.trim();
    final when = 'Next bill ${fmtDateCompact(next.date)}';
    // Whole rupees, as the Ahead tab's Card EMIs line shows the bill.
    final amount = fmtMoneyWhole(next.total);
    return InkWell(
      key: ValueKey('emis-tab-${plan.id}'),
      borderRadius: BorderRadius.circular(AppRadius.control),
      onTap: () => showEmiPlanEditor(context, card: card, existing: plan),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 48),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(8, 8, 4, 8),
          child: LayoutBuilder(
            builder: (context, constraints) {
              // At large text or on a narrow screen the amount joins the
              // last line, so the facts keep the row's whole width.
              final stacked =
                  isLargeTextScale(context) || constraints.maxWidth < 320;
              return Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          label.isEmpty ? 'EMI' : label,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: text.bodyLarge,
                        ),
                        // One fact a line when both do not fit one.
                        FactLines([
                          card.name,
                          '${plan.monthsLeft(now)} of ${plan.months} months '
                              'left',
                        ], style: muted),
                        if (stacked)
                          FactLines([when, amount], style: muted)
                        else
                          Text(when, style: muted),
                      ],
                    ),
                  ),
                  if (!stacked) ...[
                    const SizedBox(width: 8),
                    Text(
                      amount,
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                  ],
                  Icon(
                    Icons.chevron_right,
                    size: 18,
                    color: scheme.onSurfaceVariant,
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

/// The monthly cap amount. Its alerts are on Settings, Notifications.
class _MonthlyCapSection extends StatefulWidget {
  const _MonthlyCapSection();

  @override
  State<_MonthlyCapSection> createState() => _MonthlyCapSectionState();
}

class _MonthlyCapSectionState extends State<_MonthlyCapSection> {
  late final TextEditingController _capCtrl;
  late final FocusNode _capFocus;
  late final SettingsProvider _settings; // captured: dispose can't use context

  @override
  void initState() {
    super.initState();
    _settings = context.read<SettingsProvider>();
    final budget = _settings.monthlyBudget;
    _capCtrl = TextEditingController(text: _capText(budget));
    // Commit on focus loss, NOT per keystroke: notifying listeners on every
    // character rebuilds the whole screen with the keyboard open, and the
    // keep-focused-field-visible logic then fights scroll gestures.
    _capFocus = FocusNode()..addListener(_onCapFocusChange);
  }

  void _onCapFocusChange() {
    if (!_capFocus.hasFocus) _commitCap();
  }

  /// Indian grouping, as every amount on screen reads ("40,000",
  /// "1,50,000"); blank for no cap. parseAmount reads the commas back.
  static final NumberFormat _capGrouping = NumberFormat.decimalPattern('en_IN');

  static String _capText(double cap) =>
      cap <= 0 ? '' : _capGrouping.format(cap);

  /// Set when the cap field holds text that doesn't parse — the old
  /// `parseAmount(...) ?? 0` silently switched the budget off while the
  /// field kept showing whatever was typed.
  String? _capError;

  /// True for 2 seconds after a commit that changed the cap: the helper
  /// reads 'Saved', the cue that a blur saved it.
  bool _saved = false;
  Timer? _savedTimer;

  @override
  void deactivate() {
    // Commit here rather than in dispose(): committing notifies
    // SettingsProvider, and by dispose() this route (or tab) is already being
    // torn down — marking the still-mounted widgets dirty at that point is a
    // framework error. setMonthlyBudget no-ops when the value is unchanged, so
    // an untouched field costs nothing. Tab switches inside Cockpit land here
    // too, so leaving the tab commits the cap.
    _commitCap(interactive: false);
    super.deactivate();
  }

  @override
  void dispose() {
    // Detach first: disposing a FocusNode fires a final focus-change, which
    // would otherwise re-enter _commitCap during teardown.
    _capFocus.removeListener(_onCapFocusChange);
    _savedTimer?.cancel();
    _capFocus.dispose();
    _capCtrl.dispose();
    super.dispose();
  }

  void _commitCap({bool interactive = true}) {
    // parseAmount, not double.tryParse: "50,000" must not read as null and
    // silently switch the budget off. Blank is the documented off switch;
    // anything else that fails to parse keeps the stored cap and shows an
    // error instead of quietly writing 0 ("50k" used to kill the budget
    // while the field still displayed 50k). During teardown
    // (interactive: false) there is no screen to show the error on, so bad
    // input just keeps the previous cap.
    final text = _capCtrl.text.trim();
    final v = text.isEmpty ? 0.0 : parseAmount(text);
    if (v == null || v < 0) {
      if (interactive && mounted) {
        setState(() => _capError = 'Enter a number, e.g. 45000');
      }
      return;
    }
    if (_capError != null && interactive && mounted) {
      setState(() => _capError = null);
    }
    // Typed "40000" reads back "40,000" once the field lets go. Not during
    // teardown: the field is going away.
    if (interactive && mounted) {
      final shown = _capText(v);
      if (_capCtrl.text != shown) _capCtrl.text = shown;
      if (v != _settings.monthlyBudget) {
        _savedTimer?.cancel();
        setState(() => _saved = true);
        _savedTimer = Timer(const Duration(seconds: 2), () {
          if (mounted) setState(() => _saved = false);
        });
      }
    }
    _settings.setMonthlyBudget(v);
  }

  /// The cap tip's worked line: this month's spend against the cap, with the
  /// same figures and formatting as the dashboard's budget card. Reads the
  /// field first: opening the tip takes focus, which commits the typed cap,
  /// so the line must show that value rather than the one saved before.
  String? _capExample() {
    final typed = _capCtrl.text.trim();
    final cap = typed.isEmpty
        ? 0.0
        : parseAmount(typed) ?? _settings.monthlyBudget;
    if (cap <= 0) return null;
    final now = DateTime.now();
    final spent = context.read<FinanceProvider>().budgetSpentInMonth(
      DateTime(now.year, now.month),
    );
    return 'This month: ${fmtMoneyTidy(spent)} of '
        '${fmtMoneyTidy(cap)} (${(spent / cap * 100).round()}%)';
  }

  @override
  Widget build(BuildContext context) {
    return FrostedPanel(
      radius: BorderRadius.circular(AppRadius.card),
      child: Padding(
        // Generous top inset: the cap field's floating label must not touch
        // the panel's clipped edge.
        padding: const EdgeInsets.fromLTRB(16, 18, 16, 12),
        child: Column(
          children: [
            TextField(
              controller: _capCtrl,
              focusNode: _capFocus,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              textInputAction: TextInputAction.done,
              decoration: InputDecoration(
                labelText: 'Monthly cap',
                // The theme's borderless outline floats the label onto the
                // box's top edge, half outside the fill. A borderless
                // underline keeps it inside; focus draws the accent line.
                border: const UnderlineInputBorder(
                  borderRadius: BorderRadius.all(
                    Radius.circular(AppRadius.control),
                  ),
                  borderSide: BorderSide.none,
                ),
                enabledBorder: const UnderlineInputBorder(
                  borderRadius: BorderRadius.all(
                    Radius.circular(AppRadius.control),
                  ),
                  borderSide: BorderSide.none,
                ),
                focusedBorder: UnderlineInputBorder(
                  borderRadius: const BorderRadius.all(
                    Radius.circular(AppRadius.control),
                  ),
                  borderSide: BorderSide(
                    color: Theme.of(context).colorScheme.primary,
                    width: 1.5,
                  ),
                ),
                prefixText: '₹ ',
                helperText: _saved
                    ? 'Saved'
                    : 'Leave blank to turn the budget off',
                errorText: _capError,
                suffixIcon: InfoTip(
                  title: 'Monthly cap',
                  message:
                      'Counts confirmed spending only. Pending imports, '
                      'transfers and card bill payments are left out, and a '
                      'split bill counts only your share.',
                  example: _capExample,
                  link: const InfoLink(
                    prompt: 'Where does this show?',
                    label: 'Open the dashboard',
                    onTap: goDashboard,
                  ),
                ),
              ),
              // Unfocus (not just commit): pressing Done closes the keyboard
              // but leaves the field focused, and a focused field yanks the
              // scroll position back to itself ("keep caret visible") on
              // every later rebuild or inset change — the scroll-glitch bug.
              // Unfocusing also commits, via the focus listener.
              onSubmitted: (_) => _capFocus.unfocus(),
              onTapOutside: (_) => _capFocus.unfocus(),
            ),
          ],
        ),
      ),
    );
  }
}

/// User-defined spend limits: a tap edits, and Delete lives in the editor;
/// adding goes through the Cockpit FAB. The category/group pickers live in
/// the dialog; progress renders on the dashboard.
class _CustomBudgetsSection extends StatelessWidget {
  const _CustomBudgetsSection();

  /// What [b] counts, and its limit.
  static (String, String) _facts(SpendBudget b) {
    if (b.tag case final tag?) {
      return switch (b.range) {
        final r? => (
          'Tagged $tag',
          '${fmtMoneyTidy(b.limit)} for ${fmtDayRange(r, DateTime.now())}',
        ),
        null => ('Tagged $tag', '${fmtMoneyTidy(b.limit)} a month'),
      };
    }
    final n = b.categoryIds.length;
    final scope = b.mode == BudgetMode.include
        ? 'Only $n ${n == 1 ? 'category' : 'categories'}'
        : (n == 0
              ? 'All spending'
              : 'All except $n ${n == 1 ? 'category' : 'categories'}');
    return (scope, '${fmtMoneyTidy(b.limit)} a month');
  }

  @override
  Widget build(BuildContext context) {
    final finance = context.watch<FinanceProvider>();
    final scheme = Theme.of(context).colorScheme;

    String subtitle(SpendBudget b) => '${_facts(b).$1} · ${_facts(b).$2}';

    return FrostedPanel(
      radius: BorderRadius.circular(AppRadius.card),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 8, 8, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // No button: the tab's 'New budget' FAB is the add flow.
            if (finance.budgets.isEmpty)
              const EmptyState(
                compact: true,
                icon: Icons.track_changes,
                message: 'No budgets yet.',
              ),
            for (final b in finance.budgets)
              ListTile(
                dense: true,
                onTap: () =>
                    showBudgetDialog(context, existing: b, allowDelete: true),
                leading: CircleAvatar(
                  radius: 16,
                  backgroundColor: scheme.primary.withValues(alpha: 0.15),
                  child: Icon(
                    budgetIcon(b),
                    color: categoryGlyphColor(context, scheme.primary),
                    size: 18,
                  ),
                ),
                title: Text(b.name),
                subtitle: Text(
                  subtitle(b),
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                trailing: rowChevron(context),
              ),
          ],
        ),
      ),
    );
  }
}

/// Manual monthly reminders: a tap edits, and Delete lives in the editor;
/// adding goes through the Cockpit FAB. The editor lives in widgets/ so the
/// dashboard's Upcoming card shares it.
class _RemindersSection extends StatelessWidget {
  const _RemindersSection();

  static List<String> _facts(Reminder r, DateTime now) => [
    reminderCycleLabel(r),
    if (r.expectedAmount != null) fmtMoneyTidy(r.expectedAmount!),
    if (r.autoAdd) 'adds itself',
    // A one-time reminder past its date or paid needs nothing more; it
    // stays listed so it can be deleted.
    if (reminderFinished(r, now))
      'done'
    else if (reminderPaidThisPeriod(r, now))
      'paid',
  ];

  /// Only a real mark: Add it for me before its start date reads as paid
  /// too.
  static bool _markedPaid(Reminder r, DateTime now) =>
      r.lastPaidMonth != null && reminderPaidThisPeriod(r, now);

  @override
  Widget build(BuildContext context) {
    final finance = context.watch<FinanceProvider>();
    final now = DateTime.now();

    Widget details(Reminder r) => Text(
      _facts(r, now).join(' · '),
      style: Theme.of(context).textTheme.bodySmall,
    );

    // The lasting way back from a paid mark once its toast is gone.
    Widget? unpaidButton(Reminder r) => !_markedPaid(r, now)
        ? null
        : TextButton(
            onPressed: () => _markUnpaid(context, r),
            child: const Text('Mark unpaid'),
          );
    // At large text the button takes a line under the subtitle, so the
    // name keeps its width.
    final stacked = isLargeTextScale(context);

    return FrostedPanel(
      radius: BorderRadius.circular(AppRadius.card),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 8, 8, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // No button: the tab's 'New reminder' FAB is the add flow.
            if (finance.reminders.isEmpty)
              const EmptyState(
                compact: true,
                icon: Icons.event_repeat_outlined,
                message: 'No reminders yet.',
              ),
            for (final r in finance.reminders)
              ListTile(
                dense: true,
                onTap: () =>
                    showReminderEditor(context, existing: r, allowDelete: true),
                leading: CircleAvatar(
                  radius: 16,
                  backgroundColor: categoryById(
                    r.categoryId,
                  ).color.withValues(alpha: 0.15),
                  child: Icon(
                    categoryById(r.categoryId).icon,
                    color: categoryGlyphColor(
                      context,
                      categoryById(r.categoryId).color,
                    ),
                    size: 18,
                  ),
                ),
                title: Text(r.name),
                subtitle: stacked && unpaidButton(r) != null
                    ? Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [details(r), unpaidButton(r)!],
                      )
                    : details(r),
                trailing: stacked
                    ? null
                    : Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [?unpaidButton(r), ?rowChevron(context)],
                      ),
              ),
            if (finance.reminders.any(reminderIsBigBill))
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                child: Text(
                  'Quarterly, half-yearly and yearly reminders with an amount '
                  'also show in Big bills ahead on the Ahead tab.',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// Steps the paid mark back one period (a one-time reminder loses it) and
  /// offers Undo, which marks that month paid again.
  Future<void> _markUnpaid(BuildContext context, Reminder r) async {
    final finance = context.read<FinanceProvider>();
    final before = r.lastPaidMonth;
    if (before == null) return;
    // The toast first: the rebuild drops this row's button, and the toast
    // needs a mounted context.
    showUndoSnackBar(
      context,
      'Marked "${r.name}" unpaid',
      () => finance.markReminderPaid(r.id, DateTime.parse('$before-01')),
      icon: Icons.undo,
    );
    await finance.unmarkLatestReminderPaid(r.id);
  }
}
