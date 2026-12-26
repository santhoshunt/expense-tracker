import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../look/account_block.dart';
import '../look/widget_look.dart';
import '../models/account.dart';
import '../models/card_rewards.dart';
import '../models/dashboard_layout.dart';
import '../models/heatmap_filter.dart';
import '../models/spend_budget.dart';
import '../models/transaction.dart';
import '../providers/finance_provider.dart';
import '../providers/settings_provider.dart';
import '../utils/contrast.dart';
import '../utils/figma_palette.dart';
import '../utils/format.dart';
import '../widgets/spending_heatmap.dart';
import '../widgets/trip_budget_card.dart';
import 'big_bills.dart';
import 'budget_widget_service.dart';
import 'card_bill.dart';
import 'card_rewards.dart';
import 'forward_series.dart';
import 'import_checks.dart';
import 'launch_actions.dart';
import 'notification_ids.dart';
import 'recurring_detector.dart';
import 'safe_to_spend.dart';
import 'spend_comparison.dart';
import 'subscriptions.dart';
import 'upcoming_items.dart';
import 'weekly_digest.dart';

/// Upcoming rows the widget carries; it shows the first three still due.
const int kUpcomingWidgetRows = 5;

/// Days since 1970-01-01 for [d]'s local calendar date. Kotlin compares
/// these with `LocalDate.now().toEpochDay()`, so "today" and "in 3 days" are
/// worked out on the day the widget draws, not the day the app last ran.
int epochDay(DateTime d) =>
    DateTime.utc(d.year, d.month, d.day).millisecondsSinceEpoch ~/
    Duration.millisecondsPerDay;

/// Feeds the Month pace, Upcoming, Today and Add, Spending split, Recent,
/// Big bills, This week, Accounts, Payments to check, Expected balance,
/// Card cycle, Trip budget, Cash in hand, Subscriptions, Who owes you,
/// Cashbacks and Spending heatmap widgets (HomeWidgets.kt). Like [BudgetWidgetService], Dart
/// computes and native draws; the snapshot carries dates and a usual-by-day
/// curve so the widgets stay right across midnight without the app running.
class HomeWidgetsService {
  /// [headless]: synced from the background import's engine, which has no
  /// view; see [widgetBrightness].
  HomeWidgetsService({this.headless = false});

  final bool headless;

  static const _dataKey = 'home_widget_data_v1';
  static const _themeKey = 'budget_widget_theme_v1';
  static const _channel = MethodChannel('expense_tracker/sms');

  String? _lastWritten;

  // Recurring detection scans the whole ledger: once per data change or day.
  Object? _hitsRev;
  int? _hitsDay;
  List<RecurringHit> _hits = const [];
  List<RecurringHit> _patterns = const [];

  List<RecurringHit> _recurring(FinanceProvider finance, DateTime now) {
    final day = epochDay(now);
    if (!identical(_hitsRev, finance.revision) || _hitsDay != day) {
      _hitsRev = finance.revision;
      _hitsDay = day;
      // Every live pattern, for Big bills and Expected balance; Upcoming's
      // window of them is what detectRecurring would keep.
      _patterns = detectRecurringPatterns(
        finance.countedTransactions,
        now: now,
        alias: finance.merchantAlias,
        pinned: finance.subscriptionPins,
      );
      _hits = [
        for (final h in _patterns)
          if (h.daysUntil(now) <= 14 && h.daysUntil(now) >= -7) h,
      ];
    }
    return _hits;
  }

  Future<void> sync(FinanceProvider finance, SettingsProvider settings) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    final now = DateTime.now();
    // Read once: the glyph colours and the theme must agree on light.
    final brightness = await widgetBrightness(headless: headless);
    final json = jsonEncode(
      buildHomeWidgetSnapshot(
        finance,
        settings,
        now,
        _recurring(finance, now),
        patterns: _patterns,
        subscriptions: cachedSubscriptions(finance, settings.hiddenUpcoming),
        light: widgetThemeIsLight(settings, brightness),
        look: widgetSkinOf(settings) != WidgetSkin.classic,
      ),
    );
    final theme = jsonEncode(buildWidgetTheme(settings, brightness));
    final look = widgetLookJson(finance, settings);
    if ('$json$theme$look' == _lastWritten) return;
    _lastWritten = '$json$theme$look';
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_dataKey, json);
    await prefs.setString(_themeKey, theme);
    await writeWidgetLook(prefs, look);
    try {
      await _channel.invokeMethod<void>('updateHomeWidgets');
    } on PlatformException {
      // The data is written; the next ping or the midnight redraw shows it.
    } on MissingPluginException {
      // Headless/test environments have no platform handler.
    }
  }
}

