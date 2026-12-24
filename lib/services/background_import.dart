import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../providers/finance_provider.dart';
import '../providers/settings_provider.dart';
import 'budget_monitor.dart';
import 'budget_widget_service.dart';
import 'home_widgets_service.dart';
import 'import_checks.dart';
import 'low_balance_monitor.dart';
import 'notification_service.dart';
import 'price_rise_monitor.dart';
import 'sms_import_service.dart';
import 'unusual_spend_monitor.dart';
import 'upcoming_monitor.dart';

/// What woke the background import (SmsImportWorker.kt).
enum BackgroundTrigger {
  /// A new SMS arrived; runs only in [AutoImportFrequency.everySms].
  sms,

  /// The 6-hour check; runs [AutoImportFrequency.daily] and
  /// [AutoImportFrequency.weekly] when their cadence is due.
  periodic,
}

/// The review notification appears once more rows than this wait.
const int kReviewNotifyThreshold = 5;

/// How long an SMS run that changed nothing may skip the widget syncs and
/// the alert checks after the last run that did them. Three hours: half
/// the 6-hour periodic check, so on a quiet day the widgets and the
/// date-driven alerts lag by no more than a periodic run would, while a
/// burst of one-time passwords and promotions, each of which wakes Every
/// SMS, costs one full pass instead of one each. A new calendar day always
/// runs them, so a bill that comes due today alerts on the day's first SMS.
const Duration kQuietSmsFullCheckEvery = Duration(hours: 3);

/// When a run last synced the widgets and ran the alert checks with no
/// error in any of them, in milliseconds since the epoch. Read only by
/// [runBackgroundImport].
const String kLastFullCheckKey = 'background_full_check_at_v1';

/// The native side of background import: WorkManager scheduling, the SMS
/// receiver switch, and the hand-off between the app's engine and the
/// headless one. Only one Dart isolate may hold the ledger at a time
/// (FinanceProvider rewrites the whole store from memory), so the app's
/// [awaitIdle] waits for a headless run to finish before anything loads.
class BackgroundImportScheduler {
  static const channel = MethodChannel('expense_tracker/background');

  static bool get _android =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  /// Runs an import in the app's own engine when the worker finds it alive.
  /// Home sets it while mounted; null answers "busy" and the worker retries.
  static Future<BackgroundImportResult?> Function(BackgroundTrigger trigger)?
  runImportHandler;

  static bool _listening = false;

  /// Answers the worker's `runImport` calls on the app's engine.
  static void listen() {
    if (_listening || !_android) return;
    _listening = true;
    channel.setMethodCallHandler((call) async {
      if (call.method != 'runImport') return null;
      final handler = runImportHandler;
      if (handler == null) return 'busy';
      final result = await handler(triggerOf(call.arguments));
      if (result == null) return 'busy';
      return result.ok ? result.imported : 'failed';
    });
  }

  /// 'sms' and 'notif' (an alert captured from a notification) both run
  /// as an SMS arrival.
  static BackgroundTrigger triggerOf(Object? name) =>
      name == 'sms' || name == 'notif'
      ? BackgroundTrigger.sms
      : BackgroundTrigger.periodic;

  /// Books or cancels the periodic check and switches the SMS receiver on
  /// or off to match [mode]. Safe to repeat; runs on start and on change.
  static Future<void> apply(AutoImportFrequency mode) async {
    if (!_android) return;
    try {
      await channel.invokeMethod<void>('configure', {'mode': mode.name});
    } on MissingPluginException {
      // Tests and the headless engine have no scheduler.
    } on PlatformException catch (e) {
      debugPrint('Background import configure failed: $e');
    }
  }

  /// Asks for the Receive SMS permission Every SMS needs (Read SMS rides
  /// along). True when both are granted.
  static Future<bool> requestReceiveSms() async {
    if (!_android) return false;
    try {
      return await channel.invokeMethod<bool>('requestReceiveSms') ?? false;
    } on MissingPluginException {
      return false;
    }
  }

  /// Whether a headless run holds the ledger now. False on any doubt, no
  /// answer within 5 seconds included: start-up then waits in [awaitIdle]
  /// all the same, only without its wait screen.
  static Future<bool> isRunning() async {
    if (!_android) return false;
    try {
      return await channel
              .invokeMethod<bool>('importRunning')
              .timeout(const Duration(seconds: 5)) ??
          false;
    } catch (e) {
      debugPrint('importRunning: $e');
      return false;
    }
  }

  /// Returns once no headless run holds the ledger. The native side gives
  /// up after a minute, so a stuck run cannot keep the app from opening.
  static Future<void> awaitIdle() async {
    if (!_android) return;
    try {
      await channel
          .invokeMethod<void>('awaitIdle')
          .timeout(const Duration(seconds: 70));
    } catch (e) {
      debugPrint('awaitIdle: $e');
    }
  }

