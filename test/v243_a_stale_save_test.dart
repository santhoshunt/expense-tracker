import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
// The recording store extends the plugin's in-memory store, which only the
// platform interface exports. shared_preferences brings it in.
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/services/ledger_store.dart';

import 'ledger_test_files.dart';
import 'v240_ledger_store_test.dart' show doneFlags;
import 'v241_a_startup_flags_test.dart' show smsFile;

// Every name, amount and id here is made up.
const rawOld =
    '[{"id":"tx_d1","type":"expense","categoryId":"food","amount":64.0,'
    '"note":"Dune Pantry","date":"2026-08-02T09:00:00.000","source":"manual"},'
    '{"id":"tx_d2","type":"expense","categoryId":"food","amount":19.5,'
    '"note":"Elm Laundry","date":"2026-08-03T18:30:00.000","source":"manual"}]';

/// The empty ledger's file, written out by hand (CRC-32 of "[]" is
/// 0d4cbb29, from Python's zlib.crc32).
const emptyFile = '{"ledger":1,"bytes":2,"crc32":"0d4cbb29"}\n[]';

/// Notes of rows saved before Delete all data, and of the row whose save
/// is still encoding when it starts. None may be in any file afterwards.
const oldNotes = ['Dune Pantry', 'Elm Laundry', 'Harbour Kiosk', 'Moss Stall'];
const staleNote = 'Gale Kiosk';

const rowsOld = ['19.5|Elm Laundry', '333.0|Harbour Kiosk', '64.0|Dune Pantry'];
const rowsOldAndStale = [
  '19.5|Elm Laundry',
  '333.0|Harbour Kiosk',
  '58.0|Gale Kiosk',
  '64.0|Dune Pantry',
];
const rowsRestored = ['210.0|Juniper Books', '45.0|Kestrel Tea'];

/// A backup file's data, written out by hand: two rows, no accounts.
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
    {
      'id': 'tx_r2',
      'type': 'expense',
      'categoryId': 'food',
      'amount': 45.0,
      'note': 'Kestrel Tea',
      'date': '2026-07-12T08:00:00.000',
      'source': 'manual',
    },
  ],
  'accounts': <Object>[],
};

/// Holds the ledger encodes of the saves that start while [holding] is
/// true, each until the test releases it.
class EncodeGate {
  EncodeGate(this.real);

  final Future<String> Function(List<Map<String, dynamic>>) real;
  bool holding = false;
  final List<Completer<void>> _held = [];
  final List<Completer<void>> _returned = [];

  int get count => _held.length;

  Future<String> encode(List<Map<String, dynamic>> maps) async {
    if (!holding) return real(maps);
    final go = Completer<void>();
    final returned = Completer<void>();
    _held.add(go);
    _returned.add(returned);
    // The real encode (an isolate for 800 rows or more) starts at once.
    final blob = real(maps);
    await go.future;
    final text = await blob;
    returned.complete();
    return text;
  }

  /// Waits until [n] encodes are held.
  Future<void> waitFor(int n) async {
    for (var i = 0; i < 1000 && _held.length < n; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 1));
    }
    expect(_held.length, greaterThanOrEqualTo(n), reason: 'encodes held');
  }

  /// Lets encode [i] finish, and returns once the save that awaited it
  /// has gone on to its check and its call to the store.
  Future<void> release(int i) async {
    if (_held[i].isCompleted) return;
    _held[i].complete();
    await _returned[i].future;
    await pumpEventQueue();
  }
}

/// Records every value written to the preferences ledger key.
class _RecordingStore extends InMemorySharedPreferencesStore {
  _RecordingStore(super.data) : super.withData();

  final List<String> ledgerWrites = [];

  @override
  Future<bool> setValue(String valueType, String key, Object value) {
    if (key == 'flutter.$kLedgerPrefsKey') ledgerWrites.add('$value');
    return super.setValue(valueType, key, value);
  }
}

