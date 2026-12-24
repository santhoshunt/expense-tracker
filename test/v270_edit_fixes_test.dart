import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:expense_tracker/models/account.dart';
import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/services/sms_parser.dart';

import 'v270_test_utils.dart';

/// v2.7.0 fixes in the edit sheet: a settled, part-paid share keeps what
/// was paid of it, and Move to Cash and Unpair no longer lose typed changes.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(resetStore);

  group('a settled, part-paid bill', () {
    /// A ₹1,000 bill Tara owes ₹600 of, ₹400 repaid and the rest settled by
    /// hand, then a second bill she owes ₹500 of.
    Future<(FinanceProvider, String)> bills() async {
      final p = await loaded();
      final first = await p.addTransaction(
        type: TxType.expense,
        categoryId: 'food',
        amount: 1000,
        note: 'First bill',
        date: DateTime(2026, 9, 1, 20),
        people: const [SplitShare(name: 'Tara', amount: 600)],
      );
      await p.addTransaction(
        type: TxType.income,
        categoryId: kRepaidToMeCategoryId,
        amount: 400,
        note: '',
        date: DateTime(2026, 9, 3, 9),
        repaidBy: 'Tara',
      );
      await p.settleShares('Tara', billId: first);
      await p.addTransaction(
        type: TxType.expense,
        categoryId: 'food',
        amount: 900,
        note: 'Second bill',
        date: DateTime(2026, 9, 5, 20),
        people: const [SplitShare(name: 'Tara', amount: 500)],
      );
      expect(p.peopleBalances.single.owed, 500);
      return (p, first);
    }

    testWidgets('edited, does not free its repayment for the next bill', (
      tester,
    ) async {
      final (p, first) = await bills();
      await openSheet(tester, p, existing: rowOf(p, first));
      await tester.enterText(field('Note (optional)'), 'Dinner by the lake');
      await save(tester);
      expect(rowOf(p, first).note, 'Dinner by the lake');
      expect(rowOf(p, first).people.single.paid, 400);
      expect(p.peopleBalances.single.owed, 500);
    });

    testWidgets('keeps no more than the new amount', (tester) async {
      final (p, first) = await bills();
      await openSheet(tester, p, existing: rowOf(p, first));
      await tapShown(tester, find.byKey(const ValueKey('fold-split')));
      await tester.enterText(field('Owes'), '250');
      await save(tester);
      final share = rowOf(p, first).people.single;
      expect(share.settled, isTrue);
      expect(share.amount, 250);
      expect(share.paid, 250);
      expect(p.peopleBalances.single.owed, 350);
    });
  });

  testWidgets('Move to Cash with typed changes asks to save first and moves '
      'nothing', (tester) async {
    final p = await loaded();
    final at = DateTime(2026, 9, 14, 11, 22, 5, 410);
    await p.addImported([
      ParsedTxn(
        type: TxType.expense,
        amount: 2500,
        merchant: 'ATM',
        date: at,
        ref: '702215948831',
        categoryId: 'other_expense',
        sender: 'VM-PLUMBK',
        rawBody:
            'Rs.2500.00 withdrawn at ATM from a/c XX7314 on 14-09-26. '
            'RRN 702215948831. -Plum Bank',
        acctKey: 'PLUM:7314',
        arrivedAt: at,
      ),
    ]);
    await p.confirmAllPending();
    final id = p.transactions.single.id;
    await openSheet(tester, p, existing: p.transactions.single);
    await tester.enterText(field('Note (optional)'), 'For the plumber');
    await tapShown(tester, find.text('Move to Cash'));

    expect(find.text('Save your changes first'), findsOneWidget);
    expect(find.text('Edit transaction'), findsOneWidget);
    expect(textOf(tester, 'Note (optional)'), 'For the plumber');
    expect(rowOf(p, id).pairId, isNull);
    expect(p.accounts.where((a) => a.type == AccountType.cash), isEmpty);
    // Nothing is stuck: Save still works, once the toast is off it.
    await tester.pump(const Duration(seconds: 6));
    await tester.pumpAndSettle();
    await save(tester);
    expect(rowOf(p, id).note, 'For the plumber');
  });

  testWidgets('Unpair with typed changes asks to save first and unpairs '
      'nothing', (tester) async {
    final p = await loaded();
    final out = await p.addTransaction(
      type: TxType.expense,
      categoryId: kTransferOutCategoryId,
      amount: 700,
      note: '',
      date: DateTime(2026, 9, 2, 10),
    );
    final into = await p.addTransaction(
      type: TxType.income,
      categoryId: kTransferInCategoryId,
      amount: 700,
      note: '',
      date: DateTime(2026, 9, 2, 10, 1),
    );
    expect(await p.pairTransactions(out, into), isNotNull);
    await openSheet(tester, p, existing: rowOf(p, out));
    await tester.enterText(field('Note (optional)'), 'To the other bank');
    await tester.pump();
    await tapShown(tester, find.text('Unpair'));

    expect(find.text('Save your changes first'), findsOneWidget);
    expect(find.text('Edit transaction'), findsOneWidget);
    expect(rowOf(p, out).pairId, isNotNull);

    // With the text put back there is nothing to lose, and it unpairs.
    await tester.enterText(field('Note (optional)'), '');
    await tapShown(tester, find.text('Unpair'));
    expect(find.text('Edit transaction'), findsNothing);
    expect(rowOf(p, out).pairId, isNull);
  });
}
