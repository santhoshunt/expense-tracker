import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:expense_tracker/look/look_theme.dart';
import 'package:expense_tracker/look/map_month.dart';
import 'package:expense_tracker/look/new_look_note.dart';
import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/providers/settings_provider.dart';
import 'package:expense_tracker/screens/dashboard_screen.dart';
import 'package:expense_tracker/screens/home_screen.dart';
import 'package:expense_tracker/services/drive_backup_service.dart';
import 'package:expense_tracker/services/launch_actions.dart';
import 'package:expense_tracker/widgets/lock_gate.dart';

/// The look the app ships with, without the stand-in that keeps the other
/// tests on Classic, and the one note about it.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SettingsProvider.lookForTest = null;
    SharedPreferences.setMockInitialValues({});
    setCustomCategories(const []);
    setBuiltinOverrides(const {});
    LaunchActions.instance.resetForTest();
    appLocked.value = false;
  });
  tearDown(() {
    SettingsProvider.lookForTest = AppLook.classic;
    LaunchActions.instance.resetForTest();
    appLocked.value = true;
  });

  // Written by every version since 1.23 on its first load.
  const ranBefore = {'accent_azure_migrated_v1': true};

  Future<SettingsProvider> load([Map<String, Object>? prefs]) async {
    if (prefs != null) SharedPreferences.setMockInitialValues(prefs);
    final s = SettingsProvider();
    await s.load();
    return s;
  }

  test('New, before, during and after the load', () async {
    expect(SettingsProvider().look, AppLook.map);
    for (final (stored, look) in [
      (null, AppLook.map),
      ('neon', AppLook.map),
      (3, AppLook.map),
      ('map', AppLook.map),
      ('classic', AppLook.classic),
    ]) {
      final prefs = <String, Object>{'look_v1': ?stored};
      expect((await load(prefs)).look, look, reason: '$stored');
      expect(SettingsProvider.startTheme(prefs).look, look, reason: '$stored');
    }
  });

  group('the note is owed', () {
    test('after an update, until a look is picked', () async {
      expect((await load({...ranBefore})).lookNote, isTrue);
      // As often as the app starts, a background start among them.
      expect((await load()).lookNote, isTrue);
      final s = await load();
      await s.setLook(AppLook.map);
      expect(s.lookNote, isFalse);
      final again = await load();
      expect((again.look, again.lookNote), (AppLook.map, false));
    });

    test('not on a fresh install, nor on its next start', () async {
      // The ledger loads at the same time and may write first.
      expect((await load({'transactions_v1': '[]'})).lookNote, isFalse);
      expect((await load()).lookNote, isFalse);
    });

    test('not to someone who chose', () async {
      for (final look in AppLook.values) {
        final s = await load({...ranBefore, 'look_v1': look.name});
        expect((s.look, s.lookNote), (look, false));
      }
    });

    test('by this phone alone: no backup has it', () async {
      final s = await load({...ranBefore});
      final backup = jsonEncode(s.toBackupMap());
      expect(backup, isNot(contains('look')));
      await s.setLook(AppLook.classic);
      expect(jsonEncode(s.toBackupMap()), backup);
    });
  });

  late SettingsProvider settings;

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> pumpHome(
    WidgetTester tester,
    Map<String, Object> prefs, {
    Size size = const Size(390, 844),
    double text = 1,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = text;
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    settings = await load(prefs);
    final finance = FinanceProvider();
    await finance.load();
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: finance),
          ChangeNotifierProvider.value(value: settings),
          Provider<DriveBackupService>(create: (_) => DriveBackupService()),
        ],
        child: Consumer<SettingsProvider>(
          builder: (_, s, _) => MaterialApp(
            theme: appThemeFor(s.theme, Brightness.light),
            darkTheme: appThemeFor(s.theme, Brightness.dark),
            themeMode: s.mode,
            home: const HomeScreen(),
          ),
        ),
      ),
    );
  }

  final map = find.byType(MapMonth);
  final note = find.byType(NewLookNote);
  final dashboard = find.byType(DashboardScreen, skipOffstage: false);

  testWidgets('a fresh install opens on the map, with no note', (tester) async {
    await pumpHome(tester, {});
    // The first frame too: no look flashes before it.
    expect(map, findsOneWidget);
    expect(dashboard, findsNothing);
    await settle(tester);
    expect(note, findsNothing);
  });

  testWidgets('a stored Classic stays Classic', (tester) async {
    await pumpHome(tester, {...ranBefore, 'look_v1': 'classic'});
    expect(dashboard, findsOneWidget);
    expect(find.byType(MapMonth, skipOffstage: false), findsNothing);
    await settle(tester);
    expect(note, findsNothing);
  });

  testWidgets('Keep it answers the note for good', (tester) async {
    await pumpHome(tester, {...ranBefore});
    await settle(tester);
    expect(note, findsOneWidget);
    await tester.tap(find.text('Keep it'));
    await settle(tester);
    expect(note, findsNothing);
    expect(map, findsOneWidget);
    expect((await SharedPreferences.getInstance()).getString('look_v1'), 'map');
  });

  testWidgets('Back to Classic goes back, and says where New is', (
    tester,
  ) async {
    await pumpHome(tester, {...ranBefore});
    await settle(tester);
    await tester.tap(find.text('Back to Classic'));
    await settle(tester);
    expect(dashboard, findsOneWidget);
    expect(find.byType(MapMonth, skipOffstage: false), findsNothing);
    expect(
      find.text('Classic is back. Map is in Settings, Appearance, Look.'),
      findsOneWidget,
    );
    expect(
      (await SharedPreferences.getInstance()).getString('look_v1'),
      'classic',
    );
    await tester.runAsync(() => settings.setLook(AppLook.map));
    await settle(tester);
    expect(map, findsOneWidget);
    expect(note, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the note fits a narrow phone with large text', (tester) async {
    await pumpHome(tester, {...ranBefore}, size: const Size(320, 640), text: 2);
    await settle(tester);
    for (final b in ['Keep it', 'Back to Classic']) {
      await tester.ensureVisible(find.text(b));
      await settle(tester);
      expect(find.text(b).hitTestable(), findsOneWidget);
    }
    expect(tester.takeException(), isNull);
  });
}
