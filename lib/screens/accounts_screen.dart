import 'dart:async';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../look/account_block.dart';
import '../look/look_colors.dart';
import '../look/look_parts.dart';
import '../look/look_sheets.dart' show payWords;
import '../look/map_layout.dart' show kMapGap;
import '../look/space_paint.dart' show SpaceBlockPainter;
import '../models/account.dart';
import '../models/transaction.dart';
import '../providers/finance_provider.dart';
import '../providers/settings_provider.dart';
import '../services/card_bill.dart';
import '../services/card_rewards.dart' show cardCycleOf;
import '../widgets/card_limit_card.dart';
import '../widgets/card_spend_chart.dart';
import '../services/notification_service.dart';
import '../services/savings_goal.dart';
import '../services/sms_parser.dart';
import '../utils/app_theme.dart';
import '../utils/contrast.dart';
import '../utils/format.dart';
import '../utils/money_colors.dart';
import '../utils/text_scale.dart';
import '../widgets/picker_sheet.dart';
import '../widgets/animated_fold.dart';
import '../widgets/balance_breakdown.dart';
import '../widgets/dashboard_fold.dart' show DashboardFoldScope;
import '../widgets/dispose_scope.dart';
import '../widgets/editor_sheet.dart';
import '../widgets/emi_plan_editor.dart';
import '../widgets/empty_state.dart';
import '../widgets/glossy.dart';
import '../widgets/grouped_surface.dart';
import '../widgets/info_tip.dart';
import '../widgets/link_pill.dart';
import '../widgets/motion.dart';
import '../widgets/one_field_dialog.dart';
import '../widgets/pdf_export_flow.dart';
import '../widgets/section_header.dart';
import '../widgets/section_label.dart';
import '../widgets/status_dot.dart';
import '../widgets/undo_snackbar.dart';
import 'app_nav.dart';
import 'card_rewards_page.dart';
import 'dashboard_screen.dart'
    show markCardPaid, markCardUnpaid, showCardPaymentDialog;
import 'home_app_bar.dart' show HomeMenu;
import 'transactions_screen.dart' show TxFilterRequest, openLookPayments;

part '../look/accounts_page.dart';

class AccountsScreen extends StatefulWidget {
  /// Tapping an account jumps to its filtered transaction list.
  final void Function(String accountId) onViewAccount;

  const AccountsScreen({super.key, required this.onViewAccount});

  @override
  State<AccountsScreen> createState() => _AccountsScreenState();
}

class _AccountsScreenState extends State<AccountsScreen> {
  AccountType? _typeFilter; // null = all

  /// Order the pager steps through, and its chips: Cash right after All,
  /// and Savings, each only while there is such an account, open or closed
  /// ([_orderFor]).
  List<AccountType?> _filterOrder = _orderFor(null);

  /// The pages for [finance]'s accounts; every page when null.
  static List<AccountType?> _orderFor(FinanceProvider? finance) {
    bool savings(Account a) => a.type == AccountType.savings;
    bool cash(Account a) => a.isCash;
    final hasSavings =
        finance == null ||
        finance.openAccounts.any(savings) ||
        finance.closedAccounts.any(savings);
    final hasCash =
        finance == null ||
        finance.openAccounts.any(cash) ||
        finance.closedAccounts.any(cash);
    return [
      null,
      if (hasCash) AccountType.cash,
      AccountType.bank,
      AccountType.creditCard,
      if (hasSavings) AccountType.savings,
      AccountType.wallet,
    ];
  }

  static String _chipLabel(AccountType? t) => switch (t) {
    null => 'All',
    AccountType.bank => 'Banks',
    AccountType.creditCard => 'Cards',
    // Never a chip of its own: debit cards list under Cards.
    AccountType.debitCard => 'Debit cards',
    AccountType.savings => 'Savings',
    AccountType.wallet => 'Wallets',
    AccountType.cash => 'Cash',
  };

  /// [t]'s page, or All's when [t] has no page.
  int _pageOf(AccountType? t) {
    final i = _filterOrder.indexOf(t);
    return i < 0 ? 0 : i;
  }

  late final PageController _pageCtrl = PageController();

  /// The one kind of account the new look's page shows; null for all.
  AccountType? _kind;
  final _accountsScroll = ScrollController();
  final Map<AccountType?, GlobalKey> _kindChips = {};

  /// setState for the new look's half of this State (accounts_page.dart).
  void _update(VoidCallback change) => setState(change);

  @override
  void initState() {
    super.initState();
    // Tooltip links can land on a given page (e.g. Savings). Post-frame:
    // the jump arrives alongside the home tab switch that reveals us.
    AppNav.instance.attachAccounts(
      this,
      showType: (t) => WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && isNewLook(context)) {
          _openKind(t);
        } else if (mounted && _pageCtrl.hasClients) {
          _pageCtrl.jumpToPage(_pageOf(t));
        }
      }),
      showCard: _showCard,
    );
    // The "This page" part of Home's ⋮ menu. The entries never change, and
    // each reads the ledger when tapped.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final card = AppNav.instance.takePendingAccountCard();
      if (card != null) _showCard(card);
      AppNav.instance.pageMenu.publish(this, kHomeTabAccounts, [
        PageMenuAction(
          icon: Icons.add,
          label: 'New account',
          // Same as the floating button on this tab.
          onTap: () => showAddAccountDialog(context),
        ),
        PageMenuAction(
          icon: Icons.account_balance_wallet_outlined,
          label: 'Balance breakdown',
          onTap: () => showBalanceBreakdownSheet(
            context,
            context.read<FinanceProvider>(),
          ),
        ),
        PageMenuAction(
          icon: Icons.picture_as_pdf_outlined,
          label: 'Statement (PDF)',
          // The PDF report Settings, Backup makes.
          onTap: () =>
              exportPdfWithRange(context, context.read<FinanceProvider>()),
        ),
      ]);
    });
  }

  /// The Card cycle widget's or a low balance alert's tap: [id]'s page, then
  /// after its frame the tile brought into view by its own list, never the
  /// pager, which would be left off its page. The key is built from the
  /// stored account's id: a GlobalObjectKey matches by identity, and [id]
  /// came over the channel.
  void _showCard(String id) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (isNewLook(context)) {
        if (context.read<FinanceProvider>().accountById(id) != null) {
          showLookAccount(context, id);
        }
        return;
      }
      if (!_pageCtrl.hasClients) return;
      final account = context.read<FinanceProvider>().accountById(id);
      _pageCtrl.jumpToPage(_pageOf(account?.type ?? AccountType.creditCard));
      if (account == null) return;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final ctx = GlobalObjectKey(account.id).currentContext;
        final box = ctx?.findRenderObject();
        if (!mounted || ctx == null || box == null) return;
        Scrollable.maybeOf(ctx)?.position.ensureVisible(box, alignment: 0.1);
      });
      // Already on the page: the jump changes nothing and draws no frame.
      WidgetsBinding.instance.ensureVisualUpdate();
    });
    // A widget tap with Accounts already showing arrives after its frame,
    // and nothing else asks for the next one.
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  @override
  void dispose() {
    AppNav.instance.detachAccounts(this);
    AppNav.instance.pageMenu.detach(this);
    _pageCtrl.dispose();
    _accountsScroll.dispose();
    super.dispose();
  }

  /// A chip tap's slide in progress: the pages it passes must not select
  /// their chips on the way.
  bool _sliding = false;

  void _setTypeFilter(AccountType? t) {
    if (t == _typeFilter) return;
    setState(() {
      _typeFilter = t;
      _sliding = true;
    });
    _pageCtrl
        .animateToPage(
          _filterOrder.indexOf(t),
          duration: const Duration(milliseconds: 300),
          curve: Curves.easeOutCubic,
        )
        .whenComplete(() => _sliding = false);
  }

  @override
  Widget build(BuildContext context) {
    final finance = context.watch<FinanceProvider>();
    if (watchNewLook(context)) return _accountsPage(finance);
    final scheme = Theme.of(context).colorScheme;

    // The first savings account added, or the last one gone, adds or drops
    // the Savings page: the pager follows the chip that stays selected, or
    // All when Savings itself went.
    final order = _orderFor(finance);
    if (!listEquals(order, _filterOrder)) {
      _filterOrder = order;
      if (!order.contains(_typeFilter)) _typeFilter = null;
      final page = _pageOf(_typeFilter);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _pageCtrl.hasClients) _pageCtrl.jumpToPage(page);
      });
    }

    final net = finance.netWorth;
    // The accounts the net figure is made of: savings and asset accounts
    // are left out of it, so they are left out of the count too.
    final netAccounts = finance.netAccountCount;
    // What each net line sums, exactly.
    final bankCount = finance.bankBalanceCount;
    final cardCount = finance.cardOutstandingCount;
    final cardDue = finance.cardOutstandingTotal;
    final netLines = <_NetLine>[
      if (bankCount > 0)
        _NetLine(
          label: Text(
            'In $bankCount bank${bankCount == 1 ? '' : 's'}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          amount: fmtMoney(finance.bankBalanceTotal),
        ),
      if (finance.cashBalanceCount > 0)
        _NetLine(
          label: const Text(
            'Cash in hand',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          amount: fmtMoney(finance.cashBalanceTotal),
        ),
      if (cardCount > 0)
        _NetLine(
          label: Text(
            'Due on $cardCount card${cardCount == 1 ? '' : 's'}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          amount: '−${fmtMoney(cardDue)}',
          color: moneyColor(context, type: TxType.expense),
        ),
      // Money the banks owe back adds to the net, in the user's favour.
      if (finance.cardCreditTotal > 0)
        _NetLine(
          label: const Text(
            'Credit on cards',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          amount: fmtMoney(finance.cardCreditTotal),
          color: moneyColor(context, type: TxType.income),
        ),
    ];

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
          // InkWell, not GestureDetector: ripple + button semantics.
          child: FrostedPanel(
            radius: BorderRadius.circular(AppRadius.card),
            child: InkWell(
              borderRadius: BorderRadius.circular(AppRadius.card),
              onTap: () => showBalanceBreakdownSheet(context, finance),
              child: Padding(
                padding: const EdgeInsets.all(AppSpace.card),
                child: Row(
                  children: [
                    Icon(
                      Icons.account_balance_wallet,
                      size: 32,
                      color: scheme.primary,
                    ),
                    const SizedBox(width: 16),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          // The headline stays plain; the card line is money
                          // out, in the expense colour, as in Balance
                          // breakdown. Scales down rather than cutting
                          // digits at large text, as the Dashboard's
                          // balance.
                          FittedBox(
                            fit: BoxFit.scaleDown,
                            alignment: Alignment.centerLeft,
                            child: MorphingAmount(
                              value: net,
                              style: TextStyle(
                                fontSize: 24,
                                fontWeight: FontWeight.w700,
                                color: scheme.onSurface,
                              ),
                            ),
                          ),
                          // The label opens its tip; the rest of the card
                          // still opens the breakdown.
                          if (netLines.isEmpty)
                            InfoLabel(
                              // The chevron says the card opens the breakdown.
                              label: Text(
                                netAccounts == 1
                                    ? 'Net across 1 bank or card account'
                                    : 'Net across $netAccounts bank and card '
                                          'accounts',
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                              tip: _netTip(
                                example: () =>
                                    '${fmtMoney(finance.bankBalanceTotal)} in '
                                    'banks − '
                                    '${fmtMoney(finance.cardOutstandingTotal)} '
                                    'on cards = ${fmtMoney(finance.netWorth)}',
                              ),
                            )
                          else ...[
                            const SizedBox(height: 4),
                            // The first line's label carries the tip; the
                            // lines say what the sum is made of.
                            for (final (i, line) in netLines.indexed)
                              i == 0
                                  ? _NetLine(
                                      label: InfoLabel(
                                        label: line.label,
                                        tip: _netTip(),
                                      ),
                                      amount: line.amount,
                                      color: line.color,
                                    )
                                  : line,
                          ],
                        ],
                      ),
                    ),
                    Icon(Icons.chevron_right, color: scheme.onSurfaceVariant),
                  ],
                ),
              ),
            ),
          ),
        ),
        // Type filter: All / Bank / Cards / Savings / Wallets, Savings only
        // with a savings account to show.
        // Pills, not a boxed segmented bar: a swipe sets the selection
        // through onPageChanged, a tap animates the pager there.
        // Edge to edge: the strip scrolls off the screen's edge.
        Align(
          alignment: Alignment.centerLeft,
          child: ChipTabs<AccountType?>(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            options: [for (final t in order) (t, _chipLabel(t))],
            selected: _typeFilter,
            onChanged: _setTypeFilter,
          ),
        ),
        Expanded(
          child: PageView(
            controller: _pageCtrl,
            onPageChanged: (i) {
              if (!_sliding) setState(() => _typeFilter = _filterOrder[i]);
            },
            children: [
              for (final t in _filterOrder) _buildPage(finance, scheme, t),
            ],
          ),
        ),
      ],
    );
  }

  /// Wallets grouped by service ("Amazon Pay"), alphabetically, each group
  /// headed by its name and, for two or more wallets, their ₹ total;
  /// wallets with no service come last, under "Other wallets".
  List<Widget> _walletGroups(FinanceProvider finance, List<Account> wallets) {
    return [
      for (final (service, group) in _walletsByService(wallets)) ...[
        _WalletServiceHeader(
          service: service,
          total: group.length > 1
              ? group.fold<double>(0.0, (s, a) => s + finance.accountBalance(a))
              : null,
        ),
        ..._cardRun(group),
      ],
    ];
  }

  static List<(String, List<Account>)> _walletsByService(
    List<Account> wallets,
  ) {
    final groups = <String, List<Account>>{};
    for (final a in wallets) {
      (groups[a.service?.trim().toLowerCase() ?? ''] ??= []).add(a);
    }
    final keys = groups.keys.toList()
      ..sort((a, b) {
        if (a.isEmpty != b.isEmpty) return a.isEmpty ? 1 : -1;
        return a.compareTo(b);
      });
    return [
      for (final k in keys)
        (
          k.isEmpty ? 'Other wallets' : groups[k]!.first.service!.trim(),
          groups[k]!,
        ),
    ];
  }

  /// The open Cash accounts as one card: the Cash in hand total with Count
  /// cash on top, then a row per account. Nothing for an empty list.
  List<Widget> _cashGroup(FinanceProvider finance, List<Account> cash) {
    if (cash.isEmpty) return const [];
    return [
      _CashInHandCard(total: finance.cashBalanceTotal),
      for (final (i, a) in cash.indexed)
        _AccountCard(
          account: a,
          onView: widget.onViewAccount,
          first: false,
          last: i == cash.length - 1,
        ),
    ];
  }

  /// [accounts] drawn as one card, a row each: the first rounds the top
  /// corners, the last the bottom. [closed] dims them, as closed accounts.
  /// [bankPage] says they list on Banks.
  List<Widget> _cardRun(
    List<Account> accounts, {
    bool closed = false,
    bool bankPage = false,
  }) {
    Widget card(int i, Account a) => _AccountCard(
      // For [_showCard]. Credit cards list on All and on Cards, which never
      // sit side by side in the pager. A bank's tile has the key on Banks
      // only: All is its neighbour, and mid-swipe two tiles would hold it.
      key: a.isCard || bankPage ? GlobalObjectKey(a.id) : null,
      account: a,
      onView: widget.onViewAccount,
      first: i == 0,
      last: i == accounts.length - 1,
    );
    return [
      for (final (i, a) in accounts.indexed)
        if (closed) Opacity(opacity: 0.6, child: card(i, a)) else card(i, a),
    ];
  }

  /// One pager page. Computes its own filtered lists for [t]: during a drag
  /// the neighbor page is alive too and must show its own filter, not
  /// [_typeFilter].
  Widget _buildPage(
    FinanceProvider finance,
    ColorScheme scheme,
    AccountType? t,
  ) {
    // The Cards page lists credit cards, then debit cards.
    bool visible(Account a) =>
        t == null ||
        a.type == t ||
        (t == AccountType.creditCard && a.isDebitCard);
    List<Account> debitLast(Iterable<Account> list) => [
      ...list.where((a) => !a.isDebitCard),
      ...list.where((a) => a.isDebitCard),
    ];
    final accounts = debitLast(finance.openAccounts.where(visible));
    final closed = debitLast(finance.closedAccounts.where(visible));
    // Transparent ColoredBox: the empty state is shrink-wrapped, and a
    // PageView only receives drags that hit its subtree — blank regions
    // need an opaque hit-test surface or a swipe there would die.
    return ColoredBox(
      color: Colors.transparent,
      child: accounts.isEmpty && closed.isEmpty
          ? EmptyState(
              icon: Icons.account_balance_wallet_outlined,
              message: t != null
                  ? (t == AccountType.wallet
                        ? 'No wallets yet.'
                        : 'No ${t.label.toLowerCase()} accounts yet.')
                  : AppNav.instance.canImportSms
                  ? 'No accounts yet.\n\nAccounts are found from the '
                        'account and card numbers in your bank SMS.'
                  : 'No accounts yet.',
              // The floating button adds; the empty page offers the import.
              actionLabel: AppNav.instance.canImportSms ? 'Import SMS' : null,
              actionIcon: Icons.sms_outlined,
              onAction: AppNav.instance.canImportSms
                  ? () => AppNav.instance.importSms(context)
                  : null,
            )
          : Builder(
              builder: (context) {
                // Flat heterogeneous list (Rules-tab pattern): open
                // cards, then a muted closed section. Closed cards keep
                // full tap/menu behavior, only dimmed. The All view
                // groups open accounts by type under section headers;
                // a filtered view IS one type, so it stays flat. Each
                // run of cards between two headers draws as one card.
                final wallets = [
                  for (final a in accounts)
                    if (a.isWallet) a,
                ];
                final cash = [
                  for (final a in accounts)
                    if (a.isCash) a,
                ];
                final items = <Widget>[
                  if (t == null) ...[
                    if (cash.isNotEmpty) ...[
                      UppercaseSectionHeader(
                        'Cash',
                        color: scheme.onSurfaceVariant,
                      ),
                      ..._cashGroup(finance, cash),
                    ],
                    // Cards: credit cards, then debit cards, in one run.
                    for (final (types, header) in const [
                      ([AccountType.bank], 'Banks'),
                      (
                        [AccountType.creditCard, AccountType.debitCard],
                        'Cards',
                      ),
                      ([AccountType.savings], 'Savings & assets'),
                    ]) ...[
                      if (accounts.any((a) => types.contains(a.type))) ...[
                        UppercaseSectionHeader(
                          header,
                          color: scheme.onSurfaceVariant,
                        ),
                        ..._cardRun([
                          for (final type in types)
                            for (final a in accounts)
                              if (a.type == type) a,
                        ]),
                      ],
                    ],
                    if (wallets.isNotEmpty) ...[
                      UppercaseSectionHeader(
                        'Wallets',
                        color: scheme.onSurfaceVariant,
                      ),
                      ..._walletGroups(finance, wallets),
                    ],
                  ] else if (t == AccountType.wallet)
                    ..._walletGroups(finance, wallets)
                  else if (t == AccountType.cash)
                    ..._cashGroup(finance, cash)
                  else
                    ..._cardRun(accounts, bankPage: t == AccountType.bank),
                  if (closed.isNotEmpty) ...[
                    // The header's own inset, less the 4dp the tip label
                    // adds above and below the 11px text.
                    Padding(
                      padding: const EdgeInsets.fromLTRB(20, 16, 20, 2),
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: InfoLabel(
                          label: UppercaseSectionHeader(
                            'Closed accounts',
                            color: scheme.onSurfaceVariant,
                            padding: EdgeInsets.zero,
                          ),
                          tip: const InfoTip(
                            title: 'Closed accounts',
                            message:
                                'Closed accounts are left out of totals, '
                                'pickers and Upcoming. They keep their '
                                'history and linked numbers, so new alerts '
                                'still land on them. Reopen one from its '
                                'More menu.',
                          ),
                        ),
                      ),
                    ),
                    ..._cardRun(closed, closed: true),
                  ],
                ];
                return ListView.builder(
                  // Room for the last row to scroll clear of the floating
                  // Add button.
                  padding: const EdgeInsets.only(top: 4, bottom: 120),
                  // Every row built, so a Card cycle widget tap finds a
                  // card far down the page by its key (a few tens of rows
                  // at most).
                  scrollCacheExtent: const ScrollCacheExtent.pixels(100000),
                  itemCount: items.length,
                  itemBuilder: (context, i) => items[i],
                );
              },
            ),
    );
  }
}

