import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:expense_tracker/models/account.dart';
import 'package:expense_tracker/models/category_group.dart';
import 'package:expense_tracker/models/dashboard_layout.dart';
import 'package:expense_tracker/models/reminder.dart';
import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/providers/settings_provider.dart';
import 'package:expense_tracker/screens/dashboard_layout_tab.dart';
import 'package:expense_tracker/screens/home_screen.dart';
import 'package:expense_tracker/services/drive_backup_service.dart';

/// v2.3.9 fix round: accounts set aside at load through merges, unwritable
/// entries and backups; Fees & Charges in the Bills & Utilities group; the
/// set-aside banner; the Card EMIs layout row. Names and numbers are
/// invented.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    setCustomCategories(const []);
    setBuiltinOverrides(const {});
  });

  final card = Account(
    id: 'acct_card',
    name: 'Test card',
    type: AccountType.creditCard,
    keys: const {'TSTB:1111'},
  );
  final bad = <String, dynamic>{
    'id': 'acct_bad',
    'name': 42,
    'type': 'bank',
    'keys': ['TSTB:2222'],
  };
  final row = Tx(
    id: 'tx1',
    type: TxType.expense,
    categoryId: 'food',
    amount: 340,
    note: '',
    date: DateTime(2026, 11, 20, 10),
    acctKey: 'TSTB:2222',
  );

  Future<FinanceProvider> loaded(String accountsRaw) async {
    SharedPreferences.setMockInitialValues({
      'accounts_v1': accountsRaw,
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

  Future<List<dynamic>> stored() async {
    final prefs = await SharedPreferences.getInstance();
    return jsonDecode(prefs.getString('accounts_v1')!) as List;
  }

  final raw = jsonEncode([card.toJson(), bad]);

  group('F1: a merge restore while an account is set aside', () {
    test('the same id replaces the set-aside entry and clears the '
        'warning', () async {
      final p = await loaded(raw);
      expect(p.loadWarnings, ['some accounts']);
      final data = p.exportData();
      (data['accounts'] as List).add(
        Account(
          id: 'acct_bad',
          name: 'Test bank',
          type: AccountType.bank,
          keys: const {'TSTB:2222'},
        ).toJson(),
      );
      await p.importData(data, replace: false);
      expect(p.loadWarnings, isEmpty);
      expect(p.accounts.where((a) => a.id == 'acct_bad'), hasLength(1));
      expect(p.accountForKey('TSTB:2222')!.id, 'acct_bad');
      final list = await stored();
      expect(list.where((e) => (e as Map)['id'] == 'acct_bad'), hasLength(1));
      expect(list, isNot(contains(equals(bad))));

      final again = await reloaded();
      expect(again.loadWarnings, isEmpty);
      expect(again.accounts.where((a) => a.id == 'acct_bad'), hasLength(1));
      expect(again.accountById('acct_bad')!.name, 'Test bank');
    });

    test('its number under another id stays the set-aside '
        'account\'s', () async {
      final p = await loaded(raw);
      final data = p.exportData();
      (data['accounts'] as List)
        ..add(
          Account(
            id: 'acct_other',
            name: 'Test bank copy',
            type: AccountType.bank,
            keys: const {'TSTB:2222'},
          ).toJson(),
        )
        ..add(
          Account(
            id: 'acct_mix',
            name: 'Test joint',
            type: AccountType.bank,
            keys: const {'TSTB:2222', 'TSTB:5555'},
          ).toJson(),
        );
      await p.importData(data, replace: false);
      expect(p.accountById('acct_other'), isNull);
      expect(p.accountForKey('TSTB:2222'), isNull);
      expect(p.accountById('acct_mix')!.keys, {'TSTB:5555'});
      expect(p.loadWarnings, ['some accounts']);
      expect(await stored(), contains(equals(bad)));
    });
  });

  group('H3: a merge of a backup made while an account was set aside', () {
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

    /// The backup, made on a phone where the bank did not load.
    Future<Map<String, dynamic>> damagedBackup() async {
      SharedPreferences.setMockInitialValues({
        'accounts_v1': jsonEncode([card.toJson(), bad, debit.toJson()]),
        'transactions_v1': jsonEncode([row.toJson()]),
        'reminders_v1': jsonEncode([reminder.toJson()]),
      });
      final p = await reloaded();
      return jsonDecode(jsonEncode(p.exportData())) as Map<String, dynamic>;
    }

    test('sets it aside on a clean phone, and every link holds', () async {
      final data = await damagedBackup();
      SharedPreferences.setMockInitialValues({});
      final q = await reloaded();
      await q.importData(data, replace: false);
      expect(q.loadWarnings, ['some accounts']);
      expect(q.transactions.single.acctKey, 'TSTB:2222');
      expect(q.accountForKey('TSTB:2222'), isNull);
      expect(q.reminders.single.accountId, 'acct_bad');
      expect(q.accountById('acct_debit')!.linkedAccountId, 'acct_bad');
      expect(await stored(), contains(equals(bad)));
      // The next save writes it back.
      await q.setCreditLimit('acct_card', 50000);
      expect(await stored(), contains(equals(bad)));
      final again = await reloaded();
      expect(again.loadWarnings, ['some accounts']);
      expect(again.accountById('acct_debit')!.linkedAccountId, 'acct_bad');
    });

    test('a backup with no set-aside key merges as before', () async {
      final data = await damagedBackup()
        ..remove('setAsideAccounts');
      SharedPreferences.setMockInitialValues({});
      final q = await reloaded();
      await q.importData(data, replace: false);
      expect(q.loadWarnings, isEmpty);
      // The row's number gets an account of its own; links to the missing
      // bank go.
      expect(q.accountForKey('TSTB:2222'), isNotNull);
      expect(q.reminders.single.accountId, isNull);
      expect(q.accountById('acct_debit')!.linkedAccountId, isNull);
      expect(await stored(), isNot(contains(equals(bad))));
    });
  });

  test('F2: an entry that cannot be written back blocks no save', () async {
    // 1e999 reads as Infinity, which no save can encode.
    final rawInf =
        '[${jsonEncode(card.toJson())},'
        '{"id":"acct_inf","name":7,"keys":[1e999]}]';
    final p = await loaded(rawInf);
    expect(p.loadWarnings, ['some accounts']);
    await p.setCreditLimit('acct_card', 50000);
    expect(p.persistFailed, isFalse);
    final list = await stored();
    expect(list.map((e) => (e as Map)['id']), ['acct_card']);
    expect((list.single as Map)['creditLimit'], 50000);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('accounts_v1_corrupt'), rawInf);
  });

  group('F4: a backup made while an account is set aside', () {
    test('carries it, and a replace restore sets it aside again', () async {
      final p = await loaded(raw);
      final data =
          jsonDecode(jsonEncode(p.exportData())) as Map<String, dynamic>;
      expect(data['setAsideAccounts'], [bad]);
      final q = await reloaded();
      await q.importData(data, replace: true);
      expect(q.loadWarnings, ['some accounts']);
      expect(q.accountForKey('TSTB:2222'), isNull);
      expect(await stored(), contains(equals(bad)));
      final again = await reloaded();
      expect(again.loadWarnings, ['some accounts']);
      expect(await stored(), contains(equals(bad)));
    });

    test('a backup from before the damage clears it', () async {
      final p = await loaded(raw);
      final data =
          jsonDecode(jsonEncode(p.exportData())) as Map<String, dynamic>;
      data.remove('setAsideAccounts');
      await p.importData(data, replace: true);
      expect(p.loadWarnings, isEmpty);
      expect(await stored(), isNot(contains(equals(bad))));
    });

    test('a whole list writes no set-aside key', () async {
      final p = await loaded(jsonEncode([card.toJson()]));
      expect(p.exportData().containsKey('setAsideAccounts'), isFalse);
    });
  });

  group('F5: Fees & Charges joins the Bills & Utilities group', () {
    Map<String, Object> groups(Map<String, String> assignments) => {
      'category_groups_v1': jsonEncode({
        'groups': [
          const CategoryGroup(
            id: 'grp_home',
            label: 'Home',
            color: Color(0xFF4F89C0),
          ).toJson(),
        ],
        'assignments': assignments,
      }),
      'category_groups_seeded_v1': true,
    };

    test('a new install seeds it into Needs', () async {
      final p = await reloaded();
      expect(p.groupIdOf('bills'), 'grp_needs');
      expect(p.groupIdOf(kFeesCategoryId), 'grp_needs');
    });

    test('an existing install puts it beside Bills & Utilities, '
        'once', () async {
      SharedPreferences.setMockInitialValues(groups({'bills': 'grp_home'}));
      final p = await reloaded();
      expect(p.groupIdOf(kFeesCategoryId), 'grp_home');
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool('fees_category_grouped_v1'), isTrue);
      // Taken out by hand, it stays out.
      await p.assignCategoryToGroup(kFeesCategoryId, null);
      final again = await reloaded();
      expect(again.groupIdOf(kFeesCategoryId), isNull);
    });

    test('with no group holding Bills & Utilities it stays ungrouped, and '
        'a later grouping does not move it', () async {
      SharedPreferences.setMockInitialValues(groups({'food': 'grp_home'}));
      final p = await reloaded();
      expect(p.groupIdOf(kFeesCategoryId), isNull);
      await p.assignCategoryToGroup('bills', 'grp_home');
      final again = await reloaded();
      expect(again.groupIdOf(kFeesCategoryId), isNull);
    });

    test('not over groups that did not load', () async {
      SharedPreferences.setMockInitialValues({
        'category_groups_v1': '{not json',
        'category_groups_seeded_v1': true,
      });
      final p = await reloaded();
      expect(p.groupIdOf(kFeesCategoryId), isNull);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool('fees_category_grouped_v1'), isNull);
    });
  });

  group('G1: the set-aside banner', () {
    test('names one account, or says how many', () {
      expect(
        setAsideAccountsMessage(['Test bank']),
        'Test bank could not be read, so balances leave it out. Imports '
        'while the app is closed, card EMI charges and Drive backups are '
        'paused until it is restored. Import an earlier backup from '
        'Settings, Backup and data.',
      );
      expect(
        setAsideAccountsMessage([null]),
        startsWith('An account could not be read, so balances leave it out.'),
      );
      expect(
        setAsideAccountsMessage(const []),
        startsWith('An account could not be read'),
      );
      expect(
        setAsideAccountsMessage(['Test bank', null]),
        startsWith(
          '2 accounts could not be read, so balances leave them out. '
          'Imports while the app is closed, card EMI charges and Drive '
          'backups are paused until they are restored.',
        ),
      );
    });

    testWidgets('shows on Home with a way to Backup and data', (tester) async {
      tester.view.physicalSize = const Size(412, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final p = (await tester.runAsync(
        () => loaded(
          jsonEncode([
            card.toJson(),
            // Its name reads; a number in its keys does not.
            {
              'id': 'acct_bad',
              'name': 'Test bank',
              'type': 'bank',
              'keys': [5],
            },
          ]),
        ),
      ))!;
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider.value(value: p),
            ChangeNotifierProvider(create: (_) => SettingsProvider()),
            Provider<DriveBackupService>(create: (_) => DriveBackupService()),
          ],
          child: const MaterialApp(home: HomeScreen()),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 700));
      expect(find.text(setAsideAccountsMessage(['Test bank'])), findsOneWidget);
      expect(find.textContaining('(some accounts)'), findsNothing);
      await tester.tap(find.widgetWithText(TextButton, 'Backup and data'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 700));
      expect(find.widgetWithText(AppBar, 'Backup and data'), findsOneWidget);
    });
  });

  testWidgets('G2: the Card EMIs layout row has no starts open control', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(412, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final (p, s) = (await tester.runAsync(() async {
      final s = SettingsProvider();
      await s.load();
      return (await reloaded(), s);
    }))!;
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: p),
          ChangeNotifierProvider.value(value: s),
        ],
        child: const MaterialApp(
          home: Scaffold(body: DashboardLayoutTab(page: DashboardPage.ahead)),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final emis = find.byKey(const ValueKey('layout-cardEmis'));
    expect(
      find.descendant(
        of: emis,
        matching: find.text('Shows while an EMI plan runs'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(of: emis, matching: find.byType(IconButton)),
      findsNothing,
    );
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('layout-upcoming')),
        matching: find.byType(IconButton),
      ),
      findsOneWidget,
    );
  });
}
