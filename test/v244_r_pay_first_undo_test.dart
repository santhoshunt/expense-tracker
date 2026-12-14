import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/screens/dashboard_screen.dart';
import 'package:expense_tracker/services/safe_to_spend.dart';

/// Reviewer's test for v2.4.4's Due this month: Undo of the earlier row
/// turns the later row's Paid off again, and the off Paid cannot be
/// triggered through its screen-reader action or a long press. Today
/// 3 Dec 2026, a monthly bill on the 30th. Names and amounts are invented.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final clock = DateTime(2026, 12, 3, 10);

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    setCustomCategories(const []);
    setBuiltinOverrides(const {});
    billsDueClock = () => clock;
  });
  tearDown(() => billsDueClock = DateTime.now);

  testWidgets('Undo of the earlier row turns the later Paid off again', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(400, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final p = FinanceProvider();
    await p.load();
    final id = await p.addReminder(
      name: 'Wren Broadband',
      dayOfMonth: 30,
      expectedAmount: 700,
      categoryId: 'other_expense',
    );
    await p.updateReminder(
      p.reminders.single.copyWith(createdOn: '2026-01-01'),
    );
    final list = billsDue(
      p,
      patterns: const [],
      hidden: const {},
      from: DateTime(2026, 11, 26),
      to: DateTime(2026, 12, 31),
      now: clock,
    );
    expect(list.length, 2);
    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: p,
        child: MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showBillsDueSheet(context, list),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    Semantics later() => tester
        .widgetList<Semantics>(
          find.byWidgetPredicate(
            (w) =>
                w is Semantics &&
                w.properties.label == 'Mark Wren Broadband paid',
          ),
        )
        .last;

    // Off: no screen-reader tap, marked disabled; a long press does nothing.
    expect(later().properties.onTap, isNull);
    expect(later().properties.enabled, isFalse);
    await tester.longPress(find.text('Paid').last);
    await tester.pumpAndSettle();
    expect(p.reminders.firstWhere((r) => r.id == id).lastPaidMonth, isNull);

    // Earlier row paid: the later one is on.
    await tester.tap(find.text('Paid').first);
    await tester.pumpAndSettle();
    expect(find.text('Undo'), findsOneWidget);
    expect(find.textContaining('paid first'), findsNothing);
    expect(later().properties.onTap, isNotNull);

    // Undo: 30 Nov is owed again, so the later Paid is off again.
    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    expect(p.reminders.firstWhere((r) => r.id == id).lastPaidMonth, isNull);
    expect(find.text('Paid'), findsNWidgets(2));
    expect(find.text('Mark 30 Nov 2026 paid first'), findsOneWidget);
    expect(later().properties.onTap, isNull);
  });
}
