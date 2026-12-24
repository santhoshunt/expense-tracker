import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:expense_tracker/models/account.dart';
import 'package:expense_tracker/models/spend_budget.dart';
import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/providers/settings_provider.dart';
import 'package:expense_tracker/screens/add_transaction_sheet.dart'
    show canAddAgain;
import 'package:expense_tracker/services/backup_service.dart';
import 'package:expense_tracker/services/home_widgets_service.dart';
import 'package:expense_tracker/services/recurring_detector.dart';
import 'package:expense_tracker/services/review_queue.dart';
import 'package:expense_tracker/services/savings_goal.dart';
import 'package:expense_tracker/services/sms_parser.dart';
import 'package:expense_tracker/services/transfer_pairing.dart';
import 'package:expense_tracker/utils/search_text.dart';

/// Borrow, lend and pay back: money between the user and a person is never
/// income or spending, each person has one net figure, and nothing the app
/// does by itself (pairing, refunds, splits, reminders, rules) touches it.
/// Names and amounts are made up.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    setCustomCategories(const []);
    setBuiltinOverrides(const {});
  });

  final sep = DateTime(2026, 9);

  Future<FinanceProvider> loaded() async {
    final p = FinanceProvider();
    await p.load();
    return p;
  }

  Tx row(FinanceProvider p, String id) => [
    ...p.transactions,
    ...p.pendingTransactions,
  ].firstWhere((t) => t.id == id);

  Future<String> add(
    FinanceProvider p,
    String category,
    double amount, {
    int day = 1,
    List<SplitShare> people = const [],
    String? repaidBy,
    SplitShare? owedTo,
    List<String> tags = const [],
    DateTime? countIn,
    String payee = '',
    String note = '',
  }) => p.addTransaction(
    type: categoryById(category).type,
    categoryId: category,
    amount: amount,
    note: note,
    payee: payee,
    date: DateTime(2026, 9, day, 10),
    people: people,
    repaidBy: repaidBy,
    owedTo: owedTo,
    tags: tags,
    countIn: countIn,
  );

  /// Money lent to [name].
  Future<String> lend(
    FinanceProvider p,
    String name,
    double amount, {
    int day = 1,
    List<String> tags = const [],
  }) => add(
    p,
    kPaidForOthersCategoryId,
    amount,
    day: day,
    tags: tags,
    people: [SplitShare(name: name, amount: amount)],
  );

  Future<String> borrow(
    FinanceProvider p,
    String name,
    double amount, {
    int day = 1,
    List<String> tags = const [],
    DateTime? countIn,
  }) => add(
    p,
    kBorrowedCategoryId,
    amount,
    day: day,
    tags: tags,
    countIn: countIn,
    owedTo: SplitShare(name: name, amount: amount),
  );

  Future<String> payBack(
    FinanceProvider p,
    String name,
    double amount, {
    int day = 10,
    List<String> tags = const [],
  }) =>
      add(p, kPaidBackCategoryId, amount, day: day, tags: tags, repaidBy: name);

  Future<String> repaid(
    FinanceProvider p,
    String name,
    double amount, {
    int day = 10,
  }) => add(p, kRepaidToMeCategoryId, amount, day: day, repaidBy: name);

  /// A dinner [name] owes [share] of.
  Future<String> dinner(
    FinanceProvider p,
    String name,
    double share, {
    int day = 1,
  }) => add(
    p,
    'food',
    share * 2,
    day: day,
    people: [SplitShare(name: name, amount: share)],
  );

  PersonBalance of(FinanceProvider p, String name) =>
      p.peopleBalances.firstWhere((b) => b.key == personKey(name));

  /// What [name] owes, below zero what the user owes them.
  double net(FinanceProvider p, String name) {
    final b = of(p, name);
    expect(b.owed == 0 || b.credit == 0, isTrue, reason: 'one side only');
    return b.owed - b.credit;
  }

  group('model', () {
    final base = Tx(
      id: 'a',
      type: TxType.income,
      categoryId: kBorrowedCategoryId,
      amount: 500,
      note: '',
      date: DateTime(2026, 9, 1),
      owedTo: const SplitShare(
        name: 'Ravi',
        amount: 500,
        settled: true,
        paid: 200,
      ),
    );

    test('owedTo round trips in JSON, and only when present', () {
      final back = Tx.fromJson(
        jsonDecode(jsonEncode(base.toJson())) as Map<String, dynamic>,
      );
      expect(back.owedTo, base.owedTo);
      expect(
        base.copyWith(clearOwedTo: true).toJson().containsKey('owedTo'),
        isFalse,
      );
      // Anything that is not a person with an amount reads as nobody.
      for (final bad in [
        'Ravi',
        7,
        <Object>[],
        <String, Object>{'name': 1},
      ]) {
        expect(Tx.fromJson(base.toJson()..['owedTo'] = bad).owedTo, isNull);
      }
    });

    test('copyWith and the SMS body migration keep it', () {
      expect(base.copyWith(note: 'x').owedTo, base.owedTo);
      final legacy = Tx(
        id: 'b',
        type: TxType.income,
        categoryId: kBorrowedCategoryId,
        amount: 500,
        note: 'Rs 500 credited',
        date: DateTime(2026, 9, 1),
        source: TxSource.sms,
        owedTo: base.owedTo,
      );
      expect(legacy.migrateSmsBodyFromNote().owedTo, base.owedTo);
    });

    test('Borrowed is a money-in transfer, Paid back a money-out one', () {
      expect(categoryById(kBorrowedCategoryId).type, TxType.income);
      expect(categoryById(kPaidBackCategoryId).type, TxType.expense);
      expect(isTransferCategory(kBorrowedCategoryId), isTrue);
      expect(isTransferCategory(kPaidBackCategoryId), isTrue);
      expect(kCategories.last.id, 'other_income');
    });
  });

  group('who a row may name', () {
    test('money lent names one person, for all of it', () async {
      final p = await loaded();
      final one = row(p, await lend(p, ' Arun ', 500));
      expect(one.isLent, isTrue);
      expect(one.person, 'Arun');
      expect(one.myShare, isNull, reason: 'nothing counts twice');

      final two = await add(
        p,
        kPaidForOthersCategoryId,
        500,
        people: const [
          SplitShare(name: 'Arun', amount: 200),
          SplitShare(name: 'Priya', amount: 300),
        ],
      );
      expect(row(p, two).people, isEmpty);
      final part = await add(
        p,
        kPaidForOthersCategoryId,
        500,
        people: const [SplitShare(name: 'Arun', amount: 200)],
      );
      expect(row(p, part).people, isEmpty);
      expect(net(p, 'Arun'), 500);
    });

    test('a split bill moved to Paid for Others never grows a share', () async {
      final p = await loaded();
      final part = await dinner(p, 'Arun', 1000);
      await p.setCategoryForMany({part}, kPaidForOthersCategoryId);
      expect(row(p, part).people, isEmpty, reason: 'they owed half of it');

      // One person owed all of it already: they still owe the same.
      final whole = await add(
        p,
        'food',
        700,
        people: const [SplitShare(name: 'Zoya', amount: 700)],
      );
      expect(net(p, 'Zoya'), 700);
      await p.setCategoryForMany({whole}, kPaidForOthersCategoryId);
      expect(row(p, whole).isLent, isTrue);
      expect(net(p, 'Zoya'), 700);
      expect(p.expenseInMonth(sep), 0);
    });

    test('a borrowed row owes its whole amount, whatever it is', () async {
      final p = await loaded();
      final id = await borrow(p, 'Ravi', 500);
      await p.updateTransaction(row(p, id).copyWith(amount: 800));
      expect(row(p, id).owedTo!.amount, 800);
      expect(net(p, 'Ravi'), -800);

      // Nowhere else, and nothing in Borrowed but owedTo.
      await p.setCategoryForMany({id}, 'gift');
      expect(row(p, id).owedTo, isNull);
      expect(p.peopleBalances, isEmpty);
    });

    test('Repaid to me and Paid back name who, no other category', () async {
      final p = await loaded();
      final id = await payBack(p, 'Ravi', 300);
      expect(row(p, id).person, 'Ravi');
      await p.setCategoryForMany({id}, 'food');
      expect(row(p, id).repaidBy, isNull);
    });

    test('a part of a category split names nobody', () async {
      final p = await loaded();
      final id = await add(p, 'food', 900);
      final split = await p.splitTransaction(id, const [
        (categoryId: 'food', amount: 400),
        (categoryId: kPaidForOthersCategoryId, amount: 500),
      ]);
      final part = split.afterIds[1];
      await p.updateTransaction(
        row(
          p,
          part,
        ).copyWith(people: const [SplitShare(name: 'Arun', amount: 500)]),
      );
      expect(row(p, part).person, isNull);
      expect(p.peopleBalances, isEmpty);
    });

    test('a bulk change without a name counts toward nobody', () async {
      final p = await loaded();
      final back = await add(p, 'food', 400);
      final got = await add(p, 'gift', 600);
      await p.setCategoryForMany({back}, kPaidBackCategoryId);
      await p.setCategoryForMany({got}, kBorrowedCategoryId);
      expect(p.peopleBalances, isEmpty);
      expect(p.totalYouOwe, 0);
      expect(p.expenseInMonth(sep), 0);
      expect(p.incomeInMonth(sep), 0);
      // Until one is added.
      await p.updateTransaction(row(p, back).copyWith(repaidBy: 'Ravi'));
      expect(net(p, 'Ravi'), 400);
    });
  });

  group('money rules', () {
    test('borrowing and lending move the account, not income or '
        'spending', () async {
      final p = await loaded();
      final accounts = {
        for (final type in [
          AccountType.bank,
          AccountType.savings,
          AccountType.creditCard,
        ])
          type: await p.addAccount(name: type.name, type: type),
      };
      for (final type in [AccountType.bank, AccountType.savings]) {
        final id = accounts[type]!;
        double at() => p.accountBalance(p.accountById(id)!);
        expect(at(), 0);
        await p.assignAccount(await borrow(p, 'Ravi', 900), id);
        expect(at(), 900, reason: '${type.name}: borrowed money came in');
        await p.assignAccount(await lend(p, 'Arun', 250), id);
        expect(at(), 650, reason: '${type.name}: lent money went out');
        await p.assignAccount(await payBack(p, 'Ravi', 100), id);
        expect(at(), 550, reason: '${type.name}: paid back');
      }
      // A card owes from a stated figure on, so its row comes after one.
      final card = accounts[AccountType.creditCard]!;
      await p.setManualBalance(card, 0);
      final onCard = await p.addTransaction(
        type: TxType.expense,
        categoryId: kPaidForOthersCategoryId,
        amount: 700,
        note: '',
        date: DateTime.now().add(const Duration(milliseconds: 200)),
        countIn: DateTime(2026, 9, 5),
        people: const [SplitShare(name: 'Arun', amount: 700)],
      );
      await p.assignAccount(onCard, card);
      expect(p.accountOutstanding(p.accountById(card)!), 700);

      expect(p.incomeInMonth(sep), 0);
      expect(p.expenseInMonth(sep), 0);
      expect(p.balance, 0, reason: 'income less spending');
      expect(p.expenseByDayInMonth(sep), isEmpty);
      // Tracked as transfers, as Repaid to me is.
      expect(p.transferInInMonth(sep), 1800);
      expect(p.transferOutInMonth(sep), 1400);
    });

    test('on a savings account money between people keeps its own '
        'direction', () {
      Tx t(String category, {List<SplitShare> people = const []}) => Tx(
        id: category,
        type: categoryById(category).type,
        categoryId: category,
        amount: 100,
        note: '',
        date: DateTime(2026, 9, 1),
        people: people,
      );
      expect(signedForSavings(t(kSavingsTransferCategoryId)), 100);
      expect(signedForSavings(t(kRepaidToMeCategoryId)), 100);
      expect(signedForSavings(t(kPaidForOthersCategoryId)), -100);
      expect(
        signedForSavings(
          t(
            kPaidForOthersCategoryId,
            people: const [SplitShare(name: 'Arun', amount: 100)],
          ),
        ),
        -100,
      );
    });

    test('paying back, in part or in full, is in no spending figure', () async {
      final p = await loaded();
      final group = await p.addGroup(label: 'Shared', color: Colors.teal);
      await p.assignCategoryToGroup(kPaidForOthersCategoryId, group);
      await p.assignCategoryToGroup('food', group);
      await p.addBudget(
        name: 'Picked',
        limit: 5000,
        mode: BudgetMode.include,
        // Paid back is not offered, but a file may hold it.
        categoryIds: {kPaidForOthersCategoryId, kPaidBackCategoryId, 'food'},
      );
      await p.addBudget(
        name: 'Hills trip',
        limit: 5000,
        mode: BudgetMode.exclude,
        categoryIds: {},
        tag: 'Hills trip',
        range: DateTimeRange(
          start: DateTime(2026, 9, 1),
          end: DateTime(2026, 9, 30),
        ),
      );
      await add(p, 'food', 300, tags: ['Hills trip']);
      // No person named: a plain transfer, counted as it always was.
      await add(p, kPaidForOthersCategoryId, 40, tags: ['Hills trip']);

      Object figures() => [
        p.expenseInMonth(sep),
        p.expenseInYear(2026),
        p.balance,
        [for (final e in p.expenseByCategory(sep)) (e.key.id, e.value)],
        [for (final (g, v) in p.groupSpendInMonth(sep)) (g?.id, v)],
        [for (final t in p.expenseByTagInMonth(sep)) (t.tag, t.spent)],
        [for (final t in p.tagSummaries) (t.tag, t.spent)],
        for (final b in p.budgets) ...[
          p.budgetSpentFor(b, sep),
          p.budgetSpendByDay(b),
          [for (final e in p.budgetBreakdownFor(b, sep)) (e.key.id, e.value)],
        ],
        p.spendOnDay(DateTime(2026, 9, 10)).spent,
      ].toString();

      final before = figures();
      expect(before, contains('340.0'), reason: 'the ₹40 still counts');
      await borrow(p, 'Ravi', 1000, tags: ['Hills trip']);
      await payBack(p, 'Ravi', 250, tags: ['Hills trip']);
      expect(figures(), before);
      await payBack(p, 'Ravi', 750, tags: ['Hills trip']);
      expect(net(p, 'Ravi'), 0);
      expect(figures(), before);
      await lend(p, 'Arun', 500, tags: ['Hills trip']);
      expect(figures(), before);
      for (final b in p.budgets) {
        for (final t in p.transactions) {
          if (t.person != null) expect(p.countsTowardBudget(t, b), isFalse);
        }
      }
    });

    test('one net figure: both ways, across zero, and overpaid', () async {
      final p = await loaded();
      await dinner(p, 'Arun', 1000);
      await lend(p, 'arun', 500, day: 2);
      expect(net(p, 'Arun'), 1500);
      await borrow(p, 'Arun', 600, day: 3);
      expect(net(p, 'Arun'), 900);
      await borrow(p, 'Arun', 1200, day: 4);
      expect(net(p, 'Arun'), -300, reason: 'crossed zero');
      expect(p.totalOwed, 0);
      expect(p.totalYouOwe, 300);

      // Each repayment pays its own side, oldest first.
      await repaid(p, 'Arun', 1100);
      await payBack(p, 'Arun', 700);
      final b = of(p, 'Arun');
      expect([for (final s in b.open) s.left], [400]);
      expect([for (final s in b.mine) s.left], [1100]);
      expect(net(p, 'Arun'), -700);
      expect([for (final t in b.repayments) t.amount], [700, 1100]);

      // Money beyond a side's debts counts on the other side.
      await payBack(p, 'Arun', 1300, day: 12);
      expect(of(p, 'Arun').mine, isEmpty);
      expect(of(p, 'Arun').paidExtraToThem, 200);
      expect(net(p, 'Arun'), 600, reason: 'their ₹400 and my ₹200 extra');
      await repaid(p, 'Arun', 1000, day: 13);
      // ₹600 beyond their bills, of which ₹200 is my extra coming back.
      expect(of(p, 'Arun').paidExtra, 400);
      expect(of(p, 'Arun').paidExtraToThem, 0);
      expect(net(p, 'Arun'), -400);
    });

    test('what someone paid beyond their bills is owed to them', () async {
      final p = await loaded();
      await dinner(p, 'Priya', 1000);
      await repaid(p, 'Priya', 1250);
      expect(net(p, 'Priya'), -250);
      expect(p.totalYouOwe, 250);
      // Paying it back clears it, with no debt open on either side.
      await payBack(p, 'Priya', 250, day: 11);
      expect(net(p, 'Priya'), 0);
      // The next bill is owed in full again only once the extra is used.
      await dinner(p, 'Priya', 400, day: 14);
      expect(net(p, 'Priya'), 400);
    });

    test('who owes the user comes first, then who the user owes', () async {
      final p = await loaded();
      await borrow(p, 'Ravi', 900);
      await borrow(p, 'Meena', 2000);
      await lend(p, 'Arun', 100);
      await lend(p, 'Zoya', 300);
      await lend(p, 'Kabir', 50);
      await repaid(p, 'Kabir', 50);
      expect(
        [for (final b in p.peopleBalances) b.name],
        ['Zoya', 'Arun', 'Meena', 'Ravi', 'Kabir'],
      );
      expect(p.totalOwed, 400);
      expect(p.totalYouOwe, 2900);
    });

    test('settling and its Undo work on each side and on both', () async {
      final p = await loaded();
      final bill = await dinner(p, 'Arun', 1000);
      final loan = await borrow(p, 'Arun', 600);
      final lent = await lend(p, 'Arun', 300, day: 2);
      await payBack(p, 'Arun', 200);

      final one = await p.settleShares('Arun', billId: loan);
      expect(one.single.id, loan);
      expect(row(p, loan).owedTo!.settled, isTrue);
      expect(row(p, loan).owedTo!.paid, 200, reason: 'what was paid of it');
      expect(p.billOwed(loan), 0);
      expect(net(p, 'Arun'), 1300, reason: 'the ₹200 is not freed');
      // So the next loan is owed in full.
      final next = await borrow(p, 'Arun', 100, day: 20);
      expect(p.billOwed(next), 100);
      await p.deleteTransaction(next);

      await p.restoreEditedTransactions(one);
      expect(net(p, 'Arun'), 900);

      final all = await p.settleShares('Arun');
      expect({for (final t in all) t.id}, {bill, loan, lent});
      expect(net(p, 'Arun'), 0);
      expect(of(p, 'Arun').settled, hasLength(3));
      await p.restoreEditedTransactions(all);
      expect(net(p, 'Arun'), 900);
    });

    test('a row in review counts toward nobody', () async {
      final p = await loaded();
      await p.importTransactions([
        Tx(
          id: 'wait',
          type: TxType.income,
          categoryId: kBorrowedCategoryId,
          amount: 500,
          note: '',
          date: DateTime(2026, 9, 2),
          source: TxSource.sms,
          pending: true,
          owedTo: const SplitShare(name: 'Ravi', amount: 500),
        ),
      ], replace: false);
      expect(p.peopleBalances, isEmpty);
      await p.confirmTransaction('wait');
      expect(net(p, 'Ravi'), -500);
    });

    test('Count in moves no debt', () async {
      final p = await loaded();
      final id = await borrow(p, 'Ravi', 500, countIn: DateTime(2026, 11));
      expect(net(p, 'Ravi'), -500);
      expect(p.transferInInMonth(sep), 0);
      expect(p.transferInInMonth(DateTime(2026, 11)), 500);
      expect(of(p, 'Ravi').mine.single.bill.id, id);
    });
  });

  test('a Repaid to me row filed as money out counts as it did before '
      'Paid back', () async {
    final p = await loaded();
    await p.addBudget(
      name: 'Hills trip',
      limit: 5000,
      mode: BudgetMode.exclude,
      categoryIds: {},
      tag: 'Hills trip',
      range: DateTimeRange(
        start: DateTime(2026, 9, 1),
        end: DateTime(2026, 9, 30),
      ),
    );
    await dinner(p, 'Arun', 500);
    // Nothing on screen makes one, but a file may hold it.
    await p.addTransaction(
      type: TxType.expense,
      categoryId: kRepaidToMeCategoryId,
      amount: 200,
      note: '',
      date: DateTime(2026, 9, 5),
      repaidBy: 'Arun',
      tags: const ['Hills trip'],
    );
    expect(net(p, 'Arun'), 300);
    expect(p.expenseByTagInMonth(sep).single.spent, 200);
    expect(p.tagSummaries.single.spent, 200);
    expect(p.budgetSpentFor(p.budgets.single, sep), 200);
  });

  test(
    'only a loan or pay back named by hand is kept from the rules',
    () async {
      final p = await loaded();
      Tx sms(String id, String category) => Tx(
        id: id,
        type: categoryById(category).type,
        categoryId: category,
        amount: 300,
        note: '',
        smsBody: 'Rs 300 $id',
        date: DateTime(2026, 9, 1),
        source: TxSource.sms,
      );
      await p.importTransactions([
        sms('back', kPaidBackCategoryId),
        sms('repaid', kRepaidToMeCategoryId),
        sms('bill', 'food'),
      ], replace: false);
      for (final id in ['back', 'repaid']) {
        await p.updateTransaction(row(p, id).copyWith(repaidBy: 'Arun'));
      }
      await p.updateTransaction(
        row(
          p,
          'bill',
        ).copyWith(people: const [SplitShare(name: 'Arun', amount: 100)]),
      );
      expect(row(p, 'back').userCategorized, isTrue);
      expect(row(p, 'repaid').userCategorized, isFalse, reason: 'as it was');
      expect(row(p, 'bill').userCategorized, isFalse, reason: 'as it was');
    },
  );

  group('linking money out', () {
    test('a payment becomes a pay back and leaves spending; Undo puts it '
        'back', () async {
      final p = await loaded();
      await borrow(p, 'Ravi', 1000);
      final upi = await add(p, 'food', 400, day: 5, payee: 'Ravi K');
      expect(p.expenseInMonth(sep), 400);
      final before = await p.linkRepayment(upi, ' Ravi ');
      expect(row(p, upi).categoryId, kPaidBackCategoryId);
      expect(row(p, upi).repaidBy, 'Ravi');
      expect(p.expenseInMonth(sep), 0);
      expect(net(p, 'Ravi'), -600);
      await p.restoreEditedTransactions([before!]);
      expect(row(p, upi).categoryId, 'food');
      expect(p.expenseInMonth(sep), 400);
      expect(net(p, 'Ravi'), -1000);
    });

    test('only a whole, plain payment is offered', () async {
      final p = await loaded();
      final now = DateTime(2026, 9, 26);
      final plain = await add(p, 'food', 900, day: 20);
      final moved = await add(p, kTransferOutCategoryId, 1000, day: 20);
      // None of these.
      await dinner(p, 'Arun', 500, day: 20);
      await lend(p, 'Arun', 1000, day: 20);
      await payBack(p, 'Ravi', 1000, day: 20);
      await add(p, kSavingsTransferCategoryId, 1000, day: 20);
      await add(p, 'gift', 1000, day: 20);
      final cut = await add(p, 'food', 1000, day: 20);
      await p.splitTransaction(cut, const [
        (categoryId: 'food', amount: 400),
        (categoryId: 'bills', amount: 600),
      ]);
      final refunded = await add(p, 'shopping', 1000, day: 20);
      final back = await add(p, 'other_income', 200, day: 21);
      await p.linkRefund(back, refunded);
      await p.addTransaction(
        type: TxType.expense,
        categoryId: 'food',
        amount: 1000,
        note: '',
        date: DateTime(2026, 5, 1),
      );
      final offered = p.repaymentCandidates(near: 1000, out: true, now: now);
      expect([for (final t in offered) t.id], [moved, plain]);
      expect(await p.linkRepayment(refunded, 'Ravi'), isNull);
      // The money-in list is what it was.
      expect([
        for (final t in p.repaymentCandidates(near: 1000, now: now)) t.id,
      ], containsAll([back]));
    });
  });

  group('what the app does by itself', () {
    Tx sms(
      String id,
      TxType type,
      double amount, {
      required String key,
      String? category,
      SplitShare? owedTo,
      String? repaidBy,
      List<SplitShare> people = const [],
      bool pending = false,
    }) => Tx(
      id: id,
      type: type,
      categoryId:
          category ??
          (type == TxType.expense ? 'other_expense' : 'other_income'),
      amount: amount,
      note: '',
      date: DateTime(2026, 9, 5, 10),
      source: TxSource.sms,
      acctKey: key,
      owedTo: owedTo,
      repaidBy: repaidBy,
      people: people,
      pending: pending,
    );

    test('never pairs a debt or its repayment as a transfer', () {
      List<PairSuggestion> pairs(Tx a, Tx b) => suggestTransferPairs(
        [a, b],
        dismissed: const {},
        accountFor: (_) => null,
      );
      const arun = SplitShare(name: 'Arun', amount: 500);
      final credit = sms('in', TxType.income, 500, key: 'KVB:1', pending: true);
      final debit = sms(
        'out',
        TxType.expense,
        500,
        key: 'KVB:2',
        pending: true,
      );
      expect(pairs(debit, credit), hasLength(1), reason: 'the plain pair');
      for (final other in [
        sms(
          'lent',
          TxType.expense,
          500,
          key: 'KVB:2',
          category: kPaidForOthersCategoryId,
          people: [arun],
        ),
        sms(
          'back',
          TxType.expense,
          500,
          key: 'KVB:2',
          category: kPaidBackCategoryId,
          repaidBy: 'Arun',
        ),
      ]) {
        expect(pairs(other, credit), isEmpty, reason: other.id);
      }
      expect(
        pairs(
          debit,
          sms(
            'got',
            TxType.income,
            500,
            key: 'KVB:1',
            category: kBorrowedCategoryId,
            owedTo: arun,
          ),
        ),
        isEmpty,
      );
    });

    test('holds an alert against a typed loan as it does against a typed '
        'repayment', () async {
      ParsedTxn alert(TxType type) => ParsedTxn(
        type: type,
        amount: 500,
        merchant: '',
        date: DateTime(2026, 9, 5, 12),
        ref: 'R${type.name}',
        categoryId: type == TxType.expense ? 'other_expense' : 'other_income',
        sender: 'VM-KVBANK',
        rawBody: 'Rs.500 moved, a/c XX1111',
        acctKey: 'KVB:1111',
      );
      Future<HoldReason?> held(
        TxType type,
        Future<String> Function(FinanceProvider p) typed,
      ) async {
        SharedPreferences.setMockInitialValues({});
        final p = await loaded();
        // The account has a confirmed row, so nothing else holds the alert.
        await p.importTransactions([
          sms('seed', TxType.expense, 7, key: 'KVB:1111'),
        ], replace: false);
        await typed(p);
        await p.addImported([alert(type)]);
        return p.reviewQueue({}).held.keys.firstOrNull;
      }

      final asRepayment = await held(
        TxType.income,
        (p) => repaid(p, 'Arun', 500, day: 5),
      );
      expect(asRepayment, HoldReason.duplicate);
      expect(
        await held(TxType.income, (p) => borrow(p, 'Arun', 500, day: 5)),
        asRepayment,
      );
      expect(
        await held(TxType.expense, (p) => lend(p, 'Arun', 500, day: 5)),
        asRepayment,
      );
      expect(
        await held(TxType.expense, (p) => payBack(p, 'Arun', 500, day: 5)),
        asRepayment,
      );
      // Never the other direction, which would be a transfer's other leg.
      expect(
        await held(TxType.income, (p) => lend(p, 'Arun', 500, day: 5)),
        isNull,
      );
      expect(
        await held(TxType.expense, (p) => borrow(p, 'Arun', 500, day: 5)),
        isNull,
      );
    });

    test('takes no refund and is no refund', () async {
      final p = await loaded();
      final lent = await lend(p, 'Arun', 500, day: 2);
      final back = await payBack(p, 'Ravi', 500, day: 2);
      final got = await borrow(p, 'Ravi', 200, day: 3);
      final money = await add(p, 'other_income', 200, day: 4);
      final bought = await add(p, 'shopping', 900, day: 2);
      for (final (refund, purchase) in [
        (money, lent),
        (money, back),
        (got, bought),
      ]) {
        final r = row(p, refund);
        await p.updateTransaction(r.copyWith(refundOf: purchase));
        expect(p.isLinkedRefund(row(p, refund)), isFalse);
        await p.updateTransaction(r);
      }
      expect(p.incomeInMonth(sep), 200);
      expect(p.expenseInMonth(sep), 900);
    });

    test('is never cut into parts, and no part is ever one', () async {
      final p = await loaded();
      for (final id in [
        await lend(p, 'Arun', 500),
        await borrow(p, 'Ravi', 500),
        await payBack(p, 'Ravi', 500),
      ]) {
        expect(p.canSplit(row(p, id)), isFalse);
      }
      for (final id in kPersonCategoryIds) {
        final c = categoryById(id);
        expect(isSplitPartCategory(c, c.type), isFalse, reason: id);
      }
      final cut = await add(p, 'food', 900);
      final split = await p.splitTransaction(cut, const [
        (categoryId: 'food', amount: 400),
        (categoryId: 'bills', amount: 500),
      ]);
      expect(
        await p.setCategoryForMany({split.afterIds[1]}, kPaidBackCategoryId),
        0,
      );
    });

    test('pays no reminder', () async {
      final now = DateTime.now();
      for (final person in [true, false]) {
        SharedPreferences.setMockInitialValues({});
        final p = await loaded();
        await p.addReminder(
          name: 'Gym',
          dayOfMonth: now.day,
          expectedAmount: 500,
          categoryId: kPaidForOthersCategoryId,
        );
        await p.addTransaction(
          type: TxType.expense,
          categoryId: kPaidForOthersCategoryId,
          amount: 500,
          note: '',
          date: now,
          people: [if (person) const SplitShare(name: 'Arun', amount: 500)],
        );
        // Without a person it pays, as it always did.
        expect(
          p.reminders.single.lastPaidMonth,
          person ? isNull : isNotNull,
          reason: 'named: $person',
        );
      }
    });

    test('is not added again, and is no subscription', () async {
      final p = await loaded();
      for (final id in [
        await lend(p, 'Arun', 500),
        await borrow(p, 'Ravi', 500),
        await payBack(p, 'Ravi', 500),
      ]) {
        final t = row(p, id).copyWith(note: 'Lunch money');
        expect(canAddAgain(t), isFalse);
        expect(subscriptionKeyOf(t), isNull);
      }
      final plain = await add(p, kPaidForOthersCategoryId, 20, note: 'Chit');
      expect(canAddAgain(row(p, plain)), isTrue);
      expect(subscriptionKeyOf(row(p, plain)), isNotNull);
    });

    test('a rule never moves a row a person was named on', () async {
      final p = await loaded();
      await p.importTransactions([
        Tx(
          id: 'sms1',
          type: TxType.expense,
          categoryId: kPaidForOthersCategoryId,
          amount: 300,
          note: '',
          smsBody: 'Rs 300 paid to QWERTYCORP',
          date: DateTime(2026, 9, 1),
          source: TxSource.sms,
        ),
      ], replace: false);
      await p.updateTransaction(
        row(
          p,
          'sms1',
        ).copyWith(people: const [SplitShare(name: 'Arun', amount: 300)]),
      );
      await p.addRule('qwertycorp', 'food');
      expect(row(p, 'sms1').person, 'Arun');
      expect(net(p, 'Arun'), 300);
    });

    test('search finds a borrowed row by its lender', () async {
      final p = await loaded();
      final t = row(p, await borrow(p, 'Ravi', 500));
      expect(searchHaystack(t), contains('ravi'));
      expect(searchMatchNote(t, 'ravi'), isNull, reason: 'the row shows it');
    });
  });

  group('the categories stay what they are', () {
    TxCategory edited(String id, TxType type, {bool transfer = false}) =>
        TxCategory(
          id: id,
          label: 'Mine',
          icon: Icons.group,
          color: kNoCategoryColor,
          type: type,
          isTransfer: transfer,
        );

    test('their direction and transfer flag are locked, their name is '
        'not', () async {
      final p = await loaded();
      for (final id in [
        kBorrowedCategoryId,
        kPaidBackCategoryId,
        kPaidForOthersCategoryId,
      ]) {
        final was = categoryById(id);
        await p.overrideBuiltinCategory(
          id: id,
          label: 'Mine',
          icon: Icons.group,
          color: kNoCategoryColor,
          type: was.type == TxType.expense ? TxType.income : TxType.expense,
          isTransfer: false,
        );
        final now = categoryById(id);
        expect(now.label, 'Mine');
        expect(now.type, was.type, reason: id);
        expect(now.isTransfer, isTrue, reason: id);
      }
    });

    test('a Paid for Others changed before keeps the change, through a '
        'rename and a restore', () async {
      setBuiltinOverrides({
        kPaidForOthersCategoryId: edited(
          kPaidForOthersCategoryId,
          TxType.expense,
        ),
      });
      final p = await loaded();
      setBuiltinOverrides({
        kPaidForOthersCategoryId: edited(
          kPaidForOthersCategoryId,
          TxType.expense,
        ),
      });
      expect(FinanceProvider.canLend, isFalse);
      final id = await add(p, kPaidForOthersCategoryId, 500);
      expect(p.expenseInMonth(sep), 500);
      await p.overrideBuiltinCategory(
        id: kPaidForOthersCategoryId,
        label: 'Treats',
        icon: Icons.group,
        color: kNoCategoryColor,
        type: TxType.expense,
        isTransfer: false,
      );
      expect(p.expenseInMonth(sep), 500);

      final data = jsonDecode(jsonEncode(p.exportData()));
      setBuiltinOverrides(const {});
      final fresh = await loaded();
      await fresh.importData(data as Map<String, dynamic>, replace: true);
      expect(fresh.expenseInMonth(sep), 500);
      expect(categoryById(kPaidForOthersCategoryId).label, 'Treats');

      // Someone named there owes it as on any bill: the debt is the same.
      await p.updateTransaction(
        row(
          p,
          id,
        ).copyWith(people: const [SplitShare(name: 'Arun', amount: 500)]),
      );
      expect(net(p, 'Arun'), 500);
      expect(p.expenseInMonth(sep), 0);
      await p.resetBuiltinCategory(kPaidForOthersCategoryId);
      expect(FinanceProvider.canLend, isTrue);
      expect(row(p, id).isLent, isTrue);
      expect(net(p, 'Arun'), 500);
    });

    test('Borrowed and Paid back are in no group', () async {
      final p = await loaded();
      expect(p.isGroupable(categoryById(kBorrowedCategoryId)), isFalse);
      expect(p.isGroupable(categoryById(kPaidBackCategoryId)), isFalse);
      expect(p.isGroupable(categoryById(kPaidForOthersCategoryId)), isTrue);
      expect(p.isGroupable(categoryById(kRepaidToMeCategoryId)), isTrue);
    });

    test('a reminder never follows its category into Paid back', () async {
      final p = await loaded();
      final cat = await p.addCategory(
        label: 'Dues',
        type: TxType.expense,
        icon: Icons.flight,
        color: kNoCategoryColor,
      );
      await p.addReminder(name: 'Dues', dayOfMonth: 5, categoryId: cat);
      await p.deleteCategory(cat, moveTo: kPaidBackCategoryId);
      expect(p.reminders.single.categoryId, 'other_expense');
    });
  });

  group('backups', () {
    Future<(FinanceProvider, List<String>)> filled() async {
      final p = await loaded();
      final ids = [
        await lend(p, 'Arun', 500),
        await borrow(p, 'Ravi', 900),
        await payBack(p, 'Ravi', 200),
        await borrow(p, 'Meena', 100, day: 4),
      ];
      await p.settleShares('Ravi');
      expect(row(p, ids[1]).owedTo!.paid, 200);
      return (p, ids);
    }

    Object people(FinanceProvider p) => [
      for (final b in p.peopleBalances)
        (b.name, b.owed, b.credit, b.settled.length, b.repayments.length),
    ].toString();

    test('JSON brings everything back, replaced or merged', () async {
      final (p, ids) = await filled();
      final data = jsonDecode(jsonEncode(p.exportData()));
      expect(data['version'], FinanceProvider.backupVersion);
      for (final replace in [true, false]) {
        SharedPreferences.setMockInitialValues({});
        final fresh = await loaded();
        await fresh.importData(data as Map<String, dynamic>, replace: replace);
        expect(people(fresh), people(p), reason: 'replace: $replace');
        for (final id in ids) {
          expect(row(fresh, id).owedTo, row(p, id).owedTo);
          expect(row(fresh, id).people, row(p, id).people);
          expect(row(fresh, id).repaidBy, row(p, id).repaidBy);
        }
      }
    });

    test('a relaunch keeps it', () async {
      final (p, _) = await filled();
      final again = await loaded();
      expect(people(again), people(p));
    });

    test('CSV brings it back', () async {
      final (p, _) = await filled();
      final csv = BackupService.buildCsv(p);
      expect(csv, contains('Ravi:900.00:settled:200.00'));
      SharedPreferences.setMockInitialValues({});
      final fresh = await loaded();
      await fresh.importTransactions(
        BackupService.txsFromCsv(csv),
        replace: false,
      );
      expect(people(fresh), people(p));
    });

    test('a CSV row without the person is a plain transfer', () async {
      final p = await loaded();
      await p.importTransactions(
        BackupService.txsFromCsv(
          [
            'id,date,type,category,amount',
            'c1,2026-09-01T00:00:00.000,income,borrowed,500.00',
            'c2,2026-09-01T00:00:00.000,expense,paid_back,400.00',
          ].join('\r\n'),
        ),
        replace: false,
      );
      expect(row(p, 'c1').categoryId, kBorrowedCategoryId);
      expect(p.peopleBalances, isEmpty);
      expect(p.incomeInMonth(sep), 0);
      expect(p.expenseInMonth(sep), 0);
    });

    test('an amount owed past the limit rejects the file', () async {
      final (p, _) = await filled();
      final data =
          jsonDecode(jsonEncode(p.exportData())) as Map<String, dynamic>;
      final rows = (data['transactions'] as List).cast<Map<String, dynamic>>();
      rows.firstWhere((r) => r['owedTo'] != null)['owedTo']['paid'] = 1e15;
      await expectLater(
        p.importData(data, replace: true),
        throwsFormatException,
      );
    });
  });

  test('the widget snapshot adds what the user owes and keeps its '
      'keys', () async {
    final p = await loaded();
    final s = SettingsProvider();
    await s.load();
    Map<String, dynamic> owed() =>
        buildHomeWidgetSnapshot(
              p,
              s,
              DateTime(2026, 9, 20),
              const [],
              patterns: const [],
            )['owed']
            as Map<String, dynamic>;
    expect(owed(), {'total': 0, 'youOwe': 0, 'count': 0, 'people': isEmpty});
    await borrow(p, 'Ravi', 900);
    expect(owed()['youOwe'], 900);
    expect(owed()['count'], 0);
    await lend(p, 'Arun', 500);
    // Net per person: this ₹100 comes off what Arun owes.
    await borrow(p, 'Arun', 100);
    expect(owed(), {
      'total': 400,
      'youOwe': 900,
      'count': 1,
      'people': [
        {'name': 'Arun', 'owed': 400},
      ],
    });
  });
}
