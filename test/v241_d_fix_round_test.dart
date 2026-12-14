import 'dart:async';
import 'dart:convert';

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

// Every name, amount, sender and alert here is made up. The ledger file
// headers were worked out apart from the app, with Python's zlib.crc32
// (which gives cbf43926 for "123456789").

/// One SMS row with no account key yet, whose alert names an account
/// (`A/c *7316`) at an invented bank (sender XX-WRENBK).
const keyedRaw =
    '[{"id":"tx_k","type":"expense","categoryId":"food","amount":250.0,'
    '"smsBody":"Invented alert: Rs.250.00 debited from A/c *7316 at Wren Market.",'
    '"date":"2026-08-01T10:00:00.000","source":"sms","sender":"XX-WRENBK"}]';
const keyedFile = '{"ledger":1,"bytes":213,"crc32":"9770d4a7"}\n$keyedRaw';

const raw =
    '[{"id":"tx_a","type":"expense","categoryId":"food","amount":120.0,'
    '"note":"Lark Cafe","date":"2026-09-03T10:00:00.000","source":"manual"},'
    '{"id":"tx_b","type":"expense","categoryId":"food","amount":75.5,'
    '"note":"Fen Books","date":"2026-09-04T11:30:00.000","source":"manual"}]';
const rawFile = '{"ledger":1,"bytes":272,"crc32":"2371a733"}\n$raw';
const emptyFile = '{"ledger":1,"bytes":2,"crc32":"0d4cbb29"}\n[]';
const otherRaw =
    '[{"id":"tx_f","type":"expense","categoryId":"food","amount":64.0,'
    '"note":"Quill Stationers","date":"2026-09-05T09:15:00.000",'
    '"source":"manual"}]';
const otherFile = '{"ledger":1,"bytes":143,"crc32":"3b3ba6a1"}\n$otherRaw';

/// The file the store keeps while a Delete all data is unfinished, and
/// the prefix of the files the move sets aside, written out here.
const deleteOwedName = 'ledger.delete_owed';
const beforeMovePrefix = 'ledger.before_move.';

const oldNotes = ['Lark Cafe', 'Fen Books', 'Harbour Kiosk'];
const rowsOld = ['120.0|Lark Cafe', '333.0|Harbour Kiosk', '75.5|Fen Books'];
const rowsRaw = ['120.0|Lark Cafe', '75.5|Fen Books'];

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

