import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:expense_tracker/look/look_colors.dart';
import 'package:expense_tracker/look/look_nav_bar.dart';
import 'package:expense_tracker/look/look_parts.dart';
import 'package:expense_tracker/look/map_month.dart';
import 'package:expense_tracker/look/month_page.dart';
import 'package:expense_tracker/look/planets_month.dart';
import 'package:expense_tracker/look/planets_page.dart';
import 'package:expense_tracker/look/split_page.dart';
import 'package:expense_tracker/look/week_page.dart';
import 'package:expense_tracker/main.dart'
    show ExpenseTrackerApp, readSpaceFirst;
import 'package:expense_tracker/models/account.dart';
import 'package:expense_tracker/models/spend_budget.dart';
import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/planets/planets_view.dart';
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/providers/settings_provider.dart';
import 'package:expense_tracker/screens/accounts_screen.dart';
import 'package:expense_tracker/screens/cockpit_tabs.dart' show LookBillsPage;
import 'package:expense_tracker/screens/dashboard_screen.dart';
import 'package:expense_tracker/screens/home_app_bar.dart' show FaceButton;
import 'package:expense_tracker/screens/home_screen.dart';
import 'package:expense_tracker/screens/settings_screen.dart';
import 'package:expense_tracker/screens/transactions_screen.dart';
import 'package:expense_tracker/services/app_lock_service.dart';
import 'package:expense_tracker/services/backup_service.dart';
import 'package:expense_tracker/services/launch_actions.dart';
import 'package:expense_tracker/utils/app_palettes.dart' show AppPalette;
import 'package:expense_tracker/utils/format.dart';
import 'package:expense_tracker/widgets/glossy.dart' show AmbientBackground;
import 'package:expense_tracker/widgets/import_wait_screen.dart'
    show readStartTheme;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:sensors_plus/sensors_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'planets/harness.dart';
import 'planets/home_host.dart';
import 'planets/page_host.dart';