/// The top of the Cash group: the cash in hand across every open Cash
/// account, large, with Count cash to set what is in hand now.
class _CashInHandCard extends StatelessWidget {
  final double total;

  const _CashInHandCard({required this.total});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
      child: GroupedSurface(
        first: true,
        last: false,
        child: Padding(
          padding: const EdgeInsets.all(AppSpace.card),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Cash in hand',
                style: TextStyle(color: scheme.onSurfaceVariant),
              ),
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: MorphingAmount(
                  value: total,
                  style: TextStyle(
                    fontSize: 28,
                    fontWeight: FontWeight.w800,
                    color: scheme.onSurface,
                  ),
                ),
              ),
              const SizedBox(height: 8),
              FilledButton.tonalIcon(
                icon: const Icon(Icons.calculate_outlined, size: 18),
                label: const Text('Count cash'),
                onPressed: () => showCountCashDialog(context),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// What an emptied account ([FinanceProvider.isOrphanedAccount]) says, on
/// the open card and in the closed card's info mark. The middle sentence
/// only when a set figure stopped counting: a card's is what it owes, and
/// a savings account's never counted in net balance. [drawsFrom] is a debit
/// card's live link ([FinanceProvider.linkedAccountOf]), so a card whose
/// bank was closed reads as unlinked here, as it does in the totals.
String _orphanedHint(Account a, {Account? drawsFrom}) {
  final figure = a.manualBalance == null
      ? null
      : a.isCard
      ? 'set outstanding'
      : a.type == AccountType.bank || (a.isDebitCard && drawsFrom == null)
      ? 'set balance'
      : null;
  return [
    'No transactions use this account.',
    if (figure != null) 'Its $figure no longer counts in net balance.',
    'Merge it into the account that has its transactions, or delete it.',
  ].join(' ');
}

/// The closed card row's line under what it owes, in Next 7 days' words:
/// "Due 22 Dec · in 6 days", or "Overdue · was due 22 Dec", urgent ones in
/// the open card's weight with its red dot. This page lists every card, so a
/// bill not generated yet ("Bill generates 3 Jan · due 22 Jan") and a paid
/// one still owing ("Next bill 3 Jan · due 22 Jan") show too, muted. With no
/// due day, a "Set due day" link to the card's cycle dialog. Null when the
/// card owes nothing, is in credit or its outstanding is unknown: the same
/// threshold as the amount, so "Nothing due" never has a date under it.
Widget? _cardDueLine(BuildContext context, Account account, double? owed) {
  if (owed == null || owed <= 0.005 || account.isClosed) return null;
  final scheme = Theme.of(context).colorScheme;
  if (account.dueDay == null) {
    // Its own tap, so the row's tap still opens the card everywhere else:
    // a button to TalkBack, 48dp tall, as wide as its words.
    return Semantics(
      container: true,
      button: true,
      child: InkWell(
        onTap: () => showCardCycleDialog(context, account),
        borderRadius: BorderRadius.circular(AppRadius.control),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: Align(
            alignment: Alignment.centerLeft,
            widthFactor: 1,
            heightFactor: 1,
            child: Padding(
              padding: const EdgeInsets.only(right: 8),
              child: Text(
                'Set due day',
                style: TextStyle(
                  color: accentTextColor(context),
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
  final s = cardBillStatus(account, DateTime.now());
  if (s == null) return null;
  final style = TextStyle(
    color: s.urgent ? scheme.onSurface : scheme.onSurfaceVariant,
    fontWeight: s.urgent ? FontWeight.w600 : null,
    fontSize: 12,
  );
  final line = Text(
    s.phase == CardBillPhase.paid
        ? cardBillNextLine(s)
        : cardBillSubtitle(s, withStatement: false),
    style: style,
  );
  if (!s.urgent) return line;
  // The dot centred on one line of the text, so a wrapped line keeps it
  // beside the first.
  return Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      ExcludeSemantics(
        child: Stack(
          alignment: Alignment.center,
          children: [
            Text(' ', style: style),
            StatusDot(color: scheme.error),
          ],
        ),
      ),
      const SizedBox(width: 6),
      Flexible(child: line),
    ],
  );
}

/// One account: collapsed to its name and one figure (the balance, or what
/// a card owes) until tapped; open, today's full details and a way into its
/// transactions. Which cards are open is remembered ([SettingsProvider]).
/// A row of its section's card: [first] and [last] say where it sits in the
/// run, so only the ends round off.
class _AccountCard extends StatelessWidget {
  final Account account;
  final void Function(String accountId) onView;
  final bool first;
  final bool last;

  const _AccountCard({
    super.key,
    required this.account,
    required this.onView,
    required this.first,
    required this.last,
  });

  @override
  Widget build(BuildContext context) {
    final finance = context.watch<FinanceProvider>();
    final settings = context.read<SettingsProvider>();
    final expanded = context.select<SettingsProvider, bool>(
      (s) => s.isAccountExpanded(account.id),
    );
    final scheme = Theme.of(context).colorScheme;
    final isCard = account.isCard;
    // A linked debit card has no balance of its own: its money is its
    // bank's. Unlinked, it shows its own balance, as a bank does.
    final drawsFrom = finance.linkedAccountOf(account);
    // A bank's count takes in its linked debit cards' rows, as its balance
    // and View transactions do.
    final txCount = finance.balanceTransactionCount(account);
    final orphaned = finance.isOrphanedAccount(account);
    final muted = TextStyle(color: scheme.onSurfaceVariant, fontSize: 12);
    // What the card owes now; EMI not billed yet gets its own line.
    final double? owed = isCard ? finance.cardDue(account) : null;
    final emiFacts = isCard ? cardEmiFacts(finance, account) : null;
    final dueLine = isCard ? _cardDueLine(context, account, owed) : null;
    final String figure;
    if (drawsFrom != null) {
      figure = '${fmtMoney(finance.accountSpentThisMonth(account))} this month';
    } else if (isCard) {
      // Read only when the outstanding is unknown, since a known one draws
      // its own row below: name the same blocker the open card explains.
      figure =
          finance.accountProvenance(account).blocker ==
              OutstandingBlocker.noAlert
          ? 'No balance yet'
          : 'Limit needed';
    } else {
      figure = fmtMoney(finance.accountBalance(account));
    }
    // Among two or more Cash accounts, the one ATM withdrawals go to says so.
    final cashDefault =
        account.isCash &&
        finance.cashBalanceCount >= 2 &&
        finance.defaultCashAccount?.id == account.id;

    return Padding(
      padding: EdgeInsets.fromLTRB(16, first ? 6 : 0, 16, last ? 6 : 0),
      child: GroupedSurface(
        first: first,
        last: last,
        // TalkBack says whether the card is open.
        child: Semantics(
          expanded: expanded,
          // No radius of its own: the surface clips the ripple to its
          // corners.
          child: InkWell(
            onTap: () => settings.setAccountExpanded(account.id, !expanded),
            child: Padding(
              padding: const EdgeInsets.all(AppSpace.card),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        width: 40,
                        height: 40,
                        decoration: BoxDecoration(
                          color: scheme.primary.withValues(alpha: 0.15),
                          borderRadius: BorderRadius.circular(
                            AppRadius.control,
                          ),
                        ),
                        child: Icon(
                          account.icon,
                          color: categoryGlyphColor(context, scheme.primary),
                          size: 21,
                        ),
                      ),
                      const SizedBox(width: 12),
                      // Name over figure, each with the full width: side by
                      // side, a long name and a shrink-to-fit figure left
                      // every card's amount a different size.
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              // Under its service header a wallet is its
                              // login; closed, it has no header to lean on.
                              account.isWallet && account.isClosed
                                  ? account.displayName
                                  : account.name,
                              style: Theme.of(context).textTheme.titleMedium,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            // No type: the section header or the type
                            // filter above already names it.
                            if (expanded)
                              Text(
                                '$txCount transaction'
                                '${txCount == 1 ? '' : 's'}',
                                style: muted,
                              )
                            else
                              // Shrinks only past the full width (a huge
                              // font): cut off, a balance hides its digits.
                              FittedBox(
                                fit: BoxFit.scaleDown,
                                alignment: Alignment.centerLeft,
                                // Cards share one section, so a debit card
                                // says what it is; its month's spend is
                                // money out, in red.
                                child: cashDefault
                                    ? Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Text(
                                            'Default · ',
                                            style: TextStyle(
                                              color: scheme.onSurfaceVariant,
                                            ),
                                          ),
                                          Text(
                                            figure,
                                            style: const TextStyle(
                                              fontWeight: FontWeight.w600,
                                            ),
                                          ),
                                        ],
                                      )
                                    : account.isDebitCard
                                    ? Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Text(
                                            'Debit card · ',
                                            style: TextStyle(
                                              color: scheme.onSurfaceVariant,
                                            ),
                                          ),
                                          Text(
                                            figure,
                                            style: TextStyle(
                                              fontWeight: FontWeight.w600,
                                              // ₹0 stays plain: nothing went
                                              // out to colour.
                                              color:
                                                  drawsFrom != null &&
                                                      finance.accountSpentThisMonth(
                                                            account,
                                                          ) >
                                                          0
                                                  ? moneyColor(
                                                      context,
                                                      type: TxType.expense,
                                                    )
                                                  : null,
                                            ),
                                          ),
                                        ],
                                      )
                                    // What a card owes reads as money out:
                                    // a minus, the expense colour and the
                                    // word due.
                                    : isCard && owed != null
                                    ? (owed > 0.005
                                          ? Row(
                                              mainAxisSize: MainAxisSize.min,
                                              children: [
                                                Text(
                                                  '−${fmtMoney(owed)}',
                                                  style: TextStyle(
                                                    fontWeight: FontWeight.w600,
                                                    color: moneyColor(
                                                      context,
                                                      type: TxType.expense,
                                                    ),
                                                  ),
                                                ),
                                                Text(' due', style: muted),
                                              ],
                                            )
                                          // In credit: money in the user's
                                          // favour, in the income green.
                                          : owed < -0.005
                                          ? Row(
                                              mainAxisSize: MainAxisSize.min,
                                              children: [
                                                Text(
                                                  fmtMoney(-owed),
                                                  style: TextStyle(
                                                    fontWeight: FontWeight.w600,
                                                    color: moneyColor(
                                                      context,
                                                      type: TxType.income,
                                                    ),
                                                  ),
                                                ),
                                                Text(
                                                  ' credit balance',
                                                  style: muted,
                                                ),
                                              ],
                                            )
                                          : const Text(
                                              'Nothing due',
                                              style: TextStyle(
                                                fontWeight: FontWeight.w600,
                                              ),
                                            ))
                                    : Text(
                                        figure,
                                        style: const TextStyle(
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                              ),
                            if (!expanded && dueLine != null) dueLine,
                            if (!expanded && emiFacts != null)
                              FactLines(emiFacts, style: muted),
                          ],
                        ),
                      ),
                      // One tap to the list from the closed row; the open
                      // card keeps its own button.
                      if (!expanded)
                        IconButton(
                          tooltip: 'View transactions',
                          icon: Icon(
                            Icons.list_alt,
                            color: scheme.onSurfaceVariant,
                          ),
                          onPressed: () => onView(account.id),
                        ),
                      // The hint lives in the open card; closed, a mark
                      // says there is one.
                      if (!expanded && orphaned)
                        Padding(
                          padding: const EdgeInsets.only(right: 4),
                          child: Tooltip(
                            message: _orphanedHint(
                              account,
                              drawsFrom: drawsFrom,
                            ),
                            child: Icon(
                              Icons.info_outline,
                              size: 16,
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                      Icon(
                        expanded ? Icons.expand_less : Icons.expand_more,
                        // No label: the card's Semantics(expanded:) says it.
                        color: scheme.onSurfaceVariant,
                      ),
                    ],
                  ),
                  _AccountFold(
                    accountId: account.id,
                    collapsed: !expanded,
                    builder: (_) => Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const SizedBox(height: 14),
                        if (isCard)
                          _CardFigures(account: account, onView: onView)
                        else if (drawsFrom != null)
                          _DebitCardFigures(
                            account: account,
                            bank: drawsFrom,
                            onView: onView,
                          )
                        else ...[
                          if (account.isDebitCard) ...[
                            Text(
                              'Not linked to a bank account. Its balance '
                              'counts on its own.',
                              style: muted,
                            ),
                            Align(
                              alignment: Alignment.centerLeft,
                              child: TextButton.icon(
                                onPressed: () =>
                                    pickDrawsFromFlow(context, account),
                                icon: const Icon(Icons.add_link, size: 18),
                                label: const Text('Link'),
                              ),
                            ),
                            const SizedBox(height: 6),
                          ],
                          _BankBalance(account: account),
                        ],
                        // An account the 1.28 re-key emptied no longer
                        // counts in net balance: say so, and offer the two
                        // ways out.
                        if (orphaned) ...[
                          const SizedBox(height: 10),
                          Text(
                            _orphanedHint(account, drawsFrom: drawsFrom),
                            style: muted,
                          ),
                          Wrap(
                            spacing: 8,
                            children: [
                              TextButton(
                                onPressed: () =>
                                    mergeAccountFlow(context, account),
                                child: const Text('Merge into…'),
                              ),
                              TextButton(
                                onPressed: () =>
                                    deleteAccountFlow(context, account),
                                child: const Text('Delete'),
                              ),
                            ],
                          ),
                        ],
                        const SizedBox(height: 6),
                        // The account's options live here, out of the
                        // collapsed row, which keeps to name and figure.
                        Wrap(
                          spacing: 8,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            TextButton.icon(
                              // Starts on the figures' left edge.
                              style: flushTextButtonStyle,
                              onPressed: () => onView(account.id),
                              icon: const Icon(Icons.list_alt, size: 18),
                              label: const Text('View transactions'),
                            ),
                            _AccountMenu(account: account),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// An account card's open part: built only while it shows
/// ([AnimatedFold.lazy]), so a data change costs a closed card's figures,
/// chart and plans nothing. What they must keep through a fold, such as the
/// card chart's Month or Cycle choice, paging and chosen bar, waits in
/// [DashboardFoldScope.memory] for as long as the card does.
class _AccountFold extends StatefulWidget {
  final String accountId;
  final bool collapsed;
  final WidgetBuilder builder;

  const _AccountFold({
    required this.accountId,
    required this.collapsed,
    required this.builder,
  });

  @override
  State<_AccountFold> createState() => _AccountFoldState();
}

class _AccountFoldState extends State<_AccountFold> {
  final Map<Object, Object?> _memory = {};

  @override
  void didUpdateWidget(_AccountFold old) {
    super.didUpdateWidget(old);
    // Another account in this place: the kept choices were the other's.
    if (widget.accountId != old.accountId) _memory.clear();
  }

  @override
  Widget build(BuildContext context) => AnimatedFold.lazy(
    collapsed: widget.collapsed,
    builder: (context) =>
        DashboardFoldScope(memory: _memory, child: widget.builder(context)),
  );
}

/// A service's row above its wallets: "Amazon Pay" and, for two or more
/// wallets, what they hold in ₹.
class _WalletServiceHeader extends StatelessWidget {
  final String service;

  /// Null for a lone wallet: its own row right below shows the figure.
  final double? total;
  const _WalletServiceHeader({required this.service, this.total});

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 2),
      child: Row(
        children: [
          Expanded(
            child: Text(
              service,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: text.titleSmall,
            ),
          ),
          if (total case final t?) ...[
            const SizedBox(width: 8),
            Text(fmtMoney(t), style: text.titleSmall?.copyWith(color: muted)),
          ],
        ],
      ),
    );
  }
}

/// The net balance tip, with the worked sum as its [example] where the
/// card shows no lines to read it from.
InfoTip _netTip({String? Function()? example}) => InfoTip(
  title: 'Net balance',
  message:
      'Bank and cash balances minus credit card outstanding. Savings, asset '
      'and wallet accounts are not included, and neither is the part of a '
      'card EMI not billed yet.',
  example: example,
);

/// One line under the net balance: what it is made of on the left, its
/// figure on the right, in [color] (plain when null).
class _NetLine extends StatelessWidget {
  final Widget label;
  final String amount;
  final Color? color;

  const _NetLine({required this.label, required this.amount, this.color});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    // Each side may take up to half the line: the label ellipsizes and the
    // figure scales down, so large text never overflows.
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Flexible(
          child: DefaultTextStyle.merge(
            style: TextStyle(color: scheme.onSurfaceVariant),
            child: label,
          ),
        ),
        const SizedBox(width: 8),
        Flexible(
          child: FittedBox(
            fit: BoxFit.scaleDown,
            alignment: AlignmentDirectional.centerEnd,
            child: Text(
              amount,
              maxLines: 1,
              style: TextStyle(
                fontWeight: FontWeight.w600,
                color: color ?? scheme.onSurface,
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// One line saying how the displayed figure was calculated — shared by the
/// bank/savings Balance block and the card Outstanding block. The "+ N txns
/// since" suffix is a delta count (rows applied on top of the stated
/// figure), deliberately not the header's total transaction count.
String provenanceLine(
  ({
    BalanceSource source,
    DateTime? asOf,
    int rowsSince,
    OutstandingBlocker? blocker,
  })
  p,
) {
  final n = p.rowsSince;
  final since = n == 0 ? '' : ' + $n txn${n == 1 ? '' : 's'} since';
  final at = p.asOf == null ? '' : ' · ${fmtDateMaybeTime(p.asOf!)}';
  return switch (p.source) {
    BalanceSource.manual => 'Set by you$at$since',
    BalanceSource.alert => 'From bank alert$at$since',
    BalanceSource.ledger => 'Sum of $n recorded txn${n == 1 ? '' : 's'}',
  };
}

class _BankBalance extends StatelessWidget {
  final Account account;
  const _BankBalance({required this.account});

  @override
  Widget build(BuildContext context) {
    final finance = context.watch<FinanceProvider>();
    final scheme = Theme.of(context).colorScheme;
    final p = finance.accountProvenance(account);
    // Say where the figure comes from — "why is it showing this number"
    // should be readable off the tile, not reverse-engineered.
    final provenance = provenanceLine(p);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            // The label is its own tip; a tap elsewhere still folds the
            // card.
            InfoLabel(
              label: Text(
                'Balance',
                style: TextStyle(color: scheme.onSurfaceVariant),
              ),
              tip: InfoTip(
                title: 'Balance',
                message: account.isWallet
                    ? 'The balance you set, plus transactions dated '
                          'after it, counted as spending or not. '
                          'Wallets stay out of net balance.'
                    : account.isCash
                    ? 'The cash you counted last, plus cash payments and '
                          'ATM withdrawals after it. Cash counts in net '
                          'balance.'
                    : 'The newest known balance wins, whether you set it '
                          'or a bank alert stated it. Transactions after it '
                          'are added on.',
                link: InfoLink(
                  prompt: 'Balance looks off?',
                  label: 'Set the balance',
                  onTap: (c) => showSetBalanceDialog(c, account),
                ),
              ),
            ),
            const SizedBox(width: 8),
            // Shrink rather than overflow when the amount and label compete
            // for width (long balances, large font scales).
            Flexible(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: MorphingAmount(
                  value: finance.accountBalance(account),
                  alignment: Alignment.centerRight,
                  style: TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w800,
                    color: scheme.onSurface,
                  ),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        // A points wallet reads in points first: "500 points · ₹0.25 each".
        if (account.pointsOf(finance.accountBalance(account))
            case final points?)
          Text(
            '${fmtPoints(points)} · ${fmtPerPoint(account.pointValue!)} each',
            style: TextStyle(color: scheme.onSurface, fontSize: 13),
          ),
        Text(
          provenance,
          style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12),
        ),
        // The debit cards whose spends this balance takes in.
        if (account.type == AccountType.bank)
          if (finance.linkedCardsOf(account) case final cards
              when cards.isNotEmpty)
            Text(
              'Includes debit card${cards.length == 1 ? '' : 's'} '
              '${cards.map(_cardNumberLabel).join(', ')}',
              style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12),
            ),
        if (account.type == AccountType.savings &&
            (account.goalAmount ?? 0) > 0)
          _GoalProgress(account: account),
      ],
    );
  }
}

/// Progress toward a savings goal, plus a projected completion date from
/// the trailing-90-day deposit rate.
class _GoalProgress extends StatelessWidget {
  final Account account;
  const _GoalProgress({required this.account});

  @override
  Widget build(BuildContext context) {
    final finance = context.watch<FinanceProvider>();
    final scheme = Theme.of(context).colorScheme;
    final colors = AppColors.of(context);
    final goal = account.goalAmount!;
    final balance = finance.accountBalance(account);
    final reached = balance >= goal;

    String line;
    String? example;
    if (reached) {
      line = 'Goal reached · ${fmtMoney(goal)}';
    } else {
      line = 'Saved ${fmtMoney(balance)} of ${fmtMoney(goal)}';
      final avg = avgMonthlyNet(
        finance.transactionsForAccount(account.id),
        now: DateTime.now(),
      );
      final projected = projectedGoalDate(
        balance: balance,
        goal: goal,
        avgMonthlyNet: avg,
        now: DateTime.now(),
      );
      // No projection line when nothing is flowing in — a made-up date is
      // worse than none.
      if (projected != null) {
        line += ' · on track for ~${fmtMonth(projected)}';
        final months = ((goal - balance) / avg * 10).round() / 10;
        final n = months == months.roundToDouble()
            ? '${months.round()}'
            : months.toStringAsFixed(1);
        example =
            '${fmtMoney(goal - balance)} left ÷ ${fmtMoney(avg)} a month '
            '≈ $n month${n == '1' ? '' : 's'}';
      }
    }
    final text = Text(
      line,
      style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 10),
        if (LookColors.of(context).isSpace)
          LookBar(share: goal <= 0 ? 0 : balance / goal, color: colors.green)
        else
          AnimatedProgress(
            value: goal <= 0 ? 0 : (balance / goal).clamp(0.0, 1.0),
            minHeight: 8,
            borderRadius: const BorderRadius.all(Radius.circular(5)),
            color: colors.green,
            backgroundColor: colors.green.withValues(alpha: 0.12),
          ),
        const SizedBox(height: 6),
        if (reached)
          text
        else
          InfoLabel(
            label: text,
            tip: InfoTip(
              title: 'Savings goal',
              message:
                  'The finish month assumes you keep adding your average '
                  "over the last 90 days, or since the account's first "
                  'transaction if that is more recent. It waits for 14 days '
                  'of history and is hidden when the average is zero or '
                  'negative.',
              example: () => example,
              link: InfoLink(
                prompt: 'Want a different target?',
                label: 'Edit the goal',
                onTap: (c) => showSavingsGoalDialog(c, account),
              ),
            ),
          ),
      ],
    );
  }
}

/// Total credit limit for a card. Shared by the account menu and the
/// "amount owed is unknowable" prompt on the card itself.
///
/// Same input contract as the set-balance dialog: empty clears, an
/// unreadable entry errors instead of silently clearing the limit.
/// Manual balance (banks) / outstanding (cards). The entered figure wins
/// until a newer SMS-reported one arrives. Shared by the account menu's
/// "Set balance… / Set outstanding…" and the card tile's no-alert affordance.
///
/// Only an explicitly empty field clears the value. An unreadable entry
/// shows an error — it used to fall through `double.tryParse` as null and
/// silently *clear* the balance, so typing "45,000" wiped the very figure
/// being set and the tile snapped back to the SMS-derived number.
Future<void> showSetBalanceDialog(BuildContext context, Account account) async {
  final finance = context.read<FinanceProvider>();
  final messenger = ScaffoldMessenger.of(context);
  final isCard = account.isCard;
  // A points wallet takes points and stores their ₹ value.
  final perPoint = account.pointsOf(1) == null ? null : account.pointValue;
  final manual = account.manualBalance;
  final label = isCard
      ? 'Current outstanding'
      : perPoint != null
      ? 'Current points'
      : 'Current balance';
  // The outstanding typed here is the bank's whole figure: an active EMI's
  // amount not billed yet belongs in it.
  final emi = isCard ? finance.cardEmiPlansUnbilled(account) : 0.0;
  // A figure typed without the EMI not billed yet: with the switch off,
  // Save adds it. Below zero what is typed is saved as it is: one stored
  // figure cannot hold a credit and the EMI apart.
  var emiNow = isCard ? finance.cardEmiCountedNow(account) : 0.0;
  var includesEmi = true;
  final liveKey = GlobalKey();
  bool addsEmi(String t) =>
      !includesEmi && emiNow > 0.005 && (parseAmount(t.trim()) ?? -1) >= 0;
  final text = await showOneFieldDialog(
    context,
    title: isCard ? 'Set outstanding' : 'Set balance',
    // The switch below names the EMI, so no line here does.
    nowLine: _balanceNowLine(finance, account, emiLine: emiNow < 0.005),
    label: label,
    tip: InfoTip(
      title: label,
      message: account.isWallet || account.isCash
          ? 'Transactions after it are added on. Leave blank to clear it.'
          : 'A newer bank alert takes over automatically. Leave blank to '
                'go back to SMS figures only.',
    ),
    prefix: perPoint == null ? '₹ ' : null,
    // A card can be in credit, typed as a minus: its keyboard has the key.
    keyboard: isCard
        ? const TextInputType.numberWithOptions(decimal: true, signed: true)
        : const TextInputType.numberWithOptions(decimal: true),
    helperOf: (t) => perPoint != null && parseAmount(t.trim()) != null
        ? '= ${fmtMoney(parseAmount(t.trim())! * perPoint)}'
        : isCard
        ? 'Leave blank to clear it. A minus means the bank owes you.'
        : 'Leave blank to clear it',
    below: (t) {
      final typed = parseAmount(t.trim());
      if (emiNow < 0.005 || (typed != null && typed < 0)) return null;
      return StatefulBuilder(
        builder: (ctx, setRow) => Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SwitchListTile(
              key: const ValueKey('set-outstanding-emi'),
              contentPadding: EdgeInsets.zero,
              title: const Text('Includes the EMI'),
              subtitle: Text('${fmtMoney(emiNow)} not billed yet'),
              value: includesEmi,
              onChanged: (v) {
                setRow(() => includesEmi = v);
                // On a small screen with large text the line lands
                // below the fold.
                if (!v) {
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    final c = liveKey.currentContext;
                    if (c != null && c.mounted) {
                      Scrollable.ensureVisible(c);
                    }
                  });
                }
              },
            ),
            if (addsEmi(t) && typed != null)
              Text(
                key: liveKey,
                'Saved as ${fmtMoney(typed + emiNow)} in all: '
                '${fmtMoney(typed)} plus ${fmtMoney(emiNow)} EMI not '
                'billed yet',
                style: Theme.of(ctx).textTheme.bodySmall?.copyWith(
                  color: Theme.of(ctx).colorScheme.onSurfaceVariant,
                ),
              ),
          ],
        ),
      );
    },
    // The EMI is measured again at Save: when it has moved since it was
    // shown (a purchase or a bill date passing), the dialog shows the new
    // amount and waits for Save again, so what is saved is what was read.
    readyToSave: (t) {
      if (!addsEmi(t)) return true;
      final now = finance.cardEmiCountedNow(account);
      if ((now - emiNow).abs() < 0.005) return true;
      emiNow = now;
      return false;
    },
    initial: manual == null
        ? ''
        : isCard && manual < 0
        // The true minus the app prints; parseAmount reads it back.
        ? '−${(-manual).toStringAsFixed(2)}'
        : perPoint == null
        ? manual.toStringAsFixed(2)
        : fmtFieldNumber(manual / perPoint),
    // Only an empty field clears: an unreadable one used to fall through
    // as null and wipe the figure being set.
    problem: (t) => t.trim().isEmpty || parseAmount(t.trim()) != null
        ? null
        : 'Enter a number, e.g. 45000',
    // Saving the same figure again stamps it now, so it wins over a newer
    // alert again.
    requireChange: false,
  );
  if (text == null) return;
  final before = finance.accountById(account.id) ?? account;
  final v = parseAmount(text.trim());
  // The amount shown, checked at Save ([readyToSave] above).
  final value = v == null
      ? null
      : (perPoint == null ? v : v * perPoint) + (addsEmi(text) ? emiNow : 0);
  await finance.setManualBalance(account.id, value);
  showUndoSnackBarOn(
    messenger,
    value == null
        ? '${account.displayName} balance cleared'
        : isCard && value < -0.005
        ? '${account.displayName} set to ${fmtMoney(-value)} in credit'
        // With a plan the figure is the whole one, EMI included.
        : emi > 0
        ? '${account.displayName} outstanding set to ${fmtMoney(value)} in all'
        : '${account.displayName} balance set to ${fmtMoney(value)}',
    () => finance.restoreAccount(before),
    icon: Icons.account_balance_wallet_outlined,
  );
}

/// Set balance's "Now" line: the figure and where it came from. A card
/// shows its outstanding, and no line while that cannot be known; an
/// account with no rows and no stated balance has nothing to say. Without
/// [emiLine] the EMI not billed yet is left to the EMI switch below.
String? _balanceNowLine(
  FinanceProvider finance,
  Account account, {
  bool emiLine = true,
}) {
  final figure = account.isCard
      ? finance.accountOutstanding(account)
      : finance.accountBalance(account);
  if (figure == null) return null;
  final p = finance.accountProvenance(account);
  final source = switch (p.source) {
    BalanceSource.alert when p.asOf != null =>
      'from a bank alert on ${fmtDateCompact(p.asOf!)}',
    BalanceSource.manual when p.asOf != null =>
      'set by you on ${fmtDateCompact(p.asOf!)}',
    BalanceSource.ledger when p.rowsSince > 0 =>
      'the sum of ${p.rowsSince} transaction${p.rowsSince == 1 ? '' : 's'}',
    _ => null,
  };
  if (source == null) return null;
  // A card below zero is in credit: the bank owes the user.
  if (account.isCard && figure < -0.005) {
    return 'Now ${fmtMoney(-figure)} in credit · $source';
  }
  // With an EMI the figure here is the whole one, the EMI not billed yet
  // inside it; the card shows only what is due. A line each: joined, the
  // three wrap with a dot left at a line's end.
  final emi = account.isCard ? finance.cardEmiUnbilled(account) ?? 0 : 0.0;
  if (emi > 0.005) {
    return [
      'Now ${fmtMoney(figure)} in all',
      if (emiLine) '${fmtMoney(emi)} of it EMI not billed yet',
      '${source[0].toUpperCase()}${source.substring(1)}',
    ].join('\n');
  }
  return 'Now ${fmtMoney(figure)} · $source';
}

/// Count cash: the cash in hand now re-anchors a Cash account's balance
/// ([FinanceProvider.setManualBalance]), and the gap to the recorded balance
/// shows as it is typed. Less in hand than recorded can be logged as one
/// To sort expense, dated just before the count so the balance leaves it
/// out. [initial] is the account to count, else the Default one; with two
/// or more Cash accounts a switch picks among them. Only one opens at a
/// time: a widget tap over one opened in the app does nothing.
Future<void> showCountCashDialog(
  BuildContext context, {
  Account? initial,
}) async {
  if (_countCashOpen) return;
  _countCashOpen = true;
  try {
    await _countCash(context, initial: initial);
  } finally {
    _countCashOpen = false;
  }
}

bool _countCashOpen = false;

Future<void> _countCash(BuildContext context, {Account? initial}) async {
  final finance = context.read<FinanceProvider>();
  final picked = initial ?? finance.defaultCashAccount;
  if (picked == null) return;
  final messenger = ScaffoldMessenger.of(context);
  final ctrl = TextEditingController();
  var pickedId = picked.id;
  String? error;
  Future<void> save(BuildContext ctx, double counted, {double? log}) async {
    final acct = finance.accountById(pickedId);
    if (acct == null) return;
    Navigator.pop(ctx);
    await finance.setManualBalance(acct.id, counted);
    String? logId;
    if (log != null) {
      final at =
          finance.accountById(acct.id)?.manualBalanceAt ?? DateTime.now();
      logId = await finance.addTransaction(
        type: TxType.expense,
        categoryId: kToSortExpenseId,
        amount: log,
        note: 'Cash spent, not recorded',
        date: at.subtract(const Duration(seconds: 1)),
      );
      await finance.assignAccount(logId, acct.id);
    }
    // Undo puts the old balance back and takes the logged spend out.
    showUndoSnackBarOn(
      messenger,
      '${acct.name} set to ${fmtMoney(counted)}'
      '${log == null ? '' : ' · ${fmtMoney(log)} logged in To sort'}',
      () {
        finance.restoreAccount(acct);
        if (logId != null) finance.deleteTransaction(logId);
      },
      icon: Icons.payments_outlined,
    );
  }

  await showDialog(
    context: context,
    builder: (ctx) => DisposeScope(
      disposables: [ctrl],
      child: StatefulBuilder(
        builder: (ctx, setState) {
          if (ModalRoute.of(ctx) case final route?) {
            reportUnsavedInput(route, () => ctrl.text.trim().isNotEmpty);
          }
          final scheme = Theme.of(ctx).colorScheme;
          final cash = [
            for (final a in finance.openAccounts)
              if (a.isCash) a,
          ];
          final acct = finance.accountById(pickedId) ?? picked;
          final text = ctrl.text.trim();
          final counted = text.isEmpty ? null : parseAmount(text);
          final gap = counted == null
              ? null
              : finance.accountBalance(acct) - counted;
          final Widget? gapLine = gap == null
              ? null
              : gap > 0.005
              ? Text(
                  '${fmtMoney(gap)} not recorded',
                  style: TextStyle(
                    color: moneyColor(ctx, type: TxType.expense),
                    fontWeight: FontWeight.w600,
                  ),
                )
              : gap < -0.005
              ? Text(
                  '${fmtMoney(-gap)} more than recorded',
                  style: TextStyle(
                    color: moneyColor(ctx, type: TxType.income),
                    fontWeight: FontWeight.w600,
                  ),
                )
              : Text(
                  'Matches the recorded balance',
                  style: TextStyle(color: scheme.onSurfaceVariant),
                );
          void submit({bool log = false}) {
            final v = parseAmount(ctrl.text.trim());
            if (v == null) {
              setState(() => error = 'Enter a number, e.g. 4400');
              return;
            }
            final g = finance.accountBalance(acct) - v;
            save(ctx, v, log: log && g > 0.005 ? g : null);
          }

          return AlertDialog(
            scrollable: true,
            title: const Text('Count cash'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Three names do not fit a segment on a small phone.
                if (cash.length >= 3) ...[
                  Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    children: [
                      for (final a in cash)
                        ChoiceChip(
                          label: Text(a.name),
                          selected: a.id == acct.id,
                          onSelected: (_) => setState(() => pickedId = a.id),
                        ),
                    ],
                  ),
                  const SizedBox(height: 12),
                ] else if (cash.length == 2) ...[
                  SegmentedButton<String>(
                    showSelectedIcon: false,
                    segments: [
                      for (final a in cash)
                        ButtonSegment(
                          value: a.id,
                          label: Text(
                            a.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                    ],
                    selected: {acct.id},
                    onSelectionChanged: (s) =>
                        setState(() => pickedId = s.first),
                  ),
                  const SizedBox(height: 12),
                ],
                Text(
                  'Recorded ${fmtMoney(finance.accountBalance(acct))}',
                  style: Theme.of(ctx).textTheme.bodyMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: ctrl,
                  autofocus: true,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  onChanged: (_) => setState(() => error = null),
                  // The keyboard's done key saves the count, as the button
                  // does.
                  textInputAction: TextInputAction.done,
                  onSubmitted: (_) {
                    if (counted != null) submit();
                  },
                  decoration: InputDecoration(
                    labelText: 'Cash you have now',
                    prefixText: '₹ ',
                    errorText:
                        error ??
                        (text.isNotEmpty && counted == null
                            ? 'Enter a number, e.g. 4400'
                            : null),
                  ),
                ),
                if (gapLine != null) ...[const SizedBox(height: 8), gapLine],
                // Its own row: three buttons stacked in the actions.
                if (gap != null && gap > 0.005) ...[
                  const SizedBox(height: 12),
                  OutlinedButton(
                    onPressed: () => submit(log: true),
                    child: Text('Log ${fmtMoneyTidy(gap)} as spent'),
                  ),
                ],
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: counted == null ? null : submit,
                child: const Text('Save'),
              ),
            ],
          );
        },
      ),
    ),
  );
}

Future<void> showCreditLimitDialog(
  BuildContext context,
  Account account,
) async {
  final finance = context.read<FinanceProvider>();
  final messenger = ScaffoldMessenger.of(context);
  final estimated = finance.accountCreditLimit(account);
  final text = await showOneFieldDialog(
    context,
    title: 'Credit limit',
    nowLine: finance.creditLimitIsEstimated(account) && estimated != null
        ? 'Estimated ${fmtMoney(estimated)} from alerts'
        : account.creditLimit != null
        ? 'Now ${fmtMoney(account.creditLimit!)} · set by you'
        : null,
    label: 'Total credit limit',
    tip: const InfoTip(
      title: 'Total credit limit',
      message:
          'Alerts state only the available limit. The total is needed to '
          'work out what is owed. Leave blank to clear.',
    ),
    prefix: '₹ ',
    helperOf: (_) => 'Leave blank to clear',
    initial: account.creditLimit?.toStringAsFixed(0) ?? '',
    problem: (t) => _positiveAmountProblem(t, 'Enter a number, e.g. 300000'),
    below: (t) {
      final line = cardLimitLine(finance, account, parseAmount(t.trim()));
      return line == null
          ? null
          : Padding(padding: const EdgeInsets.only(top: 12), child: Text(line));
    },
  );
  if (text == null) return;
  final before = finance.accountById(account.id) ?? account;
  final v = parseAmount(text.trim());
  await finance.setCreditLimit(account.id, v);
  showUndoSnackBarOn(
    messenger,
    v == null
        ? 'Credit limit cleared'
        : 'Credit limit set to ${fmtMoneyTidy(v)}',
    () => finance.restoreAccount(before),
    icon: Icons.credit_card,
  );
}

/// What a credit limit of [limit] would mean for [card]: that its alerts
/// show a higher one, else what is then owed. Null with no such figure.
String? cardLimitLine(FinanceProvider finance, Account card, double? limit) {
  if (limit == null || limit <= 0) return null;
  final least = finance.cardLimitAtLeast(card);
  if (least != null && FinanceProvider.cardLimitBelow(limit, least.amount)) {
    return 'Looks too low: on ${fmtDateCompact(least.on)} the card had '
        '${fmtMoneyTidy(least.amount)} available.';
  }
  final owed = finance.cardOwedWithLimit(card, limit);
  return owed == null
      ? null
      : owed < -0.005
      ? 'The bank then owes you ${fmtMoneyTidy(-owed)}.'
      : 'You then owe ${fmtMoneyTidy(owed)}.';
}

/// The credit limit and goal rule: empty clears, an unreadable entry says
/// [unreadable], and 0 or less is not a target. A ₹0 limit used to report
/// "₹0 owed" on a card with a real balance.
String? _positiveAmountProblem(String text, String unreadable) {
  final t = text.trim();
  if (t.isEmpty) return null;
  final v = parseAmount(t);
  if (v == null) return unreadable;
  return v <= 0 ? 'Enter an amount above 0, or leave blank to clear' : null;
}

/// Savings goal target for a savings/asset account. Same input contract as
/// the credit-limit dialog: empty clears, an unreadable entry errors instead
/// of silently clearing.
Future<void> showSavingsGoalDialog(
  BuildContext context,
  Account account,
) async {
  final finance = context.read<FinanceProvider>();
  final messenger = ScaffoldMessenger.of(context);
  final text = await showOneFieldDialog(
    context,
    title: 'Savings goal',
    nowLine: 'Now ${fmtMoney(finance.accountBalance(account))} saved',
    label: 'Target amount',
    tip: const InfoTip(
      title: 'Target amount',
      message:
          'The account card shows progress and a projected date from your '
          'recent deposits. Leave blank to clear.',
    ),
    prefix: '₹ ',
    helperOf: (_) => 'Leave blank to clear',
    initial: account.goalAmount?.toStringAsFixed(0) ?? '',
    problem: (t) => _positiveAmountProblem(t, 'Enter a number, e.g. 500000'),
  );
  if (text == null) return;
  final before = finance.accountById(account.id) ?? account;
  final v = parseAmount(text.trim());
  await finance.setSavingsGoal(account.id, v);
  showUndoSnackBarOn(
    messenger,
    v == null ? 'Goal cleared' : 'Goal set to ${fmtMoneyTidy(v)}',
    () => finance.restoreAccount(before),
    icon: Icons.flag_outlined,
  );
}

/// The balance a bank alerts below. Same input contract as the savings
/// goal. Only the next check posts the alert, never this dialog.
Future<void> showLowBalanceDialog(BuildContext context, Account account) async {
  final finance = context.read<FinanceProvider>();
  final messenger = ScaffoldMessenger.of(context);
  final known = finance.accountProvenance(account).source;
  final text = await showOneFieldDialog(
    context,
    title: 'Low balance alert',
    // Without a stated or set balance the alert has nothing to go by.
    nowLine: known == BalanceSource.ledger
        ? 'The bank has not stated a balance yet. The alert starts once it '
              'does, or once you set one.'
        : 'Now ${fmtMoney(finance.accountBalance(account))}',
    label: 'Alert me below',
    tip: const InfoTip(
      title: 'Low balance alert',
      message:
          'One notification when the balance drops below this amount, and '
          'another only after it has been back up. It goes by the balance '
          'your bank states or you set. Checked when the app opens and about '
          'every 6 hours while it is closed.',
    ),
    prefix: '₹ ',
    helperOf: (_) => 'Leave blank to turn off',
    initial: account.lowBalanceAt == null
        ? ''
        : fmtFieldNumber(account.lowBalanceAt!),
    problem: (t) =>
        _positiveAmountProblem(t, 'Enter a number, e.g. 5000') ??
        ((parseAmount(t) ?? 0) > SmsTxnParser.maxAmount
            ? 'That amount is too large'
            : null),
  );
  if (text == null) return;
  final before = finance.accountById(account.id) ?? account;
  final v = parseAmount(text.trim());
  await finance.setLowBalanceAlert(account.id, v);
  showUndoSnackBarOn(
    messenger,
    v == null
        ? 'Low balance alert off'
        : 'Low balance alert set below ${fmtMoneyTidy(v)}',
    () => finance.restoreAccount(before),
    icon: Icons.notifications_none,
  );
  // The Notifications page asks for the switches there; this alert has none.
  if (v != null) await NotificationService.instance.requestPermission();
}

/// "1st", "2nd", "3rd", "11th", "21st": a day of the month as the day
/// pickers list it.
String _dayOrdinal(int d) {
  final suffix = d >= 11 && d <= 13
      ? 'th'
      : switch (d % 10) {
          1 => 'st',
          2 => 'nd',
          3 => 'rd',
          _ => 'th',
        };
  return '$d$suffix';
}

/// The line under the statement and due day pickers: the next bill the
/// picked days give, and with a statement day the cycle it covers ("Next
/// bill due Sat 6 Dec, for 19 Oct till 18 Nov").
String cardCyclePreview(
  Account account,
  int? statementDay,
  int? dueDay,
  DateTime now,
) {
  final a = account.copyWith(
    statementDay: statementDay,
    dueDay: dueDay,
    clearStatementDay: statementDay == null,
    clearDueDay: dueDay == null,
  );
  final status = cardBillStatus(a, now);
  if (status == null) return 'Set a due day to see the next bill';
  final next = 'Next bill due ${fmtCountIn(status.due)}';
  final stmt = status.statementDate;
  if (stmt == null) return next;
  final cycle = cardCycleOf(a, stmt);
  return '$next, for '
      '${fmtDayRange(DateTimeRange(start: cycle.start, end: cycle.end), now)}';
}

/// Statement + payment due day for a card, each picked from a list of days
/// with "Not set", and a preview of the next bill they give.
Future<void> showCardCycleDialog(BuildContext context, Account account) async {
  final finance = context.read<FinanceProvider>();
  final messenger = ScaffoldMessenger.of(context);
  var stmt = account.statementDay;
  var due = account.dueDay;
  final days = <PickerItem<int>>[
    const PickerItem(value: null, label: 'Not set'),
    for (var d = 1; d <= 31; d++) PickerItem(value: d, label: _dayOrdinal(d)),
  ];
  await showDialog(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setState) {
        final theme = Theme.of(ctx);
        final changed = stmt != account.statementDay || due != account.dueDay;
        final fields = [
          AppDropdownField<int>(
            key: const ValueKey('cycle-statement'),
            label: 'Statement day',
            items: days,
            value: stmt,
            onChanged: (v) => setState(() => stmt = v),
          ),
          AppDropdownField<int>(
            key: const ValueKey('cycle-due'),
            label: 'Payment due day',
            items: days,
            value: due,
            onChanged: (v) => setState(() => due = v),
          ),
        ];
        return AlertDialog(
          scrollable: true,
          title: const Text('Statement and due dates'),
          content: SizedBox(
            width: double.maxFinite,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Keeps the floating labels inside the dialog.
                const SizedBox(height: 8),
                // Side by side as drawn where they fit; on a phone the
                // labels and "Not set" were cut even at 412dp, so they
                // stack, as they do once large text would cut them.
                if (MediaQuery.sizeOf(ctx).width < 600 ||
                    MediaQuery.textScalerOf(ctx).scale(1) > 1.3) ...[
                  fields[0],
                  const SizedBox(height: 12),
                  fields[1],
                ] else
                  Row(
                    children: [
                      Expanded(child: fields[0]),
                      const SizedBox(width: 12),
                      Expanded(child: fields[1]),
                    ],
                  ),
                const SizedBox(height: 8),
                // The tip trails the preview: a floating label is painted
                // where it is not hit-tested.
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        cardCyclePreview(account, stmt, due, DateTime.now()),
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                    const InfoTip(
                      title: 'Payment due day',
                      message:
                          'The due day sets the bill due reminder. Days 29 '
                          'till 31 fall on the last day of a shorter month.',
                    ),
                  ],
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: !changed
                  ? null
                  : () async {
                      final before = finance.accountById(account.id) ?? account;
                      Navigator.pop(ctx);
                      await finance.setCardCycle(
                        account.id,
                        statementDay: stmt,
                        dueDay: due,
                      );
                      showUndoSnackBarOn(
                        messenger,
                        'Statement and due days saved',
                        () => finance.restoreAccount(before),
                        icon: Icons.event_outlined,
                      );
                    },
              child: const Text('Save'),
            ),
          ],
        );
      },
    ),
  );
}