/// The widgets' snapshot for [now]. Amounts are formatted here so the ₹
/// grouping matches the app; the raw figures ride along for the bar.
/// [light] is the widget theme's brightness ([widgetThemeIsLight]), which
/// the category glyph colours are baked for. [subscriptions] is the app's
/// cached list ([cachedSubscriptions]); without it the snapshot builds one
/// for [now], since the cache dates its rows by the real day. [look]: for
/// the New widgets, which draw more figures and block colours; without it
/// the snapshot is what Classic's have always read.
Map<String, dynamic> buildHomeWidgetSnapshot(
  FinanceProvider finance,
  SettingsProvider settings,
  DateTime now,
  List<RecurringHit> hits, {
  List<RecurringHit>? patterns,
  SubscriptionSummary? subscriptions,
  bool light = false,
  bool look = false,
}) {
  final month = DateTime(now.year, now.month);
  final spent = finance.expenseInMonth(month);
  final cap = settings.monthlyBudget;
  final today = finance.spendOnDay(now);
  final allUpcoming = buildUpcomingItems(
    finance,
    hits: hits,
    hidden: settings.hiddenUpcoming,
    now: now,
  );
  // Every live pattern: Big bills spreads the quarterly, half-yearly and
  // yearly ones, and Expected balance counts each bill on its day.
  final allPatterns =
      patterns ??
      detectRecurringPatterns(
        finance.countedTransactions,
        now: now,
        alias: finance.merchantAlias,
        pinned: finance.subscriptionPins,
      );
  final bigBills = buildBigBillsPlan(
    finance,
    patterns: allPatterns,
    hidden: settings.hiddenUpcoming,
    now: now,
  );
  final due = [
    for (final u in allUpcoming)
      // No card cycle that owes nothing yet; income due (a salary) shows
      // too, in green.
      if (!u.muted && u.days >= -7) u,
  ];
  final upcoming = due.take(kUpcomingWidgetRows);
  final subs =
      subscriptions ??
      buildSubscriptions(
        finance.countedTransactions,
        now: now,
        alias: finance.merchantAlias,
        hidden: settings.hiddenUpcoming,
        pinned: finance.subscriptionPins,
      );
  final hideIncome = settings.hideIncome;
  // Everything the review sheet lists, whatever its date: the app's badge,
  // and where each widget's count leads.
  final toReview = finance.reviewCount(settings.dismissedPairSuggestions);
  final reviewAmount = _reviewAmount(finance, hideIncome);
  final reviewAmountLabel = reviewAmount < 0.5
      ? ''
      : fmtMoneyWhole(reviewAmount);
  return {
    'computedDay': epochDay(now),
    // year * 12 + month: compared as a number, so no locale can change it.
    'monthKey': month.year * 12 + month.month,
    'monthLabel': DateFormat('MMMM').format(month),
    // Today and Recent name it; the This week block carries it too.
    'toReview': toReview,
    // What the waiting imports add up to, beside the count. Empty when
    // nothing waits or only suggestions do.
    'reviewAmount': reviewAmount,
    'reviewAmountLabel': reviewAmountLabel,
    'pace': {
      'spent': spent,
      'spentLabel': fmtMoneyTidy(spent),
      'cap': cap,
      'capLabel': fmtMoneyTidy(cap),
      'usualByDay': usualCumulativeByDay(finance, month),
    },
    'upcoming': [
      for (final u in upcoming) _upcomingRow(u, hideIncome, light, look: look),
    ],
    'recent': [
      for (final t in finance.transactions.take(kRecentWidgetRows))
        _recentRow(finance, t, hideIncome, light, look: look),
    ],
    'split': _split(finance, month),
    'today': {
      'day': epochDay(now),
      'spent': today.spent,
      'spentLabel': fmtMoneyTidy(today.spent),
      'count': today.count,
    },
    // Left out with no big bills: the widget shows its empty line.
    if (!bigBills.isEmpty) 'bigBills': _bigBills(bigBills, month),
    'week': _week(finance, now, toReview, reviewAmountLabel),
    'accounts': _accounts(finance, now, look: look),
    // The Expected balance widgets: whole-rupee balances day by day from
    // today. Kotlin drops the days gone by and dates the rest, so a
    // snapshot from yesterday never shows yesterday's dates.
    'ahead': {
      'startDay': epochDay(now),
      'balances': [
        for (final d in aheadSeries(
          finance,
          patterns: allPatterns,
          hidden: settings.hiddenUpcoming,
          now: now,
        ).series.days)
          d.balance.round(),
      ],
    },
    'cards': [
      for (final a in finance.openAccounts)
        if (a.isCard) _cardRow(finance, a, now),
    ],
    // The Cashbacks widget: what each card with rewards earned this cycle.
    'cashbacks': _cashbacks(finance, now),
    // Whether any open card has reward rules (cardRewardsFor's own test),
    // so an empty list above tells "nothing earned yet" from "nothing set
    // up". Kotlin reads a snapshot without it the old way.
    'cashbacksSetUp': finance.openAccounts.any(
      (a) => a.isCard && a.rewards != null,
    ),
    // Running and upcoming trips with their dates as epoch days: Kotlin
    // picks the stage on the day it draws.
    'trip': _tripBlock(finance, settings, now, month),
    // The Cash in hand widget: the open Cash accounts' total and count.
    'cash': {
      'total': finance.cashBalanceTotal,
      'count': finance.cashBalanceCount,
    },
    // The Subscriptions widget: the monthly cost and the soonest renewals.
    'subscriptions': _subscriptionsBlock(subs, look: look),
    // The Who owes you widget: the total owed back and who owes most.
    'owed': _owedBlock(finance),
    // The Spending heatmap widget: this month by day for each choice.
    'heatmap': _heatmapBlock(
      finance,
      month,
      heatmapBillsDue(
        finance,
        patterns: allPatterns,
        hidden: settings.hiddenUpcoming,
        now: now,
      ),
    ),
    // Left out while the ledger failed to load: no row could be confirmed.
    // Shown whatever the payment-to-check notes switch says.
    if (finance.loadWarnings.isEmpty)
      'checks': _checks(finance, hideIncome, light, look: look),
    if (look)
      'look': buildLookBlock(
        finance,
        settings,
        month,
        dueDays: [for (final u in due) epochDay(u.due)],
        subscriptions: subs.active.length,
        recent: [
          for (final t
              in finance.transactions
                  .skip(kRecentWidgetRows)
                  .take(kLookWidgetRows - kRecentWidgetRows))
            _recentRow(finance, t, hideIncome, light, look: true),
        ],
        upcoming: [
          for (final u
              in due
                  .skip(kUpcomingWidgetRows)
                  .take(kLookWidgetRows - kUpcomingWidgetRows))
            _upcomingRow(u, hideIncome, light, look: true),
        ],
      ),
  };
}

