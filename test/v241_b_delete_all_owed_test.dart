import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/services/ledger_store.dart';

import 'ledger_test_files.dart';
import 'v240_ledger_store_test.dart' show doneFlags;

// The ledger and what the files must hold, written out by hand. The
// CRC-32 headers were worked out apart from the app, with Python's
// zlib.crc32 (which gives cbf43926 for "123456789").
const raw =
    '[{"id":"tx_a","type":"expense","categoryId":"food","amount":120.0,'
    '"note":"Lark Cafe","date":"2026-09-03T10:00:00.000","source":"manual"},'
    '{"id":"tx_b","type":"expense","categoryId":"food","amount":75.5,'
    '"note":"Fen Books","date":"2026-09-04T11:30:00.000","source":"manual"}]';
const rawFile = '{"ledger":1,"bytes":272,"crc32":"2371a733"}\n$raw';
const emptyFile = '{"ledger":1,"bytes":2,"crc32":"0d4cbb29"}\n[]';

/// The notes of the rows Delete all data must remove from every file.
const oldNotes = ['Lark Cafe', 'Fen Books', 'Harbour Kiosk'];

/// Rows as amount and note, sorted.
const rowsOld = ['120.0|Lark Cafe', '333.0|Harbour Kiosk', '75.5|Fen Books'];
const rowsNew = ['77.0|Ivy Florist'];