class _CardFigures extends StatelessWidget {
  final Account account;

  /// Opens this card's transactions (the Spent tip's link).
  final void Function(String accountId) onView;
  const _CardFigures({required this.account, required this.onView});

  @override
  Widget build(BuildContext context) {
    final finance = context.watch<FinanceProvider>();
    final scheme = Theme.of(context).colorScheme;
    // What the card owes now, EMI not billed yet left out; the bar and
    // Available below keep the bank's whole figure, which it has blocked.
    final outstanding = finance.cardDue(account);
    final emiLine = cardEmiWholeLine(finance, account);
    final available = finance.accountAvailable(account);
    final limit = finance.accountCreditLimit(account);
    final p = finance.accountProvenance(account);
    // Below zero the card is in credit: shown as a positive figure.
    final credit = outstanding != null && outstanding < -0.005
        ? -outstanding
        : null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Flexible(
              child: Text(
                credit != null ? 'Credit balance' : 'Outstanding',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: scheme.onSurfaceVariant),
              ),
            ),
            const SizedBox(width: 8),
            Flexible(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                // Plain text colour: the usage bar below carries the red.
                // A credit is money in the user's favour, in green.
                child: Text(
                  outstanding == null
                      ? 'Unknown'
                      : fmtMoney(credit ?? outstanding),
                  style: TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w800,
                    color: credit != null
                        ? moneyColor(context, type: TxType.income)
                        : scheme.onSurface,
                  ),
                ),
              ),
            ),
          ],
        ),
        // No outstanding figure has two distinct causes, each with its own
        // remedy — name the right one instead of always asking for the
        // credit limit (which does nothing when no alert ever stated a
        // balance).
        if (outstanding == null) ...[
          const SizedBox(height: 4),
          Text(
            p.blocker == OutstandingBlocker.noAlert
                ? "No bank alert has stated this card's balance yet."
                : 'Bank alerts state only the available limit; the total '
                      'limit is needed.',
            style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12),
          ),
          const SizedBox(height: 8),
          // The app's link pill: the one control that unblocks
          // "Outstanding Unknown".
          Align(
            alignment: Alignment.centerLeft,
            child: LinkPill(
              onTap: () => p.blocker == OutstandingBlocker.noAlert
                  ? showSetBalanceDialog(context, account)
                  : showCreditLimitDialog(context, account),
              label: p.blocker == OutstandingBlocker.noAlert
                  ? 'Set outstanding…'
                  : 'Set credit limit…',
            ),
          ),
        ] else ...[
          if (emiLine != null) ...[
            const SizedBox(height: 4),
            Text(
              emiLine,
              key: const ValueKey('card-emi-whole'),
              style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12),
            ),
          ],
          if (cardEmiCappedLine(finance, account) case final capped?) ...[
            const SizedBox(height: 4),
            // The remedy is one tap away: the line opens Set outstanding.
            Semantics(
              button: true,
              child: InkWell(
                key: const ValueKey('card-emi-capped'),
                borderRadius: BorderRadius.circular(AppRadius.control),
                onTap: () => showSetBalanceDialog(context, account),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 48),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          capped,
                          style: TextStyle(
                            color: scheme.onSurfaceVariant,
                            fontSize: 12,
                          ),
                        ),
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
          ],
          const SizedBox(height: 4),
          // Same "how was this calculated" line the bank tiles carry.
          Text(
            provenanceLine(p),
            style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12),
          ),
          // An alert stating more available than the entered limit is a
          // real credit or a limit the bank raised: the app cannot tell.
          if (credit != null && finance.cardAlertAboveLimit(account)) ...[
            const SizedBox(height: 4),
            Text(
              "The bank states more available than this card's limit. If "
              'the limit went up, set the new one.',
              style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12),
            ),
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerLeft,
              child: LinkPill(
                onTap: () => showCreditLimitDialog(context, account),
                label: 'Set credit limit…',
              ),
            ),
          ],
        ],
        if (outstanding != null && limit != null && available != null) ...[
          const SizedBox(height: 10),
          AnimatedProgress(
            value: (limit == 0) ? 0 : (1 - available / limit).clamp(0.0, 1.0),
            minHeight: 8,
            borderRadius: const BorderRadius.all(Radius.circular(5)),
            color: scheme.error,
            backgroundColor: scheme.error.withValues(alpha: 0.12),
          ),
          const SizedBox(height: 6),
          Builder(
            builder: (context) {
              final estimated = finance.creditLimitIsEstimated(account);
              final text = Text(
                'Available ${fmtMoney(available)} of ${fmtMoney(limit)}'
                '${estimated ? ' (est.)' : ''}',
                style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12),
              );
              if (!estimated) return text;
              return InfoLabel(
                label: text,
                tip: InfoTip(
                  title: 'Estimated limit',
                  message:
                      '"Est." means the credit limit is estimated from the '
                      'highest available limit a bank alert ever reported. '
                      "Set the real limit from the card's More menu for an "
                      'exact figure.',
                  link: InfoLink(
                    prompt: 'Know the real limit?',
                    label: 'Set the credit limit',
                    onTap: (c) => showCreditLimitDialog(c, account),
                  ),
                ),
              );
            },
          ),
        ],
        const SizedBox(height: 6),
        // Keyed by card, so when the list reorders another card never
        // takes over this tile's Month or Cycle choice and paging.
        CardSpendSection(
          key: ValueKey(account.id),
          account: account,
          onView: onView,
        ),
        if (finance.cardRewardsFor(account) case final earned?) ...[
          const SizedBox(height: 6),
          InfoLabel(
            // Plain text colour, the cycle line under it muted.
            label: Text(
              rewardEstimateLine(account, earned),
              style: TextStyle(color: scheme.onSurface, fontSize: 12),
            ),
            tip: InfoTip(
              title: 'Rewards estimate',
              message: rewardEstimateNote(account),
              link: InfoLink(
                prompt: 'Change the rates?',
                label: 'Rewards…',
                onTap: (c) => openCardRewards(c, account.id),
              ),
            ),
          ),
        ],
        if (account.dueDay != null) ...[
          const SizedBox(height: 6),
          Builder(
            builder: (context) {
              final hasDues = outstanding != null && outstanding > 0;
              if (!hasDues) {
                return Text(
                  // Unknown is not zero: with no outstanding figure there
                  // is no telling whether anything is owed.
                  outstanding == null
                      ? 'Dues unknown'
                      : credit != null
                      ? 'No dues · ${fmtMoney(credit)} comes off the next bill'
                      : 'No dues',
                  style: TextStyle(
                    color: scheme.onSurfaceVariant,
                    fontSize: 12,
                  ),
                );
              }
              // A closed card has no bill cycle: no line.
              final s = cardBillStatus(account, DateTime.now());
              if (s == null) return const SizedBox.shrink();
              final line = Text(
                cardBillSubtitle(s),
                style: TextStyle(
                  // Imminent dues stand out in weight, with a red dot
                  // before them; a comfortable gap, and a paid or
                  // not-yet-billed cycle, stays muted.
                  color: s.urgent ? scheme.onSurface : scheme.onSurfaceVariant,
                  fontWeight: s.urgent ? FontWeight.w600 : null,
                  fontSize: 12,
                ),
              );
              if (!s.urgent) return line;
              return Row(
                children: [
                  StatusDot(color: scheme.error),
                  const SizedBox(width: 6),
                  Flexible(child: line),
                ],
              );
            },
          ),
        ],
        if (finance.activeEmiPlans(account).isNotEmpty) ...[
          const SizedBox(height: 10),
          EmiPlansSection(card: account),
        ],
      ],
    );
  }
}

