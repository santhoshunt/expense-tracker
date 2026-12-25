import 'dart:math' as math;

import '../models/transaction.dart';
import '../providers/finance_provider.dart';
import '../utils/dates.dart';
import '../utils/format.dart';

/// "Is this month unusual?" — the month against the one before it, against
/// what a month normally costs, and the same question per category.
///
/// The whole feature turns on one decision. On the 17th, this month holds 17
/// days of data; compared against a full previous month it would report a
/// saving every time. So every figure here is day-aligned: this month through
/// day N against other months through day N. A month that has already ended
/// compares in full, which is the same code path with N at the month's length.
///
/// Pure date and set math over [FinanceProvider]'s memoised month totals;
/// `now` is a parameter so tests never depend on the day they run.

/// Complete months behind the compared one that feed "usual".
const int kUsualWindowMonths = 6;

/// Below this many usable months there is no honest baseline to show.
const int kMinUsualMonths = 2;

/// Category rows shown before "Show all".
const int kTopMoversShown = 5;

/// A month under this share of the usual run's middle spend is missing
/// records, not a quiet month, and ends the run. Each month is measured
/// with its rows capped by [typicalRowCap].
const double kThinMonthShare = 0.25;

/// In the missing-records test of a usual month, one row counts for at
/// most this many typical (median) rows, so one big purchase cannot set
/// the bar a normal month is held to.
const double kTypicalRowCap = 4;

/// The most one row of [amounts] counts for in the missing-records test:
/// [kTypicalRowCap] times their median. With a capped month total the test
/// asks whether rows were recorded, not how much was spent.
double typicalRowCap(Iterable<double> amounts) =>
    kTypicalRowCap * median(amounts.toList());

/// A rise above this fraction (100%) reads as "N times", not a percentage.
const double kTimesAbove = 1.0;

/// A difference under a rupee is rounding, not news. Every icon, chip and
/// phrase that plays a delta down agrees through this one threshold.
bool negligibleDelta(double delta) => delta.abs() < 1;

/// Which of the four shapes a comparison has. Only [ok] carries a meaningful
/// percentage: the other three exist because dividing by a zero baseline
/// produces an infinity, not an insight.
enum CompareState {
  ok,

  /// Spent now, never in the reference window.
  newThisMonth,

  /// Spent in the reference window, nothing so far this time.
  noneThisMonth,

  /// The reference is not on record in full: fewer than [kMinUsualMonths]
  /// complete months for "usual", or a previous month the records only
  /// start part-way through (or after).
  notEnoughHistory,
}

/// One side-by-side figure: what was spent, and what it is measured against.
class SpendCompare {
  /// The compared month, counting days 1..`throughDay`.
  final double actual;

  /// The same window of the previous month, or the median of the usual ones.
  final double reference;

  /// [reference] over whole months.
  final double referenceFull;

  final CompareState state;

  const SpendCompare({
    required this.actual,
    required this.reference,
    required this.referenceFull,
    required this.state,
  });

  double get delta => actual - reference;

  /// Null when there is no baseline to divide by.
  double? get deltaPct => reference <= 0 ? null : delta / reference;

  /// Too small a difference to colour, arrow or phrase as a change.
  bool get negligible => negligibleDelta(delta);

  /// Nothing on either side, so there is no comparison to draw.
  bool get empty => actual <= 0 && reference <= 0;
}

/// One category's spend against its usual.
class CategoryCompare {
  final TxCategory category;
  final double actual;
  final double usual;
  final CompareState state;

  const CategoryCompare({
    required this.category,
    required this.actual,
    required this.usual,
    required this.state,
  });

  double get delta => actual - usual;

  /// Null when there is no usual to divide by (a new-this-month category).
  double? get deltaPct => usual <= 0 ? null : delta / usual;

  /// Too small a difference to colour, arrow or phrase as a change.
  bool get negligible => negligibleDelta(delta);
}

/// Everything the three dashboard cards render for one month.
class MonthComparison {
  final DateTime month;
  final DateTime previousMonth;

  /// Day-of-month both sides are cut at.
  final int throughDay;

  /// [month] is still running, so [throughDay] is short of its length.
  final bool partial;

