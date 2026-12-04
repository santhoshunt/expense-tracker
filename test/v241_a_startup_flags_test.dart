import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:expense_tracker/models/account.dart';
import 'package:expense_tracker/models/import_rule.dart';
import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/services/ledger_store.dart';

import 'ledger_test_files.dart';

// Every name, amount, sender and alert text here is made up.
const alert = 'Invented alert: Rs 42 spent at Moss Lane Bakery';

/// One SMS row whose alert text still sits in its note, as before the SMS
/// body move. Its file's header (192 bytes, CRC-32 72ca596c) was worked out
/// apart from the app, with Python's zlib.crc32.
const smsRaw =
    '[{"id":"tx_s","type":"expense","categoryId":"food","amount":42.0,'
    '"note":"$alert",'
    '"date":"2026-09-06T08:30:00.000","source":"sms","sender":"XX-INVENT"}]';
const smsFile = '{"ledger":1,"bytes":192,"crc32":"72ca596c"}\n$smsRaw';

/// Groups with Bills & Utilities in a group and Fees & Charges in none.
const groupsJson =
    '{"groups":[{"id":"grp_home","label":"Home","color":4282339765}],'
    '"assignments":{"bills":"grp_home"}}';

/// Every one-time flag load sets, written out by hand.
const allFlags = <String>[
  'builtin_rules_seeded_v1',
  'import_rules_seeded_v1',
  'import_rules_pruned_v1',
  'import_rules_seeded_v2',
  'import_rules_seeded_v3',
  'category_groups_seeded_v1',
  'fees_category_grouped_v1',
  'accounts_migrated_v1',
  'accounts_migrated_v2',
  'accounts_migrated_v3',
  'accounts_migrated_v4',
  'accounts_migrated_v5',
  'sms_body_migrated_v1',
  'reminders_early_rescan_v1',
  'imports_count_first_v1',
  'debit_cards_detected_v1',
  'refunds_linked_v1',
];

/// The flags of the account and SMS body passes, set together.
const combinedFlags = <String>[
  'accounts_migrated_v1',
  'accounts_migrated_v2',
  'accounts_migrated_v3',
  'accounts_migrated_v4',
  'accounts_migrated_v5',
  'sms_body_migrated_v1',
];

Map<String, Object> flagsWithout(Set<String> unset) => {
  for (final f in allFlags)
    if (!unset.contains(f)) f: true,
};