/// The Payments to check widget's block: how many rows wait for a check
/// ([needsImportCheck]) and the newest [kCheckWidgetRows] of them, each a
/// Recent row plus its id, whether its category is a guess, its note's id
/// (Kotlin cancels the note on Keep) and, on guessed rows, the Keep payload.
Map<String, dynamic> _checks(
  FinanceProvider finance,
  bool hideIncome,
  bool light, {
  bool look = false,
}) {
  final rows = [
    for (final t in finance.transactions)
      if (needsImportCheck(t)) t,
  ];
  return {
    'count': rows.length,
    'rows': [
      for (final t in rows.take(kCheckWidgetRows))
        {
          ..._recentRow(finance, t, hideIncome, light, look: look),
          'id': t.id,
          'guessed': t.categoryGuessed,
          'noteId': NotificationIds.importCheck(t.id),
          if (t.categoryGuessed) 'keep': importCheckPayload(t.id, t.categoryId),
        },
    ],
  };
}

/// The sum of the imports waiting for review, spam suspects left out. With
/// Hide income on, waiting income is left out too: the widget sits on the
/// home screen.
double _reviewAmount(FinanceProvider finance, bool hideIncome) {
  var sum = 0.0;
  for (final t in finance.pendingTransactions) {
    if (t.suspectedSpam) continue;
    if (hideIncome && t.type == TxType.income) continue;
    sum += t.amount;
  }
  return sum;
}

