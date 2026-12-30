import 'dart:async';
import 'dart:convert';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollDirection;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:provider/provider.dart';

import '../look/history_page.dart';
import '../look/look_colors.dart';
import '../look/look_nav_bar.dart';
import '../look/look_parts.dart';
import '../look/look_sheets.dart' show LookNotice, payWords;
import '../look/map_month.dart';
import '../look/month_layout.dart' show MonthPart;
import '../look/month_page.dart';
import '../look/planets_month.dart' show balanceShown;
import '../look/planets_page.dart';
import '../look/recap_page.dart';
import '../look/week_page.dart';
import '../models/account.dart' show AccountType;
import '../models/dashboard_layout.dart';
import '../models/transaction.dart';
import '../planets/planets_view.dart' show PlanetsQuality;
import '../providers/finance_provider.dart';
import '../providers/settings_provider.dart';
import '../services/background_import.dart';
import '../services/budget_monitor.dart';
import '../services/budget_widget_service.dart';
import '../services/drive_backup_service.dart';
import '../services/home_widgets_service.dart';
import '../services/import_checks.dart';
import '../services/import_health.dart';
import '../services/launch_actions.dart';
import '../services/low_balance_monitor.dart';
import '../services/monthly_recap.dart';
import '../services/notification_service.dart';
import '../services/price_rise_monitor.dart';
import '../services/sms_import_service.dart';
import '../services/sms_source.dart';
import '../services/spend_history.dart' show HistorySubject;
import '../services/unusual_spend_monitor.dart';
import '../services/upcoming_monitor.dart';
import '../services/weekly_digest.dart';
import '../services/update_downloader.dart';
import '../services/update_service.dart';
import '../utils/dates.dart' show addCalendarDays;
import '../utils/format.dart';
import '../utils/haptics.dart';
import '../widgets/editor_sheet.dart';
import '../widgets/emi_plan_editor.dart' show showEmiChargesToast;
import '../widgets/glossy.dart';
import '../widgets/lock_gate.dart';
import '../widgets/motion.dart';
import '../widgets/pdf_export_flow.dart' show exportPeriodPdf;
import '../widgets/review_sheet.dart';
import '../widgets/undo_snackbar.dart';
import '../widgets/update_sheet.dart' show showWhatsNew, versionLabel;
import 'accounts_screen.dart';
import 'add_transaction_sheet.dart';
import 'app_nav.dart';
import 'cockpit_tabs.dart'
    show budgetRequest, openLookBigBills, openLookBudget, openLookBudgets;
import 'dashboard_screen.dart';
import 'home_app_bar.dart';
import 'people_screen.dart';
import 'search_screen.dart';
import 'settings_screen.dart' show openBackupAndData;
import 'transactions_screen.dart';

/// An import's figures for its toast: "8 added, 2 to review" when some rows
/// counted at once and some wait, otherwise the one part ("8 added", "2 to
/// review"). [imported] is every new row, [counted] the ones that counted
/// at once.
@visibleForTesting
String importCountsText(int imported, int counted) {
  final added = counted.clamp(0, imported);
  final toReview = imported - added;
  if (added > 0 && toReview > 0) return '$added added, $toReview to review';
  if (added > 0) return '$added added';
  return '$toReview to review';
}

/// The clock Home's resume throttle and ledger-check wait read. Tests set
/// their own, so those run on the test's fake time alone.
@visibleForTesting
DateTime Function() homeClock = DateTime.now;

