import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:expense_tracker/models/account.dart';
import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';

/// Two balance fixes: alerts sharing a date go by when they reached the
/// phone, and money between people keeps its direction on a savings account.
/// Names and amounts are made up.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    setCustomCategories(const []);
    setBuiltinOverrides(const {});
  });

  const key = 'QUILL:7351';
  final at = DateTime(2026, 9, 10, 18, 5);

  /// An alert dated [at], read [arrived] seconds after it; null is a row
  /// stored before arrival times were kept.
  Tx alert(String id, double amount, {int? arrived, double? bal}) => Tx(
    id: id,
    type: TxType.expense,
    categoryId: 'food',
    amount: amount,
    note: '',
    date: at,
    source: TxSource.sms,
    sender: 'VM-QUILLB',
    acctKey: key,
    balanceAfter: bal,
    receivedAt: arrived == null ? null : at.add(Duration(seconds: arrived)),
  );

  Tx typed(String id, double amount) => Tx(
    id: id,
    type: TxType.expense,
    categoryId: 'food',
    amount: amount,
    note: '',
    date: at,
    acctKey: key,
  );

  /// [rows] as stored, in that order.
  Future<FinanceProvider> ledger(List<Tx> rows) async {
    SharedPreferences.setMockInitialValues({
      'transactions_v1': jsonEncode([for (final t in rows) t.toJson()]),
      'accounts_v1': jsonEncode([
        Account(
          id: 'b1',
          name: 'Quill Bank',
          type: AccountType.bank,
          keys: const {key},
        ).toJson(),
      ]),
    });
    final p = FinanceProvider();
    await p.load();
    return p;
  }

  double balance(FinanceProvider p) => p.accountBalance(p.accountById('b1')!);

  /// Oldest first.
  List<String> order(FinanceProvider p) => [
    for (final t in p.transactions.reversed) t.id,
  ];

  group('alerts sharing a date', () {
    test('already stored newest first: the newest balance stands', () async {
      final p = await ledger([
        alert('third', 30, arrived: 50, bal: 9820),
        alert('second', 50, arrived: 40, bal: 9850),
        alert('first', 100, arrived: 5, bal: 9900),
      ]);
      expect(order(p), ['first', 'second', 'third']);
      expect(balance(p), 9820);
    });

    test('in arrival order already: nothing changes', () async {
      final p = await ledger([
        alert('first', 100, arrived: 5, bal: 9900),
        alert('second', 50, arrived: 40, bal: 9850),
      ]);
      expect(order(p), ['first', 'second']);
      expect(balance(p), 9850);
    });

    test('one with no balance counts on top only when it came after', () async {
      final before = await ledger([
        alert('stated', 50, arrived: 40, bal: 9850),
        alert('quiet', 100, arrived: 5),
      ]);
      expect(balance(before), 9850, reason: 'the bank counted it already');
      final after = await ledger([
        alert('quiet', 100, arrived: 40),
        alert('stated', 50, arrived: 5, bal: 9850),
      ]);
      expect(balance(after), 9750);
    });

    test('rows with no arrival time keep their places', () async {
      final p = await ledger([
        alert('newer', 50, arrived: 40, bal: 9850),
        typed('typed', 20),
        alert('older', 100, arrived: 5, bal: 9900),
        alert('old build', 10),
      ]);
      expect(order(p), ['older', 'typed', 'newer', 'old build']);
      expect(balance(p), 9840, reason: 'only the row stored last is on top');
    });

    test('the same arrival, or none at all: stored order, as before', () async {
      final same = await ledger([
        alert('a', 50, arrived: 5, bal: 9850),
        alert('b', 100, arrived: 5, bal: 9900),
      ]);
      expect(order(same), ['a', 'b']);
      final none = await ledger([
        alert('a', 50, bal: 9850),
        alert('b', 100, bal: 9900),
      ]);
      expect(order(none), ['a', 'b']);
      expect(balance(none), 9900);
    });

    // Another bank's alert of the same minute, scanned in later.
    Tx other(String id, int arrived) =>
        alert(id, 70, arrived: arrived).copyWith(acctKey: 'OTHER:22');

    test('another bank\'s alerts move no row of this one', () async {
      final p = await ledger([
        alert('stated', 50, arrived: 40, bal: 9850),
        typed('typed', 20),
        other('elsewhere', 5),
      ]);
      expect(balance(p), 9830, reason: 'the typed row is still on top');
    });

    test('a category split stays whole beside another bank\'s alerts', () async {
      final p = await ledger([
        alert('stated', 50, arrived: 5, bal: 9850),
        alert('food', 60, arrived: 40).copyWith(splitId: 's'),
        typed('home', 40).copyWith(splitId: 's'),
        other('elsewhere', 1),
        other('elsewhere too', 2),
      ]);
      expect(balance(p), 9750, reason: 'both parts came after 9,850');
    });

    test('a split that came before the stated balance is in it, both '
        'parts', () async {
      final p = await ledger([
        alert('stated', 50, arrived: 40, bal: 9850),
        alert('food', 60, arrived: 5).copyWith(splitId: 's'),
        typed('home', 40).copyWith(splitId: 's'),
      ]);
      expect(balance(p), 9850);
    });

    test('a different date still comes first, whatever the arrival', () async {
      final late = alert('late alert', 60, arrived: 7200, bal: 9940);
      final p = await ledger([
        alert('evening', 100, arrived: 5, bal: 9840),
        late.copyWith(date: at.subtract(const Duration(hours: 1))),
      ]);
      expect(order(p), ['late alert', 'evening']);
      expect(balance(p), 9840);
    });
  });

  test('money lent from a savings account and repaid into it ends where it '
      'began, named or not', () async {
    final p = FinanceProvider();
    await p.load();
    final rd = await p.addAccount(name: 'Quill RD', type: AccountType.savings);
    await p.setManualBalance(rd, 10000);
    double now() => p.accountBalance(p.accountById(rd)!);

    Future<void> put(
      String category,
      double amount, {
      String? person,
    }) async => p.assignAccount(
      await p.addTransaction(
        type: categoryById(category).type,
        categoryId: category,
        amount: amount,
        note: '',
        date: DateTime.now().add(const Duration(milliseconds: 200)),
        people: [
          if (person != null && category == kPaidForOthersCategoryId)
            SplitShare(name: person, amount: amount),
        ],
        repaidBy: category == kRepaidToMeCategoryId ? person : null,
      ),
      rd,
    );

    for (final person in ['Ravi', null]) {
      await put(kPaidForOthersCategoryId, 500, person: person);
      expect(now(), 9500, reason: '$person: lent');
      await put(kRepaidToMeCategoryId, 200, person: person);
      expect(now(), 9700, reason: '$person: part repaid');
      await put(kRepaidToMeCategoryId, 300, person: person);
      expect(now(), 10000, reason: '$person: repaid in full');
    }
    // A deposit from another account still adds.
    await put(kSavingsTransferCategoryId, 1000);
    expect(now(), 11000);
  });
}
