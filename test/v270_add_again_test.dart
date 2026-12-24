import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:expense_tracker/models/account.dart';
import 'package:expense_tracker/models/card_rewards.dart';
import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/screens/add_transaction_sheet.dart';
import 'package:expense_tracker/screens/transactions_screen.dart';
import 'package:expense_tracker/utils/format.dart';
import 'package:expense_tracker/widgets/transaction_tile.dart';

import 'v270_test_utils.dart';

/// v2.7.0 Add again: a saved row as a new entry dated now, from the edit
/// sheet and from the selection bar.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(resetStore);

  /// An imported card payment carrying everything Add again leaves behind.
  Future<(FinanceProvider, String)> cardRow() async {
    final p = await loaded();
    final card = await p.addAccount(
      name: 'Demo Card',
      type: AccountType.creditCard,
    );
    await p.setCardRewards(
      card,
      const CardRewards(
        groups: [
          RewardGroup(id: 'gF', name: 'Food', categoryIds: {'food'}, rate: 5),
        ],
        baseRate: 1,
      ),
    );
    await p.restoreTransactions([
      Tx(
        id: 'r1',
        type: TxType.expense,
        categoryId: 'food',
        amount: 640.5,
        note: 'Team lunch',
        date: DateTime(2026, 9, 12, 13),
        countIn: DateTime(2026, 10, 1),
        source: TxSource.sms,
        smsBody:
            'Rs 640.50 spent on card XX0000 at LARKSPUR BISTRO on 12-09-26',
        sender: 'AD-DEMOBK',
        externalRef: '702215948831',
        balanceAfter: 9000,
        tags: const ['Weekend'],
        cashbackOff: true,
        people: const [SplitShare(name: 'Tara', amount: 300)],
        myShare: 340.5,
        rewardGroup: 'gF',
        rewardPickedAt: DateTime(2026, 9, 12, 14),
        receivedAt: DateTime(2026, 9, 12, 13),
      ),
    ]);
    await p.assignAccount('r1', card);
    return (p, card);
  }

  testWidgets('from the edit sheet: a new entry dated now with what was paid '
      'and nothing of the alert, the split or the links', (tester) async {
    final (p, card) = await cardRow();
    final before = rowOf(p, 'r1');
    await openSheet(tester, p, existing: before);
    final started = DateTime.now();
    await pickMenu(tester, 'Add again');
    expect(find.text('Edit transaction'), findsNothing);
    expect(find.text('Add transaction'), findsOneWidget);
    expect(textOf(tester, 'Amount'), '640.50');
    expect(textOf(tester, 'Paid to'), 'Larkspur Bistro');
    await save(tester);

    expect(p.transactions, hasLength(2));
    final t = p.transactions.firstWhere((t) => t.id != 'r1');
    expect(t.type, TxType.expense);
    expect(t.categoryId, 'food');
    expect(t.amount, 640.5);
    expect(t.payee, 'Larkspur Bistro');
    expect(p.rowTitleFor(t), p.rowTitleFor(before));
    expect(t.note, 'Team lunch');
    expect(t.tags, ['Weekend']);
    expect(p.accountForKey(t.acctKey)!.id, card);
    expect(t.cashbackOff, isTrue);
    expect(t.date.difference(started).inMinutes.abs(), lessThan(2));
    expect(t.countIn, isNull);
    expect(t.source, TxSource.manual);
    expect(t.smsBody, isEmpty);
    expect(t.smsMerchant, isEmpty);
    expect(t.sender, isEmpty);
    expect(t.externalRef, isNull);
    expect(t.balanceAfter, isNull);
    expect(t.receivedAt, isNull);
    expect(t.people, isEmpty);
    expect(t.myShare, isNull);
    expect(t.rewardGroup, isNull);
    // The row it came from is as it was, and the add offers its Undo.
    expect(rowOf(p, 'r1').toJson(), before.toJson());
    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    expect(p.transactions.single.id, 'r1');
  });

  testWidgets('a clean copy closes without asking, and adds nothing', (
    tester,
  ) async {
    final (p, _) = await cardRow();
    await openSheet(tester, p, existing: rowOf(p, 'r1'));
    await pickMenu(tester, 'Add again');
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Discard changes?'), findsNothing);
    expect(find.byType(BottomSheet), findsNothing);
    expect(p.transactions, hasLength(1));
  });

  testWidgets('with typed changes it asks to save first; Delete still only '
      'deletes', (tester) async {
    final (p, _) = await cardRow();
    await openSheet(tester, p, existing: rowOf(p, 'r1'));
    await tester.enterText(field('Note (optional)'), 'Changed');
    for (final item in ['Add again', 'Save as favourite']) {
      await pickMenu(tester, item);
      expect(find.text('Save your changes first'), findsOneWidget);
      expect(find.text('Edit transaction'), findsOneWidget);
      await tester.pump(const Duration(seconds: 6));
      await tester.pumpAndSettle();
    }
    expect(p.favourites, isEmpty);
    await pickMenu(tester, 'Delete transaction');
    expect(p.transactions, isEmpty);
    expect(find.text('Add transaction'), findsNothing);
  });

  testWidgets("a host sheet gets the copy's Undo offer", (tester) async {
    final (p, _) = await cardRow();
    final offers = <String>[];
    await openSheet(
      tester,
      p,
      existing: rowOf(p, 'r1'),
      onUndoable: (message, undo, {required icon, required tone}) =>
          offers.add(message),
    );
    await pickMenu(tester, 'Add again');
    await save(tester);
    expect(offers, ['Added Food & Dining · ${fmtMoney(640.5)}']);
  });

  testWidgets('a points wallet row opens in points and saves the same rupees, '
      'still counted', (tester) async {
    final p = await loaded();
    final wallet = await p.addAccount(
      name: 'Coins',
      type: AccountType.wallet,
      holdsPoints: true,
      pointValue: 0.25,
    );
    final id = await p.addTransaction(
      type: TxType.expense,
      categoryId: 'food',
      amount: 125,
      note: '',
      date: DateTime(2026, 9, 12, 13),
      walletCounted: true,
    );
    await p.assignAccount(id, wallet);
    await openSheet(tester, p, existing: rowOf(p, id));
    await pickMenu(tester, 'Add again');
    expect(textOf(tester, 'Points'), '500');
    await save(tester);
    final t = p.transactions.firstWhere((t) => t.id != id);
    expect(t.amount, 125);
    expect(t.walletCounted, isTrue);
    expect(p.accountForKey(t.acctKey)!.id, wallet);
  });

  test(
    'a closed account is left out, and its wallet setting with it',
    () async {
      final p = await loaded();
      final bank = await p.addAccount(
        name: 'Plum Bank',
        type: AccountType.bank,
      );
      final id = await p.addTransaction(
        type: TxType.expense,
        categoryId: 'food',
        amount: 90,
        note: '',
        date: DateTime(2026, 9, 12, 13),
      );
      await p.assignAccount(id, bank);
      expect(TxPrefill.again(rowOf(p, id), p).accountId, bank);
      await p.deleteAccount(bank);
      expect(TxPrefill.again(rowOf(p, id), p).accountId, isNull);
    },
  );

  testWidgets('a prefilled closed account is dropped by the form', (
    tester,
  ) async {
    final p = await loaded();
    final wallet = await p.addAccount(name: 'Coins', type: AccountType.wallet);
    await p.addAccount(name: 'Plum Bank', type: AccountType.bank);
    await p.closeAccount(wallet);
    await openSheet(
      tester,
      p,
      prefill: TxPrefill(
        categoryId: 'food',
        amount: 90,
        accountId: wallet,
        walletCounted: true,
      ),
    );
    await save(tester);
    expect(p.transactions.single.acctKey, isNull);
    expect(p.transactions.single.walletCounted, isFalse);
  });

  testWidgets('exactDate keeps its time', (tester) async {
    final p = await loaded();
    final at = DateTime(2026, 9, 12, 7, 41, 23, 500);
    await openSheet(
      tester,
      p,
      prefill: TxPrefill(categoryId: 'food', amount: 90, exactDate: at),
    );
    await save(tester);
    expect(p.transactions.single.date, at);
  });

  test('a category that is gone reads as Other of its own direction', () async {
    final p = await loaded();
    final row = Tx(
      id: 'x',
      type: TxType.expense,
      categoryId: 'cat_gone',
      amount: 10,
      note: '',
      date: DateTime(2026, 9, 1),
    );
    expect(TxPrefill.again(row, p).categoryId, 'other_expense');
  });

  test('the copy is titled as the row is, its own name for the merchant '
      'included', () async {
    final p = await loaded();
    Tx row(String merchant) => Tx(
      id: merchant,
      type: TxType.expense,
      categoryId: 'food',
      amount: 10,
      note: '',
      date: DateTime(2026, 9, 1),
      source: TxSource.sms,
      smsMerchant: merchant,
    );
    String payee(String merchant) => TxPrefill.again(row(merchant), p).payee;
    expect(payee("TARA'S KITCHEN"), "Tara's Kitchen");
    await p.setMerchantAlias("tara's kitchen", 'Lakeside lunch');
    await p.setMerchantAlias('larkspur mart', 'Corner shop');
    // Typed, the first would key as "tara s kitchen" and lose the name.
    expect(payee("TARA'S KITCHEN"), 'Lakeside lunch');
    expect(payee('LARKSPUR MART'), 'Larkspur Mart');
    for (final m in ["TARA'S KITCHEN", 'LARKSPUR MART']) {
      final id = await p.addTransaction(
        type: TxType.expense,
        categoryId: 'food',
        amount: 10,
        note: '',
        date: DateTime(2026, 9, 2),
        payee: payee(m),
      );
      expect(p.rowTitleFor(rowOf(p, id)), p.rowTitleFor(row(m)));
    }
  });

  testWidgets('a copy on an odd point value saves the exact rupees', (
    tester,
  ) async {
    final p = await loaded();
    for (final value in [3.0, 1.5]) {
      final wallet = await p.addAccount(
        name: 'Coins $value',
        type: AccountType.wallet,
        holdsPoints: true,
        pointValue: value,
      );
      final id = await p.addTransaction(
        type: TxType.expense,
        categoryId: 'food',
        amount: 100,
        note: '',
        date: DateTime(2026, 9, 12, 13),
      );
      await p.assignAccount(id, wallet);
      final had = {for (final t in p.transactions) t.id};
      await openSheet(tester, p, existing: rowOf(p, id));
      await pickMenu(tester, 'Add again');
      await save(tester);
      final t = p.transactions.firstWhere((t) => !had.contains(t.id));
      expect(t.amount, 100);
      await tester.pumpWidget(const SizedBox());
    }
  });

  test('not offered in review, to sort, on a paired leg or on a repayment', () {
    Tx row({
      bool pending = false,
      String? pairId,
      String category = 'food',
      TxType type = TxType.expense,
    }) => Tx(
      id: 'x',
      type: type,
      categoryId: category,
      amount: 10,
      note: '',
      date: DateTime(2026, 9, 1),
      pending: pending,
      pairId: pairId,
    );
    expect(canAddAgain(row()), isTrue);
    expect(canAddAgain(row(category: kPaidForOthersCategoryId)), isTrue);
    expect(canAddAgain(row(pending: true)), isFalse);
    expect(canAddAgain(row(pairId: 'p1')), isFalse);
    expect(canAddAgain(row(category: kToSortExpenseId)), isFalse);
    expect(
      canAddAgain(row(category: kToSortIncomeId, type: TxType.income)),
      isFalse,
    );
    expect(
      canAddAgain(row(category: kRepaidToMeCategoryId, type: TxType.income)),
      isFalse,
    );
  });

  testWidgets('the menu on a repayment holds Delete alone', (tester) async {
    final p = await loaded();
    final id = await p.addTransaction(
      type: TxType.income,
      categoryId: kRepaidToMeCategoryId,
      amount: 400,
      note: '',
      date: DateTime(2026, 9, 3, 9),
      repaidBy: 'Tara',
    );
    await openSheet(tester, p, existing: rowOf(p, id));
    await tester.tap(find.byTooltip('Transaction actions'));
    await tester.pumpAndSettle();
    expect(find.text('Delete transaction'), findsOneWidget);
    expect(find.text('Add again'), findsNothing);
    expect(find.text('Save as favourite'), findsNothing);
  });

  testWidgets('a category split part copies its own part, unsplit', (
    tester,
  ) async {
    final p = await loaded();
    final id = await p.addTransaction(
      type: TxType.expense,
      categoryId: 'food',
      amount: 500,
      note: '',
      payee: 'Larkspur Mart',
      date: DateTime(2026, 9, 12, 13),
    );
    await p.splitTransaction(id, const [
      (categoryId: 'food', amount: 200),
      (categoryId: 'transport', amount: 300),
    ]);
    final part = p.transactions.firstWhere((t) => t.categoryId == 'transport');
    await openSheet(tester, p, existing: part);
    await pickMenu(tester, 'Add again');
    await save(tester);
    expect(p.transactions, hasLength(3));
    final t = p.transactions.firstWhere((t) => t.splitId == null);
    expect(t.amount, 300);
    expect(t.categoryId, 'transport');
    expect(t.payee, 'Larkspur Mart');
  });

  group('the selection bar', () {
    Future<FinanceProvider> seeded() async {
      final p = await loaded();
      for (final (note, amount) in [('coffeerun', 120.0), ('busride', 45.0)]) {
        await p.addTransaction(
          type: TxType.expense,
          categoryId: 'food',
          amount: amount,
          note: note,
          date: DateTime(2026, 9, 16),
        );
      }
      await p.addTransaction(
        type: TxType.income,
        categoryId: kRepaidToMeCategoryId,
        amount: 400,
        note: 'payback',
        date: DateTime(2026, 9, 16),
        repaidBy: 'Tara',
      );
      return p;
    }

    Finder tile(String note) => find.byWidgetPredicate(
      (w) => w is TransactionTile && w.tx.note == note,
    );
    final again = find.byKey(const ValueKey('bulk-more-again'));

    Future<void> openMore(WidgetTester tester) async {
      await tester.tap(find.byTooltip('More actions'));
      await tester.pumpAndSettle();
    }

    testWidgets('offers Add again for one row, and ends the selection', (
      tester,
    ) async {
      final p = await seeded();
      await pumpApp(tester, p, const TransactionsScreen());
      await tester.longPress(tile('coffeerun'));
      await tester.pumpAndSettle();
      await openMore(tester);
      await tester.tap(again);
      await tester.pumpAndSettle();
      expect(find.text('Add transaction'), findsOneWidget);
      expect(textOf(tester, 'Amount'), '120.00');
      await save(tester);
      expect(p.transactions.where((t) => t.note == 'coffeerun'), hasLength(2));
      expect(find.byTooltip('Clear selection'), findsNothing);
    });

    testWidgets('not for two rows, nor for a repayment', (tester) async {
      final p = await seeded();
      await pumpApp(tester, p, const TransactionsScreen());
      await tester.longPress(tile('coffeerun'));
      await tester.pumpAndSettle();
      await tester.tap(tile('busride'));
      await tester.pumpAndSettle();
      await openMore(tester);
      expect(again, findsNothing);
      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();
      await tester.tap(tile('busride'));
      await tester.tap(tile('coffeerun'));
      await tester.pumpAndSettle();
      await tester.longPress(tile('payback'));
      await tester.pumpAndSettle();
      await openMore(tester);
      expect(find.byKey(const ValueKey('bulk-more-tags')), findsOneWidget);
      expect(again, findsNothing);
    });
  });
}
