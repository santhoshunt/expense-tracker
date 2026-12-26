import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_sign_in_platform_interface/google_sign_in_platform_interface.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/providers/settings_provider.dart';
import 'package:expense_tracker/screens/settings_screen.dart';
import 'package:expense_tracker/services/drive_backup_service.dart';

import 'drive_backup_service_test.dart'
    show FakeDrive, FakeDriveAuth, fakeBackupFile;

/// A failed Drive request says what happened and what to do next, never the
/// error's own text: backup, restore and deleting a phone's backups.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  /// What Google's errors and Dart's carry that no one should read.
  final raw = RegExp(
    r'Exception|Error\b|Error\(|status:|errno|Backend|quotaExceeded|<html|'
    r'[Gg]zip|character|null',
  );

  http.Response refusal(int status, [String? reason]) => http.Response(
    jsonEncode({
      'error': {
        'code': status,
        'message': 'Backend Error',
        if (reason != null)
          'errors': [
            {'domain': 'global', 'reason': reason, 'message': 'Backend Error'},
          ],
      },
    }),
    status,
    headers: {'content-type': 'application/json'},
  );

  /// Each way Drive can fail, and the reason a backup then gives.
  final failures = <String, (http.Response Function(), String)>{
    'no internet': (
      () => throw const SocketException('Failed host lookup'),
      kDriveOfflineMessage,
    ),
    'a connection that breaks': (
      () => throw http.ClientException('Connection closed'),
      kDriveOfflineMessage,
    ),
    'sign-in expired': (() => refusal(401), kDriveReconnectMessage),
    'Drive full': (
      () => refusal(403, 'storageQuotaExceeded'),
      kDriveFullMessage,
    ),
    'no permission': (
      () => refusal(403, 'insufficientPermissions'),
      kDriveRefusedMessage,
    ),
    'a refusal with no reason': (() => refusal(403), kDriveRefusedMessage),
    'too many requests': (
      () => refusal(403, 'userRateLimitExceeded'),
      kDriveBusyMessage,
    ),
    'too many requests, by status': (() => refusal(429), kDriveBusyMessage),
    'a fault at Google': (() => refusal(503), kDriveBusyMessage),
    'gone': (() => refusal(404, 'notFound'), kDriveFolderGoneMessage),
    'something else': (() => refusal(400), kDriveUnknownMessage),
    'a page that is not Drive': (
      () => http.Response(
        '<html>Sign in to the network</html>',
        200,
        headers: {'content-type': 'text/html'},
      ),
      kDriveUnknownMessage,
    ),
  };

  const prefs = <String, Object>{
    'drive_connected_email': 'owner@example.test',
    'drive_install_id': 'mine0001',
  };

  setUp(() {
    SharedPreferences.setMockInitialValues(prefs);
    setCustomCategories(const []);
    setBuiltinOverrides(const {});
  });

  /// [drive], but a request [when] picks fails as [fail] does.
  MockClient failing(
    FakeDrive drive,
    http.Response Function() fail,
    bool Function(http.Request) when,
  ) => MockClient((r) async {
    if (when(r)) return fail();
    final copy = http.Request(r.method, r.url)
      ..headers.addAll(r.headers)
      ..bodyBytes = r.bodyBytes;
    return http.Response.fromStream(await drive.client.send(copy));
  });

  DriveBackupService service(http.Client client) => DriveBackupService(
    auth: FakeDriveAuth(silent: ['tok-1']),
    httpClient: () => client,
  );

  bool isUpload(http.Request r) => r.url.path.contains('/upload/');
  bool isList(http.Request r) =>
      r.method == 'GET' &&
      r.url.path.endsWith('/drive/v3/files') &&
      !(r.url.queryParameters['q'] ?? '').contains('google-apps.folder');

  group('a failed backup records', () {
    for (final MapEntry(key: name, value: (fail, text)) in failures.entries) {
      test('"$text" for $name', () async {
        expect(text, isNot(matches(raw)));
        final finance = FinanceProvider();
        await finance.load();
        await finance.addTransaction(
          type: TxType.expense,
          categoryId: 'food',
          amount: 10,
          note: '',
          date: DateTime(2026, 11, 3),
        );
        final svc = service(failing(FakeDrive(), fail, isUpload));
        await expectLater(svc.uploadNow(finance), throwsA(anything));
        expect(await svc.lastError(), text);
        final stored = await SharedPreferences.getInstance();
        expect(stored.getString('drive_last_error'), text);

        await stored.remove('drive_last_error');
        await svc.checkAndRunScheduled(finance);
        // The same from the backup that runs on its own.
        expect(await svc.lastError(), text);
      });
    }
  });

  test('what an older build recorded reads as a plain sentence', () async {
    for (final old in [
      'ClientException with SocketException: Failed host lookup, errno = 7',
      'DetailedApiRequestError(status: 403, message: storageQuotaExceeded)',
    ]) {
      SharedPreferences.setMockInitialValues({'drive_last_error': old});
      expect(
        await service(FakeDrive().client).lastError(),
        kDriveUnknownMessage,
      );
    }
    // Its plain ones stay, the one with a button above all.
    for (final kept in [
      kDriveReconnectMessage,
      kDriveBackupsPausedMessage,
      kDriveOtherPhoneMessage,
      'Google Drive access was cancelled.',
      "Google Drive access didn't go through. Try again.",
    ]) {
      SharedPreferences.setMockInitialValues({'drive_last_error': kept});
      expect(await service(FakeDrive().client).lastError(), kept);
    }
  });

  test('no internet while asking for access says so', () {
    for (final status in [7, 15]) {
      expect(
        GoogleDriveAuth.mapped(
          GoogleSignInException(
            code: GoogleSignInExceptionCode.unknownError,
            description: 'SDK reported an exception: $status: ',
          ),
        ).message,
        kDriveOfflineMessage,
      );
    }
  });

  test('an error that is not from Drive is left to the caller', () {
    expect(driveErrorText(StateError('x')), isNull);
    expect(driveErrorText(const FileSystemException('x')), isNull);
  });

  test(
    'backups that cannot be read say so without the decoder\'s words',
    () async {
      for (final bytes in [
        utf8.encode('nonsense'),
        gzip.encode(utf8.encode('{"broken')),
        gzip.encode([0xFF, 0xFE]),
      ]) {
        final drive = FakeDrive(
          files: [fakeBackupFile('a0', DateTime.utc(2026, 11, 3))],
        )..media['a0'] = bytes;
        final svc = service(drive.client);
        final group = (await svc.listBackups()).single;
        await expectLater(
          svc.download(group),
          throwsA(
            isA<FormatException>().having(
              (e) => e.message,
              'message',
              kDriveBackupsUnreadableMessage,
            ),
          ),
        );
      }
    },
  );

  group('on screen', () {
    /// Bounded pumps: the page's minute clock never settles.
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

    Future<void> open(
      WidgetTester tester,
      http.Client client, {
      AppLook look = AppLook.classic,
    }) async {
      SettingsProvider.lookForTest = look;
      addTearDown(() => SettingsProvider.lookForTest = AppLook.classic);
      final finance = FinanceProvider();
      await finance.load();
      final settings = SettingsProvider();
      await settings.load();
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider.value(value: finance),
            ChangeNotifierProvider.value(value: settings),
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
    }

    /// Every text on screen, none of it an error's own.
    void nothingRaw() {
      for (final t in find.byType(Text).evaluate()) {
        final shown = (t.widget as Text).data ?? '';
        expect(shown, isNot(matches(raw)));
      }
    }

    for (final look in [AppLook.classic, AppLook.map]) {
      testWidgets('Back up now, ${look.name}', (tester) async {
        await open(
          tester,
          failing(
            FakeDrive(),
            () => refusal(403, 'storageQuotaExceeded'),
            isUpload,
          ),
          look: look,
        );
        await tester.tap(find.text('Back up now'));
        final toast = find.text('Drive backup failed: $kDriveFullMessage');
        await waitFor(tester, toast);
        expect(toast, findsOneWidget);
        // The page keeps saying it once the toast has gone.
        expect(
          find.text(
            look == AppLook.classic
                ? 'The last Drive backup failed: $kDriveFullMessage'
                : kDriveFullMessage,
          ),
          findsOneWidget,
        );
        nothingRaw();
        await tester.pump(const Duration(seconds: 10));
        await pumpThrough(tester);
      });
    }

    Future<void> import(WidgetTester tester) async {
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
      await tester.tap(find.byKey(const ValueKey('editor-save')));
    }

    for (final (name, fail, text) in [
      (
        'offline',
        () => throw const SocketException('Failed host lookup'),
        kDriveOfflineMessage,
      ),
      ('gone', () => refusal(404, 'notFound'), kDriveBackupGoneMessage),
      ('sign-in expired', () => refusal(401), kDriveRefusedMessage),
    ]) {
      testWidgets('a restore, $name', (tester) async {
        await open(
          tester,
          failing(
            FakeDrive(files: [fakeBackupFile('a0', DateTime.utc(2026, 11, 3))]),
            fail,
            (r) => r.url.queryParameters['alt'] == 'media',
          ),
        );
        await import(tester);
        final toast = find.text('Import failed: $text');
        await waitFor(tester, toast);
        expect(toast, findsOneWidget);
        nothingRaw();
        await tester.pump(const Duration(seconds: 10));
        await pumpThrough(tester);
      });
    }

    testWidgets('deleting a phone\'s backups', (tester) async {
      var lists = 0;
      await open(
        tester,
        failing(
          FakeDrive(
            files: [
              fakeBackupFile(
                'm0',
                DateTime.utc(2026, 11, 3),
                install: 'mine0001',
              ),
              fakeBackupFile(
                'o0',
                DateTime.utc(2026, 11, 2),
                install: 'other002',
                name: 'Demo Phone Two',
              ),
            ],
          ),
          () => throw const SocketException('Failed host lookup'),
          // The picker's own list works; the delete's does not.
          (r) => isList(r) && ++lists > 1,
        ),
      );
      await import(tester);
      await waitFor(tester, find.text('Choose a backup'));
      await tester.tap(find.byTooltip('Delete these backups'));
      await pumpThrough(tester);
      await tester.tap(find.byKey(const ValueKey('drive-group-delete')));
      final toast = find.text(
        "Couldn't delete the backups. $kDriveOfflineMessage",
      );
      await waitFor(tester, toast);
      expect(toast, findsOneWidget);
      nothingRaw();
      await tester.pump(const Duration(seconds: 10));
      await pumpThrough(tester);
    });
  });
}
