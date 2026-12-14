import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/services/ledger_store.dart';

import 'ledger_test_files.dart';
import 'v240_ledger_store_test.dart' show doneFlags;

// The ledgers and what the files must hold, written out by hand. The
// CRC-32 headers were worked out apart from the app, with Python's
// zlib.crc32 (which gives cbf43926 for "123456789"). Every name, amount and
// id is made up.
const raw =
    '[{"id":"tx_a","type":"expense","categoryId":"food","amount":120.0,'
    '"note":"Lark Cafe","date":"2026-09-03T10:00:00.000","source":"manual"},'
    '{"id":"tx_b","type":"expense","categoryId":"food","amount":75.5,'
    '"note":"Fen Books","date":"2026-09-04T11:30:00.000","source":"manual"}]';
const rawFile = '{"ledger":1,"bytes":272,"crc32":"2371a733"}\n$raw';
const emptyFile = '{"ledger":1,"bytes":2,"crc32":"0d4cbb29"}\n[]';

/// A valid `ledger.json` holding other rows than the preferences string.
const otherRaw =
    '[{"id":"tx_f","type":"expense","categoryId":"food","amount":64.0,'
    '"note":"Quill Stationers","date":"2026-09-05T09:15:00.000",'
    '"source":"manual"}]';
const otherFile = '{"ledger":1,"bytes":143,"crc32":"3b3ba6a1"}\n$otherRaw';

/// The clock the store names files by, and the set-aside name it gives.
final fixedClock = DateTime.fromMillisecondsSinceEpoch(1764806400000);
const setAsideName = 'ledger.before_move.1764806400000.json';

const rowsRaw = ['120.0|Lark Cafe', '75.5|Fen Books'];

