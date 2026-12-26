import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../look/month_layout.dart';
import '../models/dashboard_layout.dart';
import '../services/budget.dart';
import '../utils/app_palettes.dart';
import '../utils/figma_palette.dart';

/// How often SMS auto-import runs. Every mode but Off imports on launch when
/// due — "daily" means the first launch of each day catches up on everything
/// since the last scan. Daily and Weekly also run in the background every 6
/// hours when due, and Every SMS imports each new SMS with the app closed
/// (background_import.dart).
enum AutoImportFrequency {
  off('Off'),
  everyOpen('On open'),
  daily('Daily'),
  weekly('Weekly'),
  everySms('Every SMS');

  final String label;
  const AutoImportFrequency(this.label);
}

/// How the category picker in the add/edit sheet orders its options.
enum CategoryOrder {
  /// Highest gross amount over the last three months first.
  mostUsed('Most used'),
  alphabetical('A to Z');

  final String label;
  const CategoryOrder(this.label);
}

/// How the dashboard's "Categories vs usual" rows are ordered. The service
/// hands them biggest absolute change first; the other two orders are
/// recomputed in the card.
enum CategorySort {
  biggestChange(
    'Biggest change',
    'Where this month differs most from a normal one.',
  ),
  mostUnusual(
    'Most unusual',
    'The furthest from its own usual, so a small category that doubled '
        'outranks a big one that wobbled.',
  ),
  highestSpend('Highest spend', 'The most spent this month first.');

  final String label;
  final String subtitle;
  const CategorySort(this.label, this.subtitle);
}

/// Where the dashboard's Year view and the year report start: January for
/// the calendar year, April for the Indian financial year.
enum YearStart {
  january('January', 1),
  april('April', 4);

  const YearStart(this.label, this.month);
  final String label;
  final int month;
}

/// How the app looks: the dashboard and its bar, or this month drawn as a map
/// of blocks with pages of its own (lib/look), flat or in the colours of
/// space. Stored by name: a version that does not know one uses its default.
enum AppLook {
  classic('Classic'),
  map('Map'),
  space('Space');

  final String label;
  const AppLook(this.label);
}

/// What the home screen widgets draw: the app's own look, or one of the two
/// whatever the app shows. Classic always has Classic widgets.
enum WidgetChoice {
  app('Same as the app'),
  map('Money map'),
  space('Planets');

  final String label;
  const WidgetChoice(this.label);
}

/// The theme settings, read before the provider loads
/// ([SettingsProvider.startTheme]).
typedef StartTheme = ({
  ThemeMode mode,
  Color accent,
  AppPalette palette,
  AppLook look,
});

/// App preferences: theme mode, dark palette + accent colour, SMS
/// auto-import cadence and monthly budget alerts.
class SettingsProvider extends ChangeNotifier {
  static const _kThemeMode = 'theme_mode_v1';
  static const _kAccent = 'accent_color_v1';
  static const _kAutoImport = 'auto_import_frequency_v1';
  static const _kMonthlyBudget = 'monthly_budget_v1';
  static const _kBudgetAlerts = 'budget_alerts_enabled_v1';
  static const _kAlert80 = 'budget_alert_80_v1';
  static const _kAlert90 = 'budget_alert_90_v1';
  static const _kAlertOver = 'budget_alert_over_v1';
  static const _kUpcomingReminders = 'upcoming_reminders_v1';
  static const _kUnusualAlerts = 'unusual_alerts_enabled_v1';
  static const _kWeeklyDigest = 'weekly_digest_v1';
  static const _kImportChecks = 'import_checks_v1';
  static const _kPriceRiseAlerts = 'price_rise_alerts_v1';
  static const _kHideNotificationDetails = 'hide_notification_details_v1';
  static const _kUpcomingHidden = 'upcoming_hidden_v1';
  static const _kCollapsedSections = 'collapsed_sections_v1';
  static const _kExpandedAccounts = 'accounts_expanded_v1';
  static const _kDashboardLayout = 'dashboard_layout_v1';

  /// Pre-1.1.1 key: a single bool for the dashboard Upcoming card, folded
  /// into [_kCollapsedSections] on load.
  static const _kLegacyUpcomingCollapsed = 'upcoming_collapsed_v1';
  static const _kAppLock = 'app_lock_enabled_v1';
  static const _kHideIncome = 'hide_income_v1';
  static const _kTiltGlow = 'tilt_glow_v1';
  static const _kLook = 'look_v1';
  static const _kLookNote = 'look_note_v1';
  static const _kWidgetChoice = 'widget_choice_v1';
  static const _kPlanetsBurst = 'planets_burst_v1';
  static const _kPlanetsBurstOn = 'planets_burst_on_v1';
  static const _kPlanetsRest = 'planets_rest_v1';
  static const _kPlanetsTilt = 'planets_tilt_v1';
  static const _kLastAddAccount = 'last_add_account_v1';
  static const _kDismissedPairs = 'pair_dismissed_v1';
  static const _kIgnoredGaps = 'gap_ignored_v1';
  static const _kCategoryOrder = 'category_order_v1';
  static const _kCategorySort = 'category_sort_v1';
  static const _kYearStart = 'year_start_v1';
  static const _kPalette = 'palette_v1';
  static const _kUpdateOnLaunch = 'update_check_on_launch_v1';
  static const _kUpdateLastCheck = 'update_last_check_v1';
  static const _kUpdateDismissed = 'update_dismissed_tag_v1';
  static const _kUpdateInstalling = 'update_installing_tag_v1';
  static const _kRecapDismissed = 'recap_dismissed_v1';
  static const _kRecentSearches = 'recent_searches_v1';
  static const _kAheadView = 'ahead_view_v1';
  static const _kHeatmapFilter = 'heatmap_filter_v1';

  /// Set once the pre-1.23 coral default accent has been moved to azure.
  static const _kAccentAzureMigrated = 'accent_azure_migrated_v1';

  /// Backups record this from 1.23, when azure became the default; a
  /// backup without it may carry the old coral default.
  static const _kBackupAccentVersion = 2;

  /// Coral on the Default or AMOLED theme, where it was the default, reads
  /// as "never chosen". On any other theme coral was a deliberate pick.
  static Color _migrateAccent(Color c, AppPalette palette) =>
      (palette == AppPalette.standard || palette == AppPalette.amoled) &&
          c.toARGB32() == FigmaPalette.primary.toARGB32()
      ? FigmaPalette.defaultAccent
      : c;

  ThemeMode _mode = ThemeMode.dark; // the app's native look
  Color _accent = FigmaPalette.defaultAccent;
  AppPalette _palette = AppPalette.standard;
  AutoImportFrequency _autoImport = AutoImportFrequency.off;
  double _monthlyBudget = 0; // 0 = no cap set
  bool _budgetAlerts = true;
  bool _alert80 = true;
  bool _alert90 = true;
  bool _alertOver = true;
  bool _upcomingReminders = true;
  bool _unusualAlerts = true;
  bool _weeklyDigest = true;
  bool _importChecks = true;
  bool _priceRiseAlerts = true;
  bool _hideNotificationDetails = false;
  Set<String> _upcomingHidden = {};
  Set<String> _collapsedSections = {};
  Set<String> _expandedAccounts = {};