  /// The headless engine asks which trigger started it.
  static Future<BackgroundTrigger> takeTrigger() async {
    try {
      return triggerOf(await channel.invokeMethod<String>('takeTrigger'));
    } catch (_) {
      return BackgroundTrigger.periodic;
    }
  }

  /// The headless engine reports back, so the worker can finish. [ok] false
  /// (the ledger did not load, or the import threw) keeps the alerts queued
  /// behind this run from counting as read.
  static Future<void> finished(int imported, {required bool ok}) async {
    try {
      await channel.invokeMethod<void>('finished', {
        'imported': imported,
        'ok': ok,
      });
    } catch (e) {
      debugPrint('Background import finish failed: $e');
    }
  }
}

/// One background import: the SMS inbox and captured notifications into the
/// ledger, as the Auto-import setting allows for [trigger]. Sure rows count
/// at once; the rest wait pending in review. [syncWidgets] refreshes the
/// home-screen widgets (the headless engine has no Home screen listening
/// for changes); [notify] posts or
/// clears the review notification. Never throws: [BackgroundImportResult.ok]
/// is false when the import failed part-way.
///
/// An SMS run that changed nothing (a one-time password or a promotion)
/// skips the widget syncs and the alert checks while the last run that did
/// them is from today and under [kQuietSmsFullCheckEvery] old. [now] is
/// the tests' clock.
Future<BackgroundImportResult> runBackgroundImport(
  FinanceProvider finance,
  SettingsProvider settings,
  BackgroundTrigger trigger, {
  required SmsImportService import,
  bool syncWidgets = false,
  bool notify = true,
  bool postReminders = true,
  bool checkAlerts = true,
  NotificationService? notifications,
  DateTime? now,
}) async {
  final at = now ?? DateTime.now();
  // Every change to the ledger, reminder entries and Keep taps included,
  // replaces the revision.
  final revisionBefore = finance.revision;
  var imported = 0;
  // Of [imported], the rows that wait in review rather than counted at once.
  var toReview = 0;
  var ok = true;
  final mode = settings.autoImport;
  final runs = switch (trigger) {
    BackgroundTrigger.sms => mode == AutoImportFrequency.everySms,
    BackgroundTrigger.periodic =>
      mode == AutoImportFrequency.daily || mode == AutoImportFrequency.weekly,
  };
  // Keep taps from payment-to-check notes land first, so the import's
  // guesses learn from them.
  try {
    await ImportChecks.applyKept(finance);
  } catch (e) {
    debugPrint('Applying Keep taps failed: $e');
  }
  final checksBefore = ImportChecks.checkIds(finance);
  if (runs) {
    try {
      final drained = await import.drainNotifications(finance);
      imported += drained;
      toReview += drained == 0 ? 0 : drained - import.lastDrainCounted;
      final run = await import.maybeAutoRun(finance, mode);
      imported += run?.imported ?? 0;
      toReview += run?.toReview ?? 0;
    } catch (e) {
      ok = false;
      debugPrint('Background import failed: $e');
    }
  }
  // Add it for me reminders due while the app was shut, before the widgets
  // read the totals. Not over a ledger that failed to load. The app's own
  // engine passes [postReminders] false and adds them itself, with the toast
  // that offers Remove.
  if (postReminders && finance.loadWarnings.isEmpty) {
    try {
      await finance.postDueReminders(at);
    } catch (e) {
      // The import itself still ran; the next open retries these.
      debugPrint('Background reminder entries failed: $e');
    }
    // Card EMI bills' interest, fee and GST, on the same terms, and on
    // their own: one failing never stops the other.
    try {
      await finance.postDueEmiCharges(at);
    } catch (e) {
      debugPrint('Background card EMI charges failed: $e');
    }
  }
  final full = await _fullPassDue(
    trigger,
    changed: imported > 0 || !identical(revisionBefore, finance.revision),
    at: at,
  );
  // Whether every widget sync and alert check this run made finished
  // without an error. Only such a pass is recorded as the last full one: a
  // failed one is retried on the next SMS, as every SMS did before the skip.
  var clean = true;
  if (syncWidgets && full) {
    try {
      // Headless: under the System theme the widgets keep the brightness
      // the app last drew them in, not this engine's default of light.
      await BudgetWidgetService(headless: true).sync(finance, settings);
      await HomeWidgetsService(headless: true).sync(finance, settings);
    } catch (e) {
      clean = false;
      debugPrint('Background widget sync failed: $e');
    }
  }
  if (notify) {
    // Only new rows that wait in review post it: a swiped-away note stays
    // away until then, and rows that counted at once ask for no review.
    await ReviewNotifier.sync(finance.pendingCount, allowPost: toReview > 0);
    // Rows that counted at once with a guess or as To sort get their own
    // note with Keep and Change.
    if (settings.importChecks) {
      try {
        await ImportChecks.post(
          finance,
          checksBefore,
          hideDetails: settings.hideNotificationDetails,
          notifications: notifications,
        );
      } catch (e) {
        debugPrint('Payments to check notes failed: $e');
      }
    }
  }
  // Bills come due and imports push budgets over with the app shut: until
  // v1.39.1 these alerts waited for the next open. Each monitor remembers
  // what it sent, so opening the app later never repeats one. The app's
  // own engine passes [checkAlerts] false and runs its own monitors.
  if (checkAlerts && full) {
    final allChecked = await runAlertChecks(
      finance,
      settings,
      notifications: notifications,
    );
    clean = clean && allChecked;
  }
  if (full && clean && (syncWidgets || checkAlerts)) {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(kLastFullCheckKey, at.millisecondsSinceEpoch);
    } catch (e) {
      debugPrint('Recording the full check failed: $e');
    }
  }
  return (imported: imported, ok: ok);
}