/// The Accounts widget's rows: every open account in the Accounts screen's
/// order (cash, banks, credit cards, debit cards, savings, wallets). Each widget
/// shows the ones picked for it. A credit card's spend is its statement
/// cycle's and its left is the available limit; a debit card drawing from a
/// bank has no left of its own (its money is the bank's); any other account
/// shows this month's spend and its balance. A credit card's row carries its
/// cycle's last day (`cycleEnd`, an epoch day) and the others go by the
/// snapshot's `monthKey`: Kotlin shows ₹0 spent once either has passed.
List<Map<String, dynamic>> _accounts(
  FinanceProvider finance,
  DateTime now, {
  bool look = false,
}) {
  const order = [
    AccountType.cash,
    AccountType.bank,
    AccountType.creditCard,
    AccountType.debitCard,
    AccountType.savings,
    AccountType.wallet,
  ];
  final open = finance.openAccounts;
  return [
    for (final type in order)
      for (final a in open)
        if (a.type == type) _accountRow(finance, a, now, look: look),
  ];
}

Map<String, dynamic> _accountRow(
  FinanceProvider finance,
  Account a,
  DateTime now, {
  bool look = false,
}) {
  final linked = finance.linkedAccountOf(a) != null;
  final double spent;
  final double? left;
  if (a.isCard) {
    spent = finance.cardCycleSpend(a);
    left = finance.accountAvailable(a);
  } else {
    spent = finance.accountSpentThisMonth(a);
    left = linked ? null : finance.accountBalance(a);
  }
  return {
    'id': a.id,
    'name': a.displayName,
    'kind': switch (a.type) {
      AccountType.bank => 'bank',
      AccountType.creditCard => 'card',
      AccountType.debitCard => 'debit',
      AccountType.savings => 'savings',
      AccountType.wallet => 'wallet',
      AccountType.cash => 'cash',
    },
    'spentLabel': fmtMoneyWhole(spent),
    'leftLabel': left == null ? '' : fmtMoneyWhole(left),
    if (a.isCard) 'cycleEnd': epochDay(cardCycleOf(a, now).end),
    if (look) ..._accountBlock(finance, a, linked),
  };
}

/// [a] as a block of the New Accounts widget: `fill`, `figure`, and the
/// money its size goes by. A debit card that draws from a bank has no
/// balance of its own: Kotlin shows what was spent on it instead.
Map<String, dynamic> _accountBlock(
  FinanceProvider finance,
  Account a,
  bool linked,
) {
  if (linked) return {'fill': AccountFill.plain.name, 'weight': 0.0};
  final b = accountBlock(finance, a);
  return {
    'fill': b.fill.name,
    'figure': b.figure,
    'weight': b.weight,
    if (!a.isCard && finance.accountBalance(a) < 0) 'low': true,
  };
}

/// One Card cycle widget card: this cycle's spend, the limit, the rewards
/// estimate, and the statement and due days as epoch days, which Kotlin
/// turns into "Statement in 6 days" and "Due 22 Nov" on the day it draws.
/// No statement day without one set: the cycle is then the calendar month,
/// and `cycleEnd` (every card) is that cycle's last day.
/// `dueDay` follows the Accounts card row, only while the card owes
/// something: the bill's due day, with `billDay` the first day the app
/// calls that bill billed when it is not yet (not generated, or the cycle
/// before was marked paid). Kotlin shows nothing before `billDay`, "Due"
/// from it and "Overdue" for the [kCardOverdueDays] after the due day, by
/// its own clock between syncs.
/// Labels are empty and figures null where the card has none.
Map<String, dynamic> _cardRow(
  FinanceProvider finance,
  Account a,
  DateTime now,
) {
  final spent = finance.cardCycleSpend(a);
  final limit = finance.accountCreditLimit(a);
  final bill = cardBillStatus(a, now);
  final due = (finance.cardDue(a) ?? 0) > 0.005 ? bill : null;
  // A paid cycle's next bill counts from its statement, and never before
  // the paid cycle's due day has passed (cardBillStatus moves on then).
  DateTime? billDay;
  if (due != null && due.phase != CardBillPhase.billed) {
    final c = due.cycleDue;
    final afterPaid = DateTime(c.year, c.month, c.day + 1);
    final stmt = due.statementDate;
    billDay = due.phase == CardBillPhase.notBilled
        ? stmt
        : (stmt == null || stmt.isBefore(afterPaid) ? afterPaid : stmt);
  }
  final rewards = finance.cardRewardsFor(a);
  final cycle = cardCycleOf(a, now);
  return {
    'id': a.id,
    'name': a.displayName,
    'spent': spent,
    'spentLabel': fmtMoneyWhole(spent),
    'limit': limit,
    'limitLabel': limit == null ? '' : fmtMoneyWhole(limit),
    if (a.statementDay != null) 'statementDay': epochDay(cycle.end),
    // Every card, calendar month included: a widget drawn after this day
    // shows ₹0 for the new cycle, as This week does for a new week.
    'cycleEnd': epochDay(cycle.end),
    'dueDay': due == null ? null : epochDay(due.due),
    if (billDay != null) 'billDay': epochDay(billDay),
    'rewardsLabel': rewards == null
        ? null
        : a.rewards?.unit == RewardUnit.points
        ? '≈ ${fmtPoints(rewards.earned)}'
        : '≈ ${fmtMoneyWhole(rewards.earned)}',
  };
}

