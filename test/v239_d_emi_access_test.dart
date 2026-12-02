import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:expense_tracker/models/account.dart';
import 'package:expense_tracker/models/dashboard_layout.dart';
import 'package:expense_tracker/models/emi_plan.dart';
import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/providers/settings_provider.dart';
import 'package:expense_tracker/screens/classifiers_screen.dart';
import 'package:expense_tracker/screens/dashboard_screen.dart';
import 'package:expense_tracker/services/notification_service.dart';
import 'package:expense_tracker/utils/format.dart';
import 'package:expense_tracker/widgets/balance_breakdown.dart';
import 'package:expense_tracker/widgets/emi_plan_editor.dart';

/// v2.3.9: quicker ways to the EMI plans: a Card EMIs row on the Ahead tab,
/// an EMIs tab in Cockpit, and the balance breakdown's EMI row. Names and
/// amounts are invented.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final clock = DateTime(2026, 12, 10, 12);

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    setCustomCategories(const []);
    setBuiltinOverrides(const {});
    FinanceProvider.figuresClock = () => clock;
    NotificationService.statusOverride = () async => NotificationStatus.enabled;
  });
  tearDown(() {
    FinanceProvider.figuresClock = DateTime.now;
    NotificationService.statusOverride = null;
  });

  /// ₹90,000 over 12 months at 15%, first bill 20 Dec.
  final phone = EmiPlan(
    id: 'phone',
    label: 'Test phone',
    principal: 90000,
    months: 12,
    ratePct: 15,
    fee: 199,
    firstBill: DateTime(2026, 12, 20),
    setupDay: DateTime(2026, 11, 20),
  );

  /// ₹30,000 over 6 months at no cost, first bill 3 Jan.
  final laptop = EmiPlan(
    id: 'laptop',
    label: 'Test laptop',
    principal: 30000,
    months: 6,
    gstPct: 0,
    firstBill: DateTime(2027, 1, 3),
    setupDay: DateTime(2026, 12, 1),
  );

  /// Finished in October.
  final old = EmiPlan(
    id: 'old',
    label: 'Test kettle',
    principal: 4000,
    months: 2,
    firstBill: DateTime(2026, 9, 5),
    setupDay: DateTime(2026, 9, 1),
  );

  Account card(
    String id,
    String name,
    List<EmiPlan> plans, {
    bool known = true,
    DateTime? closedAt,
  }) => Account(
    id: id,
    name: name,
    type: AccountType.creditCard,
    keys: const {},
    creditLimit: 200000,
    manualBalance: known ? 95000 : null,
    manualBalanceAt: known ? DateTime(2026, 11, 30) : null,
    closedAt: closedAt,
    emiPlans: plans,
  );

  Future<FinanceProvider> seeded(List<Account> accounts) async {
    SharedPreferences.setMockInitialValues({
      'accounts_v1': jsonEncode([for (final a in accounts) a.toJson()]),
    });
    final p = FinanceProvider();
    await p.load();
    return p;
  }

  List<Account> twoPlans() => [
    card('card1', 'Test card one', [phone, old]),
    // Its outstanding is unknown: its plan still counts.
    card('card2', 'Test card two', [laptop], known: false),
    card('card3', 'Test closed card', [
      EmiPlan(
        id: 'shut',
        label: 'Test sofa',
        principal: 20000,
        months: 4,
        firstBill: DateTime(2026, 12, 15),
        setupDay: DateTime(2026, 10, 1),
      ),
    ], closedAt: DateTime(2026, 11, 1)),
  ];

  String line(int n, EmiBill next) =>
      '$n ${n == 1 ? 'plan' : 'plans'} · next bill '
      '${fmtDateCompact(next.date)} ${fmtMoneyWhole(next.total)}';

  group('the plans and the line', () {
    test('active plans on open cards, soonest bill first', () async {
      final p = await seeded(twoPlans());
      final plans = openCardEmiPlans(p);
      expect(plans.map((e) => e.plan.id), ['phone', 'laptop']);
      expect(plans.first.next.date, DateTime(2026, 12, 20));
      expect(plans.last.next.date, DateTime(2027, 1, 3));
      expect(cardEmisLine(plans), line(2, phone.bills.first));
      expect(
        cardEmisLine(plans),
        '2 plans · next bill 20 Dec ${fmtMoneyWhole(phone.bills.first.total)}',
      );
    });

    test('two plans billing on the same day: that day\'s total', () async {
      final tv = EmiPlan(
        id: 'tv',
        label: 'Test TV',
        principal: 24000,
        months: 6,
        gstPct: 0,
        firstBill: DateTime(2026, 12, 20),
        setupDay: DateTime(2026, 11, 20),
      );
      final p = await seeded([
        card('card1', 'Test card one', [phone]),
        card('card2', 'Test card two', [tv, laptop]),
      ]);
      final plans = openCardEmiPlans(p);
      final total = phone.bills.first.total + tv.bills.first.total;
      expect(
        cardEmisLine(plans),
        '3 plans · next bills 20 Dec ${fmtMoneyWhole(total)}',
      );
    });

    test('one plan', () async {
      final p = await seeded([
        card('card2', 'Test card two', [laptop]),
      ]);
      final plans = openCardEmiPlans(p);
      expect(cardEmisLine(plans), '1 plan · next bill 3 Jan ₹5,000');
    });

    test('none when every plan has finished', () async {
      final p = await seeded([
        card('card1', 'Test card one', [old]),
      ]);
      expect(openCardEmiPlans(p), isEmpty);
    });
  });

  test('a stored Ahead layout from before 2.3.9 shows Card EMIs after '
      'Expected balance', () {
    final l = DashboardPageLayout.fromJson(DashboardPage.ahead, {
      'order': ['subscriptions', 'projection', 'upcoming', 'bigBills'],
      'hidden': ['bigBills'],
    });
    expect(l.order, [
      DashboardSection.subscriptions,
      DashboardSection.projection,
      DashboardSection.cardEmis,
      DashboardSection.upcoming,
      DashboardSection.bigBills,
    ]);
    expect(l.hidden, {DashboardSection.bigBills});
    expect(DashboardSection.cardEmis.label, 'Card EMIs');
  });

  Widget app(FinanceProvider p, SettingsProvider s, Widget home) =>
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: p),
          ChangeNotifierProvider.value(value: s),
        ],
        child: MaterialApp(home: home),
      );

  String selectedTab(WidgetTester tester) {
    final bar = tester.widget<TabBar>(find.byType(TabBar));
    return (bar.tabs[bar.controller!.index] as Tab).text!;
  }

  Future<void> tall(WidgetTester tester) async {
    tester.view.physicalSize = const Size(412, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
  }

  Future<SettingsProvider> settings() async {
    final s = SettingsProvider();
    await s.load();
    return s;
  }

  group('the Ahead tab', () {
    Future<void> openAhead(WidgetTester tester) async {
      await tester.pump(const Duration(milliseconds: 700));
      await tester.tap(find.text('Ahead'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 700));
    }

    testWidgets('shows Card EMIs with a plan, as one button, and a tap '
        'opens Cockpit on EMIs', (tester) async {
      await tall(tester);
      final handle = tester.ensureSemantics();
      final (p, s) = (await tester.runAsync(
        () async => (await seeded(twoPlans()), await settings()),
      ))!;
      await tester.pumpWidget(
        app(p, s, const Scaffold(body: DashboardScreen())),
      );
      await openAhead(tester);
      final text = line(2, phone.bills.first);
      expect(find.text('Card EMIs'), findsOneWidget);
      expect(find.text(text), findsOneWidget);
      expect(find.byIcon(Icons.chevron_right), findsWidgets);
      final node = find.bySemanticsLabel('Card EMIs\n$text');
      expect(node, findsOneWidget);
      expect(
        tester.getSemantics(node),
        isSemantics(
          label: 'Card EMIs\n$text',
          isButton: true,
          hasTapAction: true,
        ),
      );
      // Above Next 7 days.
      expect(
        tester.getTopLeft(find.text('Card EMIs')).dy,
        lessThan(tester.getTopLeft(find.text('Next 7 days')).dy),
      );
      await tester.tap(find.text('Card EMIs'));
      await tester.pumpAndSettle();
      expect(find.text('Budgets and bills'), findsOneWidget);
      expect(selectedTab(tester), 'EMIs');
      handle.dispose();
    });

    testWidgets('shows nothing without an active plan', (tester) async {
      await tall(tester);
      final (p, s) = (await tester.runAsync(
        () async => (
          await seeded([
            card('card1', 'Test card one', [old]),
          ]),
          await settings(),
        ),
      ))!;
      await tester.pumpWidget(
        app(p, s, const Scaffold(body: DashboardScreen())),
      );
      await openAhead(tester);
      expect(find.text('Next 7 days'), findsOneWidget);
      expect(find.text('Card EMIs'), findsNothing);
    });
  });

  group('the EMIs tab', () {
    Future<FinanceProvider> pumpTab(
      WidgetTester tester,
      List<Account> accounts,
    ) async {
      await tall(tester);
      final (p, s) = (await tester.runAsync(
        () async => (await seeded(accounts), await settings()),
      ))!;
      await tester.pumpWidget(
        app(p, s, const ClassifiersScreen(initialTab: kCockpitTabEmis)),
      );
      await tester.pumpAndSettle();
      return p;
    }

    testWidgets('sits after Subscriptions, with its tip, two figures and '
        'the plans soonest first', (tester) async {
      await pumpTab(tester, twoPlans());
      final bar = tester.widget<TabBar>(find.byType(TabBar));
      expect(
        [for (final t in bar.tabs) (t as Tab).text],
        ['Budgets', 'Reminders', 'Subscriptions', 'EMIs'],
      );
      expect(selectedTab(tester), 'EMIs');
      expect(find.text('Card EMIs'), findsOneWidget);
      expect(find.text('Bills in the next 31 days'), findsOneWidget);
      expect(find.text('Not billed yet, all plans'), findsOneWidget);
      // 20 Dec and 3 Jan sit in the 31 days from 10 Dec.
      final coming = phone.bills.first.total + laptop.bills.first.total;
      // Whole rupees, as the rows show the same bills.
      expect(find.text(fmtMoneyWhole(coming)), findsOneWidget);
      expect(find.text(fmtMoneyWhole(120000)), findsOneWidget);
      // The closed card's plan and the finished plan are not listed.
      expect(find.text('Test kettle'), findsNothing);
      expect(find.text('Test sofa'), findsNothing);
      expect(find.text('Test phone'), findsOneWidget);
      expect(find.text('Test laptop'), findsOneWidget);
      expect(
        tester.getTopLeft(find.text('Test phone')).dy,
        lessThan(tester.getTopLeft(find.text('Test laptop')).dy),
      );
      // On one line when it fits, else one fact a line.
      expect(find.textContaining('Test card one'), findsOneWidget);
      expect(find.textContaining('12 of 12 months left'), findsOneWidget);
      expect(find.text('Next bill 20 Dec'), findsOneWidget);
      expect(find.text('Next bill 3 Jan'), findsOneWidget);
      // Whole rupees, ending on one edge.
      final a = tester.getTopRight(
        find.text(fmtMoneyWhole(phone.bills.first.total)),
      );
      final b = tester.getTopRight(
        find.text(fmtMoneyWhole(laptop.bills.first.total)),
      );
      expect(a.dx, closeTo(b.dx, 0.5));
    });

    testWidgets('on a narrow screen a row stacks: the amount joins its last '
        'line', (tester) async {
      tester.view.physicalSize = const Size(320, 1800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      tester.platformDispatcher.textScaleFactorTestValue = 1.3;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final (p, s) = (await tester.runAsync(
        () async => (await seeded(twoPlans()), await settings()),
      ))!;
      await tester.pumpWidget(
        app(p, s, const ClassifiersScreen(initialTab: kCockpitTabEmis)),
      );
      await tester.pumpAndSettle();
      final amount = fmtMoneyWhole(laptop.bills.first.total);
      // On one line when it fits, else one fact a line: never alone at
      // the right edge.
      expect(
        find.byWidgetPredicate(
          (w) =>
              w is Text &&
              (w.data == amount || w.data == 'Next bill 3 Jan · $amount'),
        ),
        findsOneWidget,
      );
      final row = tester.getRect(find.byKey(const ValueKey('emis-tab-laptop')));
      final at = tester.getRect(find.textContaining(amount));
      expect(at.left, lessThan(row.center.dx));
    });

    testWidgets('a row opens the editor, and a save shows in the list', (
      tester,
    ) async {
      final p = await pumpTab(tester, twoPlans());
      await tester.tap(find.text('Test laptop'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('emi-label')),
        'Test laptop two',
      );
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, 'Save'));
      await tester.pumpAndSettle();
      expect(p.emiPlanById('laptop')!.plan.label, 'Test laptop two');
      expect(find.text('Test laptop two'), findsOneWidget);
    });

    testWidgets('Add EMI plan with several cards asks which card first', (
      tester,
    ) async {
      await pumpTab(tester, twoPlans());
      await tester.tap(find.text('Add EMI plan'));
      await tester.pumpAndSettle();
      expect(find.text('Which card?'), findsOneWidget);
      // Open cards only.
      expect(find.text('Test closed card'), findsNothing);
      await tester.tap(find.text('Test card two').last);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('emi-label')), findsOneWidget);
    });

    testWidgets('with one card and no plan: the empty state, and Add EMI '
        'plan opens the editor at once', (tester) async {
      await pumpTab(tester, [card('card1', 'Test card one', const [])]);
      expect(find.text('No EMI plans'), findsOneWidget);
      expect(
        find.text(
          '$kEmiWhatItIs Add one to see each bill on the Ahead tab and keep '
          'the part not billed yet out of net balance.',
        ),
        findsOneWidget,
      );
      expect(find.text('Bills in the next 31 days'), findsNothing);
      expect(find.text('Add EMI plan'), findsOneWidget);
      await tester.tap(find.text('Add EMI plan'));
      await tester.pumpAndSettle();
      expect(find.text('Which card?'), findsNothing);
      expect(find.byKey(const ValueKey('emi-label')), findsOneWidget);
    });

    testWidgets('with no credit card: says so, with a way to Accounts', (
      tester,
    ) async {
      await pumpTab(tester, const []);
      expect(find.text('No EMI plans'), findsOneWidget);
      expect(find.text('Add EMI plan'), findsNothing);
      expect(
        find.text('No open credit card yet. Add one on Accounts first.'),
        findsOneWidget,
      );
      expect(find.text('Open Accounts'), findsOneWidget);
    });
  });

  testWidgets('the balance breakdown EMI row opens Cockpit on EMIs', (
    tester,
  ) async {
    await tall(tester);
    final (p, s) = (await tester.runAsync(
      () async => (
        await seeded([
          card('card1', 'Test card one', [phone]),
        ]),
        await settings(),
      ),
    ))!;
    await tester.pumpWidget(
      app(
        p,
        s,
        Scaffold(
          body: Builder(
            builder: (c) => TextButton(
              onPressed: () => showBalanceBreakdownSheet(c, p),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Card EMI not billed yet (not in net balance)'));
    await tester.pumpAndSettle();
    expect(find.text('Budgets and bills'), findsOneWidget);
    expect(selectedTab(tester), 'EMIs');
    expect(find.text('Test phone'), findsOneWidget);
  });
}