/// Whether this run syncs the widgets and checks the alerts: always, but
/// for an SMS run that [changed] nothing while the last full pass is from
/// [at]'s day and less than [kQuietSmsFullCheckEvery] before it.
Future<bool> _fullPassDue(
  BackgroundTrigger trigger, {
  required bool changed,
  required DateTime at,
}) async {
  if (trigger != BackgroundTrigger.sms || changed) return true;
  try {
    final prefs = await SharedPreferences.getInstance();
    final ms = prefs.getInt(kLastFullCheckKey);
    if (ms == null) return true;
    final last = DateTime.fromMillisecondsSinceEpoch(ms);
    final sameDay =
        last.year == at.year && last.month == at.month && last.day == at.day;
    return !sameDay ||
        at.isBefore(last) ||
        at.difference(last) >= kQuietSmsFullCheckEvery;
  } catch (_) {
    return true;
  }
}

/// Budget, unusual spending, payment-due, price-rise and low balance checks,
/// for an engine with no Home screen to run them. One failing never stops the others.
/// [notifications] is the tests' stand-in for the plugin. Returns whether
/// every check finished without an error; a check whose setting is off
/// returns at once, which counts as finished.
Future<bool> runAlertChecks(
  FinanceProvider finance,
  SettingsProvider settings, {
  NotificationService? notifications,
}) async {
  final checks = <(String, Future<void> Function())>[
    (
      'Budget',
      () =>
          BudgetMonitor(notifications: notifications).check(finance, settings),
    ),
    (
      'Unusual spending',
      () => UnusualSpendMonitor(
        notifications: notifications,
      ).check(finance, settings),
    ),
    (
      'Upcoming',
      () => UpcomingMonitor(
        notifications: notifications,
      ).check(finance, settings),
    ),
    (
      'Price rise',
      () => PriceRiseMonitor(
        notifications: notifications,
      ).check(finance, settings),
    ),
    (
      'Low balance',
      () => LowBalanceMonitor(
        notifications: notifications,
      ).check(finance, settings),
    ),
  ];
  var allChecked = true;
  for (final (name, run) in checks) {
    // Low balance knows which load failures matter to it; the rest wait
    // until everything loads.
    if (name != 'Low balance' && finance.loadWarnings.isNotEmpty) continue;
    try {
      await run();
    } catch (e) {
      allChecked = false;
      debugPrint('Background $name check failed: $e');
    }
  }
  return allChecked;
}

/// What one background import did.
typedef BackgroundImportResult = ({int imported, bool ok});

/// Keeps the "transactions to review" notification in step with the queue:
/// shown above [kReviewNotifyThreshold] when [allowPost], cleared at or
/// below it. The app passes allowPost false, so reviewing rows clears it
/// (or updates the count on one this isolate showed) but opening the app
/// never posts it.
abstract final class ReviewNotifier {
  /// What this isolate last told the plugin; null until the first call.
  static bool? _shown;
  static int? _shownCount;

  static Future<void> sync(int pending, {required bool allowPost}) async {
    try {
      if (pending > kReviewNotifyThreshold) {
        if (!allowPost && _shown != true) return;
        if (pending == _shownCount && _shown == true) return;
        await NotificationService.instance.showReview(pending);
        _shown = true;
        _shownCount = pending;
      } else if (_shown != false) {
        await NotificationService.instance.cancelReview();
        _shown = false;
      }
    } catch (e) {
      debugPrint('Review notification failed: $e');
    }
  }

  @visibleForTesting
  static void resetForTest() {
    _shown = null;
    _shownCount = null;
  }
}