/// v2.4.3: a ledger save whose rows were taken before Delete all data
/// emptied memory never lands them afterwards.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final realEncoder = FinanceProvider.txBlobEncoder;
  late EncodeGate enc;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    setCustomCategories(const []);
    setBuiltinOverrides(const {});
    FinanceProvider.useIsolateCodec = false;
    enc = EncodeGate(realEncoder);
    FinanceProvider.txBlobEncoder = enc.encode;
  });

  tearDown(() {
    FinanceProvider.txBlobEncoder = realEncoder;
    FinanceProvider.useIsolateCodec = false;
    useTestLedgerFiles();
    SharedPreferences.setMockInitialValues({});
  });

  List<String> rowsOf(FinanceProvider p) =>
      [for (final t in p.transactions) '${t.amount}|${t.note}']..sort();

  String text(Phone phone, String name) =>
      utf8.decode(phone.files[name]!, allowMalformed: true);

  /// No file in the ledger folder and no preferences value on disk holds
  /// a row saved before the delete, or the stale row.
  void expectNoOldRow(Phone phone, String at) {
    for (final name in phone.files.keys) {
      for (final note in [...oldNotes, staleNote]) {
        expect(text(phone, name), isNot(contains(note)), reason: '$at: $name');
      }
    }
    for (final e in phone.prefsData.entries) {
      for (final note in [...oldNotes, staleNote]) {
        expect('${e.value}', isNot(contains(note)), reason: '$at: ${e.key}');
      }
    }
  }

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

  Future<void> addRow(FinanceProvider p, String note, double amount) =>
      p.addTransaction(
        type: TxType.expense,
        categoryId: 'food',
        amount: amount,
        note: note,
        date: DateTime(2026, 8, 9, 10),
      );

  Future<void> addStaleRow(FinanceProvider p) => addRow(p, staleNote, 58);

  /// After the move and one save: three old rows in `ledger.json`.
  Future<Phone> movedPhone() async {
    final base = Phone({...doneFlags, kLedgerPrefsKey: rawOld});
    final p = await boot(base);
    await addRow(p, 'Harbour Kiosk', 333);
    await base.settle();
    expect(rowsOf(p), rowsOld);
    return base;
  }

  /// The move's ledger write failed: the ledger stays in preferences.
  Future<Phone> legacyPhone() async {
    final base = Phone({...doneFlags, kLedgerPrefsKey: rawOld});
    final f = await base.launch();
    f.failNextSaves = 1;
    final p = await loaded();
    await addRow(p, 'Harbour Kiosk', 333);
    await base.settle();
    expect(base.pref(kLedgerMarkerKey), isNull);
    expect(rowsOf(p), rowsOld);
    return base;
  }

  /// Starts the stale row's save and holds its encode; `done` completes
  /// with the save.
  Future<({Future<void> done})> staleSave(FinanceProvider p) async {
    enc.holding = true;
    final stale = addStaleRow(p);
    await enc.waitFor(1);
    enc.holding = false;
    return (done: stale);
  }

  group('a save still encoding when Delete all data starts', () {
    /// The stale encode finishes at the store call [at] names, or after
    /// Delete all data returned when [at] is null.
    Future<void> staleAcrossDelete(
      Phone base, {
      required bool Function(String op, String name)? at,
    }) async {
      final phone = base.copy();
      final f = await phone.launch();
      final p = await loaded();
      final stale = (await staleSave(p)).done;
      f.gate = (op, name) async {
        if (at != null && at(op, name)) await enc.release(0);
      };
      await p.clearAll();
      f.gate = null;
      await enc.release(0);
      await stale;

      expect(p.transactions, isEmpty, reason: 'memory');
      expect(p.persistFailed, isFalse, reason: 'no banner');
      await phone.settle();
      expect(phone.files.keys.toSet(), {kLedgerFile, kLedgerBak});
      expect(text(phone, kLedgerFile), emptyFile);
      expect(text(phone, kLedgerBak), emptyFile);
      expectNoOldRow(phone, 'after Delete all data');

      final next = await boot(phone);
      expect(next.transactions, isEmpty, reason: 'relaunch');
      expect(next.loadWarnings, isEmpty);
      expectNoOldRow(phone, 'after the relaunch');
    }

    test('(a) it finishes while the store is sweeping the copies', () async {
      await staleAcrossDelete(await movedPhone(), at: (op, _) => op == 'list');
    });

    test('(b) it finishes after the empty ledger landed, before Delete all '
        "data's own save", () async {
      await staleAcrossDelete(
        await movedPhone(),
        at: (op, name) => op == 'delete' && name == kLedgerDeleteOwed,
      );
    });

    test('(c) it finishes after Delete all data returned', () async {
      await staleAcrossDelete(await movedPhone(), at: null);
    });

    test('(a) with 900 rows, so the encode runs in an isolate', () async {
      final big = jsonEncode([
        for (var i = 0; i < 900; i++)
          {
            'id': 'tx_big_$i',
            'type': 'expense',
            'categoryId': 'food',
            'amount': 10.0 + i,
            'note': 'Moss Stall $i',
            'date': '2026-06-01T10:00:00.000',
            'source': 'manual',
          },
      ]);
      final base = Phone({...doneFlags, kLedgerPrefsKey: big});
      await boot(base);
      FinanceProvider.useIsolateCodec = true;
      await staleAcrossDelete(base, at: (op, _) => op == 'list');
    });

    test('a voided save leaves the banner of a delete whose empty ledger '
        'failed; Retry then empties the ledger', () async {
      final phone = (await movedPhone()).copy();
      final f = await phone.launch();
      final p = await loaded();
      final stale = (await staleSave(p)).done;
      // The delete's empty ledger write fails.
      f.failNextSaves = 1;
      await p.clearAll();
      expect(p.persistFailed, isTrue);
      await enc.release(0);
      await stale;
      expect(p.persistFailed, isTrue, reason: 'the voided save hid it');
      expect(p.transactions, isEmpty);
      await phone.settle();
      for (final name in phone.files.keys) {
        expect(text(phone, name), isNot(contains(staleNote)), reason: name);
      }

      await p.retryPersist();
      expect(p.persistFailed, isFalse);
      await phone.settle();
      expect(text(phone, kLedgerFile), emptyFile);
      expectNoOldRow(phone, 'after Retry');
      final next = await boot(phone);
      expect(next.transactions, isEmpty);
    });

    test('a save already handed to the store lands before the delete, and '
        'the delete wins', () async {
      final phone = (await movedPhone()).copy();
      final f = await phone.launch();
      final p = await loaded();
      final ops = <String>[];
      final saveHeld = Completer<void>();
      final saveGo = Completer<void>();
      f.gate = (op, name) async {
        ops.add('$op $name');
        if (op == 'write' &&
            LedgerStore.ledgerTempTime(name) != null &&
            !saveHeld.isCompleted) {
          saveHeld.complete();
          await saveGo.future;
        }
      };
      final stale = addStaleRow(p);
      await saveHeld.future;
      final delete = p.clearAll();
      await pumpEventQueue();
      saveGo.complete();
      await stale;
      await delete;

      expect(p.persistFailed, isFalse);
      expect(p.transactions, isEmpty);
      final staleSave = ops.indexWhere(
        (o) => o.startsWith('rename ledger.json.'),
      );
      final deleteStart = ops.indexOf('write $kLedgerDeleteOwed');
      expect(staleSave, greaterThanOrEqualTo(0));
      expect(staleSave, lessThan(deleteStart), reason: ops.join('\n'));
      await phone.settle();
      expect(text(phone, kLedgerFile), emptyFile);
      expectNoOldRow(phone, 'after Delete all data');
      final next = await boot(phone);
      expect(next.transactions, isEmpty);
    });

    test('a voided save does not settle a start-up flag owed on the '
        'ledger', () async {
      const flag = 'sms_body_migrated_v1';
      final phone = Phone({
        for (final e in doneFlags.entries)
          if (e.key != flag) e.key: e.value,
        kLedgerMarkerKey: kLedgerMarkerValue,
      })..files[kLedgerFile] = utf8.encode(smsFile);
      final f = await phone.launch();
      f.failNextSaves = 1;
      final p = await loaded();
      expect(p.persistFailed, isTrue, reason: 'the flag is owed');
      final stale = (await staleSave(p)).done;
      // Delete all data's own save then leaves the ledger out, so only
      // the voided save could settle the flag.
      f.failNextSaves = 1;
      await p.clearAll();
      await enc.release(0);
      await stale;
      expect((await SharedPreferences.getInstance()).getBool(flag), isNull);
      await phone.settle();
      expect(phone.pref(flag), isNull);
    });

    test('legacy mode: no save after Delete all data began writes an old '
        'row to the preferences ledger', () async {
      final store = _RecordingStore({
        for (final e in doneFlags.entries) 'flutter.${e.key}': e.value,
        'flutter.$kLedgerPrefsKey': rawOld,
      });
      SharedPreferencesStorePlatform.instance = store;
      SharedPreferences.resetStatic();
      final prefs = await SharedPreferences.getInstance();
      final f = ledgerFilesFor(prefs);
      f.failNextSaves = 1;
      final p = await loaded();
      expect(prefs.containsKey(kLedgerMarkerKey), isFalse, reason: 'legacy');
      await addRow(p, 'Harbour Kiosk', 333);

      final stale = (await staleSave(p)).done;
      f.gate = (op, _) async {
        if (op == 'list') await enc.release(0);
      };
      final from = store.ledgerWrites.length;
      await p.clearAll();
      f.gate = null;
      await enc.release(0);
      await stale;
      expect(store.ledgerWrites.sublist(from), ['[]']);
      expect(prefs.getString(kLedgerPrefsKey), '[]');
      expect(p.transactions, isEmpty);
      expect(p.persistFailed, isFalse);
      expect(f.files, isEmpty);
    });
  });

  group('stopped at every call of Delete all data with a stale save in '
      'flight', () {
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

    Future<void> everyStop({required bool legacy}) async {
      final base = legacy ? await legacyPhone() : await movedPhone();
      var keptOld = 0;
      var emptied = 0;
      for (final mode in KillMode.values) {
        var n = 1;
        for (; n < 500; n++) {
          final phone = base.copy();
          final kill = KillSwitch();
          enc = EncodeGate(realEncoder);
          FinanceProvider.txBlobEncoder = enc.encode;
          await launchThatMayStop(() async {
            final f = await phone.launch(kill: kill);
            if (legacy) f.failNextSaves = 1;
            final p = await loaded();
            final stale = (await staleSave(p)).done;
            kill
              ..at = kill.calls + n
              ..mode = mode;
            f.gate = (op, _) async {
              if (op == 'list') await enc.release(0);
            };
            try {
              await p.clearAll();
            } finally {
              await enc.release(0);
            }
            await stale;
          });
          final at = 'stopped at call $n of Delete all data, ${mode.name}';
          final stopped = kill.fired;
          final next = await boot(phone);
          final rows = rowsOf(next);
          expect(next.loadWarnings, isEmpty, reason: at);
          expect(rows, anyOf(equals(rowsOld), isEmpty), reason: at);
          if (rows.isEmpty) {
            emptied++;
            expectNoOldRow(phone, at);
          } else {
            keptOld++;
          }
          if (!stopped) {
            expect(rows, isEmpty, reason: 'not stopped: the delete landed');
            break;
          }
        }
        expect(n, lessThan(500), reason: 'the launch ends');
      }
      expect(keptOld, greaterThan(0));
      expect(emptied, greaterThan(0));
    }

    test('file mode', () async {
      await everyStop(legacy: false);
    });

    test('legacy mode', () async {
      await everyStop(legacy: true);
    });
  });

  group('a stale save across a replace restore', () {
    /// Holds the stale row's encode and the restore's, releases them in
    /// [order] (0 the stale, 1 the restore); [failRestore] fails the
    /// restore's ledger save, so it rolls back.
    Future<void> across({
      required List<int> order,
      bool failRestore = false,
    }) async {
      final phone = (await movedPhone()).copy();
      final f = await phone.launch();
      final p = await loaded();
      enc.holding = true;
      final stale = addStaleRow(p);
      await enc.waitFor(1);
      final restore = p.importData(backup(), replace: true);
      final restored = restore.then<Object?>((_) => null, onError: (e) => e);
      await enc.waitFor(2);
      enc.holding = false;
      for (final i in order) {
        if (i == 1 && failRestore) f.failNextSaves = 1;
        await enc.release(i);
        await (i == 0 ? stale : restored);
      }
      final error = await restored;
      await stale;

      final expected = failRestore ? rowsOldAndStale : rowsRestored;
      if (failRestore) {
        expect(error, isA<FormatException>());
      } else {
        expect(error, isNull);
      }
      expect(rowsOf(p), expected, reason: 'memory');
      expect(p.persistFailed, isFalse);
      await phone.settle();
      final stored = [
        for (final r in jsonDecode(phone.ledgerText!) as List)
          '${(r as Map)['amount']}|${r['note']}',
      ]..sort();
      expect(stored, expected, reason: 'ledger.json');
      final next = await boot(phone);
      expect(rowsOf(next), expected, reason: 'relaunch');
      expect(next.loadWarnings, isEmpty);
    }

    test('the stale encode finishes first', () async {
      await across(order: [0, 1]);
    });

    test('the restore encode finishes first', () async {
      await across(order: [1, 0]);
    });

    test('the stale save lands, then the restore save fails and rolls '
        'back', () async {
      await across(order: [0, 1], failRestore: true);
    });

    test('the restore save fails and rolls back, then the stale encode '
        'finishes', () async {
      await across(order: [1, 0], failRestore: true);
    });
  });

  group('a stale save across a merge restore', () {
    Future<void> across(List<int> order) async {
      final phone = (await movedPhone()).copy();
      await phone.launch();
      final p = await loaded();
      enc.holding = true;
      final stale = addStaleRow(p);
      await enc.waitFor(1);
      final merge = p.importData(backup(), replace: false);
      await enc.waitFor(2);
      enc.holding = false;
      for (final i in order) {
        await enc.release(i);
      }
      await merge;
      await stale;
      expect(p.persistFailed, isFalse);
      await phone.settle();
      final notes = phone.ledgerText!;
      for (final note in ['Juniper Books', 'Kestrel Tea', staleNote]) {
        expect(notes, contains(note));
      }
      final next = await boot(phone);
      expect(rowsOf(next), [...rowsOldAndStale, ...rowsRestored]..sort());
    }

    test('the stale encode finishes first', () async {
      await across([0, 1]);
    });

    test('the merge encode finishes first', () async {
      await across([1, 0]);
    });
  });

  group('two rapid saves, as before', () {
    Future<void> pair(List<int> order, int saves) async {
      final phone = (await movedPhone()).copy();
      final f = await phone.launch();
      final p = await loaded();
      final before = f.ledgerSaves;
      enc.holding = true;
      final first = addRow(p, 'Lime Bakery', 12);
      await enc.waitFor(1);
      final second = addRow(p, 'Maple Fuel', 900);
      await enc.waitFor(2);
      enc.holding = false;
      for (final i in order) {
        await enc.release(i);
      }
      await first;
      await second;
      expect(p.persistFailed, isFalse);
      expect(f.ledgerSaves - before, saves);
      await phone.settle();
      final next = await boot(phone);
      expect(
        rowsOf(next),
        ['12.0|Lime Bakery', ...rowsOld, '900.0|Maple Fuel']..sort(),
      );
    }

    test('the newer encode finishes first: it lands, the older is '
        'skipped', () async {
      await pair([1, 0], 1);
    });

    test('in order: both land, the newer last', () async {
      await pair([0, 1], 2);
    });
  });
}
