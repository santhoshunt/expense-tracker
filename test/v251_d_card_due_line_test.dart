import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:expense_tracker/models/account.dart';
import 'package:expense_tracker/models/emi_plan.dart';
import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/providers/settings_provider.dart';
import 'package:expense_tracker/screens/accounts_screen.dart';
import 'package:expense_tracker/services/card_bill.dart';
import 'package:expense_tracker/utils/dates.dart';
import 'package:expense_tracker/widgets/status_dot.dart';

/// v2.5.1: the closed credit card row on Accounts says when the bill is
/// due, in Next 7 days' words, under what the card owes. Names and amounts
/// are invented. The row reads the real clock, so every card's days are set
/// from today and every expected line comes from the same helpers.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    setCustomCategories(const []);
    setBuiltinOverrides(const {});
  });

  DateTime today() {
    final n = DateTime.now();
    return DateTime(n.year, n.month, n.day);
  }

  DateTime from(int days) {
    final t = today();
    return DateTime(t.year, t.month, t.day + days);
  }

  Account card(
    String id,
    String name, {
    double? owes = 20000,
    int? dueDay,
    int? statementDay,
    String? billPaidMonth,
    List<EmiPlan> emiPlans = const [],
  }) => Account(
    id: id,
    name: name,
    type: AccountType.creditCard,
    keys: const {},
    creditLimit: 200000,
    manualBalance: owes,
    manualBalanceAt: owes == null ? null : from(-2),
    dueDay: dueDay,
    statementDay: statementDay,
    billPaidMonth: billPaidMonth,
    emiPlans: emiPlans,
  );

  Future<FinanceProvider> seeded(List<Account> accounts) async {
    SharedPreferences.setMockInitialValues({
      'accounts_v1': jsonEncode([for (final a in accounts) a.toJson()]),
    });
    final p = FinanceProvider();
    await p.load();
    return p;
  }

  /// The Accounts screen with every card folded.
  Widget folded(FinanceProvider p, SettingsProvider s, {double scale = 1}) =>
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: p),
          ChangeNotifierProvider.value(value: s),
        ],
        child: MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(scale)),
            child: child!,
          ),
          home: Scaffold(body: AccountsScreen(onViewAccount: (_) {})),
        ),
      );

  Future<void> pumpScreen(
    WidgetTester tester,
    FinanceProvider p, {
    SettingsProvider? settings,
    double width = 393,
    double height = 2400,
    double scale = 1,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = Size(width, height);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      folded(p, settings ?? SettingsProvider(), scale: scale),
    );
    await tester.pumpAndSettle();
  }

  CardBillStatus statusOf(FinanceProvider p, String id) =>
      cardBillStatus(p.accountById(id)!, DateTime.now())!;

  /// [text] on the closed row: the open card's content stays mounted at
  /// zero height while folded, and its bill line can read the same.
  Finder shown(String text) => find.text(text).hitTestable();

  /// The line's Text, which must sit in no FittedBox (it wraps instead).
  Text lineText(WidgetTester tester, String text) {
    final f = shown(text);
    expect(f, findsOneWidget, reason: text);
    expect(
      find.ancestor(of: f, matching: find.byType(FittedBox)),
      findsNothing,
      reason: '$text must wrap, not shrink',
    );
    return tester.widget<Text>(f);
  }

  bool hasDot(WidgetTester tester, String text) => find
      .ancestor(of: shown(text), matching: find.byType(Row))
      .evaluate()
      .any(
        (row) => find
            .descendant(
              of: find.byWidget(row.widget),
              matching: find.byType(StatusDot),
            )
            .evaluate()
            .isNotEmpty,
      );

  testWidgets('billed: due in 6 days is muted, without a dot', (tester) async {
    final p = await seeded([card('c', 'Test card', dueDay: from(6).day)]);
    await pumpScreen(tester, p);
    final s = statusOf(p, 'c');
    expect(s.phase, CardBillPhase.billed);
    expect(s.daysUntil, 6);
    expect(s.urgent, isFalse);
    final text = cardBillSubtitle(s, withStatement: false);
    expect(text, startsWith('Due '));
    expect(text, endsWith(' · in 6 days'));
    final t = lineText(tester, text);
    final scheme = Theme.of(tester.element(shown(text))).colorScheme;
    expect(t.style?.color, scheme.onSurfaceVariant);
    expect(t.style?.fontSize, 12);
    expect(t.style?.fontWeight, isNull);
    expect(hasDot(tester, text), isFalse);
  });

  testWidgets('billed: due in 2 days stands out with the red dot', (
    tester,
  ) async {
    final p = await seeded([card('c', 'Test card', dueDay: from(2).day)]);
    await pumpScreen(tester, p);
    final s = statusOf(p, 'c');
    expect(s.phase, CardBillPhase.billed);
    expect(s.urgent, isTrue);
    final text = cardBillSubtitle(s, withStatement: false);
    expect(text, endsWith(' · in 2 days'));
    final t = lineText(tester, text);
    final scheme = Theme.of(tester.element(shown(text))).colorScheme;
    expect(t.style?.color, scheme.onSurface);
    expect(t.style?.fontWeight, FontWeight.w600);
    expect(hasDot(tester, text), isTrue);
    final dot = tester.widget<StatusDot>(
      find.descendant(
        of: find.ancestor(of: shown(text), matching: find.byType(Row)).first,
        matching: find.byType(StatusDot),
      ),
    );
    expect(dot.color, scheme.error);
  });

  testWidgets('overdue: "Overdue · was due", urgent', (tester) async {
    final p = await seeded([card('c', 'Test card', dueDay: from(-3).day)]);
    await pumpScreen(tester, p);
    final s = statusOf(p, 'c');
    expect(s.phase, CardBillPhase.billed);
    expect(s.daysUntil, -3);
    expect(s.urgent, isTrue);
    final text = cardBillSubtitle(s, withStatement: false);
    expect(text, startsWith('Overdue · was due '));
    final t = lineText(tester, text);
    expect(t.style?.fontWeight, FontWeight.w600);
    expect(hasDot(tester, text), isTrue);
  });

  testWidgets('paid but still owing: the next bill, muted', (tester) async {
    // The current cycle's due month marked paid; the next statement is
    // about two and a half weeks out.
    final due = from(6);
    final p = await seeded([
      card(
        'c',
        'Test card',
        dueDay: due.day,
        statementDay: from(-12).day,
        billPaidMonth: monthKey(due),
      ),
    ]);
    await pumpScreen(tester, p);
    final s = statusOf(p, 'c');
    expect(s.phase, CardBillPhase.paid);
    final text = cardBillNextLine(s);
    expect(text, startsWith('Next bill '));
    expect(text, contains(' · due '));
    final t = lineText(tester, text);
    final scheme = Theme.of(tester.element(shown(text))).colorScheme;
    expect(t.style?.color, scheme.onSurfaceVariant);
    expect(hasDot(tester, text), isFalse);
    // The closed row leaves "Paid" to the open card's line.
    expect(find.textContaining('Paid · ').hitTestable(), findsNothing);
  });

  testWidgets('not billed yet: when the bill generates, muted', (tester) async {
    final p = await seeded([
      card('c', 'Test card', dueDay: from(20).day, statementDay: from(2).day),
    ]);
    await pumpScreen(tester, p);
    final s = statusOf(p, 'c');
    expect(s.phase, CardBillPhase.notBilled);
    final text = cardBillSubtitle(s, withStatement: false);
    expect(text, startsWith('Bill generates '));
    final t = lineText(tester, text);
    final scheme = Theme.of(tester.element(shown(text))).colorScheme;
    expect(t.style?.color, scheme.onSurfaceVariant);
    expect(hasDot(tester, text), isFalse);
  });

  testWidgets('no due day: Set due day opens the cycle dialog and leaves '
      'the row closed; the row elsewhere still opens', (tester) async {
    final p = await seeded([card('c', 'Test card')]);
    final settings = SettingsProvider();
    await pumpScreen(tester, p, settings: settings);
    final link = find.text('Set due day');
    expect(link, findsOneWidget);
    final scheme = Theme.of(tester.element(link)).colorScheme;
    expect(
      tester.widget<Text>(link).style?.color,
      isNot(scheme.onSurfaceVariant),
    );

    await tester.tap(link);
    await tester.pumpAndSettle();
    expect(find.text('Statement and due dates'), findsOneWidget);
    expect(find.byKey(const ValueKey('cycle-due')), findsOneWidget);
    expect(settings.isAccountExpanded('c'), isFalse);

    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.text('Statement and due dates'), findsNothing);

    await tester.tap(find.text('Test card'));
    await tester.pumpAndSettle();
    expect(settings.isAccountExpanded('c'), isTrue);
  });

  testWidgets('owes nothing, in credit or unknown: no line', (tester) async {
    final p = await seeded([
      card('zero', 'Test zero', owes: 0, dueDay: from(6).day),
      card('credit', 'Test credit', owes: -1500, dueDay: from(6).day),
      card('unknown', 'Test unknown', owes: null, dueDay: from(6).day),
      card('nodayzero', 'Test no day', owes: 0),
    ]);
    await pumpScreen(tester, p);
    expect(find.text('Nothing due'), findsNWidgets(2));
    expect(find.textContaining(' credit balance'), findsOneWidget);
    expect(find.textContaining('Due '), findsNothing);
    expect(find.textContaining('Overdue'), findsNothing);
    expect(find.textContaining('Next bill'), findsNothing);
    expect(find.text('Set due day'), findsNothing);
  });

  testWidgets('an EMI card: amount, then the due line, then the EMI facts', (
    tester,
  ) async {
    final plan = EmiPlan(
      id: 'phone',
      label: 'Test phone',
      principal: 60000,
      months: 10,
      ratePct: 0,
      gstPct: 0,
      firstBill: from(20),
      setupDay: from(-5),
    );
    final p = await seeded([
      card(
        'c',
        'Test card',
        owes: 80000,
        dueDay: from(6).day,
        emiPlans: [plan],
      ),
    ]);
    await pumpScreen(tester, p);
    final s = statusOf(p, 'c');
    final text = cardBillSubtitle(s, withStatement: false);
    final due = shown(text);
    // The row's name-over-figure column: the screen's totals also print
    // minus amounts.
    final row = find.ancestor(of: due, matching: find.byType(Column)).first;
    final amount = find.descendant(
      of: row,
      matching: find.textContaining('−₹'),
    );
    final emi = find.descendant(
      of: row,
      matching: find.textContaining('EMI not billed yet'),
    );
    expect(amount, findsOneWidget);
    expect(due, findsOneWidget);
    expect(emi, findsOneWidget);
    final ya = tester.getTopLeft(amount).dy;
    final yd = tester.getTopLeft(due).dy;
    final ye = tester.getTopLeft(emi).dy;
    expect(ya < yd, isTrue, reason: 'due line under the amount');
    expect(yd < ye, isTrue, reason: 'EMI facts under the due line');
  });

  testWidgets('every state at 360dp and 1.6x text: wraps, no overflow', (
    tester,
  ) async {
    final due = from(6);
    final plan = EmiPlan(
      id: 'phone',
      label: 'Test phone',
      principal: 60000,
      months: 10,
      ratePct: 0,
      gstPct: 0,
      firstBill: from(20),
      setupDay: from(-5),
    );
    final p = await seeded([
      card('a', 'Test card six days', dueDay: due.day),
      card('b', 'Test card two days', dueDay: from(2).day),
      card('c', 'Test card overdue', dueDay: from(-3).day),
      card(
        'd',
        'Test card paid',
        dueDay: due.day,
        statementDay: from(-12).day,
        billPaidMonth: monthKey(due),
      ),
      card(
        'e',
        'Test card not billed',
        dueDay: from(20).day,
        statementDay: from(2).day,
      ),
      card('f', 'Test card no due day'),
      card('g', 'Test card nothing', owes: 0, dueDay: due.day),
      card('h', 'Test card credit', owes: -1500, dueDay: due.day),
      card(
        'i',
        'Test card EMI',
        owes: 80000,
        dueDay: due.day,
        emiPlans: [plan],
      ),
    ]);
    await pumpScreen(tester, p, width: 360, height: 5000, scale: 1.6);
    expect(tester.takeException(), isNull);
    for (final id in ['a', 'b', 'c', 'e', 'i']) {
      final text = cardBillSubtitle(statusOf(p, id), withStatement: false);
      expect(shown(text), findsWidgets, reason: id);
    }
    expect(shown(cardBillNextLine(statusOf(p, 'd'))), findsOneWidget);
    expect(shown('Set due day'), findsOneWidget);
    // Lines wrap inside the row rather than shrinking: full 12sp at 1.6x,
    // and two lines tall where the row is too narrow for one.
    final overdue = cardBillSubtitle(statusOf(p, 'c'), withStatement: false);
    final t = lineText(tester, overdue);
    expect(t.maxLines, isNull);
    expect(t.overflow, isNull);
    expect(tester.getSize(shown(overdue)).width, lessThanOrEqualTo(360));
  });
}