  /// Per page, when changed from the defaults; open state per section,
  /// when toggled.
  final Map<DashboardPage, DashboardPageLayout> _layouts = {};
  final Map<DashboardSection, bool> _sectionOpen = {};
  Set<String> _dismissedPairs = {};
  Set<String> _ignoredGaps = {};
  bool _appLock = false;
  bool _hideIncome = false;
  bool _tiltGlow = true;
  AppLook _look = _unsetLook;
  bool _lookNote = false;
  WidgetChoice _widgetChoice = WidgetChoice.app;
  bool _planetsOpen = false;
  String? _planetsBurstMonth;
  bool _planetsBurst = true;
  bool _planetsRest = true;
  bool _planetsTilt = true;
  String? _lastAddAccount;
  CategoryOrder _categoryOrder = CategoryOrder.mostUsed;
  CategorySort _categorySort = CategorySort.biggestChange;
  YearStart _yearStart = YearStart.january;
  bool _updateOnLaunch = true;
  DateTime? _updateLastCheck;
  String? _updateDismissedTag;
  String? _updateInstallingTag;
  String? _recapDismissed;
  List<String> _recentSearches = [];
  String _aheadView = 'chart';
  String? _heatmapFilter;
  bool _loaded = false;

  ThemeMode get mode => _mode;
  Color get accent => _accent;

  /// The dark theme's structural palette (light mode ignores it).
  AppPalette get palette => _palette;
  AutoImportFrequency get autoImport => _autoImport;

  /// Overall monthly spending cap; 0 means no budget is set.
  double get monthlyBudget => _monthlyBudget;
  bool get budgetAlerts => _budgetAlerts;
  bool get alert80 => _alert80;
  bool get alert90 => _alert90;
  bool get alertOver => _alertOver;

  /// Notify when a card bill, a reminder or a detected recurring payment is
  /// due. Checked when the app opens and about every 6 hours while it is
  /// closed.
  bool get upcomingReminders => _upcomingReminders;

  /// Notify when a category's month so far runs well past its usual month
  /// (services/unusual_spend.dart). Needs no budget.
  bool get unusualAlerts => _unusualAlerts;

  /// The note at 09:00 every Monday that last week's digest is ready
  /// (services/weekly_digest.dart). The digest itself opens either way.
  bool get weeklyDigest => _weeklyDigest;

  /// A note for each payment a background import counted with a guessed
  /// category or as To sort (services/import_checks.dart).
  bool get importChecks => _importChecks;

  /// Notify when a subscription charges clearly more than its payment before
  /// (services/price_rise_monitor.dart).
  bool get priceRiseAlerts => _priceRiseAlerts;

  /// Notifications posted from now on show a plain title for their kind
  /// and no amount, name or account digits (notificationText in
  /// services/notification_service.dart). Separate from the app lock.
  bool get hideNotificationDetails => _hideNotificationDetails;

  /// Recurring-detection keys the user hid from the Upcoming card.
  Set<String> get hiddenUpcoming => Set.unmodifiable(_upcomingHidden);

  /// Collapsible sections folded to their headers ('upcoming'). Per-device
  /// UI state, deliberately not in the backup block.
  bool isSectionCollapsed(String id) => _collapsedSections.contains(id);

  /// Account cards opened to their full details; every other card shows
  /// its name and one figure. Per-device UI state, not backed up.
  bool isAccountExpanded(String id) => _expandedAccounts.contains(id);

  /// Biometric/device-credential gate on the whole app.
  bool get appLock => _appLock;

  /// Hide income TOTALS: the dashboard Income tile and chart bars disappear,
  /// month-header and breakdown totals show a mask. Individual transaction
  /// rows keep their amounts.
  bool get hideIncome => _hideIncome;

  /// The screen glow drifts with the phone's tilt. Per device, like the app
  /// lock: backups leave it out.
  bool get tiltGlow => _tiltGlow;

  /// Which look Home wears. Per device, like the tilt glow: backups leave
  /// it out.
  AppLook get look => _look;

  /// The look of someone who never picked one, or whose pick cannot be read:
  /// before, during and after the load, so no other look ever flashes.
  static AppLook get _unsetLook => lookForTest ?? AppLook.map;

  /// Stands in for the shipped default in the tests written for Classic;
  /// null, as shipped, in the app and in the default's own test.
  @visibleForTesting
  static AppLook? lookForTest;

  /// The app had run before the new look became the default, and its owner
  /// has not picked a look since: the month map says so, once.
  bool get lookNote => _lookNote;

  /// What the home screen widgets draw. Per device, like the look: backups
  /// leave it out.
  WidgetChoice get widgetChoice => _widgetChoice;

  /// Every look but Classic: what a page asks before it draws the new way.
  bool get isNewLook => _look != AppLook.classic;

  /// What the app wears now: the stored look, and space for as long as the
  /// planets show over the map. The theme is made from it, so a page that
  /// draws asks `LookColors.of(context).isSpace` and nothing else.
  AppLook get dress =>
      _planetsOpen && _look == AppLook.map ? AppLook.space : _look;

  /// Whether the first tab shows the month as planets. In memory only: the
  /// app always starts on the map.
  bool get planetsOpen => _planetsOpen;

  /// The month ("2026-12") the star last burst in, null for never. Per
  /// device, as the three switches below: backups leave them out.
  String? get planetsBurstMonth => _planetsBurstMonth;

  /// The star bursts when the planets open below zero.
  bool get planetsBurst => _planetsBurst;

  /// The planets come to rest when nobody touches them.
  bool get planetsRest => _planetsRest;

  /// The planets turn a little with the phone.
  bool get planetsTilt => _planetsTilt;

  /// The theme to wear now. Without the planets, what [startTheme] reads
  /// before the load.
  StartTheme get theme =>
      (mode: _mode, accent: _accent, palette: _palette, look: dress);

  /// The account the last payment typed in was saved on, chosen again on the
  /// new look's next one; null for none. Per device: backups leave it out.
  String? get lastAddAccount => _lastAddAccount;

  /// Transfer-pair suggestions the user rejected ("Not a transfer"), keyed
  /// by pairSuggestionKey (two row ids). Backed up: the judgement is about
  /// the data, not the device.
  Set<String> get dismissedPairSuggestions => Set.unmodifiable(_dismissedPairs);

  /// Differences in a bank's balance the user answered with Ignore, keyed
  /// by BalanceGap.key (two row ids and the amount). Backed up, as
  /// [dismissedPairSuggestions] is.
  Set<String> get ignoredGaps => Set.unmodifiable(_ignoredGaps);

  /// Ordering of the add/edit sheet's category picker.
  CategoryOrder get categoryOrder => _categoryOrder;