/// v2.4.1 fix round: the review's F1 (account passes rerun over a ledger
/// that landed without its accounts), F2 (an unfinished Delete all data
/// forgotten at relaunch) and F3 (the move setting aside its own output).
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

  bool holdsOld(String? s) => s != null && oldNotes.any(s.contains);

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

  Future<void> addOldRow(FinanceProvider p) => p.addTransaction(
    type: TxType.expense,
    categoryId: 'food',
    amount: 333,
    note: 'Harbour Kiosk',
    date: DateTime(2026, 9, 11, 9),
  );

  Future<void> addNewRow(FinanceProvider p, [String note = 'Ivy Florist']) =>
      p.addTransaction(
        type: TxType.expense,
        categoryId: 'food',
        amount: 77,
        note: note,
        date: DateTime(2026, 9, 20, 18),
      );

  /// Makes the delete of [name] throw the next [times] times.
  void stuck(TestLedgerFiles f, String name, int times) {
    var left = times;
    f.gate = (op, n) async {
      if (op == 'delete' && n == name && left > 0) {
        left--;
        throw StateError('A made-up delete failure');
      }
    };
  }

  // --- F1 ------------------------------------------------------------------

  group(
    'F1: the account pass over a ledger that landed without its accounts',
    () {
      const flag = 'accounts_migrated_v1';

      Phone upgrade() => Phone({
        for (final f in [...doneFlags.keys, 'fees_category_grouped_v1'])
          if (f != flag) f: true,
        kLedgerMarkerKey: kLedgerMarkerValue,
      })..files[kLedgerFile] = utf8.encode(keyedFile);

      /// Every keyed row's key is held by exactly one account; the alert's
      /// row has a key (so the fixture really derives one).
      void expectKeysHeld(FinanceProvider p, String at) {
        final row = p.transactions.singleWhere((t) => t.id == 'tx_k');
        expect(row.acctKey, isNotNull, reason: '$at: the row has a key');
        for (final t in p.transactions) {
          if (t.acctKey == null) continue;
          final owners = [
            for (final a in p.accounts)
              if (a.keys.contains(t.acctKey)) a.id,
          ];
          expect(owners, hasLength(1), reason: '$at: ${t.id} on ${t.acctKey}');
        }
      }

      test('a clean upgrade launch puts the row on an account', () async {
        final phone = upgrade();
        final p = await boot(phone);
        expectKeysHeld(p, 'clean');
        expect(phone.pref(flag), true);
      });

      test(
        'stopped at every call of the upgrade launch, three modes: the '
        'relaunch has every keyed row on an account holding its key',
        () async {
          var stops = 0;
          for (final mode in KillMode.values) {
            var n = 1;
            for (; n < 500; n++) {
              final phone = upgrade();
              final kill = KillSwitch(at: n, mode: mode);
              await launchThatMayStop(() async {
                await phone.launch(kill: kill);
                await loaded();
              });
              if (!kill.fired) break;
              stops++;
              final at = 'stopped at call $n, ${mode.name}';
              final next = await boot(phone);
              expect(next.loadWarnings, isEmpty, reason: at);
              expectKeysHeld(next, at);
              expect(phone.pref(flag), true, reason: at);
              // And it stays so.
              expectKeysHeld(await boot(phone), '$at, again');
            }
            expect(n, lessThan(500), reason: 'the launch ends');
          }
          expect(stops, greaterThan(10));
        },
      );

      test('the migration save fails at the ledger write, a later ledger-only '
          'save lands, the app closes', () async {
        final phone = upgrade();
        final f = await phone.launch();
        f.failNextSaves = 1;
        final p = await loaded();
        expect(p.persistFailed, isTrue);
        await addNewRow(p);
        expect(p.persistFailed, isFalse);
        await phone.settle();
        expect(phone.pref(flag), true);
        final next = await boot(phone);
        expectKeysHeld(next, 'after the relaunch');
      });

      for (final later in ['nothing', 'a new row', 'Retry']) {
        test(
          'the accounts commit is refused, then $later, then a relaunch',
          () async {
            final phone = upgrade();
            await phone.launch(refuse: {'accounts_v1': 1});
            final p = await loaded();
            expect(p.persistFailed, isTrue);
            if (later == 'a new row') await addNewRow(p);
            if (later == 'Retry') await p.retryPersist();
            await phone.settle();
            final next = await boot(phone);
            expectKeysHeld(next, 'after the relaunch');
            expect(phone.pref(flag), true);
          },
        );
      }
    },
  );

  // --- F2 ------------------------------------------------------------------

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

  /// Old rows only where the live ledger keeps them: `ledger.json` holds
  /// one exactly when [liveOld] (the old rows are the live ledger again),
  /// and then its own backup may too; no other file ever does.
  void expectOldRowsOnlyLive(Phone phone, bool liveOld, String at) {
    for (final name in phone.files.keys) {
      final old = holdsOld(text(phone, name));
      if (name == kLedgerFile) {
        expect(old, liveOld, reason: '$at: $name');
      } else if (!(liveOld && name == kLedgerBak)) {
        expect(old, isFalse, reason: '$at: $name');
      }
    }
  }

  /// A Delete all data whose move-copy delete fails in both of its sweeps,
  /// then the app closes: the empty ledger landed, the copy holds old rows.
  Future<Phone> stuckAfterEmpty() async {
    final phone = (await movedPhone()).copy();
    final f = await phone.launch();
    final p = await loaded();
    // v2.4.3: this clean launch removed the move copy; put it back.
    phone.files[kLedgerPremigration] = utf8.encode(raw);
    stuck(f, kLedgerPremigration, 2);
    await p.clearAll();
    expect(p.persistFailed, isFalse);
    await phone.settle();
    expect(text(phone, kLedgerFile), emptyFile);
    expect(text(phone, kLedgerPremigration), raw);
    return phone;
  }

  /// As [stuckAfterEmpty], but the empty ledger's write fails too: the old
  /// ledger is still whole.
  Future<Phone> stuckBeforeEmpty() async {
    final phone = (await movedPhone()).copy();
    final f = await phone.launch();
    final p = await loaded();
    // v2.4.3: this clean launch removed the move copy; put it back.
    phone.files[kLedgerPremigration] = utf8.encode(raw);
    stuck(f, kLedgerPremigration, 1);
    f.failNextSaves = 1;
    await p.clearAll();
    expect(p.persistFailed, isTrue);
    await phone.settle();
    expect(holdsOld(text(phone, kLedgerFile)), isTrue);
    expect(text(phone, kLedgerPremigration), raw);
    return phone;
  }

  group('F2: an unfinished Delete all data outlives a relaunch', () {
    test('the review sequence: a copy that will not delete, the app closes '
        'after the empty ledger landed; the next launch\'s load removes the '
        'copy and the owed file before any save', () async {
      final phone = await stuckAfterEmpty();
      final next = await boot(phone);
      expect(next.transactions, isEmpty);
      expect(next.loadWarnings, isEmpty);
      expect(phone.files.keys, [kLedgerFile]);
      expectOldRowsOnlyLive(phone, false, 'after the load');
      // The first save is an ordinary one: it keeps a backup.
      await addNewRow(next);
      expect(next.persistFailed, isFalse);
      await phone.settle();
      expect(phone.files.keys.toSet(), {kLedgerFile, kLedgerBak});
      expect(text(phone, kLedgerBak), emptyFile);
    });

    test(
      'the old ledger still whole: the load removes the copies, the old '
      'rows show, and the first save keeps a backup of that live ledger',
      () async {
        final phone = await stuckBeforeEmpty();
        final before = text(phone, kLedgerFile);
        final next = await boot(phone);
        expect(rowsOf(next), rowsOld);
        expect(next.loadWarnings, isEmpty);
        expect(phone.files.keys, [kLedgerFile]);
        expect(text(phone, kLedgerFile), before);
        await addNewRow(next);
        await phone.settle();
        expect(phone.files.keys.toSet(), {kLedgerFile, kLedgerBak});
        expect(text(phone, kLedgerBak), before);
        expect(
          rowsOf(await boot(phone)),
          [...rowsOld, '77.0|Ivy Florist']..sort(),
        );
      },
    );

    test('stopped at every call of Delete all data (three modes), then a '
        'relaunch and one save: the read is the old ledger whole or the '
        'empty one whole, and once the delete has started no old row is '
        'left outside the live ledger', () async {
      final base = await movedPhone();
      for (final stuckTimes in [0, 1, 99]) {
        // Where the delete starts: the call that writes the owed file.
        var startOffset = -1;
        {
          final probe = base.copy();
          final kill = KillSwitch();
          final f = await probe.launch(kill: kill);
          final p = await loaded();
          final from = kill.calls;
          f.gate = (op, n) async {
            if (op == 'write' && n == deleteOwedName && startOffset < 0) {
              startOffset = kill.calls + 1 - from;
            }
          };
          await p.clearAll();
          f.gate = null;
        }
        expect(startOffset, greaterThan(0), reason: 'the owed file is written');
        var started = 0;
        for (final mode in KillMode.values) {
          var n = 1;
          for (; n < 500; n++) {
            final phone = base.copy();
            final kill = KillSwitch();
            await launchThatMayStop(() async {
              final f = await phone.launch(kill: kill);
              final p = await loaded();
              stuck(f, kLedgerPremigration, stuckTimes);
              kill
                ..at = kill.calls + n
                ..mode = mode;
              await p.clearAll();
            });
            final stopped = kill.fired;
            final at = 'stuck $stuckTimes, stopped at $n, ${mode.name}';
            final deleteStarted =
                n > startOffset || (n == startOffset && mode != KillMode.skip);
            final next = await boot(phone);
            final rows = rowsOf(next);
            expect(next.loadWarnings, isEmpty, reason: at);
            expect(
              rows,
              anyOf(equals(rowsOld), equals(const <String>[])),
              reason: at,
            );
            if (deleteStarted) {
              // The relaunch's load finished it, before any save.
              expectOldRowsOnlyLive(phone, rows.isNotEmpty, '$at, loaded');
              expect(
                phone.files.containsKey(deleteOwedName),
                isFalse,
                reason: '$at, loaded',
              );
            }
            await addNewRow(next);
            expect(next.persistFailed, isFalse, reason: at);
            await phone.settle();
            if (deleteStarted) {
              started++;
              expectOldRowsOnlyLive(phone, rows.isNotEmpty, at);
              expect(
                phone.files.containsKey(deleteOwedName),
                isFalse,
                reason: at,
              );
            }
            if (!stopped) break;
          }
          expect(n, lessThan(500), reason: 'the launch ends');
        }
        expect(started, greaterThan(5));
      }
    });

    test(
      'the load that finishes it, stopped at every call (three modes), '
      'then a clean launch: the read is always whole, and after the clean '
      'launch no copy holds a deleted row and the owed file is gone',
      () async {
        for (final (name, base, rowsRead) in [
          ('empty landed', await stuckAfterEmpty(), const <String>[]),
          ('old still whole', await stuckBeforeEmpty(), rowsOld),
        ]) {
          final liveOld = rowsRead.isNotEmpty;
          var stops = 0;
          for (final mode in KillMode.values) {
            var n = 1;
            for (; n < 500; n++) {
              final phone = base.copy();
              final kill = KillSwitch(at: n, mode: mode);
              await launchThatMayStop(() async {
                await phone.launch(kill: kill);
                await loaded();
              });
              if (!kill.fired) break;
              stops++;
              final at = '$name, load stopped at $n, ${mode.name}';
              // The live ledger is never touched by the load's sweep.
              expect(holdsOld(text(phone, kLedgerFile)), liveOld, reason: at);
              final next = await boot(phone);
              expect(next.loadWarnings, isEmpty, reason: at);
              expect(rowsOf(next), rowsRead, reason: at);
              expectOldRowsOnlyLive(phone, liveOld, at);
              expect(
                phone.files.containsKey(deleteOwedName),
                isFalse,
                reason: at,
              );
            }
            expect(n, lessThan(500), reason: 'the launch ends');
          }
          expect(stops, greaterThan(5), reason: name);
        }
      },
    );

    test('a copy that will not delete at load keeps the owed file; the next '
        'launch finishes', () async {
      final phone = await stuckAfterEmpty();
      final f = await phone.launch();
      // v2.4.3: a clean load deletes the copy twice, the owed sweep and
      // then removeMoveCopy.
      stuck(f, kLedgerPremigration, 2);
      final p = await loaded();
      expect(p.transactions, isEmpty);
      expect(p.loadWarnings, isEmpty);
      await phone.settle();
      expect(phone.files.keys.toSet(), {
        kLedgerFile,
        kLedgerPremigration,
        deleteOwedName,
      });

      final next = await boot(phone);
      expect(next.loadWarnings, isEmpty);
      expect(phone.files.keys, [kLedgerFile]);
    });

    test(
      'the owed file write fails: the launch still finishes the delete',
      () async {
        final phone = (await movedPhone()).copy();
        final f = await phone.launch();
        final p = await loaded();
        // v2.4.3: this clean launch removed the move copy; put it back.
        phone.files[kLedgerPremigration] = utf8.encode(raw);
        var left = 1;
        f.gate = (op, n) async {
          if (op == 'write' && n == deleteOwedName) {
            throw StateError('A made-up write failure');
          }
          if (op == 'delete' && n == kLedgerPremigration && left > 0) {
            left--;
            throw StateError('A made-up delete failure');
          }
        };
        await p.clearAll();
        expect(p.persistFailed, isFalse);
        await phone.settle();
        expect(phone.files.keys, [kLedgerFile]);
        expect(text(phone, kLedgerFile), emptyFile);
        await addNewRow(p);
        await phone.settle();
        expect(phone.files.keys.toSet(), {kLedgerFile, kLedgerBak});
        expect(text(phone, kLedgerBak), emptyFile);
      },
    );

    test('the owed file will not delete: the next launch\'s load sweeps once '
        'more and removes it, and its first save keeps a backup', () async {
      final phone = (await movedPhone()).copy();
      final f = await phone.launch();
      final p = await loaded();
      f.gate = (op, n) async {
        if (op == 'delete' && n == deleteOwedName) {
          throw StateError('A made-up delete failure');
        }
      };
      await p.clearAll();
      expect(p.persistFailed, isFalse);
      await phone.settle();
      expect(phone.files.containsKey(deleteOwedName), isTrue);
      expectOldRowsOnlyLive(phone, false, 'after Delete all data');

      final next = await boot(phone);
      expect(next.transactions, isEmpty);
      expect(next.loadWarnings, isEmpty);
      expect(phone.files.keys, [kLedgerFile]);
      await addNewRow(next);
      await phone.settle();
      expect(phone.files.keys.toSet(), {kLedgerFile, kLedgerBak});
      expect(text(phone, kLedgerBak), emptyFile);
    });

    test(
      'a fresh install with only the owed file is still fresh: the load '
      'removes it with no warning, and the first save writes the ledger',
      () async {
        final phone = Phone({...doneFlags})
          ..files[deleteOwedName] = utf8.encode('owed');
        final p = await boot(phone);
        expect(p.transactions, isEmpty);
        expect(p.loadWarnings, isEmpty);
        expect(phone.files, isEmpty);
        await addNewRow(p);
        expect(p.persistFailed, isFalse);
        await phone.settle();
        expect(phone.files.keys, [kLedgerFile]);
        expect(phone.pref(kLedgerMarkerKey), kLedgerMarkerValue);
        final next = await boot(phone);
        expect(rowsOf(next), ['77.0|Ivy Florist']);
        expect(next.loadWarnings, isEmpty);
      },
    );

    test('legacy mode: a copy that will not delete, then a relaunch still on '
        'preferences whose load removes it', () async {
      const older = 'ledger.from_older_version.1700000000000.json';
      final phone = Phone({...doneFlags, kLedgerPrefsKey: raw})
        ..files[older] = utf8.encode(raw);
      final f = await phone.launch();
      // The move's ledger write fails: this launch runs on preferences.
      f.failNextSaves = 1;
      final p = await loaded();
      stuck(f, older, 2);
      await p.clearAll();
      expect(p.persistFailed, isFalse);
      await phone.settle();
      expect(phone.pref(kLedgerMarkerKey), isNull);
      expect(phone.pref(kLedgerPrefsKey), '[]');
      expect(text(phone, older), raw);

      final f2 = await phone.launch();
      f2.failNextSaves = 1;
      final next = await loaded();
      expect(next.transactions, isEmpty);
      expect(next.loadWarnings, isEmpty);
      await phone.settle();
      expect(phone.pref(kLedgerMarkerKey), isNull);
      // The copy and the owed file went at load; the move, failing again
      // at its ledger write, left only its copy of the string.
      expect(phone.files.keys, [kLedgerPremigration]);
      expect(text(phone, kLedgerPremigration), '[]');
      await addNewRow(next);
      expect(next.persistFailed, isFalse);
      await phone.settle();
      final stored = phone.pref(kLedgerPrefsKey)! as String;
      expect(stored, contains('Ivy Florist'));
      expect(holdsOld(stored), isFalse);
    });

    test('the headless engine loading while the owed file exists finishes '
        'the delete at its load, then imports', () async {
      final phone = await stuckAfterEmpty();
      await phone.launch();
      final headless = await loaded();
      expect(headless.loadWarnings, isEmpty);
      await phone.settle();
      expect(phone.files.keys, [kLedgerFile]);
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
      await phone.settle();
      expect(phone.files.keys.toSet(), {kLedgerFile, kLedgerBak});
      expectOldRowsOnlyLive(phone, false, 'after the import');
      final app = await boot(phone);
      expect(rowsOf(app), ['64.0|Quill Bakery']);
    });
  });

  // --- F3 ------------------------------------------------------------------

  group('F3: the move does not set aside its own earlier output', () {
    test('F3a: an earlier move failed at its marker, then Delete all data '
        'with the folder out of reach: after the next move and one save no '
        'file holds the deleted rows', () async {
      final phone = Phone({...doneFlags, kLedgerPrefsKey: raw})
        ..files[kLedgerFile] = utf8.encode(rawFile)
        ..files[kLedgerPremigration] = utf8.encode(raw);
      final f = await phone.launch();
      f.unreachable = true;
      final p = await loaded();
      expect(rowsOf(p), rowsRaw);
      await p.clearAll();
      await phone.settle();
      expect(phone.pref(kLedgerPrefsKey), '[]');

      final next = await boot(phone);
      expect(next.transactions, isEmpty);
      expect(next.loadWarnings, isEmpty);
      expect(
        phone.files.keys.where((n) => n.startsWith(beforeMovePrefix)),
        isEmpty,
      );
      // As in 2.4.0, the earlier output became the backup.
      expect(text(phone, kLedgerBak), rawFile);
      await addNewRow(next);
      await phone.settle();
      expectOldRowsOnlyLive(phone, false, 'after one save');
    });

    test('F3b: three launches with the marker refused keep no set-aside '
        'file, and the last move has every row', () async {
      final phone = Phone({...doneFlags, kLedgerPrefsKey: raw});
      for (var i = 0; i < 3; i++) {
        await phone.launch(refuse: {kLedgerMarkerKey: 1});
        final p = await loaded();
        expect(p.loadWarnings, isEmpty);
        if (i < 2) await addNewRow(p, 'Row $i');
        await phone.settle();
        expect(phone.pref(kLedgerMarkerKey), isNull);
      }
      final last = await boot(phone);
      expect(phone.pref(kLedgerMarkerKey), kLedgerMarkerValue);
      expect(last.transactionCount, 4);
      expect(
        phone.files.keys.where((n) => n.startsWith(beforeMovePrefix)),
        isEmpty,
      );
    });

    test('a ledger.json that differs from both the string and the move copy '
        'is still set aside byte for byte', () async {
      final phone = Phone({...doneFlags, kLedgerPrefsKey: raw})
        ..files[kLedgerFile] = utf8.encode(otherFile)
        ..files[kLedgerPremigration] = utf8.encode('[]');
      final p = await boot(phone);
      expect(rowsOf(p), rowsRaw);
      final aside = [
        for (final n in phone.files.keys)
          if (n.startsWith(beforeMovePrefix)) n,
      ];
      expect(aside, hasLength(1));
      expect(phone.files[aside.single], utf8.encode(otherFile));
      expect(phone.files.containsKey(kLedgerBak), isFalse);
      expect(text(phone, kLedgerFile), rawFile);
    });
  });

  // --- Round 3 -------------------------------------------------------------

  group('round 3', () {
    /// An earlier move failed at its marker: ledger.json and the move copy
    /// hold that time's string (one Quill Stationers row); the string has
    /// moved on (two other rows).
    Phone earlierOutput() => Phone({...doneFlags, kLedgerPrefsKey: raw})
      ..files[kLedgerFile] = utf8.encode(otherFile)
      ..files[kLedgerPremigration] = utf8.encode(otherRaw);

    List<String> setAside(Phone phone) => [
      for (final n in phone.files.keys)
        if (n.startsWith(beforeMovePrefix)) n,
    ];

    test(
      'R1: an earlier move\'s own output goes straight to the backup',
      () async {
        final phone = earlierOutput();
        final p = await boot(phone);
        expect(rowsOf(p), rowsRaw);
        expect(p.loadWarnings, isEmpty);
        expect(phone.files.keys.toSet(), {
          kLedgerFile,
          kLedgerBak,
          kLedgerPremigration,
        });
        expect(text(phone, kLedgerBak), otherFile);
        expect(text(phone, kLedgerFile), rawFile);
        expect(text(phone, kLedgerPremigration), raw);
      },
    );

    test('R1: the move from that state stopped at every call, then the next '
        'launch stopped at every call (three modes), then a clean launch: '
        'no set-aside file, and every row of the string', () async {
      var pairs = 0;
      for (final mode in KillMode.values) {
        var n = 1;
        for (; n < 500; n++) {
          final first = earlierOutput();
          final kill = KillSwitch(at: n, mode: mode);
          await launchThatMayStop(() async {
            await first.launch(kill: kill);
            await loaded();
          });
          if (!kill.fired) break;
          await first.settle();
          for (var m = 1; m < 500; m++) {
            final phone = first.copy();
            final second = KillSwitch(at: m, mode: mode);
            await launchThatMayStop(() async {
              await phone.launch(kill: second);
              await loaded();
            });
            final stopped = second.fired;
            final at = 'move stopped at $n, then at $m, ${mode.name}';
            final last = await boot(phone);
            expect(last.loadWarnings, isEmpty, reason: at);
            expect(rowsOf(last), rowsRaw, reason: at);
            expect(setAside(phone), isEmpty, reason: at);
            expect(
              phone.pref(kLedgerMarkerKey),
              kLedgerMarkerValue,
              reason: at,
            );
            expect(text(phone, kLedgerFile), rawFile, reason: at);
            if (!stopped) break;
            pairs++;
          }
        }
        expect(n, lessThan(500), reason: 'the launch ends');
      }
      expect(pairs, greaterThan(50));
    });

    test('R1: the rename to the backup failing leaves the move for later, '
        'with nothing changed', () async {
      final phone = earlierOutput();
      final f = await phone.launch();
      f.gate = (op, n) async {
        if (op == 'rename' && n == kLedgerFile) {
          throw StateError('A made-up rename failure');
        }
      };
      final p = await loaded();
      expect(rowsOf(p), rowsRaw);
      await phone.settle();
      expect(phone.pref(kLedgerMarkerKey), isNull);
      expect(phone.pref(kLedgerPrefsKey), raw);
      expect(phone.files.keys.toSet(), {kLedgerFile, kLedgerPremigration});
      expect(text(phone, kLedgerFile), otherFile);
      expect(text(phone, kLedgerPremigration), otherRaw);
    });

    /// A delete owed from an earlier launch, and a damaged ledger.json.
    Phone damaged() =>
        Phone({...doneFlags, kLedgerMarkerKey: kLedgerMarkerValue})
          ..files[kLedgerFile] = utf8.encode(
            'damaged, may hold the newest rows',
          )
          ..files[kLedgerBak] = utf8.encode(rawFile)
          ..files[deleteOwedName] = utf8.encode('owed');

    test('R3: damage cancels an owed delete: the backup and the unreadable '
        'copy both stay, the owed file goes, and the ledger reads from the '
        'backup with the warning, as in 2.4.0', () async {
      final phone = damaged();
      final p = await boot(phone);
      expect(p.loadWarnings, ['some transactions']);
      expect(rowsOf(p), rowsRaw);
      expect(phone.files.keys.toSet(), {kLedgerBak, kLedgerUnreadable});
      expect(text(phone, kLedgerBak), rawFile);
      expect(
        text(phone, kLedgerUnreadable),
        'damaged, may hold the newest rows',
      );
      // The first save is an ordinary one and keeps the unreadable copy.
      await addNewRow(p);
      await phone.settle();
      expect(
        text(phone, kLedgerUnreadable),
        'damaged, may hold the newest rows',
      );
      expect(text(phone, kLedgerBak), rawFile);
    });

    test('R2: that load and its first save stopped at every call (three '
        'modes): a valid copy always remains', () async {
      var stops = 0;
      for (final mode in KillMode.values) {
        var n = 1;
        for (; n < 500; n++) {
          final phone = damaged();
          final kill = KillSwitch(at: n, mode: mode);
          await launchThatMayStop(() async {
            await phone.launch(kill: kill);
            final p = await loaded();
            await addNewRow(p);
          });
          if (!kill.fired) break;
          stops++;
          final at = 'stopped at $n, ${mode.name}';
          final next = await boot(phone);
          expect(
            next.loadWarnings,
            isNot(contains('transactions')),
            reason: at,
          );
          expect(rowsOf(next), containsAll(rowsRaw), reason: at);
          expect(
            text(phone, kLedgerUnreadable),
            'damaged, may hold the newest rows',
            reason: at,
          );
          expect(phone.files.containsKey(deleteOwedName), isFalse, reason: at);
        }
        expect(n, lessThan(500), reason: 'the launch ends');
      }
      expect(stops, greaterThan(10));
    });

    test('legacy mode with the owed file, the string the ledger: the copies '
        'go at load, except the quarantine copy a load made, and ledger.json '
        'is left for the move', () async {
      const older = 'ledger.from_older_version.1700000000000.json';
      final phone = Phone({...doneFlags, kLedgerPrefsKey: raw})
        ..files[kLedgerFile] = utf8.encode(rawFile)
        ..files[kLedgerCorrupt] = utf8.encode('older unreadable bytes')
        ..files[older] = utf8.encode(otherRaw)
        ..files[deleteOwedName] = utf8.encode('owed');
      final f = await phone.launch();
      // The move's ledger write fails: the launch stays on preferences.
      f.failNextSaves = 1;
      final p = await loaded();
      expect(rowsOf(p), rowsRaw);
      expect(p.loadWarnings, isEmpty);
      await phone.settle();
      expect(phone.pref(kLedgerMarkerKey), isNull);
      expect(phone.pref(kLedgerPrefsKey), raw);
      expect(phone.files.keys.toSet(), {
        kLedgerFile,
        kLedgerPremigration,
        kLedgerCorrupt,
      });
      expect(text(phone, kLedgerFile), rawFile);
      expect(text(phone, kLedgerCorrupt), 'older unreadable bytes');
    });

    test('legacy mode: the load keeps the move copy, so the move still '
        'knows its own earlier output and sets nothing aside', () async {
      final phone = earlierOutput()
        ..files[kLedgerCorrupt] = utf8.encode('older unreadable bytes')
        ..files[deleteOwedName] = utf8.encode('owed');
      final p = await boot(phone);
      expect(rowsOf(p), rowsRaw);
      expect(p.loadWarnings, isEmpty);
      expect(setAside(phone), isEmpty);
      expect(phone.files.keys.toSet(), {
        kLedgerFile,
        kLedgerBak,
        kLedgerPremigration,
        kLedgerCorrupt,
      });
      expect(text(phone, kLedgerBak), otherFile);
      expect(text(phone, kLedgerCorrupt), 'older unreadable bytes');
    });

    // --- Round 4: the copies a load makes are never swept at load --------

    /// One row and one entry that does not decode. Its header (157 bytes,
    /// CRC-32 34461d8d) was worked out with Python's zlib.crc32.
    const partlyRaw =
        '[{"id":"tx_a","type":"expense","categoryId":"food","amount":120.0,'
        '"note":"Lark Cafe","date":"2026-09-03T10:00:00.000","source":"manual"},'
        '{"bad":"Wren Kiln"}]';
    const partlyFile =
        '{"ledger":1,"bytes":157,"crc32":"34461d8d"}\n$partlyRaw';
    const damagedText = 'damaged, may hold the newest rows';

    void deleteFails(TestLedgerFiles f, String name) {
      f.gate = (op, n) async {
        if (op == 'delete' && n == name) {
          throw StateError('A made-up delete failure');
        }
      };
    }

    test('N1: an owed file that will not delete and a damaged ledger.json: '
        'the next launch\'s load keeps the unreadable copy the load before '
        'it set aside', () async {
      final phone = Phone({...doneFlags, kLedgerMarkerKey: kLedgerMarkerValue})
        ..files[kLedgerFile] = utf8.encode(damagedText)
        ..files[kLedgerBak] = utf8.encode(rawFile)
        ..files[deleteOwedName] = utf8.encode('owed');
      final f1 = await phone.launch();
      deleteFails(f1, deleteOwedName);
      final p = await loaded();
      expect(p.loadWarnings, ['some transactions']);
      await addNewRow(p);
      await phone.settle();
      expect(text(phone, kLedgerUnreadable), damagedText);
      expect(phone.files.containsKey(deleteOwedName), isTrue);

      final f2 = await phone.launch();
      deleteFails(f2, deleteOwedName);
      final next = await loaded();
      expect(next.loadWarnings, isEmpty);
      await phone.settle();
      expect(text(phone, kLedgerUnreadable), damagedText);
    });

    test('N2: a copy whose delete always fails keeps the owed file; the '
        'quarantine copy of a row that did not decode survives the next '
        'launch\'s load', () async {
      const older = 'ledger.from_older_version.1700000000000.json';
      final phone =
          Phone({
              ...doneFlags,
              'fees_category_grouped_v1': true,
              kLedgerMarkerKey: kLedgerMarkerValue,
            })
            ..files[kLedgerFile] = utf8.encode(partlyFile)
            ..files[older] = utf8.encode(otherRaw)
            ..files[deleteOwedName] = utf8.encode('owed');
      final f1 = await phone.launch();
      deleteFails(f1, older);
      final p = await loaded();
      expect(p.loadWarnings, ['some transactions']);
      await addNewRow(p);
      await phone.settle();
      expect(text(phone, kLedgerCorrupt), partlyRaw);
      expect(text(phone, kLedgerFile), isNot(contains('Wren Kiln')));

      final f2 = await phone.launch();
      deleteFails(f2, older);
      await loaded();
      await phone.settle();
      expect(text(phone, kLedgerCorrupt), partlyRaw);
      expect(phone.files.containsKey(deleteOwedName), isTrue);
    });

    test('a load-time finish with nothing stuck removes the other copies and '
        'the owed file, and keeps the quarantine and unreadable copies, '
        'including an earlier launch\'s unreadable copy beside a valid '
        'ledger.json; the next Delete all data removes them', () async {
      const older = 'ledger.from_older_version.1700000000000.json';
      const unreadable2 = '$kLedgerUnreadable.1700000000000';
      final phone = Phone({...doneFlags, kLedgerMarkerKey: kLedgerMarkerValue})
        ..files[kLedgerFile] = utf8.encode(rawFile)
        ..files[kLedgerBak] = utf8.encode(otherFile)
        ..files[kLedgerPremigration] = utf8.encode(otherRaw)
        ..files[older] = utf8.encode(otherRaw)
        ..files['ledger.before_move.1700000000000.json'] = utf8.encode(
          otherFile,
        )
        ..files[kLedgerCorrupt] = utf8.encode(partlyRaw)
        ..files[kLedgerUnreadable] = utf8.encode(damagedText)
        ..files[unreadable2] = utf8.encode('damaged earlier')
        ..files[deleteOwedName] = utf8.encode('owed');
      final p = await boot(phone);
      expect(rowsOf(p), rowsRaw);
      expect(p.loadWarnings, isEmpty);
      expect(phone.files.keys.toSet(), {
        kLedgerFile,
        kLedgerCorrupt,
        kLedgerUnreadable,
        unreadable2,
      });
      expect(text(phone, kLedgerFile), rawFile);
      expect(text(phone, kLedgerCorrupt), partlyRaw);
      expect(text(phone, kLedgerUnreadable), damagedText);
      expect(text(phone, unreadable2), 'damaged earlier');

      await p.clearAll();
      await phone.settle();
      expect(phone.files.keys.toSet(), {kLedgerFile, kLedgerBak});
      expect(text(phone, kLedgerFile), emptyFile);
    });
  });
}