/// The Cashbacks widget's rows: every open credit card with rewards set up
/// that earned something this cycle, the most rupees first. A card at 0
/// (cashback or points) is left out, since a row of nothing tells nothing
/// and pushes the cards that earned down the list. A points card with
/// no value per point has no rupee figure: those follow, most points first.
/// Ties go by name.
List<Map<String, dynamic>> _cashbacks(FinanceProvider finance, DateTime now) {
  final cards = [
    for (final a in finance.openAccounts)
      // Earned is rounded down, so nothing earned is exactly 0.
      if (finance.cardRewardsFor(a) case final r? when r.earned > 0)
        (
          account: a,
          earned: r.earned,
          rupees: a.rewards?.unit == RewardUnit.points ? r.rupees : r.earned,
        ),
  ];
  cards.sort((x, y) {
    final xr = x.rupees, yr = y.rupees;
    if (xr != null && yr != null) {
      if (xr != yr) return yr.compareTo(xr);
    } else if (xr != null || yr != null) {
      return xr != null ? -1 : 1;
    } else if (x.earned != y.earned) {
      return y.earned.compareTo(x.earned);
    }
    return x.account.displayName.compareTo(y.account.displayName);
  });
  return [
    for (final c in cards) _cashbackRow(c.account, c.earned, c.rupees, now),
  ];
}

/// One Cashbacks row: the card's [earned] as the widget prints it (₹ for a
/// cashback card, points for a points card), its worth in [rupees] (null
/// for points with no value) and the cycle's last day. Kotlin leaves the
/// row out once that day has passed: the new cycle has earned nothing yet
/// as far as this snapshot knows.
Map<String, dynamic> _cashbackRow(
  Account a,
  double earned,
  double? rupees,
  DateTime now,
) {
  final label = a.rewards?.unit == RewardUnit.points
      ? fmtPoints
      : fmtMoneyWhole;
  return {
    'name': a.displayName,
    'figure': label(earned),
    'rupees': rupees,
    'cycleEnd': epochDay(cardCycleOf(a, now).end),
  };
}

/// The Trip budget widget's block. `hasBudgets` says whether Overview's
/// Budgets section lists anything (a monthly budget, or a dated one not
/// [TripStage.gone]) and `sectionVisible` whether that section shows, so
/// the tap lands there or on Cockpit's Budgets tab.
Map<String, dynamic> _tripBlock(
  FinanceProvider finance,
  SettingsProvider settings,
  DateTime now,
  DateTime month,
) => {
  'hasBudgets': finance.budgets.any(
    (b) => b.range == null || b.stageOn(now) != TripStage.gone,
  ),
  'sectionVisible': !settings
      .dashboardLayout(DashboardPage.overview)
      .hidden
      .contains(DashboardSection.budgets),
  'trips': [
    for (final b in _widgetTrips(finance, now))
      _tripRow(finance, b, now, month),
  ],
};

/// Dated budgets with a limit that run on [now], in Budgets order, then the
/// upcoming ones by start date (ties in Budgets order).
List<SpendBudget> _widgetTrips(FinanceProvider finance, DateTime now) {
  final all = finance.budgets;
  bool dated(SpendBudget b) => b.limit > 0 && b.range != null;
  final running = [
    for (final b in all)
      if (dated(b) && b.stageOn(now) == TripStage.running) b,
  ];
  final upcoming = [
    for (final b in all)
      if (dated(b) && b.stageOn(now) == TripStage.upcoming) b,
  ];
  // List.sort is not stable: the index breaks ties.
  upcoming.sort((a, b) {
    final byStart = a.range!.start.compareTo(b.range!.start);
    return byStart != 0 ? byStart : all.indexOf(a).compareTo(all.indexOf(b));
  });
  return [...running, ...upcoming];
}

