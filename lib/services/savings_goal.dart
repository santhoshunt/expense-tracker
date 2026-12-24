import '../models/account.dart';
import '../models/transaction.dart';
import '../utils/dates.dart';

/// Savings-goal projection math. Pure — the account card feeds it
/// `transactionsForAccount` rows and the derived balance.

/// Signed movement of [t] on an account of [type]: money in adds, money out
/// takes off. The one sign rule of FinanceProvider's balance math and the
/// missing payment check.
///
/// On a savings/asset account a transfer runs the opposite way to its
/// TxType: the expense-typed "To savings" debit left the *bank*, but HERE it
/// is a deposit (+); an income-typed transfer back to the bank is a
/// withdrawal (−). Non-transfer rows (interest income, fees) keep their
/// natural sign, as does everything on bank/card accounts.
///
/// A PAIRED leg is exempt: its own bank alert ("credited to RD") already
/// carries the savings-side direction, so inverting it would turn the
/// deposit into a withdrawal. So is money lent, borrowed or paid back: it
/// moves between this account and a person, not another account.
double signedOn(AccountType type, Tx t) {
  final v = t.type == TxType.income ? t.amount : -t.amount;
  return type == AccountType.savings &&
          t.pairId == null &&
          isTransferCategory(t.categoryId) &&
          // A repayment has always been read as the other transfers are, and
          // balances already on phones rest on it.
          (!t.isPersonMoney || t.categoryId == kRepaidToMeCategoryId)
      ? -v
      : v;
}

/// [signedOn] a savings account.
double signedForSavings(Tx t) => signedOn(AccountType.savings, t);

/// Average net inflow per month over the trailing [windowDays] (default 90
/// ≈ 3 months): the sum of [signedForSavings] over rows dated in
/// `(now − span, now]`, scaled to a 30.44-day month.
///
/// The span is the days the account's rows actually cover, capped at
/// [windowDays]: an account opened 20 days ago is divided by 20 days, not
/// by 90. Below [kMinDaysOfData] covered days there is no honest pace and
/// this returns 0, which hides the projection.
double avgMonthlyNet(
  List<Tx> accountTxs, {
  required DateTime now,
  int windowDays = 90,
}) {
  if (accountTxs.isEmpty) return 0;
  final oldest = accountTxs
      .map((t) => t.date)
      .reduce((a, b) => a.isBefore(b) ? a : b);
  final span = daysCovered(oldest, now).clamp(0, windowDays);
  if (span < kMinDaysOfData) return 0;
  final start = addCalendarDays(now, -span);
  var sum = 0.0;
  for (final t in accountTxs) {
    if (t.date.isAfter(start) && !t.date.isAfter(now)) {
      sum += signedForSavings(t);
    }
  }
  return sum / (span / 30.44);
}

/// When the goal is projected to be reached at the current deposit rate.
/// Null when it already is, or when the rate is zero/negative (no honest
/// estimate exists).
DateTime? projectedGoalDate({
  required double balance,
  required double goal,
  required double avgMonthlyNet,
  required DateTime now,
}) {
  final remaining = goal - balance;
  if (remaining <= 0 || avgMonthlyNet <= 0) return null;
  final days = (remaining / avgMonthlyNet * 30.44).ceil();
  return addCalendarDays(now, days);
}
