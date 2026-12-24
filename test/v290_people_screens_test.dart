import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/screens/add_transaction_sheet.dart';
import 'package:expense_tracker/screens/category_management.dart';
import 'package:expense_tracker/screens/dashboard_screen.dart';
import 'package:expense_tracker/screens/people_screen.dart';
import 'package:expense_tracker/screens/search_screen.dart';
import 'package:expense_tracker/screens/transactions_screen.dart';
import 'package:expense_tracker/utils/format.dart';
import 'package:expense_tracker/widgets/transaction_tile.dart';

import 'dashboard_test_utils.dart';
import 'v270_test_utils.dart';

/// Who owes who on screen: the page, a person's sheet, the add sheet's
/// person field, the Overview card, search and the row line. Names and
/// amounts are made up.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(resetStore);

  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);

  Future<String> add(
    FinanceProvider p,
    String category,
    double amount, {
    SplitShare? owedTo,
    List<SplitShare> people = const [],
    String? repaidBy,
    String note = '',
  }) => p.addTransaction(
    type: categoryById(category).type,
    categoryId: category,
    amount: amount,
    note: note,
    date: today,
    people: people,
    owedTo: owedTo,
    repaidBy: repaidBy,
  );

  Future<String> lend(
    FinanceProvider p,
    String name,
    double amount, {
    String note = '',
  }) => add(
    p,
    kPaidForOthersCategoryId,
    amount,
    note: note,
    people: [SplitShare(name: name, amount: amount)],
  );

  Future<String> borrow(
    FinanceProvider p,
    String name,
    double amount, {
    String note = '',
  }) => add(
    p,
    kBorrowedCategoryId,
    amount,
    note: note,
    owedTo: SplitShare(name: name, amount: amount),
  );

  PersonBalance of(FinanceProvider p, String name) =>
      p.peopleBalances.firstWhere((b) => b.key == personKey(name));

  Future<void> openPerson(
    WidgetTester tester,
    FinanceProvider p,
    String name,
  ) async {
    await pumpApp(tester, p, const PeopleScreen());
    await tester.tap(find.text(name));
    await tester.pumpAndSettle();
  }

  Future<void> pickAction(WidgetTester tester, String label) async {
    await tester.tap(find.byTooltip('Person actions'));
    await tester.pumpAndSettle();
    await tester.tap(find.text(label).last);
    await tester.pumpAndSettle();
  }

  group('the page', () {
    testWidgets('says which way in words, for each total and each '
        'person', (tester) async {
      final p = await loaded();
      await lend(p, 'Arun', 1500);
      await borrow(p, 'Ravi', 400);
      await lend(p, 'Meena', 250);
      await borrow(p, 'Meena', 250);
      await lend(p, 'Zoya', 80);
      await add(p, kRepaidToMeCategoryId, 80, repaidBy: 'Zoya');
      await pumpApp(tester, p, const PeopleScreen());

      expect(find.text("You're owed"), findsOneWidget);
      // The total's own label, and Ravi's.
      expect(find.text('You owe'), findsNWidgets(2));
      expect(find.text('Owes you'), findsOneWidget);
      expect(find.text(fmtMoney(1500)), findsNWidgets(2));
      expect(find.text(fmtMoney(400)), findsNWidgets(2));
      // Even is not settled: two debts are still open.
      expect(find.text('Even'), findsOneWidget);
      expect(find.text('Settled (1)'), findsOneWidget);
      expect(find.text('Zoya'), findsNothing);
    });

    testWidgets('one side only leaves the other at zero', (tester) async {
      final p = await loaded();
      await borrow(p, 'Ravi', 400);
      await pumpApp(tester, p, const PeopleScreen());
      expect(find.text('Nobody owes anything right now.'), findsNothing);
      expect(find.text(fmtMoney(0)), findsOneWidget);
      expect(find.text(fmtMoney(400)), findsNWidgets(2));
    });

    testWidgets('I lent and I borrowed start an entry with a To or a From '
        'field', (tester) async {
      final p = await loaded();
      await pumpApp(tester, p, const PeopleScreen());
      await tester.tap(find.text('I lent'));
      await tester.pumpAndSettle();
      expect(find.text('Money I lent'), findsOneWidget);
      await tester.enterText(field('Amount'), '500');
      // Asked for here, though Paid for Others alone does not need one.
      await save(tester);
      expect(find.text('Enter who you lent it to'), findsOneWidget);
      expect(p.transactions, isEmpty);
      await tester.enterText(field('To'), 'Arun');
      await save(tester);
      expect(p.transactions.single.isLent, isTrue);
      expect(of(p, 'Arun').owed, 500);

      await tester.tap(find.text('I borrowed'));
      await tester.pumpAndSettle();
      await tester.enterText(field('Amount'), '200');
      await save(tester);
      expect(find.text('Enter who lent it to you'), findsOneWidget);
      expect(p.transactions, hasLength(1));
      await tester.enterText(field('From'), 'Ravi');
      await save(tester);
      expect(of(p, 'Ravi').credit, 200);
      expect(p.expenseInMonth(today), 0);
      expect(p.incomeInMonth(today), 0);
    });
  });

  group('a person', () {
    testWidgets('the user owes: Pay back leads, with Undo', (tester) async {
      final p = await loaded();
      await borrow(p, 'Ravi', 400);
      await openPerson(tester, p, 'Ravi');
      expect(find.text('You owe ${fmtMoney(400)}'), findsOneWidget);
      expect(find.text('You owe them'), findsOneWidget);
      expect(find.text('They owe you'), findsNothing);
      expect(find.text('Record repayment'), findsNothing);

      await tester.tap(find.text('Pay back'));
      await tester.pumpAndSettle();
      expect(textOf(tester, 'Amount'), '400.00');
      expect(textOf(tester, 'To'), 'Ravi');
      await tester.enterText(field('Amount'), '150');
      await save(tester);
      expect(of(p, 'Ravi').credit, 250);
      expect(find.text('Recorded a repayment to Ravi'), findsOneWidget);
      await tester.tap(find.text('Undo'));
      await tester.pumpAndSettle();
      expect(of(p, 'Ravi').credit, 400);
    });

    testWidgets('Link a payment files money out as a pay back, with '
        'Undo', (tester) async {
      final p = await loaded();
      await borrow(p, 'Ravi', 400);
      final upi = await add(p, 'food', 400, note: 'UPI Ravi');
      await add(p, 'gift', 400, note: 'Not this');
      await openPerson(tester, p, 'Ravi');
      await tester.tap(find.text('Link a payment'));
      await tester.pumpAndSettle();
      expect(find.text('Which payment went to Ravi?'), findsOneWidget);
      expect(find.textContaining('Not this'), findsNothing);
      await tester.tap(find.textContaining('UPI Ravi'));
      await tester.pumpAndSettle();
      expect(p.expenseInMonth(today), 0);
      expect(of(p, 'Ravi').credit, 0);
      await tester.tap(find.text('Undo'));
      await tester.pumpAndSettle();
      expect(p.expenseInMonth(today), 400);
      expect(rowOf(p, upi).categoryId, 'food');
    });

    testWidgets('debts both ways are listed apart, with their sums, and the '
        'other repayment is in the menu', (tester) async {
      final p = await loaded();
      await lend(p, 'Meena', 900, note: 'Tickets');
      await borrow(p, 'Meena', 300, note: 'Groceries');
      await openPerson(tester, p, 'Meena');
      expect(find.text('Owes you ${fmtMoney(600)}'), findsOneWidget);
      expect(find.text('They owe you ${fmtMoney(900)}'), findsOneWidget);
      expect(find.text('You owe them ${fmtMoney(300)}'), findsOneWidget);
      expect(find.text('Record repayment'), findsOneWidget);

      // Paying back the ₹300 while the net is theirs.
      await pickAction(tester, 'Pay back');
      expect(textOf(tester, 'Amount'), '300.00');
      await save(tester);
      expect(of(p, 'Meena').mine, isEmpty);
      expect(of(p, 'Meena').owed, 900);
    });

    testWidgets('even with debts open offers to settle them all, with '
        'Undo', (tester) async {
      final p = await loaded();
      await lend(p, 'Meena', 250);
      await borrow(p, 'Meena', 250);
      await openPerson(tester, p, 'Meena');
      // The sheet's header, over the row's own word behind it.
      expect(find.text('Even'), findsNWidgets(2));
      expect(find.text('Link a payment'), findsNothing);
      await tester.tap(find.text('Mark all settled'));
      await tester.pumpAndSettle();
      expect(of(p, 'Meena').settled, hasLength(2));
      expect(find.text('Marked Meena settled'), findsOneWidget);
      await tester.tap(find.text('Undo'));
      await tester.pumpAndSettle();
      expect(of(p, 'Meena').open, hasLength(1));
      expect(of(p, 'Meena').mine, hasLength(1));
    });

    testWidgets('settling what the user owes, and money paid beyond the '
        'debts', (tester) async {
      final p = await loaded();
      await lend(p, 'Priya', 100);
      await add(p, kRepaidToMeCategoryId, 350, repaidBy: 'Priya');
      await borrow(p, 'Priya', 500);
      await openPerson(tester, p, 'Priya');
      expect(find.text('You owe ${fmtMoney(750)}'), findsOneWidget);
      expect(find.text('They paid extra'), findsOneWidget);
      expect(
        find.text('${fmtMoney(250)} more than they owed you'),
        findsOneWidget,
      );
      await tester.tap(find.widgetWithText(TextButton, 'Settle').first);
      await tester.pumpAndSettle();
      expect(find.text('Marked what you owed Priya settled'), findsOneWidget);
      // The extra is still owed back, so nothing says they are settled.
      expect(of(p, 'Priya').credit, 250);
      expect(find.text('Settled (1)'), findsNothing);

      // It is settled on its own line, or with everything else.
      for (final all in [false, true]) {
        await openPerson(tester, p, 'Priya');
        if (all) {
          await pickAction(tester, 'Mark all settled');
          expect(find.text('Marked Priya settled'), findsOneWidget);
        } else {
          await tester.tap(find.widgetWithText(TextButton, 'Settle'));
          await tester.pumpAndSettle();
          expect(find.text('Settled the extra Priya paid'), findsOneWidget);
        }
        expect(of(p, 'Priya').credit, 0);
        expect(find.text('Settled (1)'), findsOneWidget);
        await tester.tap(find.text('Undo'));
        await tester.pumpAndSettle();
        expect(of(p, 'Priya').credit, 250);
        await tester.pumpWidget(const SizedBox());
      }
    });

    testWidgets('Lend and Borrow start with their name', (tester) async {
      final p = await loaded();
      await lend(p, 'Arun', 100);
      for (final (action, label) in [('Lend', 'To'), ('Borrow', 'From')]) {
        await openPerson(tester, p, 'Arun');
        await pickAction(tester, action);
        expect(textOf(tester, label), 'Arun');
        await tester.enterText(field('Amount'), '40');
        await save(tester);
        await tester.pumpWidget(const SizedBox());
      }
      expect(of(p, 'Arun').open, hasLength(2));
      expect(of(p, 'Arun').mine, hasLength(1));
    });
  });

  group('the add sheet', () {
    testWidgets('an edit keeps who, and that it was settled part-paid', (
      tester,
    ) async {
      final p = await loaded();
      final lent = await lend(p, 'Arun', 500);
      final got = await borrow(p, 'Ravi', 900);
      await add(p, kPaidBackCategoryId, 200, repaidBy: 'Ravi');
      await p.settleShares('Ravi');
      await p.settleShares('Arun');

      await openSheet(tester, p, existing: rowOf(p, got));
      await tester.enterText(field('Note (optional)'), 'For the deposit');
      await save(tester);
      expect(
        rowOf(p, got).owedTo,
        const SplitShare(name: 'Ravi', amount: 900, settled: true, paid: 200),
      );
      expect(of(p, 'Ravi').credit, 0);
      expect(of(p, 'Ravi').owed, 0, reason: 'the ₹200 stays spent on it');

      await tester.pumpWidget(const SizedBox());
      await openSheet(tester, p, existing: rowOf(p, lent));
      expect(textOf(tester, 'To'), 'Arun');
      await tester.enterText(field('Amount'), '650');
      await save(tester);
      expect(
        rowOf(p, lent).people.single,
        const SplitShare(name: 'Arun', amount: 650, settled: true),
      );
    });

    testWidgets('a new name on a settled loan is a new debt', (tester) async {
      final p = await loaded();
      final got = await borrow(p, 'Ravi', 900);
      await p.settleShares('Ravi');
      await openSheet(tester, p, existing: rowOf(p, got));
      await tester.enterText(field('From'), 'Kabir');
      await save(tester);
      expect(of(p, 'Kabir').credit, 900);
    });

    testWidgets('Transfer never starts on Borrowed or Paid back', (
      tester,
    ) async {
      final p = await loaded();
      // The most used by far.
      await borrow(p, 'Ravi', 90000);
      await add(p, kPaidBackCategoryId, 90000, repaidBy: 'Ravi');
      await openSheet(tester, p);
      await tester.tap(find.text('Transfer'));
      await tester.pumpAndSettle();
      expect(field('From'), findsNothing);
      expect(field('To'), findsNothing);
      expect(find.text('Card bill · money out'), findsOneWidget);
    });

    testWidgets('To is optional on Paid for Others, and a name shows no '
        'subscription', (tester) async {
      final p = await loaded();
      await openSheet(
        tester,
        p,
        prefill: const TxPrefill(
          categoryId: kPaidForOthersCategoryId,
          amount: 60,
          note: 'Chit',
        ),
      );
      final extras = find.byKey(const ValueKey('fold-extras'));
      await tapShown(tester, extras);
      expect(find.text('Subscription'), findsOneWidget);
      await tester.enterText(field('To'), 'Arun');
      await tester.pumpAndSettle();
      expect(find.text('Subscription'), findsNothing);
      await tester.enterText(field('To'), '');
      await save(tester);
      expect(p.transactions.single.person, isNull);
      expect(p.peopleBalances, isEmpty);
    });

    testWidgets('a typed name asks before it is thrown away', (tester) async {
      final p = await loaded();
      final id = await borrow(p, 'Ravi', 900);
      await openSheet(tester, p, existing: rowOf(p, id));
      await tester.enterText(field('From'), 'Kabir');
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('Discard changes?'), findsOneWidget);
    });
  });

  testWidgets('the Overview card shows a line for each side, and shows when '
      'the user only owes', (tester) async {
    final p = await loaded();
    // Until there is a payment the Overview is a welcome.
    await add(p, 'food', 90, note: 'coffee');
    await pumpApp(tester, p, const DashboardScreen());
    expect(find.text('Who owes who'), findsNothing);

    await borrow(p, 'Ravi', 400);
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('Who owes who'),
      300,
      scrollable: verticalScrollable(),
    );
    expect(find.text('You owe'), findsOneWidget);
    expect(find.text('Ravi'), findsOneWidget);
    expect(find.text("You're owed"), findsNothing);

    await lend(p, 'Arun', 1500);
    await lend(p, 'Zoya', 20);
    await tester.pumpAndSettle();
    expect(find.text("You're owed"), findsOneWidget);
    expect(find.text('Arun and 1 more'), findsOneWidget);
    expect(find.text(fmtMoneyWhole(1520)), findsOneWidget);
    expect(find.text(fmtMoneyWhole(400)), findsOneWidget);
  });

  testWidgets('search says who the user owes', (tester) async {
    final p = await loaded();
    await borrow(p, 'Ravindra', 400);
    await lend(p, 'Ravina', 300);
    await pumpApp(tester, p, const SearchScreen());
    await tester.enterText(find.byType(TextField).first, 'ravi');
    await tester.pumpAndSettle(const Duration(milliseconds: 500));
    await tapShown(tester, find.text('People'));
    expect(find.text('Owes you'), findsOneWidget);
    expect(find.text('You owe'), findsOneWidget);
    expect(find.text(fmtMoneyWhole(400)), findsOneWidget);
  });

  testWidgets('a row says which way the debt goes', (tester) async {
    final p = await loaded();
    final ids = [
      await lend(p, 'Arun', 500),
      await borrow(p, 'Ravi', 900),
      await add(p, kPaidBackCategoryId, 200, repaidBy: 'Ravi'),
      await add(p, kBorrowedCategoryId, 75),
      await add(p, kPaidForOthersCategoryId, 60),
    ];
    await pumpApp(
      tester,
      p,
      ListView(
        children: [for (final id in ids) TransactionTile(tx: rowOf(p, id))],
      ),
    );
    expect(find.text('₹500 to get back · Arun'), findsOneWidget);
    expect(find.text('You owe ₹700 · Ravi'), findsOneWidget);
    expect(find.text('to Ravi'), findsOneWidget);
    expect(find.text('No person named'), findsOneWidget);
  });

  testWidgets('a group\'s list leaves out the money its total does', (
    tester,
  ) async {
    final p = await loaded();
    final group = await p.addGroup(label: 'Shared', color: Colors.teal);
    await p.assignCategoryToGroup(kPaidForOthersCategoryId, group);
    await add(p, kPaidForOthersCategoryId, 60, note: 'Plain one');
    await lend(p, 'Arun', 500, note: 'Lent one');
    expect(p.groupSpendInMonth(today).single.$2, 60);
    // The dashboard links here by bumping the token on a mounted screen.
    await pumpApp(tester, p, const TransactionsScreen());
    expect(find.text('Lent one'), findsOneWidget);
    await pumpApp(
      tester,
      p,
      TransactionsScreen(
        request: TxFilterRequest(groupId: group),
        filterToken: 1,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Plain one'), findsOneWidget);
    expect(find.text('Lent one'), findsNothing);
  });

  testWidgets('the editor says why Borrowed cannot change direction, and '
      'offers no group', (tester) async {
    final p = await loaded();
    for (final (id, says, grouped) in [
      (kBorrowedCategoryId, 'never counts as income', false),
      (kPaidBackCategoryId, 'never counts as spending', false),
      (kPaidForOthersCategoryId, 'never counts as spending', true),
    ]) {
      await pumpApp(
        tester,
        p,
        Builder(
          builder: (context) => TextButton(
            onPressed: () =>
                showCategoryDialog(context, existing: categoryById(id)),
            child: const Text('open'),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.textContaining(says), findsOneWidget, reason: id);
      expect(find.byKey(const ValueKey('category-direction')), findsNothing);
      expect(
        find.text('Groups are for expenses'),
        grouped ? findsNothing : findsOneWidget,
        reason: id,
      );
      await tester.pumpWidget(const SizedBox());
    }
  });
}