/// One trip: its days as epoch days, spend so far and per day, and the
/// Trip card's allowance for the days after [now] when it has one.
Map<String, dynamic> _tripRow(
  FinanceProvider finance,
  SpendBudget b,
  DateTime now,
  DateTime month,
) {
  final range = b.range!;
  final spent = finance.budgetSpentFor(b, month);
  final allowance = tripFutureAllowance(
    range: range,
    limit: b.limit,
    spent: spent,
    today: now,
  );
  return {
    'name': b.name,
    'startDay': epochDay(range.start),
    'endDay': epochDay(range.end),
    'limit': b.limit,
    'spent': spent,
    'byDay': finance.budgetSpendByDay(b),
    'allowance': ?allowance,
  };
}

/// The Subscriptions widget's block: the monthly totals (spending, then
/// savings) and the first [kSubscriptionWidgetRows] active items, soonest
/// due first. Kotlin drops rows past the grace days on the day it draws.
Map<String, dynamic> _subscriptionsBlock(
  SubscriptionSummary s, {
  bool look = false,
}) => {
  'monthly': s.monthlyTotal,
  'savingsMonthly': s.savingsMonthlyTotal,
  'rows': [
    for (final i in s.active.take(kSubscriptionWidgetRows))
      {
        'label': i.hit.label,
        'dueDay': epochDay(i.hit.nextDue),
        'rise': ?i.priceRise?.amount,
        'savings': i.isSavings,
        if (look) 'amountLabel': fmtMoneyTidy(i.hit.expectedAmount),
      },
  ],
};

/// The Who owes you widget's block: everything still owed back, how many
/// people owe it, and the first [kOwedWidgetRows] of them, largest first
/// ([FinanceProvider.peopleBalances]' order), and what the user owes
/// others (`youOwe`, since v2.9.0). Every figure is net per person.
Map<String, dynamic> _owedBlock(FinanceProvider finance) {
  final owing = [
    for (final b in finance.peopleBalances)
      if (b.owed > 0) b,
  ];
  return {
    'total': finance.totalOwed,
    'youOwe': finance.totalYouOwe,
    'count': owing.length,
    'people': [
      for (final b in owing.take(kOwedWidgetRows))
        {'name': b.name, 'owed': b.owed},
    ],
  };
}

/// The Spending heatmap widget's block: All spending, then every choice the
/// heatmap's pill offers in its order (`categories`, `tags`), each as its
/// stored value (`id`, '' for All spending) and label. A choice with
/// spending in [month] also carries its total line and `days`, each
/// `[day, amount, tile text]` (the in-app amount without its ₹, "1.2K");
/// Kotlin draws one without as "Nothing spent".
/// `bills` are the days of [month] with a bill due from today on.
Map<String, dynamic> _heatmapBlock(
  FinanceProvider finance,
  DateTime month,
  List<DueBill> bills,
) {
  // What this month's rows carry, in one pass: only those choices are
  // summed, by the heatmap's own rule.
  final cats = <String>{};
  final tags = <String>{};
  for (final t in finance.confirmedInMonth(month)) {
    if (t.type != TxType.expense) continue;
    cats.add(t.categoryId);
    tags.addAll(t.tags.map(tagKey));
  }
  Map<String, dynamic> choice(String label, HeatmapFilter? f, bool any) {
    final byDay = any
        ? finance.expenseByDayInMonth(month, only: f)
        : const <int, double>{};
    final days = [
      for (final d in byDay.keys)
        if (byDay[d]! > 0) d,
    ]..sort();
    return {
      'id': f?.stored ?? '',
      'label': label,
      if (days.isNotEmpty) ...{
        'total': heatmapTotalLine(byDay),
        'days': [
          // The tile's amount without its ₹: the total line carries it,
          // and the squares are small.
          for (final d in days)
            [
              d,
              (byDay[d]! * 100).round() / 100,
              fmtMoneyCompact(byDay[d]!).replaceFirst('₹', ''),
            ],
        ],
      },
    };
  }

  return {
    'all': choice('All spending', null, true),
    'categories': [
      for (final c in allCategories)
        if (heatmapOffers(c))
          choice(c.label, HeatmapFilter.category(c.id), cats.contains(c.id)),
    ],
    'tags': [
      for (final u in heatmapOfferedTags(finance))
        choice(
          '# ${u.tag}',
          HeatmapFilter.tag(u.tag),
          tags.contains(tagKey(u.tag)),
        ),
    ],
    'bills': {for (final b in bills) b.due.day}.toList()..sort(),
  };
}