/// v2.4.1: a start-up done-flag is recorded only once the save carrying
/// its pass's result has landed.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    setCustomCategories(const []);
    setBuiltinOverrides(const {});
    FinanceProvider.useIsolateCodec = false;
  });

  tearDown(() {
    useTestLedgerFiles();
    SharedPreferences.setMockInitialValues({});
  });

  Future<FinanceProvider> loaded() async {
    final p = FinanceProvider();
    await p.load();
    return p;
  }

  /// A clean launch over [phone]; returns its loaded provider.
  Future<FinanceProvider> boot(Phone phone) async {
    await phone.launch();
    final p = await loaded();
    await pumpEventQueue();
    await phone.settle();
    return p;
  }

  Future<void> addRow(FinanceProvider p) => p.addTransaction(
    type: TxType.expense,
    categoryId: 'food',
    amount: 333,
    note: 'Harbour Kiosk',
    date: DateTime(2026, 9, 11, 9),
  );

  List<String> ruleIds(Object? stored) => [
    for (final r in jsonDecode(stored! as String) as List)
      (r as Map)['id'] as String,
  ];

  /// The stored ledger's rows, decoded.
  List<Map<String, dynamic>> ledgerRows(Phone phone) => [
    for (final r in jsonDecode(phone.ledgerText!) as List)
      r as Map<String, dynamic>,
  ];

  group('a seed flag', () {
    const flag = 'builtin_rules_seeded_v1';
    const rulesKey = 'classifier_rules_v1';

    Future<(Phone, FinanceProvider)> failedSeed() async {
      final phone = Phone(flagsWithout({flag}));
      await phone.launch(refuse: {rulesKey: 1});
      final p = await loaded();
      await phone.settle();
      return (phone, p);
    }

    test(
      'a refused save leaves the flag unset, in memory and on disk',
      () async {
        final (phone, p) = await failedSeed();
        expect(p.persistFailed, isTrue);
        expect((await SharedPreferences.getInstance()).getBool(flag), isNull);
        expect(phone.pref(flag), isNull);
        expect(phone.pref(rulesKey), isNull);
      },
    );

    test('the banner Retry lands the rules and then sets the flag', () async {
      final (phone, p) = await failedSeed();
      await p.retryPersist();
      expect(p.persistFailed, isFalse);
      await phone.settle();
      expect(phone.pref(flag), true);
      final ids = ruleIds(phone.pref(rulesKey));
      expect(ids.where((id) => id == 'builtin_swiggy'), hasLength(1));
      expect(ids.where((id) => id == 'builtin_uber'), hasLength(1));

      // Not seeded again: the next launch keeps the same rules.
      final next = await boot(phone);
      expect([for (final r in next.rules) r.id], ids);
      expect(phone.pref(flag), true);
    });

    test('an ordinary save of the rules sets the flag', () async {
      final (phone, p) = await failedSeed();
      await p.addRule('wren market', 'food');
      expect(p.persistFailed, isFalse);
      await phone.settle();
      expect(phone.pref(flag), true);
      final ids = ruleIds(phone.pref(rulesKey));
      expect(ids.where((id) => id == 'builtin_swiggy'), hasLength(1));
    });

    test('a save of another collection does not set it', () async {
      final (phone, p) = await failedSeed();
      await p.addImportRule('invented phrase', ImportRuleKind.ignore);
      expect(p.persistFailed, isFalse);
      await phone.settle();
      expect(phone.pref(flag), isNull);
    });

    test('closed before any save of the rules: the next launch seeds again, '
        'with each built-in rule once', () async {
      final (phone, p) = await failedSeed();
      // Android takes the refused rules to disk with this next write; the
      // flag still waits, so the seed runs again and must not duplicate.
      await p.addImportRule('invented phrase', ImportRuleKind.ignore);
      await phone.settle();
      expect(phone.pref(flag), isNull);
      final before = ruleIds(phone.pref(rulesKey));
      expect(before.where((id) => id == 'builtin_swiggy'), hasLength(1));

      final next = await boot(phone);
      expect(next.persistFailed, isFalse);
      expect(phone.pref(flag), true);
      final ids = [for (final r in next.rules) r.id];
      expect(ids.toSet(), hasLength(ids.length), reason: 'no duplicates');
      expect(ids, before);
      expect(ruleIds(phone.pref(rulesKey)), before);
    });

    test(
      'closed with nothing landed: the next launch seeds and sets it',
      () async {
        final (phone, _) = await failedSeed();
        final next = await boot(phone);
        expect(phone.pref(flag), true);
        final ids = [for (final r in next.rules) r.id];
        expect(ids.toSet(), hasLength(ids.length));
        expect(ids.where((id) => id == 'builtin_swiggy'), hasLength(1));
      },
    );

    test(
      'Delete all data with the rules reset lands them and sets the flag',
      () async {
        final (phone, p) = await failedSeed();
        await p.clearAll(includeConfig: true);
        expect(p.persistFailed, isFalse);
        await phone.settle();
        expect(phone.pref(flag), true);
      },
    );
  });

  group('the account and SMS body passes', () {
    const flag = 'sms_body_migrated_v1';

    Phone moved(Set<String> unset) =>
        Phone({...flagsWithout(unset), kLedgerMarkerKey: kLedgerMarkerValue})
          ..files[kLedgerFile] = utf8.encode(smsFile);

    Future<(Phone, FinanceProvider)> failedMove() async {
      final phone = moved({flag});
      final f = await phone.launch();
      f.failNextSaves = 1;
      final p = await loaded();
      await phone.settle();
      return (phone, p);
    }

    test(
      'a failed ledger save leaves the flag unset and the file as it was',
      () async {
        final (phone, p) = await failedMove();
        expect(p.persistFailed, isTrue);
        expect(p.transactions.single.smsBody, alert);
        expect(phone.pref(flag), isNull);
        expect(utf8.decode(phone.files[kLedgerFile]!), smsFile);
      },
    );

    test('Retry lands the ledger and then sets the flag', () async {
      final (phone, p) = await failedMove();
      await p.retryPersist();
      await phone.settle();
      expect(phone.pref(flag), true);
      final row = ledgerRows(phone).single;
      expect(row['smsBody'], alert);
      expect(row.containsKey('note') ? row['note'] : '', '');
    });

    test('an ordinary save of the ledger sets the flag', () async {
      final (phone, p) = await failedMove();
      await addRow(p);
      expect(p.persistFailed, isFalse);
      await phone.settle();
      expect(phone.pref(flag), true);
      final sms = ledgerRows(phone).firstWhere((r) => r['id'] == 'tx_s');
      expect(sms['smsBody'], alert);
    });

    test(
      'closed before another save: the next launch moves the body',
      () async {
        final (phone, _) = await failedMove();
        final next = await boot(phone);
        expect(next.loadWarnings, isEmpty);
        expect(next.transactions.single.smsBody, alert);
        expect(next.transactions.single.note, '');
        expect(phone.pref(flag), true);
        final row = ledgerRows(phone).single;
        expect(row['smsBody'], alert);
      },
    );

    /// The account flag waiting on the ledger and the accounts: the
    /// migration save failed at its ledger write.
    Future<(Phone, FinanceProvider)> accountsWait() async {
      const accountsFlag = 'accounts_migrated_v1';
      final base = moved(const {});
      final first = await boot(base);
      await first.addAccount(name: 'Wren Savings', type: AccountType.bank);
      await base.settle();
      final phone = base.copy()..prefsData.remove('flutter.$accountsFlag');

      final f = await phone.launch();
      f.failNextSaves = 1;
      final p = await loaded();
      expect(p.persistFailed, isTrue);
      await phone.settle();
      expect(phone.pref(accountsFlag), isNull);
      return (phone, p);
    }

    test('two later saves that between them cover the accounts and the '
        'ledger set the flag only after the second', () async {
      const accountsFlag = 'accounts_migrated_v1';
      final (phone, p) = await accountsWait();
      await p.addAccount(name: 'Fern Wallet', type: AccountType.wallet);
      expect(p.persistFailed, isFalse);
      await phone.settle();
      expect(phone.pref(accountsFlag), isNull, reason: 'the ledger waits');

      await addRow(p);
      await phone.settle();
      expect(phone.pref(accountsFlag), true);
    });

    test('while the account flag waits, a save of the ledger alone writes '
        'the accounts too, and sets it', () async {
      const accountsFlag = 'accounts_migrated_v1';
      final base = moved(const {});
      final first = await boot(base);
      await first.addAccount(name: 'Wren Savings', type: AccountType.bank);
      await base.settle();
      final phone = base.copy()..prefsData.remove('flutter.$accountsFlag');
      // The migration save's accounts commit (written first) is refused,
      // so its ledger write never runs.
      final f = await phone.launch(refuse: {'accounts_v1': 1});
      final p = await loaded();
      expect(p.persistFailed, isTrue);
      expect(f.ledgerSaves, 0);
      await phone.settle();
      expect(phone.pref(accountsFlag), isNull);

      await addRow(p);
      expect(p.persistFailed, isFalse);
      expect(f.ledgerSaves, 1);
      await phone.settle();
      expect(phone.pref(accountsFlag), true);
    });

    test('a replace restore that lands sets the flag', () async {
      final source = FinanceProvider();
      await source.load();
      await addRow(source);
      final data = source.exportData();

      final (phone, p) = await failedMove();
      await p.importData(data, replace: true);
      await phone.settle();
      expect(phone.pref(flag), true);
    });

    test('a ledger that failed to load leaves all six flags unset; the next '
        'launch that reads it whole runs the passes', () async {
      final phone = Phone({
        ...flagsWithout(combinedFlags.toSet()),
        kLedgerMarkerKey: kLedgerMarkerValue,
      });
      final p = await boot(phone);
      expect(p.loadWarnings, ['transactions']);
      for (final flag in combinedFlags) {
        expect(phone.pref(flag), isNull, reason: flag);
      }

      phone.files[kLedgerFile] = utf8.encode(smsFile);
      final next = await boot(phone);
      expect(next.loadWarnings, isEmpty);
      expect(next.transactions.single.smsBody, alert);
      for (final flag in combinedFlags) {
        expect(phone.pref(flag), true, reason: flag);
      }
    });

    test('a ledger read from the backup copy (some transactions) skips the '
        'passes; the launch after a save runs them', () async {
      final phone = Phone({
        ...flagsWithout({flag}),
        kLedgerMarkerKey: kLedgerMarkerValue,
      });
      phone.files[kLedgerFile] = utf8.encode('broken bytes');
      phone.files[kLedgerBak] = utf8.encode(smsFile);
      final p = await boot(phone);
      expect(p.loadWarnings, ['some transactions']);
      expect(phone.pref(flag), isNull);
      expect(p.transactions.single.note, alert);

      await addRow(p);
      await phone.settle();
      final next = await boot(phone);
      expect(next.loadWarnings, isEmpty);
      expect(phone.pref(flag), true);
      final sms = next.transactions.firstWhere((t) => t.id == 'tx_s');
      expect(sms.smsBody, alert);
      expect(sms.note, '');
    });
  });

  group('a flag that already checked the save', () {
    const flag = 'fees_category_grouped_v1';
    const groupsKey = 'category_groups_v1';

    test('a refused save leaves it unset; Retry lands the groups and leaves '
        'it to the next launch, which sets it with one assignment', () async {
      final phone = Phone({
        ...flagsWithout({flag}),
        groupsKey: groupsJson,
      });
      await phone.launch(refuse: {groupsKey: 1});
      final p = await loaded();
      expect(p.persistFailed, isTrue);
      await phone.settle();
      expect(phone.pref(flag), isNull);

      await p.retryPersist();
      expect(p.persistFailed, isFalse);
      await phone.settle();
      expect(phone.pref(flag), isNull);
      final stored = jsonDecode(phone.pref(groupsKey)! as String) as Map;
      expect(stored['assignments'], {'bills': 'grp_home', 'fees': 'grp_home'});

      await boot(phone);
      expect(phone.pref(flag), true);
      final again = jsonDecode(phone.pref(groupsKey)! as String) as Map;
      expect(again['assignments'], {'bills': 'grp_home', 'fees': 'grp_home'});
    });
  });

  test('a fresh install where every save lands stores every flag, as 2.4.0 '
      'did', () async {
    final phone = Phone(const {});
    final p = await boot(phone);
    expect(p.persistFailed, isFalse);
    expect(p.loadWarnings, isEmpty);
    for (final flag in allFlags) {
      expect(phone.pref(flag), true, reason: flag);
    }
    expect(phone.prefsData.keys.toSet(), {
      for (final flag in allFlags) 'flutter.$flag',
      'flutter.classifier_rules_v1',
      'flutter.import_rules_v1',
      'flutter.category_groups_v1',
    });
  });
}
