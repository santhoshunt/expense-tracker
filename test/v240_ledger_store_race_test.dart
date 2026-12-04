import 'dart:async';
import 'dart:convert';
import 'dart:io' show FileSystemException;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:expense_tracker/services/ledger_store.dart';

import 'ledger_test_files.dart';

/// Files whose copy to the backup takes two steps, so a backup cut half
/// way through is seen.
class _SplitCopyFiles extends TestLedgerFiles {
  _SplitCopyFiles(super.files);

  @override
  Future<void> copy(String from, String to) async {
    await gate?.call('copy', from);
    final bytes = files[from];
    if (bytes == null) throw FileSystemException('No such file', from);
    files[to] = Uint8List.fromList(bytes.sublist(0, bytes.length ~/ 2));
    await gate?.call('copy rest', from);
    files[to] = Uint8List.fromList(bytes);
  }
}

/// One engine's store over the shared files, its file calls held at a gate
/// until the test lets each one through.
class _Engine {
  _Engine(this.name, Map<String, Uint8List> shared)
    : files = _SplitCopyFiles(shared) {
    store = LedgerStore((_) async => files);
  }

  final String name;
  final TestLedgerFiles files;
  late final LedgerStore store;
  Completer<void>? waiting;
  String? op;
  bool done = false;
  Object? error;

  void hold() {
    files.gate = (op, file) {
      final c = Completer<void>();
      waiting = c;
      this.op = op;
      return c.future;
    };
  }

  /// Runs [job] to the end, noting its error.
  Future<T?> track<T>(Future<T> Function() job) async {
    try {
      return await job();
    } catch (e) {
      error = e;
      return null;
    } finally {
      done = true;
    }
  }

  void step() {
    final c = waiting!;
    waiting = null;
    c.complete();
  }
}