/// v2.4.1: a Delete all data that did not finish is finished by the next
/// save through the store, so no file keeps an old row behind it.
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

  String? text(Phone phone, String name) {
    final b = phone.files[name];
    return b == null ? null : utf8.decode(b, allowMalformed: true);
  }

  /// No ledger file and no preferences ledger holds an old row.
  void expectNoOldRow(Phone phone, String at) {
    for (final name in phone.files.keys) {
      for (final note in oldNotes) {
        expect(text(phone, name), isNot(contains(note)), reason: '$at: $name');
      }
    }
    for (final note in oldNotes) {
      expect(
        '${phone.pref(kLedgerPrefsKey)}',
        isNot(contains(note)),
        reason: '$at: $kLedgerPrefsKey',
      );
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

  Future<void> addOldRow(FinanceProvider p) => p.addTransaction(
    type: TxType.expense,
    categoryId: 'food',
    amount: 333,
    note: 'Harbour Kiosk',
    date: DateTime(2026, 9, 11, 9),
  );

  Future<void> addNewRow(FinanceProvider p) => p.addTransaction(
    type: TxType.expense,
    categoryId: 'food',
    amount: 77,
    note: 'Ivy Florist',
    date: DateTime(2026, 9, 20, 18),
  );

  /// After the move and one save: `ledger.json` holds three old rows, the
  /// backup two, the move copy two.
  Future<Phone> movedPhone() async {
    final base = Phone({...doneFlags, kLedgerPrefsKey: raw});
    final p = await boot(base);
    await addOldRow(p);
    await base.settle();
    expect(text(base, kLedgerBak), rawFile);
    expect(text(base, kLedgerPremigration), raw);
    return base;
  }

  Future<void> failListing(String op, String name) async {
    if (op == 'list') throw StateError('A made-up listing failure');
  }

  group('file mode', () {
    test(
      'the empty save fails, then Retry: no file keeps an old row',
      () async {
        final phone = (await movedPhone()).copy();
        final f = await phone.launch();
        final p = await loaded();
        f.failNextSaves = 1;
        await p.clearAll();
        expect(p.persistFailed, isTrue);
        // The owed file stays until a save finishes the delete.
        expect(phone.files.keys.toSet(), {kLedgerFile, 'ledger.delete_owed'});

        await p.retryPersist();
        expect(p.persistFailed, isFalse);
        await phone.settle();
        expect(phone.files.keys, [kLedgerFile]);
        expect(text(phone, kLedgerFile), emptyFile);
        expectNoOldRow(phone, 'after Retry');

        // The next save keeps a backup again: of the empty ledger.
        await addNewRow(p);
        await phone.settle();
        expect(text(phone, kLedgerBak), emptyFile);
        expectNoOldRow(phone, 'after the next save');
        final next = await boot(phone);
        expect(rowsOf(next), rowsNew);
        expect(next.loadWarnings, isEmpty);
      },
    );

    test('the empty save fails, then a new row is saved (not Retry): no file '
        'keeps an old row', () async {
      final phone = (await movedPhone()).copy();
      final f = await phone.launch();
      final p = await loaded();
      f.failNextSaves = 1;
      await p.clearAll();
      expect(p.persistFailed, isTrue);

      await addNewRow(p);
      expect(p.persistFailed, isFalse);
      await phone.settle();
      expect(phone.files.keys, [kLedgerFile]);
      expectNoOldRow(phone, 'after the save');
      final next = await boot(phone);
      expect(rowsOf(next), rowsNew);
    });

    test('the folder listing fails before any delete, then Retry removes '
        'every older copy', () async {
      final phone = (await movedPhone()).copy();
      final f = await phone.launch();
      final p = await loaded();
      // v2.4.3: this clean launch removed the move copy; put it back.
      phone.files[kLedgerPremigration] = utf8.encode(raw);
      f.gate = failListing;
      await p.clearAll();
      expect(p.persistFailed, isTrue);
      expect(phone.files.keys.toSet(), {
        kLedgerFile,
        kLedgerBak,
        kLedgerPremigration,
        'ledger.delete_owed',
      });

      f.gate = null;
      await p.retryPersist();
      expect(p.persistFailed, isFalse);
      await phone.settle();
      expect(phone.files.keys, [kLedgerFile]);
      expect(text(phone, kLedgerFile), emptyFile);
      expectNoOldRow(phone, 'after Retry');
    });

    test('a listing that keeps failing fails every save, and the ledger '
        'stays the old one whole', () async {
      final phone = (await movedPhone()).copy();
      final f = await phone.launch();
      final p = await loaded();
      f.gate = failListing;
      await p.clearAll();
      await p.retryPersist();
      expect(p.persistFailed, isTrue);
      await addNewRow(p);
      expect(p.persistFailed, isTrue);
      await phone.settle();
      expect(text(phone, kLedgerBak), rawFile);
      final next = await boot(phone);
      expect(rowsOf(next), rowsOld);
      expect(next.loadWarnings, isEmpty);
    });

    test(
      'a delete that fails once: the save right after removes the copy',
      () async {
        final phone = (await movedPhone()).copy();
        final f = await phone.launch();
        final p = await loaded();
        // v2.4.3: this clean launch removed the move copy; put it back.
        phone.files[kLedgerPremigration] = utf8.encode(raw);
        var refusals = 1;
        f.gate = (op, name) async {
          if (op == 'delete' && name == kLedgerPremigration && refusals > 0) {
            refusals--;
            throw StateError('A made-up delete failure');
          }
        };
        await p.clearAll();
        expect(p.persistFailed, isFalse);
        await phone.settle();
        expect(phone.files.keys, [kLedgerFile]);
        expect(text(phone, kLedgerFile), emptyFile);
        expectNoOldRow(phone, 'after Delete all data');

        // Finished: the next save keeps its backup again.
        await addNewRow(p);
        await phone.settle();
        expect(text(phone, kLedgerBak), emptyFile);
      },
    );

    test('a copy that will not delete does not block saves; once it goes, '
        'no file keeps an old row', () async {
      final phone = (await movedPhone()).copy();
      final f = await phone.launch();
      final p = await loaded();
      // v2.4.3: this clean launch removed the move copy; put it back.
      phone.files[kLedgerPremigration] = utf8.encode(raw);
      var stuck = true;
      f.gate = (op, name) async {
        if (op == 'delete' && name == kLedgerPremigration && stuck) {
          throw StateError('A made-up delete failure');
        }
      };
      await p.clearAll();
      expect(p.persistFailed, isFalse);
      await addNewRow(p);
      expect(p.persistFailed, isFalse);
      await phone.settle();
      expect(phone.files.keys.toSet(), {
        kLedgerFile,
        kLedgerPremigration,
        'ledger.delete_owed',
      });

      stuck = false;
      await addNewRow(p);
      await phone.settle();
      expect(phone.files.keys, [kLedgerFile]);
      expectNoOldRow(phone, 'after the copy went');
    });
  });

  test('legacy mode: the listing fails, then Retry removes the files and '
      'empties the preferences ledger', () async {
    final phone = Phone({...doneFlags, kLedgerPrefsKey: raw});
    final f = await phone.launch();
    // The move's ledger write fails: the move copy is left, the launch
    // stays on preferences.
    f.failNextSaves = 1;
    final p = await loaded();
    await phone.settle();
    expect(phone.pref(kLedgerMarkerKey), isNull);
    expect(text(phone, kLedgerPremigration), raw);

    f.gate = failListing;
    await p.clearAll();
    expect(p.persistFailed, isTrue);
    await phone.settle();
    expect(phone.pref(kLedgerPrefsKey), raw);

    f.gate = null;
    await p.retryPersist();
    expect(p.persistFailed, isFalse);
    await phone.settle();
    expect(phone.files, isEmpty);
    expect(phone.pref(kLedgerPrefsKey), '[]');
    expectNoOldRow(phone, 'after Retry');
  });

  test('the owed sweep stays on the files it was raised for', () async {
    SharedPreferences.setMockInitialValues({
      ...doneFlags,
      kLedgerMarkerKey: kLedgerMarkerValue,
    });
    final sp = await SharedPreferences.getInstance();
    final first = TestLedgerFiles();
    first.files[kLedgerFile] = utf8.encode(rawFile);
    final other = TestLedgerFiles();
    other.files[kLedgerFile] = utf8.encode(rawFile);
    other.files[kLedgerPremigration] = utf8.encode(raw);
    var current = first;
    final store = LedgerStore((_) async => current);
    await store.open(sp);
    first.gate = failListing;
    await expectLater(store.clearForDeleteAll(sp), throwsA(isA<StateError>()));
    first.gate = null;

    // A new preferences instance points the store at other files.
    current = other;
    SharedPreferences.setMockInitialValues({
      ...doneFlags,
      kLedgerMarkerKey: kLedgerMarkerValue,
    });
    final sp2 = await SharedPreferences.getInstance();
    expect(await store.save(sp2, '[]'), isTrue);
    expect(other.files.keys.toSet(), {
      kLedgerFile,
      kLedgerBak,
      kLedgerPremigration,
    });
    expect(utf8.decode(other.files[kLedgerBak]!), rawFile);
  });

  group('stopped at every call of the save that finishes it', () {
    /// Runs [body] as one launch that may be stopped part way.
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

    /// Delete all data with [fail] in place, then [owedSave] with it
    /// [heal]ed, stopped at every call: the next launch reads the old
    /// ledger whole or the new one ([after]) whole.
    Future<void> everyStop({
      required void Function(TestLedgerFiles f) fail,
      required void Function(TestLedgerFiles f) heal,
      required Future<void> Function(FinanceProvider p) owedSave,
      required List<String> after,
    }) async {
      final base = await movedPhone();
      var keptOld = 0;
      var finished = 0;
      for (final mode in KillMode.values) {
        var n = 1;
        for (; n < 500; n++) {
          final phone = base.copy();
          final kill = KillSwitch();
          await launchThatMayStop(() async {
            final f = await phone.launch(kill: kill);
            final p = await loaded();
            fail(f);
            await p.clearAll();
            heal(f);
            kill
              ..at = kill.calls + n
              ..mode = mode;
            await owedSave(p);
          });
          final at = 'stopped at call $n of the save, ${mode.name}';
          final stopped = kill.fired;
          final next = await boot(phone);
          final rows = rowsOf(next);
          expect(next.loadWarnings, isEmpty, reason: at);
          expect(rows, anyOf(equals(rowsOld), equals(after)), reason: at);
          if (rows.join() == rowsOld.join()) {
            keptOld++;
            expect(
              text(phone, kLedgerFile),
              contains('Harbour Kiosk'),
              reason: at,
            );
          } else {
            finished++;
            expectNoOldRow(phone, at);
          }
          if (!stopped) {
            expect(rows, after, reason: 'not stopped: the save landed');
            expectNoOldRow(phone, 'not stopped');
            break;
          }
        }
        expect(n, lessThan(500), reason: 'the launch ends');
      }
      expect(keptOld, greaterThan(0));
      expect(finished, greaterThan(0));
    }

    test('Retry after a failed empty save', () async {
      await everyStop(
        fail: (f) => f.failNextSaves = 1,
        heal: (_) {},
        owedSave: (p) => p.retryPersist(),
        after: const [],
      );
    });

    test('Retry after a failed listing', () async {
      await everyStop(
        fail: (f) => f.gate = failListing,
        heal: (f) => f.gate = null,
        owedSave: (p) => p.retryPersist(),
        after: const [],
      );
    });

    test('a new row saved after a failed listing', () async {
      await everyStop(
        fail: (f) => f.gate = failListing,
        heal: (f) => f.gate = null,
        owedSave: addNewRow,
        after: rowsNew,
      );
    });
  });
}
