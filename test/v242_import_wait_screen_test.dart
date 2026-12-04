import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:expense_tracker/main.dart' show ExpenseTrackerApp;
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/providers/settings_provider.dart';
import 'package:expense_tracker/services/background_import.dart';
import 'package:expense_tracker/services/ledger_store.dart';
import 'package:expense_tracker/utils/app_palettes.dart';
import 'package:expense_tracker/utils/app_theme.dart';
import 'package:expense_tracker/utils/figma_palette.dart';
import 'package:expense_tracker/widgets/import_wait_screen.dart';
import 'package:expense_tracker/widgets/lock_gate.dart';

import 'ledger_test_files.dart';

const _title = 'Importing new bank messages';
const _line = 'Your transactions open when this finishes.';
const _slowLine = 'Still working. This can take up to a minute.';
const _green = Color(0xFF2E9E6B);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const channel = BackgroundImportScheduler.channel;

  tearDown(() => appLocked.value = true);

  /// Keeps FinanceProvider loading for good, so the app stays on its
  /// loading screen and never reaches Home.
  void holdLedger() {
    final never = Completer<LedgerFiles>();
    FinanceProvider.ledgerFiles = (_) => never.future;
    addTearDown(useTestLedgerFiles);
  }

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 5; i++) {
      await tester.pump();
    }
  }

  group('the wait screen draws in the stored theme', () {
    /// Runs start-up's wait over [stored] with an import running, draws
    /// what it shows, checks it, then lets the import end.
    Future<void> check(
      WidgetTester tester,
      Map<String, Object> stored, {
      required Brightness brightness,
      required Color accent,
      AppPalette palette = AppPalette.standard,
      Brightness? platform,
    }) async {
      if (platform != null) {
        tester.platformDispatcher.platformBrightnessTestValue = platform;
        addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
      }
      SharedPreferences.setMockInitialValues(stored);
      final idle = Completer<void>();
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'importRunning') return true;
        if (call.method == 'awaitIdle') await idle.future;
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      Widget? shown;
      var done = false;
      unawaited(
        waitForBackgroundImport(
          show: (w) => shown = w,
        ).then((_) => done = true),
      );
      await settle(tester);
      await tester.pumpWidget(shown!);

      final theme = Theme.of(tester.element(find.text(_title)));
      final expected = buildAppTheme(
        brightness: brightness,
        accent: accent,
        palette: palette,
      );
      expect(theme.brightness, brightness);
      expect(theme.colorScheme.primary, accent);
      expect(theme.scaffoldBackgroundColor, expected.scaffoldBackgroundColor);
      expect(
        tester.widget<Icon>(find.byIcon(Icons.sms_outlined)).color,
        accent,
      );
      expect(find.text(_line), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      final bar = tester
          .widget<AnnotatedRegion<SystemUiOverlayStyle>>(
            find.byType(AnnotatedRegion<SystemUiOverlayStyle>).first,
          )
          .value;
      expect(
        bar.statusBarIconBrightness,
        brightness == Brightness.dark ? Brightness.light : Brightness.dark,
        reason: 'status bar icons contrast with the background',
      );
      expect(
        bar.systemNavigationBarColor,
        isNull,
        reason: 'the navigation bar is left as the app sets it',
      );

      idle.complete();
      await settle(tester);
      expect(done, isTrue);
      await tester.pump(ImportWait.slowAfter);
    }

    testWidgets('light mode', (tester) async {
      await check(
        tester,
        {'theme_mode_v1': 'light'},
        brightness: Brightness.light,
        accent: FigmaPalette.defaultAccent,
      );
    });

    testWidgets('dark mode, the default with nothing stored', (tester) async {
      await check(
        tester,
        {},
        brightness: Brightness.dark,
        accent: FigmaPalette.defaultAccent,
      );
    });

    testWidgets('system mode on a light phone', (tester) async {
      await check(
        tester,
        {'theme_mode_v1': 'system', 'palette_v1': 'nord'},
        brightness: Brightness.light,
        accent: FigmaPalette.defaultAccent,
        platform: Brightness.light,
      );
    });

    testWidgets('system mode on a dark phone', (tester) async {
      await check(
        tester,
        {'theme_mode_v1': 'system'},
        brightness: Brightness.dark,
        accent: FigmaPalette.defaultAccent,
        platform: Brightness.dark,
      );
    });

    testWidgets('a chosen accent on a non-default dark palette', (
      tester,
    ) async {
      await check(
        tester,
        {
          'theme_mode_v1': 'dark',
          'accent_color_v1': _green.toARGB32(),
          'palette_v1': 'nord',
        },
        brightness: Brightness.dark,
        accent: _green,
        palette: AppPalette.nord,
      );
    });

    testWidgets('the old coral default not yet moved draws as azure, as '
        'load will store it', (tester) async {
      await check(
        tester,
        {'accent_color_v1': FigmaPalette.primary.toARGB32()},
        brightness: Brightness.dark,
        accent: FigmaPalette.defaultAccent,
      );
    });
  });

  testWidgets('the line under the title changes after 10 seconds on screen', (
    tester,
  ) async {
    final wait = ImportWait(SettingsProvider.startTheme({}));
    await tester.pumpWidget(ImportWaitApp(wait));
    await tester.pump(const Duration(milliseconds: 9900));
    expect(find.text(_line), findsOneWidget);
    expect(find.text(_slowLine), findsNothing);
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text(_line), findsNothing);
    expect(find.text(_slowLine), findsOneWidget);
    expect(find.text(_title), findsOneWidget);
  });

  testWidgets('after the wait the app keeps the stored theme and the wait '
      'screen until it loads, and the 10 seconds do not start over', (
    tester,
  ) async {
    final stored = <String, Object>{
      'theme_mode_v1': 'light',
      'accent_color_v1': _green.toARGB32(),
    };
    SharedPreferences.setMockInitialValues(stored);
    final wait = ImportWait(SettingsProvider.startTheme(stored));
    await tester.pumpWidget(ImportWaitApp(wait));
    await tester.pump(const Duration(seconds: 6));

    holdLedger();
    await tester.pumpWidget(ExpenseTrackerApp(importWait: wait));
    // The first frame, before SettingsProvider has loaded: the stored theme,
    // not the provider's dark default.
    var app = tester.widget<MaterialApp>(find.byType(MaterialApp));
    expect(app.themeMode, ThemeMode.light);
    expect(app.theme!.colorScheme.primary, _green);
    expect(find.byType(ImportWaitScreen), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.text(_line), findsOneWidget);

    await tester.pump(const Duration(seconds: 3));
    // Settings have loaded by now; the ledger has not.
    app = tester.widget<MaterialApp>(find.byType(MaterialApp));
    expect(app.themeMode, ThemeMode.light);
    expect(app.theme!.colorScheme.primary, _green);
    expect(find.text(_line), findsOneWidget, reason: '9 s on screen');

    await tester.pump(const Duration(seconds: 2));
    expect(find.text(_slowLine), findsOneWidget, reason: '11 s on screen');
    expect(
      Theme.of(tester.element(find.text(_title))).brightness,
      Brightness.light,
    );
  });

  testWidgets('after the wait the first frame of the app already has the '
      'stored dark palette, not the default one', (tester) async {
    final stored = <String, Object>{
      'theme_mode_v1': 'dark',
      'palette_v1': AppPalette.nord.name,
    };
    SharedPreferences.setMockInitialValues(stored);
    final wait = ImportWait(SettingsProvider.startTheme(stored));
    holdLedger();
    await tester.pumpWidget(ExpenseTrackerApp(importWait: wait));
    final nord = buildAppTheme(
      brightness: Brightness.dark,
      accent: FigmaPalette.defaultAccent,
      palette: AppPalette.nord,
    ).scaffoldBackgroundColor;
    expect(
      nord,
      isNot(
        buildAppTheme(
          brightness: Brightness.dark,
          accent: FigmaPalette.defaultAccent,
        ).scaffoldBackgroundColor,
      ),
      reason: 'the two palettes must differ for this test to mean anything',
    );
    final app = tester.widget<MaterialApp>(find.byType(MaterialApp));
    expect(app.darkTheme!.scaffoldBackgroundColor, nord);
    expect(
      Theme.of(tester.element(find.text(_title))).scaffoldBackgroundColor,
      nord,
    );
    await tester.pump(ImportWait.slowAfter);
  });

  testWidgets('not running: the app starts as before, the spinner and the '
      "provider's theme until settings load", (tester) async {
    SharedPreferences.setMockInitialValues({
      'theme_mode_v1': 'light',
      'accent_color_v1': _green.toARGB32(),
    });
    holdLedger();
    await tester.pumpWidget(const ExpenseTrackerApp());
    var app = tester.widget<MaterialApp>(find.byType(MaterialApp));
    expect(app.themeMode, ThemeMode.dark, reason: "the provider's default");
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.byType(ImportWaitScreen), findsNothing);

    await tester.pump(const Duration(seconds: 1));
    app = tester.widget<MaterialApp>(find.byType(MaterialApp));
    expect(app.themeMode, ThemeMode.light);
    expect(app.theme!.colorScheme.primary, _green);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.byType(ImportWaitScreen), findsNothing);
  });
}
