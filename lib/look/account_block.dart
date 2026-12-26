import '../models/account.dart';
import '../providers/finance_provider.dart';
import '../utils/format.dart';

/// How an account's block is drawn: striped, yours to spend; solid, owed; or
/// plain, neither.
enum AccountFill { yours, owed, plain }

/// An account as a block of the map: its fill, its figure in words, and the
/// money its size goes by. Zero or less is the smallest, and an account that
/// is not counted comes last.
typedef AccountBlock = ({AccountFill fill, String figure, double weight});

/// [a]'s block: a card by what is owed on it, any other account by its
/// balance.
AccountBlock accountBlock(FinanceProvider finance, Account a) {
  final counted = !finance.isOrphanedAccount(a);
  if (!a.isCard) {
    final balance = finance.accountBalance(a);
    return (
      fill: counted ? AccountFill.yours : AccountFill.plain,
      figure: fmtMoneyTidy(balance),
      weight: counted ? balance.abs() : -1,
    );
  }
  final owed = finance.cardDue(a);
  final credit = owed != null && owed < -0.005;
  final owes = owed != null && owed > 0.005;
  return (
    fill: !counted || !(credit || owes)
        ? AccountFill.plain
        : credit
        ? AccountFill.yours
        : AccountFill.owed,
    figure: owed == null
        ? cardNoFigure(finance, a)
        : credit || owes
        ? fmtMoneyTidy(owed.abs())
        : 'Nothing due',
    weight: counted ? (owed ?? 0).abs() : -1,
  );
}

/// Why card [a] has no amount due yet.
String cardNoFigure(FinanceProvider finance, Account a) =>
    finance.accountProvenance(a).blocker == OutstandingBlocker.noAlert
    ? 'No balance yet'
    : 'Limit needed';
