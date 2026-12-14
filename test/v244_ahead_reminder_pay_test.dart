import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:expense_tracker/models/reminder.dart';
import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/providers/settings_provider.dart';
import 'package:expense_tracker/services/reminder_schedule.dart';
import 'package:expense_tracker/widgets/ahead_projection.dart';

/// v2.4.4 fix round: a reminder's later date in the Ahead list cannot pay
/// while an earlier date is still owed, for Add it now and for income and
/// savings reminders too (a paid mark covers every month up to its own).
/// Clock as in the reviewer's test: 10 Dec 2026, a reminder on the 8th, so
/// 8 Dec is two days overdue. Names and amounts are made up.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final clock = DateTime(2026, 12, 10, 12);
  final dec8 = DateTime(2026, 12, 8);
  final jan8 = DateTime(2027, 1, 8);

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

  Future<(FinanceProvider, String)> pump(
    WidgetTester tester, {
    required String categoryId,
    bool autoAdd = false,
  }) async {
    tester.view.physicalSize = const Size(400, 4000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final finance = FinanceProvider();
    await finance.load();
    final settings = SettingsProvider();
    await settings.load();
    final id = await finance.addReminder(
      name: 'Plover Water',
      dayOfMonth: 8,
      expectedAmount: 450,
      categoryId: categoryId,
      autoAdd: autoAdd,
    );
    // Made, and set to Add it for me, long ago: 8 Dec is owed.
    await finance.updateReminder(
      finance.reminders
          .firstWhere((r) => r.id == id)
          .copyWith(
            createdOn: '2026-01-01',
            autoSince: autoAdd ? '2026-01-01' : null,
          ),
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
    return (finance, id);
  }

  ListTile tile(WidgetTester tester, String title) => tester.widget<ListTile>(
    find.ancestor(of: find.text(title), matching: find.byType(ListTile)),
  );

  Future<void> closeSheet(WidgetTester tester) async {
    Navigator.of(tester.element(find.byType(BottomSheet))).pop();
    await tester.pumpAndSettle();
  }

  testWidgets('Add it now is off on the later date, on for the owed one', (
    tester,
  ) async {
    final (finance, id) = await pump(
      tester,
      categoryId: 'other_expense',
      autoAdd: true,
    );
    final items = find.text('Plover Water');
    expect(items, findsNWidgets(2));
    final rowsBefore = finance.transactions.length;

    await tester.tap(items.last);
    await tester.pumpAndSettle();
    expect(find.text('Due 8 Jan 2027'), findsOneWidget);
    expect(tile(tester, 'Add it now').enabled, isFalse);
    expect(find.text('Mark 8 Dec 2026 paid first'), findsOneWidget);
    await tester.tap(find.text('Add it now'));
    await tester.pumpAndSettle();
    expect(finance.transactions.length, rowsBefore);
    Reminder after() => finance.reminders.firstWhere((r) => r.id == id);
    expect(after().lastPaidMonth, isNull);
    await closeSheet(tester);

    await tester.tap(items.first);
    await tester.pumpAndSettle();
    expect(find.text('Due 8 Dec 2026'), findsOneWidget);
    expect(tile(tester, 'Add it now').enabled, isTrue);
    await tester.tap(find.text('Add it now'));
    await tester.pumpAndSettle();
    expect(finance.transactions.length, rowsBefore + 1);
    expect(reminderOccurrenceDone(after(), dec8), isTrue);
    expect(reminderOccurrenceDone(after(), jan8), isFalse);
  });

  testWidgets('an income reminder cannot pay January before December', (
    tester,
  ) async {
    final (finance, id) = await pump(tester, categoryId: 'salary');
    // Money in is listed from tomorrow: only 8 Jan shows.
    final items = find.text('Plover Water');
    expect(items, findsOneWidget);
    await tester.tap(items);
    await tester.pumpAndSettle();
    expect(find.text('Due 8 Jan 2027'), findsOneWidget);
    expect(tile(tester, 'Mark paid').enabled, isFalse);
    expect(find.text('Mark 8 Dec 2026 paid first'), findsOneWidget);
    await tester.tap(find.text('Mark paid'));
    await tester.pumpAndSettle();
    final after = finance.reminders.firstWhere((r) => r.id == id);
    expect(reminderOccurrenceDone(after, dec8), isFalse);
  });

  testWidgets('a savings reminder pays the owed date, not the later one', (
    tester,
  ) async {
    final (finance, id) = await pump(
      tester,
      categoryId: kSavingsTransferCategoryId,
    );
    final items = find.text('Plover Water');
    expect(items, findsNWidgets(2));

    await tester.tap(items.last);
    await tester.pumpAndSettle();
    expect(tile(tester, 'Mark paid').enabled, isFalse);
    await closeSheet(tester);

    await tester.tap(items.first);
    await tester.pumpAndSettle();
    expect(find.text('Due 8 Dec 2026'), findsOneWidget);
    expect(tile(tester, 'Mark paid').enabled, isTrue);
    await tester.tap(find.text('Mark paid'));
    await tester.pumpAndSettle();
    final after = finance.reminders.firstWhere((r) => r.id == id);
    expect(reminderOccurrenceDone(after, dec8), isTrue);
    expect(reminderOccurrenceDone(after, jan8), isFalse);
  });
}