/// Import from SMS: how far back to scan. Null when closed; otherwise the
/// days to look back, or the picked dates, or neither for "since last
/// scan". [lastScan] names when that was.
Future<({Duration? lookback, DateTimeRange? range})?> askImportRange(
  BuildContext context, {
  DateTime? lastScan,
}) {
  Duration? lookback;
  DateTimeRange? range;
  final newLook = isNewLook(context);
  Future<({Duration? lookback, DateTimeRange? range})?> show(
    WidgetBuilder builder,
  ) => newLook
      ? Navigator.of(context).push(MaterialPageRoute(builder: builder))
      : showEditorSheet(context, builder: builder);
  return show(
    (ctx) => StatefulBuilder(
      builder: (ctx, setState) {
        final theme = Theme.of(ctx);
        final now = DateTime.now();
        Widget chip(String key, String label, bool on, VoidCallback onTap) =>
            newLook
            ? LookChip(
                label,
                key: ValueKey('import-$key'),
                on: on,
                onTap: onTap,
              )
            : ChoiceChip(
                key: ValueKey('import-$key'),
                label: Text(label),
                selected: on,
                onSelected: (_) => onTap(),
              );
        final choices = Wrap(
          spacing: newLook ? 6 : 8,
          runSpacing: newLook ? 6 : 8,
          children: [
            chip(
              'since',
              lastScan == null
                  ? 'Since last scan'
                  : 'Since last scan (${fmtDateMaybeTime(lastScan)})',
              lookback == null && range == null,
              () => setState(() {
                lookback = null;
                range = null;
              }),
            ),
            for (final (days, label) in const [
              (7, '7 days'),
              (30, '30 days'),
              (90, '90 days'),
              (365, '1 year'),
            ])
              chip(
                '$days',
                label,
                lookback?.inDays == days,
                () => setState(() {
                  lookback = Duration(days: days);
                  range = null;
                }),
              ),
            // The picker opens at once; the chip then names its dates.
            chip(
              'custom',
              range != null
                  ? fmtDayRange(range!, now)
                  : newLook
                  ? 'Pick dates'
                  : 'Custom…',
              range != null,
              () async {
                final picked = await showDateRangePicker(
                  context: ctx,
                  firstDate: DateTime(2000),
                  lastDate: now,
                  initialDateRange:
                      range ??
                      DateTimeRange(start: addCalendarDays(now, -30), end: now),
                );
                if (picked == null || !ctx.mounted) return;
                setState(() {
                  lookback = null;
                  range = picked;
                });
              },
            ),
          ],
        );
        void go() => Navigator.pop(ctx, (lookback: lookback, range: range));
        if (newLook) {
          return LookPage(
            title: 'Read older SMS',
            dock: [LookButton('Read SMS', main: true, onTap: go)],
            body: ListView(
              children: [
                LookSection(title: 'How far back', children: [choices]),
                LookSection(
                  children: [
                    Text(
                      'Bank and UPI alerts are read on this phone only. '
                      'Nothing is uploaded. Clear ones are added by '
                      'themselves; you are asked about the rest.',
                      style: TextStyle(
                        fontSize: 15,
                        color: LookColors.of(ctx).mute,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          );
        }
        return EditorSheetBody(
          title: 'Import from SMS',
          footerLabel: 'Scan messages',
          onSave: go,
          children: [
            const Text(
              'Bank and UPI alert messages are scanned on-device only. '
              'Nothing is uploaded.',
            ),
            const SizedBox(height: 16),
            Text('How far back', style: theme.textTheme.titleSmall),
            const SizedBox(height: 8),
            choices,
          ],
        );
      },
    ),
  );
}

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> with WidgetsBindingObserver {
  int _index = 0;
  bool _importing = false;

  /// An "Import from <code>" scan asked for while another import ran: it
  /// runs when that one ends, from the earliest day asked.
  DateTime? _queuedSince;

  /// The import range question is open: a scan asked for now queues, or
  /// two would run at once.
  bool _pickingRange = false;

  void _runQueuedImport() {
    final queued = _queuedSince;
    _queuedSince = null;
    if (queued != null && mounted) unawaited(_importFromSms(since: queued));
  }

  // The Add button folds to its icon while a list scrolls down, so it
  // covers less of the rows; scrolling up or switching tab brings it back.
  bool _fabExtended = true;
  final _smsImport = SmsImportService();
  final _budgetMonitor = BudgetMonitor();
  final _upcomingMonitor = UpcomingMonitor();
  final _unusualMonitor = UnusualSpendMonitor();
  final _priceRiseMonitor = PriceRiseMonitor();
  final _lowBalanceMonitor = LowBalanceMonitor();
  final _budgetWidgets = BudgetWidgetService();
  final _homeWidgets = HomeWidgetsService();

  FinanceProvider? _finance;
  SettingsProvider? _settings;

  // Re-entrancy guard + throttle for auto-import: it now runs on every
  // resume as well as cold start, and resumes can arrive in bursts.
  bool _autoImporting = false;
  DateTime? _lastAutoImportAt;

  // Dashboard taps land on the Transactions tab with this filter applied;
  // the token tells the screen a new request arrived.
  TxFilterRequest? _request;
  int _filterToken = 0;

  // Stable tab instances: HomeScreen setStates (import spinner, tab index,
  // badge counts) would otherwise hand the stack three new widgets and
  // rebuild all three subtrees. Identical instances short-circuit at the
  // element level. Transactions is re-created only when a deep-link bumps
  // the token — that's what its didUpdateWidget listens for.
  late final Widget _dashboardTab = DashboardScreen(
    onViewTransactions: _viewTransactions,
    onViewCategory: _viewCategory,
    onViewGroup: _viewGroup,
    onViewBudget: _viewBudget,
    onViewMerchant: _viewMerchant,
    onViewTag: _viewTag,
    onOpenTransactions: _openTransactions,
  );
  late final Widget _accountsTab = AccountsScreen(onViewAccount: _viewAccount);
  TransactionsScreen? _transactionsTab;

  Widget get _transactionsTabWidget {
    if (_transactionsTab?.filterToken != _filterToken) {
      _transactionsTab = TransactionsScreen(
        request: _request,
        filterToken: _filterToken,
        backStep: _paymentsBack,
      );
    }
    return _transactionsTab!;
  }

  /// What Back does first on the new look's Payments: ends a selection.
  final ValueNotifier<VoidCallback?> _paymentsBack = ValueNotifier(null);

  /// The days of the map's month, played from the ⋮ menu in the top bar.
  final MonthPlayer _player = MonthPlayer();
  bool _playerOpen = false;

  void _onPlayer() {
    if (mounted && _playerOpen != _player.isOpen) {
      setState(() => _playerOpen = _player.isOpen);
    }
  }

  void _playMonth() => _player.open(
    _mapMonth,
    MonthPlayer.lastDay(_mapMonth, context.read<FinanceProvider>().figuresNow),
    still: MediaQuery.disableAnimationsOf(context),
  );

  // ---- The new look ----
  //
  // The first tab is the month as a map there, with pages of its own over it.
  // The Dashboard is not built, so Home answers the links into it.

  AppLook _look = AppLook.classic;
  late DateTime _mapMonth;
  MapMonth? _mapTab;

  bool get _onMap => _look != AppLook.classic && _index == kHomeTabDashboard;

  /// The month's other face: the planets in the map's place, never both.
  /// [SettingsProvider.planetsOpen] as Home last saw it; not stored, so the
  /// app always starts on the map.
  bool _planets = false;
  MonthPlanets? _planetsTab;
  final _planetsHand = PlanetsPageController();

  /// Whether the star bursts, decided when the planets open.
  bool _burst = false;

  bool get _onPlanets => _planets && _onMap;

  /// The planets under their own clear top bar.
  Widget _planetsTabWidget(Widget bar) {
    final top = MediaQuery.paddingOf(context).top + kToolbarHeight;
    if (_planetsTab?.month != _mapMonth || _planetsTab?.top != top) {
      _planetsTab = MonthPlanets(
        month: _mapMonth,
        player: _player,
        controller: _planetsHand,
        top: top,
        onViewCategory: _openCategory,
        playBurst: _burst,
        onBurst: _burstPlayed,
        onFailed: _planetsFailed,
      );
    }
    return Stack(
      fit: StackFit.expand,
      children: [
        _planetsTab!,
        Positioned(
          left: 0,
          right: 0,
          top: 0,
          height: top,
          child: IconTheme.merge(
            data: const IconThemeData(shadows: kPlanetsShade),
            child: bar,
          ),
        ),
      ],
    );
  }

  /// The 3D and Map button, and Back on the planets.
  void _showPlanets(bool open) {
    // The two buttons share a place: a double tap would go there and back.
    holdTaps(Navigator.of(context));
    context.read<SettingsProvider>().setPlanetsOpen(open);
  }

  /// The planets came or went, by the button, by Back, by picking a look in
  /// Settings or because they cannot be drawn.
  void _onFace() {
    if (!mounted) return;
    final settings = context.read<SettingsProvider>();
    final open = settings.planetsOpen;
    if (open == _planets) return;
    _player.close();
    _burst = open && _burstDue(settings);
    setState(() {
      _planets = open;
      _planetsTab = null;
    });
  }

  static String _burstMonth(DateTime month) =>
      '${month.year}-${month.month.toString().padLeft(2, '0')}';

  /// Below zero, the star bursts when the planets open on this month, once a
  /// month.
  bool _burstDue(SettingsProvider settings) {
    final now = _thisMonth();
    return settings.planetsBurst &&
        _mapMonth == now &&
        settings.planetsBurstMonth != _burstMonth(now) &&
        balanceShown(context.read<FinanceProvider>()) < 0 &&
        PlanetsKeeper.instance.quality != PlanetsQuality.still &&
        !MediaQuery.disableAnimationsOf(context);
  }

  void _burstPlayed() => unawaited(
    context.read<SettingsProvider>().setPlanetsBurstMonth(
      _burstMonth(_thisMonth()),
    ),
  );

  void _planetsFailed() {
    if (!mounted) return;
    final messenger = _visibleMessenger(ScaffoldMessenger.of(context));
    context.read<SettingsProvider>().setPlanetsOpen(false);
    showAppToastOn(messenger, kPlanetsFailed);
  }

  /// One instance per month, for the reason the other tabs are stable.
  Widget get _mapTabWidget {
    if (_mapTab?.month != _mapMonth) {
      _mapTab = MapMonth(
        month: _mapMonth,
        player: _player,
        onOpenDetails: ({section}) => _openMonth(),
        onViewCategory: _openCategory,
      );
    }
    return _mapTab!;
  }

  /// Where the Month page was left, for coming back to it from another tab.
  final _monthSpot = MonthSpot();

  /// The Month page of the map's month as it was left, or on [view].
  void _openMonth([LookMonthView? view]) =>
      openLookMonth(context, _mapMonth, view: view, spot: _monthSpot);

  void _openCategory(String categoryId, DateTime month) => openLookHistory(
    context,
    HistorySubject.category(
      categoryId,
      categoryById(categoryId, fallbackType: TxType.expense).label,
    ),
    month,
  );

  /// Last month's recap, or with no payments in it how this month goes.
  void _openRecap() {
    final now = recapClock();
    final last = DateTime(now.year, now.month - 1);
    if (context.read<FinanceProvider>().monthsWithData.contains(last)) {
      return openLookRecap(context, last);
    }
    _openThisMonth(context, view: LookMonthView.trends);
  }

  /// The Month page on this month, the map behind it too, so Back lands on
  /// it, whichever month it stood on.
  void _openThisMonth(
    BuildContext context, {
    LookMonthView view = LookMonthView.month,
    MonthPart? part,
    String? heatmap,
  }) {
    final now = _thisMonth();
    if (now != _mapMonth) _setMapMonth(now);
    openLookMonth(context, now, view: view, part: part, heatmap: heatmap);
  }

  void _attachLinks() => AppNav.instance.attachDashboard(
    this,
    showRecap: _openRecap,
    showSection: (section, {heatmapFilter}) =>
        openLookMonth(context, _mapMonth, heatmap: heatmapFilter),
    showCategoryHistory: _openCategory,
    showWeeklyDigest: (week) => openLookWeek(context, week),
    showBigBills: () => openLookBigBills(context),
    // It ends with the page it opened.
    endHeatmapVisit: () {},
    showMonth: (month) {
      if (mounted && month != _mapMonth) _setMapMonth(month);
    },
  );

  /// The month's own entries, on either face, in the ⋮ menu.
  List<PageMenuAction> _mapMenu() {
    final finance = context.read<FinanceProvider>();
    final recap = recapMonths(finance.monthsWithData, recapClock()).firstOrNull;
    return [
      if (_onPlanets && _planetsHand.canReplay)
        PageMenuAction(
          icon: Icons.replay,
          label: 'Play the burst again',
          onTap: _planetsHand.replay,
        ),
      PageMenuAction(
        icon: Icons.trending_up,
        label: 'Trends',
        onTap: () => _openMonth(LookMonthView.trends),
      ),
      PageMenuAction(
        icon: Icons.date_range,
        label: 'Year',
        onTap: () => _openMonth(LookMonthView.year),
      ),
      PageMenuAction(
        icon: Icons.calendar_view_week,
        label: 'This week',
        onTap: () => openLookWeek(context, weekClock()),
      ),
      if (recap != null)
        PageMenuAction(
          icon: Icons.history,
          label: '${monthFormat.format(recap)} recap',
          onTap: () => openLookRecap(context, recap),
        ),
      PageMenuAction(
        icon: Icons.picture_as_pdf_outlined,
        label: 'Month report (PDF)',
        onTap: () => exportPeriodPdf(context, finance, month: _mapMonth),
      ),
      PageMenuAction(
        icon: Icons.dashboard_customize_outlined,
        label: 'What shows here',
        onTap: () => goCockpitDashboard(context, DashboardPage.breakdown),
      ),
    ];
  }

  DateTime _thisMonth() {
    final now = context.read<FinanceProvider>().figuresNow;
    return DateTime(now.year, now.month);
  }

  /// The Look setting changed: the new look starts on this month's map,
  /// whatever a link had opened before.
  void _onLook() {
    if (!mounted) return;
    final look = context.read<SettingsProvider>().look;
    if (look == _look) return;
    if (look != AppLook.classic && _look != AppLook.classic) {
      // The same pages in other colours: nothing moves.
      setState(() => _look = look);
      return;
    }
    _player.close();
    // The Dashboard registers itself as it comes, and drops only its own.
    look != AppLook.classic
        ? _attachLinks()
        : AppNav.instance.detachDashboard(this);
    setState(() {
      _look = look;
      _mapMonth = _thisMonth();
    });
  }

  void _setMapMonth(DateTime month) {
    _player.close();
    setState(() => _mapMonth = month);
  }

  void _showMapMonth(DateTime month) {
    Haptics.tick();
    _setMapMonth(month);
  }

  /// A home-screen widget's tap: the Dashboard, on [section], with the
  /// heatmap showing [heatmapFilter] for the visit when given.
  void _showSection(DashboardSection section, {String? heatmapFilter}) {
    setState(() => _showTab(kHomeTabDashboard));
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => AppNav.instance.showDashboardSection(
        section,
        heatmapFilter: heatmapFilter,
      ),
    );
  }

  void _openTransactions(TxFilterRequest req) => setState(() {
    _request = req;
    _filterToken++;
    _showTab(1);
  });

  void _viewTransactions(TxType type, DateTime month) =>
      _openTransactions(TxFilterRequest(type: type, month: month));

  // Tapping an account card jumps to Transactions filtered to that account.
  void _viewAccount(String accountId) =>
      _openTransactions(TxFilterRequest(accountId: accountId));

  // Dashboard spending rows: that category's (or group's) expenses in the
  // month the dashboard was showing.
  void _viewCategory(String categoryId, DateTime month) => _openTransactions(
    TxFilterRequest(type: TxType.expense, categoryId: categoryId, month: month),
  );

  // A null group is the dashboard's "Other" bucket → the ungrouped filter.
  // No type filter: group sums include grouped transfer outflows, so an
  // expense-only view wouldn't add up to the tapped figure.
  void _viewGroup(String? groupId, DateTime month) => _openTransactions(
    TxFilterRequest(groupId: groupId ?? kUngroupedFilterKey, month: month),
  );

  // Budget rows: the rows counting toward that budget in that month (budget
  // math is expense-only already — no type filter needed).
  // A dated budget lists its whole range, by the day each row counts in.
  // [categoryId] narrows it to one slice of a tag budget's pie.
  void _viewBudget(String budgetId, DateTime month, {String? categoryId}) {
    final b = context
        .read<FinanceProvider>()
        .budgets
        .where((b) => b.id == budgetId)
        .firstOrNull;
    _openTransactions(
      b == null
          ? TxFilterRequest(
              budgetId: budgetId,
              categoryId: categoryId,
              month: month,
            )
          : budgetRequest(b, month, categoryId: categoryId),
    );
  }

  // Top-merchant rows: merchants have no structured field, so the deep-link
  // pre-fills the free-text search with the normalized identity.
  void _viewMerchant(String query, DateTime month) => _openTransactions(
    TxFilterRequest(type: TxType.expense, month: month, query: query),
  );

  // By tags rows: that tag's rows in the month. No type filter: the tag
  // sums count money-out transfers too, like By group.
  void _viewTag(String tag, DateTime month) =>
      _openTransactions(TxFilterRequest(month: month, tag: tag));

  /// The review sheet over Transactions: the review notification, the This
  /// week widget's count, AppNav.openReview and an import that left rows
  /// to review. Open routes stay, as with every launch action.
  void _openReview() {
    if (!mounted) return;
    setState(() => _showTab(kHomeTabTransactions));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) showReviewSheet(context);
    });
  }

  @override
  void initState() {
    super.initState();
    // Tooltip links and pushed routes jump back here through AppNav.
    AppNav.instance.attachHome(
      this,
      setTab: (i) {
        if (mounted) setState(() => _showTab(i));
      },
      openTransactions: (req) {
        if (mounted) _openTransactions(req);
      },
      importSms: _smsImport.isSupported
          ? () {
              if (mounted && !_importing) _importFromSms();
            }
          : null,
      importSmsSince: _smsImport.isSupported
          ? (since) {
              if (!mounted) return;
              if (_importing || _pickingRange) {
                final q = _queuedSince;
                _queuedSince = q == null || since.isBefore(q) ? since : q;
                return;
              }
              _importFromSms(since: since);
            }
          : null,
      openReview: _openReview,
    );
    WidgetsBinding.instance.addObserver(this);
    // Shortcut, tile and notification actions wait for Home and the lock.
    LaunchActions.instance.pending.addListener(_scheduleLaunchAction);
    appLocked.addListener(_scheduleLaunchAction);
    _scheduleLaunchAction();
    // Background runs that find the app alive import here, in the engine
    // that owns the ledger (background_import.dart).
    BackgroundImportScheduler.runImportHandler = _runBackgroundImport;
    // Keep on a payment-to-check note, tapped while this engine is alive.
    _keepPort = ImportChecks.listenForKeeps(_syncImportChecks);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduleRecap();
      _scheduleWeeklyDigest();
      _autoImport();
      _ensureNotificationPermission();
      // Add it for me reminders record what came due while it was shut.
      _postDueReminders();
      // Due reminders must run even on a quiet open — the budget listener
      // below only fires on data CHANGES, and a bill comes due without any.
      _checkUpcoming();
      // Unconditional: the listener-driven syncs only fire on CHANGES, so a
      // quiet open (nothing imported, nothing edited) never wrote the
      // widget snapshot — the widget config screen then claimed "No budgets
      // yet" against a ledger full of them.
      _syncBudgetWidgets();
      _applyBackgroundImport();
      _syncImportChecks();
      // A downloaded update never outlives the launch after it.
      unawaited(UpdateDownloader().cleanup());
      _reportUpdateResult();
      _checkForUpdate();
      // Scheduled Drive backup — fire-and-forget, never blocks startup;
      // failures are recorded and surfaced in Settings.
      if (mounted) {
        unawaited(
          context.read<DriveBackupService>().checkAndRunScheduled(
            context.read<FinanceProvider>(),
            settings: context.read<SettingsProvider>().toBackupMap(),
          ),
        );
      }
    });
    // A single hook for budget checks: any transaction change (import, manual
    // add, confirm) notifies the provider, and we re-evaluate the cap, once
    // per burst of changes (_onLedgerChange).
    // _checkBudget also refreshes the home-screen budget widgets; the extra
    // settings listener covers cap/alert edits, which don't notify finance.
    _finance = context.read<FinanceProvider>();
    _finance!.addListener(_onLedgerChange);
    _settings = context.read<SettingsProvider>();
    _settings!.addListener(_syncBudgetWidgets);
    _settings!.addListener(_applyBackgroundImport);
    // The Weekly digest switch books or cancels the note at once.
    _settings!.addListener(_scheduleWeeklyDigest);
    _unusualWasOn = _settings!.unusualAlerts;
    _settings!.addListener(_onUnusualSwitch);
    _look = _settings!.look;
    _mapMonth = _thisMonth();
    if (_look != AppLook.classic) _attachLinks();
    _settings!.addListener(_onLook);
    _settings!.addListener(_onFace);
    _player.addListener(_onPlayer);
  }

  /// "On launch" must include WARM launches: Android keeps the process in
  /// recents, so tapping the icon usually resumes the existing activity —
  /// initState's auto-import never re-ran and the feature looked flaky,
  /// firing only after the OS had actually killed the process. Resuming now
  /// runs the same auto-import (which also drains the ephemeral RCS
  /// notification buffer); a short throttle absorbs the resumed event that
  /// fires right after a cold start and rapid app switches.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Leaving the screen: a ledger check still waiting runs now, so an
    // alert or a widget sync is not lost when the app is swiped away.
    if (state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      _runPendingLedgerCheck();
      _player.close();
      return;
    }
    if (state != AppLifecycleState.resumed) return;
    final now = homeClock();
    // A resume follows every return from a permission dialog, file picker,
    // share sheet or the unlock prompt. Within a few seconds of the last
    // resume that did this work in full nothing below can have moved on (a
    // due bill, a newer release), so that work is skipped. A new day always
    // counts as moved on. Only a resume stamps the time: the open-time work
    // in initState is not the same list (it has no unusual spending or
    // price-rise check), so the first resume after a cold start runs it all,
    // as before. Two tasks run on every resume regardless: see below.
    final lastWork = _lastResumeWork;
    final fresh =
        lastWork == null ||
        now.difference(lastWork) >= _resumeThrottle ||
        !DateUtils.isSameDay(now, lastWork);
    if (fresh) {
      _lastResumeWork = now;
      // A process kept alive across midnight on the 1st must rebook, and
      // one kept alive past Monday 09:00 likewise for the digest.
      _scheduleRecap();
      _scheduleWeeklyDigest();
    }
    // Every resume: an action that arrived during the switch back (a
    // widget or notification tap) waits for resumed.
    _scheduleLaunchAction();
    if (fresh) {
      _checkForUpdate();
      // A new day moves Today and the pace marker even with no data change.
      _syncBudgetWidgets();
      // A process kept alive past a due day records it on the way back.
      _postDueReminders();
      _checkUnusual();
      _checkPriceRise();
      _checkLowBalance();
    }
    // Every resume: Keep taps made on payment-to-check notes while away
    // land in the ledger here.
    _syncImportChecks();
    final last = _lastAutoImportAt;
    if (last != null && now.difference(last) < _resumeThrottle) {
      return;
    }
    _autoImport();
  }

  /// How close together two resumes must be for the second to skip the
  /// open-time work ([didChangeAppLifecycleState]), and two auto-imports
  /// for the second to be skipped.
  static const _resumeThrottle = Duration(seconds: 5);

  /// When a resume last ran the open-time work in full.
  DateTime? _lastResumeWork;

  static bool get _updatesSupported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  bool _checkingForUpdate = false;

  /// When a launch check last failed (offline, rate limited). In memory
  /// only: a failure is retried after an hour, not on every resume.
  static DateTime? _updateCheckFailedAt;

  /// The daily launch check for a newer release (Settings can switch it
  /// off). Only reads GitHub; what it finds waits in [availableUpdate] for
  /// the Overview banner, and no further check runs while it is there.
  /// Failures stay silent, since nobody asked.
  Future<void> _checkForUpdate() async {
    if (!mounted || !_updatesSupported || _checkingForUpdate) return;
    if (availableUpdate.value != null) return;
    final settings = context.read<SettingsProvider>();
    final now = DateTime.now();
    final failed = _updateCheckFailedAt;
    if (failed != null && now.difference(failed) < const Duration(hours: 1)) {
      return;
    }
    if (!shouldCheckForUpdate(
      enabled: settings.updateOnLaunch,
      lastCheck: settings.updateLastCheck,
      now: now,
    )) {
      return;
    }
    _checkingForUpdate = true;
    try {
      final result = await UpdateService().check();
      switch (result) {
        case UpdateAvailable(:final updates):
          availableUpdate.value = updates;
          await settings.markUpdateChecked(now);
        case UpToDate():
          await settings.markUpdateChecked(now);
        case CheckFailed():
          _updateCheckFailedAt = now;
      }
    } finally {
      _checkingForUpdate = false;
    }
  }

  /// First launch after an in-app update: say it worked, with the version's
  /// notes one tap away.
  Future<void> _reportUpdateResult() async {
    if (!mounted || !_updatesSupported) return;
    final settings = context.read<SettingsProvider>();
    final tag = settings.updateInstallingTag;
    if (tag == null) return;
    final messenger = ScaffoldMessenger.of(context);
    final String version;
    try {
      version = (await PackageInfo.fromPlatform()).version;
    } catch (_) {
      return;
    }
    await settings.setUpdateInstallingTag(null);
    if (UpdateService.compareVersions(version, tag) != 0) return;
    showAppToastOn(
      messenger,
      'Updated to ${versionLabel(tag)}',
      tone: AppToastTone.success,
      icon: Icons.system_update_alt,
      actionLabel: "What's new",
      onAction: () {
        if (mounted) showWhatsNew(context, tag);
      },
      duration: const Duration(seconds: 10),
    );
  }

  /// Budget alerts are on by default, so the Settings toggle (the other
  /// place permission is requested) may never be touched — ask on launch
  /// when a cap is active, or when unusual spending alerts, the weekly
  /// digest note or subscription price rises (all on by default, no budget
  /// needed) are, or a bank has a low balance alert. No-op once granted or
  /// permanently denied.
  Future<void> _ensureNotificationPermission() async {
    if (!mounted) return;
    final settings = context.read<SettingsProvider>();
    final budgetAlerts = settings.budgetAlerts && settings.monthlyBudget > 0;
    if (!budgetAlerts &&
        !settings.unusualAlerts &&
        !settings.weeklyDigest &&
        !settings.priceRiseAlerts &&
        !context.read<FinanceProvider>().openAccounts.any(
          (a) => a.type == AccountType.bank && a.lowBalanceAt != null,
        )) {
      return;
    }
    await NotificationService.instance.requestPermission();
    // A pending alert may have been waiting on the permission.
    _checkBudget();
  }

  /// Runs the pending launch action after this frame, so a notifier firing
  /// mid-build or mid-setState never opens a sheet from inside it. The
  /// frame is requested too: a notifier set from a platform message or
  /// notification tap schedules none, and the callback would sit waiting.
  void _scheduleLaunchAction() {
    WidgetsBinding.instance.addPostFrameCallback((_) => _runLaunchAction());
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  /// The new look's own page for what a widget or a note is about, over the
  /// tab in front; false when [action] has none. Open pages close first, as
  /// for the Cockpit actions.
  bool _openLookPage(LaunchAction action) {
    if (!isNewLook(context)) return false;
    void Function(BuildContext) month({
      LookMonthView view = LookMonthView.month,
      MonthPart? part,
      String? heatmap,
    }) =>
        (context) =>
            _openThisMonth(context, view: view, part: part, heatmap: heatmap);
    void nothing(BuildContext context) {}

    final actions = LaunchActions.instance;
    final void Function(BuildContext context)? open = switch (action) {
      LaunchAction.openBudget => openLookBudget,
      LaunchAction.openBudgets => openLookBudgets,
      LaunchAction.openUpcoming || LaunchAction.openAhead => goBills,
      LaunchAction.openBigBills => openLookBigBills,
      LaunchAction.openRecap => (_) => _openRecap(),
      LaunchAction.openPace => month(view: LookMonthView.trends),
      LaunchAction.openBreakdown => month(part: MonthPart.byCategory),
      // The Spending heatmap widget: its choice for this visit only.
      LaunchAction.openHeatmap => month(
        part: MonthPart.dayByDay,
        heatmap: actions.takeHeatmapFilter() ?? '',
      ),
      LaunchAction.openCategoryHistory => switch (actions.takeHistory()) {
        null => nothing,
        final h => (_) => _openCategory(h.categoryId, h.month),
      },
      // The Monday note: the week it was about, however late the tap.
      LaunchAction.openWeeklyDigest => switch (actions.takeWeek()) {
        null => nothing,
        final week => (context) => openLookWeek(context, week),
      },
      LaunchAction.openThisWeek => (context) => openLookWeek(
        context,
        weekClock(),
      ),
      _ => null,
    };
    if (open == null) return false;
    if (open == nothing) return true;
    closePagesAboveGuard(context);
    open(context);
    return true;
  }

  /// Takes the pending action only when Home is mounted and the app is
  /// unlocked; otherwise it waits for the next change. Whatever is open
  /// stays and the action lands on top. The two Cockpit actions close pages
  /// first, but only down to a route that guards its own pop
  /// ([closePagesAboveGuard]): Navigator.popUntil skips the add sheet's
  /// unsaved-changes guard.
  void _runLaunchAction() {
    if (!mounted || appLocked.value) return;
    // Coming back to the front passes through inactive with frames running,
    // before LockGate re-locks on resumed: wait for resumed (retried from
    // didChangeAppLifecycleState). Null before the first lifecycle event.
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    if (lifecycle != null && lifecycle != AppLifecycleState.resumed) return;
    final action = LaunchActions.instance.pending.value;
    if (action == null) return;
    LaunchActions.instance.pending.value = null;
    // Any other widget, note or shortcut ends a Spending heatmap visit.
    if (action != LaunchAction.openHeatmap) AppNav.instance.endHeatmapVisit();
    if (_openLookPage(action)) return;
    final newLook = isNewLook(context);
    // The new look's pages stand over the tabs: a tab changed behind one
    // would look like a tap that did nothing. Adding opens on top.
    if (newLook &&
        action != LaunchAction.addExpense &&
        action != LaunchAction.addIncome &&
        !_onTop(action)) {
      closePagesAboveGuard(context);
    }
    switch (action) {
      case LaunchAction.addExpense:
        showAddTransactionSheet(context);
      case LaunchAction.addIncome:
        showAddTransactionSheet(context, income: true);
      // All transactions, clearing a filter an earlier Today tap left.
      case LaunchAction.openTransactions:
        _openTransactions(const TxFilterRequest());
      case LaunchAction.importSms:
        if (_smsImport.isSupported && !_importing) _importFromSms();
      case LaunchAction.openRecap:
        setState(() => _showTab(0));
        WidgetsBinding.instance.addPostFrameCallback(
          (_) => AppNav.instance.showRecap(),
        );
      case LaunchAction.openReview:
        _openReview();
      case LaunchAction.openBudget:
        _showSection(DashboardSection.monthlyBudget);
      case LaunchAction.openBudgets:
        _showSection(DashboardSection.budgets);
      // This month so far, or last month's recap in its place during the
      // recap week: where the recap notification lands too.
      case LaunchAction.openPace:
        setState(() => _showTab(kHomeTabDashboard));
        WidgetsBinding.instance.addPostFrameCallback(
          (_) => AppNav.instance.showRecap(),
        );
      case LaunchAction.openUpcoming:
        _showSection(DashboardSection.upcoming);
      case LaunchAction.openBreakdown:
        _showSection(DashboardSection.donut);
      case LaunchAction.openCategoryHistory:
        final h = LaunchActions.instance.takeHistory();
        if (h == null) break;
        setState(() => _showTab(kHomeTabDashboard));
        WidgetsBinding.instance.addPostFrameCallback(
          (_) => AppNav.instance.showCategoryHistory(h.categoryId, h.month),
        );
      // The Monday note: the digest of the week it was about, however late
      // the tap.
      case LaunchAction.openWeeklyDigest:
        final week = LaunchActions.instance.takeWeek();
        if (week == null) break;
        setState(() => _showTab(kHomeTabDashboard));
        WidgetsBinding.instance.addPostFrameCallback(
          (_) => AppNav.instance.showWeeklyDigest(week),
        );
      case LaunchAction.openBigBills:
        setState(() => _showTab(kHomeTabDashboard));
        WidgetsBinding.instance.addPostFrameCallback(
          (_) => AppNav.instance.showBigBills(),
        );
      case LaunchAction.openAccounts:
        setState(() => _showTab(kHomeTabAccounts));
        if (newLook) AppNav.instance.showAllAccounts();
      // Pushed routes close first, so a repeat tap does not stack another
      // pair of Cockpit pages. A guarded route stays, with Cockpit over it.
      case LaunchAction.openSubscriptions:
        closePagesAboveGuard(context);
        goCockpitSubscriptions(context);
      // A payment-to-check note: its row's edit sheet, or the list when the
      // row has gone since.
      case LaunchAction.openTransaction:
        final id = LaunchActions.instance.takeTxId();
        final tx = context
            .read<FinanceProvider>()
            .transactions
            .where((t) => t.id == id)
            .firstOrNull;
        if (tx == null) {
          _openTransactions(const TxFilterRequest());
          break;
        }
        setState(() => _showTab(kHomeTabTransactions));
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) showAddTransactionSheet(context, existing: tx);
        });
      // The Payments to check widget's +N more line: the rows waiting now,
      // fixed so opening one keeps it listed; the plain list when none wait.
      case LaunchAction.openChecks:
        final ids = ImportChecks.checkIds(context.read<FinanceProvider>());
        _openTransactions(
          ids.isEmpty ? const TxFilterRequest() : TxFilterRequest(ids: ids),
        );
      // The This week widget: the digest of the week the tap lands in.
      case LaunchAction.openThisWeek:
        setState(() => _showTab(kHomeTabDashboard));
        WidgetsBinding.instance.addPostFrameCallback(
          // weekClock, as the This week row and the sheet read it.
          (_) => AppNav.instance.showWeeklyDigest(weekStartOf(weekClock())),
        );
      case LaunchAction.openToday:
        final now = DateTime.now();
        final today = DateTime(now.year, now.month, now.day);
        _openTransactions(
          TxFilterRequest(
            range: DateTimeRange(start: today, end: today),
          ),
        );
      case LaunchAction.openAhead:
        _showSection(DashboardSection.projection);
      // The Spending heatmap widget: its choice for this visit only.
      case LaunchAction.openHeatmap:
        _showSection(
          DashboardSection.heatmap,
          heatmapFilter: LaunchActions.instance.takeHeatmapFilter() ?? '',
        );
      // The Card cycle widget: the card on Accounts; a low balance alert:
      // the bank. Not openAccounts, which pops routes and would skip the
      // add sheet's unsaved-changes guard.
      case LaunchAction.openCard:
        final id = LaunchActions.instance.takeCardId();
        setState(() => _showTab(kHomeTabAccounts));
        if (id == null) break;
        WidgetsBinding.instance.addPostFrameCallback(
          (_) => AppNav.instance.showAccountCard(id),
        );
      case LaunchAction.openSearch:
        // Already open: a second one would need a second Back.
        if (newLook ? _onTop(action) : SearchScreen.isOpen) break;
        _openSearch();
      // The Cash in hand widget: Count cash over Accounts, once at a time.
      // With no Cash account left the dialog returns at once, leaving
      // Accounts.
      case LaunchAction.openCountCash:
        setState(() => _showTab(kHomeTabAccounts));
        if (newLook) AppNav.instance.showAllAccounts();
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) showCountCashDialog(context);
        });
      // The Trip budget widget with nothing on Overview's Budgets: closes
      // pushed routes first, as openSubscriptions does.
      case LaunchAction.openBudgetsTab:
        closePagesAboveGuard(context);
        goCockpitBudgets(context);
      // The Who owes you widget: already open, a second one would need a
      // second Back.
      case LaunchAction.openPeople:
        if (newLook ? _onTop(action) : PeopleScreen.isOpen) break;
        goPeople(context);
    }
  }

  void _openSearch() => Navigator.push(
    context,
    MaterialPageRoute<void>(
      settings: const RouteSettings(arguments: kSearchPage),
      builder: (_) => const SearchScreen(),
    ),
  );

  /// Whether the page [action] opens is the one in front already. Open under
  /// another, it is out of sight.
  bool _onTop(LaunchAction action) {
    final page = switch (action) {
      LaunchAction.openSearch => kSearchPage,
      LaunchAction.openPeople => kPeoplePage,
      _ => null,
    };
    return page != null &&
        topRouteOf(Navigator.of(context))?.settings.arguments == page;
  }

  /// The booking last sent to the plugin, so the per-change calls below
  /// only reach the platform when the answer moves.
  String? _bookedRecap;

  /// Books the note on the 1st that a month's recap is ready (see
  /// [recapBooking]). Runs on open, on resume and on every data change, so
  /// the first confirmed row of a month books it without a restart.
  Future<void> _scheduleRecap() async {
    if (!mounted) return;
    final now = DateTime.now();
    final months = context.read<FinanceProvider>().monthsWithData;
    var booking = recapBooking(now, months);
    final key = booking == null ? 'none' : '${booking.when}|${booking.month}';
    if (key == _bookedRecap) return;
    _bookedRecap = key;
    try {
      // This morning's note with its time past: Android may still deliver
      // it late, so it stays while booked. Once shown, the next one books;
      // until then every call asks again.
      if (booking != null && !booking.when.isAfter(now)) {
        if (await NotificationService.isBooked(
          NotificationService.recapNotificationId,
        )) {
          _bookedRecap = null;
          return;
        }
        booking = recapBooking(now, months, keepLate: false);
      }
      if (booking != null) {
        await NotificationService.instance.scheduleRecap(
          booking.when,
          monthFormat.format(booking.month),
        );
      } else {
        await NotificationService.instance.cancelRecap();
      }
    } catch (e) {
      // Retry on the next call rather than trusting a booking that failed.
      _bookedRecap = null;
      debugPrint('Recap scheduling failed: $e');
    }
  }

  /// The digest booking last sent to the plugin, switch included, as
  /// [_bookedRecap].
  String? _bookedWeekly;

  /// Books the Monday note that last week's digest is ready (see
  /// [weeklyDigestBooking]), or cancels it while Cockpit's Weekly digest
  /// switch is off. Runs where [_scheduleRecap] runs, and on settings
  /// changes so the switch applies without a restart.
  Future<void> _scheduleWeeklyDigest() async {
    if (!mounted) return;
    final on = context.read<SettingsProvider>().weeklyDigest;
    final now = DateTime.now();
    final hasData =
        context.read<FinanceProvider>().firstTransactionDate != null;
    var booking = on ? weeklyDigestBooking(now, hasData: hasData) : null;
    final key = booking == null
        ? 'none|$on'
        : '${booking.when}|${booking.week}|$on';
    if (key == _bookedWeekly) return;
    _bookedWeekly = key;
    try {
      // As in [_scheduleRecap]: this morning's note stays while booked.
      if (booking != null && !booking.when.isAfter(now)) {
        if (await NotificationService.isBooked(
          NotificationService.weeklyDigestNotificationId,
        )) {
          _bookedWeekly = null;
          return;
        }
        booking = weeklyDigestBooking(now, hasData: hasData, keepLate: false);
      }
      if (booking != null) {
        await NotificationService.instance.scheduleWeeklyDigest(
          booking.when,
          booking.week,
          weekRangeLabel(booking.week),
        );
      } else {
        await NotificationService.instance.cancelWeeklyDigest();
      }
    } catch (e) {
      _bookedWeekly = null;
      debugPrint('Weekly digest scheduling failed: $e');
    }
  }

  @override
  void dispose() {
    LaunchActions.instance.pending.removeListener(_scheduleLaunchAction);
    appLocked.removeListener(_scheduleLaunchAction);
    AppNav.instance
      ..detachHome(this)
      ..detachDashboard(this);
    final keepPort = _keepPort;
    if (keepPort != null) ImportChecks.stopListening(keepPort);
    WidgetsBinding.instance.removeObserver(this);
    // A run still waiting would find the screen gone and do nothing.
    _ledgerCheck?.cancel();
    _finance?.removeListener(_onLedgerChange);
    _settings?.removeListener(_syncBudgetWidgets);
    _settings?.removeListener(_applyBackgroundImport);
    _settings?.removeListener(_scheduleWeeklyDigest);
    _settings?.removeListener(_onUnusualSwitch);
    _settings?.removeListener(_onLook);
    _settings?.removeListener(_onFace);
    _player.dispose();
    _paymentsBack.dispose();
    if (BackgroundImportScheduler.runImportHandler == _runBackgroundImport) {
      BackgroundImportScheduler.runImportHandler = null;
    }
    super.dispose();
  }

  /// The ledger listener's run, waiting to start ([_onLedgerChange]).
  Timer? _ledgerCheck;

  /// When the first change of the burst now waiting was made.
  DateTime? _ledgerBurstStart;

  /// One action can change the ledger several times: the add sheet saves
  /// the row, files its account and confirms it, each change awaiting its
  /// own storage write, and quick confirms in the review sheet follow one
  /// another. Each change used to run every check below. Now the run waits
  /// for a quarter second with no change, but never more than three
  /// quarters after the first change, so a long run of taps still gets its
  /// alerts promptly. The run reads the ledger as it is when it starts, so
  /// the last change is always in it, and a change after it books the
  /// next run.
  ///
  /// A timer, because the changes of one save are apart by storage writes
  /// (about 150 ms each for a 20,000-row ledger, measured on a desktop): a
  /// microtask runs between them, and a frame callback runs after each
  /// one's frame, and not at all while the app is in the background, where
  /// a Keep tap still changes the ledger. Nothing awaits the timer, so
  /// tests are not held up by it. Leaving the screen runs a waiting check
  /// at once ([_runPendingLedgerCheck]); dispose cancels it.
  void _onLedgerChange() {
    const quiet = Duration(milliseconds: 250);
    const cap = Duration(milliseconds: 750);
    _ledgerCheck?.cancel();
    final start = _ledgerBurstStart ??= homeClock();
    final left = cap - homeClock().difference(start);
    _ledgerCheck = Timer(
      left < quiet ? (left.isNegative ? Duration.zero : left) : quiet,
      _runPendingLedgerCheck,
    );
  }

  /// Runs the ledger check [_onLedgerChange] booked, now, if one waits.
  void _runPendingLedgerCheck() {
    final pending = _ledgerCheck;
    if (pending == null) return;
    pending.cancel();
    _ledgerCheck = null;
    _ledgerBurstStart = null;
    _checkBudget();
  }

  void _checkBudget() {
    if (!mounted) return;
    // Fire-and-forget from a ChangeNotifier listener: an escaping platform
    // error would otherwise vanish (or crash) on every data change.
    _budgetMonitor
        .check(
          context.read<FinanceProvider>(),
          context.read<SettingsProvider>(),
        )
        .catchError((Object e) => debugPrint('Budget check failed: $e'));
    _checkUnusual();
    _checkPriceRise();
    _checkLowBalance();
    // Imports can change what's due (a card payment clears the bill, a new
    // debit completes a recurring pattern) — re-evaluate alongside budgets.
    _checkUpcoming();
    _syncBudgetWidgets();
    // Reviewing rows clears the "to review" note; the app never posts it.
    ReviewNotifier.sync(
      context.read<FinanceProvider>().pendingCount,
      allowPost: false,
    );
    // A row confirmed, edited or opened here drops its note.
    ImportChecks.sync(
      context.read<FinanceProvider>(),
      enabled: context.read<SettingsProvider>().importChecks,
    ).catchError((Object e) => debugPrint('Payments to check sync: $e'));
    // A month's first confirmed row books its recap note, and the first
    // row ever the digest note.
    _scheduleRecap();
    _scheduleWeeklyDigest();
  }

  /// The port Keep taps reach this engine through ([_syncImportChecks]).
  ReceivePort? _keepPort;

  /// Keep taps made from payment-to-check notes land in the ledger, then
  /// notes whose row is settled go. Runs on open, on resume and on each
  /// Keep tapped while this engine is alive.
  void _syncImportChecks() {
    if (!mounted) return;
    final finance = context.read<FinanceProvider>();
    final enabled = context.read<SettingsProvider>().importChecks;
    ImportChecks.applyKept(finance)
        .then((_) => ImportChecks.sync(finance, enabled: enabled))
        .catchError((Object e) => debugPrint('Payments to check: $e'));
  }

  /// The mode last handed to the native scheduler, so settings changes
  /// that leave Auto-import alone don't reach the platform.
  AutoImportFrequency? _appliedImportMode;

  /// Books the background check and switches the SMS receiver to match
  /// the Auto-import setting. Also on every open, which heals a booking the
  /// system dropped.
  void _applyBackgroundImport() {
    if (!mounted) return;
    final mode = context.read<SettingsProvider>().autoImport;
    if (mode == _appliedImportMode) return;
    _appliedImportMode = mode;
    unawaited(BackgroundImportScheduler.apply(mode));
  }

  /// A background run handed to this engine: the same import as a resume,
  /// then the toast when the app is in front, or the review note when not.
  /// Null while another import is running, so the worker retries later.
  Future<BackgroundImportResult?> _runBackgroundImport(
    BackgroundTrigger trigger,
  ) async {
    if (!mounted || _autoImporting) return null;
    _autoImporting = true;
    final messenger = ScaffoldMessenger.of(context);
    final front =
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    final finance = context.read<FinanceProvider>();
    // The run may hold two imports (the notification buffer, then SMS), so
    // the rows left waiting are read off the review count around it.
    final pendingBefore = finance.pendingCount;
    try {
      final result = await runBackgroundImport(
        finance,
        context.read<SettingsProvider>(),
        trigger,
        import: _smsImport,
        notify: !front,
        postReminders: false,
        checkAlerts: false,
      );
      // Reminder entries in this engine get their toast and Remove.
      unawaited(_postDueReminders());
      // This engine's own monitors: a quiet periodic run changes no data,
      // so the ledger listener would not run them, and a bill can come
      // due while the app sits in the background.
      _checkBudget();
      final imported = result.imported;
      if (mounted && front && imported > 0) {
        final waiting = (finance.pendingCount - pendingBefore).clamp(
          0,
          imported,
        );
        _importToast(
          messenger,
          finance,
          'Auto-import: ${importCountsText(imported, imported - waiting)}.',
          tone: AppToastTone.success,
        );
      }
      // Out of sight no toast can offer Undo: the moves stay made.
      if (!front) finance.takeAtmMoves();
      return result;
    } finally {
      _autoImporting = false;
    }
  }

  /// An import's toast. When the import moved ATM withdrawals to Cash
  /// ([FinanceProvider.takeAtmMoves]) it says how many and offers Undo,
  /// which moves them back. It shows over a sheet left open on top
  /// ([_visibleMessenger]).
  void _importToast(
    ScaffoldMessengerState home,
    FinanceProvider finance,
    String message, {
    required AppToastTone tone,
  }) {
    final messenger = _visibleMessenger(home);
    final moves = finance.takeAtmMoves();
    if (moves.isEmpty) {
      showAppToastOn(messenger, message, tone: tone, icon: Icons.sms_outlined);
      return;
    }
    final n = moves.length;
    final period = message.endsWith('.');
    final base = period ? message.substring(0, message.length - 1) : message;
    final text =
        '$base · $n ATM withdrawal${n == 1 ? '' : 's'} moved to Cash'
        '${period ? '.' : ''}';
    showUndoSnackBarOn(
      messenger,
      text,
      () => finance.undoCashMoves(moves),
      icon: Icons.currency_rupee,
      tone: tone,
    );
  }

  /// Where an import's result toast shows: [home], Home's messenger, unless
  /// a sheet or dialog is open on top. Home's toast draws under it, so the
  /// user would not see it; the route's own messenger ([ToastHost], the
  /// review sheet's) draws on top instead. A page on top shares Home's
  /// messenger and shows the toast already, but for the new look's own
  /// pages: its Review has a messenger as the sheet does.
  ScaffoldMessengerState _visibleMessenger(ScaffoldMessengerState home) {
    if (!mounted) return home;
    // popUntil stopping at once reads the top route without popping.
    Route<dynamic>? top;
    Navigator.of(context).popUntil((r) {
      top = r;
      return true;
    });
    final route = top;
    if (route is! ModalRoute ||
        (route is! PopupRoute && _look == AppLook.classic)) {
      return home;
    }
    ScaffoldMessengerState? found;
    void visit(Element e) {
      if (found != null) return;
      if (e is StatefulElement && e.state is ScaffoldMessengerState) {
        found = e.state as ScaffoldMessengerState;
        return;
      }
      e.visitChildren(visit);
    }

    route.subtreeContext?.visitChildElements(visit);
    return found ?? home;
  }

  /// Records the expenses Add it for me reminders owe up to today, and the
  /// charges of card EMI bills billed by today, with a toast whose Remove
  /// deletes them (the occurrences stay done, so they are not added
  /// again). Background imports do the same silently.
  Future<void> _postDueReminders() async {
    if (!mounted) return;
    final finance = context.read<FinanceProvider>();
    // A ledger that failed to load must not be written to.
    if (finance.loadWarnings.isNotEmpty) return;
    await postDueEntries(
      ScaffoldMessenger.of(context),
      finance,
      DateTime.now(),
    );
  }

  /// The Unusual spending switch as last seen, so [_onUnusualSwitch] acts
  /// only when it turns on.
  bool _unusualWasOn = false;

  /// Turning Unusual spending on checks at once: a month already past the
  /// line would otherwise wait for the next ledger change or resume.
  void _onUnusualSwitch() {
    if (!mounted) return;
    final on = context.read<SettingsProvider>().unusualAlerts;
    final turnedOn = on && !_unusualWasOn;
    _unusualWasOn = on;
    if (turnedOn) _checkUnusual();
  }

  /// The unusual spending alert. Also on resume: a process kept alive into
  /// a new month has nothing else to wake it until the ledger changes.
  void _checkUnusual() {
    if (!mounted) return;
    _unusualMonitor
        .check(
          context.read<FinanceProvider>(),
          context.read<SettingsProvider>(),
        )
        .catchError((Object e) => debugPrint('Unusual check failed: $e'));
  }

  /// The subscription price-rise alert. Also on resume, like
  /// [_checkUnusual]: a rise can land while the app sits in the background.
  void _checkPriceRise() {
    if (!mounted) return;
    _priceRiseMonitor
        .check(
          context.read<FinanceProvider>(),
          context.read<SettingsProvider>(),
        )
        .catchError((Object e) => debugPrint('Price rise check failed: $e'));
  }

  /// The low balance alert. Also on resume: an amount set, or permission
  /// granted, just before leaving has nothing else to wake it.
  void _checkLowBalance() {
    if (!mounted) return;
    _lowBalanceMonitor
        .check(
          context.read<FinanceProvider>(),
          context.read<SettingsProvider>(),
        )
        .catchError((Object e) => debugPrint('Low balance check failed: $e'));
  }

  void _checkUpcoming() {
    if (!mounted) return;
    _upcomingMonitor
        .check(
          context.read<FinanceProvider>(),
          context.read<SettingsProvider>(),
        )
        .catchError((Object e) => debugPrint('Upcoming check failed: $e'));
  }

  /// Pushes fresh figures to the Android home-screen widgets. Cheap and
  /// self-deduplicating (the services skip unchanged snapshots), so it
  /// simply rides every budget check, settings change and resume.
  void _syncBudgetWidgets() {
    if (!mounted) return;
    final finance = context.read<FinanceProvider>();
    final settings = context.read<SettingsProvider>();
    _budgetWidgets
        .sync(finance, settings)
        .then((_) => _homeWidgets.sync(finance, settings))
        .catchError((Object e) => debugPrint('Widget sync failed: $e'));
  }

  /// Scheduled import: runs on launch when the configured cadence is due.
  Future<void> _autoImport() async {
    if (!mounted || _autoImporting) return;
    _autoImporting = true;
    // The resume throttle compares this on the same clock.
    _lastAutoImportAt = homeClock();
    final settings = context.read<SettingsProvider>();
    final finance = context.read<FinanceProvider>();
    final messenger = ScaffoldMessenger.of(context);

    try {
      // Always drain the RCS notification buffer on every launch — the
      // buffer is ephemeral and cannot wait for the (optional) SMS
      // auto-import cadence. drainNotifications() is a no-op when access
      // hasn't been granted.
      final notifImported = await _smsImport.drainNotifications(finance);
      // The drain's own figure, read before the SMS run starts.
      final notifCounted = _smsImport.lastDrainCounted;

      final result = await _smsImport.maybeAutoRun(
        finance,
        settings.autoImport,
      );
      if (!mounted) return;

      // Combine notification-only imports with SMS auto-import results.
      final totalImported = (result?.imported ?? 0) + notifImported;
      if (totalImported == 0) return;
      final totalCounted = (result?.counted ?? 0) + notifCounted;
      _importToast(
        messenger,
        finance,
        'Auto-import: ${importCountsText(totalImported, totalCounted)}.',
        tone: AppToastTone.success,
      );
    } catch (e) {
      // Fire-and-forget from a post-frame callback — surface instead of
      // vanishing (e.g. READ_SMS revoked between the check and the query).
      debugPrint('Auto-import failed: $e');
      if (mounted) {
        showAppToastOn(
          _visibleMessenger(messenger),
          'Auto-import failed. It will retry on the next launch.',
          tone: AppToastTone.error,
        );
      }
    } finally {
      _autoImporting = false;
    }
  }

  static const _titles = ['Dashboard', 'Transactions', 'Accounts'];

  /// [since]: scan from that day till today without asking, as after
  /// "Import from TMBANK" on the Overview.
  Future<void> _importFromSms({DateTime? since}) async {
    final messenger = ScaffoldMessenger.of(context);
    final finance = context.read<FinanceProvider>();

    final ({Duration? lookback, DateTimeRange? range})? scan;
    if (since != null) {
      final now = DateTime.now();
      scan = (
        lookback: null,
        range: DateTimeRange(
          start: DateTime(since.year, since.month, since.day),
          end: DateTime(now.year, now.month, now.day),
        ),
      );
    } else {
      _pickingRange = true;
      try {
        final lastScan = await ImportHealth.lastScan();
        if (!mounted) return;
        scan = await askImportRange(context, lastScan: lastScan);
      } finally {
        _pickingRange = false;
      }
    }
    if (scan == null) {
      _runQueuedImport();
      return;
    }

    setState(() => _importing = true);
    try {
      final result = await _smsImport.run(
        finance,
        lookback: scan.lookback,
        range: scan.range,
      );
      if (result == null) {
        if (_smsImport.lastPermission == SmsPermission.blocked) {
          // The OS suppressed the permission dialog (READ_SMS is restricted
          // for sideloaded apps) — walk the user through the manual path.
          if (mounted) await _showBlockedHelp();
        } else {
          showAppToastOn(
            _visibleMessenger(messenger),
            'SMS permission denied. Nothing imported.',
            tone: AppToastTone.error,
          );
        }
      } else {
        // The Overview's skipped alerts from a sender now imported are in:
        // dropped only once a scan over them ran, so a scan that never
        // happened leaves them on the card.
        final from = scan.range?.start;
        if (since != null && from != null) {
          await ImportHealth.forgetImported(from);
        }
        final parts = <String>[];
        if (result.imported > 0) {
          parts.add(importCountsText(result.imported, result.counted));
        }
        if (result.spamDropped > 0) {
          parts.add('${result.spamDropped} spam dropped by your rules');
        }
        if (result.duplicates > 0) {
          parts.add('${result.duplicates} duplicates skipped');
        }
        void toast() => _importToast(
          messenger,
          finance,
          parts.isEmpty
              ? '${_look == AppLook.classic ? 'No new transactions' : 'No new payments'} found in '
                    '${result.scanned} scanned message${result.scanned == 1 ? '' : 's'}.'
              : parts.join(' · '),
          tone: parts.isEmpty ? AppToastTone.info : AppToastTone.success,
        );
        // The new look's Review is a page, which would cover the toast: it
        // shows there once the page is up.
        final onReview = result.toReview > 0 && _look != AppLook.classic;
        if (!onReview) toast();
        // Rows left to review open the sheet at once; rows that only
        // counted land on Transactions as before.
        if (result.toReview > 0) {
          _openReview();
          if (onReview) {
            // Not awaited: no frame is drawn while the app is away, and the
            // import, with the next one queued, must not wait for it.
            final binding = WidgetsBinding.instance;
            binding.addPostFrameCallback((_) {
              binding.addPostFrameCallback((_) => toast());
              binding.scheduleFrame();
            });
          }
        } else if (result.imported > 0) {
          setState(() => _showTab(kHomeTabTransactions));
        }
      }
    } catch (e) {
      // Without this a mid-scan platform error just cleared the spinner —
      // indistinguishable from "found nothing".
      debugPrint('SMS import failed: $e');
      if (mounted) {
        showAppToastOn(
          _visibleMessenger(messenger),
          'Import failed. The app could not read the SMS inbox.',
          tone: AppToastTone.error,
        );
      }
    } finally {
      if (mounted) setState(() => _importing = false);
      _runQueuedImport();
    }
  }

  Future<void> _showBlockedHelp() async {
    final openSettings = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('SMS access is blocked by Android'),
        // Long 4-step instructions — must stay readable in landscape.
        scrollable: true,
        content: const Text(
          'Android restricts SMS access for apps installed outside the '
          'Play Store, so the permission dialog was not shown.\n\n'
          'To enable it manually:\n'
          '1. Open this app\'s settings (button below)\n'
          '2. Tap the ⋮ menu (top right) → "Allow restricted settings" '
          '(Android 13+; skip if not shown)\n'
          '3. Open Permissions → SMS → Allow\n'
          '4. Return here and run Import from SMS again',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Not now'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Open app settings'),
          ),
        ],
      ),
    );
    if (openSettings == true) await _smsImport.openAppSettings();
  }

  /// Every tab switch, by tap or by a link, lands with the Add button
  /// unfolded. Call inside setState.
  void _showTab(int i) {
    _player.close();
    // Away from the Dashboard, a Spending heatmap visit ends: coming back
    // shows the stored choice.
    if (i != kHomeTabDashboard) AppNav.instance.endHeatmapVisit();
    if (i != _index) {
      // Never the tab being shown: back must always land somewhere else.
      _tabHistory
        ..remove(i)
        ..remove(_index)
        ..add(_index);
    }
    _index = i;
    _fabExtended = true;
  }

  /// A tab tapped in either look's bar.
  void _onTab(int i) {
    if (i != _index) Haptics.tick();
    setState(() => _showTab(i));
  }

  /// Tabs left behind, newest last. Tab switches (a tap, a donut slice's
  /// "See transactions", a tooltip link) are not routes, so Android's back
  /// used to leave the app; it now retraces them first. Each tab keeps its
  /// own state, so going back lands on the view and scroll it was left at.
  final List<int> _tabHistory = [];

  /// What Back does on this page before it retraces a tab or leaves.
  VoidCallback? get _backStep => _onMap && _playerOpen
      ? _player.close
      // First out of a close-up, then to the map.
      : _onPlanets
      ? () => _planetsHand.back() ? null : _showPlanets(false)
      : _index == kHomeTabTransactions
      ? _paymentsBack.value
      : null;

  void _back() {
    if (_backStep case final step?) return step();
    if (_tabHistory.isEmpty) return;
    setState(() {
      _index = _tabHistory.removeLast();
      _fabExtended = true;
    });
    // As in [_showTab]: away from the Dashboard, a heatmap visit ends.
    if (_index != kHomeTabDashboard) AppNav.instance.endHeatmapVisit();
  }

  /// Vertical drags only: the pagers and the stat-card strip scroll
  /// sideways.
  bool _onUserScroll(UserScrollNotification n) {
    if (n.metrics.axis != Axis.vertical) return false;
    final extend = switch (n.direction) {
      ScrollDirection.reverse => false,
      ScrollDirection.forward => true,
      ScrollDirection.idle => _fabExtended,
    };
    if (extend != _fabExtended) setState(() => _fabExtended = extend);
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final onAccounts = _index == 2;
    // What the review sheet lists: imports to review, suspected spam and
    // counted refunds with a suggestion. Rebuilt when a suggestion is
    // dismissed or restored; the provider caches the queue per revision.
    context.select<SettingsProvider, int>(
      (s) => s.dismissedPairSuggestions.length,
    );
    final dismissed = context.read<SettingsProvider>().dismissedPairSuggestions;
    final reviewCount = context.select<FinanceProvider, int>(
      (f) => f.reviewCount(dismissed),
    );
    final newLook = _look != AppLook.classic;
    // The month, on either face.
    final onMap = _onMap;
    final mapBackground = onMap ? LookColors.of(context).page : null;
    // The new look's Payments, Accounts and planets draw their own top.
    final ownTop = newLook && (_index != kHomeTabDashboard || _planets);
    final canPlay =
        onMap &&
        context.select<FinanceProvider, bool>(
          (f) => MonthPlayer.canPlay(f, _mapMonth),
        );
    final playing = _playerOpen && canPlay;
    // Its month emptied: gone from the top bar, it must not hold on to Back.
    if (onMap && _playerOpen && !canPlay) _player.close();
    void add() => onAccounts
        ? showAddAccountDialog(context)
        : showAddTransactionSheet(context);
    // Solid kit-style bar across the full width; the theme paints the
    // accent rounded indicator.
    Widget navigationBar() => NavigationBar(
      // Scales with the font setting: any constant (68, then 76) clips
      // the always-shown labels again at a large enough scale.
      height: MediaQuery.textScalerOf(context).scale(76),
      // Each tab gets a third of the width, so every label fits.
      labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
      selectedIndex: _index,
      onDestinationSelected: _onTab,
      destinations: [
        const NavigationDestination(
          icon: Icon(Icons.dashboard_outlined),
          selectedIcon: Icon(Icons.dashboard),
          label: 'Dashboard',
        ),
        // What the review sheet lists, as on the message button, so it
        // shows from every tab: that button lives on Transactions only.
        NavigationDestination(
          icon: Badge(
            isLabelVisible: reviewCount > 0,
            label: Text('$reviewCount'),
            child: const Icon(Icons.receipt_long_outlined),
          ),
          selectedIcon: Badge(
            isLabelVisible: reviewCount > 0,
            label: Text('$reviewCount'),
            child: const Icon(Icons.receipt_long),
          ),
          label: 'Transactions',
        ),
        const NavigationDestination(
          icon: Icon(Icons.account_balance_wallet_outlined),
          selectedIcon: Icon(Icons.account_balance_wallet),
          label: 'Accounts',
        ),
      ],
    );

    AppBar bar(int tab) {
      final month = newLook && tab == kHomeTabDashboard;
      Widget shaded(Widget title) => month && _planets
          ? DefaultTextStyle.merge(
              style: const TextStyle(shadows: kPlanetsShade),
              child: title,
            )
          : title;
      return AppBar(
        backgroundColor: !month
            ? null
            : _planets
            ? Colors.transparent
            : LookColors.of(context).page,
        // Deliberately NOT animated. Two rounds of AnimatedSwitcher tuning
        // (sequential fade-through, then a start-anchored layoutBuilder)
        // still left short titles visibly entering offset and sliding into
        // place on-device — the switcher sizes its box to the widest of the
        // outgoing/incoming titles for the whole transition. A static title
        // cannot shift; the tab body's own fade-through carries the motion.
        // The Dashboard's title is its month selector instead.
        title: shaded(
          playing
              ? MonthPlayerBar(
                  player: _player,
                  month: _mapMonth,
                  onClose: _player.close,
                )
              : month && _planets
              ? PlanetsTitle(
                  month: _mapMonth,
                  onMonth: _showMapMonth,
                  onOpenDetails: _openMonth,
                )
              : month
              ? MapTitle(
                  month: _mapMonth,
                  onMonth: _showMapMonth,
                  onOpenDetails: _openMonth,
                )
              : tab == kHomeTabDashboard
              ? const DashboardMonthTitle()
              : Text(_titles[tab]),
        ),
        titleSpacing: playing
            ? 12
            : tab == kHomeTabDashboard
            ? 4
            : null,
        actions: playing
            ? null
            : [
                // Opens the review sheet. Same IconButton in both states
                // (disabled + spinner icon while importing) so the action row
                // doesn't shift and the badge doesn't blink out for the
                // duration. Transactions only: imported rows land there.
                if (_smsImport.isSupported && tab == kHomeTabTransactions)
                  IconButton(
                    tooltip: _importing ? 'Importing…' : 'Review imports',
                    icon: Badge(
                      isLabelVisible: reviewCount > 0,
                      label: Text('$reviewCount'),
                      child: _importing
                          ? const SizedBox(
                              width: 20,
                              height: 20,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.sms_outlined),
                    ),
                    onPressed: _importing
                        ? null
                        : () => showReviewSheet(context),
                  ),
                // Global search; the Transactions tab keeps its own field.
                // The new look has it in the bar below.
                if (tab != kHomeTabTransactions && !newLook)
                  const SearchButton(),
                // The new look has Settings in the menu.
                if (month)
                  FaceButton(
                    planets: _planets,
                    onTap: () {
                      Haptics.tick();
                      _showPlanets(!_planets);
                    },
                  )
                else
                  const SettingsButton(),
                // The shown tab's own entries, then Cockpit and Who owes who.
                HomeMenu(
                  tab: tab,
                  page: month ? _mapMenu : null,
                  onPlay: canPlay ? _playMonth : null,
                  withSettings: month,
                ),
              ],
      );
    }

    return ValueListenableBuilder(
      valueListenable: _paymentsBack,
      builder: (context, _, page) => PopScope(
        // Locked, the lock gate turns tickers off beneath it: back then must
        // not switch tabs out of sight.
        canPop:
            (_tabHistory.isEmpty && _backStep == null) ||
            !TickerMode.valuesOf(context).enabled,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) _back();
        },
        child: page!,
      ),
      child: AmbientBackground(
        child: Scaffold(
          backgroundColor: mapBackground ?? Colors.transparent,
          // The map has no field: a sheet's keyboard over it must not squeeze
          // the blocks behind.
          resizeToAvoidBottomInset: onMap ? false : null,
          appBar: ownTop ? null : bar(_index),
          body: Column(
            // A page with its own top has the banners under it: above, they
            // would sit behind the status bar.
            verticalDirection: ownTop
                ? VerticalDirection.up
                : VerticalDirection.down,
            children: [
              const _StorageWarningBanners(),
              Expanded(
                child: NotificationListener<UserScrollNotification>(
                  onNotification: _onUserScroll,
                  child: _FadeThroughIndexedStack(
                    index: _index,
                    children: [
                      !newLook
                          ? _dashboardTab
                          : _planets
                          ? _planetsTabWidget(bar(kHomeTabDashboard))
                          : _mapTabWidget,
                      _transactionsTabWidget,
                      _accountsTab,
                    ],
                  ),
                ),
              ),
            ],
          ),
          // Floats over the page above the bar, labelled, and folds to its
          // icon while a list scrolls down. The new look's bar holds its own.
          floatingActionButton: newLook
              ? null
              : GlassButton(
                  icon: Icons.add,
                  label: onAccounts ? 'New account' : 'Add',
                  extended: _fabExtended,
                  onPressed: add,
                ),
          bottomNavigationBar: newLook
              ? Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    // In place of the Transactions tab's spinner button.
                    if (_importing)
                      LinearProgressIndicator(
                        minHeight: 3,
                        semanticsLabel: 'Importing…',
                        value: MediaQuery.disableAnimationsOf(context)
                            ? 1
                            : null,
                      ),
                    LookNavBar(
                      tab: _index,
                      reviews: reviewCount,
                      addLabel: onAccounts ? 'New account' : 'Add',
                      onTab: _onTab,
                      onAdd: add,
                      onSearch: _openSearch,
                    ),
                  ],
                )
              : navigationBar(),
        ),
      ),
    );
  }
}

