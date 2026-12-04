import 'dart:convert';
import 'dart:typed_data';

import 'package:shared_preferences/shared_preferences.dart';
// The kill store extends the plugin's in-memory store, which only the
// platform interface exports. shared_preferences brings it in.
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/services/ledger_store.dart';

/// The ledger files the whole suite runs on: in memory, one set for each
/// preferences instance. `SharedPreferences.setMockInitialValues` makes a
/// new instance, so every test that seeds preferences starts with no
/// files; a store swapped in later, or a reload, keeps the same instance
/// and the same files, as a phone keeps both.
final Expando<TestLedgerFiles> _filesByPrefs = Expando('test ledger files');

TestLedgerFiles ledgerFilesFor(SharedPreferences prefs) =>
    _filesByPrefs[prefs] ??= TestLedgerFiles();

/// Points [FinanceProvider.ledgerFiles] at the in-memory files
/// (test/flutter_test_config.dart does this for every test file).
void useTestLedgerFiles() {
  FinanceProvider.ledgerFiles = (prefs) async => ledgerFilesFor(prefs);
}

/// The files that go with the current preferences.
Future<TestLedgerFiles> currentLedgerFiles() async =>
    ledgerFilesFor(await SharedPreferences.getInstance());

/// The ledger as stored, where the store keeps it: `ledger.json`'s payload
/// once the marker is set, the preferences key before. Null when there is
/// none, or the file fails its check.
Future<String?> storedLedger() async {
  final prefs = await SharedPreferences.getInstance();
  if (!prefs.containsKey(kLedgerMarkerKey)) {
    return prefs.getString(kLedgerPrefsKey);
  }
  final payload = LedgerStore.payloadOf(
    await ledgerFilesFor(prefs).read(kLedgerFile),
  );
  return payload == null ? null : utf8.decode(payload);
}

/// Replaces the stored ledger with [json], where the store keeps it.
Future<void> writeStoredLedger(String json) async {
  final prefs = await SharedPreferences.getInstance();
  if (!prefs.containsKey(kLedgerMarkerKey)) {
    await prefs.setString(kLedgerPrefsKey, json);
    return;
  }
  ledgerFilesFor(prefs).files[kLedgerFile] = LedgerStore.frame(
    utf8.encode(json),
  );
}

/// The copy load keeps of ledger bytes it could not read whole, where the
/// store keeps it.
Future<String?> storedLedgerCorrupt() async {
  final prefs = await SharedPreferences.getInstance();
  if (!prefs.containsKey(kLedgerMarkerKey)) {
    return prefs.getString(kLedgerPrefsCorruptKey);
  }
  final bytes = await ledgerFilesFor(prefs).read(kLedgerCorrupt);
  return bytes == null ? null : utf8.decode(bytes);
}

/// Thrown by a file or preferences operation the test stopped.
class Killed implements Exception {
  const Killed();

  @override
  String toString() => 'Killed (the test stopped the app here)';
}

/// How the call the app is stopped at ends.
enum KillMode {
  /// It does not land.
  skip,

  /// A write leaves half its bytes; any other call does not land.
  truncate,

  /// It lands, then the app dies before hearing back.
  land,
}

/// Counts file and preferences calls across one launch and stops them all
/// at call [at]: that call ends as [mode] says, and every later one throws,
/// as if the app were killed there.
class KillSwitch {
  KillSwitch({this.at, this.mode = KillMode.skip});

  int? at;
  KillMode mode;
  int calls = 0;
  bool fired = false;

  /// True when this call is the one to stop; throws for every call after.
  bool tick() {
    if (fired) throw const Killed();
    calls++;
    if (at != null && calls >= at!) {
      fired = true;
      return true;
    }
    return false;
  }

  /// Runs [call] as one counted call: [partial] runs instead for a
  /// truncated write.
  Future<T> run<T>(Future<T> Function() call, {void Function()? partial}) async {
    if (!tick()) return call();
    switch (mode) {
      case KillMode.skip:
        break;
      case KillMode.truncate:
        partial?.call();
      case KillMode.land:
        await call();
    }
    throw const Killed();
  }
}

/// In-memory ledger files that can count saves, fail them, or stop.
class TestLedgerFiles extends MemoryLedgerFiles {
  TestLedgerFiles([super.files]);

  /// Completed save sequences: a temporary file renamed to `ledger.json`.
  int ledgerSaves = 0;

  /// While true, writing a save's temporary file throws.
  bool failSaves = false;

  /// The next this many saves fail at that write.
  int failNextSaves = 0;

  /// The next this many renames to `ledger.json` (a save's last step) throw.
  int failNextRenames = 0;

  /// Stops every operation from its call on.
  KillSwitch? kill;

  /// Throws instead of returning any folder, as an unreachable one does.
  bool unreachable = false;

  /// Runs before each primitive: a test steps two writers with it.
  Future<void> Function(String op, String name)? gate;

  Future<T> _call<T>(
    String op,
    String name,
    Future<T> Function() call, {
    void Function()? partial,
  }) async {
    await gate?.call(op, name);
    final k = kill;
    return k == null ? call() : k.run(call, partial: partial);
  }

  @override
  Future<Uint8List?> read(String name) =>
      _call('read', name, () => super.read(name));

