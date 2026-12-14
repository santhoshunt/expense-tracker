import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/services/ledger_store.dart';

import 'ledger_test_files.dart';
import 'v240_ledger_store_test.dart' show doneFlags;

// The ledger and what the files must hold, written out by hand. The
// CRC-32 of [raw] (2371a733, 272 bytes) was worked out apart from the app,
// with a bitwise loop in PowerShell; the same loop gives the standard
// check value cbf43926 for "123456789".
const raw =
    '[{"id":"tx_a","type":"expense","categoryId":"food","amount":120.0,'
    '"note":"Lark Cafe","date":"2026-09-03T10:00:00.000","source":"manual"},'
    '{"id":"tx_b","type":"expense","categoryId":"food","amount":75.5,'
    '"note":"Fen Books","date":"2026-09-04T11:30:00.000","source":"manual"}]';
const rawFile = '{"ledger":1,"bytes":272,"crc32":"2371a733"}\n$raw';
const emptyFile = '{"ledger":1,"bytes":2,"crc32":"0d4cbb29"}\n[]';
const corruptRaw = '[{"id": "tx_x", "smsBody": "Invented alert';
const olderRaw = '[{"id":"tx_o","type":"expense","categoryId":"food",'
    '"amount":9.0,"note":"Older App Row","date":"2026-08-01T08:00:00.000",'
    '"source":"manual"}]';

/// Rows as amount and note, sorted.
const rowsRaw = ['120.0|Lark Cafe', '75.5|Fen Books'];
const rowsRawPlusOne = ['120.0|Lark Cafe', '333.0|Harbour Kiosk', '75.5|Fen Books'];
const rowsOne = ['333.0|Harbour Kiosk'];

