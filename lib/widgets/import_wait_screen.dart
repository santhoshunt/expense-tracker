import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

import '../look/look_theme.dart';
import '../providers/settings_provider.dart';
import '../services/background_import.dart';
import 'glossy.dart';

/// Start-up's wait for a background import (main.dart). With none running
/// it only waits, as start-up always has. With one running it draws
/// [ImportWaitScreen] through [show] in the stored theme, then waits.
///
/// The theme is read straight from the platform store, never through
/// `SharedPreferences`: its cache fills once per isolate, and filled
/// before the headless engine finished writing it would hand the app
/// stale values, a stale ledger marker among them, which redoes the
/// storage move over the import's newer ledger. So the cache fills only
/// after the wait, in the providers, as before. Nothing is written and no
/// provider exists until this returns. Returns the wait for the app to
/// carry on, or null when there was none.
Future<ImportWait?> waitForBackgroundImport({
  void Function(Widget app) show = runApp,
}) async {
  if (!await BackgroundImportScheduler.isRunning()) {
    await BackgroundImportScheduler.awaitIdle();
    return null;
  }
  final theme = await readStartTheme();
  if (theme == null) {
    await BackgroundImportScheduler.awaitIdle();
    return null;
  }
  final wait = ImportWait(theme);
  show(ImportWaitApp(wait));
  await BackgroundImportScheduler.awaitIdle();
  return wait;
}

/// The stored theme, straight from the platform store; null when it can't
/// be read. main() also reads it before the first frame, so the app opens
/// in the look it will have once its settings load.
Future<StartTheme?> readStartTheme() async {
  try {
    // The call SharedPreferences fills its cache with, its prefix stripped
    // the same way (shared_preferences_legacy.dart).
    const prefix = 'flutter.';
    final all = await SharedPreferencesStorePlatform.instance.getAll();
    return SettingsProvider.startTheme({
      for (final e in all.entries)
        if (e.key.startsWith(prefix)) e.key.substring(prefix.length): e.value,
    });
  } catch (e) {
    debugPrint('Preferences read failed: $e');
    return null;
  }
}

/// One wait for a background import: the theme read before it, and
/// whether it has run past [slowAfter]. The screen drawn before the app
/// and the one the app draws until it loads share it, so the count does
/// not start over when one replaces the other.
class ImportWait {
  ImportWait(this.theme) {
    Timer(slowAfter, () => slow.value = true);
  }

  static const slowAfter = Duration(seconds: 10);

  final StartTheme theme;
  final ValueNotifier<bool> slow = ValueNotifier(false);
}

/// [ImportWaitScreen] alone, before the app and its providers exist,
/// themed as ExpenseTrackerApp themes itself.
class ImportWaitApp extends StatelessWidget {
  final ImportWait wait;

  const ImportWaitApp(this.wait, {super.key});

  @override
  Widget build(BuildContext context) {
    final t = wait.theme;
    return MaterialApp(
      title: 'Expense Tracker',
      debugShowCheckedModeBanner: false,
      theme: appThemeFor(t, Brightness.light),
      darkTheme: appThemeFor(t, Brightness.dark),
      themeMode: t.mode,
      home: ImportWaitScreen(wait),
    );
  }
}

/// What the app shows while a background import holds the ledger, laid
/// out like the lock screen (lock_gate.dart). Reads no provider.
class ImportWaitScreen extends StatelessWidget {
  final ImportWait wait;

  const ImportWaitScreen(this.wait, {super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    // No app bar sets the status bar here, so its icons follow the theme.
    // Status bar fields only, as AppBar sets them: the presets also paint
    // the navigation bar black, and nothing later would undo that.
    final dark = theme.brightness == Brightness.dark;
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle(
        statusBarIconBrightness: dark ? Brightness.light : Brightness.dark,
        statusBarBrightness: dark ? Brightness.dark : Brightness.light,
      ),
      child: AmbientBackground(
        child: Scaffold(
          backgroundColor: Colors.transparent,
          body: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.sms_outlined, size: 56, color: scheme.primary),
                const SizedBox(height: 16),
                Text(
                  'Importing new bank messages',
                  textAlign: TextAlign.center,
                  style: theme.textTheme.titleMedium,
                ),
                const SizedBox(height: 8),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 32),
                  child: ValueListenableBuilder<bool>(
                    valueListenable: wait.slow,
                    builder: (context, slow, _) => Text(
                      slow
                          ? 'Still working. This can take up to a minute.'
                          : 'Your transactions open when this finishes.',
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 24),
                SizedBox(
                  width: 160,
                  child: LinearProgressIndicator(
                    minHeight: 4,
                    borderRadius: BorderRadius.circular(2),
                    color: scheme.primary,
                    backgroundColor: scheme.primary.withValues(alpha: 0.24),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