  /// Ordering of the "Categories vs usual" card's rows.
  CategorySort get categorySort => _categorySort;

  /// First month of the dashboard's Year view and the year report.
  YearStart get yearStart => _yearStart;

  /// Look for a newer release once a day on launch. Per device, like the
  /// rest of the update state: backups leave it out.
  bool get updateOnLaunch => _updateOnLaunch;
  DateTime? get updateLastCheck => _updateLastCheck;

  /// The newest release the user answered "Not now" to; the banner stays
  /// away until a newer one appears.
  String? get updateDismissedTag => _updateDismissedTag;

  /// The release an install was started for, so the next launch on that
  /// version can say it worked.
  String? get updateInstallingTag => _updateInstallingTag;

  /// `yyyy-MM` of the month whose recap card was put away with Done; that
  /// month's recap stays hidden, the next month's shows as usual.
  String? get recapDismissed => _recapDismissed;

  /// The Ahead tab opens in the view last used: the balance chart or the
  /// calendar.
  bool get aheadCalendar => _aheadView == 'calendar';

  /// What the Spending heatmap shades by, as [HeatmapFilter.stored] writes
  /// it; null is All spending. Read through [HeatmapFilter.parse].
  String? get heatmapFilter => _heatmapFilter;

  /// The global search's last 5 queries, newest first. Per device: backups
  /// leave them out.
  List<String> get recentSearches => List.unmodifiable(_recentSearches);

  /// The stored theme, parsed as [load] parses it, for the screen start-up
  /// draws while a background import runs (import_wait_screen.dart).
  /// [stored] is the preferences as the platform holds them, keys without
  /// their `flutter.` prefix, as [SharedPreferences] caches them; a value
  /// of the wrong type falls back as [load]'s typed reads do. Writes
  /// nothing: the one-time accent move is applied in memory and [load]
  /// stores it later. Never throws.
  static StartTheme startTheme(Map<String, Object> stored) {
    T tryRead<T>(T Function() read, T fallback) {
      try {
        return read();
      } catch (_) {
        return fallback;
      }
    }

    final mode = tryRead(
      () =>
          ThemeMode.values.asNameMap()[stored[_kThemeMode] as String?] ??
          ThemeMode.dark,
      ThemeMode.dark,
    );
    final accent = tryRead(() {
      final accent = stored[_kAccent] as int?;
      return accent != null ? Color(accent) : FigmaPalette.defaultAccent;
    }, FigmaPalette.defaultAccent);
    final palette = tryRead(
      () =>
          AppPalette.values.asNameMap()[stored[_kPalette] as String?] ??
          AppPalette.standard,
      AppPalette.standard,
    );
    final migrated = tryRead(
      () => (stored[_kAccentAzureMigrated] as bool?) == true,
      false,
    );
    return (
      mode: mode,
      accent: migrated ? accent : _migrateAccent(accent, palette),
      palette: palette,
      look: tryRead(
        () =>
            AppLook.values.asNameMap()[stored[_kLook] as String?] ?? _unsetLook,
        _unsetLook,
      ),
    );
  }

  bool get loaded => _loaded;
  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    // Every read is individually guarded: a wrongly-typed stored value
    // (e.g. an int where getDouble expects a double) throws, and an
    // unhandled throw here means `_loaded` never flips — a permanent
    // loading spinner. A bad value falls back to its default instead.
    T tryRead<T>(T Function() read, T fallback) {
      try {
        return read();
      } catch (_) {
        return fallback;
      }
    }

