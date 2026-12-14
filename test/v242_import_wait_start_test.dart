import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

import 'package:expense_tracker/models/account.dart';
import 'package:expense_tracker/models/reminder.dart';
import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/providers/settings_provider.dart';
import 'package:expense_tracker/services/background_import.dart';
import 'package:expense_tracker/services/ledger_store.dart';
import 'package:expense_tracker/utils/app_palettes.dart';
import 'package:expense_tracker/utils/figma_palette.dart';
import 'package:expense_tracker/widgets/import_wait_screen.dart';

import 'ledger_test_files.dart';

/// Preferences that log every read and write that reaches the platform.
/// The app's legacy SharedPreferences never sets a prefix, so its reads
/// arrive as getAll, as the wait's own read does.
class RecordingStore extends InMemorySharedPreferencesStore {
  RecordingStore(Map<String, Object> data, this.log)
    : super.withData({
        for (final e in data.entries) 'flutter.${e.key}': e.value,
      });

  final List<String> log;

  /// While true, every read throws, as a failing platform would.
  bool failReads = false;

  @override
  Future<Map<String, Object>> getAll() async {
    log.add('read all');
    if (failReads) throw PlatformException(code: 'made_up_read_failure');
    return super.getAll();
  }

  @override
  Future<bool> setValue(String valueType, String key, Object value) {
    log.add('write $key');
    return super.setValue(valueType, key, value);
  }

  @override
  Future<bool> remove(String key) {
    log.add('write $key');
    return super.remove(key);
  }

