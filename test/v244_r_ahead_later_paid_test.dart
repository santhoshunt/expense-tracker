import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/providers/settings_provider.dart';
import 'package:expense_tracker/services/reminder_schedule.dart';
import 'package:expense_tracker/widgets/ahead_projection.dart';

/// Reviewer's test for v2.4.4's Ahead taps: a monthly reminder can show
/// twice in the 31 days (an overdue occurrence and next month's). Marking
/// the later one paid must not mark the earlier one paid too. Names and
/// amounts are invented.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final clock = DateTime(2026, 12, 10, 12);

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    setCustomCategories(const []);
    setBuiltinOverrides(const {});
    FinanceProvider.figuresClock = () => clock;
    aheadClock = () => clock;
  });
  tearDown(() {
    FinanceProvider.figuresClock = DateTime.now;
    aheadClock = DateTime.now;
  });

  testWidgets('Mark paid on a later occurrence of a monthly reminder leaves '
      'the earlier one owed', (tester) async {
    tester.view.physicalSize = const Size(400, 4000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final finance = FinanceProvider();
    await finance.load();
    final settings = SettingsProvider();
    await settings.load();
    // A monthly bill on the 8th, made long ago: 8 Dec (two days overdue,
    // inside the grace days) and 8 Jan both sit in the 31 days from 10 Dec.
    final id = await finance.addReminder(
      name: 'Plover Water',
      dayOfMonth: 8,
      expectedAmount: 450,
      categoryId: 'other_expense',
    );
    await finance.updateReminder(
      finance.reminders
          .firstWhere((r) => r.id == id)
          .copyWith(createdOn: '2026-01-01'),
    );
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: finance),
          ChangeNotifierProvider.value(value: settings),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: Consumer<FinanceProvider>(
                builder: (context, f, _) =>
                    AheadProjection(finance: f, patterns: const []),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final items = find.text('Plover Water');
    expect(items, findsNWidgets(2));
    // The later one: 8 Jan.
    await tester.tap(items.last);
    await tester.pumpAndSettle();
    expect(find.text('Due 8 Jan 2027'), findsOneWidget);
    await tester.tap(find.text('Mark paid'));
    await tester.pumpAndSettle();
    final after = finance.reminders.firstWhere((r) => r.id == id);
    // 8 Dec was not paid: it must stay owed (Due this month, the monthly
    // budget's left after bills, the Ahead balance).
    expect(
      reminderOccurrenceDone(after, DateTime(2026, 12, 8)),
      isFalse,
      reason: 'lastPaidMonth is now ${after.lastPaidMonth}',
    );
  });
}
