part of '../screens/accounts_screen.dart';

// The new look's Accounts: a list of them by kind, one account's page, its Edit
// page and the kinds a new account can be. Every figure and every change is
// Classic's own code.

/// What a card owes, and what a savings account holds.
const Color _owedColor = Color(0xFFF28D7B);
const Color _savingsColor = Color(0xFFF3D36B);

/// "Mon 28 Dec", with the year when it is another one.
String _dayWords(DateTime d) =>
    d.year == DateTime.now().year ? fmtCountIn(d) : fmtDate(d);

/// When a card's bill is due, in a few words; null when it owes nothing.
String? _cardWhen(Account card, double? owed) {
  if (owed == null || owed <= 0.005 || card.isClosed) return null;
  final s = cardBillStatus(card, DateTime.now());
  if (s == null) return 'No due day set';
  return switch (s.phase) {
    CardBillPhase.paid => 'Paid. Next due ${_dayWords(s.due)}',
    CardBillPhase.notBilled => 'Bill comes ${_dayWords(s.statementDate!)}',
    CardBillPhase.billed when s.daysUntil < 0 =>
      'Overdue since ${_dayWords(s.due)}',
    CardBillPhase.billed => 'Due ${_dayWords(s.due)}',
  };
}

/// Where a figure comes from: [provenanceLine] in whole sentences.
String _figureFrom(FinanceProvider finance, Account a) {
  final p = finance.accountProvenance(a);
  final n = p.rowsSince;
  final payments = '$n payment${n == 1 ? '' : 's'}';
  final at = switch (p.asOf) {
    null => '',
    final d => ', ${fmtDateMaybeTime(d)}',
  };
  final since = n == 0 ? '' : ', then $payments';
  return switch (p.source) {
    BalanceSource.manual => 'Set by you$at$since.',
    BalanceSource.alert => 'From a bank alert$at$since.',
    BalanceSource.ledger => 'Added up from $payments.',
  };
}

String _paymentCount(int n) => '$n payment${n == 1 ? '' : 's'}';

/// Why [a]'s figure is in no total: its payments all moved elsewhere.
String? _notCounted(FinanceProvider finance, Account a) =>
    finance.isOrphanedAccount(a) ? 'Not counted. No payments use it' : null;

/// The kinds the page lists its accounts under, in Classic's order.
const List<(AccountType, String)> _kinds = [
  (AccountType.cash, 'Cash'),
  (AccountType.bank, 'Banks'),
  (AccountType.creditCard, 'Cards'),
  (AccountType.savings, 'Savings'),
  (AccountType.wallet, 'Wallets'),
];

/// The kind [t] is listed under: debit cards are with the cards.
AccountType _kindOf(AccountType t) =>
    t == AccountType.debitCard ? AccountType.creditCard : t;

/// One account of the list: its icon, its name, what to know about it, and
/// its figure, red for money you owe.
Widget _accountLine(BuildContext context, FinanceProvider finance, Account a) {
  final look = LookColors.of(context);
  final linked = finance.linkedAccountOf(a);
  final notCounted = _notCounted(finance, a);
  final block = accountBlock(finance, a);
  final owed = a.isCard ? finance.cardDue(a) : null;
  final goal = a.type == AccountType.savings ? a.goalAmount ?? 0 : 0.0;
  final balance = finance.accountBalance(a);
  final spent = a.isDebitCard && linked != null;
  final String sub;
  if (spent) {
    sub =
        'Draws from ${linked.displayName}. '
        '${notCounted ?? 'Spent this month'}';
  } else if (notCounted != null) {
    sub = notCounted;
  } else if (a.isCard) {
    sub = owed != null && owed < -0.005
        ? 'Credit balance'
        : _cardWhen(a, owed) ?? '';
  } else if (a.isDebitCard) {
    sub = 'Not linked to a bank';
  } else if (a.type == AccountType.savings) {
    sub = goal > 0
        ? '${fmtMoneyTidy(balance)} of ${fmtMoneyTidy(goal)}'
        : a.typeLabel;
  } else if (a.isWallet) {
    final points = a.pointsOf(balance);
    sub = points == null ? '' : fmtPoints(points);
  } else {
    sub =
        a.isCash &&
            finance.cashBalanceCount >= 2 &&
            finance.defaultCashAccount?.id == a.id
        ? 'ATM cash goes here'
        : '';
  }
  return LookMoneyLine(
    key: ValueKey('account-${a.id}'),
    leading: Icon(a.icon, color: look.mute),
    title: a.displayName,
    sub: sub,
    bar: goal > 0 ? LookBar(share: balance / goal, color: _savingsColor) : null,
    figure: spent
        ? fmtMoneyTidy(finance.accountSpentThisMonth(a))
        : a.isWallet || a.type == AccountType.savings
        ? fmtMoneyTidy(balance)
        : block.figure,
    figureColor: block.fill == AccountFill.owed ? look.out : null,
    onTap: () => showLookAccount(context, a.id),
  );
}