/// Storage-health banners: a dismissible one when parts of the stored data
/// couldn't be read at startup (each was skipped rather than bricking the
/// launch), and a persistent one while writes are failing — without it the
/// UI keeps accepting edits that silently evaporate on the next launch.
class _StorageWarningBanners extends StatefulWidget {
  const _StorageWarningBanners();

  @override
  State<_StorageWarningBanners> createState() => _StorageWarningBannersState();
}

/// The banner's words for accounts set aside at load, by their stored
/// names ([FinanceProvider.setAsideAccountNames]; null where none reads).
String setAsideAccountsMessage(List<String?> names) {
  final several = names.length > 1;
  final who = several
      ? '${names.length} accounts'
      : (names.isEmpty ? null : names.single) ?? 'An account';
  final it = several ? 'them' : 'it';
  final restored = several ? 'they are' : 'it is';
  return '$who could not be read, so balances leave $it out. Imports while '
      'the app is closed, card EMI charges and Drive backups are paused '
      'until $restored restored. Import an earlier backup from Settings, '
      'Backup and data.';
}

class _StorageWarningBannersState extends State<_StorageWarningBanners> {
  bool _loadWarningDismissed = false;
  bool _accountsWarningDismissed = false;

  @override
  Widget build(BuildContext context) {
    final loadWarnings = context.select<FinanceProvider, String>(
      (f) => f.loadWarnings.join(', '),
    );
    final persistFailed = context.select<FinanceProvider, bool>(
      (f) => f.persistFailed,
    );
    // An account set aside gets its own banner, naming it; the other
    // warnings keep the general one.
    final asideNames = context.select<FinanceProvider, String?>(
      (f) => f.loadWarnings.contains('some accounts')
          ? jsonEncode(f.setAsideAccountNames)
          : null,
    );
    final olderCopy = context.select<FinanceProvider, bool>(
      (f) => f.loadedFromOlderCopy,
    );
    final others = [
      for (final w in loadWarnings.split(', '))
        if (w.isNotEmpty && w != 'some accounts') w,
    ].join(', ');
    // The older copy gets its own sentence: "skipped" would not say the
    // newest rows are the ones missing.
    final rest = [
      for (final w in others.split(', '))
        if (w.isNotEmpty && !(olderCopy && w == 'some transactions')) w,
    ].join(', ');
    final scheme = Theme.of(context).colorScheme;
    final newLook = watchNewLook(context);
    // Plain text on the surface; the red icon carries the warning, or in
    // the new look the red edge.
    Widget banner(String text, List<(String, VoidCallback)> actions) => newLook
        ? Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: LookNotice(
              title: '',
              text: text,
              buttons: [
                for (final (label, run) in actions)
                  LookButton(
                    label,
                    onTap: () {
                      // It goes, and what is under it moves up.
                      holdTaps(Navigator.of(context));
                      run();
                    },
                  ),
              ],
            ),
          )
        : MaterialBanner(
            backgroundColor: scheme.surfaceContainerHigh,
            leading: Icon(Icons.error_outline, color: scheme.error),
            content: Text(text),
            actions: [
              for (final (label, run) in actions)
                TextButton(onPressed: run, child: Text(label)),
            ],
          );
    return Column(
      children: [
        if (asideNames != null && !_accountsWarningDismissed)
          banner(
            setAsideAccountsMessage([
              for (final n in jsonDecode(asideNames) as List) n as String?,
            ]),
            [
              ('Backup and data', () => openBackupAndData(context)),
              (
                'Dismiss',
                () => setState(() => _accountsWarningDismissed = true),
              ),
            ],
          ),
        if (others.isNotEmpty && !_loadWarningDismissed)
          banner(
            olderCopy
                ? '${payWords(context)('Transactions')} were read from an older '
                      'copy, so the newest ones may be missing.'
                      '${rest.isEmpty ? '' : ' Other stored data could not '
                                'be read and was skipped ($rest).'} '
                      'Restore from a backup if needed.'
                : 'Some stored data could not be read and was skipped '
                      '($others). Restore from a backup if needed.',
            [('Dismiss', () => setState(() => _loadWarningDismissed = true))],
          ),
        if (persistFailed)
          banner('Changes are not being saved. Storage writes are failing.', [
            ('Retry', () => context.read<FinanceProvider>().retryPersist()),
          ]),
      ],
    );
  }
}

