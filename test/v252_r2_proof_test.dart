import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:expense_tracker/models/account.dart';
import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';

// v2.5.2 review round 2: probes of the hand-assignment key owners that round
// one added. Every name and amount is invented.

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    setCustomCategories(const []);
    setBuiltinOverrides(const {});
  });

  Future<String> payment(FinanceProvider p, double amount) => p.addTransaction(
    type: TxType.expense,
    categoryId: 'shopping',
    amount: amount,
    note: 'Thistlecombe Market',
    date: DateTime(2026, 8, 9, 15, 20),
  );

  test('a row deleted, its account deleted, then Undo: the row comes back on '
      'no account and no key is invented', () async {
    final p = FinanceProvider();
    await p.load();
    final a = await p.addAccount(name: 'Pocket', type: AccountType.cash);
    final id = await payment(p, 300);
    await p.assignAccount(id, a);
    final row = p.transactions.firstWhere((t) => t.id == id);
    await p.deleteTransaction(id);
    await p.deleteAccount(a);
    await p.restoreTransaction(row);
    expect(p.accountForKey('manual:$id'), isNull);
    expect(p.transactions.where((t) => t.id == id), hasLength(1));
  });

  test('a row deleted, its account merged twice, then Undo: the key lands on '
      'the last account', () async {
    final p = FinanceProvider();
    await p.load();
    final a = await p.addAccount(name: 'Pocket', type: AccountType.cash);
    final b = await p.addAccount(name: 'Drawer', type: AccountType.cash);
    final c = await p.addAccount(name: 'Jar', type: AccountType.cash);
    final id = await payment(p, 300);
    await p.assignAccount(id, a);
    final row = p.transactions.firstWhere((t) => t.id == id);
    await p.deleteTransaction(id);
    await p.mergeAccounts(a, b);
    await p.mergeAccounts(b, c);
    await p.restoreTransaction(row);
    expect(p.accountForKey('manual:$id')?.id, c);
  });

  test('a whole split deleted in bulk, then Undo: every part resolves to its '
      'account and the key set holds each key once', () async {
    final p = FinanceProvider();
    await p.load();
    final a = await p.addAccount(name: 'Pocket', type: AccountType.cash);
    final id = await payment(p, 900);
    await p.assignAccount(id, a);
    await p.splitTransaction(id, [
      (categoryId: 'shopping', amount: 600),
      (categoryId: 'food', amount: 300),
    ]);
    final rows = [...p.transactions];
    final keysBefore = {...p.accountById(a)!.keys};
    await p.deleteTransactions(rows.map((t) => t.id));
    expect(p.transactions, isEmpty);
    await p.restoreTransactions(rows);
    expect(p.accountById(a)!.keys, keysBefore);
    for (final t in p.transactions) {
      expect(p.accountForKey(t.acctKey)?.id, a, reason: t.id);
    }
  });
}