extension _AccountsPage on _AccountsScreenState {
  Widget _accountsPage(FinanceProvider finance) {
    final open = finance.openAccounts;
    final of = <AccountType, List<Account>>{};
    for (final a in open) {
      (of[_kindOf(a.type)] ??= []).add(a);
    }
    // Credit cards, then debit cards.
    final cards = of[AccountType.creditCard];
    if (cards != null) {
      of[AccountType.creditCard] = [
        ...cards.where((a) => a.isCard),
        ...cards.where((a) => !a.isCard),
      ];
    }
    final kinds = [
      for (final k in _kinds)
        if (of.containsKey(k.$1)) k,
    ];
    // Its last account may have gone.
    if (!of.containsKey(_kind)) _kind = null;
    final only = _kind;
    final closed = finance.closedAccounts;
    final net = asShown(finance.netWorth, fmtMoneyTidy);
    final loose = _cardsEnd(finance, cards ?? const []);

    return ColoredBox(
      // The page round it has the sky.
      color: LookColors.of(context).page,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          LookHeader(
            title: 'Accounts',
            actions: [
              LookButton(
                'Add',
                spoken: 'Add an account',
                onTap: () => showAddAccountDialog(context),
              ),
              const HomeMenu(tab: kHomeTabAccounts, withSettings: true),
            ],
          ),
          Expanded(
            child: SingleChildScrollView(
              controller: _accountsScroll,
              padding: const EdgeInsets.only(bottom: 24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (open.isEmpty)
                    ..._noAccounts()
                  else ...[
                    if (finance.hasNetAccounts)
                      LookFigure(
                        art: LookArt.star(net),
                        figure: fmtMoneyTidy(net),
                        bad: net < 0,
                        sub: 'in banks and cash, less cards',
                      ),
                    if (kinds.length > 1)
                      SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        padding: const EdgeInsets.fromLTRB(
                          kLookSide,
                          12,
                          kLookSide,
                          0,
                        ),
                        child: Row(
                          spacing: 6,
                          children: [
                            for (final (type, name) in [
                              (null, 'All'),
                              ...kinds,
                            ])
                              LookChip(
                                key: _kindChips[type] ??= GlobalKey(),
                                name,
                                on: type == only,
                                onTap: () => _showKind(type),
                              ),
                          ],
                        ),
                      ),
                    for (final (type, name) in kinds)
                      if (only == null || only == type)
                        LookSection(
                          key: ValueKey('accounts-${type.name}'),
                          title: name,
                          trailing:
                              type == AccountType.creditCard && loose != null
                              ? ''
                              : _kindTotal(finance, type, of[type]!),
                          action: type == AccountType.creditCard ? loose : null,
                          children: [
                            if (type == AccountType.wallet)
                              ..._walletLines(finance, of[type]!)
                            else
                              for (final a in of[type]!)
                                _accountLine(context, finance, a),
                            if (type == AccountType.cash)
                              LookLine(
                                title: 'Count cash',
                                opens: true,
                                onTap: () => showCountCashDialog(context),
                              ),
                          ],
                        ),
                    LookSection(
                      children: [
                        LookLine(
                          title: 'Who owes who',
                          sub: _peopleLine(finance),
                          opens: true,
                          onTap: () => goPeople(context),
                        ),
                        LookLine(
                          title: 'How the balance adds up',
                          opens: true,
                          onTap: () =>
                              showBalanceBreakdownSheet(context, finance),
                        ),
                      ],
                    ),
                  ],
                  if (closed.isNotEmpty)
                    LookSection(
                      children: [
                        LookLine(
                          title: 'Closed accounts',
                          sub: '${closed.length}, their history is kept',
                          opens: true,
                          onTap: () => Navigator.of(context).push(
                            MaterialPageRoute<void>(
                              builder: (_) => const _ClosedAccountsPage(),
                            ),
                          ),
                        ),
                      ],
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  List<Widget> _noAccounts() => [
    LookSection(
      title: 'No accounts yet',
      children: [
        if (AppNav.instance.canImportSms) ...[
          const LookNote(
            'Accounts are found from the account and card numbers in your '
            'bank SMS.',
          ),
          LookButton(
            'Import SMS',
            main: true,
            onTap: () => AppNav.instance.importSms(context),
          ),
          const SizedBox(height: 8),
        ],
        LookButton(
          'Add an account',
          main: !AppNav.instance.canImportSms,
          onTap: () => showAddAccountDialog(context),
        ),
      ],
    ),
  ];

  /// What a kind's accounts come to, as its heading says it.
  String _kindTotal(
    FinanceProvider finance,
    AccountType type,
    List<Account> accounts,
  ) {
    switch (type) {
      case AccountType.creditCard || AccountType.debitCard:
        final owed = finance.cardOutstandingTotal;
        final credit = finance.cardCreditTotal;
        return owed > 0.005
            ? '${fmtMoneyTidy(owed)} to pay'
            : credit > 0.005
            ? '${fmtMoneyTidy(credit)} in credit'
            : '';
      case AccountType.wallet:
        return '${fmtMoneyTidy(finance.walletBalanceTotal)}, not in the balance';
      case AccountType.bank || AccountType.cash || AccountType.savings:
        return fmtMoneyTidy(
          accounts
              .where((a) => !finance.isOrphanedAccount(a))
              .fold(0.0, (s, a) => s + finance.accountBalance(a)),
        );
    }
  }

  /// What stands on the debit cards linked to no bank, which counts in the
  /// balance as a bank's does: under what the credit cards owe.
  Widget? _cardsEnd(FinanceProvider finance, List<Account> cards) {
    final loose = [
      for (final a in cards)
        if (a.isDebitCard &&
            finance.linkedAccountOf(a) == null &&
            !finance.isOrphanedAccount(a))
          finance.accountBalance(a),
    ].fold(0.0, (s, v) => s + v);
    if (loose.abs() < 0.005) return null;
    final owed = _kindTotal(finance, AccountType.creditCard, cards);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        for (final words in [
          if (owed.isNotEmpty) owed,
          '${fmtMoneyTidy(loose)} on debit cards',
        ])
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              words,
              maxLines: 1,
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w500,
                color: LookColors.of(context).mute,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
      ],
    );
  }

  /// Wallets by the service they are for, with what a service's come to.
  List<Widget> _walletLines(FinanceProvider finance, List<Account> wallets) => [
    for (final (service, group) in _AccountsScreenState._walletsByService(
      wallets,
    )) ...[
      if (group.length > 1)
        LookNote(
          '$service, '
          '${fmtMoneyTidy(group.fold(0.0, (s, a) => s + finance.accountBalance(a)))}'
          ' in all',
        ),
      for (final a in group) _accountLine(context, finance, a),
    ],
  ];

  /// Only one kind of account, or all of them.
  void _showKind(AccountType? type) =>
      _update(() => _kind = type == null ? null : _kindOf(type));

  /// [_showKind] for a link from elsewhere: the page from its top, with the
  /// kind's button in view.
  void _openKind(AccountType? type) {
    _showKind(type);
    if (_accountsScroll.hasClients) _accountsScroll.jumpTo(0);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final chip = _kindChips[_kind]?.currentContext;
      final box = chip?.findRenderObject();
      if (chip == null || box == null) return;
      // Its own row alone: the page stays at its top.
      Scrollable.of(chip).position.ensureVisible(box, alignment: 0.5);
    });
  }
}

String _peopleLine(FinanceProvider finance) {
  final owed = finance.totalOwed;
  final youOwe = finance.totalYouOwe;
  if (owed > 0 && youOwe > 0) {
    return 'You are owed ${fmtMoneyTidy(owed)} and owe '
        '${fmtMoneyTidy(youOwe)}';
  }
  if (owed > 0) return 'You are owed ${fmtMoneyTidy(owed)} in all';
  if (youOwe > 0) return 'You owe ${fmtMoneyTidy(youOwe)} in all';
  return 'Nobody owes anything right now';
}

class _ClosedAccountsPage extends StatelessWidget {
  const _ClosedAccountsPage();

