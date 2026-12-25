import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:expense_tracker/look/look_parts.dart';
import 'package:expense_tracker/look/look_theme.dart';
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/providers/settings_provider.dart';
import 'package:expense_tracker/screens/home_screen.dart';
import 'package:expense_tracker/services/drive_backup_service.dart';
import 'package:expense_tracker/services/update_downloader.dart';
import 'package:expense_tracker/services/update_installer.dart';
import 'package:expense_tracker/services/update_service.dart';
import 'package:expense_tracker/utils/contrast.dart';
import 'package:expense_tracker/widgets/lock_gate.dart';
import 'package:expense_tracker/widgets/update_sheet.dart';

ReleaseOption _option(String tag, String markdown) => ReleaseOption(
  tag: tag,
  publishedAt: DateTime(DateTime.now().year, 1, 9, 17, 30),
  sizeBytes: 100 * 1024 * 1024,
  notes: UpdateService.plainNotes(markdown),
  downloadUrl: UpdateService.assetUrlFor(tag),
);

const _bare = '**Full Changelog**: https://github.com/x/y/compare/v1...v2';

class _Installer implements UpdateInstaller {
  bool allowed = true;
  String? refusal;
  int installs = 0;
  int opened = 0;

  @override
  Future<bool> canInstall() async => allowed;
  @override
  Future<void> openInstallSettings() async => opened++;
  @override
  Future<String?> install(File apk) async {
    installs++;
    return refusal;
  }
}

/// Says how much is here when told, and ends when told.
class _Downloader extends UpdateDownloader {
  void Function(int, int)? progress;
  Completer<File> end = Completer();
  DownloadCancel? cancel;
  final tags = <String>[];

  @override
  Future<File> download(
    ReleaseOption option, {
    void Function(int received, int total)? onProgress,
    DownloadCancel? cancel,
  }) {
    tags.add(option.tag);
    progress = onProgress;
    this.cancel = cancel;
    end = Completer();
    return end.future;
  }

  @override
  Future<void> cleanup() async {}
}

