import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/account.dart' show Account;
import '../models/dashboard_layout.dart';
import '../providers/finance_provider.dart';
import '../providers/settings_provider.dart';
import '../screens/app_nav.dart';
import '../screens/cockpit_tabs.dart' show openLookBudget;
import '../screens/dashboard_screen.dart' show showBillsDueSheet;
import '../services/balance_gap.dart' show BalanceGap;
import '../services/import_health.dart';
import '../services/safe_to_spend.dart';
import '../services/subscriptions.dart' show hiddenListKey;
import '../services/update_service.dart' show availableUpdate;
import '../utils/format.dart';
import '../widgets/balance_gap_card.dart';
import '../widgets/card_limit_card.dart';
import '../widgets/import_health_banner.dart';
import '../widgets/update_banner.dart';
import 'every_bill.dart';
import 'look_colors.dart';
import 'month_layout.dart' show MonthPart;
import 'notices_page.dart';
import 'recap_page.dart';

/// What the budget has left, how far over it the month is, or with no budget
/// what the month spent: "₹24,400" and "left, ₹35,600 spent of ₹60,000".
typedef MonthLeft = ({
  String amount,
  String words,

  /// The budget card's own verdict; null when the figure says it all.
  String? verdict,
  bool verdictOver,
  bool over,

  /// Whether there is a budget at all.
  bool hasBudget,
  VoidCallback onTap,
});

/// One of the two things that may wait for an answer.
typedef MonthTile = ({
  String title,
  String words,

  /// Nothing to do: the title steps back.
  bool quiet,
  VoidCallback onTap,
});

/// One more thing to say.
typedef MonthLine = ({String words, VoidCallback onTap});