/// v2.4.1: the move out of preferences never replaces a valid
/// `ledger.json` that holds other rows: that file is kept under a name of
/// its own first.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    setCustomCategories(const []);
    setBuiltinOverrides(const {});
    FinanceProvider.useIsolateCodec = false;
    LedgerStore.clock = () => fixedClock;
  });

  tearDown(() {
    LedgerStore.clock = DateTime.now;
    useTestLedgerFiles();
    SharedPreferences.setMockInitialValues({});
  });

  List<String> rowsOf(FinanceProvider p) =>
      [for (final t in p.transactions) '${t.amount}|${t.note}']..sort();

  String? text(Phone phone, String name) {
    final b = phone.files[name];
    return b == null ? null : utf8.decode(b, allowMalformed: true);
  }

  /// The names of the files holding exactly [content]'s bytes.
  List<String> holding(Phone phone, String content) {
    final bytes = utf8.encode(content);
    return [
      for (final e in phone.files.entries)
        if (e.value.length == bytes.length &&
            List.generate(
              bytes.length,
              (i) => e.value[i] == bytes[i],
            ).every((same) => same))
          e.key,
    ];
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

  Phone unmovedOver(String ledgerJson) =>
      Phone({...doneFlags, kLedgerPrefsKey: raw})
        ..files[kLedgerFile] = utf8.encode(ledgerJson);

  test('a valid ledger.json with other rows is set aside byte for byte, and '
      'the string becomes the ledger', () async {
    final phone = unmovedOver(otherFile);
    final p = await boot(phone);
    expect(rowsOf(p), rowsRaw);
    expect(p.loadWarnings, isEmpty);
    expect(phone.files.keys.toSet(), {
      kLedgerFile,
      kLedgerPremigration,
      setAsideName,
    });
    expect(text(phone, kLedgerFile), rawFile);
    expect(text(phone, kLedgerPremigration), raw);
    expect(phone.files[setAsideName], utf8.encode(otherFile));
    expect(phone.pref(kLedgerMarkerKey), kLedgerMarkerValue);
    expect(phone.pref(kLedgerPrefsKey), isNull);

    // Never read: the next launch reads ledger.json and leaves it be.
    final next = await boot(phone);
    expect(rowsOf(next), rowsRaw);
    expect(next.loadWarnings, isEmpty);
    expect(phone.files[setAsideName], utf8.encode(otherFile));

    // A save keeps it too; Delete all data removes it.
    await next.addTransaction(
      type: TxType.expense,
      categoryId: 'food',
      amount: 18,
      note: 'Birch Tea Room',
      date: DateTime(2026, 9, 12, 16),
    );
    await phone.settle();
    expect(phone.files[setAsideName], utf8.encode(otherFile));
    await next.clearAll();
    await phone.settle();
    expect(phone.files.keys.toSet(), {kLedgerFile, kLedgerBak});
    expect(text(phone, kLedgerFile), emptyFile);
  });

  test('a ledger.json equal to the string makes no extra file', () async {
    final phone = unmovedOver(rawFile);
    final p = await boot(phone);
    expect(rowsOf(p), rowsRaw);
    expect(phone.files.keys.toSet(), {
      kLedgerFile,
      kLedgerBak,
      kLedgerPremigration,
    });
    expect(text(phone, kLedgerFile), rawFile);
    expect(text(phone, kLedgerBak), rawFile);
  });

  test('an invalid ledger.json goes to the backup, as before', () async {
    for (final bad in [
      'half a ledger',
      otherFile.replaceFirst('64.0', '65.0'),
    ]) {
      final phone = unmovedOver(bad);
      final p = await boot(phone);
      expect(rowsOf(p), rowsRaw, reason: bad);
      expect(p.loadWarnings, isEmpty, reason: bad);
      expect(phone.files.keys.toSet(), {
        kLedgerFile,
        kLedgerBak,
        kLedgerPremigration,
      }, reason: bad);
      expect(text(phone, kLedgerFile), rawFile, reason: bad);
      expect(text(phone, kLedgerBak), bad, reason: bad);
    }
  });

  test('a set-aside rename that fails leaves the file and the string as '
      'they were, and the launch on preferences', () async {
    final phone = unmovedOver(otherFile);
    final f = await phone.launch();
    f.gate = (op, name) async {
      if (op == 'rename' && name == kLedgerFile) {
        throw StateError('A made-up rename failure');
      }
    };
    final p = await loaded();
    expect(rowsOf(p), rowsRaw);
    expect(p.loadWarnings, isEmpty);
    await phone.settle();
    expect(phone.pref(kLedgerMarkerKey), isNull);
    expect(phone.pref(kLedgerPrefsKey), raw);
    expect(phone.files.keys, [kLedgerFile]);
    expect(text(phone, kLedgerFile), otherFile);

    await p.addTransaction(
      type: TxType.expense,
      categoryId: 'food',
      amount: 18,
      note: 'Birch Tea Room',
      date: DateTime(2026, 9, 12, 16),
    );
    expect(p.persistFailed, isFalse);
    await phone.settle();
    expect(
      jsonDecode(phone.pref(kLedgerPrefsKey)! as String) as List,
      hasLength(3),
    );
    expect(text(phone, kLedgerFile), otherFile);

    // The next launch moves, and keeps the file aside.
    final next = await boot(phone);
    expect(next.transactionCount, 3);
    expect(phone.files[setAsideName], utf8.encode(otherFile));
    expect(holding(phone, otherFile), [setAsideName]);
  });

  test('a set-aside file is never read: not with the marker set, and not '
      'counted as a ledger before it', () async {
    final moved = Phone({...doneFlags, kLedgerMarkerKey: kLedgerMarkerValue})
      ..files[setAsideName] = utf8.encode(otherFile);
    final p = await boot(moved);
    expect(p.transactions, isEmpty);
    expect(p.loadWarnings, ['transactions']);
    expect(moved.files[setAsideName], utf8.encode(otherFile));

    final fresh = Phone({...doneFlags})
      ..files[setAsideName] = utf8.encode(otherFile);
    final q = await boot(fresh);
    expect(q.transactions, isEmpty);
    expect(q.loadWarnings, isEmpty);
  });

  test('Delete all data removes a set-aside file', () async {
    final phone = Phone({...doneFlags, kLedgerMarkerKey: kLedgerMarkerValue})
      ..files[kLedgerFile] = utf8.encode(rawFile)
      ..files['ledger.before_move.1700000000000.json'] = utf8.encode(otherFile);
    final p = await boot(phone);
    expect(rowsOf(p), rowsRaw);
    await p.clearAll();
    await phone.settle();
    expect(phone.files.keys.toSet(), {kLedgerFile, kLedgerBak});
    expect(text(phone, kLedgerFile), emptyFile);
  });

  test(
    'the move over a differing ledger.json, stopped at every call: the '
    'string is the ledger, and the old file is in exactly one place',
    () async {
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

      var stops = 0;
      var setAsideAtStop = 0;
      for (final mode in KillMode.values) {
        var n = 1;
        for (; n < 500; n++) {
          final phone = unmovedOver(otherFile);
          final kill = KillSwitch(at: n, mode: mode);
          await launchThatMayStop(() async {
            await phone.launch(kill: kill);
            await FinanceProvider().load();
          });
          if (!kill.fired) break;
          stops++;
          await phone.settle();
          final at = 'stopped at call $n, ${mode.name}';
          expect(holding(phone, otherFile), hasLength(1), reason: at);
          if (holding(phone, otherFile).single == setAsideName) {
            setAsideAtStop++;
          }
          if (phone.pref(kLedgerMarkerKey) == null) {
            expect(phone.pref(kLedgerPrefsKey), raw, reason: at);
          } else {
            expect(text(phone, kLedgerFile), rawFile, reason: at);
          }

          // v2.4.3: a clean launch after a finished move removes the copy.
          final movedBefore =
              phone.pref(kLedgerMarkerKey) != null &&
              phone.pref(kLedgerPrefsKey) == null;
          final next = await boot(phone);
          expect(rowsOf(next), rowsRaw, reason: at);
          expect(next.loadWarnings, isEmpty, reason: at);
          expect(phone.pref(kLedgerMarkerKey), kLedgerMarkerValue, reason: at);
          expect(phone.pref(kLedgerPrefsKey), isNull, reason: at);
          expect(text(phone, kLedgerFile), rawFile, reason: at);
          expect(
            text(phone, kLedgerPremigration),
            movedBefore ? isNull : raw,
            reason: at,
          );
          expect(holding(phone, otherFile), [setAsideName], reason: at);
        }
        expect(n, lessThan(500), reason: 'the launch ends');
      }
      expect(stops, greaterThan(20));
      expect(setAsideAtStop, greaterThan(0));
    },
  );
}
