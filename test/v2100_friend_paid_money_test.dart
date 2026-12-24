import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:expense_tracker/models/account.dart';
import 'package:expense_tracker/models/spend_budget.dart';
import 'package:expense_tracker/models/subscription_cycle.dart';
import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/screens/add_transaction_sheet.dart'
    show addedMessage, canAddAgain;
import 'package:expense_tracker/services/backup_service.dart';
import 'package:expense_tracker/services/merchant_stats.dart';
import 'package:expense_tracker/services/recurring_detector.dart';
import 'package:expense_tracker/services/refund_matching.dart';
import 'package:expense_tracker/services/sms_parser.dart';
import 'package:expense_tracker/services/transfer_pairing.dart';
import 'package:expense_tracker/utils/search_text.dart';

import 'v270_test_utils.dart' show loaded, resetStore, rowOf;
import 'v280_test_utils.dart' as gap;

/// Someone else paid: the user's share is spending like any other, on no
/// account, and owed to who paid. Paying them back never counts it again,
/// and nothing the app does by itself takes the row for a payment of the
/// user's. Names, merchants and amounts are made up.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(resetStore);
  tearDown(() => FinanceProvider.figuresClock = DateTime.now);

  final sep = DateTime(2026, 9);

  Future<String> add(
    FinanceProvider p,
    String category,
    double amount, {
    int day = 1,
    String? paidBy,
    String? repaidBy,
    List<SplitShare> people = const [],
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
    owedTo: paidBy == null ? null : SplitShare(name: paidBy, amount: amount),
    tags: tags,
    countIn: countIn,
  );

  Future<String> payBack(
    FinanceProvider p,
    String name,
    double amount, {
    int day = 10,
    List<String> tags = const [],
  }) =>
      add(p, kPaidBackCategoryId, amount, day: day, tags: tags, repaidBy: name);

  /// What [name] owes, below zero what the user owes them; 0 for nobody.
  double net(FinanceProvider p, String name) {
    final b = p.peopleBalances
        .where((b) => b.key == personKey(name))
        .firstOrNull;
    return b == null ? 0 : b.owed - b.credit;
  }

  /// An alert for ₹400 out of an account with a confirmed row, so only a
  /// twin can hold it.
  Tx seed() => Tx(
    id: 'seed',
    type: TxType.expense,
    categoryId: 'other_expense',
    amount: 7,
    note: '',
    date: DateTime(2026, 9, 1),
    source: TxSource.sms,
    acctKey: 'KVB:1111',
  );
  ParsedTxn alert(
    DateTime at, {
    TxType type = TxType.expense,
    String sender = 'VM-KVBANK',
  }) => ParsedTxn(
    type: type,
    amount: 400,
    merchant: '',
    date: at,
    ref: 'R400',
    categoryId: type == TxType.expense ? 'other_expense' : 'other_income',
    sender: sender,
    rawBody: 'Rs.400 moved, a/c XX1111',
    acctKey: 'KVB:1111',
  );

  group('the row', () {
    test('owes its whole amount, whatever it is edited to', () async {
      final p = await loaded();
      final id = await add(p, 'food', 400, paidBy: ' Ravi ');
      expect(rowOf(p, id).isFriendPaid, isTrue);
      expect(rowOf(p, id).person, 'Ravi');
      expect(net(p, 'Ravi'), -400);
      await p.updateTransaction(rowOf(p, id).copyWith(amount: 550));
      expect(rowOf(p, id).owedTo!.amount, 550);
      expect(net(p, 'Ravi'), -550);
      expect(p.expenseInMonth(sep), 550);
      expect(
        addedMessage(rowOf(p, id)),
        'Added Food & Dining · ₹550, paid by Ravi',
      );
    });

    test('only spending on no account, whole and unsplit, may name who '
        'paid', () async {
      final p = await loaded();
      final base = rowOf(p, await add(p, 'food', 400, paidBy: 'Ravi'));
      final bank = await p.addAccount(name: 'Quill', type: AccountType.bank);
      for (final (why, t) in [
        ('income', base.copyWith(type: TxType.income, categoryId: 'gift')),
        ('a transfer', base.copyWith(categoryId: kTransferOutCategoryId)),
        ('on an account', base.copyWith(acctKey: 'manual:${base.id}')),
        ('a bill of the user\'s', base.copyWith(myShare: 100)),
        ('part of a split', base.copyWith(splitId: 's1')),
        ('a pair\'s leg', base.copyWith(pairId: 'p1')),
      ]) {
        await p.updateTransaction(t);
        expect(rowOf(p, base.id).owedTo, isNull, reason: why);
        await p.restoreEditedTransactions([base]);
      }
      expect(net(p, 'Ravi'), -400);
      expect(p.accountById(bank), isNotNull);
    });

    test('who paid wins over the same name as owing the user', () async {
      final p = await loaded();
      final id = await add(
        p,
        'food',
        400,
        paidBy: 'Ravi',
        people: const [SplitShare(name: 'ravi', amount: 400)],
      );
      expect(rowOf(p, id).isFriendPaid, isTrue);
      expect(rowOf(p, id).people, isEmpty);
      expect(rowOf(p, id).myShare, isNull);
      expect(net(p, 'Ravi'), -400);
      expect(p.expenseInMonth(sep), 400);
    });

    test('is named, searched and shown by who paid', () async {
      final p = await loaded();
      final t = rowOf(p, await add(p, 'food', 400, paidBy: 'Ravi'));
      expect(searchHaystack(t), contains('ravi'));
      expect(p.knownPeople, ['Ravi']);
      expect(canAddAgain(t), isFalse, reason: 'a copy would lose Ravi');
    });
  });

  group('counts once', () {
    test('in its category, day, merchant, tag, trip and budget; paying back '
        'counts nowhere', () async {
      final p = await loaded();
      final group = await p.addGroup(label: 'Fun', color: Colors.teal);
      await p.assignCategoryToGroup('food', group);
      await p.addBudget(
        name: 'Eating out',
        limit: 5000,
        mode: BudgetMode.include,
        categoryIds: {'food'},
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
      final id = await add(
        p,
        'food',
        400,
        day: 5,
        paidBy: 'Ravi',
        payee: 'Quince Cafe',
        tags: ['Hills trip'],
      );
      void once(String when) {
        expect(p.expenseInMonth(sep), 400, reason: when);
        expect(p.expenseInYear(2026), 400, reason: when);
        expect(p.expenseByCategory(sep).single.value, 400, reason: when);
        expect(p.spendOnDay(DateTime(2026, 9, 5)).spent, 400, reason: when);
        expect(p.expenseByTagInMonth(sep).single.spent, 400, reason: when);
        expect(p.tagSummaries.single.spent, 400, reason: when);
        expect(p.groupSpendInMonth(sep).single.$2, 400, reason: when);
        for (final b in p.budgets) {
          expect(p.budgetSpentFor(b, sep), 400, reason: '$when: ${b.name}');
          expect(p.countsTowardBudget(rowOf(p, id), b), isTrue);
        }
        expect(
          topMerchants(p.countedTransactions, month: sep).single.total,
          400,
          reason: when,
        );
      }

      once('on the day');
      expect(net(p, 'Ravi'), -400);
      await payBack(p, 'Ravi', 150, tags: ['Hills trip']);
      once('part paid back');
      expect(p.billOwed(id), 250);
      await payBack(p, 'Ravi', 250, tags: ['Hills trip']);
      once('paid back');
      expect(p.billOwed(id), 0);
      expect(net(p, 'Ravi'), 0);
    });

    test('Count in moves the spending, not the debt', () async {
      final p = await loaded();
      await add(p, 'food', 400, paidBy: 'Ravi', countIn: DateTime(2026, 11));
      expect(p.expenseInMonth(sep), 0);
      expect(p.expenseInMonth(DateTime(2026, 11)), 400);
      expect(net(p, 'Ravi'), -400);
    });

    test('with no accounts the balance falls on the day, once', () async {
      final p = await loaded();
      await add(p, 'other_income', 1000);
      await add(p, 'food', 400, day: 2, paidBy: 'Ravi');
      expect(p.balance, 600);
      await payBack(p, 'Ravi', 400);
      expect(p.balance, 600);
    });

    test('with accounts net balance moves only when paid back', () async {
      final p = await loaded();
      final bank = await p.addAccount(name: 'Quill', type: AccountType.bank);
      await p.assignAccount(await add(p, 'other_income', 1000), bank);
      expect(p.netWorth, 1000);
      await add(p, 'food', 400, day: 2, paidBy: 'Ravi');
      expect(p.netWorth, 1000);
      expect(p.accountBalance(p.accountById(bank)!), 1000);
      await p.assignAccount(await payBack(p, 'Ravi', 400), bank);
      expect(p.netWorth, 600);
      expect(p.expenseInMonth(sep), 400);
    });

    test('joins what is between the two, both ways', () async {
      final p = await loaded();
      await add(p, 'food', 400, paidBy: 'Ravi');
      await add(
        p,
        'food',
        1000,
        day: 2,
        people: const [SplitShare(name: 'ravi', amount: 700)],
      );
      expect(net(p, 'Ravi'), 300);
      expect(p.totalOwed, 300);
      expect(p.totalYouOwe, 0);
    });
  });

  group('settling and editing', () {
    test('keeps what was paid of it, and Undo puts it back', () async {
      final p = await loaded();
      final id = await add(p, 'food', 400, paidBy: 'Ravi');
      await payBack(p, 'Ravi', 150);
      final before = await p.settleShares('Ravi', billId: id);
      expect(rowOf(p, id).owedTo!.settled, isTrue);
      expect(rowOf(p, id).owedTo!.paid, 150);
      expect(net(p, 'Ravi'), 0);
      // The ₹150 stays spent on it: the next one is owed whole.
      final next = await add(p, 'food', 90, day: 12, paidBy: 'Ravi');
      expect(p.billOwed(next), 90);
      await p.deleteTransaction(next);

      // Changed after, it stays settled, for no more than its amount.
      await p.updateTransaction(rowOf(p, id).copyWith(amount: 100));
      expect(
        rowOf(p, id).owedTo,
        const SplitShare(name: 'Ravi', amount: 100, settled: true, paid: 100),
      );
      await p.restoreEditedTransactions(before);
      expect(net(p, 'Ravi'), -250);
      expect(p.expenseInMonth(sep), 400);
    });

    test('an amount changed after a part payment leaves the rest', () async {
      final p = await loaded();
      final id = await add(p, 'food', 400, paidBy: 'Ravi');
      await payBack(p, 'Ravi', 150);
      await p.updateTransaction(rowOf(p, id).copyWith(amount: 600));
      expect(p.billOwed(id), 450);
      await p.updateTransaction(rowOf(p, id).copyWith(amount: 100));
      expect(p.billOwed(id), 0);
      expect(net(p, 'Ravi'), 50, reason: 'paid ₹50 too much');
    });
  });

  group('changing the category', () {
    test('to other spending keeps who paid and what was settled', () async {
      final p = await loaded();
      final id = await add(p, 'food', 400, paidBy: 'Ravi');
      await payBack(p, 'Ravi', 150);
      await p.settleShares('Ravi', billId: id);
      final owed = rowOf(p, id).owedTo;
      expect(await p.setCategoryForMany({id}, 'transport'), 1);
      expect(rowOf(p, id).categoryId, 'transport');
      expect(rowOf(p, id).owedTo, owed);
      expect(p.expenseInMonth(sep), 400);
    });

    test('to a transfer clears it, and never turns the debt into money '
        'paid back or lent', () async {
      for (final to in [
        kPaidBackCategoryId,
        kPaidForOthersCategoryId,
        kTransferOutCategoryId,
      ]) {
        SharedPreferences.setMockInitialValues({});
        final p = await loaded();
        final id = await add(p, 'food', 400, paidBy: 'Ravi');
        final before = rowOf(p, id);
        await p.setCategoryForMany({id}, to);
        expect(rowOf(p, id).person, isNull, reason: to);
        expect(net(p, 'Ravi'), 0, reason: to);
        expect(p.expenseInMonth(sep), 0, reason: to);
        await p.restoreEditedTransactions([before]);
        expect(net(p, 'Ravi'), -400, reason: to);
      }
    });

    test('money lent, borrowed or paid back never becomes something '
        'someone else paid', () async {
      final p = await loaded();
      final got = await p.addTransaction(
        type: TxType.income,
        categoryId: kBorrowedCategoryId,
        amount: 400,
        note: '',
        date: DateTime(2026, 9, 3),
        owedTo: const SplitShare(name: 'Ravi', amount: 400),
      );
      await p.updateTransaction(rowOf(p, got).movedTo(categoryById('food')));
      expect(rowOf(p, got).type, TxType.expense);
      expect(rowOf(p, got).owedTo, isNull);
      final back = await payBack(p, 'Ravi', 200);
      await p.setCategoryForMany({back}, 'food');
      expect(rowOf(p, back).person, isNull);
    });

    Future<(FinanceProvider, String, String)> inOwnCategory() async {
      final p = await loaded();
      final cat = await p.addCategory(
        label: 'Outings',
        type: TxType.expense,
        icon: Icons.flight,
        color: kNoCategoryColor,
      );
      return (p, cat, await add(p, cat, 400, paidBy: 'Ravi'));
    }

    test('deleting its category keeps who paid, whatever takes the '
        'rows', () async {
      for (final to in [
        null,
        'transport',
        kPaidBackCategoryId,
        kSavingsTransferCategoryId,
        'gift',
      ]) {
        SharedPreferences.setMockInitialValues({});
        setCustomCategories(const []);
        final (p, cat, id) = await inOwnCategory();
        final gone = await p.deleteCategory(cat, moveTo: to);
        expect(
          rowOf(p, id).categoryId,
          to == 'transport' ? 'transport' : 'other_expense',
          reason: '$to',
        );
        expect(net(p, 'Ravi'), -400, reason: '$to');
        expect(p.expenseInMonth(sep), 400, reason: '$to');
        await p.restoreCategory(gone);
        expect(rowOf(p, id).categoryId, cat);
        expect(net(p, 'Ravi'), -400, reason: '$to');
      }
    });

    test('editing its category into a transfer or income moves the row to '
        'Other, debt and all', () async {
      for (final (type, transfer) in [
        (TxType.expense, true),
        (TxType.income, false),
        (TxType.income, true),
      ]) {
        SharedPreferences.setMockInitialValues({});
        setCustomCategories(const []);
        final (p, cat, id) = await inOwnCategory();
        final plain = await add(p, cat, 90);
        await p.updateCategory(
          TxCategory(
            id: cat,
            label: 'Outings',
            icon: Icons.flight,
            color: kNoCategoryColor,
            type: type,
            isTransfer: transfer,
          ),
        );
        expect(rowOf(p, id).categoryId, 'other_expense');
        expect(rowOf(p, id).type, TxType.expense);
        expect(net(p, 'Ravi'), -400);
        expect(p.expenseInMonth(sep), 400);
        expect(rowOf(p, plain).categoryId, cat);
      }
    });

    test('a built-in turned into a transfer does the same', () async {
      final p = await loaded();
      final id = await add(p, 'transport', 400, paidBy: 'Ravi');
      await p.overrideBuiltinCategory(
        id: 'transport',
        label: 'Travel',
        icon: Icons.flight,
        color: kNoCategoryColor,
        type: TxType.expense,
        isTransfer: true,
      );
      expect(rowOf(p, id).categoryId, 'other_expense');
      expect(net(p, 'Ravi'), -400);
    });
  });

  group('an account', () {
    test('can\'t be given to it, alone or in bulk', () async {
      final p = await loaded();
      final bank = await p.addAccount(name: 'Quill', type: AccountType.bank);
      final id = await add(p, 'food', 400, paidBy: 'Ravi');
      final mine = await add(p, 'food', 90);
      await p.assignAccount(id, bank);
      expect(rowOf(p, id).acctKey, isNull);
      expect(await p.assignAccountToMany({id, mine}, bank), 1);
      expect(rowOf(p, id).acctKey, isNull);
      expect(p.accountBalance(p.accountById(bank)!), -90);
      expect(net(p, 'Ravi'), -400);
      // Once the user paid after all, it can.
      await p.updateTransaction(rowOf(p, id).copyWith(clearOwedTo: true));
      await p.assignAccount(id, bank);
      expect(p.accountBalance(p.accountById(bank)!), -490);
    });
  });

  group('the bank alert for the payment back', () {
    test('imports as any other, minutes or hours from the meal', () async {
      for (final (paidBy, after) in [
        ('Ravi', const Duration(minutes: 1)),
        ('Ravi', const Duration(hours: 3)),
        (null, const Duration(hours: 3)),
      ]) {
        SharedPreferences.setMockInitialValues({});
        final p = await loaded();
        await p.importTransactions([seed()], replace: false);
        await add(p, 'food', 400, day: 5, paidBy: paidBy);
        final (added, _, counted) = await p.addImported([
          alert(DateTime(2026, 9, 5, 10).add(after)),
        ]);
        expect(added, 1);
        // Held only against a payment the user typed in themselves.
        expect(counted, paidBy == null ? 0 : 1, reason: '$paidBy $after');
      }
    });

    test('is not dropped even when the row names the bank as '
        'sender', () async {
      for (final paidBy in ['Ravi', null]) {
        SharedPreferences.setMockInitialValues({});
        final p = await loaded();
        await p.importTransactions([seed()], replace: false);
        await p.addTransaction(
          type: TxType.expense,
          categoryId: 'food',
          amount: 400,
          note: '',
          sender: 'HDFC Bank',
          date: DateTime(2026, 9, 5, 10),
          owedTo: paidBy == null ? null : SplitShare(name: paidBy, amount: 400),
        );
        final (added, _, _) = await p.addImported([
          alert(DateTime(2026, 9, 5, 10, 1), sender: 'VM-HDFCBK'),
        ]);
        expect(added, paidBy == null ? 0 : 1);
      }
    });

    test('linked as the pay back, counts the meal once, in the month, the '
        'tag and the trip; Undo restores all', () async {
      final p = await loaded();
      await p.importTransactions([seed()], replace: false);
      final meal = await add(
        p,
        'food',
        400,
        day: 5,
        paidBy: 'Ravi',
        tags: ['Hills trip'],
      );
      await p.addImported([alert(DateTime(2026, 9, 5, 13))]);
      final upi = p.transactions.firstWhere((t) => t.externalRef == 'R400');
      await p.updateTransaction(upi.copyWith(tags: ['Hills trip']));
      expect(p.expenseInMonth(sep), 807, reason: 'until it is linked');

      // The meal itself is the debt, never a way to pay it.
      final offered = p.repaymentCandidates(
        near: 400,
        out: true,
        now: DateTime(2026, 9, 20),
      );
      expect([for (final t in offered) t.id], [upi.id, 'seed']);
      expect(await p.linkRepayment(meal, 'Ravi'), isNull);

      final before = await p.linkRepayment(upi.id, 'Ravi');
      expect(p.expenseInMonth(sep), 407);
      expect(p.expenseByTagInMonth(sep).single.spent, 400);
      expect(net(p, 'Ravi'), 0);
      expect(p.billOwed(meal), 0);
      await p.restoreEditedTransactions([before!]);
      expect(p.expenseInMonth(sep), 807);
      expect(net(p, 'Ravi'), -400);
    });

    test('never makes a transfer of it: not paired, by the app or by '
        'hand, and money in is not held for it', () async {
      final p = await loaded();
      await p.importTransactions([seed()], replace: false);
      final id = await add(p, 'food', 400, day: 5, paidBy: 'Ravi');
      final (_, _, counted) = await p.addImported([
        alert(DateTime(2026, 9, 5, 13), type: TxType.income),
      ]);
      expect(counted, 1);
      final credit = p.transactions.firstWhere((t) => t.externalRef == 'R400');
      List<PairSuggestion> pairs(Tx out) => suggestTransferPairs(
        [out, credit.copyWith(pending: true)],
        dismissed: const {},
        accountFor: p.accountForKey,
      );
      expect(pairs(rowOf(p, id)), isEmpty);
      expect(pairs(rowOf(p, id).copyWith(clearOwedTo: true)), hasLength(1));
      expect(await p.pairTransactions(id, credit.id), isNull);
      expect(net(p, 'Ravi'), -400);
    });
  });

  group('what the app does by itself', () {
    test('takes no refund', () async {
      final p = await loaded();
      final id = await add(
        p,
        'food',
        400,
        day: 2,
        paidBy: 'Ravi',
        payee: 'Quince Cafe',
      );
      final money = await add(
        p,
        'other_income',
        200,
        day: 4,
        payee: 'Quince Cafe',
      );
      List<RefundCandidate> offered() => refundCandidatesFor(
        rowOf(p, money),
        p.transactions,
        remainingOf: p.refundableLeftOf,
        counts: p.countsInTotals,
      );
      expect(offered(), isEmpty);
      expect(await p.linkRefund(money, id), isFalse);
      // A link a file brings does not hold either.
      await p.updateTransaction(rowOf(p, money).copyWith(refundOf: id));
      expect(p.isLinkedRefund(rowOf(p, money)), isFalse);
      expect(p.expenseInMonth(sep), 400);
      await p.updateTransaction(rowOf(p, money).copyWith(clearRefundOf: true));
      await p.updateTransaction(rowOf(p, id).copyWith(clearOwedTo: true));
      expect(offered(), hasLength(1), reason: 'the user\'s own can');
    });

    test('is not split by category', () async {
      final p = await loaded();
      final id = await add(p, 'food', 400, paidBy: 'Ravi');
      expect(p.canSplit(rowOf(p, id)), isFalse);
      await expectLater(
        p.splitTransaction(id, const [
          (categoryId: 'food', amount: 100),
          (categoryId: 'transport', amount: 300),
        ]),
        throwsArgumentError,
      );
    });

    test('pays no reminder', () async {
      final now = DateTime.now();
      for (final paidBy in ['Ravi', null]) {
        SharedPreferences.setMockInitialValues({});
        final p = await loaded();
        await p.addReminder(
          name: 'Gym',
          dayOfMonth: now.day,
          expectedAmount: 500,
          categoryId: 'health',
        );
        await p.addTransaction(
          type: TxType.expense,
          categoryId: 'health',
          amount: 500,
          note: '',
          date: now,
          owedTo: paidBy == null ? null : SplitShare(name: paidBy, amount: 500),
        );
        expect(
          p.reminders.single.lastPaidMonth,
          paidBy == null ? isNotNull : isNull,
        );
      }
    });

    test('forms no monthly pattern and no subscription', () async {
      Tx t(int month, {String? paidBy}) => Tx(
        id: 'm$month',
        type: TxType.expense,
        categoryId: 'entertainment',
        amount: 199,
        note: '',
        payee: 'Quince Play',
        date: DateTime(2026, month, 5),
        owedTo: paidBy == null ? null : SplitShare(name: paidBy, amount: 199),
      );
      final now = DateTime(2026, 9, 20);
      List<Tx> rows(String? paidBy) => [
        for (var m = 5; m <= 9; m++) t(m, paidBy: paidBy),
      ];
      expect(detectRecurringPatterns(rows(null), now: now), hasLength(1));
      expect(detectRecurringPatterns(rows('Ravi'), now: now), isEmpty);
      for (final transfers in [true, false]) {
        expect(
          detectRecurringPatterns(
            rows('Ravi'),
            now: now,
            transfers: transfers,
            pinned: {recurringKeyOf(t(9))!: SubscriptionCycle.monthly},
          ),
          isEmpty,
        );
      }
      expect(subscriptionKeyOf(t(9, paidBy: 'Ravi')), isNull);
      expect(subscriptionKeyOf(t(9)), isNotNull);
    });
  });

  group('the bank checks', () {
    Tx meal(double amount, DateTime at, {String? paidBy}) => Tx(
      id: 'meal',
      type: TxType.expense,
      categoryId: 'food',
      amount: amount,
      note: '',
      date: at,
      owedTo: paidBy == null ? null : SplitShare(name: paidBy, amount: amount),
    );

    test('it neither explains a missing payment away nor makes one', () async {
      FinanceProvider.figuresClock = () => gap.noon;
      // ₹340 short, and a ₹340 meal on no account the same day.
      final mine = await gap.ledger([
        ...gap.shortBy340(),
        meal(340, gap.dec(19, 9)),
      ]);
      expect(mine.balanceGaps(), isEmpty, reason: 'the user may have paid it');
      final theirs = await gap.ledger([
        ...gap.shortBy340(),
        meal(340, gap.dec(19, 9), paidBy: 'Ravi'),
      ]);
      expect(theirs.balanceGaps().single.amount, 340);

      final whole = await gap.ledger([
        gap.alert('a', 500, gap.dec(18, 10), bal: 9500),
        gap.alert('b', 100, gap.dec(19, 18), bal: 9400),
        meal(340, gap.dec(19, 9), paidBy: 'Ravi'),
      ]);
      expect(whole.balanceGaps(), isEmpty);
    });

    test('it lowers no balance an alert watches', () async {
      FinanceProvider.figuresClock = () => gap.noon;
      final p = await gap.ledger(
        [
          gap.alert('a', 500, gap.dec(18, 10), bal: 5100),
          meal(400, gap.dec(19, 9), paidBy: 'Ravi'),
        ],
        accounts: [gap.bank(lowBalanceAt: 5000)],
      );
      expect(p.accountBalance(p.accounts.single), 5100);
      expect(net(p, 'Ravi'), -400);
    });
  });

  group('backups', () {
    Future<FinanceProvider> filled() async {
      final p = await loaded();
      final id = await add(p, 'food', 400, paidBy: 'Ravi', tags: ['Hills']);
      await payBack(p, 'Ravi', 150);
      await p.settleShares('Ravi', billId: id);
      await add(p, 'transport', 90, day: 3, paidBy: 'Meena');
      return p;
    }

    Object figures(FinanceProvider p) => [
      for (final b in p.peopleBalances)
        (b.name, b.owed, b.credit, b.settled.length, b.repayments.length),
      for (final t in p.transactions) (t.categoryId, t.amount, t.owedTo?.paid),
      p.expenseInMonth(sep),
    ].toString();

    test('JSON brings it back, replaced or merged, and a relaunch keeps '
        'it', () async {
      final p = await filled();
      final data = jsonDecode(jsonEncode(p.exportData()));
      expect(data['version'], 42);
      final again = await loaded();
      expect(figures(again), figures(p));
      for (final replace in [true, false]) {
        SharedPreferences.setMockInitialValues({});
        final fresh = await loaded();
        await fresh.importData(data as Map<String, dynamic>, replace: replace);
        expect(figures(fresh), figures(p), reason: 'replace: $replace');
      }
    });

    test('CSV brings it back', () async {
      final p = await filled();
      final csv = BackupService.buildCsv(p);
      SharedPreferences.setMockInitialValues({});
      final fresh = await loaded();
      await fresh.importTransactions(
        BackupService.txsFromCsv(csv),
        replace: false,
      );
      expect(figures(fresh), figures(p));
    });

    test('a file row in a category that is a transfer or income here keeps '
        'its debt, in Other', () async {
      final p = await loaded();
      final cat = await p.addCategory(
        label: 'Outings',
        type: TxType.expense,
        icon: Icons.flight,
        color: kNoCategoryColor,
      );
      final id = await add(p, cat, 400, paidBy: 'Ravi');
      final data = jsonDecode(jsonEncode(p.exportData()));
      final csv = BackupService.buildCsv(p);
      for (final (type, transfer) in [
        (TxType.expense, true),
        (TxType.income, false),
      ]) {
        final here = TxCategory(
          id: cat,
          label: 'Outings',
          icon: Icons.flight,
          color: kNoCategoryColor,
          type: type,
          isTransfer: transfer,
        );
        for (final asCsv in [true, false]) {
          SharedPreferences.setMockInitialValues({});
          final fresh = await loaded();
          setCustomCategories([here]);
          if (asCsv) {
            await fresh.importTransactions(
              BackupService.txsFromCsv(csv),
              replace: false,
            );
          } else {
            await fresh.importData(
              data as Map<String, dynamic>,
              replace: false,
            );
          }
          expect(rowOf(fresh, id).categoryId, 'other_expense');
          expect(net(fresh, 'Ravi'), -400);
          expect(fresh.expenseInMonth(sep), 400);
        }
      }
    });

    test('a file that turns a category here into a transfer leaves the debt '
        'of a row here', () async {
      final p = await loaded();
      final id = await add(p, 'transport', 400, paidBy: 'Ravi');
      for (final (type, transfer) in [
        (TxType.expense, true),
        (TxType.income, false),
      ]) {
        await p.importData({
          'app': 'expense_tracker',
          'version': 42,
          'transactions': const <Object>[],
          'builtinOverrides': [
            {
              'id': 'transport',
              'label': 'Trips',
              'type': type.name,
              'icon': 'cafe',
              'color': 0xFF112233,
              if (transfer) 'transfer': true,
            },
          ],
        }, replace: false);
        expect(categoryById('transport').label, 'Trips');
        expect(rowOf(p, id).categoryId, 'other_expense');
        expect(net(p, 'Ravi'), -400);
        await p.resetBuiltinCategory('transport');
        await p.setCategoryForMany({id}, 'transport');
        expect(net(p, 'Ravi'), -400);
      }
    });

    test('a CSV row on an account names nobody: its account paid', () async {
      final p = await loaded();
      final csv = BackupService.buildCsv(
        await loaded().then((q) async {
          await add(q, 'food', 400, paidBy: 'Ravi');
          return q;
        }),
      );
      final rows = [
        for (final t in BackupService.txsFromCsv(csv))
          t.copyWith(acctKey: 'KVB:1111'),
      ];
      await p.importTransactions(rows, replace: true);
      expect(p.transactions.single.owedTo, isNull);
      expect(p.expenseInMonth(sep), 400);
    });
  });
}