  /// How many complete months fed the median, for the shortfall copy.
  final int usualMonths;

  final SpendCompare vsPrevious;
  final SpendCompare vsUsual;

  /// Largest deviation from usual first, in either direction. Categories
  /// quiet in both windows are left out.
  final List<CategoryCompare> categories;

  const MonthComparison({
    required this.month,
    required this.previousMonth,
    required this.throughDay,
    required this.partial,
    required this.usualMonths,
    required this.vsPrevious,
    required this.vsUsual,
    required this.categories,
  });
}

/// Middle value of [values], averaging the two middles for an even count.
///
/// A median rather than a mean: one insurance premium or flight would
/// otherwise raise "usual" for the next six months, and per-category that
/// single spike is the common case rather than the exception.
double median(List<double> values) {
  if (values.isEmpty) return 0;
  final sorted = [...values]..sort();
  final mid = sorted.length ~/ 2;
  return sorted.length.isOdd
      ? sorted[mid]
      : (sorted[mid - 1] + sorted[mid]) / 2;
}

/// What a month of [months] cost on average, over those that have ended by
/// [thisMonth] and are fully on record: a running month, one before the
/// records, one they start part-way through or one with nothing recorded (an
/// import gap) would drag it down. Null when none qualifies.
double? averageOfFinishedMonths(
  FinanceProvider finance,
  List<DateTime> months, {
  required DateTime thisMonth,
}) {
  final oldest = finance.firstTransactionDate;
  if (oldest == null) return null;
  final firstMonth = DateTime(
    oldest.year,
    oldest.month + (oldest.day == 1 ? 0 : 1),
  );
  final recorded = finance.monthsWithData.toSet();
  final finished = [
    for (final m in months)
      if (m.isBefore(thisMonth) &&
          !m.isBefore(firstMonth) &&
          recorded.contains(m))
        m,
  ];
  return finished.isEmpty
      ? null
      : finished.fold<double>(0, (s, m) => s + finance.expenseInMonth(m)) /
            finished.length;
}

/// The unbroken run of complete months on record behind [month], newest
/// first, up to [kUsualWindowMonths].
///
/// A month holding no rows at all means missing records far more often than
/// it means a month without a single transaction, and folding those zeros
/// into a median would report a baseline that is an artefact of the import
/// history rather than of spending. The run also stops at a first month the
/// records join part-way through, for the same reason.
List<DateTime> recordedMonthsBefore(FinanceProvider finance, DateTime month) {
  final first = finance.firstTransactionDate;
  if (first == null) return const [];
  final covered = {
    for (final m in finance.monthsWithData) m.year * 12 + m.month,
  };
  final out = <DateTime>[];
  for (var k = 1; k <= kUsualWindowMonths; k++) {
    final m = DateTime(month.year, month.month - k);
    if (!covered.contains(m.year * 12 + m.month)) break;
    if (m.year == first.year && m.month == first.month && first.day > 1) break;
    // A month before the records start holds only rows counted in from
    // later (Tx.countIn), never a month on record.
    if (m.isBefore(DateTime(first.year, first.month))) break;
    out.add(m);
  }
  return out;
}

/// The complete months behind [month] whose figures the ledger can support,
/// oldest first: [recordedMonthsBefore], where a month with under a quarter
/// of the run's middle spend is a gap in the records, not a quiet month, and
/// stops the run too. The test measures each month with every row capped
/// at [typicalRowCap], so with two months on record one big purchase
/// cannot raise the middle past the normal month beside it.
List<DateTime> usualWindow(FinanceProvider finance, DateTime month) {
  final out = recordedMonthsBefore(finance, month);
  // The rows [FinanceProvider.expenseInMonth] adds up, month by month.
  final spendByMonth = [
    for (final m in out)
      [
        for (final t in finance.confirmedInMonth(m))
          if (t.type == TxType.expense &&
              !isTransferCategory(t.categoryId) &&
              finance.countsInTotals(t) &&
              finance.netSpendOf(t) > 0)
            finance.netSpendOf(t),
      ],
  ];
  final cap = typicalRowCap([for (final rows in spendByMonth) ...rows]);
  final capped = [
    for (final rows in spendByMonth)
      rows.fold(0.0, (s, a) => s + math.min(a, cap)),
  ];
  // `out` runs newest first. A thin month stops the run where it sits, the
  // way an empty one does; with a middle of 0 nothing counts as thin.
  final floor = kThinMonthShare * median(capped);
  final kept = <DateTime>[];
  for (var i = 0; i < out.length; i++) {
    if (floor > 0 && capped[i] < floor) break;
    kept.add(out[i]);
  }
  return kept.reversed.toList();
}

