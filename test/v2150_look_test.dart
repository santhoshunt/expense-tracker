import 'dart:convert';

import 'package:expense_tracker/look/look_colors.dart';
import 'package:expense_tracker/look/look_parts.dart';
import 'package:expense_tracker/look/look_theme.dart';
import 'package:expense_tracker/look/map_month.dart';
import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/providers/settings_provider.dart';
import 'package:expense_tracker/screens/home_screen.dart';
import 'package:expense_tracker/screens/settings_screen.dart';
import 'package:expense_tracker/services/drive_backup_service.dart';
import 'package:expense_tracker/services/launch_actions.dart';
import 'package:expense_tracker/utils/app_palettes.dart';
import 'package:expense_tracker/widgets/lock_gate.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// v2.15.0: space as the third look, and the planets as a face of the first
/// tab that nothing stores.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    setCustomCategories(const []);
    setBuiltinOverrides(const {});
    LaunchActions.instance.resetForTest();
    appLocked.value = false;
  });
  tearDown(() {
    LaunchActions.instance.resetForTest();
    appLocked.value = true;
    SettingsProvider.lookForTest = AppLook.classic;
  });

  Future<SettingsProvider> loaded([
    Map<String, Object> prefs = const {},
  ]) async {
    SharedPreferences.setMockInitialValues(prefs);
    final s = SettingsProvider();
    await s.load();
    return s;
  }

  group('the setting', () {
    test('space is stored by its name, and anything else means Map', () async {
      SettingsProvider.lookForTest = null;
      for (final (stored, look) in [
        ('space', AppLook.space),
        ('planets', AppLook.map),
        (7, AppLook.map),
      ]) {
        final s = await loaded({'look_v1': stored});
        expect(s.look, look, reason: '$stored');
        // The first frame, before the load, has the same look.
        expect(SettingsProvider.startTheme({'look_v1': stored}).look, look);
      }
      final s = await loaded();
      await s.setLook(AppLook.space);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('look_v1'), 'space');
      expect(s.isNewLook, isTrue);
    });

    test('the planets open in memory only, and dress the app', () async {
      final s = await loaded({'look_v1': 'map'});
      final prefs = await SharedPreferences.getInstance();
      final before = {for (final k in prefs.getKeys()) k: prefs.get(k)};
      var told = 0;
      s.addListener(() => told++);
      expect((s.planetsOpen, s.dress), (false, AppLook.map));
      s.setPlanetsOpen(true);
      s.setPlanetsOpen(true);
      expect(told, 1);
      expect(
        (s.look, s.dress, s.theme.look),
        (AppLook.map, AppLook.space, AppLook.space),
      );
      expect({for (final k in prefs.getKeys()) k: prefs.get(k)}, before);
      // A look picked by hand ends them, the one already worn too.
      await s.setLook(AppLook.map);
      expect((s.planetsOpen, s.dress, told), (false, AppLook.map, 2));
      s.setPlanetsOpen(true);
      expect((await loaded({'look_v1': 'map'})).planetsOpen, isFalse);

      // The space look wears space with the map and with the planets.
      await s.setLook(AppLook.space);
      expect(s.dress, AppLook.space);
      s.setPlanetsOpen(true);
      expect(s.dress, AppLook.space);

      // Classic has no planets.
      await s.setLook(AppLook.classic);
      s.setPlanetsOpen(true);
      expect((s.planetsOpen, s.dress), (false, AppLook.classic));
    });

    test(
      'its switches are on until turned off, and stay on the phone',
      () async {
        final s = await loaded();
        final backup = jsonEncode(s.toBackupMap());
        expect(
          (s.planetsBurst, s.planetsRest, s.planetsTilt),
          (true, true, true),
        );
        expect(s.planetsBurstMonth, isNull);
        await s.setPlanetsBurst(false);
        await s.setPlanetsRest(false);
        await s.setPlanetsTilt(false);
        await s.setPlanetsBurstMonth('2026-12');
        final prefs = await SharedPreferences.getInstance();
        expect(prefs.getBool('planets_burst_on_v1'), isFalse);
        expect(prefs.getBool('planets_rest_v1'), isFalse);
        expect(prefs.getBool('planets_tilt_v1'), isFalse);
        expect(prefs.getString('planets_burst_v1'), '2026-12');
        expect(jsonEncode(s.toBackupMap()), backup);
        final again = SettingsProvider();
        await again.load();
        expect(
          (again.planetsBurst, again.planetsRest, again.planetsTilt),
          (false, false, false),
        );
        expect(again.planetsBurstMonth, '2026-12');
        // Of the wrong type: as if never set.
        final odd = await loaded({
          'planets_burst_on_v1': 'no',
          'planets_rest_v1': 3,
          'planets_tilt_v1': 'x',
          'planets_burst_v1': 12,
        });
        expect(
          (odd.planetsBurst, odd.planetsRest, odd.planetsTilt),
          (true, true, true),
        );
        expect(odd.planetsBurstMonth, isNull);
      },
    );
  });

  group('the colours', () {
    ThemeData theme(
      AppLook look,
      Brightness brightness, {
      AppPalette palette = AppPalette.standard,
      Color? accent,
    }) => appThemeFor((
      mode: ThemeMode.system,
      accent: accent ?? palette.colors.accent,
      palette: palette,
      look: look,
    ), brightness);

    test('are space in light and dark, on every dark theme', () {
      for (final palette in AppPalette.values) {
        for (final brightness in Brightness.values) {
          // The map's theme first: the two may never share one.
          final map = theme(AppLook.map, brightness, palette: palette);
          final space = theme(AppLook.space, brightness, palette: palette);
          expect(map.extension<LookColors>()!.isSpace, isFalse);
          expect(space.brightness, Brightness.dark);
          expect(space.colorScheme.brightness, Brightness.dark);
          expect(space.extension<LookColors>(), LookColors.space);
          expect(space.scaffoldBackgroundColor, LookColors.space.bg);
          expect(
            theme(AppLook.map, brightness, palette: palette),
            same(map),
            reason: '$palette $brightness',
          );
        }
      }
    });

    test('keep the accent that was picked', () {
      const teal = Color(0xFF00897B);
      final look = theme(
        AppLook.space,
        Brightness.light,
        accent: teal,
      ).extension<LookColors>()!;
      expect(look.main, isNot(LookColors.space.main));
      expect(
        look.copyWith(
          main: LookColors.space.main,
          onMain: LookColors.space.onMain,
        ),
        LookColors.space,
      );
    });

    test('a page paints its colour in the map look, and lets the sky through '
        'in space', () {
      expect(LookColors.dark.page, LookColors.dark.bg);
      expect(LookColors.light.page, LookColors.light.bg);
      expect(LookColors.space.page, Colors.transparent);
      // Never equal to a flat set of the same colours.
      final half = LookColors.dark.lerp(LookColors.space, 0.4);
      expect(half.isSpace, isFalse);
      expect(LookColors.dark.lerp(LookColors.space, 1), LookColors.space);
    });
  });

  group('in the app', () {
    late SettingsProvider settings;
    late FinanceProvider finance;

    Future<void> settle(WidgetTester tester) async {
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    Future<void> pump(
      WidgetTester tester, {
      required Widget home,
      AppLook look = AppLook.space,
      double text = 1,
      Size size = const Size(390, 844),
      Map<String, Object> prefs = const {},
    }) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      tester.platformDispatcher.textScaleFactorTestValue = text;
      addTearDown(tester.platformDispatcher.clearAllTestValues);
      SharedPreferences.setMockInitialValues({'look_v1': look.name, ...prefs});
      finance = FinanceProvider();
      settings = SettingsProvider();
      await finance.load();
      await settings.load();
      await finance.addTransaction(
        type: TxType.expense,
        categoryId: 'food',
        amount: 250,
        note: 'Test lunch',
        date: DateTime(DateTime.now().year, DateTime.now().month),
      );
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
              home: home,
            ),
          ),
        ),
      );
      await settle(tester);
    }

    testWidgets('space has the map and its pages, dark with Light chosen', (
      tester,
    ) async {
      await pump(
        tester,
        home: const HomeScreen(),
        prefs: {'theme_mode_v1': 'light'},
      );
      expect(settings.mode, ThemeMode.light);
      final map = find.byType(MapMonth);
      expect(map, findsOneWidget);
      expect(LookColors.of(tester.element(map)), LookColors.space);
      expect(find.bySemanticsLabel('Food & Dining, ₹250'), findsOneWidget);
      for (final (name, page) in [
        ('Payments', 'Payments'),
        ('Accounts', 'Accounts'),
      ]) {
        await tester.tap(
          find.descendant(
            of: find.byType(Scaffold).first,
            matching: find.text(name).last,
          ),
        );
        await settle(tester);
        expect(find.text(page), findsWidgets);
        expect(find.byType(LookHeader), findsWidgets);
        expect(find.byType(NavigationBar), findsNothing);
      }
      expect(tester.takeException(), isNull);
    });

    testWidgets('from Map to Space and back, the page and month stay', (
      tester,
    ) async {
      await pump(tester, home: const HomeScreen(), look: AppLook.map);
      await tester.tap(find.byTooltip('Previous month'));
      await settle(tester);
      final state = tester.state(find.byType(MapMonth));
      final month = tester.widget<MapMonth>(find.byType(MapMonth)).month;
      for (final look in [AppLook.space, AppLook.map]) {
        await tester.runAsync(() => settings.setLook(look));
        await settle(tester);
        expect(tester.state(find.byType(MapMonth)), same(state));
        expect(tester.widget<MapMonth>(find.byType(MapMonth)).month, month);
      }
      expect(tester.takeException(), isNull);
    });

    testWidgets('an open page keeps its place when the planets dress it', (
      tester,
    ) async {
      final field = TextEditingController();
      addTearDown(field.dispose);
      await pump(
        tester,
        look: AppLook.map,
        home: LookPage(
          title: 'Test page',
          body: ListView(
            children: [
              LookFigure(
                figure: '₹5,120',
                sub: 'spent so far',
                art: LookArt.star(),
              ),
              TextField(controller: field),
              for (var i = 0; i < 40; i++)
                SizedBox(height: 40, child: Text('$i')),
            ],
          ),
        ),
      );
      await tester.drag(find.byType(ListView), const Offset(0, -300));
      await settle(tester);
      final at = tester.state<ScrollableState>(find.byType(Scrollable).first);
      final offset = at.position.pixels;
      expect(offset, greaterThan(100));
      for (final open in [true, false]) {
        settings.setPlanetsOpen(open);
        await settle(tester);
        expect(tester.state(find.byType(Scrollable).first), same(at));
        expect(at.position.pixels, offset);
        expect(
          LookColors.of(tester.element(find.byType(ListView))).isSpace,
          open,
        );
      }
    });

    testWidgets('Appearance says when a theme picked over the planets shows', (
      tester,
    ) async {
      const line = 'Shows once you are back on the map.';
      await pump(
        tester,
        home: const SettingsScreen(),
        look: AppLook.map,
        size: const Size(390, 3200),
      );
      await tester.tap(find.text('Appearance'));
      await settle(tester);
      expect(find.text(line), findsNothing);

      settings.setPlanetsOpen(true);
      await settle(tester);
      expect(settings.look, AppLook.map);
      // Under both parts it is about, which still take a tap.
      final under = tester.getTopLeft(find.text(line)).dy;
      for (final title in ['Theme', 'Dark theme']) {
        expect(tester.getTopLeft(find.text(title).first).dy, lessThan(under));
      }
      expect(under, lessThan(tester.getTopLeft(find.text('Accent colour')).dy));
      await tester.tap(find.bySemanticsLabel('Midnight theme'));
      await settle(tester);
      expect(settings.palette, AppPalette.midnight);
      expect(find.text(line), findsOneWidget);

      settings.setPlanetsOpen(false);
      await settle(tester);
      expect(find.text(line), findsNothing);

      // Space has no theme to pick, so nothing to wait for.
      await tester.runAsync(() => settings.setLook(AppLook.space));
      settings.setPlanetsOpen(true);
      await settle(tester);
      expect(find.text(line), findsNothing);
      expect(find.text('Planets in 3D'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('Appearance offers the three looks and says what each is', (
      tester,
    ) async {
      for (final (size, text) in [
        (const Size(390, 3200), 1.0),
        (const Size(320, 4200), 1.0),
        (const Size(320, 7000), 2.0),
      ]) {
        await pump(
          tester,
          home: const SettingsScreen(),
          look: AppLook.map,
          size: size,
          text: text,
        );
        await tester.tap(find.text('Appearance'));
        await settle(tester);
        for (final look in ['Classic', 'Map', 'Space']) {
          expect(find.bySemanticsLabel('$look look'), findsOneWidget);
        }
        expect(find.textContaining('Map opens on this month'), findsOneWidget);
        expect(find.text('Planets in 3D'), findsOneWidget);
        expect(find.text('Dark theme'), findsOneWidget);

        await tester.tap(find.bySemanticsLabel('Space look'));
        await settle(tester);
        expect(settings.look, AppLook.space);
        // Its theme choices would do nothing, so they give way.
        expect(find.text('Dark theme'), findsNothing);
        expect(find.textContaining('Space is always dark.'), findsOneWidget);
        expect(find.text('Planets in 3D'), findsOneWidget);
        for (final (name, on) in [
          ('Star bursts below zero', () => settings.planetsBurst),
          ('Save battery', () => settings.planetsRest),
          ('Turn with the phone', () => settings.planetsTilt),
        ]) {
          expect(on(), isTrue);
          await tester.tap(find.text(name));
          await settle(tester);
          expect(on(), isFalse, reason: name);
        }
        await tester.tap(find.bySemanticsLabel('Map look'));
        await settle(tester);
        expect(find.text('Planets in 3D'), findsOneWidget);
        expect(find.text('Dark theme'), findsOneWidget);
        expect(tester.takeException(), isNull, reason: '$size $text');
        await tester.pumpWidget(const SizedBox());
      }
    });
  });
}