  @override
  Widget build(BuildContext context) {
    final finance = context.watch<FinanceProvider>();
    return LookPage(
      title: 'Closed accounts',
      body: ListView(
        padding: const EdgeInsets.fromLTRB(kLookSide, 0, kLookSide, 24),
        children: [
          const LookNote(
            'Left out of totals, pickers and bills. They keep their history '
            'and linked numbers, so new alerts still land on them.',
          ),
          for (final a in finance.closedAccounts)
            LookMoneyLine(
              leading: Icon(a.icon, color: LookColors.of(context).mute),
              title: a.displayName,
              sub: a.typeLabel,
              figure: _accountSheetFigure(finance, a, header: false),
              onTap: () => showLookAccount(context, a.id),
            ),
          if (finance.closedAccounts.isEmpty)
            const LookNote('No closed accounts.'),
        ],
      ),
    );
  }
}

/// Opens account [id]'s page.
void showLookAccount(BuildContext context, String id) =>
    openLookPage(context, 'account $id', (_) => LookAccountPage(accountId: id));

/// One account: its figure, what it is made of, and what can be done with
/// it. A card leads with its next bill. Edit lists every setting it has.
class LookAccountPage extends StatefulWidget {
  final String accountId;

  const LookAccountPage({super.key, required this.accountId});

