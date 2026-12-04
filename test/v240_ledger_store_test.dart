import 'dart:convert';
import 'dart:io' show FileSystemException;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
// The refusing store extends the plugin's in-memory store, which only the
// platform interface exports. shared_preferences brings it in.
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/services/ledger_store.dart';

import 'ledger_test_files.dart';

/// The in-memory store, refusing (answering false) every write of
/// [refuseSet] and every removal of [refuseRemove].
class _RefusingStore extends InMemorySharedPreferencesStore {
  _RefusingStore(super.data, {this.refuseSet, this.refuseRemove})
    : super.withData();

  final String? refuseSet;
  final String? refuseRemove;

  @override
  Future<bool> setValue(String valueType, String key, Object value) async =>
      key == 'flutter.$refuseSet'
      ? false
      : super.setValue(valueType, key, value);

  @override
  Future<bool> remove(String key) async =>
      key == 'flutter.$refuseRemove' ? false : super.remove(key);
}

/// Load steps that would rewrite a seeded ledger, marked done.
const Map<String, Object> doneFlags = {
  'builtin_rules_seeded_v1': true,
  'import_rules_seeded_v1': true,
  'import_rules_pruned_v1': true,
  'import_rules_seeded_v2': true,
  'import_rules_seeded_v3': true,
  'category_groups_seeded_v1': true,
  'accounts_migrated_v1': true,
  'accounts_migrated_v2': true,
  'accounts_migrated_v3': true,
  'accounts_migrated_v4': true,
  'accounts_migrated_v5': true,
  'sms_body_migrated_v1': true,
  'reminders_early_rescan_v1': true,
  'imports_count_first_v1': true,
  'debit_cards_detected_v1': true,
  'refunds_linked_v1': true,
};

Map<String, Object?> rowJson(String id, {double amount = 120}) => {
  'id': id,
  'type': 'expense',
  'categoryId': 'food',
  'amount': amount,
  'note': 'Invented $id',
  'date': '2026-09-03T10:00:00.000',
  'source': 'manual',
};

String ledgerOf(List<String> ids) => jsonEncode([for (final id in ids) rowJson(id)]);

Uint8List framed(String json) => LedgerStore.frame(utf8.encode(json));

/// The empty ledger's file, written out by hand (CRC-32 of "[]" is
/// 0d4cbb29).
const emptyLedgerFile = '{"ledger":1,"bytes":2,"crc32":"0d4cbb29"}\n[]';

/// A save's temporary file name, started at [at].
String tempName(DateTime at) =>
    'ledger.json.${at.millisecondsSinceEpoch}-abcdef01.tmp';

Set<String> idsOf(FinanceProvider p) => {for (final t in p.transactions) t.id};

