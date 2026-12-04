import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
// The fake folders extend the plugin's platform interface, which
// path_provider brings in.
// ignore: depend_on_referenced_packages
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:expense_tracker/models/account.dart';
import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/providers/settings_provider.dart';
import 'package:expense_tracker/services/background_import.dart';
import 'package:expense_tracker/services/ledger_store.dart';
import 'package:expense_tracker/services/sms_import_service.dart';

import 'ledger_test_files.dart';
import 'v240_ledger_store_test.dart' show doneFlags, ledgerOf, rowJson;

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

/// Restore, Delete all data, the background engine and a real folder, all
/// over the ledger's own files. Every name, amount and id here is made up.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    setCustomCategories(const []);
    setBuiltinOverrides(const {});
    FinanceProvider.useIsolateCodec = false;
  });

  tearDown(useTestLedgerFiles);

  Future<FinanceProvider> loaded() async {
    final p = FinanceProvider();
    await p.load();
    return p;
  }

  Set<String> notes(FinanceProvider p) => {for (final t in p.transactions) t.note};

  Future<void> addRow(FinanceProvider p, String note, {double amount = 150}) =>
      p.addTransaction(
        type: TxType.expense,
        categoryId: 'food',
        amount: amount,
        note: note,
        date: DateTime(2026, 9, 10, 12),
      );

  group('restore', () {
    Future<Map<String, dynamic>> backupOf(List<String> rowNotes) async {
      final source = await loaded();
      for (final n in rowNotes) {
        await addRow(source, n);
      }
      await source.addAccount(name: 'Lumen Bank', type: AccountType.bank);
      return source.exportData();
    }

    test('a replace lands in the files and the next launch reads it', () async {
      final data = await backupOf(['From backup one', 'From backup two']);
      SharedPreferences.setMockInitialValues({
        ...doneFlags,
        kLedgerPrefsKey: ledgerOf(['tx_device']),
      });
      final p = await loaded();
      await p.importData(data, replace: true);
      expect(p.persistFailed, isFalse);
      final stored = jsonDecode((await storedLedger())!) as List;
      expect(stored, hasLength(2));
      final next = await loaded();
      expect(notes(next), {'From backup one', 'From backup two'});
      expect(next.accounts.single.name, 'Lumen Bank');
    });

    test('a replace whose ledger save fails rolls back, and the files hold '
        'the data from before', () async {
      final data = await backupOf(['From backup']);
      SharedPreferences.setMockInitialValues({
        ...doneFlags,
        kLedgerPrefsKey: ledgerOf(['tx_device']),
      });
      final p = await loaded();
      final before = await storedLedger();
      (await currentLedgerFiles()).failNextSaves = 1;
      await expectLater(
        p.importData(data, replace: true),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('Could not save the restored data'),
          ),
        ),
      );
      expect(p.transactions.single.id, 'tx_device');
      expect(p.persistFailed, isFalse);
      expect(await storedLedger(), before);
      final next = await loaded();
      expect(next.transactions.single.id, 'tx_device');
    });

    test('a merge lands in the files', () async {
      final data = await backupOf(['From backup']);
      SharedPreferences.setMockInitialValues({
        ...doneFlags,
        kLedgerPrefsKey: ledgerOf(['tx_device']),
      });
      final p = await loaded();
      final added = await p.importData(data, replace: false);
      expect(added, 1);
      final next = await loaded();
      expect(next.transactionCount, 2);
      expect(notes(next), containsAll(['From backup', 'Invented tx_device']));
    });

    test('a backup from an older format restores into the files', () async {
      final data = <String, dynamic>{
        'app': 'expense_tracker',
        'version': 3,
        'transactions': [rowJson('tx_old_a'), rowJson('tx_old_b', amount: 75)],
      };
      final p = await loaded();
      await addRow(p, 'On the device');
      await p.importData(data, replace: true);
      expect(p.persistFailed, isFalse);
      final next = await loaded();
      expect({for (final t in next.transactions) t.id}, {'tx_old_a', 'tx_old_b'});
    });
  });

  group('the background engine', () {
    test('imports into the same files the app then reads', () async {
      SharedPreferences.setMockInitialValues({
        ...doneFlags,
        kLedgerPrefsKey: ledgerOf(['tx_a']),
      });
      // The headless engine: its own provider, the full load, an import.
      final headless = await loaded();
      expect(headless.loadWarnings, isEmpty);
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
      expect(headless.persistFailed, isFalse);

      // The app opens after it.
      final app = await loaded();
      expect(notes(app), containsAll(['Invented tx_a', 'Quill Bakery']));
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.containsKey(kLedgerPrefsKey), isFalse);
    });

    test('with the folder out of reach after the move, it loads with a '
        'warning, which is what skips the import', () async {
      SharedPreferences.setMockInitialValues({
        ...doneFlags,
        kLedgerMarkerKey: kLedgerMarkerValue,
      });
      FinanceProvider.ledgerFiles = (_) async =>
          throw StateError('no folder in this engine');
      final headless = await loaded();
      // backgroundImportMain (lib/main.dart) skips on any load warning.
      expect(headless.loadWarnings, isNotEmpty);
      expect(headless.loadWarnings, ['transactions']);
    });
  });

  group('a real folder', () {
    late Directory dir;
    late DiskLedgerFiles files;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('v240_ledger_');
      files = DiskLedgerFiles(dir);
      FinanceProvider.ledgerFiles = (_) async => files;
    });

    tearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });

    File file(String name) => File('${dir.path}${Platform.pathSeparator}$name');

    Future<List<String>> temps() async => [
      await for (final e in dir.list())
        if (LedgerStore.tempTime(e.uri.pathSegments.last) != null)
          e.uri.pathSegments.last,
    ];

    test('moves, saves, keeps a backup, and falls back past a damaged file',
        () async {
      final raw = ledgerOf(['tx_a', 'tx_b']);
      SharedPreferences.setMockInitialValues({...doneFlags, kLedgerPrefsKey: raw});
      final first = await loaded();
      expect(first.transactionCount, 2);
      expect(await file(kLedgerPremigration).readAsString(), raw);
      final moved = LedgerStore.payloadOf(await file(kLedgerFile).readAsBytes());
      expect(utf8.decode(moved!), raw);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(kLedgerMarkerKey), kLedgerMarkerValue);
      expect(prefs.containsKey(kLedgerPrefsKey), isFalse);

      await addRow(first, 'Saved to disk');
      expect(first.persistFailed, isFalse);
      // The backup is the file as the move wrote it, byte for byte.
      expect(
        await file(kLedgerBak).readAsBytes(),
        LedgerStore.frame(utf8.encode(raw)),
      );
      expect(await temps(), isEmpty);
      await addRow(first, 'Saved again');
      // The backup is the save before this one: three rows.
      final bak = LedgerStore.payloadOf(await file(kLedgerBak).readAsBytes());
      expect(jsonDecode(utf8.decode(bak!)) as List, hasLength(3));

      final second = await loaded();
      expect(second.transactionCount, 4);

      // A damaged ledger.json is set aside; the backup is read, and the
      // lost save is said.
      final bytes = await file(kLedgerFile).readAsBytes();
      final damaged = Uint8List.fromList(bytes)..[bytes.length - 5] ^= 0x20;
      await file(kLedgerFile).writeAsBytes(damaged, flush: true);
      final third = await loaded();
      expect(third.transactionCount, 3);
      expect(third.loadWarnings, ['some transactions']);
      expect(await file(kLedgerUnreadable).readAsBytes(), damaged);
      expect(await file(kLedgerFile).exists(), isFalse);

      // A day-old cut temporary file stays while no ledger.json is valid;
      // after the next save writes one, the next load deletes it.
      final cut =
          'ledger.json.${DateTime.now().subtract(const Duration(hours: 25)).millisecondsSinceEpoch}-0badf00d.tmp';
      await file(cut).writeAsBytes(bytes.sublist(0, 40), flush: true);
      final fourth = await loaded();
      expect(fourth.transactionCount, 3);
      expect(await file(cut).exists(), isTrue);
      await addRow(fourth, 'After the fall back');
      expect(fourth.persistFailed, isFalse);
      final fifth = await loaded();
      expect(fifth.transactionCount, 4);
      expect(fifth.loadWarnings, isEmpty);
      expect(await file(cut).exists(), isFalse);

      // Delete all data leaves only the empty ledger file.
      await fifth.clearAll();
      final left = [
        await for (final e in dir.list()) e.uri.pathSegments.last,
      ];
      expect(left.toSet(), {kLedgerFile, kLedgerBak});
      expect(
        await file(kLedgerBak).readAsString(),
        '{"ledger":1,"bytes":2,"crc32":"0d4cbb29"}\n[]',
      );
      expect((await loaded()).transactions, isEmpty);
    });
  });

  group('the release folder (DiskLedgerFiles.app)', () {
    late Directory root;
    late PathProviderPlatform paths;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('v240_app_');
      paths = PathProviderPlatform.instance;
      DiskLedgerFiles.forgetAppFolder();
      FinanceProvider.ledgerFiles = DiskLedgerFiles.app;
    });

    tearDown(() async {
      PathProviderPlatform.instance = paths;
      DiskLedgerFiles.forgetAppFolder();
      if (await root.exists()) await root.delete(recursive: true);
    });

    String at(String name) =>
        [root.path, 'ledger', name].join(Platform.pathSeparator);

    test('the provider moves the ledger into ledger/ under the support '
        'folder, and the next launch reads it there', () async {
      PathProviderPlatform.instance = _FakePaths(root.path);
      final raw = ledgerOf(['tx_a', 'tx_b']);
      SharedPreferences.setMockInitialValues({...doneFlags, kLedgerPrefsKey: raw});
      final p = await loaded();
      expect(p.transactionCount, 2);
      expect(
        await File(at(kLedgerFile)).readAsBytes(),
        LedgerStore.frame(utf8.encode(raw)),
      );
      expect(await File(at(kLedgerPremigration)).readAsBytes(), utf8.encode(raw));
      await addRow(p, 'Into the real folder');
      expect(p.persistFailed, isFalse);
      final next = await loaded();
      expect(next.transactionCount, 3);
      expect(next.loadWarnings, isEmpty);
    });

    test('a support folder that cannot be found leaves this launch on '
        'preferences', () async {
      PathProviderPlatform.instance = _FakePaths(null);
      final raw = ledgerOf(['tx_a']);
      SharedPreferences.setMockInitialValues({...doneFlags, kLedgerPrefsKey: raw});
      final p = await loaded();
      expect(p.transactionCount, 1);
      expect(p.loadWarnings, isEmpty);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.containsKey(kLedgerMarkerKey), isFalse);
      expect(prefs.getString(kLedgerPrefsKey), raw);
      expect(await Directory(at('')).exists(), isFalse);
    });
  });
}

/// The platform's folders, faked: [support] is the application support
/// folder, or null when it cannot be found.
class _FakePaths extends PathProviderPlatform {
  _FakePaths(this.support);

  final String? support;

  @override
  Future<String?> getApplicationSupportPath() async {
    final s = support;
    if (s == null) throw StateError('No support folder (made up)');
    return s;
  }
}
