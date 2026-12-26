import 'dart:async';

import 'package:expense_tracker/look/look_parts.dart' show HoldTapsOnClose;
import 'package:expense_tracker/look/look_theme.dart';
import 'package:expense_tracker/look/map_month.dart';
import 'package:expense_tracker/look/planets_page.dart';
import 'package:expense_tracker/main.dart' show themeChangeTime;
import 'package:expense_tracker/planets/planets_view.dart';
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/providers/settings_provider.dart';
import 'package:expense_tracker/screens/home_screen.dart';
import 'package:expense_tracker/services/app_lock_service.dart';
import 'package:expense_tracker/services/drive_backup_service.dart';
import 'package:expense_tracker/services/launch_actions.dart';
import 'package:expense_tracker/widgets/glow_tilt.dart';
import 'package:expense_tracker/widgets/lock_gate.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:sensors_plus/sensors_plus.dart';

import 'harness.dart' show kPlanetPictures;
import 'page_host.dart';

class NoPrompt extends AppLockService {
  UnlockOutcome outcome = UnlockOutcome.cancelled;

  @override
  Future<bool> isSupported() async => true;

  @override
  Future<UnlockOutcome> unlock() async => outcome;
}

/// The whole of Home as `main.dart` builds it: its themes, the lock and the
/// tilt over every page. The ledger is [PageHost.usual]'s, invented.
class HomeHost {
  HomeHost(this.tester);
  final WidgetTester tester;

  late FinanceProvider finance;
  late SettingsProvider settings;
  final lock = NoPrompt();
  final readings = StreamController<AccelerometerEvent>.broadcast();
  final navigator = GlobalKey<NavigatorState>();

  Size size = const Size(390, 844);
  double text = 1, dpr = 1;
  bool still = false;
  FakeViewPadding insets = const FakeViewPadding(top: 30, bottom: 24);
  DateTime clock = DateTime(2026, 9, 1, 12);

  /// Goes round the whole app, for a picture of it.
  Widget Function(Widget app) frame = (app) => app;

  bool get sensor => readings.hasListener;

  Future<void> seed({
    double balance = 72450,
    Map<String, Object> prefs = const {},
    Future<void> Function(FinanceProvider p)? fill,
  }) async {
    LaunchActions.instance.resetForTest();
    final h = PageHost(tester);
    await h.seed(fill ?? (p) => PageHost.usual(p, balance: balance), {
      'look_v1': 'map',
      ...prefs,
    });
    finance = h.finance;
    settings = h.settings;
  }

  Widget app() => MultiProvider(
    providers: [
      ChangeNotifierProvider.value(value: finance),
      ChangeNotifierProvider.value(value: settings),
      Provider<DriveBackupService>(create: (_) => DriveBackupService()),
    ],
    child: frame(
      Consumer<SettingsProvider>(
        builder: (context, settings, _) => MaterialApp(
          navigatorKey: navigator,
          debugShowCheckedModeBanner: false,
          theme: appThemeFor(settings.theme, Brightness.light),
          darkTheme: appThemeFor(settings.theme, Brightness.dark),
          themeMode: settings.theme.mode,
          themeAnimationDuration: themeChangeTime(settings),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              disableAnimations: still,
              textScaler: TextScaler.linear(text),
            ),
            child: LockGate(
              service: lock,
              clock: () => clock,
              child: GlowTilt(source: () => readings.stream, child: child!),
            ),
          ),
          navigatorObservers: [HoldTapsOnClose()],
          home: const HomeScreen(),
        ),
      ),
    ),
  );

  void look() {
    tester.view.physicalSize = size * dpr;
    tester.view.devicePixelRatio = dpr;
    final p = FakeViewPadding(
      left: insets.left * dpr,
      top: insets.top * dpr,
      right: insets.right * dpr,
      bottom: insets.bottom * dpr,
    );
    tester.view.padding = p;
    tester.view.viewPadding = p;
  }

  Future<void> show() async {
    look();
    addTearDown(tester.view.reset);
    await tester.pumpWidget(app());
    await pass(1.2);
  }

  Future<void> pass(double seconds) async {
    for (var i = 0; i < seconds * 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  /// Until the scene stands there with every world: the pictures are made in
  /// real time.
  Future<void> load() => tester.runAsync(() async {
    final tries = kPlanetPictures.isEmpty ? 400 : 60000;
    for (var i = 0; i < tries && !ready; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
  });

  PlanetsView? get view {
    final f = find.byType(PlanetsView, skipOffstage: false);
    return f.evaluate().isEmpty ? null : tester.widget<PlanetsView>(f);
  }

  bool get ready {
    final v = view, s = v?.controller?.debugScene;
    final art = PlanetsKeeper.instance.art;
    return s != null &&
        art != null &&
        art.has([for (final p in s.planets) p.look]);
  }

  static final to3D = find.byTooltip('Show the planets');
  static final toMap = find.byTooltip('Show the money map');

  Future<void> open3D() async {
    await tester.tap(to3D);
    await tester.pump();
    await load();
    await pass(.6);
  }

  Future<void> openMap() async {
    await tester.tap(toMap);
    await pass(.6);
  }

  Future<void> tap(Finder f, [double wait = 1]) async {
    await tester.tap(f);
    await pass(wait);
  }

  Future<void> back() async {
    await tester.binding.handlePopRoute();
    await pass(1.2);
  }

  Future<void> menu(String entry) async {
    await tap(find.byTooltip('More').hitTestable(), .5);
    await tap(find.text(entry), .5);
  }

  /// What a finger can reach.
  static final map = find.byType(MapMonth).hitTestable();
  static final planets = find.byType(PlanetsPage).hitTestable();

  /// What is alive at all.
  bool get mapLives =>
      find.byType(MapMonth, skipOffstage: false).evaluate().isNotEmpty;
  bool get planetsLive =>
      find.byType(MonthPlanets, skipOffstage: false).evaluate().isNotEmpty;

  /// Whether the scene moves from one frame to the next.
  Future<bool> moves() async {
    final s = view!.controller!.debugScene!;
    final at = s.time;
    await pass(.4);
    return s.time != at;
  }

  void state(AppLifecycleState s) =>
      tester.binding.handleAppLifecycleStateChanged(s);

  void away() {
    state(AppLifecycleState.inactive);
    state(AppLifecycleState.hidden);
    state(AppLifecycleState.paused);
  }

  void home() {
    state(AppLifecycleState.hidden);
    state(AppLifecycleState.inactive);
    state(AppLifecycleState.resumed);
  }

  Future<void> gone() async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
    await readings.close();
    LaunchActions.instance.resetForTest();
    PageHost.resetClocks();
  }
}
