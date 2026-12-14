import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/providers/settings_provider.dart';
import 'package:expense_tracker/screens/classifiers_screen.dart';
import 'package:expense_tracker/screens/dashboard_screen.dart';
import 'package:expense_tracker/services/monthly_recap.dart';
import 'package:expense_tracker/services/reminder_schedule.dart';
import 'package:expense_tracker/services/safe_to_spend.dart';
import 'package:expense_tracker/utils/dates.dart';
import 'package:expense_tracker/widgets/spending_heatmap.dart';

import 'dashboard_test_utils.dart';

/// v2.4.4: a reminder's later date cannot be paid while an earlier one is
/// still owed (a paid mark covers every month up to its own), on the
/// heatmap's day sheet and in Due this month. Today 3 Dec 2026, a monthly
/// bill on the 30th: 30 Nov is three days overdue and 30 Dec is next.
/// Names and amounts are made up.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final clock = DateTime(2026, 12, 3, 10);
  final nov30 = DateTime(2026, 11, 30);
  final dec30 = DateTime(2026, 12, 30);
  final jan30 = DateTime(2027, 1, 30);

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    setCustomCategories(const []);
    setBuiltinOverrides(const {});
    heatmapClock = () => clock;
    billsDueClock = () => clock;
  });
  tearDown(() {
    heatmapClock = DateTime.now;
    billsDueClock = DateTime.now;
  });

  Future<(FinanceProvider, String)> withBill() async {
    final p = FinanceProvider();
    await p.load();
    final id = await p.addReminder(
      name: 'Kestrel Broadband',
      dayOfMonth: 30,
      expectedAmount: 700,
      categoryId: 'other_expense',
    );
    // Made long ago: 30 Nov is owed.
    await p.updateReminder(
      p.reminders.single.copyWith(createdOn: '2026-01-01'),
    );
    return (p, id);
  }

  Future<void> host(WidgetTester tester, FinanceProvider p, Widget w) async {
    tester.view.physicalSize = const Size(400, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: p,
        child: MaterialApp(home: Scaffold(body: w)),
      ),
    );
    await tester.pumpAndSettle();
  }

  Finder inSheet(Finder f) =>
      find.descendant(of: find.byType(BottomSheet).last, matching: f);

  group('heatmap day sheet', () {
    // The dashboard's heatmap bills: today to the month's end.
    List<DueBill> bills(FinanceProvider p) => billsDue(
      p,
      patterns: const [],
      hidden: const {},
      from: clock,
      to: DateTime(2026, 12, 31),
      now: clock,
    );

    Future<void> openActions(WidgetTester tester, FinanceProvider p) async {
      await host(
        tester,
        p,
        SingleChildScrollView(
          child: SpendingHeatmap(month: DateTime(2026, 12), bills: bills(p)),
        ),
      );
      await tester.tap(find.text('30'));
      await tester.pumpAndSettle();
      await tester.tap(inSheet(find.text('Kestrel Broadband')));
      await tester.pumpAndSettle();
    }

    ListTile markPaid(WidgetTester tester) => tester.widget<ListTile>(
      find.ancestor(of: find.text('Mark paid'), matching: find.byType(ListTile)),
    );

    testWidgets('the later date is off and marks nothing', (tester) async {
      final (p, id) = await withBill();
      expect(bills(p).single.due, dec30);
      await openActions(tester, p);
      expect(find.text('Due 30 Dec 2026'), findsOneWidget);
      expect(markPaid(tester).enabled, isFalse);
      expect(find.text('Mark 30 Nov 2026 paid first'), findsOneWidget);
      await tester.tap(find.text('Mark paid'));
      await tester.pumpAndSettle();
      final r = p.reminders.firstWhere((r) => r.id == id);
      expect(r.lastPaidMonth, isNull);
      expect(reminderOccurrenceDone(r, nov30), isFalse);
    });

    testWidgets('once the earlier one is paid, it marks only itself', (
      tester,
    ) async {
      final (p, id) = await withBill();
      await p.markReminderPaid(id, nov30);
      await openActions(tester, p);
      expect(markPaid(tester).enabled, isTrue);
      expect(find.textContaining('paid first'), findsNothing);
      await tester.tap(find.text('Mark paid'));
      await tester.pumpAndSettle();
      final r = p.reminders.firstWhere((r) => r.id == id);
      expect(reminderOccurrenceDone(r, dec30), isTrue);
      expect(reminderOccurrenceDone(r, jan30), isFalse);
    });
  });

  group('Due this month', () {
    // The Monthly budget's bills: from 7 days back to the month's end.
    List<DueBill> bills(FinanceProvider p) => billsDue(
      p,
      patterns: const [],
      hidden: const {},
      from: DateTime(2026, 11, 26),
      to: DateTime(2026, 12, 31),
      now: clock,
    );

    Future<void> openSheet(WidgetTester tester, FinanceProvider p) async {
      final list = bills(p);
      expect(list.map((b) => b.due), [nov30, dec30]);
      await host(
        tester,
        p,
        Builder(
          builder: (context) => TextButton(
            onPressed: () => showBillsDueSheet(context, list),
            child: const Text('open'),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
    }

    TextButton paidButton(WidgetTester tester, int i) =>
        tester.widget<TextButton>(
          find
              .ancestor(of: find.text('Paid'), matching: find.byType(TextButton))
              .at(i),
        );

    testWidgets('the later row is off and marks nothing; after the earlier '
        'one is paid it marks only itself', (tester) async {
      final (p, id) = await withBill();
      await openSheet(tester, p);
      expect(find.text('Paid'), findsNWidgets(2));
      // 30 Nov first, then 30 Dec.
      expect(paidButton(tester, 0).onPressed, isNotNull);
      expect(paidButton(tester, 1).onPressed, isNull);
      expect(find.text('Mark 30 Nov 2026 paid first'), findsOneWidget);
      await tester.tap(find.text('Paid').last);
      await tester.pumpAndSettle();
      expect(p.reminders.firstWhere((r) => r.id == id).lastPaidMonth, isNull);

      // The earlier row's Paid works as before, with its Undo.
      await tester.tap(find.text('Paid').first);
      await tester.pumpAndSettle();
      expect(
        p.reminders.firstWhere((r) => r.id == id).lastPaidMonth,
        monthKey(nov30),
      );
      expect(find.text('Undo'), findsOneWidget);
      // The later row is on now, and says nothing more.
      expect(find.text('Paid'), findsOneWidget);
      expect(paidButton(tester, 0).onPressed, isNotNull);
      expect(find.textContaining('paid first'), findsNothing);
      await tester.tap(find.text('Paid'));
      await tester.pumpAndSettle();
      final r = p.reminders.firstWhere((r) => r.id == id);
      expect(reminderOccurrenceDone(r, dec30), isTrue);
      expect(reminderOccurrenceDone(r, jan30), isFalse);
    });
  });

  group('paths that only reach the current date', () {
    setUp(() {
      final now = DateTime.now();
      recapClock = () => DateTime(now.year, now.month, 20, 10);
    });
    tearDown(() => recapClock = DateTime.now);

    testWidgets('Next 7 days marks its reminder paid as before', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(400, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final p = FinanceProvider();
      await p.load();
      final s = SettingsProvider();
      await s.load();
      final now = DateTime.now();
      // Due today: on the card whatever today is.
      final id = await p.addReminder(
        name: 'Kestrel Broadband',
        dayOfMonth: now.day,
        expectedAmount: 700,
        categoryId: 'other_expense',
      );
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider.value(value: p),
            ChangeNotifierProvider.value(value: s),
          ],
          child: MaterialApp(home: dashboardShell(const DashboardScreen())),
        ),
      );
      await tester.pumpAndSettle();
      await openDashboardView(tester, 'Ahead');
      await openDashboardSection(tester, 'upcoming');
      await tester.tap(find.text('Kestrel Broadband'));
      await tester.pumpAndSettle();
      final tile = tester.widget<ListTile>(
        find.ancestor(
          of: find.text('Mark paid'),
          matching: find.byType(ListTile),
        ),
      );
      expect(tile.enabled, isTrue);
      expect(find.textContaining('paid first'), findsNothing);
      await tester.tap(find.text('Mark paid'));
      await tester.pumpAndSettle();
      final r = p.reminders.firstWhere((r) => r.id == id);
      expect(
        reminderOccurrenceDone(r, DateTime(now.year, now.month, now.day)),
        isTrue,
      );
    });

    testWidgets('the Cockpit Reminders tab: Mark unpaid and its Undo as '
        'before', (tester) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final p = FinanceProvider();
      await p.load();
      final s = SettingsProvider();
      await s.load();
      final now = DateTime.now().add(const Duration(milliseconds: 200));
      final id = await p.addReminder(
        name: 'Kestrel Broadband',
        dayOfMonth: 1,
        expectedAmount: 700,
        categoryId: 'other_expense',
      );
      await p.markReminderPaid(id, DateTime(now.year, now.month, 1));
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider.value(value: p),
            ChangeNotifierProvider.value(value: s),
          ],
          child: const MaterialApp(
            home: ClassifiersScreen(initialTab: kCockpitTabReminders),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 700));
      await tester.tap(find.widgetWithText(TextButton, 'Mark unpaid'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 700));
      expect(
        p.reminders.single.lastPaidMonth,
        monthKey(DateTime(now.year, now.month - 1)),
      );
      // Undo marks this month paid again, through markReminderPaid.
      await tester.tap(find.text('Undo'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 700));
      expect(p.reminders.single.lastPaidMonth, monthKey(now));
    });
  });
}
