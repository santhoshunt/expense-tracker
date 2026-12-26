import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'look/look_colors.dart' show LookColors;
import 'look/look_parts.dart' show HoldTapsOnClose;
import 'look/look_theme.dart';
import 'look/space_paint.dart' show SpacePictures;
import 'providers/finance_provider.dart';
import 'providers/settings_provider.dart';
import 'screens/home_screen.dart';
import 'services/background_import.dart';
import 'services/drive_backup_service.dart';
import 'services/launch_actions.dart';
import 'services/notification_service.dart';
import 'services/sms_import_service.dart';
import 'widgets/glossy.dart' show AmbientBackground;
import 'widgets/glow_tilt.dart';
import 'widgets/import_wait_screen.dart';
import 'widgets/keyboard_unfocus.dart';
import 'widgets/lock_gate.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Log-and-continue for anything unhandled. Without the platform hook, a
  // single stray async error (a platform channel hiccup, an isolate death)
  // takes the whole app down; with it, the failure is logged and the UI
  // stays up — the data-layer guards surface anything that matters.
  FlutterError.onError = FlutterError.presentError;
  PlatformDispatcher.instance.onError = (error, stack) {
    debugPrint('Unhandled: $error\n$stack');
    return true;
  };
  // A background import running in a headless engine holds the ledger
  // until it finishes; loading it here at the same time would let the two
  // overwrite each other's writes.
  final importWait = await waitForBackgroundImport();
  BackgroundImportScheduler.listen();
  // Prepare the local-notifications channel up front; permission is requested
  // later, from Settings, when the user enables budget alerts. Best-effort:
  // a platform failure here must not stop the app from launching at all.
  try {
    await NotificationService.instance.init();
  } catch (e) {
    debugPrint('Notification init failed: $e');
  }
  // A shortcut, the Quick Settings tile or a notification tap may have
  // started the app; Home runs the action once it is loaded and unlocked.
  await LaunchActions.instance.init(
    coldNotificationPayload: NotificationService.instance.launchPayload,
  );
  final startTheme = importWait?.theme ?? await readStartTheme();
  await readSpaceFirst(startTheme, SpacePictures.instance.read);
  runApp(ExpenseTrackerApp(importWait: importWait, startTheme: startTheme));
}

/// In space the pictures of the sky are read before the first frame, so that no
/// page shows without them. For a second at most: slow ones appear when they
/// are there, and without any the app starts just the same.
@visibleForTesting
Future<void> readSpaceFirst(
  StartTheme? start,
  Future<void> Function() read,
) async {
  if (start?.look != AppLook.space) return;
  try {
    await read().timeout(const Duration(seconds: 1));
  } catch (e) {
    debugPrint('Started without the sky: $e');
  }
}

/// The headless engine's entry point (SmsImportWorker.kt): loads the
/// ledger, runs one background import, refreshes the widgets, reports back.
/// Never draws anything.
@pragma('vm:entry-point')
Future<void> backgroundImportMain() async {
  WidgetsFlutterBinding.ensureInitialized();
  var imported = 0;
  var ok = false;
  try {
    try {
      await NotificationService.instance.init();
    } catch (e) {
      debugPrint('Notification init failed: $e');
    }
    final trigger = await BackgroundImportScheduler.takeTrigger();
    final finance = FinanceProvider();
    await finance.load();
    final settings = SettingsProvider();
    await settings.load();
    // A ledger that did not load cleanly must not be saved over by an
    // import nobody is watching; the app shows its warning on the next open.
    if (finance.loadWarnings.isNotEmpty) {
      debugPrint('Background import skipped: ${finance.loadWarnings}');
      await BackgroundImportScheduler.finished(0, ok: false);
      return;
    }
    final result = await runBackgroundImport(
      finance,
      settings,
      trigger,
      import: SmsImportService(),
      syncWidgets: true,
    );
    imported = result.imported;
    ok = result.ok;
  } catch (e) {
    debugPrint('Background import failed: $e');
  }
  await BackgroundImportScheduler.finished(imported, ok: ok);
}

/// Mode and accent changes cross-fade instead of snapping. The planets come at
/// once: every page would rebuild for 400 ms while they load.
Duration themeChangeTime(SettingsProvider settings) =>
    settings.planetsOpen ? Duration.zero : const Duration(milliseconds: 400);

class ExpenseTrackerApp extends StatelessWidget {
  /// Set when the app opened during a background import: its theme stands
  /// in until settings load, so the wait screen does not change colour,
  /// and [_Root] keeps showing that screen until the app has loaded.
  final ImportWait? importWait;

  /// The stored theme, read before the first frame; it stands in the same
  /// way on every other start, so no other look or mode shows first.
  final StartTheme? startTheme;

  const ExpenseTrackerApp({super.key, this.importWait, this.startTheme});

  StartTheme _theme(SettingsProvider s) =>
      s.loaded ? s.theme : importWait?.theme ?? startTheme ?? s.theme;

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => FinanceProvider()..load()),
        ChangeNotifierProvider(create: (_) => SettingsProvider()..load()),
        // One shared instance: Home triggers the scheduled upload and the
        // cloud import; Settings owns connect/frequency/status.
        Provider<DriveBackupService>(create: (_) => DriveBackupService()),
      ],
      child: Consumer<SettingsProvider>(
        builder: (context, settings, _) => MaterialApp(
          title: 'Expense Tracker',
          debugShowCheckedModeBanner: false,
          theme: appThemeFor(_theme(settings), Brightness.light),
          darkTheme: appThemeFor(_theme(settings), Brightness.dark),
          themeMode: _theme(settings).mode,
          navigatorObservers: [HoldTapsOnClose()],
          themeAnimationDuration: themeChangeTime(settings),
          themeAnimationCurve: Curves.easeOutCubic,
          // App-wide: kill the stray selection handle left behind when the
          // keyboard is minimized with the system gesture (field keeps focus,
          // handle keeps painting — see UnfocusOnKeyboardDismiss).
          // The lock gate wraps the Navigator, so its screen covers every
          // route (pages, sheets, dialogs, tooltips), not just the home page.
          // The glow's tilt sits inside it: locked, its sensor stops.
          builder: (context, child) => UnfocusOnKeyboardDismiss(
            child: LockGate(child: GlowTilt(child: child ?? const SizedBox())),
          ),
          home: _Root(importWait),
        ),
      ),
    );
  }
}

class _Root extends StatelessWidget {
  final ImportWait? importWait;

  const _Root(this.importWait);

  @override
  Widget build(BuildContext context) {
    final loaded =
        context.select<FinanceProvider, bool>((f) => f.loaded) &&
        context.select<SettingsProvider, bool>((s) => s.loaded);
    if (!loaded) {
      final wait = importWait;
      if (wait != null) return ImportWaitScreen(wait);
      const spinner = Center(child: CircularProgressIndicator());
      // The sky, as behind every page in space; the other looks as they were.
      return LookColors.of(context).isSpace
          ? const AmbientBackground(
              child: Scaffold(
                backgroundColor: Colors.transparent,
                body: spinner,
              ),
            )
          : const Scaffold(body: spinner);
    }
    return const HomeScreen();
  }
}