/// A debit card's number as the bank tile names it: "••5678" from its first
/// SMS number, else its name.
String _cardNumberLabel(Account card) {
  final keys = [
    for (final k in card.keys)
      if (!k.startsWith('manual:') && k.contains(':')) k,
  ]..sort();
  return keys.isEmpty ? card.displayName : '••${keys.first.split(':').last}';
}

/// "Which account does it draw from?": the open bank accounts, then "Not
/// linked yet". Null when dismissed; a null value means not linked.
Future<PickerResult<String>?> pickDrawsFrom(
  BuildContext context,
  Account card,
) {
  final banks = context
      .read<FinanceProvider>()
      .openAccounts
      .where((a) => a.type == AccountType.bank && a.id != card.id)
      .toList();
  return showPickerSheet<String>(
    context: context,
    title: 'Which account does it draw from?',
    subtitle: banks.isEmpty
        ? 'No bank accounts yet. Add one to link this card.'
        : null,
    items: [
      for (final b in banks)
        PickerItem(
          value: b.id,
          label: b.displayName,
          leading: Icon(b.icon, size: 20),
        ),
      const PickerItem(
        value: null,
        label: 'Not linked yet',
        leading: Icon(Icons.link_off, size: 20),
      ),
    ],
    // The live link. None, or one to a closed bank, which counts the card
    // on its own, ticks Not linked yet.
    selected: context.read<FinanceProvider>().linkedAccountOf(card)?.id,
    selectedIsSet: true,
  );
}

