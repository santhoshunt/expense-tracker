import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:expense_tracker/models/account.dart';
import 'package:expense_tracker/models/reminder.dart';
import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';

/// v2.3.9: the accounts list loads entry by entry. An entry that does not
/// read is set aside, written back by every save, and the steps that would
/// unlink or re-home what pointed at it stand down. Names, numbers and
/// amounts are invented.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    setCustomCategories(const []);
    setBuiltinOverrides(const {});
  });

  final card = Account(
    id: 'acct_card',
    name: 'Test card',
    type: AccountType.creditCard,
    keys: const {'TSTB:1111'},
  );
  // A bank whose name a newer build might store differently: unreadable.
  final bad = <String, dynamic>{
    'id': 'acct_bad',
    'name': 42,
    'type': 'bank',
    'keys': ['TSTB:2222'],
  };
  final debit = Account(
    id: 'acct_debit',
    name: 'Test debit',
    type: AccountType.debitCard,
    keys: const {'TSTB:3333'},
    linkedAccountId: 'acct_bad',
  );
  const reminder = Reminder(
    id: 'rem1',
    name: 'Test rent',
    dayOfMonth: 5,
    categoryId: 'bills',
    expectedAmount: 1200,
    accountId: 'acct_bad',
  );
  final row = Tx(
    id: 'tx1',
    type: TxType.expense,
    categoryId: 'food',
    amount: 340,
    note: '',
    date: DateTime(2026, 11, 20, 10),
    acctKey: 'TSTB:2222',
  );

  final rawWithBad = jsonEncode([card.toJson(), bad, debit.toJson()]);

  Future<FinanceProvider> loaded(String accountsRaw) async {
    SharedPreferences.setMockInitialValues({
      'accounts_v1': accountsRaw,
      'reminders_v1': jsonEncode([reminder.toJson()]),
      'transactions_v1': jsonEncode([row.toJson()]),
    });
    final p = FinanceProvider();
    await p.load();
    return p;
  }

  Future<FinanceProvider> reloaded() async {
    final p = FinanceProvider();
    await p.load();
    return p;
  }

  Future<List<dynamic>> storedAccounts() async {
    final prefs = await SharedPreferences.getInstance();
    return jsonDecode(prefs.getString('accounts_v1')!) as List;
  }

  group('one unreadable entry in the middle', () {
    test('the others load, the app says so, and the bytes are kept', () async {
      final p = await loaded(rawWithBad);
      expect(p.accounts.map((a) => a.id), ['acct_card', 'acct_debit']);
      expect(p.loadWarnings, ['some accounts']);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('accounts_v1_corrupt'), rawWithBad);
      // A first-launch pass saved the accounts on the way in: the entry
      // went back with them.
      expect(await storedAccounts(), contains(equals(bad)));
    });

    test('a later save writes the entry back, so it survives', () async {
      final p = await loaded(rawWithBad);
      await p.setCreditLimit('acct_card', 50000);
      final stored = await storedAccounts();
      // Re-encoded at the end of the list: equal, not byte for byte.
      expect(stored, hasLength(3));
      expect(stored.last, bad);
      expect((stored.first as Map)['creditLimit'], 50000);

      final again = await reloaded();
      expect(again.loadWarnings, ['some accounts']);
      expect(again.accounts.map((a) => a.id), ['acct_card', 'acct_debit']);
      expect(again.accountById('acct_card')!.creditLimit, 50000);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('accounts_v1_corrupt'), contains('"name":42'));
    });

    test('links to it and its rows stay as they are, launch after launch, '
        'and the once-only passes wait', () async {
      final p = await loaded(rawWithBad);
      await p.setCreditLimit('acct_card', 50000);
      final again = await reloaded();
      expect(again.accountById('acct_debit')!.linkedAccountId, 'acct_bad');
      expect(again.reminders.single.accountId, 'acct_bad');
      expect(again.transactions.single.acctKey, 'TSTB:2222');
      // On no account, and still counted.
      expect(again.accountForKey('TSTB:2222'), isNull);
      expect(again.countsInTotals(again.transactions.single), isTrue);
      final prefs = await SharedPreferences.getInstance();
      for (final flag in [
        'imports_count_first_v1',
        'debit_cards_detected_v1',
        'refunds_linked_v1',
      ]) {
        expect(prefs.getBool(flag), isNull, reason: flag);
      }
    });

    test('a merge import makes no account for its key and unlinks '
        'nothing', () async {
      final p = await loaded(rawWithBad);
      final data = p.exportData();
      (data['transactions'] as List).add(
        Tx(
          id: 'tx2',
          type: TxType.expense,
          categoryId: 'food',
          amount: 410,
          note: '',
          date: DateTime(2026, 11, 22, 10),
          acctKey: 'TSTB:2222',
        ).toJson(),
      );
      (data['accounts'] as List).add(
        Account(
          id: 'acct_new',
          name: 'Test wallet bank',
          type: AccountType.bank,
          keys: const {'TSTB:4444'},
        ).toJson(),
      );
      await p.importData(data, replace: false);
      expect(p.transactions, hasLength(2));
      expect(p.accountForKey('TSTB:2222'), isNull);
      expect(p.accounts.map((a) => a.id), [
        'acct_card',
        'acct_debit',
        'acct_new',
      ]);
      expect(p.accountById('acct_debit')!.linkedAccountId, 'acct_bad');
      expect(p.reminders.single.accountId, 'acct_bad');
      final stored = await storedAccounts();
      expect(stored.where((e) => (e as Map)['id'] == 'acct_bad'), [bad]);
    });

    test('a replace restore from a backup that does not carry it lets the '
        'entry and the warning go', () async {
      final p = await loaded(rawWithBad);
      // A backup made before the damage: no set-aside accounts in it.
      final data = p.exportData()..remove('setAsideAccounts');
      await p.importData(data, replace: true);
      expect(p.loadWarnings, isEmpty);
      final stored = await storedAccounts();
      expect(stored, isNot(contains(equals(bad))));
      // The file names no account for the row's number: it gets a new one,
      // as any restored row on a number no account holds does.
      expect(stored.map((e) => (e as Map)['id']).take(2), [
        'acct_card',
        'acct_debit',
      ]);
      expect(p.accountForKey('TSTB:2222')!.id, isNot('acct_bad'));
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('accounts_v1_corrupt'), isNull);
      final again = await reloaded();
      expect(again.loadWarnings, isEmpty);
    });

    test('Delete all data lets it go too', () async {
      final p = await loaded(rawWithBad);
      await p.clearAll();
      expect(await storedAccounts(), isEmpty);
      final again = await reloaded();
      expect(again.loadWarnings, isEmpty);
    });
  });

  test('a wholly readable list loads and saves as before', () async {
    final raw = jsonEncode([card.toJson(), debit.toJson()]);
    final p = await loaded(raw);
    expect(p.loadWarnings, isEmpty);
    expect(p.accounts.map((a) => a.id), ['acct_card', 'acct_debit']);
    await p.setCreditLimit('acct_card', 50000);
    final stored = await storedAccounts();
    expect(stored, [for (final a in p.accounts) a.toJson()]);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('accounts_v1_corrupt'), isNull);
    // The once-only pass runs on a whole list, as it always has.
    expect(prefs.getBool('debit_cards_detected_v1'), isTrue);
  });

  test('a list that does not read at all fails whole, as before', () async {
    const raw = '{"not": "a list"}';
    final p = await loaded(raw);
    expect(p.loadWarnings, ['accounts']);
    expect(p.accounts, isEmpty);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('accounts_v1_corrupt'), raw);
    // The first save writes what loaded: only the copy keeps the bytes.
    await p.addAccount(name: 'Test cash', type: AccountType.bank);
    expect(await storedAccounts(), hasLength(1));
    expect(prefs.getString('accounts_v1_corrupt'), raw);
  });

  test('a list whose every entry fails keeps every entry', () async {
    final raw = jsonEncode([bad, 'not an account']);
    final p = await loaded(raw);
    expect(p.loadWarnings, ['some accounts']);
    expect(p.accounts, isEmpty);
    await p.addAccount(name: 'Test cash', type: AccountType.bank);
    final stored = await storedAccounts();
    expect(stored, hasLength(3));
    expect(stored.sublist(1), [bad, 'not an account']);
  });
}