    _mode = tryRead(
      () =>
          ThemeMode.values.asNameMap()[prefs.getString(_kThemeMode)] ??
          ThemeMode.dark,
      ThemeMode.dark,
    );
    _accent = tryRead(() {
      final accent = prefs.getInt(_kAccent);
      return accent != null ? Color(accent) : FigmaPalette.defaultAccent;
    }, FigmaPalette.defaultAccent);
    _autoImport = tryRead(
      () =>
          AutoImportFrequency.values.asNameMap()[prefs.getString(
            _kAutoImport,
          )] ??
          AutoImportFrequency.off,
      AutoImportFrequency.off,
    );
    _monthlyBudget = tryRead(() => prefs.getDouble(_kMonthlyBudget) ?? 0, 0);
    _budgetAlerts = tryRead(() => prefs.getBool(_kBudgetAlerts) ?? true, true);
    _alert80 = tryRead(() => prefs.getBool(_kAlert80) ?? true, true);
    _alert90 = tryRead(() => prefs.getBool(_kAlert90) ?? true, true);
    _alertOver = tryRead(() => prefs.getBool(_kAlertOver) ?? true, true);
    _upcomingReminders = tryRead(
      () => prefs.getBool(_kUpcomingReminders) ?? true,
      true,
    );
    _unusualAlerts = tryRead(
      () => prefs.getBool(_kUnusualAlerts) ?? true,
      true,
    );
    _weeklyDigest = tryRead(() => prefs.getBool(_kWeeklyDigest) ?? true, true);
    _importChecks = tryRead(() => prefs.getBool(_kImportChecks) ?? true, true);
    _priceRiseAlerts = tryRead(
      () => prefs.getBool(_kPriceRiseAlerts) ?? true,
      true,
    );
    _hideNotificationDetails = tryRead(
      () => prefs.getBool(_kHideNotificationDetails) ?? false,
      false,
    );
    _recentSearches = tryRead(
      () => List<String>.of(prefs.getStringList(_kRecentSearches) ?? const []),
      <String>[],
    );
    _upcomingHidden = tryRead(
      () => (prefs.getStringList(_kUpcomingHidden) ?? const []).toSet(),
      <String>{},
    );
    _collapsedSections = tryRead(
      () => (prefs.getStringList(_kCollapsedSections) ?? const []).toSet(),
      <String>{},
    );
    _expandedAccounts = tryRead(
      () => (prefs.getStringList(_kExpandedAccounts) ?? const []).toSet(),
      <String>{},
    );
    tryRead(() {
      final raw = prefs.getString(_kDashboardLayout);
      _readDashboardLayout(raw == null ? null : jsonDecode(raw));
    }, null);
    tryRead(() => _readMonthLayout(prefs.getString(_kMonthLayout)), null);
    // One-shot legacy fold-in; best-effort like every other write here.
    if (prefs.getBool(_kLegacyUpcomingCollapsed) == true) {
      _collapsedSections.add('upcoming');
      await _persistPref(_kCollapsedSections, (p) async {
        await p.setStringList(_kCollapsedSections, _collapsedSections.toList());
        await p.remove(_kLegacyUpcomingCollapsed);
      });
    }
    _appLock = tryRead(() => prefs.getBool(_kAppLock) ?? false, false);
    _hideIncome = tryRead(() => prefs.getBool(_kHideIncome) ?? false, false);
    _tiltGlow = tryRead(() => prefs.getBool(_kTiltGlow) ?? true, true);
    final look = tryRead(
      () => AppLook.values.asNameMap()[prefs.getString(_kLook)],
      null,
    );
    _look = look ?? _unsetLook;
    _lookNote = false;
    if (look == null && lookForTest == null) {
      // Settled once, before the accent's mark is written below: only an app
      // that has run before has it. Any other key may already be there on a
      // fresh install, as the ledger loads at the same time.
      final note = tryRead(() => prefs.getBool(_kLookNote), null);
      _lookNote = note ?? prefs.containsKey(_kAccentAzureMigrated);
      if (note == null) {
        await _persistPref(_kLookNote, (p) => p.setBool(_kLookNote, _lookNote));
      }
    }
    _widgetChoice = tryRead(
      () =>
          WidgetChoice.values.asNameMap()[prefs.getString(_kWidgetChoice)] ??
          WidgetChoice.app,
      WidgetChoice.app,
    );
    _planetsBurstMonth = tryRead(() => prefs.getString(_kPlanetsBurst), null);
    _planetsBurst = tryRead(
      () => prefs.getBool(_kPlanetsBurstOn) ?? true,
      true,
    );
    _planetsRest = tryRead(() => prefs.getBool(_kPlanetsRest) ?? true, true);
    _planetsTilt = tryRead(() => prefs.getBool(_kPlanetsTilt) ?? true, true);
    _lastAddAccount = tryRead(() => prefs.getString(_kLastAddAccount), null);
    _dismissedPairs = tryRead(
      () => (prefs.getStringList(_kDismissedPairs) ?? const []).toSet(),
      <String>{},
    );
    _ignoredGaps = tryRead(
      () => (prefs.getStringList(_kIgnoredGaps) ?? const []).toSet(),
      <String>{},
    );
    _categoryOrder = tryRead(
      () =>
          CategoryOrder.values.asNameMap()[prefs.getString(_kCategoryOrder)] ??
          CategoryOrder.mostUsed,
      CategoryOrder.mostUsed,
    );
    _categorySort = tryRead(
      () =>
          CategorySort.values.asNameMap()[prefs.getString(_kCategorySort)] ??
          CategorySort.biggestChange,
      CategorySort.biggestChange,
    );
    _yearStart = tryRead(
      () =>
          YearStart.values.asNameMap()[prefs.getString(_kYearStart)] ??
          YearStart.january,
      YearStart.january,
    );
    _palette = tryRead(
      () =>
          AppPalette.values.asNameMap()[prefs.getString(_kPalette)] ??
          AppPalette.standard,
      AppPalette.standard,
    );
    // Once, after the palette is known: coral stops being the default. A
    // flag of the wrong type reads as not done, as in [startTheme], and is
    // stored again as a real flag.
    if (!tryRead(() => prefs.getBool(_kAccentAzureMigrated) == true, false)) {
      _accent = _migrateAccent(_accent, _palette);
      await _persistPref(_kAccentAzureMigrated, (p) async {
        if (p.getInt(_kAccent) != null) {
          await p.setInt(_kAccent, _accent.toARGB32());
        }
        await p.setBool(_kAccentAzureMigrated, true);
      });
    }
    _updateOnLaunch = tryRead(
      () => prefs.getBool(_kUpdateOnLaunch) ?? true,
      true,
    );
    _updateLastCheck = tryRead(() {
      final ms = prefs.getInt(_kUpdateLastCheck);
      return ms == null ? null : DateTime.fromMillisecondsSinceEpoch(ms);
    }, null);
    _updateDismissedTag = tryRead(
      () => prefs.getString(_kUpdateDismissed),
      null,
    );
    _recapDismissed = tryRead(() => prefs.getString(_kRecapDismissed), null);
    // A string compare, never byName: an unknown value reads as the chart.
    _aheadView = tryRead(
      () => prefs.getString(_kAheadView) == 'calendar' ? 'calendar' : 'chart',
      'chart',
    );
    _heatmapFilter = tryRead(() => prefs.getString(_kHeatmapFilter), null);
    _updateInstallingTag = tryRead(
      () => prefs.getString(_kUpdateInstalling),
      null,
    );
    _loaded = true;
    notifyListeners();
  }

  Future<void> setUpdateOnLaunch(bool value) async {
    if (value == _updateOnLaunch) return;
    _updateOnLaunch = value;
    notifyListeners();
    await _persistPref(
      _kUpdateOnLaunch,
      (p) => p.setBool(_kUpdateOnLaunch, value),
    );
  }

  /// Not a listened-for change: only the launch throttle reads it.
  Future<void> markUpdateChecked(DateTime when) async {
    _updateLastCheck = when;
    await _persistPref(
      _kUpdateLastCheck,
      (p) => p.setInt(_kUpdateLastCheck, when.millisecondsSinceEpoch),
    );
  }

  Future<void> dismissUpdate(String tag) async {
    if (tag == _updateDismissedTag) return;
    _updateDismissedTag = tag;
    notifyListeners();
    await _persistPref(
      _kUpdateDismissed,
      (p) => p.setString(_kUpdateDismissed, tag),
    );
  }

  /// [tag] null clears it.
  Future<void> setUpdateInstallingTag(String? tag) async {
    _updateInstallingTag = tag;
    await _persistPref(
      _kUpdateInstalling,
      (p) => tag == null
          ? p.remove(_kUpdateInstalling)
          : p.setString(_kUpdateInstalling, tag),
    );
  }

  /// Hides the recap for [month] (`yyyy-MM`); null shows it again (Undo).
  Future<void> setRecapDismissed(String? month) async {
    if (month == _recapDismissed) return;
    _recapDismissed = month;
    notifyListeners();
    await _persistPref(
      _kRecapDismissed,
      (p) => month == null
          ? p.remove(_kRecapDismissed)
          : p.setString(_kRecapDismissed, month),
    );
  }

  /// Puts [query] first in [recentSearches], dropping an equal entry
  /// (ignoring case) and keeping 5. An empty query is ignored.
  Future<void> addRecentSearch(String query) async {
    final q = query.trim();
    if (q.isEmpty) return;
    final lower = q.toLowerCase();
    _recentSearches
      ..removeWhere((s) => s.toLowerCase() == lower)
      ..insert(0, q);
    if (_recentSearches.length > 5) {
      _recentSearches = _recentSearches.sublist(0, 5);
    }
    notifyListeners();
    final saved = List<String>.of(_recentSearches);
    await _persistPref(
      _kRecentSearches,
      (p) => p.setStringList(_kRecentSearches, saved),
    );
  }

  /// Shows the Ahead tab's calendar ([on]) or its balance chart.
  Future<void> setAheadCalendar(bool on) async {
    final value = on ? 'calendar' : 'chart';
    if (value == _aheadView) return;
    _aheadView = value;
    notifyListeners();
    await _persistPref(
      _kAheadView,
      (p) => p.setString(_kAheadView, _aheadView),
    );
  }

  /// Sets what the Spending heatmap shades by; null is All spending.
  Future<void> setHeatmapFilter(String? value) async {
    if (value == _heatmapFilter) return;
    _heatmapFilter = value;
    notifyListeners();
    await _persistPref(
      _kHeatmapFilter,
      (p) => value == null
          ? p.remove(_kHeatmapFilter)
          : p.setString(_kHeatmapFilter, value),
    );
  }

  Future<void> dismissPairSuggestion(String key) async {
    if (!_dismissedPairs.add(key)) return;
    notifyListeners();
    await _persistPref(
      _kDismissedPairs,
      (p) => p.setStringList(_kDismissedPairs, _dismissedPairs.toList()),
    );
  }

  /// Undo of [dismissPairSuggestion]: the pair is suggested again.
  Future<void> restorePairSuggestion(String key) async {
    if (!_dismissedPairs.remove(key)) return;
    notifyListeners();
    await _persistPref(
      _kDismissedPairs,
      (p) => p.setStringList(_kDismissedPairs, _dismissedPairs.toList()),
    );
  }

  /// Ignore on a balance difference ([ignoredGaps]), or with [ignored]
  /// false its Undo.
  Future<void> setGapIgnored(String key, bool ignored) async {
    if (!(ignored ? _ignoredGaps.add(key) : _ignoredGaps.remove(key))) return;
    notifyListeners();
    await _persistPref(
      _kIgnoredGaps,
      (p) => p.setStringList(_kIgnoredGaps, _ignoredGaps.toList()),
    );
  }

  /// Best-effort prefs write. A platform failure must neither crash the
  /// caller (setters aren't awaited by their UI) nor skip a pending
  /// notifyListeners — the in-memory value stands either way, it just won't
  /// survive a restart. Logged only: unlike FinanceProvider there is no
  /// banner surface here, and re-setting a preference recovers it.
  Future<void> _persistPref(
    String what,
    Future<void> Function(_CheckedPrefs p) write,
  ) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await write(_CheckedPrefs(prefs));
    } catch (e) {
      debugPrint('Settings persist failed ($what): $e');
    }
  }

  Future<void> setMonthlyBudget(double value) async {
    final v = value < 0 ? 0.0 : value;
    if (v == _monthlyBudget) return;
    _monthlyBudget = v;
    // A new cap means new thresholds — forget what was already notified this
    // month so the monitor re-evaluates against the new cap. This must land
    // BEFORE notifyListeners: the budget monitor is a listener, so
    // notify-first let it check the new cap against the old marker and then
    // have this clear erase what it just recorded (the same race
    // FinanceProvider.updateBudget documents for custom budgets).
    // _persistPref never throws, so the notify below always runs — a failed
    // write no longer left the provider diverged from its listeners.
    await _persistPref(_kMonthlyBudget, (p) async {
      await p.remove(budgetAlertMonthKey(DateTime.now()));
      await p.setDouble(_kMonthlyBudget, v);
    });
    notifyListeners();
  }

  Future<void> setBudgetAlerts(bool enabled) async {
    if (enabled == _budgetAlerts) return;
    _budgetAlerts = enabled;
    notifyListeners();
    await _persistPref(
      _kBudgetAlerts,
      (p) => p.setBool(_kBudgetAlerts, enabled),
    );
  }

  Future<void> setAlertThreshold(int threshold, bool enabled) async {
    switch (threshold) {
      case 80:
        _alert80 = enabled;
      case 90:
        _alert90 = enabled;
      case 100:
        _alertOver = enabled;
      default:
        return;
    }
    notifyListeners();
    await _persistPref('alert thresholds', (p) async {
      await p.setBool(_kAlert80, _alert80);
      await p.setBool(_kAlert90, _alert90);
      await p.setBool(_kAlertOver, _alertOver);
    });
  }

  Future<void> setMode(ThemeMode mode) async {
    if (mode == _mode) return;
    _mode = mode;
    notifyListeners();
    await _persistPref(_kThemeMode, (p) => p.setString(_kThemeMode, mode.name));
  }

  Future<void> setAccent(Color color) async {
    if (color == _accent) return;
    _accent = color;
    notifyListeners();
    await _persistPref(_kAccent, (p) => p.setInt(_kAccent, color.toARGB32()));
  }

  /// Switches the dark theme and adopts its accent in the same notify, so
  /// the app cross-fades once. The accent swatches can change it after.
  Future<void> setPalette(AppPalette palette) async {
    if (palette == _palette) return;
    _palette = palette;
    _accent = palette.colors.accent;
    notifyListeners();
    await _persistPref(_kPalette, (p) async {
      await p.setString(_kPalette, palette.name);
      await p.setInt(_kAccent, _accent.toARGB32());
    });
  }

  Future<void> setUpcomingReminders(bool enabled) async {
    if (enabled == _upcomingReminders) return;
    _upcomingReminders = enabled;
    notifyListeners();
    await _persistPref(
      _kUpcomingReminders,
      (p) => p.setBool(_kUpcomingReminders, enabled),
    );
  }

  Future<void> setUnusualAlerts(bool enabled) async {
    if (enabled == _unusualAlerts) return;
    _unusualAlerts = enabled;
    notifyListeners();
    await _persistPref(
      _kUnusualAlerts,
      (p) => p.setBool(_kUnusualAlerts, enabled),
    );
  }

  Future<void> setWeeklyDigest(bool enabled) async {
    if (enabled == _weeklyDigest) return;
    _weeklyDigest = enabled;
    notifyListeners();
    await _persistPref(
      _kWeeklyDigest,
      (p) => p.setBool(_kWeeklyDigest, enabled),
    );
  }

  Future<void> setImportChecks(bool enabled) async {
    if (enabled == _importChecks) return;
    _importChecks = enabled;
    notifyListeners();
    await _persistPref(
      _kImportChecks,
      (p) => p.setBool(_kImportChecks, enabled),
    );
  }

  Future<void> setPriceRiseAlerts(bool enabled) async {
    if (enabled == _priceRiseAlerts) return;
    _priceRiseAlerts = enabled;
    notifyListeners();
    await _persistPref(
      _kPriceRiseAlerts,
      (p) => p.setBool(_kPriceRiseAlerts, enabled),
    );
  }

  Future<void> setHideNotificationDetails(bool enabled) async {
    if (enabled == _hideNotificationDetails) return;
    _hideNotificationDetails = enabled;
    notifyListeners();
    await _persistPref(
      _kHideNotificationDetails,
      (p) => p.setBool(_kHideNotificationDetails, enabled),
    );
  }

  /// Hides one detected recurring payment from the Upcoming card (and the
  /// reminder monitor). Keys come from RecurringHit.key.
  Future<void> hideUpcoming(String key) async {
    if (!_upcomingHidden.add(key)) return;
    notifyListeners();
    await _persistPref(
      _kUpcomingHidden,
      (p) => p.setStringList(_kUpcomingHidden, _upcomingHidden.toList()),
    );
  }

  /// Brings back one payment hidden via [hideUpcoming] (the Subscriptions
  /// list's Unhide, and Undo after a hide).
  Future<void> unhideUpcoming(String key) async {
    if (!_upcomingHidden.remove(key)) return;
    notifyListeners();
    await _persistPref(
      _kUpcomingHidden,
      (p) => p.setStringList(_kUpcomingHidden, _upcomingHidden.toList()),
    );
  }

  Future<void> toggleSection(String id) async {
    if (!_collapsedSections.add(id)) _collapsedSections.remove(id);
    notifyListeners();
    await _persistPref(
      _kCollapsedSections,
      (p) => p.setStringList(_kCollapsedSections, _collapsedSections.toList()),
    );
  }

  /// Opens or closes account [id]'s card. A deleted account's id stays
  /// behind harmlessly: no card asks for it.
  Future<void> setAccountExpanded(String id, bool expanded) async {
    final changed = expanded
        ? _expandedAccounts.add(id)
        : _expandedAccounts.remove(id);
    if (!changed) return;
    notifyListeners();
    await _persistPref(
      _kExpandedAccounts,
      (p) => p.setStringList(_kExpandedAccounts, _expandedAccounts.toList()),
    );
  }

  // --- Dashboard layout -----------------------------------------------------

  /// [page]'s section order and hidden sections (Cockpit, Dashboard).
  DashboardPageLayout dashboardLayout(DashboardPage page) =>
      _layouts[page] ?? DashboardPageLayout.defaults(page);

  /// Changes whenever any page's layout or fold state does: the dashboard
  /// selects it to rebuild.
  String get dashboardLayoutKey => jsonEncode(_dashboardLayoutJson());

  /// Whether [s] is unfolded: the last toggle, else its default.
  bool sectionOpen(DashboardSection s) => _sectionOpen[s] ?? s.openByDefault;

  /// Sections hidden across the dashboard's pages, for the Cockpit card.
  int get hiddenSectionCount => [
    for (final page in DashboardPage.values) ...dashboardLayout(page).hidden,
  ].length;

  Future<void> setDashboardOrder(
    DashboardPage page,
    List<DashboardSection> order,
  ) async {
    final was = dashboardLayout(page);
    // Through the tolerant reader: a partial or foreign list is repaired.
    _layouts[page] = DashboardPageLayout.fromJson(page, {
      'order': [for (final s in order) s.name],
      'hidden': [for (final s in was.hidden) s.name],
    });
    notifyListeners();
    await _saveDashboardLayout();
  }

  Future<void> setSectionHidden(DashboardSection s, bool hidden) async {
    final was = dashboardLayout(s.page);
    final set = {...was.hidden};
    if (!(hidden ? set.add(s) : set.remove(s))) return;
    _layouts[s.page] = DashboardPageLayout(
      page: s.page,
      order: was.order,
      hidden: set,
    );
    notifyListeners();
    await _saveDashboardLayout();
  }

  Future<void> setSectionOpen(DashboardSection s, bool open) async {
    if (sectionOpen(s) == open) return;
    _sectionOpen[s] = open;
    notifyListeners();
    await _saveDashboardLayout();
  }

  /// [page]'s order, hidden sections and folds back to the defaults; the
  /// other pages keep theirs.
  Future<void> resetDashboardLayout(DashboardPage page) async {
    _layouts.remove(page);
    _sectionOpen.removeWhere((s, _) => s.page == page);
    notifyListeners();
    await _saveDashboardLayout();
  }

  Map<String, dynamic> _dashboardLayoutJson() => {
    'pages': {for (final e in _layouts.entries) e.key.name: e.value.toJson()},
    'open': {for (final e in _sectionOpen.entries) e.key.name: e.value},
  };

  /// Replaces the layout with [json]'s, or with the defaults when it is not
  /// a map. Parsed into new maps first, so a surprise mid-way leaves the
  /// current layout as it was.
  void _readDashboardLayout(Object? json) {
    final layouts = <DashboardPage, DashboardPageLayout>{};
    final open = <DashboardSection, bool>{};
    if (json is Map) {
      final pages = json['pages'];
      if (pages is Map) {
        for (final page in DashboardPage.values) {
          if (pages[page.name] != null) {
            layouts[page] = DashboardPageLayout.fromJson(
              page,
              pages[page.name],
            );
          }
        }
      }
      final stored = json['open'];
      if (stored is Map) {
        for (final e in stored.entries) {
          final s = DashboardSection.byName(e.key);
          if (s != null && e.value is bool) open[s] = e.value as bool;
        }
      }
    }
    _layouts
      ..clear()
      ..addAll(layouts);
    _sectionOpen
      ..clear()
      ..addAll(open);
  }

  Future<void> _saveDashboardLayout() => _persistPref(
    _kDashboardLayout,
    (p) => p.setString(_kDashboardLayout, jsonEncode(_dashboardLayoutJson())),
  );

  // --- The new look's layout ------------------------------------------------

  /// The new look's order and hidden parts, for this phone only: Classic's
  /// layout, its backup and the widgets that read it stay as they are. Null
  /// until the first change here; the look then hides what Classic hides.
  static const _kMonthLayout = 'month_layout_v1';
  MonthLayout? _monthLayout;

  void _readMonthLayout(String? raw) =>
      _monthLayout = raw == null ? null : MonthLayout.fromJson(jsonDecode(raw));

  MonthLayout get _monthLayoutNow =>
      _monthLayout ??
      MonthLayout(
        order: MonthPart.values,
        hidden: {
          for (final m in MonthPart.values)
            if (m.classic.every(
              (s) => dashboardLayout(s.page).hidden.contains(s),
            ))
              m,
        },
      );

  /// [page]'s parts to draw, in the order to draw them.
  List<MonthPart> monthParts(MonthPartPage page) => [
    for (final m in monthPartOrder(page))
      if (!monthPartHidden(m)) m,
  ];

  /// Every part of [page] in its order, the hidden ones in their place.
  List<MonthPart> monthPartOrder(MonthPartPage page) => [
    for (final m in _monthLayoutNow.order)
      if (m.page == page) m,
  ];

  bool monthPartHidden(MonthPart part) => _monthLayoutNow.hidden.contains(part);

  /// Parts hidden on [page], or on both without one.
  int hiddenMonthParts([MonthPartPage? page]) => [
    for (final m in _monthLayoutNow.hidden)
      if (page == null || m.page == page) m,
  ].length;

  Future<void> setMonthPartHidden(MonthPart part, bool hidden) async {
    final was = _monthLayoutNow;
    if (was.hidden.contains(part) == hidden) return;
    await _setMonthLayout(
      MonthLayout(
        order: was.order,
        hidden: hidden
            ? {...was.hidden, part}
            : {
                for (final m in was.hidden)
                  if (m != part) m,
              },
      ),
    );
  }

  /// [page]'s parts in [order]; the other page keeps its own.
  Future<void> setMonthPartOrder(
    MonthPartPage page,
    List<MonthPart> order,
  ) async {
    final was = _monthLayoutNow;
    await _setMonthLayout(
      // Through the tolerant reader: a partial list is repaired.
      MonthLayout.fromJson({
        'order': [
          for (final m in order)
            if (m.page == page) m.name,
          for (final m in was.order)
            if (m.page != page) m.name,
        ],
        'hidden': [for (final m in was.hidden) m.name],
      })!,
    );
  }

  /// Everything shown, in the first order. Stored, so what Classic hides
  /// does not come back as hidden here.
  Future<void> resetMonthLayout() => _setMonthLayout(MonthLayout.defaults);

  Future<void> _setMonthLayout(MonthLayout layout) async {
    _monthLayout = layout;
    notifyListeners();
    await _persistPref(
      _kMonthLayout,
      (p) => p.setString(_kMonthLayout, jsonEncode(layout.toJson())),
    );
  }

  /// Un-hides everything hidden via [hideUpcoming].
  Future<void> resetHiddenUpcoming() async {
    if (_upcomingHidden.isEmpty) return;
    _upcomingHidden = {};
    notifyListeners();
    await _persistPref(
      _kUpcomingHidden,
      (p) => p.setStringList(_kUpcomingHidden, const []),
    );
  }

  /// App lock is deliberately NOT part of the backup block: it is a property
  /// of this device's enrollment. Restoring "locked" onto a device without
  /// biometrics/PIN set up would gate the app behind a prompt that can never
  /// succeed.
  Future<void> setAppLock(bool enabled) async {
    if (enabled == _appLock) return;
    _appLock = enabled;
    notifyListeners();
    await _persistPref(_kAppLock, (p) => p.setBool(_kAppLock, enabled));
  }

  Future<void> setHideIncome(bool enabled) async {
    if (enabled == _hideIncome) return;
    _hideIncome = enabled;
    notifyListeners();
    await _persistPref(_kHideIncome, (p) => p.setBool(_kHideIncome, enabled));
  }

  Future<void> setTiltGlow(bool enabled) async {
    if (enabled == _tiltGlow) return;
    _tiltGlow = enabled;
    notifyListeners();
    await _persistPref(_kTiltGlow, (p) => p.setBool(_kTiltGlow, enabled));
  }

  /// Stored even when it is the look already worn: picking the default is a
  /// choice too, and answers [lookNote]. Picked by hand, so the planets close:
  /// the page shows the look that was picked.
  Future<void> setLook(AppLook look) async {
    final changed = look != _look || _lookNote || _planetsOpen;
    _look = look;
    _lookNote = false;
    _planetsOpen = false;
    if (changed) notifyListeners();
    await _persistPref(_kLook, (p) => p.setString(_kLook, look.name));
  }

  Future<void> setWidgetChoice(WidgetChoice choice) async {
    if (choice == _widgetChoice) return;
    _widgetChoice = choice;
    notifyListeners();
    await _persistPref(
      _kWidgetChoice,
      (p) => p.setString(_kWidgetChoice, choice.name),
    );
  }

  /// Shows the planets or the map on the first tab. Classic has neither.
  void setPlanetsOpen(bool open) {
    if (open == _planetsOpen || (open && !isNewLook)) return;
    _planetsOpen = open;
    notifyListeners();
  }

  /// Nothing on screen shows it: it is read when the planets open.
  Future<void> setPlanetsBurstMonth(String month) async {
    if (month == _planetsBurstMonth) return;
    _planetsBurstMonth = month;
    await _persistPref(
      _kPlanetsBurst,
      (p) => p.setString(_kPlanetsBurst, month),
    );
  }

  Future<void> setPlanetsBurst(bool on) async {
    if (on == _planetsBurst) return;
    _planetsBurst = on;
    notifyListeners();
    await _persistPref(
      _kPlanetsBurstOn,
      (p) => p.setBool(_kPlanetsBurstOn, on),
    );
  }

  Future<void> setPlanetsRest(bool on) async {
    if (on == _planetsRest) return;
    _planetsRest = on;
    notifyListeners();
    await _persistPref(_kPlanetsRest, (p) => p.setBool(_kPlanetsRest, on));
  }

  Future<void> setPlanetsTilt(bool on) async {
    if (on == _planetsTilt) return;
    _planetsTilt = on;
    notifyListeners();
    await _persistPref(_kPlanetsTilt, (p) => p.setBool(_kPlanetsTilt, on));
  }

  /// Nothing on screen shows it until the next payment opens, so no one is
  /// told.
  Future<void> setLastAddAccount(String? id) async {
    if (id == _lastAddAccount) return;
    _lastAddAccount = id;
    await _persistPref(
      _kLastAddAccount,
      (p) => id == null
          ? p.remove(_kLastAddAccount)
          : p.setString(_kLastAddAccount, id),
    );
  }

  Future<void> setAutoImport(AutoImportFrequency frequency) async {
    if (frequency == _autoImport) return;
    _autoImport = frequency;
    notifyListeners();
    await _persistPref(
      _kAutoImport,
      (p) => p.setString(_kAutoImport, frequency.name),
    );
  }

  Future<void> setCategoryOrder(CategoryOrder order) async {
    if (order == _categoryOrder) return;
    _categoryOrder = order;
    notifyListeners();
    await _persistPref(
      _kCategoryOrder,
      (p) => p.setString(_kCategoryOrder, order.name),
    );
  }

  Future<void> setCategorySort(CategorySort sort) async {
    if (sort == _categorySort) return;
    _categorySort = sort;
    notifyListeners();
    await _persistPref(
      _kCategorySort,
      (p) => p.setString(_kCategorySort, sort.name),
    );
  }

  Future<void> setYearStart(YearStart start) async {
    if (start == _yearStart) return;
    _yearStart = start;
    notifyListeners();
    await _persistPref(
      _kYearStart,
      (p) => p.setString(_kYearStart, start.name),
    );
  }

  /// The preference block carried inside JSON backups (the 'settings' key)
  /// — the backup doc used to claim "full snapshot" while every value here
  /// was silently absent, so a fresh-device restore lost the monthly cap,
  /// alert flags, auto-import cadence and theme.
  Map<String, dynamic> toBackupMap() => {
    'themeMode': _mode.name,
    'accent': _accent.toARGB32(),
    'accentVersion': _kBackupAccentVersion,
    'autoImport': _autoImport.name,
    'monthlyBudget': _monthlyBudget,
    'budgetAlerts': _budgetAlerts,
    'alert80': _alert80,
    'alert90': _alert90,
    'alertOver': _alertOver,
    'upcomingReminders': _upcomingReminders,
    'unusualAlerts': _unusualAlerts,
    'weeklyDigest': _weeklyDigest,
    'importChecks': _importChecks,
    'priceRiseAlerts': _priceRiseAlerts,
    'hideNotificationDetails': _hideNotificationDetails,
    'upcomingHidden': _upcomingHidden.toList(),
    'hideIncome': _hideIncome,
    'dismissedPairs': _dismissedPairs.toList(),
    'ignoredGaps': _ignoredGaps.toList(),
    'categoryOrder': _categoryOrder.name,
    'categorySort': _categorySort.name,
    'yearStart': _yearStart.name,
    'palette': _palette.name,
    'dashboardLayout': _dashboardLayoutJson(),
    'aheadView': _aheadView,
    // Empty for All spending.
    'heatmapFilter': _heatmapFilter ?? '',
    // appLock is intentionally absent — see setAppLock.
    // recentSearches is per device and intentionally absent.
  };

  /// Restores [toBackupMap]'s block. Missing or wrongly-typed keys keep the
  /// current values, so backups from before the block existed apply
  /// cleanly. Persists first (including the fired-alert marker clear — see
  /// [setMonthlyBudget] for the ordering race), then notifies once.
  Future<void> applyBackupMap(Map<String, dynamic> map) async {
    _mode = ThemeMode.values.asNameMap()[map['themeMode']] ?? _mode;
    final accent = map['accent'];
    if (accent is int) _accent = Color(accent);
    _autoImport =
        AutoImportFrequency.values.asNameMap()[map['autoImport']] ??
        _autoImport;
    final cap = map['monthlyBudget'];
    if (cap is num && cap.toDouble().isFinite && cap >= 0) {
      _monthlyBudget = cap.toDouble();
    }
    if (map['budgetAlerts'] is bool) {
      _budgetAlerts = map['budgetAlerts'] as bool;
    }
    if (map['alert80'] is bool) _alert80 = map['alert80'] as bool;
    if (map['alert90'] is bool) _alert90 = map['alert90'] as bool;
    if (map['alertOver'] is bool) _alertOver = map['alertOver'] as bool;
    if (map['upcomingReminders'] is bool) {
      _upcomingReminders = map['upcomingReminders'] as bool;
    }
    if (map['unusualAlerts'] is bool) {
      _unusualAlerts = map['unusualAlerts'] as bool;
    }
    if (map['weeklyDigest'] is bool) {
      _weeklyDigest = map['weeklyDigest'] as bool;
    }
    if (map['importChecks'] is bool) {
      _importChecks = map['importChecks'] as bool;
    }
    if (map['priceRiseAlerts'] is bool) {
      _priceRiseAlerts = map['priceRiseAlerts'] as bool;
    }
    if (map['hideNotificationDetails'] is bool) {
      _hideNotificationDetails = map['hideNotificationDetails'] as bool;
    }
    if (map['upcomingHidden'] is List) {
      _upcomingHidden = {
        for (final k in map['upcomingHidden'] as List)
          if (k is String) k,
      };
    }
    if (map['hideIncome'] is bool) {
      _hideIncome = map['hideIncome'] as bool;
    }
    if (map['dismissedPairs'] is List) {
      _dismissedPairs = {
        for (final k in map['dismissedPairs'] as List)
          if (k is String) k,
      };
    }
    if (map['ignoredGaps'] is List) {
      _ignoredGaps = {
        for (final k in map['ignoredGaps'] as List)
          if (k is String) k,
      };
    }
    _categoryOrder =
        CategoryOrder.values.asNameMap()[map['categoryOrder']] ??
        _categoryOrder;
    _categorySort =
        CategorySort.values.asNameMap()[map['categorySort']] ?? _categorySort;
    _yearStart = YearStart.values.asNameMap()[map['yearStart']] ?? _yearStart;
    _palette = AppPalette.values.asNameMap()[map['palette']] ?? _palette;
    if (map['dashboardLayout'] is Map) {
      _readDashboardLayout(map['dashboardLayout']);
    }
    if (map['aheadView'] is String) {
      _aheadView = map['aheadView'] == 'calendar' ? 'calendar' : 'chart';
    }
    if (map['heatmapFilter'] case final String f) {
      _heatmapFilter = f.isEmpty ? null : f;
    }
    // A backup from before 1.23 may carry the old coral default.
    if (accent is int && map['accentVersion'] == null) {
      _accent = _migrateAccent(_accent, _palette);
    }
    await _persistPref('backup restore', (p) async {
      await p.remove(budgetAlertMonthKey(DateTime.now()));
      await p.setString(_kThemeMode, _mode.name);
      await p.setInt(_kAccent, _accent.toARGB32());
      await p.setString(_kAutoImport, _autoImport.name);
      await p.setDouble(_kMonthlyBudget, _monthlyBudget);
      await p.setBool(_kBudgetAlerts, _budgetAlerts);
      await p.setBool(_kAlert80, _alert80);
      await p.setBool(_kAlert90, _alert90);
      await p.setBool(_kAlertOver, _alertOver);
      await p.setBool(_kUpcomingReminders, _upcomingReminders);
      await p.setBool(_kUnusualAlerts, _unusualAlerts);
      await p.setBool(_kWeeklyDigest, _weeklyDigest);
      await p.setBool(_kImportChecks, _importChecks);
      await p.setBool(_kPriceRiseAlerts, _priceRiseAlerts);
      await p.setBool(_kHideNotificationDetails, _hideNotificationDetails);
      await p.setStringList(_kUpcomingHidden, _upcomingHidden.toList());
      await p.setBool(_kHideIncome, _hideIncome);
      await p.setStringList(_kDismissedPairs, _dismissedPairs.toList());
      await p.setStringList(_kIgnoredGaps, _ignoredGaps.toList());
      await p.setString(_kCategoryOrder, _categoryOrder.name);
      await p.setString(_kCategorySort, _categorySort.name);
      await p.setString(_kYearStart, _yearStart.name);
      await p.setString(_kPalette, _palette.name);
      await p.setString(_kDashboardLayout, jsonEncode(_dashboardLayoutJson()));
      await p.setString(_kAheadView, _aheadView);
      final heatmapFilter = _heatmapFilter;
      if (heatmapFilter == null) {
        await p.remove(_kHeatmapFilter);
      } else {
        await p.setString(_kHeatmapFilter, heatmapFilter);
      }
    });
    notifyListeners();
  }
}

/// The preferences a [SettingsProvider._persistPref] callback writes
/// through. The plugin reports a write it could not make (Android's commit()
/// returning false) as false, not as an exception, so each write here turns
/// false into one for _persistPref's catch, as
/// FinanceProvider._persistOrThrow does. A callback that makes several
/// writes stops at the first that fails.
class _CheckedPrefs {
  final SharedPreferences _prefs;
  const _CheckedPrefs(this._prefs);

  int? getInt(String key) => _prefs.getInt(key);

  Future<void> setBool(String key, bool value) =>
      _saved(_prefs.setBool(key, value));

  Future<void> setInt(String key, int value) =>
      _saved(_prefs.setInt(key, value));

  Future<void> setDouble(String key, double value) =>
      _saved(_prefs.setDouble(key, value));

  Future<void> setString(String key, String value) =>
      _saved(_prefs.setString(key, value));

  Future<void> setStringList(String key, List<String> value) =>
      _saved(_prefs.setStringList(key, value));

  Future<void> remove(String key) => _saved(_prefs.remove(key));

  static Future<void> _saved(Future<bool> write) async {
    if (!await write) throw StateError('A storage write failed');
  }
}