/// Picks the bank [card] draws from and links it; dismissing changes
/// nothing.
Future<void> pickDrawsFromFlow(BuildContext context, Account card) async {
  final finance = context.read<FinanceProvider>();
  final picked = await pickDrawsFrom(context, card);
  if (picked == null) return;
  await finance.linkDebitCard(card.id, picked.value);
}

/// A linked debit card's open tile: the bank it draws from, what it spent
/// this month, and its numbers. No balance: its money is the bank's.
class _DebitCardFigures extends StatelessWidget {
  final Account account;
  final Account bank;
  final void Function(String accountId) onView;
  const _DebitCardFigures({
    required this.account,
    required this.bank,
    required this.onView,
  });

  @override
  Widget build(BuildContext context) {
    final finance = context.watch<FinanceProvider>();
    final scheme = Theme.of(context).colorScheme;
    final spent = finance.accountSpentThisMonth(account);
    final numbers = [
      for (final k in account.keys)
        if (!k.startsWith('manual:')) k.replaceFirst(':', ' ••'),
    ]..sort();
    final muted = TextStyle(color: scheme.onSurfaceVariant, fontSize: 12);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                'Draws from ${bank.displayName}',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: scheme.onSurface),
              ),
            ),
            const SizedBox(width: 8),
            TextButton(
              onPressed: () => pickDrawsFromFlow(context, account),
              child: const Text('Change'),
            ),
          ],
        ),
        const SizedBox(height: 6),
        InfoLabel(
          // The label muted, the figure red: it is money out.
          label: Text.rich(
            TextSpan(
              text: 'Spent this month ',
              children: [
                TextSpan(
                  text: fmtMoney(spent),
                  style: TextStyle(
                    // ₹0 stays plain, as on the folded tile.
                    color: spent > 0
                        ? moneyColor(context, type: TxType.expense)
                        : null,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
            style: muted,
          ),
          tip: InfoTip(
            title: 'Spent this month',
            message:
                'Spending on this card in the current calendar month. '
                'Transfers are left out. It also counts in the spend of '
                'the bank it draws from.',
            link: InfoLink(
              prompt: 'See what makes it up?',
              label: "This card's transactions",
              onTap: (_) => onView(account.id),
            ),
          ),
        ),
        if (numbers.isNotEmpty) ...[
          const SizedBox(height: 4),
          Text('Card ${numbers.join(', ')}', style: muted),
        ],
      ],
    );
  }
}