/// Like [IndexedStack] (all tabs stay mounted, state preserved) but tab
/// switches fade-and-settle instead of snapping.
///
/// Hidden tabs used to sit in the stack at opacity 0 but fully live: screen
/// readers traversed all three tabs at once and their animations kept
/// ticking. Once a tab's fade-out completes it goes
/// [Offstage] (no paint, no hit-test), [ExcludeSemantics] hides it from
/// assistive tech, and [TickerMode] freezes its animations. The tab that is
/// still fading keeps painting so the cross-fade looks unchanged.
class _FadeThroughIndexedStack extends StatefulWidget {
  final int index;
  final List<Widget> children;

  const _FadeThroughIndexedStack({required this.index, required this.children});

  @override
  State<_FadeThroughIndexedStack> createState() =>
      _FadeThroughIndexedStackState();
}

class _FadeThroughIndexedStackState extends State<_FadeThroughIndexedStack> {
  static const _fade = Duration(milliseconds: 220);

  /// Tabs currently fading out — still painted until their fade ends. A set,
  /// not a single index: switching tabs twice within one fade used to evict
  /// the first tab from the slot and pop it offstage mid-fade.
  final Set<int> _fadingOut = {};

  @override
  void didUpdateWidget(_FadeThroughIndexedStack oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.index == oldWidget.index) return;
    // With no animations a fade ends while this is built: none starts.
    if (motionDuration(context, _fade) > Duration.zero) {
      _fadingOut.add(oldWidget.index);
    }
    _fadingOut.remove(widget.index);
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        for (var i = 0; i < widget.children.length; i++)
          _buildTab(
            i,
            active: i == widget.index,
            fading: _fadingOut.contains(i),
          ),
      ],
    );
  }

  Widget _buildTab(int i, {required bool active, required bool fading}) {
    return Offstage(
      offstage: !active && !fading,
      child: IgnorePointer(
        ignoring: !active,
        child: ExcludeSemantics(
          excluding: !active,
          child: AnimatedOpacity(
            opacity: active ? 1 : 0,
            duration: motionDuration(context, _fade),
            // True fade-through (Material spec): the outgoing tab is gone in
            // the first ~90ms, the incoming one only starts appearing after
            // that. Simultaneous cross-fading double-exposed both tabs'
            // text for the whole transition.
            curve: active
                ? const Interval(0.4, 1, curve: Curves.easeOut)
                : const Interval(0, 0.4, curve: Curves.easeIn),
            onEnd: () {
              if (_fadingOut.contains(i) && mounted) {
                setState(() => _fadingOut.remove(i));
              }
            },
            child: AnimatedScale(
              scale: active ? 1 : 0.98,
              duration: motionDuration(context, _fade),
              curve: Curves.easeOut,
              // Inside the fade widgets so a settling tab still animates;
              // only the tab's own tickers freeze while it is hidden.
              child: TickerMode(enabled: active, child: widget.children[i]),
            ),
          ),
        ),
      ),
    );
  }
}

