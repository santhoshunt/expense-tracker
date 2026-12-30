import '../models/subscription_cycle.dart';
import '../models/transaction.dart';
import '../providers/finance_provider.dart';
import 'recurring_detector.dart';
import 'upcoming_items.dart' show owedHits;

/// Past its predicted date by more than this, a payment counts as stopped.
/// The Upcoming card drops a pattern at the same point.
const int kSubscriptionGraceDays = 7;

/// A price change this small is rounding or tax, not a rise worth flagging.
const double kPriceRiseMinPct = 0.05;
const double kPriceRiseMinAmount = 10;

/// One regular payment on the Subscriptions list.
class SubscriptionItem {
  final RecurringHit hit;

  /// What it costs over a year at its usual amount and interval.
  final double yearly;

  /// Set when the last payment was clearly above the one before it.
  final ({double amount, DateTime since})? priceRise;

  const SubscriptionItem({
    required this.hit,
    required this.yearly,
    required this.priceRise,
  });

  double get monthly => yearly / 12;

  /// A marked transfer (a chit paid To savings): money set aside, not
  /// spent. The kind comes from the category.
  bool get isSavings => isTransferCategory(hit.categoryId);

  /// The payee identity, for the Transactions search deep link.
  String get identity => hit.key.substring(hit.key.indexOf('|') + 1);
}

/// The Subscriptions list: detected monthly expenses, split by whether they
/// still charge. Hidden ones share the Upcoming card's hide list.
class SubscriptionSummary {
  /// Still charging, soonest next payment first.
  final List<SubscriptionItem> active;

  /// Missed their date by more than [kSubscriptionGraceDays]; most recently
  /// paid first.
  final List<SubscriptionItem> stopped;

  /// Hidden by the user, whether active or stopped; also any hidden income
  /// pattern, which is listed nowhere else here.
  final List<SubscriptionItem> hidden;

  const SubscriptionSummary({
    required this.active,
    required this.stopped,
    required this.hidden,
  });

  /// Only the active ones: a stopped payment no longer costs anything. Both
  /// are spending only; savings items keep their own totals below.
  double get monthlyTotal =>
      active.where((i) => !i.isSavings).fold(0, (s, i) => s + i.monthly);
  double get yearlyTotal =>
      active.where((i) => !i.isSavings).fold(0, (s, i) => s + i.yearly);

  /// The active savings items ([SubscriptionItem.isSavings]).
  double get savingsMonthlyTotal =>
      active.where((i) => i.isSavings).fold(0, (s, i) => s + i.monthly);
  double get savingsYearlyTotal =>
      active.where((i) => i.isSavings).fold(0, (s, i) => s + i.yearly);

  bool get isEmpty => active.isEmpty && stopped.isEmpty && hidden.isEmpty;
}

/// [owed] moves each payment to its first date still owed ([owedHits]).
SubscriptionSummary buildSubscriptions(
  List<Tx> confirmed, {
  required DateTime now,
  MerchantAliasLookup? alias,
  Set<String> hidden = const {},
  Map<String, SubscriptionCycle> pinned = const {},
  List<RecurringHit> Function(List<RecurringHit> hits)? owed,
}) {
  final active = <SubscriptionItem>[];
  final stopped = <SubscriptionItem>[];
  final hiddenItems = <SubscriptionItem>[];
  final hits = detectRecurringPatterns(
    confirmed,
    now: now,
    alias: alias,
    pinned: pinned,
    transfers: true,
  );
  for (final h in owed?.call(hits) ?? hits) {
    final isHidden = hidden.contains(h.key);
    // Income is never a subscription, but one hidden from Upcoming joins
    // the Hidden list so it can be unhidden there.
    if (h.type != TxType.expense && !isHidden) continue;
    final cycle = h.cycle;
    final item = SubscriptionItem(
      hit: h,
      // A marked plan charges exactly its cycle: 12, 4, 2 or 1 payment a
      // year.
      // Detection only finds monthly patterns (a 25 to 35-day median gap)
      // and the row reads "monthly", so a detected plan is 12 payments,
      // not 365 days over its average gap.
      yearly: (cycle ?? SubscriptionCycle.monthly).yearlyCost(h.expectedAmount),
      // A chit amount changes by agreement, not as a surprise charge.
      priceRise: isTransferCategory(h.categoryId) ? null : _priceRise(h),
    );
    if (isHidden) {
      hiddenItems.add(item);
    } else if (h.daysUntil(now) >= -kSubscriptionGraceDays) {
      active.add(item);
    } else {
      stopped.add(item);
    }
  }
  // Patterns arrive soonest-due first, which suits the active list; the
  // stopped ones read best by when they were last paid.
  stopped.sort((a, b) => b.hit.lastDate.compareTo(a.hit.lastDate));
  return SubscriptionSummary(
    active: active,
    stopped: stopped,
    hidden: hiddenItems,
  );
}

/// [buildSubscriptions] over [finance]'s confirmed rows, computed once per
/// (ledger revision, hide list, day) and shared by every screen that shows
/// it — the Cockpit hub stays mounted under the Subscriptions tab, and the
/// Breakdown line asks too, so each would otherwise rerun detection on the
/// same change.
SubscriptionSummary cachedSubscriptions(
  FinanceProvider finance,
  Set<String> hidden,
) {
  final now = DateTime.now();
  final day = DateTime(now.year, now.month, now.day);
  final hiddenKey = hiddenListKey(hidden);
  final c = _cache;
  if (c != null &&
      identical(c.rev, finance.revision) &&
      c.hidden == hiddenKey &&
      c.day == day) {
    return c.summary;
  }
  // Marks live on the provider, so finance.revision already changes with
  // them and needs no key of its own here.
  // Counted rows only: an uncounted wallet payment isn't spend.
  final summary = buildSubscriptions(
    finance.countedTransactions,
    now: now,
    alias: finance.merchantAlias,
    hidden: hidden,
    pinned: finance.subscriptionPins,
    owed: (hits) => owedHits(finance, hits, now),
  );
  _cache = (
    rev: finance.revision,
    hidden: hiddenKey,
    day: day,
    summary: summary,
  );
  return summary;
}

({Object rev, String hidden, DateTime day, SubscriptionSummary summary})?
_cache;

/// The hide list as a comparable value: the settings getter hands out a
/// fresh set on every call, so screens select on this instead.
String hiddenListKey(Set<String> hidden) =>
    (hidden.toList()..sort()).join('\n');

({double amount, DateTime since})? _priceRise(RecurringHit h) {
  final history = h.history;
  if (history.length < 2) return null;
  final last = history.last.amount;
  final previous = history[history.length - 2];
  final rise = last - previous.amount;
  if (rise < kPriceRiseMinAmount || rise < previous.amount * kPriceRiseMinPct) {
    return null;
  }
  return (amount: rise, since: previous.date);
}
