import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:expense_tracker/models/account.dart';
import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/providers/settings_provider.dart';
import 'package:expense_tracker/screens/accounts_screen.dart';
import 'package:expense_tracker/screens/classifiers_screen.dart';
import 'package:expense_tracker/services/notification_service.dart';
import 'package:expense_tracker/widgets/card_spend_chart.dart';
import 'package:expense_tracker/widgets/category_donut_chart.dart';

/// v2.5.2 speed items with no visible change: the donut's animation frames,
/// the Accounts card and Core checks folds, and the month formatter.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    setCustomCategories(const []);
    setBuiltinOverrides(const {});
    NotificationService.statusOverride = () async => NotificationStatus.enabled;
  });
  tearDown(() {
    NotificationService.statusOverride = null;
    debugOnRebuildDirtyWidget = null;
  });

  void tallSurface(WidgetTester tester) {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
  }

  group('donut frames', () {
    const food = TxCategory(
      id: 'food',
      label: 'Food',
      icon: Icons.restaurant,
      color: Colors.orange,
      type: TxType.expense,
    );
    const rent = TxCategory(
      id: 'rent',
      label: 'Rent',
      icon: Icons.home,
      color: Colors.teal,
      type: TxType.expense,
    );
    const fuel = TxCategory(
      id: 'fuel',
      label: 'Fuel',
      icon: Icons.local_gas_station,
      color: Colors.orange,
      type: TxType.expense,
    );

    Finder ring() => find.byWidgetPredicate(
      (w) => w is CustomPaint && '${w.painter.runtimeType}' == '_DonutPainter',
    );

    testWidgets('a lift and a morph lay the centre out once per label and '
        'rebuild only the painter on each frame', (tester) async {
      var data = const <MapEntry<TxCategory, double>>[
        MapEntry(food, 600),
        MapEntry(rent, 400),
      ];
      late StateSetter set;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 300,
                child: StatefulBuilder(
                  builder: (context, s) {
                    set = s;
                    return CategoryDonutChart(data: data);
                  },
                ),
              ),
            ),
          ),
        ),
      );
      final layouts = debugDonutCenterLayouts;
      expect(ring(), paintsExactlyCountTimes(#drawParagraph, 2));
      expect(ring(), paintsExactlyCountTimes(#drawArc, 2));

      var gestures = 0;
      var frames = 0;
      debugOnRebuildDirtyWidget = (e, _) {
        if (e.findAncestorWidgetOfExactType<CategoryDonutChart>() == null) {
          return;
        }
        if (e.widget is GestureDetector) gestures++;
        if (e.widget is AnimatedBuilder) frames++;
      };

      // Food is the first 60% of the ring, from the top.
      final box = tester.getRect(ring());
      final mid = math.min(box.width, box.height) / 2 - 8 - 13;
      const turn = 0.2 * 2 * math.pi - math.pi / 2;
      await tester.tapAt(
        box.center + Offset(math.cos(turn), math.sin(turn)) * mid,
      );
      await tester.pump();
      gestures = 0;
      frames = 0;
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        expect(ring(), paintsExactlyCountTimes(#drawParagraph, 2));
      }
      expect(frames, greaterThan(5));
      expect(gestures, 0, reason: 'the lift rebuilt the gesture detector');
      expect(debugDonutCenterLayouts, layouts);

      // A new total: one new centre, then a morph that lays out nothing.
      set(
        () => data = const <MapEntry<TxCategory, double>>[
          MapEntry(rent, 900),
          MapEntry(food, 700),
          MapEntry(fuel, 400),
        ],
      );
      await tester.pump();
      expect(debugDonutCenterLayouts, layouts + 1);
      gestures = 0;
      frames = 0;
      for (var i = 0; i < 25; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        expect(ring(), paintsExactlyCountTimes(#drawParagraph, 2));
      }
      expect(frames, greaterThan(20));
      expect(gestures, 0, reason: 'the morph rebuilt the gesture detector');
      expect(debugDonutCenterLayouts, layouts + 1);
      await tester.pumpAndSettle();
      expect(ring(), paintsExactlyCountTimes(#drawArc, 3));

      // The same total again lays nothing out; going away disposes cleanly.
      set(() => data = List.of(data));
      await tester.pump();
      expect(debugDonutCenterLayouts, layouts + 1);
      await tester.pumpWidget(const SizedBox());
      expect(tester.takeException(), isNull);
    });
  });

  group('Accounts card fold', () {
    Future<(FinanceProvider, SettingsProvider)> pumpCards(
      WidgetTester tester,
    ) async {
      tallSurface(tester);
      final now = DateTime.now();
      final p = FinanceProvider();
      await p.load();
      final rows = <Tx>[];
      for (var c = 0; c < 3; c++) {
        final id = await p.addAccount(
          name: 'Lumen card $c',
          type: AccountType.creditCard,
        );
        await p.addAccountKey(id, 'QZRBNK:48$c$c');
        await p.setCardCycle(id, statementDay: 12, dueDay: 2);
        for (var i = 0; i < 30; i++) {
          rows.add(
            Tx(
              id: 'card$c-$i',
              type: TxType.expense,
              categoryId: 'shopping',
              amount: 350.0 + (i * 733) % 5200,
              note: 'Kestrel Mart',
              date: DateTime(now.year, now.month, now.day - i * 15, 13),
              source: TxSource.sms,
              sender: 'AX-QZRBNK',
              acctKey: 'QZRBNK:48$c$c',
            ),
          );
        }
      }
      await p.restoreTransactions(rows);
      final s = SettingsProvider();
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider.value(value: p),
            ChangeNotifierProvider.value(value: s),
          ],
          child: MaterialApp(
            home: Scaffold(body: AccountsScreen(onViewAccount: (_) {})),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return (p, s);
    }

    testWidgets('a closed card builds nothing of its open part on a data '
        'change', (tester) async {
      final (p, _) = await pumpCards(tester);
      expect(find.byType(CardSpendSection, skipOffstage: false), findsNothing);
      var built = 0;
      debugOnRebuildDirtyWidget = (e, _) {
        if (e.widget is CardSpendSection) built++;
      };
      // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
      p.notifyListeners();
      await tester.pumpAndSettle();
      expect(built, 0);

      await tester.tap(find.text('Lumen card 1'));
      await tester.pumpAndSettle();
      expect(find.byType(CardSpendSection), findsOneWidget);
      built = 0;
      // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
      p.notifyListeners();
      await tester.pumpAndSettle();
      expect(built, greaterThan(0));
    });

    testWidgets('the card chart keeps Month, its page and the chosen bar '
        'through a fold', (tester) async {
      await pumpCards(tester);
      final name = find.text('Lumen card 0');
      await tester.tap(name);
      await tester.pumpAndSettle();
      final section = find.byType(CardSpendSection);
      Finder inSection(String text) =>
          find.descendant(of: section, matching: find.text(text));
      final bars = find.descendant(
        of: section,
        matching: find.byWidgetPredicate(
          (w) =>
              w is CustomPaint &&
              '${w.painter.runtimeType}' == '_CardBarsPainter',
        ),
      );
      int selected() =>
          (tester.widget<CustomPaint>(bars).painter as dynamic).selected
              as int;

      await tester.tap(inSection('Month'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(inSection('Older months'));
      await tester.tap(inSection('Older months'));
      await tester.pumpAndSettle();
      final rect = tester.getRect(bars);
      await tester.tapAt(Offset(rect.left + 8, rect.center.dy));
      await tester.pumpAndSettle();
      expect(selected(), 0);
      expect(inSection('Newer months'), findsOneWidget);
      final caption = find.descendant(
        of: section,
        matching: find.textContaining('6 earlier calendar months'),
      );
      expect(caption, findsOneWidget);

      await tester.ensureVisible(name);
      await tester.tap(name);
      await tester.pumpAndSettle();
      expect(find.byType(CardSpendSection, skipOffstage: false), findsNothing);
      await tester.tap(name);
      await tester.pumpAndSettle();

      expect(selected(), 0);
      expect(inSection('Newer months'), findsOneWidget);
      expect(caption, findsOneWidget);
      // Another card opened afresh starts on Cycle and the newest bars.
      await tester.tap(find.text('Lumen card 2'));
      await tester.pumpAndSettle();
      final other = find.byType(CardSpendSection).last;
      expect(
        find.descendant(of: other, matching: find.text('Newer cycles')),
        findsNothing,
      );
      expect(
        find.descendant(of: other, matching: find.text('Newer months')),
        findsNothing,
      );
    });
  });

  testWidgets('the folded Core checks build no check', (tester) async {
    tallSurface(tester);
    final p = FinanceProvider();
    await p.load();
    final s = SettingsProvider()..load();
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: p),
          ChangeNotifierProvider.value(value: s),
        ],
        child: const MaterialApp(
          home: ClassifiersScreen(initialTab: kCockpitTabImport),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 700));
    const check = 'The message must state an amount in Rs, INR or ₹.';
    expect(find.text(check, skipOffstage: false), findsNothing);
    await tester.tap(find.text('Core checks · 4'));
    await tester.pumpAndSettle();
    expect(find.text(check).hitTestable(), findsOneWidget);
    await tester.tap(find.text('Core checks · 4'));
    await tester.pumpAndSettle();
    expect(find.text(check, skipOffstage: false), findsNothing);
  });

  test('the dashboard and home screens reuse the cached month format', () {
    // A DateFormat made in build parses its pattern on every build; these
    // screens use monthFormat from utils/format.dart instead.
    for (final path in [
      'lib/screens/dashboard_screen.dart',
      'lib/screens/home_screen.dart',
    ]) {
      expect(
        File(path).readAsStringSync(),
        isNot(contains('DateFormat(')),
        reason: path,
      );
    }
  });
}