/// Two engines (two isolates, so no shared lane), their file calls stepped
/// in every order. Every name here is made up.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const before = '[{"id":"tx_0","note":"Before both"}]';
  const ledgerA = '[{"id":"tx_a","note":"Engine A writes a longer ledger '
      'than engine B does, so a torn file would show"}]';
  const ledgerB = '[{"id":"tx_b","note":"Engine B"}]';

  late SharedPreferences prefs;

  setUp(() async {
    SharedPreferences.setMockInitialValues({
      kLedgerMarkerKey: kLedgerMarkerValue,
    });
    prefs = await SharedPreferences.getInstance();
  });

  tearDown(() => LedgerStore.clock = DateTime.now);

  Map<String, Uint8List> filesBefore() => {
    kLedgerFile: LedgerStore.frame(utf8.encode(before)),
  };

  Future<void> ready(_Engine a, _Engine b) async {
    for (var i = 0; i < 50; i++) {
      if ((a.waiting != null || a.done) && (b.waiting != null || b.done)) {
        return;
      }
      await pumpEventQueue();
    }
    fail('an engine neither waits nor ends');
  }

  /// Runs every order of the two engines' steps. [start] makes the shared
  /// files and both engines and starts their jobs; [afterStep] checks what
  /// must hold between any two steps; [check] checks the end. Returns how
  /// many orders ran.
  Future<int> explore(
    Future<(Map<String, Uint8List>, _Engine, _Engine, Future<void>)> Function()
    start, {
    void Function(Map<String, Uint8List> shared, String order)? afterStep,
    required void Function(
      Map<String, Uint8List> shared,
      _Engine a,
      _Engine b,
      List<String> renames,
      String order,
    )
    check,
  }) async {
    final todo = <String>[''];
    var runs = 0;
    while (todo.isNotEmpty) {
      final prefix = todo.removeLast();
      final (shared, a, b, both) = await start();
      final taken = StringBuffer();
      final renames = <String>[];
      while (true) {
        await ready(a, b);
        final waiting = [a, b].where((e) => e.waiting != null).toList();
        if (waiting.isEmpty) break;
        var e = waiting.first;
        if (waiting.length == 2) {
          final i = taken.length;
          final pick = i < prefix.length ? prefix[i] : 'A';
          if (i >= prefix.length) todo.add('${taken}B');
          taken.write(pick);
          e = pick == 'A' ? a : b;
        }
        if (e.op == 'rename') renames.add(e.name);
        e.step();
        await pumpEventQueue();
        afterStep?.call(shared, taken.toString());
      }
      await both;
      check(shared, a, b, renames, taken.toString());
      runs++;
    }
    return runs;
  }

  String? ledgerOf(Map<String, Uint8List> shared) {
    final p = LedgerStore.payloadOf(shared[kLedgerFile]);
    return p == null ? null : utf8.decode(p);
  }

  test('two saves, the backup copied in two steps: ledger.json is valid at '
      'every step and ends as the last renamer\'s whole ledger', () async {
    var tornBackups = 0;
    final lastRenamers = <String>{};
    final runs = await explore(
      () async {
        final shared = filesBefore();
        final a = _Engine('A', shared);
        final b = _Engine('B', shared);
        await a.store.open(prefs);
        await b.store.open(prefs);
        a.hold();
        b.hold();
        final both = Future.wait([
          a.track(() => a.store.save(prefs, ledgerA)),
          b.track(() => b.store.save(prefs, ledgerB)),
        ]);
        return (shared, a, b, both);
      },
      afterStep: (shared, order) {
        // A torn backup is allowed only beside a valid ledger.json.
        expect(ledgerOf(shared), isNotNull, reason: order);
        if (shared.containsKey(kLedgerBak) &&
            LedgerStore.payloadOf(shared[kLedgerBak]) == null) {
          tornBackups++;
        }
      },
      check: (shared, a, b, renames, order) {
        expect(a.error, isNull, reason: order);
        expect(b.error, isNull, reason: order);
        lastRenamers.add(renames.last);
        expect(
          ledgerOf(shared),
          renames.last == 'A' ? ledgerA : ledgerB,
          reason: order,
        );
        expect(
          shared.keys.where((n) => LedgerStore.tempTime(n) != null),
          isEmpty,
          reason: order,
        );
      },
    );
    expect(runs, 252);
    expect(lastRenamers, {'A', 'B'});
    expect(tornBackups, greaterThan(0));
  });

  test('a save racing a load in the other engine: the load reads the old or '
      'the new ledger whole, and the save lands', () async {
    final seen = <String>{};
    final runs = await explore(
      () async {
        final shared = filesBefore();
        final a = _Engine('A', shared);
        final b = _Engine('B', shared);
        await a.store.open(prefs);
        a.hold();
        b.hold();
        final both = Future.wait([
          a.track(() => a.store.save(prefs, ledgerA)),
          b.track(() async {
            final read = await b.store.open(prefs);
            expect(read.failed, isFalse);
            expect(read.stale, isFalse);
            seen.add(read.payload!);
            expect(read.payload, anyOf(before, ledgerA));
          }),
        ]);
        return (shared, a, b, both);
      },
      check: (shared, a, b, renames, order) {
        expect(a.error, isNull, reason: order);
        expect(b.error, isNull, reason: order);
        expect(ledgerOf(shared), ledgerA, reason: order);
      },
    );
    expect(runs, greaterThan(5));
    expect(seen, {before, ledgerA});
  });

  /// A save in engine A whose temporary file is named [age] before now,
  /// racing engine B's load and its cleanup of old temporary files.
  Future<(int, int)> saveAgainstCleanup(Duration age) async {
    var landed = 0;
    var lost = 0;
    final now = DateTime(2026, 12, 4, 12);
    await explore(
      () async {
        final shared = filesBefore();
        final a = _Engine('A', shared);
        final b = _Engine('B', shared);
        LedgerStore.clock = () => now;
        await a.store.open(prefs);
        a.hold();
        b.hold();
        // A names its temporary file at its first step, by the clock then.
        LedgerStore.clock = () => now.subtract(age);
        final saving = a.track(() => a.store.save(prefs, ledgerA));
        while (a.waiting == null) {
          await pumpEventQueue();
        }
        LedgerStore.clock = () => now;
        final both = Future.wait([
          saving,
          b.track(() => b.store.open(prefs)),
        ]);
        return (shared, a, b, both);
      },
      check: (shared, a, b, renames, order) {
        expect(b.error, isNull, reason: order);
        final ledger = ledgerOf(shared);
        expect(ledger, anyOf(before, ledgerA), reason: order);
        if (a.error == null) {
          landed++;
          expect(ledger, ledgerA, reason: order);
        } else {
          lost++;
          expect(ledger, before, reason: order);
        }
      },
    );
    return (landed, lost);
  }

  test('a save racing the other engine\'s cleanup: a young temporary file '
      'is never deleted, so the save always lands', () async {
    final (landed, lost) = await saveAgainstCleanup(Duration.zero);
    expect(lost, 0);
    expect(landed, greaterThan(5));
    // Even a stalled save or a clock change of hours stays safe.
    final (landed2, lost2) = await saveAgainstCleanup(
      const Duration(hours: 23),
    );
    expect(lost2, 0);
    expect(landed2, landed);
  });

  test('a save racing the other engine\'s cleanup with its temporary file '
      '25 hours old: the cleanup may take it, and then that save fails '
      'whole, leaving the old ledger', () async {
    final (landed, lost) = await saveAgainstCleanup(const Duration(hours: 25));
    expect(lost, greaterThan(0));
    expect(landed, greaterThan(0));
  });
}