/// The Big bills widgets' block. [month]'s key dates the 12-month strip,
/// so a widget drawn in a later month shifts it without the app.
Map<String, dynamic> _bigBills(BigBillsPlan plan, DateTime month) => {
  'monthKey': month.year * 12 + month.month,
  'monthlyLabel': fmtMoneyTidy(plan.monthly),
  'yearlyLabel': fmtMoneyTidy(plan.yearly),
  'months': [for (final m in plan.months) m.due],
  'next': [
    for (final b in plan.bills.take(2))
      {
        'label': b.label,
        'amountLabel': fmtMoneyTidy(b.amount),
        'dueDay': epochDay(b.nextDue),
        'dueLabel': DateFormat('d MMM').format(b.nextDue),
      },
  ],
};

/// The This week widgets' block: the current week's spend day by day, and
/// the usual week cut to each weekday, so the widget compares against the
/// day it draws. Its `weekStart` tells a widget drawn after Sunday that
/// the figures are last week's. [toReview] and [reviewAmountLabel] are the
/// snapshot's review count and amount, which do not depend on the week.
/// `toSortLabel` is the part of the week's spend still in To sort, empty
/// when none is.
Map<String, dynamic> _week(
  FinanceProvider finance,
  DateTime now,
  int toReview,
  String reviewAmountLabel,
) {
  final start = weekStartOf(now);
  final d = buildWeekDigest(finance, start, now: now);
  final toSort = _toSortInWeek(finance, start, now);
  return {
    'weekStart': epochDay(start),
    'spent': d.spent,
    'spentLabel': fmtMoneyTidy(d.spent),
    'byDay': d.byDay,
    'usualByDay': usualWeekByDay(finance, start),
    'toReview': toReview,
    'reviewAmountLabel': reviewAmountLabel,
    'toSortLabel': toSort < 0.5 ? '' : fmtMoneyWhole(toSort),
  };
}

/// To sort spend in the week from [start] up to [now]'s day, on the terms
/// [buildWeekDigest] counts the week's spend.
double _toSortInWeek(FinanceProvider finance, DateTime start, DateTime now) {
  final daysShown = now.weekday;
  var sum = 0.0;
  for (final t in finance.countedTransactions) {
    if (t.type != TxType.expense || t.categoryId != kToSortExpenseId) continue;
    final d = t.effectiveDate;
    if (d.weekday > daysShown || weekStartOf(d) != start) continue;
    final net = finance.netSpendOf(t);
    if (net > 0) sum += net;
  }
  return sum;
}

/// Rows the Recent widget shows: the newest confirmed transactions.
const int kRecentWidgetRows = 4;

/// Rows the Payments to check widget carries. It shows up to 3; the rest
/// refill slots whose Keep was tapped on the home screen, before the app
/// has run again.
const int kCheckWidgetRows = 6;

/// Rows the Subscriptions widget carries. It shows up to 3; the rest stand
/// in for rows that pass their grace days before the app runs again.
const int kSubscriptionWidgetRows = 6;

/// People the Who owes you widget carries; it shows as many as its height
/// holds, with "+N more" for the rest.
const int kOwedWidgetRows = 4;

/// How a widget colours an amount (the snapshot's `kind`): 'in' green,
/// 'out' red, and 'neutral' plain for money that is neither income nor
/// spend: a transfer, a row left out of the totals, or a linked refund.
String _kindOf(TxType type, {required bool neutral}) => neutral
    ? 'neutral'
    : type == TxType.income
    ? 'in'
    : 'out';

/// [amount] with the sign of [type], as the ledger prints it; income is
/// masked when Hide income is on.
String _signedLabel(double amount, TxType type, bool hideIncome) {
  final sign = type == TxType.income ? '+' : '−';
  if (type == TxType.income && hideIncome) return '$sign$kMaskedAmount';
  return '$sign${fmtMoneyTidy(amount)}';
}

/// A category glyph colour as ARGB, by the app's contrast rule for the
/// widget theme's surface ([light]); dark returns the colour as it is.
int _glyph(Color c, bool light) => categoryGlyphColorOn(
  c,
  surface: light ? FigmaPaletteLight.surface : FigmaPalette.surface,
  dark: !light,
).toARGB32();

