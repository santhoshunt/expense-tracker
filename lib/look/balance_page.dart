import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/account.dart';
import '../providers/finance_provider.dart';
import '../providers/settings_provider.dart';
import '../screens/accounts_screen.dart';
import '../screens/app_nav.dart';
import '../services/card_bill.dart';
import '../utils/format.dart';
import '../widgets/balance_breakdown.dart' show fixMissingLimits;
import 'look_colors.dart';
import 'look_parts.dart';

/// How the balance adds up: each account you have, each card you owe, and
/// what is left out. With no bank, cash or card account it is what came in
/// less what went out, as in Classic.
class LookBalancePage extends StatelessWidget {
  const LookBalancePage({super.key});

  static const _have = Color(0xFF6ADBB8);
  static const _owe = Color(0xFFF28D7B);

  @override
  Widget build(BuildContext context) {
    final finance = context.watch<FinanceProvider>();
    final byAccount = finance.hasNetAccounts;
    final balance = asShown(
      byAccount ? finance.netWorth : finance.balance,
      fmtMoneyTidy,
    );
    final below = balance < 0;
    return LookPage(
      title: 'Your balance',
      dock: [
        if (byAccount && below)
          LookButton(
            'See what is due',
            main: true,
            onTap: () => goBills(context),
          ),
      ],
      body: ListView(
        padding: const EdgeInsets.only(bottom: 24),
        children: [
          LookFigure(
            art: LookArt.star(balance),
            figure: fmtMoneyTidy(balance),
            bad: below,
            sub: !byAccount
                ? 'came in and was not spent or moved to savings'
                : below
                ? _whyBelow(finance)
                : 'yours after paying your cards',
          ),
          ...byAccount
              ? _accounts(context, finance)
              : _ledger(context, finance),
          ..._leftOut(context, finance),
        ],
      ),
    );
  }

  /// The cards, or with nothing owed on them the accounts below zero.
  static String _whyBelow(FinanceProvider finance) {
    final (:have, :owe) = _split(finance);
    if (owe.isNotEmpty) return 'Your cards owe more than your banks hold.';
    final low = [
      for (final (a, balance) in have)
        if (balance < 0) a.displayName,
    ];
    return low.length == 1
        ? '${low.single} is below zero.'
        : 'Some of your accounts are below zero.';
  }

  /// The accounts the totals are made of, with the figures they use.
  static ({List<(Account, double)> have, List<(Account, double)> owe}) _split(
    FinanceProvider finance,
  ) {
    final have = <(Account, double)>[];
    final owe = <(Account, double)>[];
    for (final a in finance.openAccounts) {
      if (finance.isOrphanedAccount(a)) continue;
      if (a.isCard) {
        final owed = finance.cardDue(a);
        if (owed == null || owed == 0) continue;
        owed < 0 ? have.add((a, -owed)) : owe.add((a, owed));
      } else if (a.type == AccountType.bank ||
          a.isCash ||
          (a.isDebitCard && finance.linkedAccountOf(a) == null)) {
        have.add((a, finance.accountBalance(a)));
      }
    }
    int byAmount((Account, double) x, (Account, double) y) =>
        y.$2.compareTo(x.$2);
    return (have: have..sort(byAmount), owe: owe..sort(byAmount));
  }

  List<Widget> _accounts(BuildContext context, FinanceProvider finance) {
    final look = LookColors.of(context);
    final (:have, :owe) = _split(finance);
    final most = [...have, ...owe].fold(1.0, (m, e) => math.max(m, e.$2.abs()));
    double sum(List<(Account, double)> l) => l.fold(0.0, (s, e) => s + e.$2);
    Widget row((Account, double) e, Color color, {required bool owed}) =>
        LookMoneyLine(
          title: e.$1.displayName,
          sub: owed
              ? switch (cardBillStatus(e.$1, DateTime.now())) {
                  null => 'No due day set',
                  final s when s.phase == CardBillPhase.billed =>
                    s.daysUntil < 0
                        ? 'Overdue since ${fmtDateCompact(s.due)}'
                        : 'Due ${fmtCountIn(s.due)}',
                  final s => 'Next due ${fmtCountIn(s.due)}',
                }
              : e.$1.isCard
              ? 'Credit balance'
              : '',
          figure: fmtMoneyTidy(e.$2),
          figureColor: owed || asShown(e.$2, fmtMoneyTidy) < 0
              ? look.out
              : null,
          bar: LookBar(share: e.$2.abs() / most, color: color),
          onTap: () => showLookAccount(context, e.$1.id),
        );
    final missing = finance.cardsMissingLimit;
    return [
      if (have.isNotEmpty)
        LookSection(
          title: 'You have',
          trailing: fmtMoneyTidy(sum(have)),
          children: [for (final e in have) row(e, _have, owed: false)],
        ),
      if (owe.isNotEmpty)
        LookSection(
          title: 'You owe',
          trailing: fmtMoneyTidy(sum(owe)),
          children: [for (final e in owe) row(e, _owe, owed: true)],
        ),
      if (missing > 0)
        LookSection(
          children: [
            LookLine(
              title:
                  '$missing card${missing == 1 ? ' needs' : 's need'} a credit '
                  'limit',
              sub: 'Not counted above until it is set',
              opens: true,
              onTap: () => fixMissingLimits(context, finance),
            ),
          ],
        ),
    ];
  }

  List<Widget> _ledger(BuildContext context, FinanceProvider finance) {
    final hidden = context.select<SettingsProvider, bool>((s) => s.hideIncome);
    return [
      LookSection(
        title: 'Since the first payment',
        children: [
          LookMoneyLine(
            title: 'Came in',
            figure: hidden ? kMaskedAmount : fmtMoneyTidy(finance.totalIncome),
            figureColor: LookColors.of(context).income,
          ),
          LookMoneyLine(
            title: 'Spent',
            figure: fmtMoneyTidy(finance.totalExpense),
          ),
          if (finance.totalSavingsTransfers > 0)
            LookMoneyLine(
              title: 'Moved to savings',
              figure: fmtMoneyTidy(finance.totalSavingsTransfers),
            ),
        ],
      ),
    ];
  }

  List<Widget> _leftOut(BuildContext context, FinanceProvider finance) {
    final byAccount = finance.hasNetAccounts;
    final emi = finance.cardEmiUnbilledTotal;
    final rows = [
      if (byAccount && finance.savingsBalanceTotal > 0)
        LookMoneyLine(
          title: 'Savings',
          sub: 'Not money to spend',
          figure: fmtMoneyTidy(finance.savingsBalanceTotal),
          onTap: () =>
              AppNav.instance.openAccounts(context, type: AccountType.savings),
        ),
      if (byAccount && emi > 0)
        LookMoneyLine(
          title: 'Card EMIs',
          sub: 'Not billed yet',
          figure: fmtMoneyTidy(emi),
          onTap: () => goCockpitEmis(context),
        ),
      if (finance.walletBalanceTotal > 0)
        LookMoneyLine(
          title: 'Wallets',
          sub: 'Spends only on its own platform',
          figure: fmtMoneyTidy(finance.walletBalanceTotal),
          onTap: () =>
              AppNav.instance.openAccounts(context, type: AccountType.wallet),
        ),
    ];
    return [
      if (rows.isNotEmpty)
        LookSection(title: 'Not counted here', children: rows),
    ];
  }
}
