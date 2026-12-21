import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/providers/settings_provider.dart';
import 'package:expense_tracker/screens/settings_screen.dart';
import 'package:expense_tracker/services/backup_crypto.dart';
import 'package:expense_tracker/services/drive_backup_service.dart';

import 'drive_backup_service_test.dart'
    show FakeDrive, FakeDriveAuth, fakeBackupFile;

/// Reviewer proofs for v2.6.2, flipped to the fixed behaviour: each test
/// asserts what the fix does. R6 asserts the behaviour accepted as
/// designed.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const basePrefs = <String, Object>{
    'drive_connected_email': 'owner@example.test',
    'drive_install_id': 'mine0001',
  };

  setUp(() {
    SharedPreferences.setMockInitialValues(basePrefs);
    setCustomCategories(const []);
    setBuiltinOverrides(const {});
    BackupPassphrase.iterations = 1000;
  });
  tearDown(() => BackupPassphrase.iterations = kBackupKdfIterations);

  final thisYear = DateTime.now().year;

  List<Map<String, Object?>> threeGroups() => [
    fakeBackupFile(
      'm0',
      DateTime.utc(thisYear, 11, 21, 12),
      install: 'mine0001',
      name: 'Demo Phone One',
      count: 31,
    ),
    fakeBackupFile(
      'o0',
      DateTime.utc(thisYear, 11, 23, 12),
      install: 'other002',
      name: 'Demo Phone Two',
      count: 12,
    ),
    fakeBackupFile(
      'o1',
      DateTime.utc(thisYear, 11, 22, 12),
      install: 'other002',
      name: 'Demo Phone Two',
      count: 11,
    ),
    fakeBackupFile('e0', DateTime.utc(2025, 10, 12, 12)),
  ];

  DriveBackupService service(http.Client client) => DriveBackupService(
    auth: FakeDriveAuth(silent: ['tok-1']),
    httpClient: () => client,
  );

  http.Response jsonError(int status) => http.Response(
    jsonEncode({
      'error': {'code': status, 'message': 'Backend Error'},
    }),
    status,
    headers: {'content-type': 'application/json'},
  );

  /// [drive]'s client, but [answer] may replace a response first.
  MockClient wrap(
    FakeDrive drive,
    http.Response? Function(http.Request) answer,
  ) => MockClient((r) async {
    final replaced = answer(r);
    if (replaced != null) return replaced;
    final copy = http.Request(r.method, r.url)
      ..headers.addAll(r.headers)
      ..bodyBytes = r.bodyBytes;
    return http.Response.fromStream(await drive.client.send(copy));
  });

  bool isBackupList(http.Request r) =>
      r.method == 'GET' &&
      r.url.path.endsWith('/drive/v3/files') &&
      !(r.url.queryParameters['q'] ?? '').contains('google-apps.folder');

  List<String> downloaded(FakeDrive drive) => [
    for (final http.Request r in drive.requests)
      if (r.url.queryParameters['alt'] == 'media') r.url.pathSegments.last,
  ];

  Map<String, dynamic> damaged(Map<String, dynamic> sealed) {
    final data = base64Decode(sealed['data'] as String);
    data[0] ^= 0x01;
    return {...sealed, 'data': base64Encode(data)};
  }

  Future<Map<String, dynamic>> ledgerWith(String note, int day) async {
    final source = FinanceProvider();
    await source.load();
    await source.addTransaction(
      type: TxType.expense,
      categoryId: 'food',
      amount: 100.0 + day,
      note: note,
      date: DateTime(thisYear, 11, day),
    );
    return source.exportData();
  }

  // --- Service level -------------------------------------------------------

  group('service', () {
    test('R1a: a partial delete reports the file that went, and the group '
        'without it restores the file that is left', () async {
      final drive = FakeDrive(files: threeGroups());
      // o1 is a good plain backup that Drive refuses to delete.
      drive.media['o1'] = encodeBackupGz(await ledgerWith('Birch Cafe', 3));
      final client = wrap(drive, (r) {
        if (r.method == 'DELETE' && r.url.pathSegments.last == 'o1') {
          return jsonError(500);
        }
        return null;
      });
      final svc = service(client);
      final groups = await svc.listBackups();
      final other = groups.singleWhere((g) => g.installId == 'other002');
      final gone = <String>{};
      final result = await svc.deleteGroup(other, gone: gone);
      expect(result, (deleted: 1, failed: 1));
      expect(gone, {'o0'});
      final kept = other.without(gone)!;
      expect([for (final f in kept.files) f.id], ['o1']);
      expect(kept.installId, 'other002');
      final restored = await svc.download(kept);
      expect(downloaded(drive), ['o1']);
      expect(
        (restored.data['transactions'] as List).map(
          (t) => (t as Map)['note'],
        ),
        contains('Birch Cafe'),
      );
      expect(other.without({'o0', 'o1'}), isNull, reason: 'none left');
    });

    test('R1a: a delete that throws part way still reports what went', () async {
      final drive = FakeDrive(files: threeGroups());
      // Every delete of o1 is refused as a rejected token, so the retry
      // fails too and deleteGroup throws after o0 went.
      final client = wrap(drive, (r) {
        if (r.method == 'DELETE' && r.url.pathSegments.last == 'o1') {
          return jsonError(401);
        }
        return null;
      });
      final svc = service(client);
      final groups = await svc.listBackups();
      final other = groups.singleWhere((g) => g.installId == 'other002');
      final gone = <String>{};
      await expectLater(svc.deleteGroup(other, gone: gone), throwsException);
      expect(drive.deleted, ['o0']);
      expect(gone, {'o0'});
      expect([for (final f in other.without(gone)!.files) f.id], ['o1']);
    });

    test('R1a: a file already gone from the folder counts as gone, not as '
        'deleted', () async {
      final drive = FakeDrive(files: threeGroups());
      final svc = service(drive.client);
      final groups = await svc.listBackups();
      final other = groups.singleWhere((g) => g.installId == 'other002');
      drive.files.removeWhere((f) => f['id'] == 'o0'); // by hand
      final gone = <String>{};
      final result = await svc.deleteGroup(other, gone: gone);
      expect(result, (deleted: 1, failed: 0));
      expect(gone, {'o0', 'o1'});
    });

    /// [n] protected files p0.. of one other phone made on 28 Nov and the
    /// days before, all sealed with one passphrase; [shapes] changes some.
    /// Returns the drive, the service, the group and the newest file as the
    /// restore met it, asking for a passphrase.
    Future<
      (FakeDrive, DriveBackupService, DriveBackupGroup, PassphraseNeededException)
    >
    protectedGroup(
      int n, {
      Map<int, Map<String, dynamic> Function(Map<String, dynamic>)> shapes =
          const {},
      Set<int> noMedia = const {},
    }) async {
      await BackupPassphrase.turnOn('amber kite 52');
      final data = {'app': 'expense_tracker', 'transactions': <Object>[]};
      final envelopes = <Map<String, dynamic>>[];
      for (var i = 0; i < n; i++) {
        final sealed = await BackupPassphrase.sealIfOn(
          data,
          now: DateTime(thisYear, 11, 28 - i, 10),
        );
        envelopes.add((shapes[i] ?? (e) => e)(sealed));
      }
      SharedPreferences.setMockInitialValues(basePrefs);
      final drive = FakeDrive(
        files: [
          for (var i = 0; i < n; i++)
            fakeBackupFile(
              'p$i',
              DateTime.utc(thisYear, 11, 28 - i, 4),
              install: 'beef0007',
              name: 'Demo Tablet',
              count: 0,
            ),
        ],
      );
      for (var i = 0; i < n; i++) {
        if (!noMedia.contains(i)) {
          drive.media['p$i'] = encodeBackupGz(envelopes[i]);
        }
      }
      final svc = service(drive.client);
      final groups = await svc.listBackups();
      final newest = PassphraseNeededException(
        envelopes[0],
        name: 'expense_tracker_backup_p0.json.gz',
        id: 'p0',
      );
      return (drive, svc, groups.single, newest);
    }

    test('R4: a typo looks at most keepBackups - 1 files back', () async {
      final (drive, svc, g, newest) = await protectedGroup(
        10,
        shapes: {0: damaged},
      );
      final found = await svc.openOlder(g, 'amber kite 25', newest: newest);
      expect(found, isNull);
      expect(downloaded(drive), ['p1', 'p2', 'p3', 'p4', 'p5', 'p6']);
      expect(DriveBackupService.keepBackups - 1, 6);
    });

    test('R4: a good file past the cap is not offered', () async {
      final (drive, svc, g, newest) = await protectedGroup(
        10,
        shapes: {for (var i = 0; i < 7; i++) i: damaged},
      );
      final found = await svc.openOlder(g, 'amber kite 52', newest: newest);
      expect(found, isNull, reason: 'p7 opens but is 7 files back');
      expect(downloaded(drive), isNot(contains('p7')));
    });

    test('R5: one older file gone from Drive is skipped and the search goes '
        'on to a later file that opens', () async {
      final (drive, svc, g, newest) = await protectedGroup(
        3,
        shapes: {0: damaged},
        noMedia: {1},
      );
      final envelopes = <String, Map<String, dynamic>?>{};
      final found = await svc.openOlder(
        g,
        'amber kite 52',
        newest: newest,
        envelopes: envelopes,
      );
      expect(found, isNotNull);
      expect(found!.name, 'expense_tracker_backup_p2.json.gz');
      expect(found.madeAt, DateTime(thisYear, 11, 26, 10));
      expect(downloaded(drive), ['p1', 'p2']);
      expect(envelopes.containsKey('p1'), isTrue);
      expect(envelopes['p1'], isNull, reason: 'recorded as unusable');

      // A retyped passphrase downloads nothing again.
      await svc.openOlder(
        g,
        'amber kite 52',
        newest: newest,
        envelopes: envelopes,
      );
      expect(downloaded(drive), ['p1', 'p2']);
    });

    test('R6: with a later-version older file, a typo reports "newer '
        'version" instead of a wrong passphrase', () async {
      final (_, svc, g, newest) = await protectedGroup(
        3,
        shapes: {0: damaged, 1: (e) => {...e, 'version': 2}},
      );
      await expectLater(
        svc.openOlder(g, 'amber kite 25', newest: newest), // a typo
        throwsA(isA<NewerBackupFormatException>()),
      );
    });

    test('R2: an unreadable salt on the newest offers nothing', () async {
      final (drive, svc, g, _) = await protectedGroup(3, shapes: {0: damaged});
      final found = await svc.openOlder(
        g,
        'amber kite 52',
        newest: const PassphraseNeededException({
          'format': kSealedBackupFormat,
          'version': kSealedBackupVersion,
          'kdf': kBackupKdfName,
          'cipher': kBackupCipherName,
          'iterations': 1000,
          'made': '2026-11-28T04:30:00.000Z',
          'salt': '%%%',
        }, id: 'p0'),
      );
      expect(found, isNull);
      expect(downloaded(drive), isEmpty);
    });
  });

  // --- Widget level --------------------------------------------------------

  Future<void> pumpThrough(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> waitFor(WidgetTester tester, Finder until) async {
    for (var i = 0; i < 100 && until.evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
    }
    await pumpThrough(tester);
  }

  Future<FinanceProvider> pumpSettings(
    WidgetTester tester,
    http.Client client, {
    FinanceProvider? finance,
  }) async {
    final ledger = finance ?? FinanceProvider();
    if (finance == null) await ledger.load();
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: ledger),
          ChangeNotifierProvider(create: (_) => SettingsProvider()..load()),
          Provider<DriveBackupService>(create: (_) => service(client)),
        ],
        child: const MaterialApp(home: SettingsScreen()),
      ),
    );
    await pumpThrough(tester);
    await tester.scrollUntilVisible(
      find.text('Backup and data'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pump();
    await tester.tap(find.text('Backup and data'));
    await pumpThrough(tester);
    return ledger;
  }

  Future<void> importFromDrive(
    WidgetTester tester,
    Finder until, {
    bool replace = false,
  }) async {
    await tester.scrollUntilVisible(
      find.text('Import…'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pump();
    await tester.tap(find.text('Import…'));
    await pumpThrough(tester);
    await tester.tap(find.text('From Google Drive'));
    await tester.pump();
    if (replace) {
      await tester.tap(find.text('Replace'));
      await tester.pump();
    }
    await tester.tap(find.byKey(const ValueKey('editor-save')));
    await waitFor(tester, until);
  }

  /// Deletes Demo Phone Two's backups from the picker on [client], with o1
  /// a good plain backup, until [toast] shows; then taps the row that is
  /// left and expects o1 restored.
  Future<void> deleteThenRestore(
    WidgetTester tester,
    FakeDrive drive,
    http.Client client,
    String toast,
  ) async {
    await pumpSettings(tester, client);
    final picker = find.text('Choose a backup');
    await importFromDrive(tester, picker);
    final row = find.ancestor(
      of: find.text('Demo Phone Two'),
      matching: find.byType(ListTile),
    );
    await tester.tap(
      find.descendant(
        of: row,
        matching: find.byTooltip('Delete these backups'),
      ),
    );
    await pumpThrough(tester);
    await tester.tap(find.byKey(const ValueKey('drive-group-delete')));
    await waitFor(tester, find.text(toast));
    expect(find.text(toast), findsOneWidget);
    expect(drive.deleted, ['o0']);
    expect(find.text('Demo Phone Two'), findsOneWidget, reason: 'o1 is left');
    await tester.pump(const Duration(seconds: 5));
    await pumpThrough(tester);

    await tester.tap(find.text('Demo Phone Two'));
    final done = find.textContaining('from the cloud backup');
    await waitFor(tester, done);
    expect(done, findsOneWidget);
    expect(find.text('Import failed: could not read that file.'), findsNothing);
    expect(downloaded(drive), ['o1'], reason: 'the deleted o0 is not tried');
  }

  testWidgets('R1b: partial delete plus a failed re-list keeps the row '
      'without the deleted file, and tapping it restores o1', (tester) async {
    final drive = FakeDrive(files: threeGroups());
    final good = await tester.runAsync(
      () async => encodeBackupGz(await ledgerWith('Birch Cafe', 3)),
    );
    SharedPreferences.setMockInitialValues(basePrefs);
    drive.media['o1'] = good!;
    var lists = 0;
    final client = wrap(drive, (r) {
      if (r.method == 'DELETE' && r.url.pathSegments.last == 'o1') {
        return jsonError(500);
      }
      // 1: the picker's list, 2: deleteGroup's own, 3: the refresh.
      if (isBackupList(r) && ++lists == 3) return jsonError(503);
      return null;
    });
    await deleteThenRestore(
      tester,
      drive,
      client,
      'Deleted 1 of 2 backups. The rest stayed in Drive.',
    );
  });

  testWidgets('R1b: a delete that fails part way keeps the row without the '
      'deleted file, and tapping it restores o1', (tester) async {
    final drive = FakeDrive(files: threeGroups());
    final good = await tester.runAsync(
      () async => encodeBackupGz(await ledgerWith('Birch Cafe', 3)),
    );
    SharedPreferences.setMockInitialValues(basePrefs);
    drive.media['o1'] = good!;
    // o1's delete is refused as a rejected token, retry included, so
    // deleteGroup throws after o0 went.
    final client = wrap(drive, (r) {
      if (r.method == 'DELETE' && r.url.pathSegments.last == 'o1') {
        return jsonError(401);
      }
      return null;
    });
    await deleteThenRestore(
      tester,
      drive,
      client,
      "Couldn't delete the backups.",
    );
  });

  /// Another phone's files p0.. from [make], built under runAsync; prefs
  /// are reset afterwards so this phone holds no key.
  Future<FakeDrive> buildDrive(
    WidgetTester tester,
    Future<List<List<int>>> Function() make,
  ) async {
    final files = await tester.runAsync(make);
    SharedPreferences.setMockInitialValues(basePrefs);
    final drive = FakeDrive(
      files: [
        for (var i = 0; i < files!.length; i++)
          fakeBackupFile(
            'p$i',
            DateTime.utc(thisYear, 11, 25 - i, 4),
            install: 'beef0007',
            name: 'Demo Tablet',
            count: 1,
          ),
      ],
    );
    for (var i = 0; i < files.length; i++) {
      drive.media['p$i'] = files[i];
    }
    return drive;
  }

  final asking = find.text('Enter the backup passphrase');
  final wrong = find.text(
    'That passphrase does not open this backup, or the file is damaged.',
  );
  final anyOffer = find.textContaining("The newest backup didn't open.");

  Future<void> tryPassphrase(
    WidgetTester tester,
    String text,
    Finder until,
  ) async {
    await tester.enterText(find.byType(TextField), text);
    await tester.pump();
    await tester.tap(find.text('Restore'));
    await waitFor(tester, until);
  }

  testWidgets('R2: the OLD passphrase on an intact newest backup offers no '
      'older one and keeps the ledger under Replace', (tester) async {
    final drive = await buildDrive(tester, () async {
      await BackupPassphrase.turnOn('old slate 41');
      final p1 = encodeBackupGz(
        await BackupPassphrase.sealIfOn(
          await ledgerWith('Orchid Books', 4),
          now: DateTime(thisYear, 11, 22, 10),
        ),
      );
      // The other phone changed its passphrase: a new salt.
      await BackupPassphrase.turnOn('new harbor 73');
      final p0 = encodeBackupGz(
        await BackupPassphrase.sealIfOn(
          await ledgerWith('Juniper Deli', 5),
          now: DateTime(thisYear, 11, 23, 10),
        ),
      );
      return [p0, p1];
    });
    final finance = await pumpSettings(tester, drive.client);
    final before = [for (final t in finance.transactions) t.id];
    await importFromDrive(tester, asking, replace: true);
    await tryPassphrase(tester, 'old slate 41', wrong);
    expect(wrong, findsOneWidget);
    expect(anyOffer, findsNothing, reason: 'p0 is intact, not damaged');
    expect(asking, findsOneWidget, reason: 'open for another try');
    expect([for (final t in finance.transactions) t.id], before);
    expect(await BackupPassphrase.isOn(), isFalse);

    // The new passphrase still opens the newest.
    await tryPassphrase(
      tester,
      'new harbor 73',
      find.textContaining('from the cloud backup'),
    );
    expect(
      finance.transactions.map((t) => t.note),
      contains('Juniper Deli'),
    );
  });

  testWidgets('R3: a newer plain backup stops the search, so no older '
      'protected one is offered', (tester) async {
    final drive = await buildDrive(tester, () async {
      final plain = encodeBackupGz(await ledgerWith('Orchid Books', 4));
      await BackupPassphrase.turnOn('amber kite 52');
      final p0 = encodeBackupGz(
        damaged(
          await BackupPassphrase.sealIfOn(
            await ledgerWith('Juniper Deli', 5),
            now: DateTime(thisYear, 11, 23, 10),
          ),
        ),
      );
      final p2 = encodeBackupGz(
        await BackupPassphrase.sealIfOn(
          await ledgerWith('Quill Stationers', 3),
          now: DateTime(thisYear, 11, 21, 10),
        ),
      );
      return [p0, plain, p2];
    });
    await pumpSettings(tester, drive.client);
    await importFromDrive(tester, asking);
    await tryPassphrase(tester, 'amber kite 52', wrong);
    expect(wrong, findsOneWidget);
    expect(anyOffer, findsNothing, reason: 'p1 (24 Nov, plain) stops it');
    expect(downloaded(drive), ['p0', 'p1'], reason: 'p2 never fetched');

    // A retry stops at the same plain file without fetching it again. The
    // message already shows, so let the retry's work run out first.
    await tryPassphrase(tester, 'amber kite 52', wrong);
    for (var i = 0; i < 20; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
    }
    expect(wrong, findsOneWidget);
    expect(anyOffer, findsNothing);
    expect(downloaded(drive), ['p0', 'p1']);
  });
}