/// v2.14.0: the update page of the new look, its progress bar, and the
/// message after an update with the version's notes behind it.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    availableUpdate.value = null;
    appLocked.value = false;
  });
  tearDown(() => appLocked.value = true);

  group('notes', () {
    test('are read as lines, without what says nothing', () {
      List<String> lines(String md) =>
          UpdateService.noteLines(UpdateService.plainNotes(md));
      expect(
        lines(
          "## What's Changed\r\n"
          '- **Accounts** as a map of blocks\n'
          '  sized by their money\n'
          '* Fixed `Undo`\n\n'
          'Thanks for reading\n\n$_bare',
        ),
        [
          'Accounts as a map of blocks sized by their money',
          'Fixed Undo',
          'Thanks for reading',
        ],
      );
      expect(lines(_bare), isEmpty);
      expect(lines(''), isEmpty);
      // Words after it are notes, not the bare link.
      expect(lines('Full Changelog is on the site now'), hasLength(1));
    });

    test('show no raw marks of Markdown or HTML', () {
      final said = UpdateService.noteLines(
        UpdateService.plainNotes(
          '<!-- for the\nwriter only -->\n'
          '![A picture](https://x.test/a.png)\n'
          '[![Badge](https://x.test/b.svg)](https://x.test)\n'
          '- [x] A task that is *done*\n'
          '- [ ] Another, _still_ open\n'
          '- ![Only a picture](https://x.test/c.png)\n'
          '\n---\n* * *\n___\n'
          'Heading\n=======\n'
          '> A quoted line\n'
          '```dart\nfinal a = b;\n```\n'
          '| Page | What |\n|:-----|-----:|\n| Rules | Shows **what** changes |\n'
          '\nName | Size\n--- | ---\nOne | 2\n\n'
          '<details><summary>More</summary>\n'
          'Line<br/> with <b>bold</b> &amp; <img src="x.png" width="4">\n'
          '</details>\n'
          'See <https://x.test/notes> and ~~old~~ a \\* star\n'
          'When a <b and c> d, 2 * 3 * 4 stays, so does FOO__BAR_BAZ\n',
        ),
      );
      expect(said, [
        'A task that is done',
        'Another, still open',
        'Heading',
        'A quoted line',
        'final a = b;',
        'Page, What',
        'Rules, Shows what changes',
        'Name, Size',
        'One, 2',
        'More',
        'Line with bold &',
        'See https://x.test/notes and old a * star',
        'When a <b and c> d, 2 * 3 * 4 stays, so does FOO__BAR_BAZ',
      ]);
    });

    test('of one version come from its own release', () async {
      Uri? asked;
      UpdateService service(int status, String body) => UpdateService(
        clientFactory: () => MockClient((r) async {
          asked = r.url;
          return http.Response(body, status);
        }),
      );
      expect(
        await service(200, '{"body":"- One\\n- Two"}').notesOf('v2.14.0'),
        '• One\n• Two',
      );
      expect(asked!.path, endsWith('/releases/tags/v2.14.0'));
      expect(await service(200, '{"body":null}').notesOf('v2.14.0'), '');
      expect(await service(404, '{}').notesOf('v2.14.0'), isNull);
      expect(await service(200, 'nonsense').notesOf('v2.14.0'), isNull);
      asked = null;
      expect(await service(200, '{}').notesOf('v2/../x'), isNull);
      expect(asked, isNull, reason: 'no version, nothing asked');
    });
  });

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<BuildContext> pumpPage(
    WidgetTester tester, {
    AppLook look = AppLook.map,
    ThemeMode mode = ThemeMode.dark,
  }) async {
    SharedPreferences.setMockInitialValues({'look_v1': look.name});
    final settings = SettingsProvider();
    await settings.load();
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: settings,
        child: MaterialApp(
          theme: appThemeFor(settings.theme, Brightness.light),
          darkTheme: appThemeFor(settings.theme, Brightness.dark),
          themeMode: mode,
          navigatorObservers: [HoldTapsOnClose()],
          home: const Scaffold(body: SizedBox.expand(key: ValueKey('home'))),
        ),
      ),
    );
    return tester.element(find.byKey(const ValueKey('home')));
  }

  for (final look in AppLook.values) {
    for (final mode in [ThemeMode.light, ThemeMode.dark]) {
      testWidgets('${look.name} ${mode.name}: a tenth of a bar can be told '
          'from the rest of it', (tester) async {
        final context = await pumpPage(tester, look: look, mode: mode);
        final downloader = _Downloader();
        showUpdateSheet(
          context,
          UpdateList('2.13.0', [_option('v2.14.0', '- One')]),
          installer: _Installer(),
          downloader: downloader,
        );
        await settle(tester);
        final go = find.text(
          look == AppLook.classic ? 'Download & install' : 'Update',
        );
        await tester.ensureVisible(go.last);
        await tester.pump();
        await tester.tap(go.last);
        await settle(tester);
        downloader.progress!(10 * 1024 * 1024, 100 * 1024 * 1024);
        await tester.pump();
        final f = find.byType(LinearProgressIndicator);
        expect(tester.widget<LinearProgressIndicator>(f).value, 0.1);
        final theme = Theme.of(tester.element(f));
        final bar = theme.progressIndicatorTheme;
        expect(
          contrastRatio(
            bar.color ?? theme.colorScheme.primary,
            Color.alphaBlend(
              bar.linearTrackColor ?? theme.colorScheme.secondaryContainer,
              theme.colorScheme.surface,
            ),
          ),
          greaterThan(2),
        );
        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(seconds: 6));
      });
    }
  }

  group('the page', () {
    late _Installer installer;
    late _Downloader downloader;

    Future<void> openPage(
      WidgetTester tester, {
      List<ReleaseOption>? newer,
      bool allowed = true,
      String? refusal,
    }) async {
      installer = _Installer()
        ..allowed = allowed
        ..refusal = refusal;
      downloader = _Downloader();
      final context = await pumpPage(tester);
      showUpdateSheet(
        context,
        UpdateList(
          '2.13.0',
          newer ??
              [
                _option('v2.15.0', '- Newest thing\n\n$_bare'),
                _option('v2.14.0', '- Older thing'),
              ],
        ),
        installer: installer,
        downloader: downloader,
      );
      await settle(tester);
    }

    testWidgets('says the version, what you have and what is new, and keeps '
        'the rest a tap away', (tester) async {
      await openPage(tester);
      expect(find.text('Update'), findsNWidgets(2), reason: 'title, button');
      expect(find.text('v2.15.0'), findsOneWidget);
      expect(find.text('You have v2.13.0. 100 MB, 9 Jan'), findsOneWidget);
      expect(find.text('Newest thing'), findsOneWidget);
      expect(find.textContaining('Changelog'), findsNothing);
      expect(find.textContaining('https://'), findsNothing);

      await tester.tap(find.text('How it is checked'));
      await settle(tester);
      expect(find.text(UpdateService.assetUrlFor('v2.15.0')), findsOneWidget);
      expect(find.textContaining(kAppPackage), findsOneWidget);
      expect(find.text("It is signed with this app's key"), findsOneWidget);
      expect(
        find.text('It is newer than the installed version'),
        findsOneWidget,
      );
      expect(find.text('Release page'), findsOneWidget);
      expect(downloader.tags, isEmpty, reason: 'nothing before Update');
    });

    testWidgets('another version comes back as the one to update to', (
      tester,
    ) async {
      await openPage(tester);
      await tester.tap(find.text('Other versions'));
      await settle(tester);
      expect(find.text('v2.15.0').hitTestable(), findsNothing);
      await tester.tap(find.text('v2.14.0').hitTestable());
      await settle(tester);
      expect(find.text('Older thing'), findsOneWidget);
      expect(find.text('Newest thing'), findsNothing);
      await tester.tap(find.widgetWithText(LookButton, 'Update'));
      await settle(tester);
      expect(downloader.tags, ['v2.14.0']);
    });

    testWidgets('one version: no line for others, and no notes is said', (
      tester,
    ) async {
      await openPage(tester, newer: [_option('v2.14.0', _bare)]);
      expect(find.text('Other versions'), findsNothing);
      expect(find.text('This version came with no notes.'), findsOneWidget);
    });

    testWidgets('the button turns into the download, and Cancel ends it', (
      tester,
    ) async {
      await openPage(tester);
      final update = find.widgetWithText(LookButton, 'Update');
      await tester.tap(update);
      await tester.tap(update, warnIfMissed: false);
      await settle(tester);
      expect(downloader.tags, hasLength(1), reason: 'two taps, one download');
      downloader.progress!(25 * 1024 * 1024 + 200 * 1024, 100 * 1024 * 1024);
      await tester.pump();
      expect(find.text('25.2 of 100.0 MB'), findsOneWidget);
      expect(update, findsNothing);
      // No other version while one is on its way.
      expect(find.text('After this download'), findsOneWidget);
      await tester.tap(find.text('Other versions'));
      await settle(tester);
      expect(find.text('Update'), findsOneWidget, reason: 'the same page');

      await tester.tap(find.widgetWithText(LookButton, 'Cancel'));
      await settle(tester);
      expect(downloader.cancel!.cancelled, isTrue);
      expect(update, findsOneWidget);
      downloader.end.completeError(
        const UpdateDownloadException('Download cancelled.'),
      );
      await settle(tester);
      expect(find.text('Download cancelled.'), findsNothing);
      expect(installer.installs, 0);
    });

    testWidgets('a failure and the permission step show over notes scrolled '
        'down', (tester) async {
      final long = [
        _option(
          'v2.14.0',
          [for (var i = 0; i < 60; i++) '- Line $i'].join('\n'),
        ),
      ];
      Future<void> down() async {
        await tester.drag(find.byType(ListView), const Offset(0, -1500));
        await settle(tester);
        expect(find.text('v2.14.0').hitTestable(), findsNothing);
      }

      await openPage(tester, newer: long);
      await down();
      await tester.tap(find.widgetWithText(LookButton, 'Update'));
      await settle(tester);
      await tester.drag(find.byType(ListView), const Offset(0, -1500));
      downloader.end.completeError(
        const UpdateDownloadException('The connection dropped. Try again.'),
      );
      await settle(tester);
      expect(
        find.text('The connection dropped. Try again.').hitTestable(),
        findsOneWidget,
      );

      installer.allowed = false;
      await down();
      await tester.tap(find.widgetWithText(LookButton, 'Retry'));
      await settle(tester);
      expect(
        find.text('Android needs your OK first').hitTestable(),
        findsOneWidget,
      );
    });

    testWidgets('a failure stays on the page with Retry', (tester) async {
      await openPage(tester);
      await tester.tap(find.widgetWithText(LookButton, 'Update'));
      await settle(tester);
      downloader.end.completeError(
        const UpdateDownloadException(
          'The connection dropped. Try again.',
          resumable: true,
        ),
      );
      await settle(tester);
      expect(find.text('The connection dropped. Try again.'), findsOneWidget);
      await tester.tap(find.widgetWithText(LookButton, 'Retry'));
      await settle(tester);
      expect(downloader.tags, ['v2.15.0', 'v2.15.0']);
    });

    testWidgets('a refusal closes the page and says why, with the release '
        'page', (tester) async {
      const why = "This update is not signed with this app's key.";
      await openPage(tester, refusal: why);
      await tester.tap(find.widgetWithText(LookButton, 'Update'));
      await settle(tester);
      downloader.end.complete(File('x.apk'));
      await settle(tester);
      expect(installer.installs, 1);
      expect(find.byType(UpdateSheet), findsNothing);
      expect(find.text(why), findsOneWidget);
      expect(find.text('Release page'), findsOneWidget);
      await tester.pump(const Duration(seconds: 10));
    });

    testWidgets('without the permission it says what to turn on', (
      tester,
    ) async {
      await openPage(tester, allowed: false);
      await tester.tap(find.widgetWithText(LookButton, 'Update'));
      await settle(tester);
      expect(find.text('Android needs your OK first'), findsOneWidget);
      expect(downloader.tags, isEmpty);
      await tester.tap(find.widgetWithText(LookButton, 'Open settings'));
      expect(installer.opened, 1);
      // Another version can still be picked meanwhile.
      await tester.tap(find.text('Other versions'));
      await settle(tester);
      await tester.tap(find.text('v2.14.0').hitTestable());
      await settle(tester);
      expect(find.text('Older thing'), findsOneWidget);
      await tester.tap(find.widgetWithText(LookButton, 'Back'));
      await settle(tester);
      expect(find.widgetWithText(LookButton, 'Update'), findsOneWidget);
    });

    for (final (width, scale) in [(320.0, 1.3), (320.0, 2.0), (360.0, 2.0)]) {
      testWidgets('fits $width at text $scale, running or not', (tester) async {
        await openPage(tester);
        tester.view.physicalSize = Size(width, 640);
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.platformDispatcher.clearAllTestValues);
        await settle(tester);
        await tester.tap(find.widgetWithText(LookButton, 'Update'));
        await settle(tester);
        downloader.progress!(5 << 20, 100 << 20);
        await settle(tester);
        expect(find.widgetWithText(LookButton, 'Cancel'), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }
  });

  group('after an update', () {
    for (final look in AppLook.values) {
      testWidgets('${look.name}: a short message, and the notes behind it', (
        tester,
      ) async {
        SharedPreferences.setMockInitialValues({
          'look_v1': look.name,
          'update_installing_tag_v1': 'v2.14.0',
          // A check already ran today: no network in this test.
          'update_last_check_v1': DateTime.now().millisecondsSinceEpoch,
        });
        PackageInfo.setMockInitialValues(
          appName: 'Expense Tracker',
          packageName: kAppPackage,
          version: '2.14.0',
          buildNumber: '99',
          buildSignature: '',
        );
        final finance = FinanceProvider();
        await finance.load();
        final settings = SettingsProvider();
        await settings.load();
        await tester.pumpWidget(
          MultiProvider(
            providers: [
              ChangeNotifierProvider.value(value: finance),
              ChangeNotifierProvider.value(value: settings),
              Provider<DriveBackupService>(create: (_) => DriveBackupService()),
            ],
            child: MaterialApp(
              theme: appThemeFor(settings.theme, Brightness.light),
              home: const HomeScreen(),
            ),
          ),
        );
        await settle(tester);
        expect(find.text('Updated to v2.14.0'), findsOneWidget);
        expect(find.textContaining('Install unknown apps'), findsNothing);
        expect(settings.updateInstallingTag, isNull, reason: 'said once');
        await tester.tap(find.text("What's new"));
        await settle(tester);
        // No network in tests: the page says so and keeps its two ways on.
        expect(find.text("Couldn't load the notes."), findsOneWidget);
        expect(find.text('Release page'), findsOneWidget);
        expect(
          find.text(
            'You can turn off Install unknown apps for Expense Tracker again.',
          ),
          findsOneWidget,
        );
        expect(
          find.byType(BottomSheet),
          look == AppLook.classic ? findsOneWidget : findsNothing,
        );
        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(seconds: 11));
      });

      testWidgets('${look.name}: the notes, line by line, and the switch', (
        tester,
      ) async {
        final context = await pumpPage(tester, look: look);
        final installer = _Installer();
        showWhatsNew(
          context,
          'v2.14.0',
          installer: installer,
          service: UpdateService(
            clientFactory: () => MockClient(
              (_) async => http.Response(
                '{"body":"- One thing\\n- Another\\n\\n$_bare"}',
                200,
              ),
            ),
          ),
        );
        await settle(tester);
        final mark = look == AppLook.classic ? '• ' : '';
        expect(find.text('${mark}One thing'), findsOneWidget);
        expect(find.text('${mark}Another'), findsOneWidget);
        expect(find.textContaining('Changelog'), findsNothing);
        await tester.tap(
          find.text(
            look == AppLook.classic ? 'Settings' : 'Install unknown apps',
          ),
        );
        expect(installer.opened, 1);
      });
    }
  });
}