/// v2.4.0: the ledger moves out of preferences into its own file. Every
/// name, amount and id here is made up.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    setCustomCategories(const []);
    setBuiltinOverrides(const {});
    FinanceProvider.useIsolateCodec = false;
  });

  tearDown(useTestLedgerFiles);

  /// Seeds preferences and files, then loads a provider over them.
  Future<(FinanceProvider, TestLedgerFiles)> start(
    Map<String, Object> prefs, [
    Map<String, List<int>> files = const {},
  ]) async {
    SharedPreferences.setMockInitialValues({...doneFlags, ...prefs});
    final f = await currentLedgerFiles();
    for (final e in files.entries) {
      f.files[e.key] = Uint8List.fromList(e.value);
    }
    final p = FinanceProvider();
    await p.load();
    return (p, f);
  }

  Future<SharedPreferences> prefs() => SharedPreferences.getInstance();

  String? text(TestLedgerFiles f, String name) {
    final b = f.files[name];
    return b == null ? null : utf8.decode(b);
  }

  String? payload(TestLedgerFiles f, String name) {
    final b = LedgerStore.payloadOf(f.files[name]);
    return b == null ? null : utf8.decode(b);
  }

  List<String> temps(TestLedgerFiles f) => [
    for (final n in f.files.keys)
      if (LedgerStore.tempTime(n) != null) n,
  ];

  Future<void> addRow(FinanceProvider p, {String note = 'Pine Grocer'}) =>
      p.addTransaction(
        type: TxType.expense,
        categoryId: 'food',
        amount: 210,
        note: note,
        date: DateTime(2026, 9, 10, 12),
      );

  group('file format', () {
    test('CRC-32 matches the standard check value', () {
      expect(LedgerStore.crc32(utf8.encode('123456789')), 0xCBF43926);
      expect(LedgerStore.crc32(Uint8List(0)), 0);
    });

    test('the empty ledger file is exactly the expected bytes', () {
      // CRC-32 of "[]" worked out apart from the app: 0d4cbb29.
      expect(
        utf8.decode(framed('[]')),
        '{"ledger":1,"bytes":2,"crc32":"0d4cbb29"}\n[]',
      );
    });

    test('a framed file gives its payload back, and any change fails it', () {
      final json = ledgerOf(['tx_a', 'tx_b']);
      final file = framed(json);
      expect(utf8.decode(LedgerStore.payloadOf(file)!), json);
      final header = utf8.decode(file.sublist(0, file.indexOf(10)));
      expect(
        header,
        matches(RegExp(r'^\{"ledger":1,"bytes":\d+,"crc32":"[0-9a-f]{8}"\}$')),
      );
      // A flipped payload byte, a cut, a newer version, no header.
      final flipped = Uint8List.fromList(file)..[file.length - 3] ^= 1;
      expect(LedgerStore.payloadOf(flipped), isNull);
      expect(LedgerStore.payloadOf(file.sublist(0, file.length - 1)), isNull);
      final newer = utf8.encode(
        utf8.decode(file).replaceFirst('"ledger":1', '"ledger":2'),
      );
      expect(LedgerStore.payloadOf(newer), isNull);
      expect(LedgerStore.payloadOf(utf8.encode(json)), isNull);
      expect(LedgerStore.payloadOf(Uint8List(0)), isNull);
    });
  });

  group('the state table at load', () {
    test('no marker, no key, no file: a fresh install writes nothing until '
        'its first save, which sets the marker', () async {
      final (p, f) = await start({});
      expect(p.transactions, isEmpty);
      expect(p.loadWarnings, isEmpty);
      expect(f.files, isEmpty);
      expect((await prefs()).containsKey(kLedgerMarkerKey), isFalse);

      await addRow(p);
      expect(p.persistFailed, isFalse);
      expect((await prefs()).getString(kLedgerMarkerKey), kLedgerMarkerValue);
      final rows = jsonDecode(payload(f, kLedgerFile)!) as List;
      expect(rows.single['note'], 'Pine Grocer');
      expect((await prefs()).containsKey(kLedgerPrefsKey), isFalse);
    });

    test('no marker, no key, a valid file: the file is adopted and the '
        'marker set', () async {
      final (p, f) = await start({}, {kLedgerFile: framed(ledgerOf(['tx_a']))});
      expect(idsOf(p), {'tx_a'});
      expect(p.loadWarnings, isEmpty);
      expect((await prefs()).getString(kLedgerMarkerKey), kLedgerMarkerValue);
      expect(payload(f, kLedgerFile), ledgerOf(['tx_a']));
    });

    test('no marker, no key, only a backup or a temporary file or the copy '
        'made at the move is valid: adopted with the warning', () async {
      for (final (name, bytes) in [
        (kLedgerBak, framed(ledgerOf(['tx_a']))),
        (tempName(DateTime.now()), framed(ledgerOf(['tx_a']))),
        (kLedgerPremigration, utf8.encode(ledgerOf(['tx_a']))),
      ]) {
        final (p, f) = await start({}, {
          kLedgerFile: utf8.encode('not a ledger'),
          name: bytes,
        });
        expect(idsOf(p), {'tx_a'}, reason: name);
        expect(p.loadWarnings, ['some transactions'], reason: name);
        expect(
          (await prefs()).getString(kLedgerMarkerKey),
          kLedgerMarkerValue,
          reason: name,
        );
        expect(text(f, kLedgerUnreadable), 'not a ledger', reason: name);
        expect(f.files[name], bytes, reason: name);
      }
    });

    test('ledger files that do not read, with or without the marker: the '
        'ledger warns, the damaged file is kept aside, a save works and the '
        'next launch reads it, and Delete all data removes the damaged '
        'bytes', () async {
      for (final marker in [false, true]) {
        for (final seeded in <Map<String, List<int>>>[
          {kLedgerFile: utf8.encode('not a ledger')},
          {kLedgerBak: utf8.encode('{"ledger":1,"bytes":3')},
          {kLedgerPremigration: utf8.encode('{"not": "a list"}')},
          {'$kLedgerUnreadable.1700000000000': utf8.encode('kept')},
        ]) {
          final at = '${seeded.keys.single}, marker $marker';
          final (p, f) = await start({
            if (marker) kLedgerMarkerKey: kLedgerMarkerValue,
          }, seeded);
          expect(p.transactions, isEmpty, reason: at);
          expect(p.loadWarnings, ['transactions'], reason: at);
          // The damaged bytes stay, ledger.json's under its kept name.
          final keptName = seeded.keys.single == kLedgerFile
              ? kLedgerUnreadable
              : seeded.keys.single;
          expect(f.files[keptName], seeded.values.single, reason: at);
          expect(f.files.containsKey(kLedgerFile), isFalse, reason: at);

          await addRow(p, note: 'Saved after the warning');
          expect(p.persistFailed, isFalse, reason: at);
          expect(
            (await prefs()).getString(kLedgerMarkerKey),
            kLedgerMarkerValue,
            reason: at,
          );
          final next = FinanceProvider();
          await next.load();
          expect(next.loadWarnings, isEmpty, reason: at);
          expect(
            [for (final t in next.transactions) t.note],
            ['Saved after the warning'],
            reason: at,
          );
          expect(f.files[keptName], seeded.values.single, reason: at);

          await next.clearAll();
          expect(next.persistFailed, isFalse, reason: at);
          expect(
            f.files.keys.toSet(),
            anyOf({kLedgerFile}, {kLedgerFile, kLedgerBak}),
            reason: at,
          );
          expect(
            text(f, kLedgerBak) ?? emptyLedgerFile,
            emptyLedgerFile,
            reason: at,
          );
        }
      }
    });

    test('no marker, no key, only valid temporary files: the newest becomes '
        'ledger.json, with the marker and no warning', () async {
      final now = DateTime.now();
      final older = tempName(now.subtract(const Duration(minutes: 3)));
      final newer = tempName(now.subtract(const Duration(minutes: 1)));
      final (p, f) = await start({}, {
        older: framed(ledgerOf(['tx_older'])),
        newer: framed(ledgerOf(['tx_newer'])),
      });
      expect(idsOf(p), {'tx_newer'});
      expect(p.loadWarnings, isEmpty);
      expect(payload(f, kLedgerFile), ledgerOf(['tx_newer']));
      expect(f.files.containsKey(newer), isFalse);
      expect(f.files.containsKey(older), isTrue);
      expect((await prefs()).getString(kLedgerMarkerKey), kLedgerMarkerValue);
      final next = FinanceProvider();
      await next.load();
      expect(idsOf(next), {'tx_newer'});
      expect(next.loadWarnings, isEmpty);
    });

    test('no marker, no key, only a temporary file that does not read: a '
        'fresh install', () async {
      final tmp = tempName(DateTime.now());
      final (p, f) = await start({}, {tmp: utf8.encode('half a save')});
      expect(p.transactions, isEmpty);
      expect(p.loadWarnings, isEmpty);
      await addRow(p);
      expect(p.persistFailed, isFalse);
      expect(jsonDecode(payload(f, kLedgerFile)!) as List, hasLength(1));
      expect((await prefs()).getString(kLedgerMarkerKey), kLedgerMarkerValue);
    });

    test('no marker, no key, a file that throws when read: the ledger warns '
        'and saves fail', () async {
      SharedPreferences.setMockInitialValues({...doneFlags});
      final f = await currentLedgerFiles();
      f.files[kLedgerFile] = framed(ledgerOf(['tx_a']));
      f.gate = (op, name) async {
        if (op == 'read') throw const FileSystemException('made-up read error');
      };
      final p = FinanceProvider();
      await p.load();
      expect(p.loadWarnings, ['transactions']);
      f.gate = null;
      await addRow(p);
      expect(p.persistFailed, isTrue);
      expect(payload(f, kLedgerFile), ledgerOf(['tx_a']));
    });

    test('no marker, a key: the ledger moves, byte for byte, and the key '
        'goes; the key wins over a file an earlier try left', () async {
      final raw = ledgerOf(['tx_a', 'tx_b']);
      final stale = ledgerOf(['tx_old']);
      final (p, f) = await start(
        {kLedgerPrefsKey: raw},
        {kLedgerFile: framed(stale)},
      );
      expect(idsOf(p), {'tx_a', 'tx_b'});
      expect(p.loadWarnings, isEmpty);
      final sp = await prefs();
      expect(sp.getString(kLedgerMarkerKey), kLedgerMarkerValue);
      expect(sp.containsKey(kLedgerPrefsKey), isFalse);
      expect(payload(f, kLedgerFile), raw);
      expect(text(f, kLedgerPremigration), raw);
      // Since 2.4.1 the earlier try's file is kept in a file of its own,
      // not as the backup, which the next save would replace.
      expect(f.files.containsKey(kLedgerBak), isFalse);
      final aside = [
        for (final n in f.files.keys)
          if (n.startsWith(kLedgerBeforeMovePrefix)) n,
      ];
      expect(aside, hasLength(1));
      expect(payload(f, aside.single), stale);
      expect(f.files.containsKey('$kLedgerPremigration.tmp'), isFalse);
    });

    test('a marker, no key: read from the files', () async {
      final (p, _) = await start(
        {kLedgerMarkerKey: kLedgerMarkerValue},
        {kLedgerFile: framed(ledgerOf(['tx_c']))},
      );
      expect(idsOf(p), {'tx_c'});
      expect(p.loadWarnings, isEmpty);
    });

    test('a marker and a key equal to the copy made at the move: a leftover, '
        'removed', () async {
      final raw = ledgerOf(['tx_a']);
      final (p, f) = await start(
        {kLedgerMarkerKey: kLedgerMarkerValue, kLedgerPrefsKey: raw},
        {
          kLedgerFile: framed(ledgerOf(['tx_a', 'tx_new'])),
          kLedgerPremigration: utf8.encode(raw),
        },
      );
      expect(idsOf(p), {'tx_a', 'tx_new'});
      expect(p.loadWarnings, isEmpty);
      expect((await prefs()).containsKey(kLedgerPrefsKey), isFalse);
      expect(
        f.files.keys.where((n) => n.startsWith(kLedgerFromOlderPrefix)),
        isEmpty,
      );
    });

    test('a marker and any other key: kept in a file of its own, then '
        'removed; the files win and nothing warns', () async {
      final older = ledgerOf(['tx_from_older_app']);
      final (p, f) = await start(
        {kLedgerMarkerKey: kLedgerMarkerValue, kLedgerPrefsKey: older},
        {
          kLedgerFile: framed(ledgerOf(['tx_a'])),
          kLedgerPremigration: utf8.encode(ledgerOf(['tx_pre'])),
        },
      );
      expect(idsOf(p), {'tx_a'});
      expect(p.loadWarnings, isEmpty);
      expect((await prefs()).containsKey(kLedgerPrefsKey), isFalse);
      final kept = f.files.keys
          .where((n) => n.startsWith(kLedgerFromOlderPrefix))
          .toList();
      expect(kept, hasLength(1));
      expect(kept.single, matches(RegExp(r'^ledger\.from_older_version\.\d+\.json$')));
      expect(text(f, kept.single), older);
    });

    test('a folder that cannot be reached before the move: this launch runs '
        'on preferences as 2.3.9 did, and the next one moves', () async {
      final raw = ledgerOf(['tx_a']);
      SharedPreferences.setMockInitialValues({...doneFlags, kLedgerPrefsKey: raw});
      final f = await currentLedgerFiles();
      FinanceProvider.ledgerFiles = (_) async => throw StateError('no folder');
      final p = FinanceProvider();
      await p.load();
      expect(idsOf(p), {'tx_a'});
      expect(p.loadWarnings, isEmpty);
      await addRow(p);
      expect(p.persistFailed, isFalse);
      final sp = await prefs();
      expect(sp.containsKey(kLedgerMarkerKey), isFalse);
      expect((jsonDecode(sp.getString(kLedgerPrefsKey)!) as List), hasLength(2));
      expect(f.files, isEmpty);

      useTestLedgerFiles();
      final next = FinanceProvider();
      await next.load();
      expect(next.transactionCount, 2);
      expect(sp.getString(kLedgerMarkerKey), kLedgerMarkerValue);
      expect(sp.containsKey(kLedgerPrefsKey), isFalse);
      expect(jsonDecode(payload(f, kLedgerFile)!) as List, hasLength(2));
    });

    test('a folder that cannot be reached after the move: the ledger warns, '
        'loads empty, and every save fails with nothing written', () async {
      SharedPreferences.setMockInitialValues({
        ...doneFlags,
        kLedgerMarkerKey: kLedgerMarkerValue,
      });
      final f = await currentLedgerFiles();
      f.files[kLedgerFile] = framed(ledgerOf(['tx_a']));
      final before = Map.of(f.files);
      FinanceProvider.ledgerFiles = (_) async => throw StateError('no folder');
      final p = FinanceProvider();
      await p.load();
      expect(p.transactions, isEmpty);
      expect(p.loadWarnings, ['transactions']);
      await addRow(p);
      expect(p.persistFailed, isTrue);
      await p.retryPersist();
      expect(p.persistFailed, isTrue);
      expect(f.files, before);
      expect((await prefs()).containsKey(kLedgerPrefsKey), isFalse);
    });
  });

  group('the candidate rule', () {
    final marker = {kLedgerMarkerKey: kLedgerMarkerValue};

    test('a valid ledger.json wins over a newer temporary file and the '
        'backup, with no warning', () async {
      final (p, f) = await start(marker, {
        kLedgerFile: framed(ledgerOf(['tx_a'])),
        tempName(DateTime.now()): framed(ledgerOf(['tx_a', 'tx_b'])),
        kLedgerBak: framed(ledgerOf(['tx_old'])),
      });
      expect(idsOf(p), {'tx_a'});
      expect(p.loadWarnings, isEmpty);
    });

    test('a save that never renamed does not appear: the backup wins over '
        'it, with the warning, and the unreadable ledger.json is kept aside',
        () async {
      final broken = Uint8List.fromList(framed(ledgerOf(['tx_a'])))..[60] ^= 1;
      final tmp = tempName(DateTime.now());
      final (p, f) = await start(marker, {
        kLedgerFile: broken,
        tmp: framed(ledgerOf(['tx_a', 'tx_b'])),
        kLedgerBak: framed(ledgerOf(['tx_old'])),
      });
      expect(idsOf(p), {'tx_old'});
      expect(p.loadWarnings, ['some transactions']);
      expect(f.files.containsKey(kLedgerFile), isFalse);
      expect(f.files[kLedgerUnreadable], broken);
      // Read, never renamed, never deleted without a valid ledger.json.
      expect(payload(f, tmp), ledgerOf(['tx_a', 'tx_b']));
    });

    test('with no ledger.json and no backup, the newest valid temporary file '
        'is read, not renamed, with the warning', () async {
      final now = DateTime.now();
      final older = tempName(now.subtract(const Duration(hours: 2)));
      final newer = tempName(now.subtract(const Duration(hours: 1)));
      final cut = framed(ledgerOf(['tx_c']));
      final newest = tempName(now);
      final (p, f) = await start(marker, {
        older: framed(ledgerOf(['tx_older'])),
        newer: framed(ledgerOf(['tx_newer'])),
        newest: cut.sublist(0, cut.length ~/ 2),
      });
      expect(idsOf(p), {'tx_newer'});
      expect(p.loadWarnings, ['some transactions']);
      expect(f.files.containsKey(kLedgerFile), isFalse);
      expect(f.files.keys, containsAll([older, newer, newest]));
    });

    test('a cut temporary file is left alone; the backup is read, with the '
        'warning', () async {
      final cut = framed(ledgerOf(['tx_a', 'tx_b']));
      final tmp = tempName(DateTime.now().subtract(const Duration(hours: 1)));
      final (p, f) = await start(marker, {
        tmp: cut.sublist(0, cut.length ~/ 2),
        kLedgerBak: framed(ledgerOf(['tx_a'])),
      });
      expect(idsOf(p), {'tx_a'});
      expect(p.loadWarnings, ['some transactions']);
      expect(f.files.containsKey(tmp), isTrue);
    });

    test('a backup with a row left out warns once', () async {
      final bak = jsonEncode([
        rowJson('tx_a'),
        {...rowJson('tx_b'), 'type': 'neither'},
      ]);
      final (p, _) = await start(marker, {kLedgerBak: framed(bak)});
      expect(idsOf(p), {'tx_a'});
      expect(p.loadWarnings, ['some transactions']);
    });

    test('temporary files: kept under 24 hours old, deleted older only '
        'while ledger.json is valid', () async {
      final now = DateTime(2026, 12, 4, 10);
      LedgerStore.clock = () => now;
      addTearDown(() => LedgerStore.clock = DateTime.now);
      final young = tempName(now.subtract(const Duration(hours: 23, minutes: 59)));
      final old = tempName(now.subtract(const Duration(hours: 24, minutes: 1)));
      final oldCopy =
          '$kLedgerPremigration.${now.subtract(const Duration(hours: 30)).millisecondsSinceEpoch}-0a0b0c0d.tmp';
      final (_, f) = await start(marker, {
        kLedgerFile: framed(ledgerOf(['tx_a'])),
        young: utf8.encode('half a save'),
        old: framed(ledgerOf(['tx_a', 'tx_b'])),
        oldCopy: utf8.encode('[]'),
      });
      expect(f.files.containsKey(young), isTrue);
      expect(f.files.containsKey(old), isFalse);
      expect(f.files.containsKey(oldCopy), isFalse);

      // No valid ledger.json: nothing goes, however old.
      final (_, g) = await start(marker, {
        kLedgerFile: utf8.encode('broken'),
        old: utf8.encode('half a save'),
        kLedgerBak: framed(ledgerOf(['tx_a'])),
      });
      expect(g.files.containsKey(old), isTrue);
    });

    test('only the copy made at the move is valid: it loads, with the '
        'some-transactions warning and no second copy', () async {
      final pre = ledgerOf(['tx_pre']);
      final (p, f) = await start(marker, {
        kLedgerFile: utf8.encode('not a ledger file'),
        kLedgerPremigration: utf8.encode(pre),
      });
      expect(idsOf(p), {'tx_pre'});
      expect(p.loadWarnings, ['some transactions']);
      expect(f.files.containsKey(kLedgerCorrupt), isFalse);
      expect(text(f, kLedgerUnreadable), 'not a ledger file');
      expect(text(f, kLedgerPremigration), pre);
    });

    test('an empty or non-list copy made at the move is not used', () async {
      for (final pre in ['', '{"not": "a list"}', 'garbage']) {
        final (p, _) = await start(marker, {
          kLedgerPremigration: utf8.encode(pre),
        });
        expect(p.transactions, isEmpty, reason: pre);
        expect(p.loadWarnings, ['transactions'], reason: pre);
      }
    });

    test('nothing valid: the ledger warns and loads empty; an unreadable '
        'file never replaces one kept before', () async {
      final (p, f) = await start(marker, {
        kLedgerFile: utf8.encode('second broken'),
        kLedgerUnreadable: utf8.encode('first broken'),
      });
      expect(p.transactions, isEmpty);
      expect(p.loadWarnings, ['transactions']);
      expect(text(f, kLedgerUnreadable), 'first broken');
      final others = f.files.keys
          .where((n) => n.startsWith('$kLedgerUnreadable.'))
          .toList();
      expect(others, hasLength(1));
      expect(text(f, others.single), 'second broken');
      expect(f.files.containsKey(kLedgerFile), isFalse);
    });

    test('a file from a newer ledger version is set aside, not read', () async {
      final newer = utf8.encode(
        utf8
            .decode(framed(ledgerOf(['tx_new'])))
            .replaceFirst('"ledger":1', '"ledger":2'),
      );
      final (p, f) = await start(marker, {
        kLedgerFile: newer,
        kLedgerBak: framed(ledgerOf(['tx_a'])),
      });
      expect(idsOf(p), {'tx_a'});
      expect(p.loadWarnings, ['some transactions']);
      expect(f.files[kLedgerUnreadable], newer);
    });
  });

  group('the move', () {
    test('a refused marker write leaves this launch on preferences, takes '
        'the marker back, and the next launch moves', () async {
      final raw = ledgerOf(['tx_a']);
      final f = TestLedgerFiles();
      FinanceProvider.ledgerFiles = (_) async => f;
      final store = _RefusingStore({
        for (final e in doneFlags.entries) 'flutter.${e.key}': e.value,
        'flutter.$kLedgerPrefsKey': raw,
      }, refuseSet: kLedgerMarkerKey);
      SharedPreferencesStorePlatform.instance = store;
      SharedPreferences.resetStatic();
      final p = FinanceProvider();
      await p.load();
      expect(idsOf(p), {'tx_a'});
      expect(p.loadWarnings, isEmpty);
      final sp = await prefs();
      expect(sp.containsKey(kLedgerMarkerKey), isFalse);
      expect((await store.getAll()).containsKey('flutter.$kLedgerMarkerKey'), isFalse);
      await addRow(p);
      expect(p.persistFailed, isFalse);
      expect(jsonDecode(sp.getString(kLedgerPrefsKey)!) as List, hasLength(2));

      // Storage works again on the next launch.
      SharedPreferencesStorePlatform.instance =
          InMemorySharedPreferencesStore.withData(await store.getAll());
      SharedPreferences.resetStatic();
      final next = FinanceProvider();
      await next.load();
      expect(next.transactionCount, 2);
      final nextPrefs = await prefs();
      expect(nextPrefs.getString(kLedgerMarkerKey), kLedgerMarkerValue);
      expect(nextPrefs.containsKey(kLedgerPrefsKey), isFalse);
      expect(jsonDecode(payload(f, kLedgerFile)!) as List, hasLength(2));
    });

    test('Android keeps a refused marker write in memory for the process: it '
        'is taken back, a later write does not carry it to disk, and the '
        'next launch moves with every row', () async {
      // 2: the removal is refused too, which Android also applies in memory.
      for (final refusals in [1, 2]) {
        final phone = Phone({...doneFlags, kLedgerPrefsKey: ledgerOf(['tx_a'])});
        await phone.launch(refuse: {kLedgerMarkerKey: refusals});
        final p = FinanceProvider();
        await p.load();
        expect(idsOf(p), {'tx_a'});
        expect(p.loadWarnings, isEmpty);
        await addRow(p, note: 'Saved while on preferences');
        expect(p.persistFailed, isFalse);
        await phone.settle();
        expect(phone.pref(kLedgerMarkerKey), isNull, reason: '$refusals');
        expect(
          jsonDecode(phone.pref(kLedgerPrefsKey)! as String) as List,
          hasLength(2),
        );

        await phone.launch();
        final next = FinanceProvider();
        await next.load();
        expect(next.transactionCount, 2, reason: '$refusals');
        expect(next.loadWarnings, isEmpty);
        await phone.settle();
        expect(phone.pref(kLedgerMarkerKey), kLedgerMarkerValue);
        expect(phone.pref(kLedgerPrefsKey), isNull);
        expect(
          phone.files.keys.where((n) => n.startsWith(kLedgerFromOlderPrefix)),
          isEmpty,
        );
      }
    });

    test('a refused key removal still moves; the next launch removes the '
        'leftover', () async {
      final raw = ledgerOf(['tx_a']);
      final f = TestLedgerFiles();
      FinanceProvider.ledgerFiles = (_) async => f;
      final store = _RefusingStore({
        for (final e in doneFlags.entries) 'flutter.${e.key}': e.value,
        'flutter.$kLedgerPrefsKey': raw,
      }, refuseRemove: kLedgerPrefsKey);
      SharedPreferencesStorePlatform.instance = store;
      SharedPreferences.resetStatic();
      final p = FinanceProvider();
      await p.load();
      expect(idsOf(p), {'tx_a'});
      expect(p.loadWarnings, isEmpty);
      final stored = await store.getAll();
      expect(stored['flutter.$kLedgerMarkerKey'], kLedgerMarkerValue);
      expect(stored['flutter.$kLedgerPrefsKey'], raw);

      SharedPreferencesStorePlatform.instance =
          InMemorySharedPreferencesStore.withData(stored);
      SharedPreferences.resetStatic();
      final next = FinanceProvider();
      await next.load();
      expect(idsOf(next), {'tx_a'});
      expect(next.loadWarnings, isEmpty);
      expect((await prefs()).containsKey(kLedgerPrefsKey), isFalse);
      expect(
        f.files.keys.where((n) => n.startsWith(kLedgerFromOlderPrefix)),
        isEmpty,
      );
    });

    test('a failed file write leaves the key untouched and this launch on '
        'preferences', () async {
      final raw = ledgerOf(['tx_a', 'tx_b']);
      SharedPreferences.setMockInitialValues({...doneFlags, kLedgerPrefsKey: raw});
      final f = await currentLedgerFiles();
      f.failNextSaves = 1;
      final p = FinanceProvider();
      await p.load();
      expect(idsOf(p), {'tx_a', 'tx_b'});
      expect(p.loadWarnings, isEmpty);
      final sp = await prefs();
      expect(sp.containsKey(kLedgerMarkerKey), isFalse);
      expect(sp.getString(kLedgerPrefsKey), raw);
      await addRow(p);
      expect(jsonDecode(sp.getString(kLedgerPrefsKey)!) as List, hasLength(3));
    });

    test('a string that cannot be kept byte for byte stays in preferences',
        () async {
      // A lone surrogate half, as such in the string (jsonEncode would
      // escape it): UTF-8 cannot hold it.
      final raw = ledgerOf([
        'tx_a',
      ]).replaceFirst('Invented tx_a', 'Odd \u{D800} text');
      expect(raw.codeUnits, contains(0xD800));
      final (p, f) = await start({kLedgerPrefsKey: raw});
      expect(idsOf(p), {'tx_a'});
      expect(p.loadWarnings, isEmpty);
      final sp = await prefs();
      expect(sp.containsKey(kLedgerMarkerKey), isFalse);
      expect(sp.getString(kLedgerPrefsKey), raw);
      expect(f.files.containsKey(kLedgerFile), isFalse);
    });

    test('rows the app cannot read move as stored; their copy goes to the '
        'file and the preferences copy moves too', () async {
      final raw = jsonEncode([rowJson('tx_a'), {...rowJson('tx_b'), 'type': 'neither'}]);
      final (p, f) = await start({
        kLedgerPrefsKey: raw,
        kLedgerPrefsCorruptKey: 'older unreadable bytes',
      });
      expect(idsOf(p), {'tx_a'});
      expect(p.loadWarnings, ['some transactions']);
      expect(payload(f, kLedgerFile), raw);
      // This load's copy replaced the moved one, as each failed load does.
      expect(text(f, kLedgerCorrupt), raw);
      expect((await prefs()).containsKey(kLedgerPrefsCorruptKey), isFalse);
    });

    test('a preferences copy differing from the file copy stays', () async {
      final (_, f) = await start(
        {
          kLedgerMarkerKey: kLedgerMarkerValue,
          kLedgerPrefsCorruptKey: 'from an older app',
        },
        {
          kLedgerFile: framed(ledgerOf(['tx_a'])),
          kLedgerCorrupt: utf8.encode('kept by this app'),
        },
      );
      expect(text(f, kLedgerCorrupt), 'kept by this app');
      expect(
        (await prefs()).getString(kLedgerPrefsCorruptKey),
        'from an older app',
      );
    });
  });

  group('saving', () {
    test('each save keeps the one before as the backup', () async {
      final (p, f) = await start({kLedgerPrefsKey: ledgerOf(['tx_a'])});
      await addRow(p, note: 'First');
      final afterFirst = payload(f, kLedgerFile);
      await addRow(p, note: 'Second');
      expect(payload(f, kLedgerBak), afterFirst);
      expect(jsonDecode(payload(f, kLedgerFile)!) as List, hasLength(3));
      expect(temps(f), isEmpty);
    });

    test('a failed save shows, leaves the file as it was and no temporary '
        'file, and the next save clears it', () async {
      final (p, f) = await start({kLedgerPrefsKey: ledgerOf(['tx_a'])});
      final before = payload(f, kLedgerFile);
      f.failNextSaves = 1;
      await addRow(p, note: 'Lost for now');
      expect(p.persistFailed, isTrue);
      expect(payload(f, kLedgerFile), before);
      expect(temps(f), isEmpty);
      await addRow(p, note: 'Next');
      expect(p.persistFailed, isFalse);
      expect(jsonDecode(payload(f, kLedgerFile)!) as List, hasLength(3));
    });

    test('rapid saves land in order: the newest ledger is the one stored',
        () async {
      final (p, f) = await start({kLedgerPrefsKey: ledgerOf(['tx_a'])});
      final saves = [
        for (var i = 0; i < 5; i++) addRow(p, note: 'Quick $i'),
      ];
      await Future.wait(saves);
      final stored = jsonDecode(payload(f, kLedgerFile)!) as List;
      expect(stored, hasLength(6));
      final next = FinanceProvider();
      await next.load();
      expect(next.transactionCount, 6);
    });

    test('a save before any load opens the store first: the ledger moves, '
        'and the rows it replaces stay in the copy and the backup', () async {
      final raw = ledgerOf(['tx_a']);
      SharedPreferences.setMockInitialValues({...doneFlags, kLedgerPrefsKey: raw});
      final f = await currentLedgerFiles();
      final p = FinanceProvider();
      await addRow(p, note: 'Before load');
      expect(p.persistFailed, isFalse);
      expect(text(f, kLedgerPremigration), raw);
      expect(payload(f, kLedgerBak), raw);
      final rows = jsonDecode(payload(f, kLedgerFile)!) as List;
      expect(rows.single['note'], 'Before load');
      expect((await prefs()).getString(kLedgerMarkerKey), kLedgerMarkerValue);
    });

    test('a save whose last rename fails shows, deletes its temporary file, '
        'and the next launch loads the old ledger with no warning', () async {
      final raw = ledgerOf(['tx_a']);
      final (p, f) = await start({kLedgerPrefsKey: raw});
      f.failNextRenames = 1;
      await addRow(p, note: 'Never acknowledged');
      expect(p.persistFailed, isTrue);
      expect(temps(f), isEmpty);
      expect(payload(f, kLedgerFile), raw);
      final next = FinanceProvider();
      await next.load();
      expect(idsOf(next), {'tx_a'});
      expect(next.loadWarnings, isEmpty);
    });

    test('a replace restore whose rename fails, then a rollback whose write '
        'fails: the next launch loads the old ledger', () async {
      final source = FinanceProvider();
      await source.load();
      await addRow(source, note: 'From the backup');
      final data = source.exportData();

      final raw = ledgerOf(['tx_device']);
      final (p, f) = await start({kLedgerPrefsKey: raw});
      f
        ..failNextRenames = 1
        ..failNextSaves = 1;
      await expectLater(
        p.importData(data, replace: true),
        throwsA(isA<FormatException>()),
      );
      expect(idsOf(p), {'tx_device'});
      expect(p.persistFailed, isTrue);
      expect(temps(f), isEmpty);
      expect(payload(f, kLedgerFile), raw);
      final next = FinanceProvider();
      await next.load();
      expect(idsOf(next), {'tx_device'});
      expect(next.loadWarnings, isEmpty);
    });
  });

  group('Delete all data', () {
    test('removes every older copy, then saves the empty ledger with no '
        'backup', () async {
      final (p, f) = await start(
        {kLedgerPrefsKey: ledgerOf(['tx_a'])},
        {
          kLedgerUnreadable: utf8.encode('broken'),
          '$kLedgerUnreadable.17': utf8.encode('broken too'),
          '${kLedgerFromOlderPrefix}1700000000000.json': utf8.encode('[]'),
          kLedgerCorrupt: utf8.encode('older copy'),
        },
      );
      await addRow(p);
      expect(f.files.containsKey(kLedgerBak), isTrue);
      await p.clearAll();
      expect(p.persistFailed, isFalse);
      // The provider's own save wrote the empty ledger again: its backup
      // holds the empty ledger, never older rows.
      expect(f.files.keys.toSet(), {kLedgerFile, kLedgerBak});
      expect(text(f, kLedgerFile), emptyLedgerFile);
      expect(text(f, kLedgerBak), emptyLedgerFile);
      expect((await prefs()).getString(kLedgerMarkerKey), kLedgerMarkerValue);

      final next = FinanceProvider();
      await next.load();
      expect(next.transactions, isEmpty);
      expect(next.loadWarnings, isEmpty);
    });

    test('is one job: a save asked for while it runs comes after it, so the '
        'backup holds the empty ledger, not the older rows', () async {
      SharedPreferences.setMockInitialValues({
        ...doneFlags,
        kLedgerMarkerKey: kLedgerMarkerValue,
      });
      final sp = await prefs();
      final f = await currentLedgerFiles();
      f.files[kLedgerFile] = framed(ledgerOf(['tx_old']));
      f.files[kLedgerBak] = framed(ledgerOf(['tx_older']));
      final store = LedgerStore((_) async => f);
      await store.open(sp);
      final later = ledgerOf(['tx_after_delete']);
      final deleting = store.clearForDeleteAll(sp);
      final saving = store.save(sp, later);
      await Future.wait([deleting, saving]);
      expect(payload(f, kLedgerFile), later);
      expect(text(f, kLedgerBak), emptyLedgerFile);
      expect(f.files.keys.toSet(), {kLedgerFile, kLedgerBak});
    });

    test('a failed empty save leaves the ledger, with the older copies and '
        'temporary files already gone', () async {
      final (p, f) = await start({kLedgerPrefsKey: ledgerOf(['tx_a'])});
      await addRow(p);
      f.files[tempName(DateTime.now())] = utf8.encode('another save');
      final before = payload(f, kLedgerFile);
      f.failNextSaves = 1;
      await p.clearAll();
      expect(p.persistFailed, isTrue);
      // Since 2.4.1 the unfinished delete also leaves its marker file: the
      // next save of this launch, or the next launch's load, finishes it.
      expect(f.files.keys.toSet(), {kLedgerFile, kLedgerDeleteOwed});
      expect(payload(f, kLedgerFile), before);
    });

    test('in legacy mode it also removes ledger.json and the copy made at a '
        'move that failed', () async {
      final raw = ledgerOf(['tx_a']);
      SharedPreferences.setMockInitialValues({...doneFlags, kLedgerPrefsKey: raw});
      final f = await currentLedgerFiles();
      f.files[kLedgerFile] = framed(ledgerOf(['tx_from_an_earlier_try']));
      // The move's ledger write fails: the copy is written, the key stays.
      f.failNextSaves = 1;
      final p = FinanceProvider();
      await p.load();
      expect(f.files.containsKey(kLedgerPremigration), isTrue);
      final sp = await prefs();
      expect(sp.containsKey(kLedgerMarkerKey), isFalse);
      await p.clearAll();
      expect(p.persistFailed, isFalse);
      expect(f.files, isEmpty);
      expect(sp.getString(kLedgerPrefsKey), '[]');
    });
  });

  test('the ledger copy load keeps sits beside the ledger, and a replace '
      'restore removes it', () async {
    final source = FinanceProvider();
    await source.load();
    await addRow(source, note: 'From the file');
    final data = source.exportData();

    final raw = jsonEncode([rowJson('tx_a'), {...rowJson('tx_b'), 'type': 'x'}]);
    final (p, f) = await start({kLedgerPrefsKey: raw});
    expect(text(f, kLedgerCorrupt), raw);
    await p.importData(data, replace: true);
    expect(p.loadWarnings, isEmpty);
    expect(f.files.containsKey(kLedgerCorrupt), isFalse);
  });
}