class _AccountMenu extends StatelessWidget {
  final Account account;
  const _AccountMenu({required this.account});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    // A "More" label in TextButton dress beside View transactions; one
    // semantics node, so TalkBack reads "More" as a button.
    return MergeSemantics(
      child: Semantics(
        button: true,
        child: Tooltip(
          message: 'Account options',
          child: InkWell(
            borderRadius: BorderRadius.circular(AppRadius.card * 2),
            onTap: () => _open(context),
            child: Container(
              // TextButton's own height and insets, so the two sit level.
              constraints: const BoxConstraints(minHeight: 40),
              padding: const EdgeInsets.fromLTRB(12, 8, 16, 8),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.more_horiz, size: 18, color: scheme.primary),
                  const SizedBox(width: 8),
                  Text(
                    'More',
                    style: Theme.of(
                      context,
                    ).textTheme.labelLarge?.copyWith(color: scheme.primary),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// The account's options as one sheet, the same layout for every type.
  /// The sheet only names the choice: it closes first, and the choice then
  /// runs on this card's context. Run from the sheet's own context, a
  /// dialog would look up a deactivated ancestor and an Undo toast would
  /// draw under the sheet.
  Future<void> _open(BuildContext context) async {
    final choice = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * 0.9,
      ),
      builder: (_) => AccountActionsSheet(account: account),
    );
    if (choice == null || !context.mounted) return;
    _run(context, choice);
  }

  void _run(BuildContext context, String choice) {
    switch (choice) {
      case 'rename':
        _rename(context);
      case 'numbers':
        showLinkedNumbersSheet(context, account);
      case 'wallet':
        showWalletDetailsDialog(context, account);
      case 'type':
        _toggleType(context);
      case 'atm':
        context.read<FinanceProvider>().setDefaultCash(account.id);
      case 'draws':
        pickDrawsFromFlow(context, account);
      case 'kind':
        _setKind(context);
      case 'goal':
        showSavingsGoalDialog(context, account);
      case 'limit':
        _setLimit(context);
      case 'cycle':
        showCardCycleDialog(context, account);
      case 'rewards':
        openCardRewards(context, account.id);
      // A card with plans opens the list (it has Add EMI plan); with none,
      // the editor straight away.
      case 'emi':
        // The same test as the row's count, so "None" opens the editor.
        if (context.read<FinanceProvider>().activeEmiPlans(account).isEmpty) {
          showEmiPlanEditor(context, card: account);
        } else {
          goCockpitEmis(context);
        }
      case 'balance':
        showSetBalanceDialog(context, account);
      case 'low':
        showLowBalanceDialog(context, account);
      case 'gaps':
        _toggleGapCheck(context);
      case 'merge':
        mergeAccountFlow(context, account);
      case 'close':
        closeAccountFlow(context, account);
      case 'reopen':
        context.read<FinanceProvider>().reopenAccount(account.id);
      case 'delete':
        deleteAccountFlow(context, account);
    }
  }

  void _toggleGapCheck(BuildContext context) {
    final finance = context.read<FinanceProvider>();
    final before = finance.accountById(account.id) ?? account;
    final on = before.gapCheckOff;
    finance.setGapCheck(account.id, on: on);
    showUndoSnackBar(
      context,
      'Missing payment check ${on ? 'on' : 'off'}',
      () => finance.restoreAccount(before),
      icon: Icons.rule,
    );
  }

  Future<void> _rename(BuildContext context) async {
    final finance = context.read<FinanceProvider>();
    final messenger = ScaffoldMessenger.of(context);
    final label = account.isWallet ? 'Login label' : 'Name';
    final service = account.service?.trim() ?? '';
    final text = await showOneFieldDialog(
      context,
      title: 'Rename account',
      label: label,
      tip: InfoTip(
        title: label,
        message: account.isWallet
            ? 'Tells two logins on one service apart. The service shows '
                  'before it.'
            : 'The name this account goes by everywhere in the app.',
      ),
      // A wallet shows under its service: preview the whole name.
      helperOf: account.isWallet && service.isNotEmpty
          ? (t) => 'Shows as $service · ${t.trim()}'
          : null,
      keyboard: TextInputType.text,
      capitalization: TextCapitalization.words,
      initial: account.name,
      // Save stays disabled while empty: it used to pop and silently drop
      // the edit.
      problem: (t) => t.trim().isEmpty ? 'Enter a name' : null,
    );
    if (text == null) return;
    final before = finance.accountById(account.id) ?? account;
    await finance.renameAccount(account.id, text.trim());
    showUndoSnackBarOn(
      messenger,
      'Renamed to "${text.trim()}"',
      () => finance.restoreAccount(before),
      icon: Icons.edit_outlined,
    );
  }

  Future<void> _toggleType(BuildContext context) async {
    final finance = context.read<FinanceProvider>();
    final walletOk = finance.canBecomeWallet(account);
    // Cash holds hand-assigned rows only ([FinanceProvider.setAccountType]).
    final cashOk =
        account.isCash || account.keys.every((k) => k.startsWith('manual:'));
    // Only banks, Cash, credit cards and unlinked debit cards make up net
    // balance; savings stay out anyway. The rows and the confirm below
    // both ask this.
    bool inNet(AccountType type, {required bool unlinked}) =>
        type == AccountType.bank ||
        type == AccountType.cash ||
        type == AccountType.creditCard ||
        (type == AccountType.debitCard && unlinked);
    // What crossing the wallet line does to net balance, on the rows that
    // cross it. A debit card's link is picked after, so its row says
    // nothing.
    String? netLine(AccountType t) => account.isWallet
        ? (t != AccountType.wallet && inNet(t, unlinked: false)
              ? 'Joins net balance'
              : null)
        : (t == AccountType.wallet &&
                  inNet(
                    account.type,
                    unlinked: finance.linkedAccountOf(account) == null,
                  )
              ? 'Leaves net balance'
              : null);
    final result = await showPickerSheet<AccountType>(
      context: context,
      title: 'Account type',
      // Says why the Wallet row is missing.
      // A linked number, else a transfer among its hand-assigned rows.
      subtitle: !walletOk && !account.isWallet
          ? (account.keys.any((k) => !k.startsWith('manual:'))
                ? 'A wallet is not offered: this account has linked numbers'
                : 'A wallet is not offered: this account holds transfers')
          : null,
      items: [
        for (final t in AccountType.values)
          // An account with linked bank or card numbers can't be a wallet:
          // its SMS rows would land there. Nor Cash.
          if ((t != AccountType.wallet || walletOk || account.isWallet) &&
              (t != AccountType.cash || cashOk))
            PickerItem(
              value: t,
              label: t.label,
              subtitle: netLine(t),
              leading: Icon(t.icon, size: 20),
            ),
      ],
      selected: account.type,
    );
    final t = result?.value;
    if (t == null || t == account.type || !context.mounted) return;
    // A debit card draws from a bank account: ask which. Dismissing the
    // picker leaves the type as it was.
    String? link;
    if (t == AccountType.debitCard) {
      final picked = await pickDrawsFrom(context, account);
      if (picked == null || !context.mounted) return;
      link = picked.value;
    }
    // Crossing the wallet line changes what counts: say how much first.
    if (t == AccountType.wallet || account.isWallet) {
      final toWallet = t == AccountType.wallet;
      // Rows whose counting changes: all of them into a wallet, the
      // uncounted ones out of it.
      // Transfers never count either way, so they aren't in it.
      final n = finance
          .transactionsForAccount(account.id)
          .where(
            (r) =>
                !isTransferCategory(r.categoryId) &&
                (toWallet || !r.walletCounted),
          )
          .length;
      final netMoves = inNet(
        toWallet ? account.type : t,
        unlinked: toWallet
            ? finance.linkedAccountOf(account) == null
            : link == null,
      );
      final net = !netMoves
          ? ''
          : toWallet
          ? 'It leaves net balance.'
          : 'It joins net balance.';
      final ok = await showDialog<bool>(
        context: context,
        builder: (dCtx) => AlertDialog(
          title: Text(
            toWallet
                ? 'Make "${account.name}" a wallet?'
                : 'Make "${account.displayName}" a ${t.label.toLowerCase()} '
                      'account?',
          ),
          content: Text(
            [
              if (n > 0)
                toWallet
                    ? (n == 1
                          ? '1 transaction on it stops counting in spending '
                                'and income. You can count it again from its '
                                '${isNewLook(context) ? 'page' : 'edit sheet'}.'
                          : '$n transactions on it stop counting in spending '
                                'and income. You can count any of them again '
                                'from their '
                                '${isNewLook(context) ? 'pages' : 'edit sheets'}.')
                    : (n == 1
                          ? '1 transaction on it starts counting in spending '
                                'and income.'
                          : '$n transactions on it start counting in '
                                'spending and income.'),
              if (net.isNotEmpty) net,
              if (n == 0 && net.isEmpty) 'Nothing on it changes.',
            ].join(' '),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dCtx, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dCtx, true),
              child: Text(toWallet ? 'Make wallet' : 'Change'),
            ),
          ],
        ),
      );
      if (ok != true || !context.mounted) return;
    }
    // The navigator's context, not this menu's: changing the type can move
    // the card off this page (the last Savings account) and unmount it.
    final navContext = Navigator.of(context).context;
    final changed = await finance.setAccountType(
      account.id,
      t,
      linkedAccountId: link,
    );
    if (!changed || !navContext.mounted) return;
    if (t == AccountType.wallet) {
      final updated = finance.accountById(account.id);
      if (updated != null) await showWalletDetailsDialog(navContext, updated);
    }
  }

  void _setLimit(BuildContext context) =>
      showCreditLimitDialog(context, account);

  /// Custom kind label + icon for a savings/asset account.
  Future<void> _setKind(BuildContext context) async {
    final finance = context.read<FinanceProvider>();
    final messenger = ScaffoldMessenger.of(context);
    final ctrl = TextEditingController(text: account.kind ?? '');
    final initialIcon = account.kindIcon ?? 'savings';
    var kindIcon = initialIcon;
    await showDialog(
      context: context,
      builder: (ctx) => DisposeScope(
        disposables: [ctrl],
        child: StatefulBuilder(
          builder: (ctx, setState) => AlertDialog(
            title: const Text('Kind & icon'),
            // Scrollable: the keyboard (autofocused field) plus the icon grid
            // does not fit a small screen otherwise. Top padding keeps the
            // first field's floating label from clipping.
            content: SingleChildScrollView(
              padding: const EdgeInsets.only(top: 8),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextField(
                    controller: ctrl,
                    autofocus: true,
                    textCapitalization: TextCapitalization.words,
                    onChanged: (_) => setState(() {}),
                    decoration: const InputDecoration(
                      labelText: 'Kind',
                      hintText: 'e.g. RD, Stocks, Gold',
                      helperText: 'Leave blank for plain "Savings"',
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    children: [
                      for (final k in _kKindSuggestions)
                        ActionChip(
                          label: Text(k),
                          onPressed: () => setState(() => ctrl.text = k),
                        ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  _AssetIconPicker(
                    selected: kindIcon,
                    onChanged: (v) => setState(() => kindIcon = v),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed:
                    ctrl.text.trim() == (account.kind ?? '') &&
                        kindIcon == initialIcon
                    ? null
                    : () async {
                        final before =
                            finance.accountById(account.id) ?? account;
                        Navigator.pop(ctx);
                        await finance.setAccountKind(
                          account.id,
                          ctrl.text,
                          kindIcon: kindIcon,
                        );
                        showUndoSnackBarOn(
                          messenger,
                          'Kind saved',
                          () => finance.restoreAccount(before),
                          icon: Icons.savings_outlined,
                        );
                      },
                child: const Text('Save'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// One tappable row of [AccountActionsSheet]: [id] is what the sheet
/// returns, [value] the setting as it stands now (null for a plain action).
class _ActionRowData {
  final String id;
  final IconData icon;
  final String label;
  final String? value;
  const _ActionRowData(this.id, this.icon, this.label, [this.value]);
}

/// What the account card shows as its figure, with the same getters: a
/// linked debit card's spend this month, what a credit card owes or holds
/// in credit (or why it has no figure yet), else the balance. [header]
/// words it for the line under the name ("owes ₹5,000"); otherwise it is
/// the Outstanding or Balance row's value.
String _accountSheetFigure(
  FinanceProvider finance,
  Account account, {
  required bool header,
}) {
  if (finance.linkedAccountOf(account) != null) {
    return '${fmtMoney(finance.accountSpentThisMonth(account))} this month';
  }
  if (account.isCard) {
    final owed = finance.cardDue(account);
    final String words;
    if (owed == null) {
      words = cardNoFigure(finance, account);
    } else if (owed > 0.005) {
      return header ? 'owes ${fmtMoney(owed)}' : fmtMoney(owed);
    } else if (owed < -0.005) {
      return header ? 'credit ${fmtMoney(-owed)}' : '${fmtMoney(-owed)} credit';
    } else {
      words = 'Nothing due';
    }
    return header ? words.toLowerCase() : words;
  }
  return fmtMoney(finance.accountBalance(account));
}

/// "••4417", "••4417 and 2 more", or "None": the bank and card numbers
/// linked to [account]. Hand-assigned rows (`manual:` keys) are not numbers.
String _linkedNumbersValue(Account account) {
  final keys = [
    for (final k in account.keys)
      if (!k.startsWith('manual:') && k.contains(':')) k,
  ]..sort();
  if (keys.isEmpty) return 'None';
  final first = '••${keys.first.split(':').last}';
  return keys.length == 1 ? first : '$first and ${keys.length - 1} more';
}

/// "18th, due 5th" (the row's label already says Statement and due), one
/// of the two, or "Not set": a card's days as the day pickers name them.
String _cardCycleValue(Account card) {
  final stmt = card.statementDay;
  final due = card.dueDay;
  if (stmt != null && due != null) {
    return '${_dayOrdinal(stmt)}, due ${_dayOrdinal(due)}';
  }
  if (stmt != null) return 'Statement ${_dayOrdinal(stmt)}';
  if (due != null) return 'Due ${_dayOrdinal(due)}';
  return 'Not set';
}

/// An account's options, opened from its card's More: a header naming the
/// account and its figure, the settings in sections with their values, and
/// Merge, Close and Delete as three equal buttons at the foot. Every type
/// shows the same layout and adds only the rows it owns. A closed account
/// shows only Reopen and Delete. Popping returns the chosen row's id; the
/// card runs it ([_AccountMenu]).
class AccountActionsSheet extends StatelessWidget {
  final Account account;
  const AccountActionsSheet({super.key, required this.account});

  /// [acc]'s settings by section, none for a closed account.
  static List<(String, List<_ActionRowData>)> _sectionsOf(
    FinanceProvider finance,
    Account acc,
  ) {
    final linkedBank = finance.linkedAccountOf(acc);

    final sections = <(String, List<_ActionRowData>)>[];
    if (!acc.isClosed) {
      sections.add((
        'Account',
        [
          _ActionRowData('rename', Icons.edit_outlined, 'Name', acc.name),
          // Wallets and Cash are entered by hand; no bank number resolves
          // to one.
          if (!acc.isWallet && !acc.isCash)
            _ActionRowData(
              'numbers',
              Icons.tag,
              'Linked numbers',
              _linkedNumbersValue(acc),
            ),
          if (acc.isWallet)
            _ActionRowData(
              'wallet',
              Icons.account_balance_wallet_outlined,
              'Wallet details',
              (acc.service?.trim().isNotEmpty ?? false)
                  ? acc.service!.trim()
                  : 'Not set',
            ),
          _ActionRowData('type', Icons.swap_horiz, 'Type', acc.type.label),
          if (acc.isDebitCard)
            _ActionRowData(
              'draws',
              Icons.link,
              'Draws from',
              linkedBank?.displayName ?? 'Not linked',
            ),
          if (acc.isCash && finance.defaultCashAccount?.id != acc.id)
            const _ActionRowData(
              'atm',
              // Not local_atm: it draws a dollar note (replaced in v2.6.0).
              Icons.atm,
              'Use for ATM withdrawals',
            ),
        ],
      ));
      if (acc.isCard) {
        final estimated = finance.creditLimitIsEstimated(acc)
            ? finance.accountCreditLimit(acc)
            : null;
        final rewards = acc.rewards;
        final plans = finance.activeEmiPlans(acc).length;
        sections.add((
          'Card',
          [
            _ActionRowData(
              'limit',
              Icons.speed_outlined,
              'Credit limit',
              acc.creditLimit != null
                  ? fmtMoneyTidy(acc.creditLimit!)
                  : estimated != null
                  ? 'Estimated ${fmtMoneyTidy(estimated)}'
                  : 'Not set',
            ),
            _ActionRowData(
              'cycle',
              Icons.event_outlined,
              'Statement and due',
              _cardCycleValue(acc),
            ),
            _ActionRowData(
              'rewards',
              Icons.redeem_outlined,
              'Rewards',
              // Short enough for a phone: the group count, or the base
              // rate alone when there are no groups.
              rewards == null
                  ? 'Not set'
                  : rewards.groups.isEmpty
                  ? rewardRateLabel(rewards.unit, rewards.baseRate)
                  : '${rewards.groups.length} '
                        '${rewards.groups.length == 1 ? 'group' : 'groups'}',
            ),
            _ActionRowData(
              'emi',
              Icons.calendar_view_month_outlined,
              'EMI plans',
              plans == 0
                  ? 'None'
                  : plans == 1
                  ? '1 plan'
                  : '$plans plans',
            ),
          ],
        ));
      }
      if (acc.type == AccountType.savings) {
        final goal = acc.goalAmount;
        sections.add((
          'Savings',
          [
            _ActionRowData(
              'kind',
              acc.icon,
              'Kind & icon',
              (acc.kind?.trim().isNotEmpty ?? false)
                  ? acc.kind!.trim()
                  : AccountType.savings.label,
            ),
            _ActionRowData(
              'goal',
              Icons.flag_outlined,
              'Savings goal',
              goal == null ? 'Not set' : fmtMoneyTidy(goal),
            ),
          ],
        ));
      }
      // A linked debit card has no balance of its own to set.
      if (linkedBank == null) {
        sections.add((
          'Money',
          [
            _ActionRowData(
              'balance',
              Icons.currency_rupee,
              acc.isCard ? 'Outstanding' : 'Balance',
              _accountSheetFigure(finance, acc, header: false),
            ),
            if (acc.type == AccountType.bank) ...[
              _ActionRowData(
                'low',
                Icons.notifications_none,
                'Low balance alert',
                acc.lowBalanceAt == null
                    ? 'Off'
                    : 'Below ${fmtMoneyTidy(acc.lowBalanceAt!)}',
              ),
              _ActionRowData(
                'gaps',
                Icons.rule,
                'Missing payment check',
                acc.gapCheckOff ? 'Off' : 'On',
              ),
            ],
          ],
        ));
      }
    }
    return sections;
  }

  @override
  Widget build(BuildContext context) {
    final finance = context.watch<FinanceProvider>();
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final acc = finance.accountById(account.id) ?? account;
    final sections = _sectionsOf(finance, acc);
    // A closed account is an archive entry: everything but Reopen and
    // Delete manages a live account.
    final buttons = acc.isClosed
        ? const [('reopen', 'Reopen'), ('delete', 'Delete')]
        : const [('merge', 'Merge'), ('close', 'Close'), ('delete', 'Delete')];

    final header = Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
      child: Row(
        children: [
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: scheme.primary.withValues(alpha: 0.15),
              shape: BoxShape.circle,
            ),
            child: Icon(
              acc.icon,
              color: categoryGlyphColor(context, scheme.primary),
              size: 22,
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  acc.displayName,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                Text(
                  // A closed account says so: its figure is out of every
                  // total and its sheet holds only Reopen and Delete.
                  '${acc.typeLabel} · '
                  '${acc.isClosed ? 'closed' : _accountSheetFigure(finance, acc, header: true)}',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        header,
        Flexible(
          child: SingleChildScrollView(
            // The buttons can scroll clear of the system bar.
            padding: EdgeInsets.fromLTRB(
              16,
              0,
              16,
              16 + MediaQuery.viewPaddingOf(context).bottom,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final (title, rows) in sections) ...[
                  SectionLabel(title),
                  for (final (i, r) in rows.indexed)
                    GroupedSurface(
                      first: i == 0,
                      last: i == rows.length - 1,
                      child: _ActionRow(row: r),
                    ),
                ],
                // Merge, Close and Delete each make the account go away:
                // set apart from the rows that edit it.
                const SizedBox(height: 20),
                Row(
                  children: [
                    for (final (i, (id, label)) in buttons.indexed) ...[
                      if (i > 0) const SizedBox(width: 8),
                      Expanded(
                        child: OutlinedButton(
                          key: ValueKey('account-button-$id'),
                          style: id == 'delete'
                              ? OutlinedButton.styleFrom(
                                  foregroundColor: scheme.error,
                                )
                              : null,
                          onPressed: () => Navigator.pop(context, id),
                          // Shrunk rather than cut: "Me…" and "Clo…" at 2x
                          // text on 320dp.
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(label, maxLines: 1),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// A row of [AccountActionsSheet]: icon, label, and the value right-aligned
/// in muted text, cut with an ellipsis when it does not fit. The whole row
/// taps; TalkBack reads "label, value".
class _ActionRow extends StatelessWidget {
  final _ActionRowData row;
  const _ActionRow({required this.row});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final value = row.value;
    final valueStyle = theme.textTheme.bodyMedium?.copyWith(
      color: scheme.onSurfaceVariant,
    );
    return Semantics(
      button: true,
      label: value == null ? row.label : '${row.label}, $value',
      excludeSemantics: true,
      child: InkWell(
        key: ValueKey('account-row-${row.id}'),
        onTap: () => Navigator.pop(context, row.id),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpace.card,
              vertical: 10,
            ),
            child: Row(
              children: [
                Icon(row.icon, size: 20, color: scheme.onSurfaceVariant),
                const SizedBox(width: 14),
                Expanded(
                  child: value == null
                      ? Text(row.label, style: theme.textTheme.bodyLarge)
                      // The label keeps its width up to six tenths of the
                      // row, eight beside On or Off unless the text is
                      // large; the value takes what is left and ellipsizes.
                      : LayoutBuilder(
                          builder: (context, box) => Row(
                            children: [
                              ConstrainedBox(
                                constraints: BoxConstraints(
                                  maxWidth:
                                      box.maxWidth *
                                      (value.length < 4 &&
                                              !isLargeTextScale(context)
                                          ? 0.8
                                          : 0.6),
                                ),
                                child: Text(
                                  row.label,
                                  style: theme.textTheme.bodyLarge,
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                // An amount is never cut, since a cut
                                // figure reads as another figure: it
                                // shrinks to fit, as the card's own does.
                                // Words wrap to a second line first, and at
                                // large text "Below ₹5,000" breaks there too.
                                child: value.contains('₹')
                                    ? FittedBox(
                                        fit: BoxFit.scaleDown,
                                        alignment: Alignment.centerRight,
                                        child: Text(
                                          isLargeTextScale(context)
                                              ? value.replaceFirst(' ', '\n')
                                              : value,
                                          maxLines:
                                              isLargeTextScale(context) &&
                                                  value.contains(' ')
                                              ? 2
                                              : 1,
                                          textAlign: TextAlign.end,
                                          style: valueStyle,
                                        ),
                                      )
                                    : Text(
                                        value,
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                        textAlign: TextAlign.end,
                                        style: valueStyle,
                                      ),
                              ),
                            ],
                          ),
                        ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The account and card numbers (keys) linked to [account], each saying
/// how it was linked, with Unlink and an add flow. The sheet's own toast
/// shows Unlink's Undo and the "already linked" note while it stays open.
Future<void> showLinkedNumbersSheet(BuildContext context, Account account) {
  return showEditorSheet<void>(
    context,
    page: true,
    builder: (_) => Consumer<FinanceProvider>(
      builder: (ctx, finance, _) {
        final theme = Theme.of(ctx);
        final current = finance.accountById(account.id) ?? account;
        final keys = current.keys.toList()..sort();
        return EditorSheetBody(
          title: 'Linked numbers',
          footerLabel: 'Add number',
          onSave: () async {
            final key = await showAccountKeyDialog(ctx);
            if (key == null || !ctx.mounted) return;
            final ok = await finance.addAccountKey(account.id, key);
            if (!ok && ctx.mounted) {
              showAppToast(
                ctx,
                'That number is already linked to another account.',
                tone: AppToastTone.error,
              );
            }
          },
          children: [
            if (keys.isEmpty)
              Text(
                'No numbers linked. Bank SMS that mention a linked number '
                'go to this account.',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            for (final (i, k) in keys.indexed)
              GroupedSurface(
                first: i == 0,
                last: i == keys.length - 1,
                child: ListTile(
                  leading: const Icon(Icons.tag),
                  // "HDFC ••1234" instead of the raw key.
                  title: Text(k.replaceFirst(':', ' ••')),
                  subtitle: Text(
                    current.linkedByHand.contains(k)
                        ? 'Added by hand'
                        : 'From an SMS',
                  ),
                  trailing: IconButton(
                    tooltip: 'Unlink',
                    icon: const Icon(Icons.link_off),
                    onPressed: () {
                      // The next number slides under the finger.
                      if (isNewLook(ctx)) holdTaps(Navigator.of(ctx));
                      // Undo puts the account back as it was, so a number
                      // linked by hand stays one even after its SMS rows
                      // came in (addAccountKey would call it From an SMS).
                      final before = finance.accountById(account.id) ?? current;
                      finance.removeAccountKey(account.id, k);
                      showUndoSnackBar(
                        ctx,
                        'Unlinked ${k.replaceFirst(':', ' ••')}',
                        () => finance.restoreAccount(before),
                        icon: Icons.link_off,
                        tone: AppToastTone.removal,
                      );
                    },
                  ),
                ),
              ),
          ],
        );
      },
    ),
  );
}

/// Closing is fully reversible (Reopen / the snackbar), unlike merge and
/// delete which destroy the account's identity, so it asks only when the
/// close changes figures elsewhere: money still on it leaves Net balance, a
/// card's EMI plan stops adding charges, and a bank's debit cards close
/// with it (a debit card's balance is its bank's).
Future<void> closeAccountFlow(BuildContext context, Account account) async {
  final finance = context.read<FinanceProvider>();
  final cards = account.type == AccountType.bank
      ? [
          for (final c in finance.linkedCardsOf(account))
            if (!c.isClosed) c,
        ]
      : const <Account>[];
  final notes = <String>[];
  if (account.isCard) {
    final owed = finance.accountOutstanding(account) ?? 0;
    if (owed > 0.005) {
      notes.add('It still owes ${fmtMoney(owed)}.');
    } else if (owed < -0.005) {
      notes.add('It still has a credit balance of ${fmtMoney(-owed)}.');
    }
    if (notes.isNotEmpty) notes.add('Closing leaves it out of Net balance.');
    if (finance.activeEmiPlans(account).isNotEmpty) {
      notes.add(
        'Its EMI charges wait while it is closed and are added when you '
        'reopen it.',
      );
    }
  } else if (finance.linkedAccountOf(account) == null) {
    final balance = finance.accountBalance(account);
    if (balance.abs() > 0.005) {
      notes.add(
        'It still shows a balance of ${fmtMoney(balance)}. Closing leaves it '
        'out of Net balance.',
      );
    }
  }
  if (cards.isNotEmpty) {
    notes.add(
      cards.length == 1
          ? 'Its debit card "${cards.single.displayName}" closes with it.'
          : 'Its ${cards.length} debit cards close with it.',
    );
  }
  if (notes.isNotEmpty) {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Close "${account.displayName}"?'),
        content: Text(
          '${notes.join(' ')}\n\nYou can reopen it from Closed accounts.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Close account'),
          ),
        ],
      ),
    );
    if (ok != true || !context.mounted) return;
  }
  final closing = [account, ...cards];
  for (final a in closing) {
    unawaited(finance.closeAccount(a.id));
  }
  showUndoSnackBar(
    context,
    'Closed "${account.displayName}"',
    () {
      // Back as it was: no waiting row is tested again by an Undo.
      for (final a in closing) {
        finance.reopenAccount(a.id, retest: false);
      }
    },
    icon: Icons.archive_outlined,
    tone: AppToastTone.removal,
  );
}

Future<void> mergeAccountFlow(BuildContext context, Account account) async {
  final finance = context.read<FinanceProvider>();
  // Wallets merge only with wallets, Cash only with Cash, other money
  // accounts only with each other (see FinanceProvider.mergeAccounts).
  final others = finance.openAccounts
      .where(
        (a) =>
            a.id != account.id &&
            a.isWallet == account.isWallet &&
            a.isCash == account.isCash,
      )
      .toList();
  if (others.isEmpty) {
    showAppToast(
      context,
      account.isWallet
          ? 'No other wallet to merge into.'
          : account.isCash
          ? 'No other Cash account to merge into.'
          : 'No other account to merge into.',
    );
    return;
  }
  final txCount = finance.transactions
      .where((t) => t.acctKey != null && account.keys.contains(t.acctKey))
      .length;
  // Picking a target only selects it — the merge itself is confirmed
  // separately: it permanently removes this account (name, balance,
  // credit limit) with no undo. The name sits under the title, so a long
  // one no longer cuts "into…" off.
  final result = await showPickerSheet<Account>(
    context: context,
    title: 'Merge into…',
    subtitle: 'From "${account.displayName}"',
    items: [
      for (final a in others)
        PickerItem(
          value: a,
          label: a.displayName,
          subtitle: txCount == 1
              ? '1 transaction moves'
              : '$txCount transactions move',
          leading: Icon(a.icon, size: 20),
        ),
    ],
  );
  final a = result?.value;
  if (a == null || !context.mounted) return;
  final ok = await showDialog<bool>(
    context: context,
    builder: (dCtx) => AlertDialog(
      title: Text('Merge "${account.displayName}"?'),
      content: Text(
        '$txCount transaction${txCount == 1 ? '' : 's'} '
        'move${txCount == 1 ? 's' : ''} to "${a.displayName}". '
        '"${account.displayName}" is removed permanently, along '
        'with its name, type, manual balance and credit '
        'limit. This cannot be undone.',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dCtx, false),
          child: const Text('Cancel'),
        ),
        // The error style: the merge cannot be undone.
        FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: Theme.of(dCtx).colorScheme.error,
            foregroundColor: Theme.of(dCtx).colorScheme.onError,
          ),
          onPressed: () => Navigator.pop(dCtx, true),
          child: const Text('Merge'),
        ),
      ],
    ),
  );
  if (ok == true) {
    finance.mergeAccounts(account.id, a.id);
  }
}

Future<void> deleteAccountFlow(BuildContext context, Account account) async {
  final finance = context.read<FinanceProvider>();
  // Off a wallet its uncounted rows start counting; Close keeps them out.
  final uncounted = !account.isWallet
      ? 0
      : finance
            .transactionsForAccount(account.id)
            .where((t) => !t.walletCounted && !isTransferCategory(t.categoryId))
            .length;
  final ok = await showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text('Delete "${account.displayName}"?'),
      content: Text(
        [
          payWords(ctx)(
            'The account is removed. Its transactions stay but become '
            'unassigned. This does not delete any transactions.',
          ),
          if (uncounted == 1)
            '1 of them is out of spending and income now and would count '
                'once unassigned.',
          if (uncounted > 1)
            '$uncounted of them are out of spending and income now and '
                'would count once unassigned.',
          if (uncounted > 0 && !account.isClosed)
            'Close the wallet instead to keep '
                '${uncounted == 1 ? 'it' : 'them'} out.',
        ].join(' '),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: const Text('Cancel'),
        ),
        if (uncounted > 0 && !account.isClosed)
          TextButton(
            onPressed: () => Navigator.pop(ctx, 'close'),
            child: const Text('Close instead'),
          ),
        FilledButton(
          onPressed: () => Navigator.pop(ctx, 'delete'),
          child: const Text('Delete'),
        ),
      ],
    ),
  );
  if (!context.mounted) return;
  if (ok == 'close') closeAccountFlow(context, account);
  if (ok == 'delete') finance.deleteAccount(account.id);
}

/// Bank + last-4 picker, returning an account key like `"HDFC:1234"`.
/// The bank list is exactly the set of codes the SMS parser can produce, so
/// a manually linked number is guaranteed to match future imports.
Future<String?> showAccountKeyDialog(BuildContext context) async {
  // No default: a preset bank got numbers linked under the wrong one.
  String? bankCode;
  final digitsCtrl = TextEditingController();
  return showDialog<String>(
    context: context,
    builder: (ctx) => DisposeScope(
      disposables: [digitsCtrl],
      child: StatefulBuilder(
        builder: (ctx, setState) => AlertDialog(
          title: const Text('Account or card number'),
          // Scrollable: keyboard + dropdown clip the fixed column on small
          // screens and in landscape. Top padding keeps the first field's
          // floating label from clipping.
          content: SingleChildScrollView(
            padding: const EdgeInsets.only(top: 8),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                AppDropdownField<String>(
                  label: 'Bank',
                  hint: 'Pick a bank',
                  value: bankCode,
                  items: [
                    for (final code in SmsTxnParser.knownBankCodes)
                      PickerItem(value: code, label: code),
                  ],
                  onChanged: (v) {
                    if (v != null) setState(() => bankCode = v);
                  },
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: digitsCtrl,
                  autofocus: true,
                  keyboardType: TextInputType.number,
                  // "+12" and "-12" used to be stored as "HDFC:+12".
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                  maxLength: 4,
                  // Rebuild so the Add button's enabled state tracks the input.
                  onChanged: (_) => setState(() {}),
                  decoration: const InputDecoration(
                    labelText: 'Last digits',
                    helperText:
                        'The last 3 or 4 digits shown in the bank\'s SMS',
                    helperMaxLines: 2,
                    counterText: '',
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            // Disabled until valid — a button that swallows the tap silently
            // reads as broken.
            Builder(
              builder: (_) {
                final digits = digitsCtrl.text.trim();
                final bank = bankCode;
                final valid =
                    bank != null && RegExp(r'^\d{3,4}$').hasMatch(digits);
                return FilledButton(
                  onPressed: valid
                      ? () => Navigator.pop(ctx, '$bank:$digits')
                      : null,
                  child: const Text('Add'),
                );
              },
            ),
          ],
        ),
      ),
    ),
  );
}

/// Icon choices for savings/asset accounts (RD, stocks, gold, property…).
class _AssetIconPicker extends StatelessWidget {
  final String selected;
  final ValueChanged<String> onChanged;

  const _AssetIconPicker({required this.selected, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final entry in kAssetIconChoices.entries)
          Semantics(
            button: true,
            selected: entry.key == selected,
            label: iconLabelOf(entry.key),
            excludeSemantics: true,
            // The InkWell's own tap is excluded above.
            onTap: () => onChanged(entry.key),
            // 48dp target around the 40dp visual — Material's minimum.
            child: Tooltip(
              message: iconLabelOf(entry.key),
              child: SizedBox(
                width: 48,
                height: 48,
                child: Center(
                  child: InkWell(
                    borderRadius: BorderRadius.circular(AppRadius.control),
                    onTap: () => onChanged(entry.key),
                    child: Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        color: entry.key == selected
                            ? scheme.primary.withValues(alpha: 0.2)
                            : scheme.surfaceContainerHigh,
                        borderRadius: BorderRadius.circular(AppRadius.control),
                        border: entry.key == selected
                            ? Border.all(color: scheme.primary, width: 2)
                            : null,
                      ),
                      child: Icon(
                        entry.value,
                        size: 20,
                        color: entry.key == selected
                            ? scheme.primary
                            : scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// A wallet's service, money or points, and ₹ per point. Changing the
/// value keeps the point count (FinanceProvider.setWalletDetails).
Future<void> showWalletDetailsDialog(
  BuildContext context,
  Account account,
) async {
  final serviceCtrl = TextEditingController(text: account.service ?? '');
  final valueCtrl = TextEditingController(
    text: account.pointValue == null
        ? ''
        : fmtPerPointField(account.pointValue!),
  );
  var holdsPoints = account.holdsPoints;
  final finance = context.read<FinanceProvider>();
  final messenger = ScaffoldMessenger.of(context);
  final services = _walletServices(finance, exceptId: account.id);
  await showDialog(
    context: context,
    builder: (ctx) => DisposeScope(
      disposables: [serviceCtrl, valueCtrl],
      child: StatefulBuilder(
        builder: (ctx, setState) {
          final theme = Theme.of(ctx);
          final value = parseAmount(valueCtrl.text);
          final ready = !holdsPoints || (value != null && value > 0);
          return AlertDialog(
            title: const Text('Wallet details'),
            scrollable: true,
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const SizedBox(height: 8),
                TextField(
                  controller: serviceCtrl,
                  autofocus: true,
                  textCapitalization: TextCapitalization.words,
                  decoration: const InputDecoration(
                    labelText: 'Service',
                    hintText: 'e.g. Amazon Pay, Zomato',
                  ),
                ),
                if (services.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    children: [
                      for (final s in services)
                        ActionChip(
                          label: Text(s),
                          onPressed: () => setState(() => serviceCtrl.text = s),
                        ),
                    ],
                  ),
                ],
                const SizedBox(height: 12),
                SegmentedButton<bool>(
                  showSelectedIcon: false,
                  segments: const [
                    ButtonSegment(value: false, label: Text('Money')),
                    ButtonSegment(value: true, label: Text('Points')),
                  ],
                  selected: {holdsPoints},
                  onSelectionChanged: (s) =>
                      setState(() => holdsPoints = s.first),
                ),
                if (holdsPoints) ...[
                  const SizedBox(height: 12),
                  TextField(
                    controller: valueCtrl,
                    onChanged: (_) => setState(() {}),
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    decoration: const InputDecoration(
                      labelText: 'Value per point',
                      prefixText: '₹ ',
                      hintText: 'e.g. 0.25',
                      helperText: 'Past transactions keep their ₹ amounts.',
                    ),
                  ),
                ],
                // Said before Save, since the switch drops it silently.
                if (account.holdsPoints && !holdsPoints) ...[
                  const SizedBox(height: 8),
                  Text(
                    'Balances show in ₹ again; the points count is dropped.',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: !ready
                    ? null
                    : () async {
                        final before =
                            finance.accountById(account.id) ?? account;
                        Navigator.pop(ctx);
                        await finance.setWalletDetails(
                          account.id,
                          service: serviceCtrl.text,
                          holdsPoints: holdsPoints,
                          pointValue: holdsPoints ? value : null,
                        );
                        showUndoSnackBarOn(
                          messenger,
                          'Wallet details saved',
                          () => finance.restoreAccount(before),
                          icon: Icons.account_balance_wallet_outlined,
                        );
                      },
                child: const Text('Save'),
              ),
            ],
          );
        },
      ),
    ),
  );
}

/// Creates an account by hand: the type first, then that type's form in
/// the same sheet, optionally with a first linked number so imports start
/// matching at once. [initialType] opens its form directly, with no list
/// behind it.
Future<void> showAddAccountDialog(
  BuildContext context, {
  AccountType? initialType,
}) {
  final messenger = ScaffoldMessenger.of(context);
  return showEditorSheet<void>(
    context,
    page: true,
    builder: (_) => _NewAccountSheet(
      // No Debit card row: a debit card arrives from its alerts or through
      // Change type, so a page asking for one gets the bank form. The new
      // look's page has its own form for one.
      initialType: initialType == AccountType.debitCard && !isNewLook(context)
          ? AccountType.bank
          : initialType,
      messenger: messenger,
    ),
  );
}

/// The five types the New account list offers, with each row's line.
const _kNewAccountTypes = [
  (AccountType.bank, 'Bank account', 'In net balance, linked to bank SMS'),
  (AccountType.creditCard, 'Credit card', 'Bills, cycles and rewards'),
  (AccountType.savings, 'Savings', 'RD, stocks, gold, funds'),
  (
    AccountType.wallet,
    'Wallet',
    'Money or points on one platform, out of net balance',
  ),
  (AccountType.cash, 'Cash', 'Notes in hand, in net balance'),
];

/// New account's two states in one route, so a single pop closes it: the
/// type list while [_NewAccountSheetState._type] is null, else that type's
/// form.
class _NewAccountSheet extends StatefulWidget {
  final AccountType? initialType;

  /// The page's messenger, for the toast that outlives the sheet.
  final ScaffoldMessengerState messenger;

  const _NewAccountSheet({required this.initialType, required this.messenger});

  @override
  State<_NewAccountSheet> createState() => _NewAccountSheetState();
}

class _NewAccountSheetState extends State<_NewAccountSheet> {
  final _nameCtrl = TextEditingController();
  final _kindCtrl = TextEditingController();
  final _serviceCtrl = TextEditingController();
  final _pointValueCtrl = TextEditingController();

  /// Cash in hand, a wallet's balance or a savings account's value.
  final _balanceCtrl = TextEditingController();
  final _limitCtrl = TextEditingController();
  late AccountType? _type = widget.initialType;

  // Shown in the sheet when Create fails, so it can't hide behind it.
  String? _saveError;
  var _kindIcon = 'savings';
  var _holdsPoints = false;
  String? _key;

  // Re-entrancy latch: Create awaits the account write before popping, and
  // a second tap in that window minted a duplicate account.
  var _saving = false;

  List<TextEditingController> get _ctrls => [
    _nameCtrl,
    _kindCtrl,
    _serviceCtrl,
    _pointValueCtrl,
    _balanceCtrl,
    _limitCtrl,
  ];

  bool get _dirty =>
      _ctrls.any((c) => c.text.isNotEmpty) ||
      _key != null ||
      _bankId != null ||
      _holdsPoints ||
      _kindIcon != 'savings';

  @override
  void dispose() {
    for (final c in _ctrls) {
      c.dispose();
    }
    super.dispose();
  }

  /// Back to the list, keeping nothing typed: another type's form starts
  /// clean.
  void _back() => setState(() {
    for (final c in _ctrls) {
      c.clear();
    }
    _type = null;
    _saveError = null;
    _kindIcon = 'savings';
    _holdsPoints = false;
    _key = null;
    _bankId = null;
  });

  @override
  Widget build(BuildContext context) {
    final type = _type;
    if (type == null && isEditorPage(context)) {
      return _AccountKinds(onPick: (t) => setState(() => _type = t));
    }
    return type == null ? _typeList(context) : _form(context, type);
  }

  /// The bank a new debit card draws from; only the new look's page makes
  /// one by hand.
  String? _bankId;

  Future<void> _pickBank() async {
    final picked = await pickDrawsFrom(
      context,
      Account(
        id: '',
        name: '',
        type: AccountType.debitCard,
        keys: const {},
        linkedAccountId: _bankId,
      ),
    );
    if (picked != null && mounted) setState(() => _bankId = picked.value);
  }

  Widget _typeList(BuildContext context) {
    return SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // The editor sheet's header; nothing to save yet, so no footer.
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 8, 8),
            child: Text(
              'New account',
              style: Theme.of(context).textTheme.titleLarge,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          Flexible(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final (i, (t, name, line)) in _kNewAccountTypes.indexed)
                    GroupedSurface(
                      first: i == 0,
                      last: i == _kNewAccountTypes.length - 1,
                      child: ListTile(
                        key: ValueKey('account-type-${t.name}'),
                        leading: Icon(t.icon),
                        title: Text(name),
                        subtitle: Text(line),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: () => setState(() => _type = t),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _form(BuildContext context, AccountType type) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final finance = context.read<FinanceProvider>();
    final wallet = type == AccountType.wallet;
    final cash = type == AccountType.cash;
    final savings = type == AccountType.savings;
    final card = type == AccountType.creditCard;
    final pointValue = parseAmount(_pointValueCtrl.text);
    final balanceText = _balanceCtrl.text.trim();
    final balance = parseAmount(balanceText);
    final balanceError = balanceText.isNotEmpty && balance == null
        ? 'Enter a number, e.g. 840'
        : null;
    final limitText = _limitCtrl.text.trim();
    final limit = parseAmount(limitText);
    // The credit limit dialog's rule: 0 is not a limit.
    final limitError = limitText.isEmpty
        ? null
        : limit == null
        ? 'Enter a number, e.g. 300000'
        : limit <= 0
        ? 'Enter an amount above 0, or leave blank to clear'
        : null;
    // Points need a value per point to be stored in ₹.
    final reason = _nameCtrl.text.trim().isEmpty
        ? 'Enter a name'
        : wallet && _holdsPoints && (pointValue == null || pointValue <= 0)
        ? 'Enter a value per point above ₹0'
        : null;
    final ready = reason == null && balanceError == null && limitError == null;
    final services = _walletServices(finance);
    void edited(String _) => setState(() {});
    const gap = SizedBox(height: 12);
    final title = switch (type) {
      AccountType.creditCard => 'New credit card',
      AccountType.savings => 'New savings account',
      AccountType.wallet => 'New wallet',
      AccountType.cash => 'New cash account',
      AccountType.bank => 'New bank account',
      AccountType.debitCard => 'New debit card',
    };

    Widget suggestions(List<String> words, TextEditingController ctrl) => Wrap(
      spacing: 8,
      runSpacing: 4,
      children: [
        for (final w in words)
          ActionChip(
            label: Text(w),
            onPressed: () => setState(() => ctrl.text = w),
          ),
      ],
    );

    return EditorSheetBody(
      title: title,
      onBack: widget.initialType == null ? _back : null,
      footerLabel: 'Create',
      footerReason: reason,
      // Pinned above the button, not at the end of the body, where a long
      // form at large text left it below the fold; a toast would sit
      // behind the sheet.
      footerExtra: _saveError == null
          ? null
          : Text(
              _saveError!,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(color: scheme.error),
            ),
      // Not while saving: a Discard changes? asked then would stay over a
      // sheet whose Create never comes back.
      dirty: _dirty && !_saving,
      onSave: !ready || _saving
          ? null
          : () => _create(
              type,
              balance: balance,
              pointValue: pointValue,
              limit: limit,
            ),
      children: [
        TextField(
          key: const ValueKey('account-name'),
          controller: _nameCtrl,
          autofocus: true,
          textCapitalization: TextCapitalization.words,
          textInputAction: TextInputAction.next,
          onChanged: edited,
          decoration: InputDecoration(
            labelText: wallet ? 'Login label' : 'Name',
            hintText: wallet
                ? 'e.g. me, mom'
                : cash
                ? 'e.g. Home cash'
                : 'e.g. HDFC Salary',
          ),
        ),
        if (wallet) ...[
          gap,
          TextField(
            key: const ValueKey('account-service'),
            controller: _serviceCtrl,
            textCapitalization: TextCapitalization.words,
            onChanged: edited,
            decoration: const InputDecoration(
              labelText: 'Service',
              hintText: 'e.g. Amazon Pay, Zomato',
            ),
          ),
          if (services.isNotEmpty) ...[
            const SizedBox(height: 8),
            suggestions(services, _serviceCtrl),
          ],
          gap,
          SegmentedButton<bool>(
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(value: false, label: Text('Money')),
              ButtonSegment(value: true, label: Text('Points')),
            ],
            selected: {_holdsPoints},
            onSelectionChanged: (s) => setState(() => _holdsPoints = s.first),
          ),
          if (_holdsPoints) ...[
            gap,
            TextField(
              key: const ValueKey('account-point-value'),
              controller: _pointValueCtrl,
              onChanged: edited,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              decoration: const InputDecoration(
                labelText: 'Value per point',
                prefixText: '₹ ',
                hintText: 'e.g. 0.25',
              ),
            ),
          ],
          gap,
          TextField(
            key: const ValueKey('account-balance'),
            controller: _balanceCtrl,
            onChanged: edited,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: InputDecoration(
              labelText: _holdsPoints
                  ? 'Points now (optional)'
                  : 'Balance now (optional)',
              prefixText: _holdsPoints ? null : '₹ ',
              helperText: _holdsPoints && balance != null && pointValue != null
                  ? '= ${fmtMoney(balance * pointValue)}'
                  : 'Wallets stay out of net balance.',
              errorText: balanceError,
            ),
          ),
        ],
        if (card) ...[
          gap,
          TextField(
            key: const ValueKey('account-limit'),
            controller: _limitCtrl,
            onChanged: edited,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: InputDecoration(
              labelText: 'Credit limit (optional)',
              prefixText: '₹ ',
              errorText: limitError,
            ),
          ),
        ],
        if (savings) ...[
          gap,
          TextField(
            key: const ValueKey('account-kind'),
            controller: _kindCtrl,
            textCapitalization: TextCapitalization.words,
            onChanged: edited,
            decoration: const InputDecoration(
              labelText: 'Kind',
              hintText: 'e.g. RD, Stocks, Gold, Mutual fund',
            ),
          ),
          const SizedBox(height: 8),
          suggestions(_kKindSuggestions, _kindCtrl),
          const SizedBox(height: 10),
          _AssetIconPicker(
            selected: _kindIcon,
            onChanged: (v) => setState(() => _kindIcon = v),
          ),
          gap,
          TextField(
            key: const ValueKey('account-balance'),
            controller: _balanceCtrl,
            onChanged: edited,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: InputDecoration(
              labelText: 'Current value (optional)',
              prefixText: '₹ ',
              errorText: balanceError,
            ),
          ),
        ],
        if (cash) ...[
          gap,
          TextField(
            key: const ValueKey('account-balance'),
            controller: _balanceCtrl,
            onChanged: edited,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: InputDecoration(
              labelText: 'Cash in hand now (optional)',
              prefixText: '₹ ',
              helperText: 'Counts in net balance.',
              errorText: balanceError,
            ),
          ),
        ],
        if (type == AccountType.debitCard) ...[
          gap,
          LookBox(
            label: 'Draws from',
            value: _bankId == null
                ? 'Not linked yet'
                : finance.accountById(_bankId!)?.displayName ?? '',
            onTap: _pickBank,
          ),
        ],
        // Wallets and Cash are entered by hand: no bank number to link.
        if (!wallet && !cash && isEditorPage(context)) ...[
          gap,
          LookBox(
            key: const ValueKey('account-link'),
            label: 'Number in its SMS',
            value: _key?.replaceFirst(':', ' ••') ?? 'Not linked yet',
            onTap: _pickKey,
          ),
        ] else if (!wallet && !cash) ...[
          const SizedBox(height: 8),
          ListTile(
            key: const ValueKey('account-link'),
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.tag),
            title: const Text('Link a number'),
            trailing: ConstrainedBox(
              // The title keeps its room at 320dp and 2x text.
              constraints: const BoxConstraints(maxWidth: 140),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: Text(
                      _key == null
                          ? 'Not linked'
                          : _key!.replaceFirst(':', ' ••'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                  const Icon(Icons.chevron_right),
                ],
              ),
            ),
            onTap: _pickKey,
          ),
        ],
      ],
    );
  }

  Future<void> _pickKey() async {
    final k = await showAccountKeyDialog(context);
    if (k != null && mounted) setState(() => _key = k);
  }

  Future<void> _create(
    AccountType type, {
    double? balance,
    double? pointValue,
    double? limit,
  }) async {
    // The keyboard goes first: the error line above the button hides
    // while it is up.
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _saving = true;
      _saveError = null;
    });
    final wallet = type == AccountType.wallet;
    final cash = type == AccountType.cash;
    final savings = type == AccountType.savings;
    final finance = context.read<FinanceProvider>();
    final navigator = Navigator.of(context);
    final route = ModalRoute.of(context);
    final kind = _kindCtrl.text.trim();
    final key = _key;
    // A throw used to leave the editor open forever with no message. Say
    // so in the sheet and keep it for a retry.
    try {
      final id = await finance.addAccount(
        name: _nameCtrl.text.trim(),
        type: type,
        creditLimit: type == AccountType.creditCard ? limit : null,
        kind: savings && kind.isNotEmpty ? kind : null,
        kindIcon: savings ? _kindIcon : null,
        service: wallet ? _serviceCtrl.text.trim() : null,
        holdsPoints: wallet && _holdsPoints,
        pointValue: wallet && _holdsPoints ? pointValue : null,
      );
      // Stored in ₹: points at their value.
      if ((wallet || cash || savings) && balance != null) {
        await finance.setManualBalance(
          id,
          wallet && _holdsPoints ? balance * pointValue! : balance,
        );
      }
      if (_bankId != null) await finance.linkDebitCard(id, _bankId);
      if (key != null && !wallet && !cash) {
        final ok = await finance.addAccountKey(id, key);
        if (!ok) {
          showAppToastOn(
            widget.messenger,
            'That number is already linked to another '
            'account. The account was created without it.',
            tone: AppToastTone.error,
          );
        }
      }
      // A barrier tap during the save already closed the sheet; a pop now
      // would close the page.
      if (route?.isCurrent == true) navigator.pop();
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _saveError = "Couldn't create the account. Try again.";
      });
    }
  }
}

/// The Kind suggestions under a savings account's Kind field.
const _kKindSuggestions = ['RD', 'Stocks', 'Gold', 'Mutual fund'];

/// Up to six services other wallets use, offered as chips under Service so
/// one service is spelt one way. [exceptId] leaves out the wallet being
/// edited.
List<String> _walletServices(FinanceProvider finance, {String? exceptId}) =>
    <String>{
      for (final a in finance.accounts)
        if (a.isWallet &&
            a.id != exceptId &&
            (a.service?.trim().isNotEmpty ?? false))
          a.service!.trim(),
    }.take(6).toList();