MonthComparison buildMonthComparison(
  FinanceProvider finance,
  DateTime month, {
  required DateTime now,
}) {
  final anchor = DateTime(month.year, month.month);
  final days = daysInMonth(anchor.year, anchor.month);
  final running = anchor.year == now.year && anchor.month == now.month;
  final throughDay = running ? now.day.clamp(1, days) : days;
  final partial = throughDay < days;
  final previous = DateTime(anchor.year, anchor.month - 1);
  // A month that hasn't started yet exists only through rows counted in
  // ahead (a salary on the 30th counted on the 1st). Its references would be
  // this month, still running, taken as if whole: compare against nothing.
  final future = anchor.isAfter(DateTime(now.year, now.month));
  final window = future ? const <DateTime>[] : usualWindow(finance, anchor);
  final first = finance.firstTransactionDate;
  // Last month only counts as a reference when the records cover all of it:
  // started part-way through, its "same day" figure is a few days of data.
  final previousCovered =
      !future &&
      first != null &&
      !DateTime(first.year, first.month, first.day).isAfter(previous);

  // Day-alignment only applies while the compared month is still running.
  // Once it has ended, every side is taken whole: cutting a 31-day reference
  // month at 30 days, because the compared month happened to be that long,
  // would understate it for no reason.
  double spent(DateTime m) => partial
      ? finance.expenseInMonthThrough(m, throughDay)
      : finance.expenseInMonth(m);

  final actual = spent(anchor);

  final prevRef = previousCovered ? spent(previous) : 0.0;
  final prevFull = previousCovered ? finance.expenseInMonth(previous) : 0.0;
  final usualRef = median([for (final m in window) spent(m)]);
  final usualFull = median([for (final m in window) finance.expenseInMonth(m)]);

  return MonthComparison(
    month: anchor,
    previousMonth: previous,
    throughDay: throughDay,
    partial: partial,
    usualMonths: window.length,
    vsPrevious: SpendCompare(
      actual: actual,
      reference: prevRef,
      referenceFull: prevFull,
      state: previousCovered
          ? compareStateFor(actual, prevRef)
          : CompareState.notEnoughHistory,
    ),
    vsUsual: SpendCompare(
      actual: actual,
      reference: usualRef,
      referenceFull: usualFull,
      state: window.length < kMinUsualMonths
          ? CompareState.notEnoughHistory
          : compareStateFor(actual, usualRef),
    ),
    categories: _categories(
      finance,
      anchor,
      window,
      partial ? throughDay : null,
    ),
  );
}

/// Usual spend by each day of [month]: entry d-1 is the median, over the
/// [usualWindow] months, of what each spent from the 1st through day d.
/// Entry `now.day - 1` is [buildMonthComparison]'s usual reference while
/// the month runs; on its last day that compares whole months, which is
/// entry 30. Always 31 entries (a shorter month holds its total); null when
/// fewer than [kMinUsualMonths] months can be compared. Feeds the pace
/// widget, which reads the entry for whatever day it renders on.
List<double>? usualCumulativeByDay(FinanceProvider finance, DateTime month) {
  final window = usualWindow(finance, DateTime(month.year, month.month));
  if (window.length < kMinUsualMonths) return null;
  final curves = [
    for (final m in window)
      () {
        final byDay = finance.expenseByDayInMonth(m);
        var total = 0.0;
        return [for (var d = 1; d <= 31; d++) total += byDay[d] ?? 0];
      }(),
  ];
  return [
    for (var d = 0; d < 31; d++) median([for (final c in curves) c[d]]),
  ];
}

