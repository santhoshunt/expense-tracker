import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/providers/settings_provider.dart';
import 'package:expense_tracker/services/background_import.dart';
import 'package:expense_tracker/services/ledger_store.dart';
import 'package:expense_tracker/services/sms_import_service.dart';

import 'ledger_test_files.dart';
import 'v240_ledger_store_test.dart' show doneFlags;

// Every name, amount and id here is made up. The headers were worked out
// apart from the app, with Python's zlib.crc32 (cbf43926 for "123456789").
const rawA =
    '[{"id":"tx_m1","type":"expense","categoryId":"food","amount":88.0,'
    '"note":"Birch Deli","date":"2026-08-14T09:15:00.000","source":"manual"}]';
const rawB =
    '[{"id":"tx_m1","type":"expense","categoryId":"food","amount":88.0,'
    '"note":"Birch Deli","date":"2026-08-14T09:15:00.000","source":"manual"},'
    '{"id":"tx_m2","type":"expense","categoryId":"food","amount":42.5,'
    '"note":"Cobalt Cinema","date":"2026-08-20T19:45:00.000","source":"manual"}]';
const fileA = '{"ledger":1,"bytes":138,"crc32":"5aae7157"}\n$rawA';
const fileB = '{"ledger":1,"bytes":278,"crc32":"be963120"}\n$rawB';
const emptyFile = '{"ledger":1,"bytes":2,"crc32":"0d4cbb29"}\n[]';

/// fileB with one payload byte changed ("Birch" to "Birck"): its checksum
/// no longer matches.
final damagedB = fileB.replaceFirst('Birch', 'Birck');

/// A save's temporary file, started on a fixed day.
final tempB =
    'ledger.json.${DateTime(2026, 12, 1).millisecondsSinceEpoch}'
    '-abcdef01.tmp';

const rowsA = ['88.0|Birch Deli'];
const rowsB = ['42.5|Cobalt Cinema', '88.0|Birch Deli'];

Uint8List bytes(String s) => Uint8List.fromList(utf8.encode(s));

/// An import that finds one alert and adds its row.
class _OneRowImport extends SmsImportService {
  @override
  Future<int> drainNotifications(FinanceProvider finance) async {
    await finance.addTransaction(
      type: TxType.expense,
      categoryId: 'food',
      amount: 64,
      note: 'Quill Bakery',
      date: DateTime(2026, 9, 12, 9),
    );
    return 1;
  }

  @override
  Future<SmsImportResult?> maybeAutoRun(
    FinanceProvider finance,
    AutoImportFrequency frequency,
  ) async => null;
}