  @override
  State<LookAccountPage> createState() => _LookAccountPageState();
}

class _LookAccountPageState extends State<LookAccountPage> {
  void _run(Account a, String choice) {
    // These save at once, and the lines under the finger change.
    if (choice == 'reopen' || choice == 'atm') holdTaps(Navigator.of(context));
    _AccountMenu(account: a)._run(context, choice);
  }

  Future<void> _edit(Account a) async {
    final choice = await Navigator.of(context).push(
      MaterialPageRoute<String>(builder: (_) => _AccountEditPage(account: a)),
    );
    if (choice != null && mounted) _run(a, choice);
  }

  void _view(String id) =>
      openLookPayments(context, TxFilterRequest(accountId: id));

  @override
  Widget build(BuildContext context) {
    final finance = context.watch<FinanceProvider>();
    final a = finance.accountById(widget.accountId);
    if (a == null) return const LookGone();
    final bank = finance.linkedAccountOf(a);
    return LookPage(
      title: a.displayName,
      actions: [
        if (!a.isClosed)
          LookButton(
            'Edit',
            spoken: 'Edit ${a.displayName}',
            onTap: () => _edit(a),
          ),
      ],
      // All of it built: a part that comes or goes above, or the chart out of
      // sight, never moves the page or forgets what was picked in it.
      body: SingleChildScrollView(
        padding: const EdgeInsets.only(bottom: 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ..._figure(finance, a, bank),
            if (a.isClosed)
              LookSection(
                title: 'Closed',
                children: [
                  const LookNote(
                    'Left out of totals, pickers and bills. Its history stays.',
                  ),
                  LookLine(
                    title: 'Payments',
                    sub: 'In and out of this account',
                    opens: true,
                    onTap: () => _view(a.id),
                  ),
                  LookLine(
                    title: 'Reopen',
                    sub: 'Counts again, with everything it had',
                    opens: true,
                    onTap: () => _run(a, 'reopen'),
                  ),
                  LookLine(
                    title: 'Delete account',
                    opens: true,
                    onTap: () => _run(a, 'delete'),
                  ),
                ],
              )
            else ...[
              if (finance.isOrphanedAccount(a))
                LookSection(
                  title: 'Not used',
                  children: [
                    LookNote(_orphanedHint(a, drawsFrom: bank)),
                    LookLine(
                      title: 'Merge with another account',
                      opens: true,
                      onTap: () => _run(a, 'merge'),
                    ),
                    LookLine(
                      title: 'Delete account',
                      opens: true,
                      onTap: () => _run(a, 'delete'),
                    ),
                  ],
                ),
              if (a.isCard)
                ..._card(finance, a)
              else
                ..._money(finance, a, bank),
              LookSection(
                children: [
                  if (!a.isCard)
                    LookLine(
                      title: 'Merge with another account',
                      opens: true,
                      onTap: () => _run(a, 'merge'),
                    ),
                  LookLine(
                    title: a.isCard || a.isDebitCard
                        ? 'Close card'
                        : 'Close account',
                    sub: 'Keeps the history',
                    opens: true,
                    onTap: () => _run(a, 'close'),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  List<Widget> _figure(FinanceProvider finance, Account a, Account? bank) {
    if (bank != null) {
      return [
        LookFigure(
          art: LookArt.star(),
          figure: fmtMoneyTidy(finance.accountSpentThisMonth(a)),
          sub: 'spent this month, from ${bank.displayName}',
        ),
      ];
    }
    if (a.isCard) {
      final owed = finance.cardDue(a);
      if (owed == null) {
        final noAlert =
            finance.accountProvenance(a).blocker == OutstandingBlocker.noAlert;
        return [
          const LookFigure(figure: 'Not known', sub: 'what this card owes'),
          LookSection(
            children: [
              LookNote(
                noAlert
                    ? "No bank alert has stated this card's balance yet."
                    : 'Bank alerts state only the available limit; the total '
                          'limit is needed.',
              ),
              LookButton(
                noAlert ? 'Set outstanding' : 'Set credit limit',
                main: true,
                onTap: () => _run(a, noAlert ? 'balance' : 'limit'),
              ),
            ],
          ),
        ];
      }
      final credit = owed < -0.005;
      return [
        LookFigure(
          art: LookArt.star(),
          figure: fmtMoneyTidy(owed.abs()),
          sub: [
            credit
                ? 'credit balance'
                : owed <= 0.005
                ? 'Nothing to pay'
                : 'to pay',
            ?cardEmiWholeLine(finance, a),
            _figureFrom(finance, a),
          ].join('. '),
        ),
        if (cardEmiCappedLine(finance, a) case final capped?)
          LookSection(
            children: [
              LookLine(
                title: 'Check what is set for it',
                sub: capped,
                opens: true,
                onTap: () => _run(a, 'balance'),
              ),
            ],
          ),
        if (watchLowLimits(context).where((c) => c.id == a.id).toList()
            case final low when low.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(kLookSide, 16, kLookSide, 0),
            child: CardLimitNotice(low),
          )
        else if (credit && finance.cardAlertAboveLimit(a))
          LookSection(
            children: [
              LookLine(
                title: 'Set credit limit',
                sub:
                    "The bank states more available than this card's limit. "
                    'If the limit went up, set the new one.',
                opens: true,
                onTap: () => _run(a, 'limit'),
              ),
            ],
          ),
      ];
    }
    final balance = asShown(finance.accountBalance(a), fmtMoneyTidy);
    final points = a.pointsOf(balance);
    return [
      LookFigure(
        art: LookArt.star(balance),
        figure: fmtMoneyTidy(balance),
        bad: balance < 0,
        sub: [
          if (points != null)
            '${fmtPoints(points)} at ${fmtPerPoint(a.pointValue!)} each',
          _paymentCount(finance.balanceTransactionCount(a)),
          _figureFrom(finance, a),
        ].join('. '),
      ),
      if (a.type == AccountType.savings && (a.goalAmount ?? 0) > 0)
        LookSection(children: [_GoalProgress(account: a)]),
    ];
  }

  /// A bank, Cash, savings, wallet or debit card.
  List<Widget> _money(FinanceProvider finance, Account a, Account? bank) {
    final isBank = a.type == AccountType.bank;
    return [
      LookSection(
        title: 'Money',
        children: [
          LookLine(
            title: 'Payments',
            sub: 'In and out of this account',
            opens: true,
            onTap: () => _view(a.id),
          ),
          if (a.isDebitCard)
            LookLine(
              title: 'Draws from',
              sub: bank == null
                  ? 'No bank yet, so its balance counts on its own'
                  : '${bank.displayName}. Tap to change',
              opens: true,
              onTap: () => _run(a, 'draws'),
            ),
          if (a.isDebitCard) LookNote('Card number ${_linkedNumbersValue(a)}'),
          if (a.isCash)
            LookLine(
              title: 'Count cash',
              sub: 'Set what is in hand now',
              opens: true,
              onTap: () => showCountCashDialog(context, initial: a),
            ),
          if (bank == null)
            LookLine(
              title: 'Set balance',
              sub: isBank ? 'Match it to your bank app' : '',
              opens: true,
              onTap: () => _run(a, 'balance'),
            ),
          if (isBank)
            LookMoneyLine(
              title: 'Low balance alert',
              sub: a.lowBalanceAt == null
                  ? 'Off'
                  : 'Tells you once, when it goes below',
              figure: a.lowBalanceAt == null
                  ? ''
                  : fmtMoneyTidy(a.lowBalanceAt!),
              onTap: () => _run(a, 'low'),
            ),
          if (a.type == AccountType.savings)
            LookMoneyLine(
              title: 'Savings goal',
              sub: a.goalAmount == null ? 'Not set' : '',
              figure: a.goalAmount == null ? '' : fmtMoneyTidy(a.goalAmount!),
              onTap: () => _run(a, 'goal'),
            ),
          if (a.isCash)
            finance.defaultCashAccount?.id == a.id
                ? const LookNote('ATM withdrawals are moved here.')
                : LookLine(
                    title: 'Use for ATM withdrawals',
                    opens: true,
                    onTap: () => _run(a, 'atm'),
                  ),
        ],
      ),
      if (isBank)
        LookSection(
          title: 'Checks',
          children: [
            LookSwitchLine(
              title: 'Missing payment check',
              sub: 'Compares the balances in your SMS',
              on: !a.gapCheckOff,
              onChanged: (_) => _run(a, 'gaps'),
            ),
          ],
        ),
      if (isBank && finance.linkedCardsOf(a).isNotEmpty)
        LookSection(
          title: 'Debit cards',
          children: [
            for (final c in finance.linkedCardsOf(a))
              LookMoneyLine(
                title: c.displayName,
                sub: [
                  if (_cardNumberLabel(c) != c.displayName) _cardNumberLabel(c),
                  'Spent this month, already in this balance',
                ].join('. '),
                figure: fmtMoneyTidy(finance.accountSpentThisMonth(c)),
                onTap: () => showLookAccount(context, c.id),
              ),
          ],
        ),
      // A linked debit card has no balance of its own.
      if (bank == null)
        LookSection(
          title: 'How it is worked out',
          children: [
            LookNote(
              a.isWallet
                  ? 'Wallets stay out of your balance. The balance is what you '
                        'set, plus payments after it, counted as spending or '
                        'not.'
                  : a.isCash
                  ? 'The cash you counted last, plus cash payments and ATM '
                        'withdrawals after it. Cash counts in your balance.'
                  : 'The newest known balance wins, whether you set it or a '
                        'bank alert stated it. Payments after it are added on.',
            ),
          ],
        ),
    ];
  }

  List<Widget> _card(FinanceProvider finance, Account a) {
    final look = LookColors.of(context);
    final owed = finance.cardDue(a);
    final due = owed != null && owed > 0.005;
    final s = cardBillStatus(a, DateTime.now());
    final navigator = Navigator.of(context);
    final now = finance.figuresNow;
    final plans = [
      for (final e in openCardEmiPlans(finance))
        if (e.card.id == a.id) e,
    ];
    final limit = finance.accountCreditLimit(a);
    final available = finance.accountAvailable(a);
    final earned = finance.cardRewardsFor(a);
    return [
      LookSection(
        title: 'Next bill',
        children: [
          if (s == null)
            LookLine(
              title: 'Set the due day',
              sub: 'Then this card\'s bill shows here and in Bills',
              opens: true,
              onTap: () => _run(a, 'cycle'),
            )
          else if (!due)
            LookNote(
              owed == null
                  ? 'Not known until what it owes is set.'
                  : owed < -0.005
                  ? 'No dues. ${fmtMoneyTidy(-owed)} comes off the next bill.'
                  : 'No dues.',
            )
          else
            LookMoneyLine(
              key: const ValueKey('next-bill'),
              title: switch (s.phase) {
                CardBillPhase.paid => 'Paid',
                CardBillPhase.notBilled =>
                  'Comes ${_dayWords(s.statementDate!)}',
                CardBillPhase.billed => _dayWords(s.due),
              },
              sub: switch (s.phase) {
                CardBillPhase.paid ||
                CardBillPhase.notBilled => 'Next due ${_dayWords(s.due)}',
                CardBillPhase.billed when s.daysUntil < 0 => 'Overdue',
                CardBillPhase.billed => 'Due ${fmtInDays(s.daysUntil)}',
              },
              figure: s.phase == CardBillPhase.billed ? fmtMoneyTidy(owed) : '',
              figureColor: s.urgent ? look.out : null,
              button: switch (s.phase) {
                CardBillPhase.billed => LookButton(
                  'Paid',
                  main: true,
                  spoken:
                      'Mark the bill due ${_dayWords(s.cycleDue)}, '
                      '${fmtMoneyTidy(owed)}, paid',
                  onTap: () {
                    holdTaps(navigator);
                    markCardPaid(context, a, s.cycleDue);
                  },
                ),
                CardBillPhase.paid => LookButton(
                  'Mark unpaid',
                  onTap: () {
                    holdTaps(navigator);
                    markCardUnpaid(context, a);
                  },
                ),
                CardBillPhase.notBilled => null,
              },
            ),
          if (due && s != null)
            LookLine(
              title: 'Record a payment',
              sub:
                  'For a payment the app never saw. The amount drops by what '
                  'you paid.',
              opens: true,
              onTap: () => showCardPaymentDialog(context, a, s.cycleDue),
            ),
          if (s != null)
            LookLine(
              title: 'Statement and due dates',
              sub: _cardCycleValue(a),
              opens: true,
              onTap: () => _run(a, 'cycle'),
            ),
        ],
      ),
      LookSection(
        title: 'Spending',
        children: [
          LookLine(
            title: 'Payments',
            sub: 'Everything on this card',
            opens: true,
            onTap: () => _view(a.id),
          ),
          const SizedBox(height: 10),
          CardSpendSection(key: ValueKey(a.id), account: a, onView: _view),
        ],
      ),
      LookSection(
        title: 'EMI plans',
        trailing: finance.cardEmiUnbilled(a) == null
            ? ''
            : '${fmtMoneyWhole(finance.cardEmiUnbilled(a)!)} not billed',
        children: [
          for (final e in plans)
            LookMoneyLine(
              title: e.plan.label.trim().isEmpty ? 'EMI' : e.plan.label.trim(),
              sub:
                  '${fmtMoneyWhole(e.plan.unbilled(now))} not billed yet. '
                  '${e.plan.monthsLeft(now)} of ${e.plan.months} months left, '
                  'next ${fmtDateCompact(e.next.date)}',
              figure: fmtMoneyWhole(e.next.total),
              onTap: () =>
                  showEmiPlanEditor(context, card: a, existing: e.plan),
            ),
          LookLine(
            title: 'Add an EMI plan',
            opens: true,
            onTap: () => showEmiPlanEditor(context, card: a),
          ),
        ],
      ),
      LookSection(
        title: 'This card',
        children: [
          LookLine(
            title: 'Rewards',
            sub: earned == null
                ? 'Not set up'
                : '${rewardEarnedText(a, earned)} '
                      '${a.statementDay == null ? 'this month' : 'this cycle'}'
                      '${earned.capped ? ', a group reached its cap' : ''}',
            opens: true,
            onTap: () => _run(a, 'rewards'),
          ),
          LookLine(
            title: 'Set outstanding',
            sub: 'Match it to your bank app',
            opens: true,
            onTap: () => _run(a, 'balance'),
          ),
          LookMoneyLine(
            title: 'Credit limit',
            sub: limit == null || available == null || owed == null
                ? limit == null
                      ? 'Not set'
                      : ''
                : '${fmtMoneyTidy(available)} available'
                      '${finance.creditLimitIsEstimated(a) ? '. The limit is a guess, the highest your bank has stated' : ''}',
            bar: owed == null || limit == null || available == null
                ? null
                : LookBar(
                    share: limit == 0 ? 0 : 1 - available / limit,
                    color: _owedColor,
                  ),
            figure: limit == null ? '' : fmtMoneyTidy(limit),
            onTap: () => _run(a, 'limit'),
          ),
        ],
      ),
    ];
  }
}

/// Every setting [account] has, with its value; pops with the one chosen.
class _AccountEditPage extends StatelessWidget {
  final Account account;

  const _AccountEditPage({required this.account});

  @override
  Widget build(BuildContext context) {
    final finance = context.watch<FinanceProvider>();
    void pick(String id) => Navigator.pop(context, id);
    return LookPage(
      title: 'Edit ${account.displayName}',
      body: ListView(
        padding: const EdgeInsets.only(bottom: 24),
        children: [
          for (final (title, rows) in AccountActionsSheet._sectionsOf(
            finance,
            account,
          ))
            LookSection(
              title: title,
              children: [
                for (final r in rows)
                  LookLine(
                    title: r.label,
                    sub: r.value ?? '',
                    opens: true,
                    onTap: () => pick(r.id),
                  ),
              ],
            ),
          LookSection(
            title: 'Take it away',
            children: [
              LookLine(
                title: 'Merge with another account',
                sub: 'Its payments and numbers move there',
                opens: true,
                onTap: () => pick('merge'),
              ),
              LookLine(
                title: 'Close',
                sub: 'Leaves the totals and keeps the history',
                opens: true,
                onTap: () => pick('close'),
              ),
              LookLine(
                title: 'Delete',
                opens: true,
                onTap: () => pick('delete'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// The kinds a new account can be, as blocks.
class _AccountKinds extends StatelessWidget {
  final ValueChanged<AccountType> onPick;

  const _AccountKinds({required this.onPick});

  static const _kinds = [
    (AccountType.bank, 'Bank account', 'Reads its SMS', Color(0xFFA7A5FF)),
    (AccountType.creditCard, 'Credit card', 'Bills, rewards', _owedColor),
    (AccountType.cash, 'Cash', 'Count it yourself', Color(0xFF6ADBB8)),
    (AccountType.savings, 'Savings', 'RD, stocks, gold', _savingsColor),
    (AccountType.wallet, 'Wallet', 'Money or points', Color(0xFF7FC0FA)),
    (AccountType.debitCard, 'Debit card', 'Tied to a bank', Color(0xFFFFB572)),
  ];

  @override
  Widget build(BuildContext context) {
    // Two beside each other, one in text too large for half a page.
    final across = MediaQuery.textScalerOf(context).scale(10) > 15 ? 1 : 2;
    final look = LookColors.of(context);
    final ink = look.isSpace ? look.ink : kBlockInk;
    final name = TextStyle(
      fontSize: 18,
      fontWeight: FontWeight.w600,
      color: ink,
    );
    final under = TextStyle(fontSize: 14, color: ink);
    // The words of a block, for its planet to keep clear of.
    List<Rect> words((AccountType, String, String, Color) kind) {
      final width =
          (MediaQuery.sizeOf(context).width - 24 - kMapGap * (across - 1)) /
              across -
          26;
      final a = lookTextSize(context, kind.$2, name, width: width);
      final b = lookTextSize(context, kind.$3, under, width: width);
      return [const Offset(13, 13) & a, Offset(13, 13 + a.height) & b];
    }

    Widget block((AccountType, String, String, Color) kind) => LookBlock(
      key: ValueKey('account-type-${kind.$1.name}'),
      color: look.isSpace ? look.panel : kind.$4,
      label: '${kind.$2}, ${kind.$3}',
      onTap: () => onPick(kind.$1),
      child: CustomPaint(
        painter: look.isSpace
            ? SpaceBlockPainter(
                id: kind.$1.name,
                color: kind.$4,
                words: words(kind),
              )
            : null,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 112),
          child: Padding(
            padding: const EdgeInsets.all(13),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(kind.$2, style: name),
                Text(kind.$3, style: under),
              ],
            ),
          ),
        ),
      ),
    );
    return LookPage(
      title: 'New account',
      body: ListView(
        padding: const EdgeInsets.fromLTRB(12, 6, 12, 24),
        children: [
          for (var i = 0; i < _kinds.length; i += across)
            Padding(
              padding: const EdgeInsets.only(bottom: kMapGap),
              child: IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: kMapGap,
                  children: [
                    for (final kind in _kinds.skip(i).take(across))
                      Expanded(child: block(kind)),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}