/// "2.7" for 2.7, "3" for 3.0, "12" for 12.4: one decimal under 10, whole
/// numbers from 10.
String _times(double ratio) {
  if (ratio >= 10) return '${ratio.round()}';
  final s = ratio.toStringAsFixed(1);
  return s.endsWith('.0') ? s.substring(0, s.length - 2) : s;
}

/// "2.7 times" for a rise of more than 100%, else null. Falls stay as
/// percentages because they cannot pass 100%.
String? timesPhrase(double? pct) {
  if (pct == null || pct <= kTimesAbove) return null;
  return '${_times(1 + pct)} times';
}

/// "₹3,100 (21%) more", "₹900 less", "About the same", and above a doubling
/// "₹30,000 more, 2.7 times as much". [than] names what it is measured
/// against (" than Sep"), placed before the times clause; empty keeps the
/// magnitude bare so both cards share one phrasing.
String deltaPhrase(SpendCompare c, {String than = ''}) {
  final d = c.delta;
  if (c.negligible) return 'About the same';
  final pct = c.deltaPct;
  final times = d > 0 ? timesPhrase(pct) : null;
  if (times != null) {
    return '${fmtMoneyWhole(d.abs())} more$than, $times as much';
  }
  final suffix = pct == null ? '' : ' (${(pct.abs() * 100).round()}%)';
  return '${fmtMoneyWhole(d.abs())}$suffix ${d > 0 ? 'more' : 'less'}$than';
}

/// The shape of [actual] against [reference]: a zero baseline has no
/// percentage, only a shape. Shared with the year comparison.
CompareState compareStateFor(double actual, double reference) {
  if (reference <= 0 && actual > 0) return CompareState.newThisMonth;
  if (actual <= 0 && reference > 0) return CompareState.noneThisMonth;
  return CompareState.ok;
}

/// [throughDay] is null once the compared month has ended, which takes every
/// month whole.
List<CategoryCompare> _categories(
  FinanceProvider finance,
  DateTime month,
  List<DateTime> window,
  int? throughDay,
) {
  // Keyed by the RAW bucket id throughout: the provider synthesises a fresh
  // TxCategory per month (so dangling ids keep deep-linking), and comparing
  // those by identity would never match across months.
  final labels = <String, TxCategory>{};
  Map<String, double> byId(DateTime m) {
    final rows = throughDay == null
        ? finance.expenseByCategory(m)
        : finance.expenseByCategoryThrough(m, throughDay);
    final out = <String, double>{};
    for (final e in rows) {
      out[e.key.id] = e.value;
      labels.putIfAbsent(e.key.id, () => e.key);
    }
    return out;
  }

  final actual = byId(month);
  final history = [for (final m in window) (m, byId(m))];
  final ids = {...actual.keys, for (final (_, h) in history) ...h.keys};

  // Each category's usual starts at its own first spend: months before it
  // existed say nothing about it.
  // Compared as `year * 12 + month - 1`, so the pass builds no date per
  // row; each category's month becomes a date once, after it.
  final firstKey = <String, int>{};
  for (final t in finance.countedTransactions) {
    if (t.type != TxType.expense) continue;
    final d = t.effectiveDate;
    final k = d.year * 12 + d.month - 1;
    final seen = firstKey[t.categoryId];
    if (seen == null || k < seen) firstKey[t.categoryId] = k;
  }
  final firstSpend = {
    for (final e in firstKey.entries)
      e.key: DateTime(e.value ~/ 12, e.value % 12 + 1),
  };

  final out = [
    for (final id in ids)
      () {
        final a = actual[id] ?? 0;
        final start = firstSpend[id];
        // Absent months after the first spend count as zero, not as
        // missing: a category bought once in six months is unusual, and
        // that is the point.
        final usual = median([
          for (final (m, h) in history)
            if (start != null && !m.isBefore(start)) h[id] ?? 0,
        ]);
        return CategoryCompare(
          category: labels[id]!,
          actual: a,
          usual: usual,
          state: compareStateFor(a, usual),
        );
      }(),
  ]..removeWhere((c) => c.actual <= 0 && c.usual <= 0);

  out.sort((a, b) => b.delta.abs().compareTo(a.delta.abs()));
  return out;
}
