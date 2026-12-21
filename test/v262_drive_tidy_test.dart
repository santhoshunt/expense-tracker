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

/// v2.6.2: an old phone's backups can be deleted from the restore picker,
/// and a damaged newest protected backup offers an older one the typed
/// passphrase opens.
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

  /// This phone's two backups, another phone's two and one earlier one.
  List<Map<String, Object?>> threeGroups() => [
    fakeBackupFile(
      'm0',
      DateTime.utc(thisYear, 11, 21, 12),
      install: 'mine0001',
      name: 'Demo Phone One',
      count: 31,
    ),
    fakeBackupFile(
      'm1',
      DateTime.utc(thisYear, 11, 20, 12),
      install: 'mine0001',
      name: 'Demo Phone One',
      count: 30,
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

  DriveBackupGroup groupOf(List<DriveBackupGroup> groups, String? install) =>
      groups.singleWhere((g) => g.installId == install);

  group('deleteGroup', () {
    test("deletes only that group's files", () async {
      final drive = FakeDrive(files: threeGroups());
      final svc = service(drive.client);
      final groups = await svc.listBackups();

      final other = await svc.deleteGroup(groupOf(groups, 'other002'));
      expect(drive.deleted, ['o0', 'o1']);
      expect(other, (deleted: 2, failed: 0));

      final earlier = await svc.deleteGroup(groupOf(groups, null));
      expect(drive.deleted, ['o0', 'o1', 'e0']);
      expect(earlier, (deleted: 1, failed: 0));
      expect([for (final f in drive.files) f['id']], ['m0', 'm1']);
    });

    test("refuses this install's own backups", () async {
      final drive = FakeDrive(files: threeGroups());
      final svc = service(drive.client);
      final groups = await svc.listBackups();
      final mine = groupOf(groups, 'mine0001');
      await expectLater(svc.deleteGroup(mine), throwsArgumentError);
      // Even when the group does not say it is this phone's.
      await expectLater(
        svc.deleteGroup(
          DriveBackupGroup(
            installId: 'mine0001',
            mine: false,
            files: mine.files,
          ),
        ),
        throwsArgumentError,
      );
      expect(drive.deleted, isEmpty);
    });

    test('skips a file whose install changed between the list and the '
        'delete', () async {
      final drive = FakeDrive(files: threeGroups());
      final svc = service(drive.client);
      final groups = await svc.listBackups();
      // o1 now belongs to a third phone.
      final o1 = drive.files.singleWhere((f) => f['id'] == 'o1');
      o1['appProperties'] = {
        'install': 'third003',
        'name': 'Demo Phone Three',
        'count': '11',
      };
      final result = await svc.deleteGroup(groupOf(groups, 'other002'));
      expect(drive.deleted, ['o0']);
      expect(result, (deleted: 1, failed: 0));
    });

    test('reports a partial failure', () async {
      final drive = FakeDrive(files: threeGroups());
      // Drive refuses to delete o1; everything else goes to the fake.
      final client = MockClient((r) async {
        if (r.method == 'DELETE' && r.url.pathSegments.last == 'o1') {
          return http.Response(
            jsonEncode({
              'error': {'code': 500, 'message': 'Backend Error'},
            }),
            500,
            headers: {'content-type': 'application/json'},
          );
        }
        final copy = http.Request(r.method, r.url)
          ..headers.addAll(r.headers)
          ..bodyBytes = r.bodyBytes;
        return http.Response.fromStream(await drive.client.send(copy));
      });
      final svc = service(client);
      final groups = await svc.listBackups();
      final result = await svc.deleteGroup(groupOf(groups, 'other002'));
      expect(drive.deleted, ['o0']);
      expect(result, (deleted: 1, failed: 1));
      expect(drive.files.any((f) => f['id'] == 'o1'), isTrue);
    });
  });

  /// Bounded pumps: the sheets animate, and the Drive section's minute
  /// clock never lets pumpAndSettle finish.
  Future<void> pumpThrough(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  /// Lets worker isolates run in real time, a pump after each slice, until
  /// [until] finds something.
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
    FakeDrive drive, {
    FinanceProvider? finance,
  }) async {
    final ledger = finance ?? FinanceProvider();
    if (finance == null) await ledger.load();
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: ledger),
          ChangeNotifierProvider(create: (_) => SettingsProvider()..load()),
          Provider<DriveBackupService>(create: (_) => service(drive.client)),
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

  /// Import, From Google Drive, Merge or [replace], until [until] shows.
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

  /// Ids of the files the restore downloaded, in order.
  List<String> downloaded(FakeDrive drive) => [
    for (final http.Request r in drive.requests)
      if (r.url.queryParameters['alt'] == 'media') r.url.pathSegments.last,
  ];

  group('the picker', () {
    final picker = find.text('Choose a backup');
    final deleteButton = find.byTooltip('Delete these backups');

    Finder rowOf(String title) =>
        find.ancestor(of: find.text(title), matching: find.byType(ListTile));

    testWidgets('offers delete on other phones and earlier backups only', (
      tester,
    ) async {
      await pumpSettings(tester, FakeDrive(files: threeGroups()));
      await importFromDrive(tester, picker);
      expect(picker, findsOneWidget);
      expect(deleteButton, findsNWidgets(2));
      expect(
        find.descendant(of: rowOf('This phone'), matching: deleteButton),
        findsNothing,
      );
      for (final title in ['Demo Phone Two', 'Earlier backups']) {
        expect(
          find.descendant(of: rowOf(title), matching: deleteButton),
          findsOneWidget,
          reason: title,
        );
      }
      // 48dp, the app's tap target.
      final size = tester.getSize(
        find.descendant(
          of: rowOf('Demo Phone Two'),
          matching: find.byType(IconButton),
        ),
      );
      expect(size.width, greaterThanOrEqualTo(48));
      expect(size.height, greaterThanOrEqualTo(48));
    });

    testWidgets('asks first, and Cancel deletes nothing', (tester) async {
      final drive = FakeDrive(files: threeGroups());
      await pumpSettings(tester, drive);
      await importFromDrive(tester, picker);
      await tester.tap(
        find.descendant(of: rowOf('Demo Phone Two'), matching: deleteButton),
      );
      await pumpThrough(tester);
      expect(
        find.text('Delete 2 backups from Demo Phone Two?'),
        findsOneWidget,
      );
      expect(
        find.text(
          "Newest from 23 Nov. They are removed from your Google Drive. "
          "This can't be undone.",
        ),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('drive-group-delete')), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await pumpThrough(tester);
      expect(drive.deleted, isEmpty);
      expect(picker, findsOneWidget);
      expect(find.text('Demo Phone Two'), findsOneWidget);

      // The group with no install is named in the count.
      await tester.tap(
        find.descendant(of: rowOf('Earlier backups'), matching: deleteButton),
      );
      await pumpThrough(tester);
      expect(find.text('Delete 1 earlier backup?'), findsOneWidget);
      // Another year's backup names its year, as the picker does.
      expect(
        find.text(
          // One backup: "It is", not "They are".
          "Newest from 12 Oct 2025. It is removed from your Google "
          "Drive. This can't be undone.",
        ),
        findsOneWidget,
      );
      await tester.tap(find.text('Cancel'));
      await pumpThrough(tester);
      expect(drive.deleted, isEmpty);
      expect(downloaded(drive), isEmpty);
    });

    testWidgets('Delete removes the group and the list refreshes', (
      tester,
    ) async {
      final drive = FakeDrive(files: threeGroups());
      await pumpSettings(tester, drive);
      await importFromDrive(tester, picker);
      await tester.tap(
        find.descendant(of: rowOf('Demo Phone Two'), matching: deleteButton),
      );
      await pumpThrough(tester);
      await tester.tap(find.byKey(const ValueKey('drive-group-delete')));
      await waitFor(tester, find.text('Deleted 2 backups'));
      expect(drive.deleted, ['o0', 'o1']);
      expect(find.text('Deleted 2 backups'), findsOneWidget);
      expect(picker, findsOneWidget, reason: 'rows are left');
      expect(find.text('Demo Phone Two'), findsNothing);
      expect(find.text('This phone'), findsOneWidget);
      expect(find.text('Earlier backups'), findsOneWidget);
      expect(deleteButton, findsOneWidget);
      expect(downloaded(drive), isEmpty, reason: 'nothing restored');
    });

    testWidgets('the last group deleted closes the sheet and restores '
        'nothing', (tester) async {
      final drive = FakeDrive(
        files: [
          for (final f in threeGroups())
            if (f['id'] != 'm0' && f['id'] != 'm1') f,
        ],
      );
      await pumpSettings(tester, drive);
      await importFromDrive(tester, picker);
      for (final (title, toast) in [
        ('Demo Phone Two', 'Deleted 2 backups'),
        ('Earlier backups', 'Deleted 1 backup'),
      ]) {
        await tester.tap(
          find.descendant(of: rowOf(title), matching: deleteButton),
        );
        await pumpThrough(tester);
        await tester.tap(find.byKey(const ValueKey('drive-group-delete')));
        await waitFor(tester, find.text(toast));
        expect(find.text(toast), findsOneWidget);
        // The toast's strip takes taps while it shows.
        await tester.pump(const Duration(seconds: 5));
        await pumpThrough(tester);
      }
      expect(picker, findsNothing);
      expect(drive.files, isEmpty);
      expect(downloaded(drive), isEmpty);
    });
  });

  group('a damaged newest protected backup', () {
    const typed = 'copper finch 08';
    final asking = find.text('Enter the backup passphrase');
    final wrong = find.text(
      'That passphrase does not open this backup, or the file is damaged.',
    );
    final newer = find.text(
      'This backup was made by a newer version of the app. Update the app '
      'to restore it.',
    );

    Map<String, dynamic> damaged(Map<String, dynamic> sealed) {
      final data = base64Decode(sealed['data'] as String);
      data[0] ^= 0x01;
      return {...sealed, 'data': base64Encode(data)};
    }

    /// Another phone's three protected backups, sealed with [typed] and
    /// made on 23, 22 and 21 Nov this year; [shape] turns each sealed
    /// envelope into the file's content. The prefs are reset afterwards, so
    /// this phone holds no key and its ledger holds one other row.
    Future<(FakeDrive, FinanceProvider)> protectedDrive(
      WidgetTester tester,
      List<Map<String, dynamic> Function(Map<String, dynamic>)> shape,
    ) async {
      final notes = ['Juniper Deli', 'Orchid Books', 'Quill Stationers'];
      final files = await tester.runAsync(() async {
        await BackupPassphrase.turnOn(typed);
        final out = <List<int>>[];
        for (var i = 0; i < 3; i++) {
          final source = FinanceProvider();
          await source.load();
          await source.addTransaction(
            type: TxType.expense,
            categoryId: 'food',
            amount: 212.0 + i,
            note: notes[i],
            date: DateTime(thisYear, 11, 2 + i),
          );
          final sealed = await BackupPassphrase.sealIfOn(
            source.exportData(),
            now: DateTime(thisYear, 11, 23 - i, 10),
          );
          out.add(encodeBackupGz(shape[i](sealed)));
        }
        return out;
      });
      SharedPreferences.setMockInitialValues(basePrefs);
      final mine = FinanceProvider();
      await mine.load();
      await mine.addTransaction(
        type: TxType.expense,
        categoryId: 'food',
        amount: 64,
        note: 'Larch Hardware',
        date: DateTime(thisYear, 11, 20),
      );
      final drive = FakeDrive(
        files: [
          for (var i = 0; i < 3; i++)
            fakeBackupFile(
              'p$i',
              DateTime.utc(thisYear, 11, 25 - i, 4),
              install: 'beef0007',
              name: 'Demo Tablet',
              count: 1,
            ),
        ],
      );
      for (var i = 0; i < 3; i++) {
        drive.media['p$i'] = files![i];
      }
      return (drive, mine);
    }

    Map<String, dynamic> same(Map<String, dynamic> e) => e;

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

    final offer = find.text(
      "The newest backup didn't open. Restore the one from 22 Nov instead?",
    );

    testWidgets('offers the older date and restores it on Restore', (
      tester,
    ) async {
      final (drive, mine) = await protectedDrive(tester, [damaged, same, same]);
      final finance = await pumpSettings(tester, drive, finance: mine);
      await importFromDrive(tester, asking);
      expect(asking, findsOneWidget);
      expect(
        find.text('This backup was made on 23 Nov and is protected.'),
        findsOneWidget,
      );

      await tryPassphrase(tester, typed, offer);
      expect(offer, findsOneWidget);
      expect(asking, findsNothing);
      expect(downloaded(drive), ['p0', 'p1'], reason: 'p2 never needed');
      expect(await BackupPassphrase.isOn(), isFalse, reason: 'not yet');
      expect(
        finance.transactions.map((t) => t.note),
        isNot(contains('Orchid Books')),
      );

      final done = find.textContaining('from the cloud backup of 22 Nov');
      await tester.tap(find.byKey(const ValueKey('older-backup-restore')));
      await waitFor(tester, done);
      expect(done, findsOneWidget);
      // Each source ledger kept the rows before it: p1 holds two, and only
      // p2 holds Quill Stationers.
      expect(
        finance.transactions.map((t) => t.note),
        containsAll(['Larch Hardware', 'Juniper Deli', 'Orchid Books']),
      );
      expect(
        finance.transactions.map((t) => t.note),
        isNot(contains('Quill Stationers')),
      );
      expect(await BackupPassphrase.isOn(), isTrue, reason: 'adopted');
    });

    testWidgets('under Replace the toast names the older date too', (
      tester,
    ) async {
      final (drive, mine) = await protectedDrive(tester, [damaged, same, same]);
      final finance = await pumpSettings(tester, drive, finance: mine);
      await importFromDrive(tester, asking, replace: true);
      await tryPassphrase(tester, typed, offer);
      final done = find.textContaining(
        'Restored 2 transactions from the cloud backup of 22 Nov.',
      );
      await tester.tap(find.byKey(const ValueKey('older-backup-restore')));
      await waitFor(tester, done);
      expect(done, findsOneWidget);
      expect(finance.transactions.map((t) => t.note).toSet(), {
        'Juniper Deli',
        'Orchid Books',
      });
    });

    testWidgets('Cancel on the offer under Replace keeps the ledger and '
        'adopts nothing', (tester) async {
      final (drive, mine) = await protectedDrive(tester, [damaged, same, same]);
      final finance = await pumpSettings(tester, drive, finance: mine);
      final before = [for (final t in finance.transactions) t.id];
      await importFromDrive(tester, asking, replace: true);
      await tryPassphrase(tester, typed, offer);
      await tester.tap(find.text('Cancel'));
      await pumpThrough(tester);
      expect(offer, findsNothing);
      expect(asking, findsNothing);
      expect([for (final t in finance.transactions) t.id], before);
      expect(await BackupPassphrase.isOn(), isFalse);
      expect(find.textContaining('from the cloud backup'), findsNothing);
    });

    testWidgets('every file bad keeps the old message', (tester) async {
      final (drive, mine) = await protectedDrive(tester, [
        damaged,
        damaged,
        damaged,
      ]);
      final finance = await pumpSettings(tester, drive, finance: mine);
      final before = [for (final t in finance.transactions) t.id];
      await importFromDrive(tester, asking);
      await tryPassphrase(tester, typed, wrong);
      expect(wrong, findsOneWidget);
      expect(asking, findsOneWidget, reason: 'open for another try');
      expect(offer, findsNothing);
      expect(downloaded(drive), ['p0', 'p1', 'p2']);

      // A retry downloads nothing again.
      await tryPassphrase(tester, 'copper finch 80', wrong);
      expect(wrong, findsOneWidget);
      expect(downloaded(drive), ['p0', 'p1', 'p2']);
      expect([for (final t in finance.transactions) t.id], before);
      expect(await BackupPassphrase.isOn(), isFalse);
    });

    testWidgets('a backup a later version made stops the search at once', (
      tester,
    ) async {
      final (drive, mine) = await protectedDrive(tester, [
        damaged,
        (e) => {...e, 'version': 2},
        same,
      ]);
      final finance = await pumpSettings(tester, drive, finance: mine);
      final before = [for (final t in finance.transactions) t.id];
      await importFromDrive(tester, asking);
      await tryPassphrase(tester, typed, newer);
      expect(newer, findsOneWidget);
      expect(offer, findsNothing);
      expect(find.textContaining('Restore the one from'), findsNothing);
      expect(downloaded(drive), ['p0', 'p1'], reason: 'never past it');
      expect([for (final t in finance.transactions) t.id], before);
      expect(await BackupPassphrase.isOn(), isFalse);
    });
  });
}