/// The planets as the other face of the month in Home: the button, Back, the
/// player, what arrives from outside, when it draws, and what it holds.
void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadFont();
    keepPictures();
    // One user more, so that the pictures last from test to test.
    PlanetsKeeper.instance.take();
  });

  final month = PageHost.month, before = PageHost.before;
  String keyOf(DateTime m) => '${m.year}-${m.month.toString().padLeft(2, '0')}';
  final burstKey = keyOf(month);
  final payments = find.byType(TransactionsScreen).hitTestable();
  final accounts = find.byType(AccountsScreen).hitTestable();
  Finder slot(String label) =>
      find.descendant(of: find.byType(LookNavBar), matching: find.text(label));
  Finder closePlayer() => find.byTooltip('Close the player');

  /// A test on a Home of its own.
  void home(
    String what,
    Future<void> Function(WidgetTester tester, HomeHost h) body, {
    void Function(HomeHost h)? set,
    double balance = 72450,
    Map<String, Object> prefs = const {},
  }) => testWidgets(what, (tester) async {
    final h = HomeHost(tester);
    set?.call(h);
    await h.seed(balance: balance, prefs: prefs);
    PlanetsKeeper.instance.quality = PlanetsQuality.full;
    await h.show();
    await body(tester, h);
    expect(tester.takeException(), isNull);
    await h.gone();
  });

  Future<String?> stored(String key) async =>
      (await SharedPreferences.getInstance()).getString(key);

  // ---- which face ----

  for (final look in ['map', 'space']) {
    home('a cold start opens the map, look $look', prefs: {'look_v1': look}, (
      tester,
      h,
    ) async {
      expect(HomeHost.map, findsOneWidget);
      expect(h.planetsLive, isFalse);
      await h.open3D();
      expect(HomeHost.planets, findsOneWidget);
      final prefs = await SharedPreferences.getInstance();
      expect(
        prefs.getKeys().where((k) => k.contains('planets')),
        isEmpty,
        reason: 'which face shows is not stored',
      );
      // The app comes back as after a phone restart.
      await tester.pumpWidget(const SizedBox());
      final again = SettingsProvider();
      await again.load();
      h.settings = again;
      expect(again.planetsOpen, isFalse);
      await h.show();
      expect(HomeHost.map, findsOneWidget);
      expect(h.planetsLive, isFalse);
    });
  }

  home('the button answers on all of its 48 by 48', (tester, h) async {
    for (final corner in [
      (Rect r) => r.topLeft + const Offset(2, 2),
      (Rect r) => r.bottomLeft + const Offset(2, -2),
      (Rect r) => r.bottomRight + const Offset(-2, -2),
    ]) {
      await tester.tapAt(corner(tester.getRect(find.byType(FaceButton))));
      await tester.pump();
      expect(h.planetsLive, isTrue);
      await h.load();
      await h.pass(.6);
      await tester.tapAt(corner(tester.getRect(find.byType(FaceButton))));
      await h.pass(.6);
      expect(h.mapLives, isTrue);
    }
  });

  home('never both faces, whatever is tapped how fast', (tester, h) async {
    for (var i = 0; i < 3; i++) {
      await tester.tap(HomeHost.to3D);
      for (var f = 0; f < 8; f++) {
        await tester.pump(const Duration(milliseconds: 16));
        expect(h.mapLives, isNot(h.planetsLive));
      }
      await h.load();
      await h.pass(.6);
      expect(HomeHost.planets, findsOneWidget);
      await tester.tap(HomeHost.toMap);
      for (var f = 0; f < 8; f++) {
        await tester.pump(const Duration(milliseconds: 16));
        expect(h.mapLives, isNot(h.planetsLive));
      }
      await h.pass(.6);
    }
  });

  testWidgets('a double tap goes there, not there and back', (tester) async {
    final h = HomeHost(tester);
    await h.seed();
    await h.show();
    final at = tester.getCenter(HomeHost.to3D);
    await tester.tapAt(at);
    await tester.pump(const Duration(milliseconds: 60));
    await tester.tapAt(at);
    await h.load();
    expect(h.planetsLive, isTrue);
    await h.gone();
  });

  home('the button, the menu and Settings on both faces', (tester, h) async {
    expect(find.byTooltip('Settings'), findsNothing);
    expect(find.text('3D'), findsOneWidget);
    expect(tester.getSize(find.byType(FaceButton)), const Size(48, 48));
    await h.menu('Settings');
    expect(find.byType(SettingsScreen), findsOneWidget);
    await h.back();
    await h.open3D();
    expect(find.text('Map'), findsOneWidget);
    expect(find.text('3D'), findsNothing);
    await h.tap(find.byTooltip('More').hitTestable(), .5);
    for (final entry in [
      'Play the month',
      'This week',
      '${monthFormat.format(before)} recap',
      'Month report (PDF)',
      'What shows here',
      'Who owes who',
      'Settings',
    ]) {
      expect(find.text(entry), findsOneWidget);
    }
    expect(find.text('Play the burst again'), findsNothing);
    await h.tap(find.text('Settings'), .6);
    expect(find.byType(SettingsScreen), findsOneWidget);
    await h.back();
    expect(HomeHost.planets, findsOneWidget);
  });

  home(
    'Classic has neither face, and its gear',
    prefs: {'look_v1': 'classic'},
    (tester, h) async {
      expect(find.byType(DashboardScreen), findsOneWidget);
      expect(find.byTooltip('Settings'), findsOneWidget);
      expect(HomeHost.to3D, findsNothing);
      await h.tap(find.byTooltip('More'), .5);
      expect(find.text('Settings'), findsNothing);
      // The glow turns with the phone, as before.
      expect(h.sensor, isTrue);
      h.settings.setPlanetsOpen(true);
      await h.pass(.5);
      expect(h.planetsLive, isFalse);
    },
  );

  home('3D dresses the other tabs, Map undresses them', (tester, h) async {
    bool space(Finder f) => LookColors.of(tester.element(f.first)).isSpace;
    await h.tap(slot('Payments'));
    expect(space(payments), isFalse);
    await h.tap(slot('Month'));
    await h.open3D();
    await h.tap(slot('Payments'));
    expect(space(payments), isTrue);
    await h.tap(slot('Accounts'));
    expect(space(accounts), isTrue);
    await h.tap(slot('Month'));
    await h.openMap();
    await h.tap(slot('Payments'));
    expect(space(payments), isFalse);
  });

  home('a look picked in Settings ends 3D, the same one too', (
    tester,
    h,
  ) async {
    for (final look in [AppLook.map, AppLook.space, AppLook.space]) {
      await h.open3D();
      await tester.runAsync(() => h.settings.setLook(look));
      await h.pass(1);
      expect(HomeHost.map, findsOneWidget);
      expect(h.planetsLive, isFalse);
    }
    await h.open3D();
    await tester.runAsync(() => h.settings.setLook(AppLook.classic));
    await h.pass(1);
    expect(find.byType(DashboardScreen), findsOneWidget);
    expect(h.planetsLive || h.mapLives, isFalse);
  });

  home('what was typed on Payments stays, 3D or not', (tester, h) async {
    await h.tap(slot('Payments'));
    final state = tester.state(find.byType(TransactionsScreen));
    await h.tap(slot('Month'));
    await h.open3D();
    await h.tap(slot('Payments'));
    expect(tester.state(find.byType(TransactionsScreen)), same(state));
    await h.tap(slot('Month'));
    await h.openMap();
    await h.tap(slot('Payments'));
    expect(tester.state(find.byType(TransactionsScreen)), same(state));
  });

  // ---- Back ----

  home('Back: player, close-up, map, the tabs, and out', (tester, h) async {
    var left = 0;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'SystemNavigator.pop') left++;
        return null;
      },
    );
    await h.tap(slot('Payments'));
    await h.tap(slot('Month'));
    await h.open3D();
    h.view!.controller!.visit('food');
    await h.pass(2);
    expect(find.text('Back to orbit'), findsOneWidget);
    await h.menu('Play the month');
    expect(closePlayer(), findsOneWidget);

    await h.back();
    expect(closePlayer(), findsNothing);
    expect(find.text('Back to orbit'), findsOneWidget);
    await h.back();
    expect(find.text('Back to orbit'), findsNothing);
    expect(HomeHost.planets, findsOneWidget);
    await h.back();
    expect(HomeHost.map, findsOneWidget);
    expect(h.settings.planetsOpen, isFalse);
    await h.back();
    expect(payments, findsOneWidget);
    expect(left, 0);
    await h.back();
    expect(left, 1);
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      null,
    );
  });

  home('from another tab Back lands on the planets as they were', (
    tester,
    h,
  ) async {
    await h.tap(find.byTooltip('Previous month'));
    await h.open3D();
    h.view!.controller!.visit('food');
    await h.pass(2);
    await h.tap(slot('Accounts'));
    expect(accounts, findsOneWidget);
    await h.back();
    expect(HomeHost.planets, findsOneWidget);
    expect(find.text('Back to orbit'), findsOneWidget);
    expect(h.view!.month.key, keyOf(before));
  });

  // ---- the player ----

  home('the same player, in the same place, on both faces', (tester, h) async {
    await h.menu('Play the month');
    final onMap = tester.getRect(closePlayer());
    await h.tap(closePlayer());
    await h.open3D();
    await h.menu('Play the month');
    expect(tester.getRect(closePlayer()), onMap);
    // It runs day by day, and ends on the whole month.
    final days = <int?>{};
    for (var i = 0; i < 60; i++) {
      await tester.pump(const Duration(milliseconds: 100));
      days.add(h.view!.month.day);
    }
    expect(days.whereType<int>().length, greaterThan(12));
    expect(h.view!.month.day, isNull);
    await h.tap(closePlayer());
    expect(HomeHost.toMap, findsOneWidget);
  });

  home('a face change shows the whole month', (tester, h) async {
    await h.open3D();
    await h.menu('Play the month');
    await tester.pump(const Duration(milliseconds: 600));
    expect(h.view!.month.day, isNotNull);
    h.settings.setPlanetsOpen(false);
    await h.pass(.6);
    expect(closePlayer(), findsNothing);
    expect(find.text('Balance'), findsOneWidget);
    await h.open3D();
    expect(h.view!.month.day, isNull);
    expect(closePlayer(), findsNothing);
  });

  home(
    'every played day: the figures of 3D are the map\'s',
    set: (h) => h.size = const Size(390, 1500),
    (tester, h) async {
      final player = tester.widget<MapMonth>(find.byType(MapMonth)).player!;
      final names = {for (final c in allCategories) c.label};

      /// What each face says, by day: the categories, and all else.
      Map<int, (Map<String, String>, Set<String>)> onMap = {};
      for (var d = 1; d <= 20; d++) {
        player.pick(month, d, 20);
        await h.pass(.4);
        final cats = <String, String>{}, rest = <String>{};
        for (final b in tester.widgetList<LookBlock>(
          find.descendant(
            of: find.byType(MapMonth),
            matching: find.byType(LookBlock),
          ),
        )) {
          final at = b.label.lastIndexOf(', ');
          final name = at < 0 ? '' : b.label.substring(0, at);
          if (names.contains(name)) {
            cats[name] = b.label.substring(at + 2);
          } else {
            rest.add(b.label);
          }
        }
        onMap[d] = (cats, rest);
      }
      player.close();
      expect(onMap[20]!.$1.length, greaterThan(6));

      await h.open3D();
      final on3D = tester
          .widget<MonthPlanets>(find.byType(MonthPlanets))
          .player!;
      expect(on3D, same(player));
      for (var d = 1; d <= 20; d++) {
        player.pick(month, d, 20);
        await h.pass(.4);
        final said = {
          for (final s in tester.widgetList<Semantics>(
            find.descendant(
              of: find.byType(MonthPlanets),
              matching: find.byType(Semantics),
            ),
          ))
            ?s.properties.label,
        };
        final (cats, rest) = onMap[d]!;
        for (final MapEntry(:key, :value) in cats.entries) {
          expect(said, contains('$key, $value spent'), reason: 'day $d');
        }
        for (final words in rest) {
          // The map's own handful of smaller ones: by width there, by the
          // belt here. Their sum is checked with the total below.
          if (words.contains('smaller')) continue;
          expect(said, contains(words), reason: 'day $d');
        }
        final total = [
          for (final c in h.view!.month.categories) c.at(h.view!.month.day),
        ].fold(0.0, (a, b) => a + b);
        expect(
          fmtMoneyWhole(total),
          fmtMoneyWhole(
            d == 20
                ? h.finance.expenseInMonth(month)
                : h.finance.expenseInMonthThrough(month, d),
          ),
          reason: 'day $d',
        );
      }
    },
  );

  home('arrows go as far on both faces, and the name opens the month', (
    tester,
    h,
  ) async {
    bool has(String tip) => find.byTooltip(tip).evaluate().isNotEmpty;
    final map = [has('Next month')];
    await h.tap(find.byTooltip('Previous month'));
    map.add(has('Next month'));
    await h.tap(find.byTooltip('Next month'));
    await h.open3D();
    final planets = [has('Next month')];
    await h.tap(find.byTooltip('Previous month'));
    planets.add(has('Next month'));
    expect(planets, map);
    expect(h.view!.month.key, keyOf(before));
    // With its year once that is another one.
    await h.tap(
      find.text(
        before.year == month.year
            ? monthFormat.format(before)
            : shortMonthYearFormat.format(before),
      ),
    );
    expect(find.byType(LookMonthPage), findsOneWidget);
    await h.back();
    expect(HomeHost.planets, findsOneWidget);
  });

  // ---- what arrives from outside ----

  final states = <String, Future<void> Function(HomeHost h)>{
    'the planets show': (h) async {},
    'they play': (h) => h.menu('Play the month'),
    'a close-up stands': (h) async {
      h.view!.controller!.visit('food');
      await h.pass(1);
    },
    'the star is about to burst': (h) async =>
        expect(h.view!.playBurst, isTrue),
  };
  for (final MapEntry(key: name, value: enter) in states.entries) {
    home(
      'a widget, a note and a shortcut while $name',
      balance: name == 'the star is about to burst' ? -8250 : 72450,
      (tester, h) async {
        for (final (action, page) in [
          (LaunchAction.openThisWeek, find.byType(LookWeekPage)),
          (LaunchAction.openBreakdown, find.byType(LookMonthPage)),
          (LaunchAction.openTransactions, payments),
          (LaunchAction.openAccounts, accounts),
          (
            LaunchAction.addExpense,
            find.widgetWithText(TextFormField, 'Amount'),
          ),
        ]) {
          await h.open3D();
          await enter(h);
          LaunchActions.instance.pending.value = action;
          await h.pass(1.5);
          expect(page, findsOneWidget, reason: '$action');
          expect(await h.moves(), isFalse, reason: 'nothing draws under it');
          expect(h.sensor, isFalse);
          await h.back();
          expect(HomeHost.planets, findsOneWidget, reason: '$action');
          expect(closePlayer(), findsNothing);
          expect(await h.moves(), isTrue);
          h.settings.setPlanetsOpen(false);
          await h.pass(.6);
        }
      },
    );
  }

  home(
    'the lock comes over the planets and gives them back',
    prefs: {'app_lock_enabled_v1': true},
    set: (h) => h.lock.outcome = UnlockOutcome.success,
    (tester, h) async {
      await h.open3D();
      h.view!.controller!.visit('food');
      await h.pass(1);
      h.lock.outcome = UnlockOutcome.cancelled;
      h.away();
      await tester.pump();
      h.clock = h.clock.add(const Duration(minutes: 5));
      h.home();
      await h.pass(1);
      expect(find.text('Expense Tracker is locked'), findsOneWidget);
      expect(await h.moves(), isFalse);
      expect(h.sensor, isFalse);
      // Back must not change anything out of sight.
      await tester.binding.handlePopRoute();
      await h.pass(.5);
      expect(h.planetsLive, isTrue);
      h.lock.outcome = UnlockOutcome.success;
      await h.tap(find.text('Unlock'));
      expect(HomeHost.planets, findsOneWidget);
      expect(find.text('Back to orbit'), findsOneWidget);
      expect(await h.moves(), isTrue);
      expect(h.sensor, isTrue);
    },
  );

  /// Opened, and the star has just burst.
  Future<void> burst(HomeHost h) async {
    await h.open3D();
    for (var i = 0; i < 120 && h.settings.planetsBurstMonth == null; i++) {
      await h.pass(.1);
    }
    expect(h.settings.planetsBurstMonth, burstKey);
    await h.pass(.5);
    expect(find.text('Pull it together'), findsOneWidget);
  }

  for (final (action, page) in [
    (LaunchAction.openThisWeek, find.byType(LookWeekPage)),
    (LaunchAction.openTransactions, payments),
    (LaunchAction.addExpense, find.widgetWithText(TextFormField, 'Amount')),
  ]) {
    home('${action.name} while the planets are thrown off', balance: -8250, (
      tester,
      h,
    ) async {
      await burst(h);
      LaunchActions.instance.pending.value = action;
      await h.pass(1.5);
      expect(page, findsOneWidget);
      expect(await h.moves(), isFalse);
      expect(h.sensor, isFalse);
      await h.back();
      expect(HomeHost.planets, findsOneWidget);
      expect(await h.moves(), isTrue);
      // They come home, and nothing bursts a second time.
      await h.pass(16);
      expect(find.text('Pull it together'), findsNothing);
      expect(h.view!.playBurst, isFalse);
    });
  }

  for (final (name, balance, enter) in [
    ('show', 72450.0, (HomeHost h) => h.open3D()),
    (
      'play',
      72450.0,
      (HomeHost h) async {
        await h.open3D();
        await h.menu('Play the month');
      },
    ),
    ('burst', -8250.0, burst),
  ]) {
    home(
      'the lock while the planets $name',
      balance: balance,
      prefs: {'app_lock_enabled_v1': true},
      set: (h) => h.lock.outcome = UnlockOutcome.success,
      (tester, h) async {
        await enter(h);
        h.lock.outcome = UnlockOutcome.cancelled;
        h.away();
        await tester.pump();
        h.clock = h.clock.add(const Duration(minutes: 5));
        h.home();
        await h.pass(1);
        expect(find.text('Expense Tracker is locked'), findsOneWidget);
        expect(await h.moves(), isFalse);
        expect(h.sensor, isFalse);
        h.lock.outcome = UnlockOutcome.success;
        await h.tap(find.text('Unlock'));
        expect(HomeHost.planets, findsOneWidget);
        // A play ended when the app left the screen, on the whole month.
        expect(closePlayer(), findsNothing);
        expect(h.view!.month.day, isNull);
        expect(await h.moves(), isTrue);
        expect(h.sensor, isTrue);
      },
    );
  }

  // ---- when it draws ----

  home('draws and feels the phone only in front', (tester, h) async {
    expect(h.sensor, isFalse, reason: 'nothing on the map turns');
    await h.open3D();
    expect(await h.moves(), isTrue);
    expect(h.sensor, isTrue);

    Future<void> stopped(String when) async {
      expect(await h.moves(), isFalse, reason: when);
      expect(h.sensor, isFalse, reason: when);
    }

    Future<void> again(String when) async {
      expect(await h.moves(), isTrue, reason: when);
      expect(h.sensor, isTrue, reason: when);
    }

    // A menu, a sheet, a page, another tab.
    await h.tap(find.byTooltip('More').hitTestable(), .5);
    await stopped('under a menu');
    await h.back();
    await again('after a menu');
    await h.tap(find.text('₹72,450'));
    await stopped('under a sheet');
    // The background while it is covered, and back.
    h.away();
    await tester.pump();
    await stopped('hidden');
    h.home();
    await h.pass(.5);
    await stopped('back, still under the sheet');
    await h.back();
    await again('after the sheet');
    await h.tap(slot('Accounts'));
    await stopped('on another tab');
    await h.tap(slot('Month'));
    await again('back on the tab');

    // The background: not a frame, no ticker, no sensor.
    h.away();
    await tester.pump();
    expect(h.sensor, isFalse);
    await stopped('in the background');
    h.home();
    await h.pass(.5);
    await again('back in the app');

    await h.openMap();
    expect(h.sensor, isFalse);
  });

  home('at rest a phone in the hand asks for no frames', (tester, h) async {
    await h.open3D();
    await h.pass(30);
    expect(await h.moves(), isFalse);
    expect(h.sensor, isFalse);
    expect(SchedulerBinding.instance.transientCallbackCount, 0);
    expect(tester.binding.hasScheduledFrame, isFalse);
    h.readings.add(AccelerometerEvent(-4, 9, 0, DateTime(2026)));
    await tester.pump(const Duration(seconds: 1));
    expect(tester.binding.hasScheduledFrame, isFalse);
    // A touch wakes both.
    await tester.tapAt(const Offset(12, 330));
    await h.pass(.5);
    expect(await h.moves(), isTrue);
    expect(h.sensor, isTrue);
  });

  home(
    'with Turn with the phone off the sensor is never read',
    prefs: {'planets_tilt_v1': false},
    (tester, h) async {
      await h.open3D();
      expect(h.sensor, isFalse);
      await tester.runAsync(() => h.settings.setPlanetsTilt(true));
      await h.pass(.5);
      expect(h.sensor, isTrue);
      await tester.runAsync(() => h.settings.setPlanetsTilt(false));
      await h.pass(.5);
      expect(h.sensor, isFalse);
    },
  );

  // ---- shape, size, words ----

  home('turning the phone keeps the visit, clear of its edges', (
    tester,
    h,
  ) async {
    await h.open3D();
    h.view!.controller!.visit('food');
    await h.pass(2);
    h
      ..size = const Size(844, 390)
      ..insets = const FakeViewPadding(left: 48, right: 40)
      ..look();
    await h.pass(1.5);
    expect(tester.takeException(), isNull);
    expect(h.view!.controller!.closeUp, 'food');
    final scene = tester.getRect(find.byType(PlanetsView));
    expect(scene.left, 48);
    expect(scene.right, 844 - 40);
    expect(tester.getRect(HomeHost.toMap).right, lessThanOrEqualTo(844 - 40));
    h
      ..size = const Size(390, 844)
      ..insets = const FakeViewPadding(top: 30, bottom: 24)
      ..look();
    await h.pass(1.5);
    expect(h.view!.controller!.closeUp, 'food');
    expect(find.text('Back to orbit'), findsOneWidget);
    expect(HomeHost.planets, findsOneWidget);
  });

  for (final width in [320.0, 360.0, 390.0]) {
    for (final text in [1.0, 1.3, 2.0]) {
      home(
        '$width wide, text $text',
        set: (h) {
          h
            ..size = Size(width, 740)
            ..text = text;
        },
        (tester, h) async {
          void inBar() {
            expect(tester.takeException(), isNull);
            final bar = tester.getRect(find.byType(AppBar).hitTestable().first);
            expect(bar.width, width);
            final face = tester.getRect(find.byType(FaceButton));
            expect(face.size, const Size(48, 48));
            expect(bar.contains(face.topLeft), isTrue);
            final word = tester.renderObject<RenderBox>(
              find.descendant(
                of: find.byType(FaceButton),
                matching: find.byType(FittedBox),
              ),
            );
            expect(word.size.width, lessThanOrEqualTo(36));
          }

          inBar();
          await h.open3D();
          inBar();
          // Whatever scrolls stays under the bar.
          final list = find.descendant(
            of: find.byType(PlanetsPage),
            matching: find.byType(Scrollable),
          );
          if (text == 2) {
            final bar = tester.getRect(find.byType(AppBar).hitTestable().first);
            expect(list, findsWidgets);
            await tester.dragFrom(
              Offset(width / 2, 560),
              const Offset(0, -300),
            );
            await h.pass(1);
            expect(
              tester.getRect(list.first).top,
              greaterThanOrEqualTo(bar.bottom),
            );
          }
          await h.menu('Play the month');
          await h.pass(1);
          expect(tester.takeException(), isNull);
          await h.back();
          h.view!.controller!.visit('food');
          await h.pass(2);
          expect(tester.takeException(), isNull);
        },
      );
    }
  }

  home(
    'Remove animations: still pictures, no burst, nothing written',
    balance: -8250,
    set: (h) => h.still = true,
    (tester, h) async {
      await h.open3D();
      expect(HomeHost.planets, findsOneWidget);
      expect(h.sensor, isFalse);
      expect(await h.moves(), isFalse);
      await h.pass(8);
      expect(h.settings.planetsBurstMonth, isNull);
      await h.tap(find.byTooltip('More').hitTestable(), .5);
      expect(find.text('Play the burst again'), findsNothing);
      await h.back();
      await h.menu('Play the month');
      expect(closePlayer(), findsOneWidget);
      await h.back();
      await h.openMap();
      expect(HomeHost.map, findsOneWidget);
    },
  );

  testWidgets('scrolled past the scene, then the phone is turned: what is in '
      'sight moves', (tester) async {
    final h = HomeHost(tester)
      ..text = 2
      ..size = const Size(844, 390)
      ..insets = const FakeViewPadding();
    await h.seed();
    PlanetsKeeper.instance.quality = PlanetsQuality.full;
    await h.show();
    await h.open3D();
    final list = find
        .descendant(
          of: find.byType(PlanetsPage),
          matching: find.byType(Scrollable),
        )
        .first;
    final at = tester.state<ScrollableState>(list).position;
    double seen() => tester
        .getRect(find.byType(PlanetsView, skipOffstage: false))
        .intersect(tester.getRect(list))
        .height;
    while (seen() > 0 && at.pixels < at.maxScrollExtent) {
      at.jumpTo(at.pixels + 10);
      await tester.pump();
    }
    await h.pass(.3);
    expect(await h.moves(), isFalse);
    expect(h.sensor, isFalse);
    h
      ..size = const Size(390, 844)
      ..look();
    await h.pass(1);
    expect(seen(), greaterThan(40));
    expect(await h.moves(), isTrue);
    expect(h.sensor, isTrue);
    await h.gone();
  });

  home('a screen reader hears each face and what the button does', (
    tester,
    h,
  ) async {
    final sound = tester.ensureSemantics();
    expect(
      tester.getSemantics(find.bySemanticsLabel('Show the planets')),
      matchesSemantics(
        label: 'Show the planets',
        isButton: true,
        hasTapAction: true,
      ),
    );
    tester.semantics.tap(find.semantics.byLabel('Show the planets'));
    await tester.pump();
    await h.load();
    await h.pass(1);
    expect(find.bySemanticsLabel('Show the planets'), findsNothing);
    expect(
      find.bySemanticsLabel('${monthFormat.format(month)} as planets'),
      findsOneWidget,
    );
    expect(
      find.bySemanticsLabel(RegExp('^Food & Dining, .* spent\$')),
      findsOneWidget,
    );
    tester.semantics.tap(find.semantics.byLabel('Show the money map'));
    await h.pass(1);
    expect(HomeHost.map, findsOneWidget);
    sound.dispose();
  });

  home(
    'a storage warning stands above the bar, not behind the title',
    prefs: {'reminders_v1': 'not a list'},
    (tester, h) async {
      final notice = find.textContaining('could not be read');
      expect(notice, findsOneWidget);
      expect(
        tester.getTopLeft(notice).dy,
        lessThan(tester.getTopLeft(find.byType(MapMonth)).dy),
      );
      await h.open3D();
      expect(notice.hitTestable(), findsOneWidget);
      expect(
        tester.getTopLeft(notice).dy,
        greaterThan(tester.getBottomLeft(find.byType(PlanetsPage)).dy),
      );
    },
  );

  home(
    'in a light theme the planets are dark, and so are the bars of the phone',
    prefs: {'theme_mode_v1': 'light'},
    (tester, h) async {
      expect(
        SystemChrome.latestStyle!.statusBarIconBrightness,
        Brightness.dark,
      );
      await h.open3D();
      expect(
        SystemChrome.latestStyle!.statusBarIconBrightness,
        Brightness.light,
      );
      expect(h.settings.mode, ThemeMode.light);
      await h.openMap();
      expect(
        SystemChrome.latestStyle!.statusBarIconBrightness,
        Brightness.dark,
      );
    },
  );

  // ---- the burst ----

  for (final (how, fill) in [
    (
      'in the ledger',
      (FinanceProvider p) async {
        await p.addTransaction(
          type: TxType.income,
          categoryId: 'salary',
          amount: 1000.30,
          note: 'Pay',
          date: PageHost.on(1),
        );
        for (final a in [500.10, 300.10, 200.10]) {
          await PageHost.spend(p, 'food', a, 3);
        }
      },
    ),
    (
      'over accounts',
      (FinanceProvider p) async {
        for (final (name, type, amount) in [
          ('Plover Bank', AccountType.bank, 0.1),
          ('Heron Bank', AccountType.bank, 0.2),
          ('Demo Card', AccountType.creditCard, 0.3),
        ]) {
          final id = await p.addAccount(name: name, type: type);
          await p.setManualBalance(id, amount);
        }
        await PageHost.spend(p, 'food', 250, 3);
      },
    ),
  ]) {
    testWidgets('no money left $how is not below zero', (tester) async {
      final h = HomeHost(tester);
      await h.seed(fill: fill);
      PlanetsKeeper.instance.quality = PlanetsQuality.full;
      final f = h.finance;
      final exact = f.hasNetAccounts ? f.netWorth : f.balance;
      expect((exact != 0, exact.abs() < 1e-9), (true, true), reason: '$exact');
      expect(balanceShown(f), 0);
      await h.show();
      final figure = tester.widget<Text>(
        find.descendant(of: find.byType(MapTitle), matching: find.text('₹0')),
      );
      expect(
        figure.style!.color,
        LookColors.of(tester.element(find.byType(MapTitle))).ink,
      );
      await h.open3D();
      expect(h.view!.playBurst, isFalse);
      await h.pass(8);
      expect(find.text('Balance'), findsOneWidget);
      expect(h.view!.controller!.debugScene!.below, isFalse);
      expect(h.settings.planetsBurstMonth, isNull);
      await h.gone();
    });
  }

  home('below zero the star bursts once a month', balance: -8250, (
    tester,
    h,
  ) async {
    await tester.tap(HomeHost.to3D);
    await tester.pump();
    await h.load();
    expect(h.view!.playBurst, isTrue);
    await h.pass(12);
    expect(h.settings.planetsBurstMonth, burstKey);
    expect(await stored('planets_burst_v1'), burstKey);
    // Every figure is there after it.
    expect(find.text(fmtMoneyWhole(-8250)), findsOneWidget);
    final names = h.view!.controller!.debugScene!;
    expect(names.planets, isNotEmpty);
    await h.pass(20);
    await h.openMap();
    await h.open3D();
    expect(h.view!.playBurst, isFalse);

    // Asked for in the menu it plays again, and writes nothing new.
    await h.menu('Play the burst again');
    await h.load();
    expect(h.view!.playBurst, isTrue);
    await h.pass(12);
    expect(h.view!.playBurst, isFalse);
    expect(h.settings.planetsBurstMonth, burstKey);
  });

  home('leaving before the burst leaves it for the next time', balance: -8250, (
    tester,
    h,
  ) async {
    await tester.tap(HomeHost.to3D);
    await tester.pump();
    await h.load();
    await tester.pump(const Duration(milliseconds: 200));
    h.settings.setPlanetsOpen(false);
    await h.pass(1);
    expect(h.settings.planetsBurstMonth, isNull);
    await tester.tap(HomeHost.to3D);
    await tester.pump();
    expect(
      tester.widget<MonthPlanets>(find.byType(MonthPlanets)).playBurst,
      isTrue,
    );
    await h.load();
  });

  for (final (why, prefs, balance, back) in [
    ('above zero', <String, Object>{}, 100.0, false),
    ('switched off', {'planets_burst_on_v1': false}, -8250.0, false),
    ('played this month', {'planets_burst_v1': burstKey}, -8250.0, false),
    ('in another month', <String, Object>{}, -8250.0, true),
  ]) {
    home('no burst $why', balance: balance, prefs: prefs, (tester, h) async {
      if (back) await h.tap(find.byTooltip('Previous month'));
      await h.open3D();
      expect(h.view!.playBurst, isFalse);
      // Nor on the way to this month.
      if (back) await h.tap(find.byTooltip('Next month'));
      expect(h.view!.playBurst, isFalse);
      await h.pass(8);
      expect(h.settings.planetsBurstMonth, prefs['planets_burst_v1']);
      await h.tap(find.byTooltip('More').hitTestable(), .5);
      expect(
        find.text('Play the burst again'),
        balance < 0 ? findsOneWidget : findsNothing,
      );
    });
  }

  // ---- one load ----

  /// A test that starts with no pictures in memory. The sky is not painted
  /// before the gate opens; the list says what was begun.
  void unlit(
    String what,
    Future<void> Function(
      WidgetTester tester,
      HomeHost h,
      Completer<void> gate,
      List<String> begun,
    )
    body, {
    double balance = 72450,
  }) => testWidgets(what, (tester) async {
    PlanetsKeeper.instance
      ..leave()
      ..drop()
      ..quality = PlanetsQuality.full;
    expect(PlanetsKeeper.instance.art, isNull);
    final keep = PlanetArt.debugKeep!, gate = Completer<void>();
    final begun = <String>[];
    PlanetArt.debugKeep = (name, paint) async {
      begun.add(name);
      if (name == 'sky') await gate.future;
      return keep(name, paint);
    };
    final h = HomeHost(tester);
    try {
      await h.seed(balance: balance);
      await h.show();
      await body(tester, h, gate, begun);
      expect(tester.takeException(), isNull);
    } finally {
      PlanetArt.debugKeep = keep;
      if (!gate.isCompleted) gate.complete();
      PlanetsKeeper.instance.take();
    }
    await h.gone();
  });

  Future<void> until(WidgetTester tester, bool Function() done) =>
      tester.runAsync(() async {
        for (var i = 0; i < 300 && !done(); i++) {
          await tester.pump(const Duration(milliseconds: 16));
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
      });

  unlit('3D, Map, 3D while the star is lit paints one set of pictures', (
    tester,
    h,
    gate,
    begun,
  ) async {
    // First on another month, so that not every world is the same.
    await h.tap(find.byTooltip('Previous month'));
    for (var i = 0; i < 3; i++) {
      await tester.tap(HomeHost.to3D);
      await tester.pump();
      await until(tester, () => begun.contains('sky'));
      await h.pass(.6);
      expect(find.text('Lighting the star'), findsOneWidget);
      await h.openMap();
      if (i == 0) await h.tap(find.byTooltip('Next month'));
    }
    await tester.tap(HomeHost.to3D);
    await tester.pump();
    await h.pass(.6);
    gate.complete();
    await h.load();
    await h.pass(1);
    expect(h.ready, isTrue);
    expect(await h.moves(), isTrue);
    expect(begun.where((n) => n == 'sky'), hasLength(1));
    expect(begun.toSet(), hasLength(begun.length), reason: 'none twice');
    expect(PlanetsKeeper.instance.art!.sky.debugDisposed, isFalse);
  });

  unlit('left while the star is lit, the pictures still go a minute later', (
    tester,
    h,
    gate,
    begun,
  ) async {
    await tester.tap(HomeHost.to3D);
    await tester.pump();
    await until(tester, () => begun.contains('sky'));
    // The first tap still holds its place for a moment.
    await h.pass(.6);
    await h.openMap();
    expect(h.mapLives, isTrue);
    gate.complete();
    await until(tester, () => PlanetsKeeper.instance.art != null);
    final art = PlanetsKeeper.instance.art!;
    // The minute began in real time there; here it begins once more.
    PlanetsKeeper.instance
      ..take()
      ..leave();
    await tester.pump(const Duration(seconds: 61));
    expect(PlanetsKeeper.instance.art, isNull);
    expect(art.sky.debugDisposed, isTrue);
  });

  unlit('the Home button while the star is lit', (
    tester,
    h,
    gate,
    begun,
  ) async {
    await tester.tap(HomeHost.to3D);
    await tester.pump();
    await until(tester, () => begun.contains('sky'));
    h.away();
    await tester.pump();
    gate.complete();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 500)),
    );
    expect(PlanetsKeeper.instance.art, isNull, reason: 'it waits');
    expect(tester.binding.hasScheduledFrame, isFalse);
    expect(h.sensor, isFalse);
    h.home();
    await h.pass(.2);
    await h.load();
    await h.pass(1);
    expect(HomeHost.planets, findsOneWidget);
    expect(find.text(kPlanetsFailed), findsNothing);
    expect(h.ready, isTrue);
    expect(await h.moves(), isTrue);
    expect(begun.where((n) => n == 'sky'), hasLength(1));
  });

  // ---- what the scene is told, and what it opens ----

  home('a budget, a payment, the list and all bills, from the real planets', (
    tester,
    h,
  ) async {
    await tester.runAsync(
      () => h.finance.addBudget(
        name: 'Eating',
        limit: 9000,
        mode: BudgetMode.include,
        categoryIds: {'food'},
      ),
    );
    await h.open3D();
    final categories = h.view!.month.categories;
    expect(categories.firstWhere((c) => c.id == 'food').budget, 9000);
    expect(categories.where((c) => c.budget > 0), hasLength(1));
    // Each has its own world, the one every list draws it with.
    for (final c in categories) {
      expect(c.world, worldOf(c.id), reason: c.id);
    }

    final hand = h.view!.controller!;
    hand.visit('food');
    await h.pass(2);
    expect(find.text('₹1,550 left of ₹9,000'), findsOneWidget);
    await h.tap(find.text('Noodle Bar').last);
    expect(find.widgetWithText(TextFormField, 'Amount'), findsOneWidget);
    expect(find.text('Noodle Bar'), findsWidgets);
    await h.back();
    expect(HomeHost.planets, findsOneWidget);

    hand.visit(PlanetsView.smaller);
    await h.pass(2);
    final small = PlanetsView.smallOf(h.view!.month);
    expect(small, hasLength(5));
    await h.tap(find.text('See as a list'));
    final list = tester.widget<LookSplitPage>(find.byType(LookSplitPage));
    expect(list.only, {for (final c in small) c.id});
    for (final c in small) {
      expect(find.text(c.name).hitTestable(), findsWidgets);
    }
    await h.back();

    hand.visit(PlanetsView.billKey(h.view!.month.bills.first.id));
    await h.pass(2);
    await h.tap(find.text('See all bills'));
    expect(find.byType(LookBillsPage), findsOneWidget);
    await h.back();
    expect(HomeHost.planets, findsOneWidget);
  });

  home('space comes at once with 3D, and fades out with Map', (
    tester,
    h,
  ) async {
    bool space() =>
        LookColors.of(tester.element(find.byType(LookNavBar))).isSpace;
    await tester.tap(HomeHost.to3D);
    await tester.pump();
    expect(space(), isTrue);
    await h.load();
    await h.pass(1);
    await tester.tap(HomeHost.toMap);
    await tester.pump();
    expect(space(), isTrue, reason: 'it has only begun to fade');
    await h.pass(1);
    expect(space(), isFalse);
  });

  testWidgets('the app itself changes its theme so', (tester) async {
    SharedPreferences.setMockInitialValues({'look_v1': 'map'});
    await tester.pumpWidget(const ExpenseTrackerApp());
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    Duration time() => tester
        .widget<MaterialApp>(find.byType(MaterialApp))
        .themeAnimationDuration;
    final settings = Provider.of<SettingsProvider>(
      tester.element(find.byType(MaterialApp)),
      listen: false,
    );
    expect(time(), const Duration(milliseconds: 400));
    settings.setPlanetsOpen(true);
    await tester.pump();
    expect(time(), Duration.zero);
    settings.setPlanetsOpen(false);
    await tester.pump();
    expect(time(), const Duration(milliseconds: 400));
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('the start waits for the sky in space, a second at most', (
    tester,
  ) async {
    StartTheme start(AppLook look) => (
      mode: ThemeMode.dark,
      accent: Colors.blue,
      palette: AppPalette.standard,
      look: look,
    );
    // The other looks read nothing.
    for (final look in [AppLook.classic, AppLook.map]) {
      await readSpaceFirst(start(look), () => fail('read in $look'));
    }
    var started = false;
    void go(Future<void> Function() read) {
      started = false;
      readSpaceFirst(start(AppLook.space), read).then((_) => started = true);
    }

    // It waits for one that is quick.
    go(() => Future<void>.delayed(const Duration(milliseconds: 200)));
    await tester.pump(const Duration(milliseconds: 100));
    expect(started, isFalse);
    await tester.pump(const Duration(milliseconds: 150));
    expect(started, isTrue);
    // Never ending: a second.
    final never = Completer<void>();
    go(() => never.future);
    await tester.pump(const Duration(milliseconds: 900));
    expect(started, isFalse);
    await tester.pump(const Duration(milliseconds: 150));
    expect(started, isTrue);
    // An error then, or an error at once, reaches nobody.
    never.completeError(StateError('late'));
    await tester.pump();
    go(() async => throw StateError('no such file'));
    await tester.pump();
    expect(started, isTrue);
    go(() => throw StateError('not even begun'));
    await tester.pump();
    expect(started, isTrue);
    expect(tester.takeException(), isNull);
  });

  for (final look in ['classic', 'map', 'space']) {
    testWidgets('while the app loads the sky shows in space only: $look', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({
        'look_v1': look,
        'theme_mode_v1': 'light',
      });
      final start = await readStartTheme();
      await tester.pumpWidget(ExpenseTrackerApp(startTheme: start));
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.byType(HomeScreen), findsNothing);
      expect(
        find.byType(AmbientBackground),
        look == 'space' ? findsOneWidget : findsNothing,
      );
      final page = tester.widget<Scaffold>(find.byType(Scaffold));
      expect(
        page.backgroundColor,
        look == 'space' ? Colors.transparent : isNull,
      );
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 1));
    });
  }

  testWidgets('what is visited goes with the last smaller category', (
    tester,
  ) async {
    final h = HomeHost(tester);
    late String small;
    await h.seed(
      fill: (p) async {
        await PageHost.bank(p, 9000);
        for (final (i, id) in [
          'food', 'shopping', 'bills', 'transport', 'health', //
          'education', 'entertainment', 'other_expense',
        ].indexed) {
          await PageHost.spend(p, id, 900.0 + i * 100, 3);
        }
        for (final (i, name) in ['Gifts', 'Coffee'].indexed) {
          final c = await p.addCategory(
            label: name,
            type: TxType.expense,
            icon: Icons.star,
            color: const Color(0xFFE08BE8),
          );
          small = await PageHost.spend(p, c, 600 - i * 400, 4);
        }
      },
    );
    PlanetsKeeper.instance.quality = PlanetsQuality.full;
    await h.show();
    await h.open3D();
    h.view!.controller!.visit(PlanetsView.smaller);
    await h.pass(3);
    expect(find.text('See as a list'), findsOneWidget);
    await tester.runAsync(() => h.finance.deleteTransaction(small));
    await h.load();
    await h.pass(5);
    final scene = h.view!.controller!.debugScene!;
    expect(scene.belt, isEmpty);
    expect(scene.focus, isNull);
    expect(find.text('Back to orbit'), findsNothing);
    expect(
      scene.tags(0).where((t) => t.key.startsWith('c:') && t.shown > .5),
      hasLength(9),
    );
    // Back leaves the planets: there is nothing left to leave before.
    await h.back();
    expect(HomeHost.map, findsOneWidget);
    await h.gone();
  });

  // ---- when it cannot start ----

  testWidgets('a phone that cannot draw it is back on the map, and may ask '
      'again', (tester) async {
    final h = HomeHost(tester);
    await h.seed();
    await h.show();
    PlanetsKeeper.instance
      ..leave()
      ..drop();
    expect(PlanetsKeeper.instance.art, isNull);
    final paint = PlanetArt.debugKeep;
    PlanetArt.debugKeep = (name, paint) => throw StateError('no such shader');
    await tester.tap(HomeHost.to3D);
    await tester.pump();
    await tester.runAsync(() async {
      for (var i = 0; i < 100 && h.settings.planetsOpen; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
    });
    await h.pass(1);
    expect(HomeHost.map, findsOneWidget);
    expect(h.planetsLive, isFalse);
    expect(find.text(kPlanetsFailed), findsOneWidget);
    PlanetArt.debugKeep = paint;
    await h.pass(6);
    await h.open3D();
    expect(HomeHost.planets, findsOneWidget);
    expect(h.ready, isTrue);
    expect(tester.takeException(), isNull);
    PlanetsKeeper.instance.take();
    await h.gone();
  });

  // ---- the ledger changes under it ----

  home('Delete all data and a restore while the planets show', (
    tester,
    h,
  ) async {
    await h.open3D();
    h.view!.controller!.visit('food');
    await h.pass(1);
    final all = await tester.runAsync(
      () => BackupService.jsonBackupBytes(h.finance, settings: h.settings),
    );
    final backup = jsonDecode(utf8.decode(all!)) as Map<String, dynamic>;
    await h.menu('Settings');
    await tester.runAsync(() => h.finance.clearAll(includeConfig: true));
    await h.pass(1);
    await h.back();
    expect(HomeHost.planets, findsOneWidget);
    expect(h.view!.controller!.closeUp, isNull);
    expect(h.view!.controller!.debugScene!.planets, isEmpty);
    expect(find.text('₹0'), findsWidgets);
    expect(tester.takeException(), isNull);
    // On the map the same.
    await h.openMap();
    expect(tester.takeException(), isNull);
    await h.open3D();

    await h.menu('Settings');
    await tester.runAsync(
      () => BackupService.importBackup(
        h.finance,
        backup,
        replace: true,
        settings: h.settings,
      ),
    );
    await h.pass(1);
    await h.back();
    await h.load();
    await h.pass(1);
    expect(HomeHost.planets, findsOneWidget);
    expect(find.text('₹72,450'), findsOneWidget);
    expect(h.view!.controller!.debugScene!.planets, hasLength(9));
  });

  // ---- memory ----

  testWidgets('opened and closed 30 times it holds what one visit holds', (
    tester,
  ) async {
    PlanetsKeeper.instance
      ..leave()
      ..drop();
    var images = 0, most = 0;
    final shaders = <ui.FragmentShader>[];
    void made(ui.Image _) => most = ++images > most ? images : most;
    void gone(ui.Image _) => images--;
    final h = HomeHost(tester);
    await h.seed();
    await h.show();
    ui.Image.onCreate = made;
    ui.Image.onDispose = gone;
    PlanetArt.debugShaders = shaders;
    addTearDown(() {
      ui.Image.onCreate = ui.Image.onDispose = null;
      PlanetArt.debugShaders = null;
    });

    // The loading makes small pictures on the side, in real time: count once
    // none has come or gone for a while.
    Future<void> quiet() => tester.runAsync(() async {
      for (var same = 0, last = -1; same < 20;) {
        same = images == last ? same + 1 : 0;
        last = images;
        await tester.pump(const Duration(milliseconds: 16));
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    });

    await h.open3D();
    await quiet();
    final art = PlanetsKeeper.instance.art!;
    final once = images;
    final live = shaders.where((s) => !s.debugDisposed).length;
    expect(once, greaterThan(9));
    for (var i = 0; i < 30; i++) {
      h.settings.setPlanetsOpen(false);
      await h.pass(.3);
      h.settings.setPlanetsOpen(true);
      // Some are left again at once.
      if (i % 3 != 0) await h.load();
      await h.pass(.2);
      expect(PlanetsKeeper.instance.art, same(art));
    }
    await h.load();
    await h.pass(.6);
    await quiet();
    expect(images, once);
    expect(shaders.where((s) => !s.debugDisposed), hasLength(live));
    // ignore: avoid_print
    print(
      'MEMORY images: $once after one visit, $images after 31, most $most at '
      'any time; shaders alive: $live after one visit, '
      '${shaders.where((s) => !s.debugDisposed).length} after 31, '
      '${shaders.length} made in all',
    );

    // A minute after the last look everything is let go.
    h.settings.setPlanetsOpen(false);
    await h.pass(1);
    expect(PlanetsKeeper.instance.art, same(art));
    await tester.pump(const Duration(minutes: 1));
    expect(PlanetsKeeper.instance.art, isNull);
    // ignore: avoid_print
    print(
      'MEMORY a minute after: $images images, '
      '${shaders.where((s) => !s.debugDisposed).length} shaders',
    );
    expect(images, 0);
    expect(shaders.where((s) => !s.debugDisposed), isEmpty);

    // Left while it still loads: nothing stays either.
    h.settings.setPlanetsOpen(true);
    await tester.pump();
    h.settings.setPlanetsOpen(false);
    await tester.runAsync(() async {
      for (var i = 0; i < 200 && PlanetsKeeper.instance.art == null; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
    });
    await tester.pump(const Duration(minutes: 1));
    await tester.pump();
    expect(images, 0);
    expect(tester.takeException(), isNull);
    PlanetsKeeper.instance.take();
    await h.gone();
  });
}