/// The app stopped at every file and preferences call of the move, of a
/// save, of Delete all data and of the leftover path, then started again
/// over what was stored. Every name, amount and id here is made up.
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
    return b == null ? null : utf8.decode(b);
  }

  /// Runs [body] as one launch that may be stopped part way: what the stop
  /// throws, here or in work it left running, ends only this launch.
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

  /// A clean launch over [phone]; returns its loaded provider.
  Future<FinanceProvider> boot(Phone phone) async {
    await phone.launch();
    final p = FinanceProvider();
    await p.load();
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

  Map<String, Object> unmoved() => {
    ...doneFlags,
    kLedgerPrefsKey: raw,
    kLedgerPrefsCorruptKey: corruptRaw,
  };

  /// Runs [stopAt] for call 1, 2, ... in each kill mode until a run ends
  /// with no stop; returns how many runs were stopped.
  Future<int> sweep(Future<bool> Function(int n, KillMode mode) stopAt) async {
    var stops = 0;
    for (final mode in KillMode.values) {
      var n = 1;
      for (; n < 500; n++) {
        if (!await stopAt(n, mode)) break;
        stops++;
      }
      expect(n, lessThan(500), reason: 'the launch ends');
    }
    return stops;
  }

  test('a clean move stores the bytes written out above', () async {
    final phone = Phone(unmoved());
    final p = await boot(phone);
    expect(rowsOf(p), rowsRaw);
    expect(text(phone, kLedgerFile), rawFile);
    expect(text(phone, kLedgerPremigration), raw);
    expect(text(phone, kLedgerCorrupt), corruptRaw);
  });

  test('the move: at every stop the state table holds byte for byte, and '
      'the next launch reads the whole ledger and finishes the move', () async {
    final stops = await sweep((n, mode) async {
      final phone = Phone(unmoved());
      final kill = KillSwitch(at: n, mode: mode);
      await launchThatMayStop(() async {
        await phone.launch(kill: kill);
        await FinanceProvider().load();
      });
      if (!kill.fired) return false;
      await phone.settle();
      final at = 'stopped at call $n, ${mode.name}';
      final marker = phone.pref(kLedgerMarkerKey);
      final key = phone.pref(kLedgerPrefsKey);
      if (marker == null) {
        // Preferences are authoritative: the string is there, whole.
        expect(key, raw, reason: at);
      } else {
        // The files are: both copies hold the bytes, exactly.
        expect(marker, kLedgerMarkerValue, reason: at);
        expect(key == null || key == raw, isTrue, reason: at);
        expect(text(phone, kLedgerFile), rawFile, reason: at);
        expect(text(phone, kLedgerPremigration), raw, reason: at);
      }

      final next = await boot(phone);
      expect(next.loadWarnings, isEmpty, reason: at);
      expect(rowsOf(next), rowsRaw, reason: at);
      expect(phone.pref(kLedgerMarkerKey), kLedgerMarkerValue, reason: at);
      expect(phone.pref(kLedgerPrefsKey), isNull, reason: at);
      expect(text(phone, kLedgerFile), rawFile, reason: at);
      // v2.4.3: a clean launch after a finished move removes the copy; one
      // that moves, or settles a leftover string, keeps it.
      expect(
        text(phone, kLedgerPremigration),
        marker != null && key == null ? isNull : raw,
        reason: at,
      );
      expect(phone.pref(kLedgerPrefsCorruptKey), isNull, reason: at);
      expect(text(phone, kLedgerCorrupt), corruptRaw, reason: at);
      return true;
    });
    expect(stops, greaterThan(30));
  });

  /// Saves stopped at every call over [base]: the next launch reads the
  /// ledger before ([before]) or after ([after]) the save, whole.
  Future<void> everySaveStop(
    Phone base,
    List<String> before,
    List<String> after, {
    required bool fresh,
  }) async {
    var readBefore = 0;
    var readAfter = 0;
    var promoted = 0;
    final stops = await sweep((n, mode) async {
      final phone = base.copy();
      final kill = KillSwitch();
      List<String>? loaded;
      await launchThatMayStop(() async {
        await phone.launch(kill: kill);
        final p = FinanceProvider();
        await p.load();
        loaded = rowsOf(p);
        kill
          ..at = kill.calls + n
          ..mode = mode;
        await addRow(p);
      });
      final at = 'stopped at call $n of the save, ${mode.name}';
      // Read now: the next launch marks this one's calls as stopped.
      final stopped = kill.fired;
      expect(loaded, before, reason: at);
      // A whole temporary file and no ledger.json: stopped between the
      // save's write and its rename.
      final tempOnly = phone.files[kLedgerFile] == null &&
          phone.ledgerTemps.any(
            (t) => LedgerStore.payloadOf(phone.files[t]) != null,
          );
      final next = await boot(phone);
      final rows = rowsOf(next);
      if (!stopped) {
        expect(rows, after, reason: 'not stopped: the save landed');
        expect(next.loadWarnings, isEmpty);
        return false;
      }
      expect(rows, anyOf(equals(before), equals(after)), reason: at);
      // A fresh install's first save stopped before its rename becomes
      // ledger.json at the next launch: nothing was lost, nothing warns.
      expect(next.loadWarnings, isEmpty, reason: at);
      if (tempOnly) {
        promoted++;
        expect(rows, after, reason: at);
        expect(phone.ledgerText, isNotNull, reason: at);
      }
      if (listEquals(rows, before)) readBefore++;
      if (listEquals(rows, after)) readAfter++;
      if (!fresh && listEquals(rows, before)) {
        // Read from ledger.json as it was, byte for byte.
        expect(text(phone, kLedgerFile), rawFile, reason: at);
      }
      expect(phone.pref(kLedgerPrefsKey), isNull, reason: at);
      // And it is what the launch after that reads too, cleanly.
      final third = await boot(phone);
      expect(rowsOf(third), rows, reason: at);
      expect(third.loadWarnings, isEmpty, reason: at);
      return true;
    });
    expect(stops, greaterThan(10));
    // The fresh install's first save stopped after its write and before
    // its rename landed: the write landing then the app dying, the exists
    // check in all three modes, the rename not applied or cut.
    if (fresh) expect(promoted, greaterThanOrEqualTo(5));
    // Early stops read the ledger before the save, late ones the ledger
    // after it: both happen, so the checks above can fail.
    expect(readBefore, greaterThan(0));
    expect(readAfter, greaterThan(0));
  }

  test('a save after the move, stopped at every call', () async {
    final base = Phone(unmoved());
    await boot(base);
    expect(text(base, kLedgerFile), rawFile);
    await everySaveStop(base, rowsRaw, rowsRawPlusOne, fresh: false);
  });

  test('the first save of a fresh install, stopped at every call', () async {
    final base = Phone({...doneFlags});
    await boot(base);
    expect(base.files, isEmpty);
    expect(base.pref(kLedgerMarkerKey), isNull);
    await everySaveStop(base, const [], rowsOne, fresh: true);
  });

  /// A kill at call [n] of a save over [base], then a kill at call [m] of
  /// the next load, for every [n] and [m] in each mode; a clean launch then
  /// reads [before] or [after] whole, with no warning.
  Future<void> doubleSaveStop(
    Phone base,
    List<String> before,
    List<String> after,
  ) async {
    var pairs = 0;
    await sweep((n, mode) async {
      final first = base.copy();
      final kill = KillSwitch();
      await launchThatMayStop(() async {
        await first.launch(kill: kill);
        final p = FinanceProvider();
        await p.load();
        kill
          ..at = kill.calls + n
          ..mode = mode;
        await addRow(p);
      });
      if (!kill.fired) return false;
      await first.settle();
      for (var m = 1; m < 500; m++) {
        final phone = first.copy();
        final second = KillSwitch(at: m, mode: mode);
        await launchThatMayStop(() async {
          await phone.launch(kill: second);
          await FinanceProvider().load();
        });
        if (!second.fired) break;
        pairs++;
        final at = 'save stopped at $n, load stopped at $m, ${mode.name}';
        final next = await boot(phone);
        expect(rowsOf(next), anyOf(equals(before), equals(after)), reason: at);
        expect(next.loadWarnings, isEmpty, reason: at);
        final again = await boot(phone);
        expect(rowsOf(again), rowsOf(next), reason: at);
        expect(again.loadWarnings, isEmpty, reason: at);
      }
      return true;
    });
    expect(pairs, greaterThan(20));
  }

  test('a stopped save, then a stopped load, after the move', () async {
    final base = Phone(unmoved());
    await boot(base);
    await doubleSaveStop(base, rowsRaw, rowsRawPlusOne);
  });

  test('a stopped first save of a fresh install, then a stopped load',
      () async {
    final base = Phone({...doneFlags});
    await boot(base);
    await doubleSaveStop(base, const [], rowsOne);
  });

  test('a stopped move, then a stopped load: a clean launch has every row '
      'and the move finished, byte for byte', () async {
    var pairs = 0;
    await sweep((n, mode) async {
      final first = Phone(unmoved());
      final kill = KillSwitch(at: n, mode: mode);
      await launchThatMayStop(() async {
        await first.launch(kill: kill);
        await FinanceProvider().load();
      });
      if (!kill.fired) return false;
      await first.settle();
      for (var m = 1; m < 500; m++) {
        final phone = first.copy();
        final second = KillSwitch(at: m, mode: mode);
        await launchThatMayStop(() async {
          await phone.launch(kill: second);
          await FinanceProvider().load();
        });
        if (!second.fired) break;
        pairs++;
        final at = 'move stopped at $n, load stopped at $m, ${mode.name}';
        await phone.settle();
        final movedBefore =
            phone.pref(kLedgerMarkerKey) != null &&
            phone.pref(kLedgerPrefsKey) == null;
        final next = await boot(phone);
        expect(next.loadWarnings, isEmpty, reason: at);
        expect(rowsOf(next), rowsRaw, reason: at);
        expect(phone.pref(kLedgerMarkerKey), kLedgerMarkerValue, reason: at);
        expect(phone.pref(kLedgerPrefsKey), isNull, reason: at);
        expect(text(phone, kLedgerFile), rawFile, reason: at);
        // v2.4.3: the copy goes at the first clean launch after the move.
        expect(
          text(phone, kLedgerPremigration),
          movedBefore ? isNull : raw,
          reason: at,
        );
        await boot(phone);
        expect(
          phone.files.containsKey(kLedgerPremigration),
          isFalse,
          reason: at,
        );
      }
      return true;
    });
    expect(pairs, greaterThan(100));
  });

  test('a string an older app version left, stopped at every call: the '
      'files still win and the string is kept, byte for byte, before it '
      'goes', () async {
    final base = Phone(unmoved());
    await boot(base);
    base.prefsData['flutter.$kLedgerPrefsKey'] = olderRaw;
    await sweep((n, mode) async {
      final phone = base.copy();
      final kill = KillSwitch(at: n, mode: mode);
      await launchThatMayStop(() async {
        await phone.launch(kill: kill);
        await FinanceProvider().load();
      });
      if (!kill.fired) return false;
      final at = 'stopped at call $n, ${mode.name}';
      final next = await boot(phone);
      expect(rowsOf(next), rowsRaw, reason: at);
      expect(next.loadWarnings, isEmpty, reason: at);
      expect(phone.pref(kLedgerPrefsKey), isNull, reason: at);
      final kept = [
        for (final e in phone.files.entries)
          if (e.key.startsWith(kLedgerFromOlderPrefix) &&
              e.key.endsWith('.json'))
            utf8.decode(e.value),
      ];
      expect(kept, contains(olderRaw), reason: at);
      expect(text(phone, kLedgerFile), rawFile, reason: at);
      return true;
    });
  });

  test('the marker set and the key not yet removed: the next launch removes '
      'the leftover and reads the files', () async {
    Phone? found;
    for (var n = 1; n < 500 && found == null; n++) {
      final probe = Phone(unmoved());
      final kill = KillSwitch(at: n);
      await launchThatMayStop(() async {
        await probe.launch(kill: kill);
        await FinanceProvider().load();
      });
      await probe.settle();
      if (probe.pref(kLedgerMarkerKey) != null &&
          probe.pref(kLedgerPrefsKey) == raw) {
        found = probe;
      }
    }
    expect(found, isNotNull, reason: 'such a stop exists');
    final next = await boot(found!);
    expect(rowsOf(next), rowsRaw);
    expect(found.pref(kLedgerPrefsKey), isNull);
    expect(
      found.files.keys.where((k) => k.startsWith(kLedgerFromOlderPrefix)),
      isEmpty,
    );
  });

  test('Delete all data, stopped at every call: the next launch has the '
      'whole old ledger or the empty one, never a copy of the old rows '
      'beside an empty ledger', () async {
    final base = Phone(unmoved());
    final p = await boot(base);
    await addRow(p);
    await base.settle();
    expect(base.files.containsKey(kLedgerBak), isTrue);
    var emptied = 0;
    await sweep((n, mode) async {
      final phone = base.copy();
      final kill = KillSwitch();
      await launchThatMayStop(() async {
        await phone.launch(kill: kill);
        final q = FinanceProvider();
        await q.load();
        kill
          ..at = kill.calls + n
          ..mode = mode;
        await q.clearAll();
      });
      final at = 'stopped at call $n, ${mode.name}';
      // Read now: the next launch marks this one's calls as stopped.
      final stopped = kill.fired;
      final next = await boot(phone);
      final rows = rowsOf(next);
      expect(rows, anyOf(equals(rowsRawPlusOne), equals(const <String>[])),
          reason: at);
      if (rows.isEmpty) {
        emptied++;
        // Only the empty ledger, and copies of it from the provider's second
        // save (its backup, or its temporary file when stopped there): no
        // file holds an old row.
        expect(text(phone, kLedgerFile), emptyFile, reason: at);
        for (final name in phone.files.keys) {
          expect(
            name == kLedgerFile ||
                name == kLedgerBak ||
                LedgerStore.ledgerTempTime(name) != null,
            isTrue,
            reason: '$at: $name',
          );
          final bytes = text(phone, name)!;
          expect(bytes, isNot(contains('Lark Cafe')), reason: '$at: $name');
          expect(bytes, isNot(contains('Harbour Kiosk')), reason: '$at: $name');
        }
      }
      if (!stopped) expect(rows, isEmpty, reason: 'not stopped: deleted');
      return stopped;
    });
    expect(emptied, greaterThan(0));
  });
}