/// One Upcoming widget row. `kind` colours the amount: a card bill is
/// 'neutral' like a transfer, since paying it moves money between your own
/// accounts. `color` is the category glyph colour; a card bill carries none
/// and the widget colours its card by urgency. `urgentDays` is a threshold,
/// not a flag: the widget marks the row urgent when the days until due, on
/// the day it draws, are at or below it (a card bill within its urgent
/// window, a reminder from its due day, a detected payment only overdue).
Map<String, dynamic> _upcomingRow(
  UpcomingItem u,
  bool hideIncome,
  bool light, {
  bool look = false,
}) {
  final transfer =
      u.kind == UpcomingKind.cardBill ||
      (u.categoryId != null && isTransferCategory(u.categoryId!));
  final kind = _kindOf(u.type, neutral: transfer);
  final amount = u.amount;
  return {
    'label': u.label,
    'dueDay': epochDay(u.due),
    'dueLabel': DateFormat('d MMM').format(u.due),
    // Bills keep a plain amount (nothing has left yet); income due carries
    // its "+" and is masked when Hide income is on.
    'amountLabel': amount == null
        ? null
        : kind == 'in'
        ? _signedLabel(amount, u.type, hideIncome)
        : fmtMoneyTidy(amount),
    'kind': kind,
    'icon': u.kind == UpcomingKind.cardBill
        ? 'card'
        : categoryById(u.categoryId ?? '', fallbackType: u.type).iconKey,
    if (u.kind != UpcomingKind.cardBill)
      'color': _glyph(
        categoryById(u.categoryId ?? '', fallbackType: u.type).color,
        light,
      ),
    'urgentDays': switch (u.kind) {
      UpcomingKind.cardBill => kCardUrgentWindowDays,
      UpcomingKind.reminder => 0,
      UpcomingKind.recurring => -1,
    },
    if (look && u.kind != UpcomingKind.cardBill)
      ...lookMark(categoryById(u.categoryId ?? '', fallbackType: u.type)),
  };
}

/// One Recent widget row: the category, the merchant when there is one,
/// and the day and time, which Kotlin turns into "Today" or "Yesterday" on
/// the day it draws. `color` is the category glyph colour for the icon.
Map<String, dynamic> _recentRow(
  FinanceProvider finance,
  Tx t,
  bool hideIncome,
  bool light, {
  bool look = false,
}) {
  // A linked refund is neither income nor spend: it cancels its purchase.
  final neutral =
      isTransferCategory(t.categoryId) ||
      !finance.countsInTotals(t) ||
      finance.isLinkedRefund(t);
  final kind = _kindOf(t.type, neutral: neutral);
  final midnight = t.date.hour == 0 && t.date.minute == 0;
  return {
    'label': t.category.label,
    'merchant': merchantLabelOrNull(t, alias: finance.merchantAlias),
    'day': epochDay(t.date),
    'timeLabel': midnight ? null : fmtTime(t.date),
    'dateLabel': DateFormat('d MMM').format(t.date),
    'amountLabel': _signedLabel(t.amount, t.type, hideIncome),
    'kind': kind,
    'unseen': t.unseen,
    'icon': t.category.iconKey,
    'color': _glyph(t.category.color, light),
    if (look) ...lookMark(t.category),
  };
}

/// Categories the Spending split widget names; the rest are one "Other".
/// Three plus Other: four rows fit the widget's two-cell height.
const int kSplitWidgetRows = 3;

/// [month]'s spend by category for the Spending split widget: the largest
/// [kSplitWidgetRows], then the rest as Other, each with its colour (ARGB)
/// for the donut. Empty rows and a zero total when nothing is spent.
Map<String, dynamic> _split(FinanceProvider finance, DateTime month) {
  final all = [
    for (final e in finance.expenseByCategory(month))
      if (e.value > 0) e,
  ];
  final total = all.fold(0.0, (s, e) => s + e.value);
  final rest = all.skip(kSplitWidgetRows).fold(0.0, (s, e) => s + e.value);
  return {
    'total': total,
    'totalLabel': fmtMoneyCompact(total),
    'rows': [
      for (final e in all.take(kSplitWidgetRows))
        {
          'label': e.key.label,
          'amount': e.value,
          'amountLabel': fmtMoneyTidy(e.value),
          'color': e.key.color.toARGB32(),
        },
      if (rest > 0)
        {
          'label': 'Other',
          'amount': rest,
          'amountLabel': fmtMoneyTidy(rest),
          'color': 0xFF888780,
        },
    ],
  };
}