/// v2.4.3: the copy of the preferences string the move kept,
/// `ledger.premigration.json`, goes once a later launch has loaded
/// `ledger.json` whole.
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

  List<String> rowsOf(FinanceProvider p) =>
      [for (final t in p.transactions) '${t.amount}|${t.note}']..sort();

  Future<FinanceProvider> loaded() async {
    final p = FinanceProvider();
    await p.load();
    return p;
  }

  Future<FinanceProvider> boot(Phone phone) async {
    await phone.launch();
    final p = await loaded();
    await pumpEventQueue();
    await phone.settle();
    return p;
  }

  /// A phone after the move, with [files] in the ledger folder.
  Phone moved(
    Map<String, String> files, [
    Map<String, Object> prefs = const {},
  ]) =>
      Phone({...doneFlags, kLedgerMarkerKey: kLedgerMarkerValue, ...prefs})
        ..files = {for (final e in files.entries) e.key: bytes(e.value)};

  /// The ledger folder holds exactly [expected], byte for byte.
  void expectFiles(Phone phone, Map<String, String> expected) {
    expect(phone.files.keys.toSet(), expected.keys.toSet());
    for (final e in expected.entries) {
      expect(phone.files[e.key], bytes(e.value), reason: e.key);
    }
  }

  group('removed', () {
    test('a clean launch after the move removes the copy and nothing else, '
        'with two file calls more than a load without it', () async {
      final phone = moved({
        kLedgerFile: fileB,
        kLedgerBak: fileA,
        kLedgerPremigration: rawA,
      });
      final f = await phone.launch();
      final calls = <String>[];
      f.gate = (op, name) async => calls.add('$op($name)');
      final p = await loaded();
      expect(p.loadWarnings, isEmpty);
      expect(rowsOf(p), rowsB);
      expect(calls, [
        'exists(ledger.delete_owed)',
        'list()',
        'read(ledger.json)',
        'read(ledger.premigration.json)',
        'delete(ledger.premigration.json)',
      ]);
      await phone.settle();
      expectFiles(phone, {kLedgerFile: fileB, kLedgerBak: fileA});
      expect(phone.pref(kLedgerMarkerKey), kLedgerMarkerValue);
      expect(phone.pref(kLedgerPrefsKey), isNull);

      // The next launch makes no call for it.
      final g = await phone.launch();
      final again = <String>[];
      g.gate = (op, name) async => again.add('$op($name)');
      final q = await loaded();
      expect(rowsOf(q), rowsB);
      expect(again, [
        'exists(ledger.delete_owed)',
        'list()',
        'read(ledger.json)',
      ]);
      expectFiles(phone, {kLedgerFile: fileB, kLedgerBak: fileA});
    });

    test('the launch that moves keeps it; the next clean launch removes '
        'it', () async {
      final phone = Phone({...doneFlags, kLedgerPrefsKey: rawA});
      final first = await boot(phone);
      expect(rowsOf(first), rowsA);
      expectFiles(phone, {kLedgerFile: fileA, kLedgerPremigration: rawA});
      expect(phone.pref(kLedgerMarkerKey), kLedgerMarkerValue);
      expect(phone.pref(kLedgerPrefsKey), isNull);

      final second = await boot(phone);
      expect(rowsOf(second), rowsA);
      expect(second.loadWarnings, isEmpty);
      expectFiles(phone, {kLedgerFile: fileA});
    });

    test(
      'a failing delete is silent, and the next launch removes it',
      () async {
        final phone = moved({kLedgerFile: fileB, kLedgerPremigration: rawA});
        final f = await phone.launch();
        f.gate = (op, name) async {
          if (op == 'delete' && name == kLedgerPremigration) {
            throw StateError('A made-up delete failure');
          }
        };
        final p = await loaded();
        expect(p.loadWarnings, isEmpty);
        expect(p.persistFailed, isFalse);
        expect(rowsOf(p), rowsB);
        expectFiles(phone, {kLedgerFile: fileB, kLedgerPremigration: rawA});

        final next = await boot(phone);
        expect(rowsOf(next), rowsB);
        expectFiles(phone, {kLedgerFile: fileB});
      },
    );
  });

  group('kept', () {
    test('when the load read the backup', () async {
      final phone = moved({
        kLedgerFile: damagedB,
        kLedgerBak: fileA,
        kLedgerPremigration: rawA,
      });
      final p = await boot(phone);
      expect(p.loadWarnings, ['some transactions']);
      expect(rowsOf(p), rowsA);
      expectFiles(phone, {
        kLedgerUnreadable: damagedB,
        kLedgerBak: fileA,
        kLedgerPremigration: rawA,
      });
    });

    test('when the load read a temporary file', () async {
      final phone = moved({tempB: fileB, kLedgerPremigration: rawA});
      final p = await boot(phone);
      expect(p.loadWarnings, ['some transactions']);
      expect(rowsOf(p), rowsB);
      expectFiles(phone, {tempB: fileB, kLedgerPremigration: rawA});
    });

    test('when the load read the copy itself', () async {
      final phone = moved({kLedgerPremigration: rawA});
      final p = await boot(phone);
      expect(p.loadWarnings, ['some transactions']);
      expect(rowsOf(p), rowsA);
      expectFiles(phone, {kLedgerPremigration: rawA});
    });

    test('when an account did not load', () async {
      final phone = moved(
        {kLedgerFile: fileB, kLedgerPremigration: rawA},
        {
          'accounts_v1':
              '[{"id":"acct_bad","name":42,"type":"bank","keys":["ZZ:2222"]}]',
        },
      );
      final p = await boot(phone);
      expect(p.loadWarnings, isNotEmpty);
      expect(p.loadWarnings.where((w) => w.contains('transactions')), isEmpty);
      expectFiles(phone, {kLedgerFile: fileB, kLedgerPremigration: rawA});
    });

    test('when the rules did not load', () async {
      final phone = moved(
        {kLedgerFile: fileB, kLedgerPremigration: rawA},
        {'classifier_rules_v1': 'not a list'},
      );
      final p = await boot(phone);
      expect(p.loadWarnings, ['rules']);
      expectFiles(phone, {kLedgerFile: fileB, kLedgerPremigration: rawA});
    });

    test('when a row of ledger.json did not load', () async {
      const rawBad =
          '[{"id":"tx_m1","type":"expense","categoryId":"food","amount":88.0,'
          '"note":"Birch Deli","date":"2026-08-14T09:15:00.000",'
          '"source":"manual"},7]';
      // Framed by the code under test: these bytes are not checked.
      final phone = moved({
        kLedgerFile: utf8.decode(LedgerStore.frame(utf8.encode(rawBad))),
        kLedgerPremigration: rawA,
      });
      final p = await boot(phone);
      expect(p.loadWarnings, ['some transactions']);
      expect(phone.files.containsKey(kLedgerPremigration), isTrue);
    });

    test('when the marker key is absent (files adopted this launch), then '
        'removed by the next clean launch', () async {
      final phone = Phone({...doneFlags})
        ..files = {kLedgerFile: bytes(fileB), kLedgerPremigration: bytes(rawA)};
      final p = await boot(phone);
      expect(p.loadWarnings, isEmpty);
      expect(phone.pref(kLedgerMarkerKey), kLedgerMarkerValue);
      expectFiles(phone, {kLedgerFile: fileB, kLedgerPremigration: rawA});

      await boot(phone);
      expectFiles(phone, {kLedgerFile: fileB});
    });

    test('when the marker stays pending', () async {
      final phone = Phone({...doneFlags})
        ..files = {kLedgerFile: bytes(fileB), kLedgerPremigration: bytes(rawA)};
      await phone.launch(refuse: {kLedgerMarkerKey: 1});
      final p = await loaded();
      await phone.settle();
      expect(rowsOf(p), rowsB);
      expectFiles(phone, {kLedgerFile: fileB, kLedgerPremigration: rawA});
    });

    test('when a transactions_v1 leftover equal to it is found: the '
        'leftover goes as before, the copy on the next launch', () async {
      final phone = moved(
        {kLedgerFile: fileB, kLedgerPremigration: rawA},
        {kLedgerPrefsKey: rawA},
      );
      final p = await boot(phone);
      expect(p.loadWarnings, isEmpty);
      expect(rowsOf(p), rowsB);
      expect(phone.pref(kLedgerPrefsKey), isNull);
      expectFiles(phone, {kLedgerFile: fileB, kLedgerPremigration: rawA});
      expect(
        phone.files.keys.where((n) => n.startsWith(kLedgerFromOlderPrefix)),
        isEmpty,
      );

      await boot(phone);
      expectFiles(phone, {kLedgerFile: fileB});
    });

    test('when it is damaged, also after a launch that read nothing and a '
        'save that wrote a new ledger.json', () async {
      for (final damaged in ['{"not": "a list"}', '', '[{"id":"tx_m1",']) {
        final phone = moved({kLedgerPremigration: damaged});
        final p = await boot(phone);
        expect(p.loadWarnings, ['transactions'], reason: damaged);
        await p.addTransaction(
          type: TxType.expense,
          categoryId: 'food',
          amount: 31,
          note: 'Nettle Market',
          date: DateTime(2026, 9, 1, 8),
        );
        await phone.settle();
        final next = await boot(phone);
        expect(next.loadWarnings, isEmpty, reason: damaged);
        expect(rowsOf(next), ['31.0|Nettle Market'], reason: damaged);
        expect(
          phone.files[kLedgerPremigration],
          bytes(damaged),
          reason: damaged,
        );
      }
    });

    test('when it is damaged beside a valid ledger.json', () async {
      final phone = moved({kLedgerFile: fileB, kLedgerPremigration: 'xx['});
      final f = await phone.launch();
      final calls = <String>[];
      f.gate = (op, name) async => calls.add('$op($name)');
      final p = await loaded();
      expect(p.loadWarnings, isEmpty);
      expect(calls.last, 'read(ledger.premigration.json)');
      expectFiles(phone, {kLedgerFile: fileB, kLedgerPremigration: 'xx['});
    });

    test('in legacy mode (the move failed)', () async {
      final phone = Phone({...doneFlags, kLedgerPrefsKey: rawA});
      final f = await phone.launch();
      f.failNextSaves = 1;
      final p = await loaded();
      await phone.settle();
      expect(rowsOf(p), rowsA);
      expect(phone.pref(kLedgerMarkerKey), isNull);
      expectFiles(phone, {kLedgerPremigration: rawA});
    });

    test('in unreachable mode: the folder cannot be reached', () async {
      final phone = moved({kLedgerFile: fileB, kLedgerPremigration: rawA});
      final f = await phone.launch();
      f.unreachable = true;
      final p = await loaded();
      expect(p.loadWarnings, ['transactions']);
      expectFiles(phone, {kLedgerFile: fileB, kLedgerPremigration: rawA});
    });

    test('in unreachable mode: the folder cannot be listed', () async {
      final phone = moved({kLedgerFile: fileB, kLedgerPremigration: rawA});
      final f = await phone.launch();
      f.gate = (op, _) async {
        if (op == 'list') throw StateError('A made-up listing failure');
      };
      final p = await loaded();
      expect(p.loadWarnings, ['transactions']);
      expectFiles(phone, {kLedgerFile: fileB, kLedgerPremigration: rawA});
    });
  });

  group('a copy holding a row that does not decode', () {
    /// A 2.3.9 string: a good row and one whose type no version knows.
    const rawQ =
        '[{"id":"tx_q1","type":"expense","categoryId":"food","amount":31.0,'
        '"note":"Wren Grocer","date":"2026-05-01T09:00:00.000",'
        '"source":"manual"},{"id":"tx_q2","type":"nope","note":"Quartz Lamp"}]';

    Future<void> addRow(FinanceProvider p, String note) => p.addTransaction(
      type: TxType.expense,
      categoryId: 'food',
      amount: 2,
      note: note,
      date: DateTime(2026, 9, 9),
    );

    /// The move from [rawQ] with the quarantine write [failing] or not,
    /// two saves, then two clean launches: the copy stays byte for byte.
    Future<Phone> fromRawQ({required bool failing}) async {
      final phone = Phone({...doneFlags, kLedgerPrefsKey: rawQ});
      final f = await phone.launch();
      var fail = failing;
      f.gate = (op, name) async {
        if (fail && op == 'write' && name.startsWith('$kLedgerCorrupt.')) {
          fail = false;
          throw StateError('A made-up quarantine write failure');
        }
      };
      final p = await loaded();
      expect(p.loadWarnings, ['some transactions']);
      expect(rowsOf(p), ['31.0|Wren Grocer']);
      await addRow(p, 'Yew Stand');
      await addRow(p, 'Zinc Cafe');
      await phone.settle();
      expect(phone.pref(kLedgerMarkerKey), kLedgerMarkerValue);
      for (var launch = 1; launch <= 2; launch++) {
        final next = await boot(phone);
        expect(next.loadWarnings, isEmpty, reason: 'launch $launch');
        expect(rowsOf(next), [
          '2.0|Yew Stand',
          '2.0|Zinc Cafe',
          '31.0|Wren Grocer',
        ], reason: 'launch $launch');
        expect(
          phone.files[kLedgerPremigration],
          bytes(rawQ),
          reason: 'launch $launch',
        );
      }
      return phone;
    }

    test('the quarantine write failed: the copy, the only holder of that '
        'row, stays after two more clean launches', () async {
      final phone = await fromRawQ(failing: true);
      expect(phone.files.containsKey(kLedgerCorrupt), isFalse);
      final holders = [
        for (final e in phone.files.entries)
          if (utf8.decode(e.value, allowMalformed: true).contains('Quartz'))
            e.key,
      ];
      expect(holders, [kLedgerPremigration]);
    });

    test('the quarantine write landed: the copy stays too, since it still '
        'holds a row that does not decode', () async {
      final phone = await fromRawQ(failing: false);
      expect(phone.files[kLedgerCorrupt], bytes(rawQ));
    });

    test('an entry that is not an object keeps the copy beside a valid '
        'ledger.json', () async {
      const good =
          '{"id":"tx_m1","type":"expense","categoryId":"food","amount":88.0,'
          '"note":"Birch Deli","date":"2026-08-14T09:15:00.000",'
          '"source":"manual"}';
      for (final copy in ['[$good,7]', '[$good,"Birch Deli"]']) {
        final phone = moved({kLedgerFile: fileA, kLedgerPremigration: copy});
        final p = await boot(phone);
        expect(p.loadWarnings, isEmpty, reason: copy);
        expect(rowsOf(p), rowsA, reason: copy);
        expectFiles(phone, {kLedgerFile: fileA, kLedgerPremigration: copy});
        await boot(phone);
        expectFiles(phone, {kLedgerFile: fileA, kLedgerPremigration: copy});
      }
    });
  });

  group('stopped at every call of the launch that removes it', () {
    Future<void> launchThatMayStop(Future<void> Function() body) async {
      final done = Completer<void>();
      runZonedGuarded(() async {
        try {
          await body();
        } catch (_) {}
        await pumpEventQueue();
        done.complete();
      }, (_, _) {});
      await done.future;
    }

    test('the ledger is whole every time, and the copy ends up gone', () async {
      final base = moved({
        kLedgerFile: fileB,
        kLedgerBak: fileA,
        kLedgerPremigration: rawA,
      });
      var keptOnce = 0;
      for (final mode in KillMode.values) {
        var n = 1;
        for (; n < 200; n++) {
          final phone = base.copy();
          final kill = KillSwitch(at: n, mode: mode);
          await launchThatMayStop(() async {
            await phone.launch(kill: kill);
            await loaded();
          });
          final at = 'stopped at call $n, ${mode.name}';
          final stopped = kill.fired;
          await phone.settle();
          if (phone.files.containsKey(kLedgerPremigration)) keptOnce++;
          final next = await boot(phone);
          expect(rowsOf(next), rowsB, reason: at);
          expect(next.loadWarnings, isEmpty, reason: at);
          expectFiles(phone, {kLedgerFile: fileB, kLedgerBak: fileA});
          if (!stopped) break;
        }
        expect(n, lessThan(200), reason: 'the launch ends');
      }
      expect(keptOnce, greaterThan(0));
    });
  });

  group('the headless background import engine', () {
    Future<void> runEngine(FinanceProvider headless) async {
      final settings = SettingsProvider();
      await settings.load();
      await settings.setAutoImport(AutoImportFrequency.everySms);
      final result = await runBackgroundImport(
        headless,
        settings,
        BackgroundTrigger.sms,
        import: _OneRowImport(),
        notify: false,
      );
      expect(result.ok, isTrue);
      expect(result.imported, 1);
    }

    test('a clean engine launch after the move removes it', () async {
      SharedPreferences.setMockInitialValues({
        ...doneFlags,
        kLedgerMarkerKey: kLedgerMarkerValue,
      });
      final f = await currentLedgerFiles();
      f.files[kLedgerFile] = bytes(fileB);
      f.files[kLedgerPremigration] = bytes(rawA);
      final headless = await loaded();
      expect(headless.loadWarnings, isEmpty);
      expect(f.files.containsKey(kLedgerPremigration), isFalse);
      await runEngine(headless);
      final app = await loaded();
      expect(rowsOf(app), [...rowsB, '64.0|Quill Bakery']..sort());
    });

    test('the engine launch that moves keeps it; the app launch after '
        'removes it', () async {
      SharedPreferences.setMockInitialValues({
        ...doneFlags,
        kLedgerPrefsKey: rawA,
      });
      final f = await currentLedgerFiles();
      final headless = await loaded();
      expect(headless.loadWarnings, isEmpty);
      expect(utf8.decode(f.files[kLedgerPremigration]!), rawA);
      await runEngine(headless);
      expect(utf8.decode(f.files[kLedgerPremigration]!), rawA);
      final app = await loaded();
      expect(rowsOf(app), [...rowsA, '64.0|Quill Bakery']..sort());
      expect(f.files.containsKey(kLedgerPremigration), isFalse);
    });
  });

  group('Delete all data and a replace restore, as before', () {
    Map<String, dynamic> backup() => {
      'app': 'expense_tracker',
      'version': 38,
      'transactions': [
        {
          'id': 'tx_r1',
          'type': 'expense',
          'categoryId': 'food',
          'amount': 210.0,
          'note': 'Juniper Books',
          'date': '2026-07-11T12:00:00.000',
          'source': 'manual',
        },
      ],
      'accounts': <Object>[],
    };

    test('Delete all data with the copy present', () async {
      final phone = Phone({...doneFlags, kLedgerPrefsKey: rawA});
      final p = await boot(phone);
      expect(phone.files.containsKey(kLedgerPremigration), isTrue);
      await p.clearAll();
      expect(p.persistFailed, isFalse);
      await phone.settle();
      expectFiles(phone, {kLedgerFile: emptyFile, kLedgerBak: emptyFile});
    });

    test('Delete all data without the copy', () async {
      final phone = moved({kLedgerFile: fileB, kLedgerPremigration: rawA});
      final p = await boot(phone);
      expect(phone.files.containsKey(kLedgerPremigration), isFalse);
      await p.clearAll();
      expect(p.persistFailed, isFalse);
      await phone.settle();
      expectFiles(phone, {kLedgerFile: emptyFile, kLedgerBak: emptyFile});
    });

    test('a replace restore with the copy present leaves it; the next '
        'clean launch removes it', () async {
      final phone = Phone({...doneFlags, kLedgerPrefsKey: rawA});
      final p = await boot(phone);
      await p.importData(backup(), replace: true);
      expect(p.persistFailed, isFalse);
      await phone.settle();
      expect(phone.files.keys.toSet(), {
        kLedgerFile,
        kLedgerBak,
        kLedgerPremigration,
      });
      expect(utf8.decode(phone.files[kLedgerPremigration]!), rawA);
      expect(utf8.decode(phone.files[kLedgerBak]!), fileA);

      final next = await boot(phone);
      expect(rowsOf(next), ['210.0|Juniper Books']);
      expect(phone.files.keys.toSet(), {kLedgerFile, kLedgerBak});
    });

    test('a replace restore without the copy', () async {
      final phone = moved({kLedgerFile: fileB, kLedgerPremigration: rawA});
      final p = await boot(phone);
      await p.importData(backup(), replace: true);
      expect(p.persistFailed, isFalse);
      await phone.settle();
      expect(phone.files.keys.toSet(), {kLedgerFile, kLedgerBak});
      expect(utf8.decode(phone.files[kLedgerBak]!), fileB);
      final next = await boot(phone);
      expect(rowsOf(next), ['210.0|Juniper Books']);
    });
  });
}