/// What the first tab says of its month beside the categories, worked out
/// once for both of its faces, the map and the planets: what is left, what
/// waits for an answer, the bills and one more line.
mixin MonthFacts<T extends StatefulWidget> on State<T> {
  /// The month that shows.
  DateTime get factsMonth;

  /// Opens the month's page, on [section] where there is one: outside the
  /// new look the map stands alone and leaves the answers to the dashboard.
  void openDetails({DashboardSection? section});

  /// What the import warnings are read from.
  ImportHealthState _health = ImportHealthState.empty;
  DateTime? _lastScan;

  /// The ledger they were last read with.
  Object? _importsRev;

  late final AppLifecycleListener _onReturn;

  @override
  void initState() {
    super.initState();
    // An import in the background may have written since.
    _onReturn = AppLifecycleListener(onShow: _readImports);
    importHealthChanged.addListener(_readImports);
    availableUpdate.addListener(_onUpdate);
    _readImports();
  }

  @override
  void dispose() {
    _onReturn.dispose();
    importHealthChanged.removeListener(_readImports);
    availableUpdate.removeListener(_onUpdate);
    super.dispose();
  }

  void _onUpdate() => setState(() {});

  Future<void> _readImports({bool fromStorage = true}) async {
    final (health, lastScan) = await loadImportHealth(fromStorage: fromStorage);
    if (!mounted) return;
    setState(() {
      _health = health;
      _lastScan = lastScan;
    });
  }

  /// This month against the cap, null without one, as the dashboard's budget
  /// card has it, and every bill still due. Worked out once per ledger, cap,
  /// hidden bills and day: finding the regular payments reads the whole
  /// ledger, and playing the month rebuilds every day.
  Object? _billsKey;
  SafeToSpend? _safe;
  List<DueBill> _bills = const [];

  /// Every bill due by the month's end or in the next 7 days, for a build
  /// ([everyBillDue]). Before [leftOf] and [monthTiles], which count with it.
  List<DueBill> watchMonthBills(FinanceProvider finance, DateTime now) {
    final (cap, hiddenKey) = context.select<SettingsProvider, (double, String)>(
      // A bill hidden or shown again changes them.
      (s) => (s.monthlyBudget, hiddenListKey(s.hiddenUpcoming)),
    );
    final key = (
      finance.revision,
      cap,
      hiddenKey,
      DateTime(now.year, now.month, now.day),
    );
    // Out of sight the last answer does: coming back rebuilds.
    final seen = TickerMode.valuesOf(context).enabled;
    if (_billsKey == key || (!seen && _billsKey != null)) return _bills;
    _billsKey = key;
    final patterns = regularPayments(finance, now);
    final hidden = context.read<SettingsProvider>().hiddenUpcoming;
    final safe = computeSafeToSpend(
      finance,
      // The bills do not depend on the cap, but without one there is no
      // answer at all.
      cap: cap > 0 ? cap : 1,
      patterns: patterns,
      hidden: hidden,
      now: now,
    )!;
    _safe = cap > 0 ? safe : null;
    return _bills = everyBillDue(
      finance,
      patterns: patterns,
      hidden: hidden,
      now: now,
    );
  }

  /// The Overview's import warnings, most urgent first, worked out again
  /// when the ledger, the record or the day moves.
  Object? _warningsKey;
  List<ImportWarning> _warnings = const [];

  List<ImportWarning> _importWarnings(FinanceProvider finance, DateTime now) {
    final key = (
      finance.revision,
      _health,
      _lastScan,
      DateTime(now.year, now.month, now.day),
    );
    if (_warningsKey == key) return _warnings;
    _warningsKey = key;
    return _warnings = buildImportWarnings(
      _health,
      detectSilentBanks(
        finance.transactions.followedBy(finance.pendingTransactions),
        now,
        scannedUntil: _lastScan,
      ),
      now,
    );
  }

  /// What is left of [cap] once [spent] is, by [day] or with null in all of
  /// the month.
  MonthLeft leftOf({
    required double cap,
    required double spent,
    required int? day,
    required DateTime now,
  }) {
    final month = factsMonth;
    final thisMonth = month.year == now.year && month.month == now.month;
    final when = thisMonth ? 'this month' : 'in ${monthFormat.format(month)}';
    final on = day == null ? null : '$day ${monthFormat.format(month)}';
    final used = '${fmtMoneyWhole(spent)} spent of ${fmtMoneyWhole(cap)}';
    final left = asShown(cap - spent, fmtMoneyWhole);
    final over = cap > 0 && left < 0;
    final safe = thisMonth && day == null ? _safe : null;
    final waiting = (safe?.pendingSpent ?? 0) > 0;
    final String words;
    if (cap <= 0) {
      words = on != null ? 'spent by $on' : 'spent $when. Tap to set a budget.';
    } else if (over) {
      words = 'over, $used';
    } else if (on != null) {
      words = 'left on $on';
    } else if (month.isBefore(DateTime(now.year, now.month))) {
      words = 'was left, $used';
    } else if (thisMonth && spent <= 0 && !waiting) {
      words = 'to spend this month. Nothing used yet.';
    } else {
      // A month ahead is reached when a row is dated into it.
      words = 'left, $used';
    }
    return (
      amount: fmtMoneyWhole(cap > 0 ? left.abs() : spent),
      words: words,
      // The figure above counts neither what waits for review nor the bills
      // due; the budget card's verdict counts both.
      verdict: safe == null ? null : afterBills(safe),
      verdictOver: safe?.over ?? false,
      over: over,
      hasBudget: cap > 0,
      // Drawn alone, outside the new look, the tile has the dashboard's card
      // and Cockpit's field.
      onTap: () => isNewLook(context)
          ? openLookBudget(context, month: month)
          : cap > 0
          ? openDetails(section: DashboardSection.monthlyBudget)
          : goCockpitBudgets(context),
    );
  }

  /// What waits for an answer now, whichever month shows: imports to
  /// review, or a stopped import or a missing payment, and bills due. In the
  /// new look [more] is a line for what the two leave unsaid.
  (MonthTile review, MonthTile due, MonthLine? more) monthTiles(
    FinanceProvider finance,
    DateTime now,
  ) {
    // Rebuilt when a suggestion is dismissed or restored, as Home's badge.
    context.select<SettingsProvider, int>(
      (s) => s.dismissedPairSuggestions.length,
    );
    final reviews = finance.reviewCount(
      context.read<SettingsProvider>().dismissedPairSuggestions,
    );
    final gaps = watchBalanceGaps(context);
    final limits = watchLowLimits(context);
    if (!identical(_importsRev, finance.revision)) {
      // Delete all data drops the import record with no signal of its own.
      if (_importsRev != null) _readImports(fromStorage: false);
      _importsRev = finance.revision;
    }
    final warnings = _importWarnings(finance, now);
    // A ledger with nothing in it has two ways to start instead.
    final fresh = !finance.hasTransactions;

    // Where a notice's card is, with Dismiss and the other answers.
    void notice() => isNewLook(context)
        ? openLookNotices(context)
        : openDetails(section: DashboardSection.week);

    final MonthTile review;
    if (reviews > 0) {
      review = (
        title: '$reviews to review',
        words: 'Check what was imported',
        quiet: false,
        onTap: () => goReview(context),
      );
    } else if (warnings.isNotEmpty) {
      review = (
        title: 'Not importing',
        words: importWarningTitle(warnings.first),
        quiet: false,
        onTap: notice,
      );
    } else if (limits.isNotEmpty) {
      review = (
        title: 'Check a card',
        words: 'The limit of ${limits.first.displayName} looks too low',
        quiet: false,
        onTap: notice,
      );
    } else if (gaps.isNotEmpty) {
      review = (
        title: gaps.length == 1
            ? 'Missing payment'
            : '${gaps.length} missing payments',
        words: balanceGapTitle(gaps.first),
        quiet: false,
        onTap: () => showGapsSheet(context),
      );
    } else if (fresh && AppNav.instance.canImportSms) {
      review = (
        title: 'Read bank SMS',
        words: 'Fills in this month by itself',
        quiet: false,
        onTap: () => AppNav.instance.importSms(context),
      );
    } else {
      review = (
        title: 'All reviewed',
        words: 'Nothing waiting',
        quiet: true,
        onTap: () => goReview(context),
      );
    }

    final MonthTile due;
    final bills = _bills;
    if (bills.isNotEmpty) {
      final next = bills.first;
      // Charges the app has still to record are nothing to pay late.
      final late =
          next.emiPlanId == null &&
          next.due.isBefore(DateTime(now.year, now.month, now.day));
      due = (
        title: '${bills.length} ${bills.length == 1 ? 'bill' : 'bills'} due',
        words:
            '${late ? 'Overdue' : 'Next'}: '
            '${next.label.replaceAll(' · ', ', ')}, '
            '${billDay(next.due, now: now)}',
        quiet: false,
        // Bills lists the same ones first. Drawn alone, outside the new
        // look, the tile opens them as a sheet.
        onTap: () => isNewLook(context)
            ? goBills(context)
            : showBillsDueSheet(context, bills),
      );
    } else if (fresh && finance.reminders.isEmpty) {
      due = (
        title: 'Add a bill',
        words: 'So it can remind you',
        quiet: false,
        onTap: () => goNewReminder(context),
      );
    } else {
      due = (
        title: 'No bills due',
        words: switch (billsDueEnd(now)) {
          final end when end.month != now.month =>
            'Nothing due by ${fmtDateCompact(end)}',
          _ => 'Nothing due in ${monthFormat.format(now)}',
        },
        quiet: true,
        onTap: () => isNewLook(context)
            ? goBills(context)
            : openDetails(section: DashboardSection.projection),
      );
    }

    return (
      review,
      due,
      context.select<SettingsProvider, bool>((s) => s.isNewLook)
          ? _more(
              finance,
              // Never what the tile above says already.
              warning: reviews > 0 ? warnings.firstOrNull : null,
              limit: reviews > 0 || warnings.isNotEmpty
                  ? limits.firstOrNull
                  : null,
              gap: reviews > 0 || warnings.isNotEmpty || limits.isNotEmpty
                  ? gaps.firstOrNull
                  : null,
            )
          : null,
    );
  }

  /// The most pressing thing the tiles leave unsaid: bank alerts, a card
  /// limit that looks too low, a missing payment, last month's recap in the
  /// first days of this one, an update.
  MonthLine? _more(
    FinanceProvider finance, {
    required ImportWarning? warning,
    required Account? limit,
    required BalanceGap? gap,
  }) {
    final settings = context.read<SettingsProvider>();
    context.select<SettingsProvider, (String?, bool)>(
      (s) => (s.recapDismissed, s.monthPartHidden(MonthPart.recap)),
    );
    void notices() => openLookNotices(context);
    if (warning != null) {
      return (words: importWarningTitle(warning), onTap: notices);
    }
    if (limit != null) return (words: lowLimitTitle(limit), onTap: notices);
    if (gap != null) return (words: balanceGapTitle(gap), onTap: notices);
    final recap = recapOnMap(finance, settings);
    if (recap != null &&
        !settings.monthPartHidden(MonthPart.recap) &&
        factsMonth == DateTime(recap.year, recap.month + 1)) {
      return (
        words: '${monthFormat.format(recap)} recap',
        onTap: () => openLookRecap(context, recap),
      );
    }
    if (UpdateBanner.showing(context, availableUpdate.value)) {
      return (
        words: 'Update available: ${availableUpdate.value!.newer.first.tag}',
        onTap: notices,
      );
    }
    return null;
  }
}