  @override
  Future<void> write(String name, List<Uint8List> parts) => _call(
    'write',
    name,
    () async {
      if (LedgerStore.ledgerTempTime(name) != null) {
        if (failSaves) throw StateError('A made-up ledger write failure');
        if (failNextSaves > 0) {
          failNextSaves--;
          throw StateError('A made-up ledger write failure');
        }
      }
      await super.write(name, parts);
    },
    partial: () {
      final all = BytesBuilder();
      for (final p in parts) {
        all.add(p);
      }
      final bytes = all.takeBytes();
      files[name] = Uint8List.sublistView(bytes, 0, bytes.length ~/ 2);
    },
  );

  @override
  Future<void> rename(String from, String to) => _call('rename', from, () async {
    final save = LedgerStore.ledgerTempTime(from) != null && to == kLedgerFile;
    if (save && failNextRenames > 0) {
      failNextRenames--;
      throw StateError('A made-up rename failure');
    }
    await super.rename(from, to);
    if (save) ledgerSaves++;
  });

  @override
  Future<void> copy(String from, String to) =>
      _call('copy', from, () => super.copy(from, to));

  @override
  Future<void> delete(String name) =>
      _call('delete', name, () => super.delete(name));

  @override
  Future<bool> exists(String name) =>
      _call('exists', name, () => super.exists(name));

  @override
  Future<List<String>> list() => _call('list', '', () => super.list());
}

/// Preferences as Android keeps them: a memory map for this process and
/// the file on disk. A write changes memory first; a refused write
/// ([refuse], a count per key) stays in memory and does not reach disk,
/// until the next successful write of any key takes the whole memory map
/// to disk. Calls stop with the same [KillSwitch] as the files.
class KillPrefsStore extends InMemorySharedPreferencesStore {
  KillPrefsStore(super.data, this.kill, {Map<String, int>? refuse})
    : disk = Map.of(data),
      refuse = {
        for (final e in (refuse ?? const <String, int>{}).entries)
          'flutter.${e.key}': e.value,
      },
      super.withData();

  final KillSwitch kill;
  final Map<String, int> refuse;

  /// What a new process would read.
  Map<String, Object> disk;

  Future<bool> _commit(String key, Future<bool> Function() toMemory) async {
    await toMemory();
    final left = refuse[key] ?? 0;
    if (left > 0) {
      refuse[key] = left - 1;
      return false;
    }
    disk = await super.getAll();
    return true;
  }

  @override
  Future<bool> setValue(String valueType, String key, Object value) =>
      kill.run(() => _commit(key, () => super.setValue(valueType, key, value)));

  @override
  Future<bool> remove(String key) =>
      kill.run(() => _commit(key, () => super.remove(key)));
}

/// Stored state that outlives the app: the preferences on disk and the
/// files. Each [launch] is a fresh start over them, with its own
/// preferences instance.
class Phone {
  Phone(Map<String, Object> prefs)
    : prefsData = {for (final e in prefs.entries) 'flutter.${e.key}': e.value};

  Phone._(this.prefsData, this.files);

  /// Preferences on disk, keys with the plugin's `flutter.` prefix.
  Map<String, Object> prefsData;
  Map<String, Uint8List> files = {};

  KillPrefsStore? _store;
  final Expando<TestLedgerFiles> _views = Expando('phone launch files');

  /// A copy of this phone's stored state.
  Phone copy() => Phone._(Map.of(prefsData), {
    for (final e in files.entries) e.key: Uint8List.fromList(e.value),
  });

  /// Makes a fresh start: what the last launch put on disk is read again,
  /// and operations of the last launch still running all throw. [refuse]
  /// counts the refused writes per key for this launch.
  Future<TestLedgerFiles> launch({
    KillSwitch? kill,
    Map<String, int>? refuse,
  }) async {
    final last = _store;
    if (last != null) {
      last.kill.fired = true;
      prefsData = Map.of(last.disk);
    }
    final k = kill ?? KillSwitch();
    final store = KillPrefsStore(prefsData, k, refuse: refuse);
    _store = store;
    SharedPreferencesStorePlatform.instance = store;
    SharedPreferences.resetStatic();
    final prefs = await SharedPreferences.getInstance();
    final view = TestLedgerFiles(files)..kill = k;
    _views[prefs] = view;
    FinanceProvider.ledgerFiles = (p) async {
      final v = _views[p];
      if (v == null) throw StateError('No files for these preferences');
      if (v.unreachable) throw StateError('The folder cannot be reached');
      return v;
    };
    return view;
  }

  /// The value of preferences key [key] (no prefix) on disk.
  Object? pref(String key) => prefsData['flutter.$key'];

  /// The payload of a valid `ledger.json`, as text, or null.
  String? get ledgerText {
    final p = LedgerStore.payloadOf(files[kLedgerFile]);
    return p == null ? null : utf8.decode(p);
  }

  /// The names of the save temporary files present.
  List<String> get ledgerTemps => [
    for (final n in files.keys)
      if (LedgerStore.ledgerTempTime(n) != null) n,
  ];

  /// Brings the preferences up to date with what the last launch put on
  /// disk.
  Future<void> settle() async {
    final last = _store;
    if (last != null) prefsData = Map.of(last.disk);
  }
}