  @override
  Future<bool> clear() {
    log.add('write all');
    return super.clear();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const channel = BackgroundImportScheduler.channel;

  /// The native side: [running] answers importRunning; awaitIdle answers
  /// once [onIdle] (the headless engine's work) has run, and logs that it
  /// answered.
  void fakeNative({
    required bool running,
    List<String>? log,
    Future<void> Function()? onIdle,
  }) {
    messenger.setMockMethodCallHandler(channel, (call) async {
      log?.add(call.method);
      if (call.method == 'importRunning') return running;
      if (call.method == 'awaitIdle') {
        await onIdle?.call();
        log?.add('awaitIdle answered');
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
  }

  RecordingStore useStore(Map<String, Object> data, List<String> log) {
    final store = RecordingStore(data, log);
    SharedPreferencesStorePlatform.instance = store;
    SharedPreferences.resetStatic();
    return store;
  }

  /// Lets the channel and the store answer.
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 5; i++) {
      await tester.pump();
    }
  }

  group('isRunning', () {
    test('a missing plugin reads as not running', () async {
      messenger.setMockMethodCallHandler(channel, null);
      expect(await BackgroundImportScheduler.isRunning(), isFalse);
    });

    test('a platform error reads as not running', () async {
      messenger.setMockMethodCallHandler(channel, (call) async {
        throw PlatformException(code: 'made_up');
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      expect(await BackgroundImportScheduler.isRunning(), isFalse);
    });

    test('a null answer reads as not running', () async {
      messenger.setMockMethodCallHandler(channel, (call) async => null);
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      expect(await BackgroundImportScheduler.isRunning(), isFalse);
    });

    test(
      'true reads as running; off Android the channel is never asked',
      () async {
        final log = <String>[];
        fakeNative(running: true, log: log);
        expect(await BackgroundImportScheduler.isRunning(), isTrue);
        debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
        try {
          expect(await BackgroundImportScheduler.isRunning(), isFalse);
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
        expect(log, ['importRunning']);
      },
    );

    testWidgets('no answer within 5 seconds reads as not running, and '
        'start-up goes on to awaitIdle with no screen', (tester) async {
      final log = <String>[];
      useStore({}, log);
      final never = Completer<void>();
      messenger.setMockMethodCallHandler(channel, (call) async {
        log.add(call.method);
        if (call.method == 'importRunning') await never.future;
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      Widget? shown;
      ImportWait? result;
      var done = false;
      unawaited(
        waitForBackgroundImport(show: (w) => shown = w).then((w) {
          result = w;
          done = true;
        }),
      );
      await tester.pump(const Duration(milliseconds: 4900));
      expect(log, ['importRunning']);
      expect(done, isFalse);
      await tester.pump(const Duration(milliseconds: 200));
      await settle(tester);
      expect(log, ['importRunning', 'awaitIdle']);
      expect(done, isTrue);
      expect(result, isNull);
      expect(shown, isNull);
    });
  });

  testWidgets('not running: no wait screen, no preferences read, and '
      'awaitIdle is the only wait, as before', (tester) async {
    final log = <String>[];
    useStore({'theme_mode_v1': 'light'}, log);
    fakeNative(running: false, log: log);
    Widget? shown;
    final wait = await waitForBackgroundImport(show: (w) => shown = w);
    expect(wait, isNull);
    expect(shown, isNull);
    expect(log, ['importRunning', 'awaitIdle', 'awaitIdle answered']);
  });

  testWidgets('running: the wait reads the store once and writes nothing; '
      "the preferences cache's own read comes only after awaitIdle has "
      'answered, so no provider exists during the wait', (tester) async {
    final log = <String>[];
    useStore({
      'theme_mode_v1': 'light',
      'accent_color_v1': 0xFF2E9E6B,
      'transactions_v1': '[]',
    }, log);
    final idle = Completer<void>();
    fakeNative(running: true, log: log, onIdle: () => idle.future);
    Widget? shown;
    ImportWait? result;
    var done = false;
    unawaited(
      waitForBackgroundImport(show: (w) => shown = w).then((w) {
        result = w;
        done = true;
      }),
    );
    await settle(tester);

    // The screen draws with no provider above it, and stays up past the
    // slow line while the import runs.
    await tester.pumpWidget(shown!);
    await tester.pump(const Duration(seconds: 11));
    expect(find.text('Importing new bank messages'), findsOneWidget);
    expect(log, ['importRunning', 'read all', 'awaitIdle']);
    expect(done, isFalse);

    idle.complete();
    await settle(tester);
    expect(done, isTrue);
    expect(result!.theme.mode, ThemeMode.light);
    expect(log, [
      'importRunning',
      'read all',
      'awaitIdle',
      'awaitIdle answered',
    ]);

    // What main() does next: the providers fill the cache, after the wait.
    await SettingsProvider().load();
    expect(log[4], 'read all');
  });

  testWidgets('a platform read that fails still waits for the import and '
      'shows no screen', (tester) async {
    final log = <String>[];
    useStore({'theme_mode_v1': 'light'}, log).failReads = true;
    final idle = Completer<void>();
    fakeNative(running: true, log: log, onIdle: () => idle.future);
    Widget? shown;
    ImportWait? result;
    var done = false;
    unawaited(
      waitForBackgroundImport(show: (w) => shown = w).then((w) {
        result = w;
        done = true;
      }),
    );
    await settle(tester);
    expect(log, ['importRunning', 'read all', 'awaitIdle']);
    expect(done, isFalse, reason: 'still waiting for the import');

    idle.complete();
    await settle(tester);
    expect(done, isTrue);
    expect(result, isNull);
    expect(shown, isNull);
  });

  group('the stale cache', () {
    final oldTx = Tx(
      id: 'tx_before',
      type: TxType.expense,
      categoryId: 'food',
      amount: 120,
      note: 'Sample Cafe',
      date: DateTime(2026, 11, 3, 10),
    );
    final newTx = Tx(
      id: 'tx_imported',
      type: TxType.expense,
      categoryId: 'food',
      amount: 340,
      note: 'Demo Mart',
      date: DateTime(2026, 11, 4, 9),
    );
    Account account(String id) => Account(
      id: id,
      name: 'Demo Bank $id',
      type: AccountType.bank,
      keys: {'DEMOBK:$id'},
    );
    Reminder reminder(String id) => Reminder(
      id: id,
      name: 'Demo bill $id',
      dayOfMonth: 5,
      categoryId: 'bills',
    );
    final coral = FigmaPalette.primary.toARGB32();

    /// What is stored before the import: the ledger still in preferences,
    /// no marker, a coral accent not yet moved.
    Map<String, Object> before() => {
      'transactions_v1': jsonEncode([oldTx.toJson()]),
      'accounts_v1': jsonEncode([account('1111').toJson()]),
      'reminders_v1': jsonEncode([reminder('r_old').toJson()]),
      'sms_last_scan_millis': 1000,
      'accent_color_v1': coral,
    };

    /// One set of ledger files for the whole test, whatever preferences
    /// instance asks, so the headless run can write them without making
    /// one.
    TestLedgerFiles useFiles() {
      final files = TestLedgerFiles();
      FinanceProvider.ledgerFiles = (_) async => files;
      addTearDown(useTestLedgerFiles);
      return files;
    }

    /// The headless engine's run, written straight to the platform store
    /// and the files, never through the app's preferences: the storage
    /// move with a newer ledger after it, new accounts and reminders, a
    /// later scan marker, and the one-time accent flag (the user's coral
    /// kept).
    Future<void> headlessRun(TestLedgerFiles files) async {
      final store = SharedPreferencesStorePlatform.instance;
      files.files[kLedgerPremigration] = Uint8List.fromList(
        utf8.encode(jsonEncode([oldTx.toJson()])),
      );
      files.files[kLedgerFile] = LedgerStore.frame(
        utf8.encode(jsonEncode([oldTx.toJson(), newTx.toJson()])),
      );
      await store.setValue(
        'String',
        'flutter.$kLedgerMarkerKey',
        kLedgerMarkerValue,
      );
      await store.remove('flutter.$kLedgerPrefsKey');
      await store.setValue(
        'String',
        'flutter.accounts_v1',
        jsonEncode([account('1111').toJson(), account('2222').toJson()]),
      );
      await store.setValue(
        'String',
        'flutter.reminders_v1',
        jsonEncode([reminder('r_new').toJson()]),
      );
      await store.setValue('Int', 'flutter.sms_last_scan_millis', 2000);
      await store.setValue('Bool', 'flutter.accent_azure_migrated_v1', true);
    }

    /// Loads both providers as the app does after the wait, recording the
    /// ledger file operations.
    Future<(FinanceProvider, SettingsProvider, List<String>)> loadApp(
      TestLedgerFiles files,
    ) async {
      final ops = <String>[];
      files.gate = (op, name) async => ops.add('$op $name');
      final finance = FinanceProvider();
      await finance.load();
      final settings = SettingsProvider();
      await settings.load();
      return (finance, settings, ops);
    }

    testWidgets('after the wait both providers load what the import wrote, '
        'and the newer ledger is kept with no second storage move', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues(before());
      final files = useFiles();
      fakeNative(running: true, onIdle: () => headlessRun(files));
      final wait = await waitForBackgroundImport(show: (_) {});
      expect(wait, isNotNull);

      final (finance, settings, ops) = await loadApp(files);
      final prefs = await SharedPreferences.getInstance();

      expect(finance.transactions.map((t) => t.id).toSet(), {
        'tx_before',
        'tx_imported',
      });
      expect(finance.accounts.map((a) => a.id), ['1111', '2222']);
      expect(finance.reminders.map((r) => r.id), ['r_new']);
      expect(prefs.getInt('sms_last_scan_millis'), 2000);
      expect(settings.accent.toARGB32(), coral);
      // v2.4.3: this clean load only reads and removes the move copy; a
      // second move would write it.
      expect(
        ops.where((o) => o.contains(kLedgerPremigration)).toList(),
        ['read $kLedgerPremigration', 'delete $kLedgerPremigration'],
        reason: 'no second storage move',
      );
      expect(
        utf8.decode(LedgerStore.payloadOf(files.files[kLedgerFile])!),
        contains('tx_imported'),
      );
      await tester.pump(ImportWait.slowAfter);
    });

    testWidgets('control: the same run with the preferences cache filled '
        'before the wait loads the stale values and moves the old ledger '
        'over the newer one', (tester) async {
      SharedPreferences.setMockInitialValues(before());
      final files = useFiles();
      fakeNative(running: true, onIdle: () => headlessRun(files));
      // An early read through SharedPreferences, as a provider created
      // during the wait would make.
      final prefs = await SharedPreferences.getInstance();
      await waitForBackgroundImport(show: (_) {});

      final (finance, settings, ops) = await loadApp(files);

      expect(finance.transactions.map((t) => t.id), ['tx_before']);
      expect(finance.accounts.map((a) => a.id), ['1111']);
      expect(finance.reminders.map((r) => r.id), ['r_old']);
      expect(prefs.getInt('sms_last_scan_millis'), 1000);
      expect(settings.accent, FigmaPalette.defaultAccent);
      expect(
        ops.where((o) => o.contains(kLedgerPremigration)),
        isNotEmpty,
        reason: 'the move ran again',
      );
      expect(
        utf8.decode(LedgerStore.payloadOf(files.files[kLedgerFile])!),
        isNot(contains('tx_imported')),
      );
      await tester.pump(ImportWait.slowAfter);
    });
  });

  test('startTheme matches what SettingsProvider.load produces, over every '
      'stored mode, accent and palette, bad values included', () async {
    final modes = <Object?>[null, 'light', 'dark', 'system', 'sepia', 7];
    final accents = <Object?>[
      null,
      FigmaPalette.primary.toARGB32(),
      0xFF2E9E6B,
      'teal',
    ];
    final palettes = <Object?>[
      null,
      for (final p in AppPalette.values) p.name,
      'paper',
      3,
    ];
    // A flag of the wrong type makes load() throw before it finishes (an
    // existing gap, not this feature's), so only real values are compared.
    final flags = <Object?>[null, true, false];
    var cases = 0;
    for (final mode in modes) {
      for (final accent in accents) {
        for (final palette in palettes) {
          for (final flag in flags) {
            final stored = <String, Object>{
              'theme_mode_v1': ?mode,
              'accent_color_v1': ?accent,
              'palette_v1': ?palette,
              'accent_azure_migrated_v1': ?flag,
            };
            final start = SettingsProvider.startTheme(stored);
            SharedPreferences.setMockInitialValues(stored);
            final settings = SettingsProvider();
            await settings.load();
            final at = '$stored';
            expect(start.mode, settings.mode, reason: at);
            expect(start.accent, settings.accent, reason: at);
            expect(start.palette, settings.palette, reason: at);
            cases++;
          }
        }
      }
    }
    expect(cases, 6 * 4 * (AppPalette.values.length + 3) * 3);
  });
}