/// Records the expenses Add it for me reminders owe up to [now], then the
/// card EMI charges due by then, and says so with one toast whose Remove
/// deletes what was added (the occurrences stay done, so nothing is added
/// again). A failed EMI run never costs the reminders their toast.
/// [emiCharges] stands in for [FinanceProvider.postDueEmiCharges] in
/// tests.
Future<void> postDueEntries(
  ScaffoldMessengerState messenger,
  FinanceProvider finance,
  DateTime now, {
  Future<List<String>> Function(DateTime now)? emiCharges,
}) async {
  final List<String> ids;
  try {
    ids = await finance.postDueReminders(now);
  } catch (e) {
    debugPrint('Reminder entries failed: $e');
    return;
  }
  var emiIds = const <String>[];
  try {
    // Card EMI bills' interest, fee and GST, on the same terms.
    emiIds = await (emiCharges ?? finance.postDueEmiCharges)(now);
  } catch (e) {
    debugPrint('Card EMI charges failed: $e');
  }
  if (ids.isEmpty) {
    showEmiChargesToast(messenger, finance, emiIds);
    return;
  }
  final all = [...ids, ...emiIds];
  final String message;
  if (emiIds.isNotEmpty) {
    message = 'Added ${all.length} entries from reminders and card EMIs';
  } else {
    final wanted = ids.toSet();
    final rows = [
      for (final t in finance.transactions)
        if (wanted.contains(t.id)) t,
    ];
    message = rows.length == 1
        ? 'Added ${rows.first.note} ${fmtMoney(rows.first.amount)} from its '
              'reminder'
        : 'Added ${ids.length} entries from reminders';
  }
  showAppToastOn(
    messenger,
    message,
    tone: AppToastTone.success,
    icon: Icons.event_repeat,
    actionLabel: 'Remove',
    onAction: () => finance.deleteTransactions(all),
    duration: const Duration(seconds: 6),
  );
}
