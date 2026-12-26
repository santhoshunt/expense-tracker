import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:expense_tracker/look/layout_page.dart';
import 'package:expense_tracker/look/look_parts.dart';
import 'package:expense_tracker/look/look_theme.dart';
import 'package:expense_tracker/look/map_month.dart';
import 'package:expense_tracker/look/month_layout.dart';
import 'package:expense_tracker/models/account.dart';
import 'package:expense_tracker/models/emi_plan.dart';
import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/providers/settings_provider.dart';
import 'package:expense_tracker/screens/app_nav.dart';
import 'package:expense_tracker/screens/category_management.dart';
import 'package:expense_tracker/screens/classifiers_screen.dart';
import 'package:expense_tracker/screens/home_screen.dart';
import 'package:expense_tracker/screens/search_screen.dart';
import 'package:expense_tracker/screens/settings_screen.dart';
import 'package:expense_tracker/screens/transactions_screen.dart';
import 'package:expense_tracker/services/backup_crypto.dart';
import 'package:expense_tracker/services/drive_backup_service.dart';
import 'package:expense_tracker/services/import_health.dart';
import 'package:expense_tracker/services/launch_actions.dart';
import 'package:expense_tracker/utils/format.dart';
import 'package:expense_tracker/widgets/balance_gap_card.dart';
import 'package:expense_tracker/widgets/category_split_sheet.dart';
import 'package:expense_tracker/widgets/emi_plan_editor.dart';
import 'package:expense_tracker/widgets/export_sheet.dart';
import 'package:expense_tracker/widgets/import_health_banner.dart';
import 'package:expense_tracker/widgets/lock_gate.dart';
import 'package:expense_tracker/widgets/reminder_editor_dialog.dart';
import 'package:expense_tracker/widgets/tag_editor_dialog.dart';

import 'drive_backup_service_test.dart'
    show FakeDrive, FakeDriveAuth, fakeBackupFile;
import 'v280_test_utils.dart' show alert, bank;

/// The new look's Settings, categories, rules, import and backup. Each
/// action that changes data runs once in Classic and once in New over the
/// same ledger, and must store the same.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // The phone's own font: the test font's letters are twice as wide.
  setUpAll(() async {
    final artifacts = File(Platform.resolvedExecutable).parent.parent.parent;
    final loader = FontLoader('Roboto');
    for (final f in Directory('${artifacts.path}/material_fonts').listSync()) {
      if (f is File &&
          const {
            'roboto-regular.ttf',
            'roboto-medium.ttf',
            'roboto-bold.ttf',
          }.contains(f.uri.pathSegments.last.toLowerCase())) {
        loader.addFont(Future.value(ByteData.sublistView(f.readAsBytesSync())));
      }
    }
    await loader.load();
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    setCustomCategories(const []);
    setBuiltinOverrides(const {});
    LaunchActions.instance.resetForTest();
    appLocked.value = false;
  });
  tearDown(() {
    LaunchActions.instance.resetForTest();
    appLocked.value = true;
  });

  final now = DateTime.now();
  DateTime daysAgo(int d, [int h = 10]) =>
      DateTime(now.year, now.month, now.day - d, h);
  late FinanceProvider finance;
  late SettingsProvider settings;
  late FakeDrive drive;

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  const connected = <String, Object>{
    'drive_connected_email': 'owner@example.test',
    'drive_install_id': 'mine0001',
  };

  Future<void> pumpHome(
    WidgetTester tester, {
    AppLook look = AppLook.map,
    Map<String, Object> prefs = const {},
    Future<void> Function()? seed,
    Size size = const Size(390, 844),
  }) async {
    setCustomCategories(const []);
    setBuiltinOverrides(const {});
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    SharedPreferences.setMockInitialValues({'look_v1': look.name, ...prefs});
    finance = FinanceProvider();
    settings = SettingsProvider();
    drive = FakeDrive(
      files: [
        fakeBackupFile(
          'm0',
          DateTime.utc(now.year, 1, 2),
          install: 'mine0001',
          name: 'Demo Phone One',
          count: 31,
        ),
        fakeBackupFile(
          'o0',
          DateTime.utc(now.year, 1, 3),
          install: 'other002',
          name: 'Demo Phone Two',
          count: 12,
        ),
      ],
    );
    await finance.load();
    await settings.load();
    await seed?.call();
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: finance),
          ChangeNotifierProvider.value(value: settings),
          Provider<DriveBackupService>(
            create: (_) => DriveBackupService(
              auth: FakeDriveAuth(silent: ['tok-1']),
              httpClient: () => drive.client,
            ),
          ),
        ],
        child: Consumer<SettingsProvider>(
          builder: (_, s, _) => MaterialApp(
            theme: appThemeFor(s.theme, Brightness.light),
            darkTheme: appThemeFor(s.theme, Brightness.dark),
            themeMode: s.mode,
            navigatorObservers: [HoldTapsOnClose()],
            home: const HomeScreen(),
          ),
        ),
      ),
    );
    await settle(tester);
  }

  BuildContext home(WidgetTester tester) =>
      tester.element(find.byType(HomeScreen, skipOffstage: false));

  Future<void> reach(WidgetTester tester, Finder f) async {
    for (var i = 0; i < 40 && f.evaluate().isEmpty; i++) {
      await tester.drag(
        find.byType(Scrollable).hitTestable().last,
        const Offset(0, -250),
        warnIfMissed: false,
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
    await Scrollable.ensureVisible(tester.element(f.last), alignment: 0.5);
    await tester.pump(const Duration(milliseconds: 400));
  }

  Future<void> tap(WidgetTester tester, Finder f) async {
    await reach(tester, f);
    await tester.tap(f.last);
    await settle(tester);
  }

  Future<void> tapText(WidgetTester tester, String text) =>
      tap(tester, find.text(text));

  Future<void> menu(WidgetTester tester, String tooltip, String item) async {
    await tester.tap(find.byTooltip(tooltip));
    await settle(tester);
    await tester.tap(find.text(item).last);
    await settle(tester);
  }

  Future<void> save(WidgetTester tester) async {
    await tester.tap(find.byKey(const ValueKey('editor-save')));
    await settle(tester);
  }

  /// A block, so nothing awaits the page's own future.
  void show(WidgetTester tester, Widget page) {
    Navigator.of(
      home(tester),
    ).push(MaterialPageRoute<void>(builder: (_) => page));
  }

  Future<void> cockpit(WidgetTester tester, int tab) async {
    show(tester, ClassifiersScreen(initialTab: tab));
    await settle(tester);
  }

  Future<void> open(WidgetTester tester, void Function(BuildContext) go) async {
    go(home(tester));
    await settle(tester);
  }

  Finder button(String label) => find.widgetWithText(LookButton, label);

  /// A page of Settings, by its own line in either look.
  Future<void> setting(WidgetTester tester, String line) async {
    show(tester, const SettingsScreen());
    await settle(tester);
    await tapText(tester, line);
  }

  /// Everything stored, in words that are the same on two runs: ids in the
  /// order they come and no clock times.
  String stored() {
    final ids = <String, String>{};
    return jsonEncode([finance.exportData(), settings.toBackupMap()])
        .replaceAllMapped(
          RegExp(r'[a-z]+_\d{12,}(_\d+)?|"(g|manual:)?\d{13,}[-_.\d]*"'),
          (m) => ids.putIfAbsent(m[0]!, () => 'id${ids.length}'),
        )
        .replaceAll(RegExp(r'T\d\d:\d\d:\d\d(\.\d+)?Z?'), '')
        .replaceAll(RegExp(r'"exportedAt":"[^"]*"'), '');
  }

  /// Runs an action in Classic and in New over the same [seed]. Both change
  /// something, store the same, and with [undo] go back to how it was.
  void paired(
    String name, {
    Future<void> Function()? seed,
    required Future<void> Function(WidgetTester tester) classic,
    required Future<void> Function(WidgetTester tester) modern,
    String? says,
    bool undo = true,
    Map<String, Object> prefs = const {},
    String Function()? also,
  }) => testWidgets('Classic and New store the same: $name', (tester) async {
    final after = <String>[];
    String all() => '${stored()}${also?.call() ?? ''}';
    for (final look in [AppLook.classic, AppLook.map]) {
      await pumpHome(tester, look: look, seed: seed, prefs: prefs);
      final before = all();
      await (look == AppLook.classic ? classic : modern)(tester);
      expect(all(), isNot(before), reason: '$look changed nothing');
      after.add(all());
      if (says != null) expect(find.text(says), findsWidgets, reason: '$look');
      if (undo) {
        await tester.tap(find.text('Undo').last);
        await settle(tester);
        expect(all(), before, reason: 'Undo in $look');
      }
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 11));
    }
    expect(after[1], after[0]);
  });

  Future<void> spend(
    String payee,
    double amount, {
    String category = 'food',
    List<String> tags = const [],
    int ago = 1,
  }) => finance.addTransaction(
    type: TxType.expense,
    categoryId: category,
    amount: amount,
    note: payee,
    payee: payee,
    tags: tags,
    date: daysAgo(ago),
  );

  /// Payments read from bank alerts, the newest first, a day apart.
  Future<void> alerts(List<(String shop, double amount)> rows) =>
      finance.restoreTransactions([
        for (final (i, (shop, amount)) in rows.indexed)
          alert(
            'sms$i',
            amount,
            daysAgo(i + 1),
            body: 'Rs.$amount spent on A/c XX7351 at $shop',
          ),
      ]);

  group('rules', () {
    paired(
      'a rule deleted in its editor',
      seed: () => finance.addRule('amma', 'food'),
      says: 'Deleted rule "amma"',
      classic: (t) async {
        await cockpit(t, kCockpitTabRules);
        await tapText(t, 'contains "amma"');
        await menu(t, 'Rule actions', 'Delete rule');
      },
      modern: (t) async {
        await open(t, goCockpitRules);
        await tapText(t, 'amma');
        await menu(t, 'Rule actions', 'Delete rule');
      },
    );

    paired(
      'a new rule',
      undo: false,
      // What is used most leads the tiles.
      seed: () => spend('Test lunch', 200),
      classic: (t) async {
        showRuleDialog(home(t), patternSuggestion: 'test cafe');
        await settle(t);
        await tapText(t, 'Classify as');
        await tapText(t, 'Food & Dining');
        await save(t);
      },
      modern: (t) async {
        await open(t, goCockpitRules);
        await t.tap(button('Add'));
        await settle(t);
        await t.enterText(find.byType(TextField).first, 'test cafe');
        await t.pump();
        await t.tap(find.widgetWithText(FilledButton, 'Add').first);
        await settle(t);
        await t.tap(find.widgetWithText(LookBlock, 'Food'));
        await settle(t);
        await save(t);
      },
    );

    paired(
      'a new rule for spam',
      undo: false,
      classic: (t) async {
        showRuleDialog(home(t), patternSuggestion: 'test lottery');
        await settle(t);
        await tapText(t, 'Classify as');
        await tapText(t, 'Spam: never import');
        await save(t);
      },
      modern: (t) async {
        showRuleDialog(home(t), patternSuggestion: 'test lottery');
        await settle(t);
        await tapText(t, 'Spam, never import');
        await save(t);
      },
    );

    paired(
      'two rules merged',
      seed: () async {
        await finance.addRule('test one', 'food');
        await finance.addRule('test two', 'food');
      },
      classic: (t) async {
        await cockpit(t, kCockpitTabRules);
        await t.longPress(find.text('contains "test one"'));
        await settle(t);
        await tapText(t, 'contains "test two"');
        await tapText(t, 'Merge');
      },
      modern: (t) async {
        await open(t, goCockpitRules);
        await t.tap(button('Select'));
        await settle(t);
        await tapText(t, 'test one');
        expect(find.text('1 picked'), findsOneWidget);
        await tapText(t, 'test two');
        await t.tap(button('Merge'));
        await settle(t);
      },
    );

    paired(
      'built-in rules restored',
      seed: () =>
          finance.deleteRule(finance.rules.firstWhere((r) => r.isBuiltIn).id),
      classic: (t) async {
        await cockpit(t, kCockpitTabRules);
        await tapText(t, 'Restore built-in rules');
        await t.tap(find.widgetWithText(FilledButton, 'Restore'));
        await settle(t);
      },
      modern: (t) async {
        await open(t, goCockpitRules);
        await tapText(t, 'Built-in rules');
        await tapText(t, 'Restore built-in rules');
        await t.tap(find.widgetWithText(FilledButton, 'Restore'));
        await settle(t);
      },
    );

    paired(
      'an import rule added, held as spam',
      undo: false,
      classic: (t) async {
        await cockpit(t, kCockpitTabImport);
        await tapText(t, 'New import rule');
        await t.enterText(find.byType(TextField).last, 'test voucher');
        await t.pump();
        await tapText(t, 'Flag as spam');
        await t.tap(find.widgetWithText(FilledButton, 'Create'));
        await settle(t);
      },
      modern: (t) async {
        await open(t, goCockpitImport);
        await t.tap(button('Add'));
        await settle(t);
        await t.enterText(find.byType(TextField).last, 'test voucher');
        await t.pump();
        await tapText(t, 'Hold it as spam');
        await save(t);
      },
    );

    paired(
      'an import rule deleted',
      classic: (t) async {
        await cockpit(t, kCockpitTabImport);
        await tapText(t, 'contains "${finance.importRules.first.pattern}"');
        await t.tap(find.widgetWithText(TextButton, 'Delete'));
        await settle(t);
      },
      modern: (t) async {
        await open(t, goCockpitImport);
        await tap(t, find.text(finance.importRules.first.pattern).first);
        await menu(t, 'Rule actions', 'Delete rule');
      },
    );

    paired(
      'the ignored phrases put back',
      undo: false,
      seed: () => finance.deleteImportRule(finance.importRules.first.id),
      classic: (t) async {
        await cockpit(t, kCockpitTabImport);
        await tapText(t, 'Restore defaults');
        await t.tap(find.widgetWithText(FilledButton, 'Restore'));
        await settle(t);
      },
      modern: (t) async {
        await open(t, goCockpitImport);
        await tapText(t, 'Restore defaults');
        await t.tap(find.widgetWithText(FilledButton, 'Restore'));
        await settle(t);
      },
    );

    Future<void> addSender(WidgetTester t) async {
      await t.enterText(find.byType(TextField).last, 'ad-zqxbnk-s');
      await t.pump();
      await t.tap(find.widgetWithText(FilledButton, 'Add'));
      await settle(t);
    }

    paired(
      'a bank sender added',
      undo: false,
      classic: (t) async {
        await cockpit(t, kCockpitTabImport);
        await tapText(t, 'Add bank sender');
        await addSender(t);
      },
      modern: (t) async {
        await open(t, openBankSenders);
        await t.tap(button('Add a sender'));
        await settle(t);
        await addSender(t);
        expect(find.text('ZQXBNK'), findsOneWidget);
      },
    );

    paired(
      'a bank sender removed',
      seed: () => finance.chooseSender('ZQXBNK', bank: true),
      classic: (t) async {
        await cockpit(t, kCockpitTabImport);
        await reach(t, find.text('ZQXBNK'));
        await tap(t, find.byTooltip('Remove'));
      },
      modern: (t) async {
        await open(t, openBankSenders);
        await t.tap(button('Remove'));
        await settle(t);
      },
    );

    testWidgets('a second fast tap on Remove takes one sender', (tester) async {
      await pumpHome(
        tester,
        seed: () async {
          for (final code in ['ZQXBNK', 'ZQYBNK', 'ZQZBNK']) {
            await finance.chooseSender(code, bank: true);
          }
        },
      );
      await open(tester, openBankSenders);
      final at = tester.getCenter(button('Remove').first);
      await tester.tapAt(at);
      await tester.pump(const Duration(milliseconds: 120));
      await tester.tapAt(at);
      await settle(tester);
      expect(bankSenderRules(finance), hasLength(2));
      await tester.pump(const Duration(seconds: 6));
    });

    testWidgets('Would change lists the very payments the save then changes', (
      tester,
    ) async {
      late String byHand;
      await pumpHome(
        tester,
        size: const Size(390, 2400),
        seed: () async {
          // Four alerts of the words, one of them filed by hand, one more
          // that a rule above wins, one typed in, one of other words.
          await alerts([
            for (var i = 0; i < 4; i++) ('ZEPHYR HALL', 210.0 + i),
            ('ZEPHYR HALL CLUB', 777),
            ('MOSSY LANE', 60),
          ]);
          await spend('Zephyr hall', 45);
          byHand = finance.transactions.firstWhere((t) => t.amount == 211).id;
          await finance.setCategoryForMany({byHand}, 'education');
          await finance.addRule('hall club', 'entertainment');
        },
      );
      showRuleDialog(home(tester), patternSuggestion: 'zephyr hall');
      await settle(tester);
      await tester.tap(find.widgetWithText(LookBlock, 'Food'));
      await settle(tester);
      final before = {for (final t in finance.transactions) t.id: t.categoryId};
      final would = find.byKey(const ValueKey('rule-would-change'));
      final said = tester
          .widget<LookHeading>(
            find.descendant(of: would, matching: find.byType(LookHeading)),
          )
          .trailing;
      final listed = tester
          .widgetList<LookLine>(
            find.descendant(of: would, matching: find.byType(LookLine)),
          )
          .map((l) => l.sub.split(', ').take(2).join(', '))
          .toList();
      await save(tester);
      final changed = [
        for (final t in finance.transactions)
          if (t.categoryId != before[t.id]) t,
      ];
      expect(changed, isNotEmpty);
      expect(changed.map((t) => t.id), isNot(contains(byHand)));
      expect(
        said,
        '${changed.length} payment${changed.length == 1 ? '' : 's'}',
      );
      expect(
        listed,
        unorderedEquals(changed.map((t) => fmtDateCompact(t.date))),
      );
      await tester.pump(const Duration(seconds: 6));
    });

    testWidgets('Would change counts what other rules move, says when it is '
        'counting, and follows the payments', (tester) async {
      await pumpHome(
        tester,
        size: const Size(390, 2400),
        // In no category of theirs yet: a save puts both where rules say.
        seed: () async {
          await finance.addRule('mossy', 'health');
          await alerts([('ZEPHYR HALL', 210), ('MOSSY LANE', 60)]);
        },
      );
      String said() => tester
          .widget<LookHeading>(
            find.descendant(
              of: find.byKey(const ValueKey('rule-would-change')),
              matching: find.byType(LookHeading),
            ),
          )
          .trailing;
      showRuleDialog(
        home(tester),
        patternSuggestion: 'nothing like it',
        categorySuggestion: 'food',
      );
      await settle(tester);
      expect(said(), '1 payment', reason: 'the other rule\'s');
      expect(find.textContaining('Another rule changes'), findsOneWidget);

      await tester.enterText(
        find.widgetWithText(TextField, 'Add a word…'),
        'zephyr',
      );
      await tester.pump();
      expect(said(), 'Counting…', reason: 'not the old number');
      await tester.pump(const Duration(milliseconds: 200));
      expect(said(), 'Counting…');
      await settle(tester);
      expect(said(), '2 payments');
      expect(
        find.textContaining('Another rule changes 1 of them.'),
        findsOneWidget,
      );

      await finance.restoreTransactions([
        alert('late', 99, daysAgo(3), body: 'Rs.99 spent at ZEPHYR'),
      ]);
      await tester.pump();
      expect(said(), 'Counting…');
      await settle(tester);
      expect(said(), '3 payments');

      final before = {for (final t in finance.transactions) t.id: t.categoryId};
      await save(tester);
      expect(
        finance.transactions.where((t) => t.categoryId != before[t.id]),
        hasLength(3),
      );
      await tester.pump(const Duration(seconds: 6));
    });

    testWidgets('Needs a look shows only the rules with no payments', (
      tester,
    ) async {
      await pumpHome(
        tester,
        seed: () async {
          await finance.addRule('test old', 'health');
          await finance.addRule('zephyr hall', 'food');
          await finance.addRule('test new', 'food');
          await alerts([('ZEPHYR HALL', 210)]);
        },
      );
      await open(tester, goCockpitRules);
      double at(String rule) => tester.getTopLeft(find.text(rule)).dy;
      expect(at('test new'), lessThan(at('zephyr hall')));
      expect(at('zephyr hall'), lessThan(at('test old')));
      await tester.tap(find.widgetWithText(LookChip, 'Needs a look, 2'));
      await settle(tester);
      expect(find.text('zephyr hall'), findsNothing);
      expect(at('test new'), lessThan(at('test old')));
      await tester.tap(find.widgetWithText(LookChip, 'All'));
      await settle(tester);
      expect(find.text('zephyr hall'), findsOneWidget);
    });

    Future<void> withTags() async {
      await alerts([('ZEPHYR HALL', 210)]);
      await finance.addRule('zephyr hall', 'food', tags: ['Office']);
    }

    Future<void> addPayee(WidgetTester t) async {
      await tap(t, find.byKey(const ValueKey('rule-payee')));
      await t.enterText(find.byKey(const ValueKey('rule-payee')), 'The Hall');
      await t.pump();
      await save(t);
    }

    paired(
      'a rule that also sets Paid to and a tag',
      seed: withTags,
      classic: (t) async {
        await cockpit(t, kCockpitTabRules);
        await tapText(t, 'contains "zephyr hall"');
        await addPayee(t);
      },
      modern: (t) async {
        await open(t, goCockpitRules);
        await tapText(t, 'zephyr hall');
        await addPayee(t);
      },
    );
  });

  group('several payments', () {
    Future<void> two() async {
      await spend('Test cafe', 250, tags: ['Goa trip']);
      await spend('Test shop', 90, ago: 2);
    }

    /// Selects both rows and opens what [classic] or [modern] is called.
    Future<void> pick(
      WidgetTester t, {
      required String classic,
      required String modern,
    }) async {
      if (settings.look == AppLook.classic) {
        show(t, const Scaffold(body: TransactionsScreen()));
        await settle(t);
        await t.longPress(find.textContaining('Test cafe').hitTestable());
        await settle(t);
        await t.tap(find.textContaining('Test shop').hitTestable());
        await settle(t);
        await t.tap(find.byTooltip('More actions'));
        await settle(t);
        await t.tap(find.byKey(ValueKey('bulk-more-$classic')));
        await settle(t);
        return;
      }
      await open(t, goAllTransactions);
      await t.tap(find.text('Select').hitTestable());
      await settle(t);
      for (final row in ['Test cafe', 'Test shop']) {
        await t.tap(find.text(row).hitTestable());
        await settle(t);
      }
      if (modern == 'Tag') {
        await t.tap(button('Tag'));
      } else {
        await t.tap(button('More'));
        await settle(t);
        await tapText(t, modern);
      }
      await settle(t);
      expect(find.byType(BottomSheet), findsNothing);
    }

    void both(
      String name, {
      required String classic,
      required String modern,
      required Future<void> Function(WidgetTester) act,
    }) {
      Future<void> run(WidgetTester t) async {
        await pick(t, classic: classic, modern: modern);
        await act(t);
      }

      paired(name, seed: two, classic: run, modern: run);
    }

    both(
      'two payments given one date',
      classic: 'date-time',
      modern: 'Change date and time',
      act: save,
    );
    both(
      'two payments tagged, and a tag taken off',
      classic: 'tags',
      modern: 'Tag',
      act: (t) async {
        await t.enterText(find.widgetWithText(TextField, 'Tags'), 'Work,');
        await t.pump();
        await t.tap(
          find
              .descendant(
                of: find.byWidgetPredicate(
                  (w) => w is LookChip || w is FilterChip,
                ),
                matching: find.text('# Goa trip'),
              )
              .hitTestable(),
        );
        await settle(t);
        await save(t);
        expect(finance.transactions.map((t) => t.tags), everyElement(['Work']));
      },
    );
    both(
      'two merchants marked quarterly',
      classic: 'subscription',
      modern: 'Mark as subscription',
      act: (t) async {
        await t.tap(find.text('Quarterly'));
        await settle(t);
        await save(t);
      },
    );

    Future<void> countIn(WidgetTester t) async {
      if (settings.look == AppLook.map) {
        await pick(t, classic: '', modern: 'Count in another month');
      } else {
        show(t, const Scaffold(body: TransactionsScreen()));
        await settle(t);
        await t.longPress(find.textContaining('Test cafe').hitTestable());
        await settle(t);
        await t.tap(find.textContaining('Test shop').hitTestable());
        await settle(t);
        await t.tap(find.byTooltip('Count in another date'));
        await settle(t);
      }
      await save(t);
    }

    paired(
      'two payments counted in the next month',
      seed: two,
      classic: countIn,
      modern: countIn,
    );

    Future<void> split(WidgetTester t) async {
      showCategorySplitSheet(
        home(t),
        finance.transactions.firstWhere((t) => t.amount == 250),
      );
      await settle(t);
      await t.tap(find.text('Category').last);
      await settle(t);
      await tapText(t, 'Transport');
      Finder amount() => find.widgetWithText(TextFormField, 'Amount');
      await t.enterText(amount().first, '100');
      await t.enterText(amount().last, '150');
      await t.pump();
      await save(t);
      expect(finance.transactions, hasLength(3));
    }

    paired(
      'a payment split by category',
      seed: two,
      classic: split,
      modern: split,
    );
  });

  group('a payment the bank knows of', () {
    /// The bank's balance says ₹340 more went out between the two.
    Future<void> gap() async {
      await finance.restoreTransactions([
        alert('a', 500, daysAgo(4), bal: 9500),
        alert('b', 100, daysAgo(2), bal: 9060),
      ]);
      expect(finance.balanceGaps(ignored: settings.ignoredGaps), hasLength(1));
    }

    final prefs = {
      'accounts_v1': jsonEncode([bank().toJson()]),
    };

    paired(
      'left out, then ignored',
      seed: gap,
      prefs: prefs,
      also: () => '${settings.ignoredGaps}',
      classic: (t) async {
        showGapsSheet(home(t));
        await settle(t);
        await tapText(t, 'Ignore');
      },
      modern: (t) async {
        showGapsSheet(home(t));
        await settle(t);
        await tapText(t, 'Ignore');
      },
    );

    testWidgets('is added from the page, and Undo takes it back', (
      tester,
    ) async {
      await pumpHome(tester, seed: gap, prefs: prefs);
      showGapsSheet(home(tester));
      await settle(tester);
      await tapText(tester, 'Add it');
      await tester.tap(button('Save'));
      await settle(tester);
      final added = finance.transactions.singleWhere((t) => t.amount == 340);
      expect(added.type, TxType.expense);
      expect(finance.accountForKey(added.acctKey)?.id, 'b1');
      expect(find.text('Nothing left to check.'), findsOneWidget);
      await tester.tap(find.text('Undo').last);
      await settle(tester);
      expect(finance.transactions.where((t) => t.amount == 340), isEmpty);
      await tester.pump(const Duration(seconds: 6));
    });
  });

  group('categories, groups and tags', () {
    Future<void> pets() async {
      final id = await finance.addCategory(
        label: 'Pets',
        type: TxType.expense,
        icon: Icons.pets,
        color: Colors.teal,
      );
      await finance.addRule('petshop', id);
      await spend('Test vet', 450, category: id);
    }

    paired(
      'a new category',
      undo: false,
      classic: (t) async {
        showCategoryDialog(home(t));
        await settle(t);
        await t.enterText(find.byType(TextField).first, 'Garden');
        await t.pump();
        await save(t);
      },
      modern: (t) async {
        await open(t, goCockpitCategories);
        await t.tap(button('Add'));
        await settle(t);
        await t.enterText(find.byType(TextField).first, 'Garden');
        await t.pump();
        await save(t);
      },
    );

    paired(
      'a category renamed',
      undo: false,
      seed: pets,
      classic: (t) async {
        await cockpit(t, kCockpitTabCategories);
        await tapText(t, 'Pets');
        await t.enterText(find.byType(TextField).last, 'Animals');
        await t.pump();
        await save(t);
      },
      modern: (t) async {
        await open(t, goCockpitCategories);
        await tapText(t, 'Pets');
        await t.enterText(find.byType(TextField).last, 'Animals');
        await t.pump();
        await save(t);
      },
    );

    Future<void> deletePets(WidgetTester t) async {
      await tapText(t, 'Pets');
      await menu(t, 'Category actions', 'Delete category');
      expect(find.text('Delete "Pets"?'), findsOneWidget);
      await t.tap(find.widgetWithText(FilledButton, 'Delete'));
      await settle(t);
    }

    paired(
      'a category deleted, its payments moved',
      seed: pets,
      classic: (t) async {
        await cockpit(t, kCockpitTabCategories);
        await deletePets(t);
      },
      modern: (t) async {
        await open(t, goCockpitCategories);
        await deletePets(t);
      },
    );

    paired(
      'a new group',
      undo: false,
      classic: (t) async {
        await cockpit(t, kCockpitTabGroups);
        await tapText(t, 'New group');
        await t.enterText(find.byType(TextField).last, 'Fun');
        await t.pump();
        await t.tap(find.widgetWithText(FilledButton, 'Create'));
        await settle(t);
      },
      modern: (t) async {
        await open(t, goCockpitGroups);
        await t.tap(button('Add'));
        await settle(t);
        await t.enterText(find.byType(TextField).last, 'Fun');
        await t.pump();
        await save(t);
      },
    );

    paired(
      'a group deleted',
      says: 'Deleted group "Wants"',
      classic: (t) async {
        await cockpit(t, kCockpitTabGroups);
        await tapText(t, 'Wants');
        await t.tap(find.widgetWithText(TextButton, 'Delete'));
        await settle(t);
      },
      modern: (t) async {
        await open(t, goCockpitGroups);
        await tapText(t, 'Wants');
        await menu(t, 'Group actions', 'Delete group');
      },
    );

    Future<void> goa() => spend('Test lunch', 200, tags: ['Goa trip']);

    paired(
      'a new tag',
      undo: false,
      classic: (t) async {
        showNewTagDialog(home(t));
        await settle(t);
        await t.enterText(find.byType(TextField).last, 'Wedding');
        await t.pump();
        await t.tap(find.widgetWithText(FilledButton, 'Save'));
        await settle(t);
      },
      modern: (t) async {
        await open(t, goCockpitTags);
        await t.tap(button('Add'));
        await settle(t);
        await t.enterText(find.byType(TextField).last, 'Wedding');
        await t.pump();
        await save(t);
      },
    );

    paired(
      'a tag renamed',
      seed: goa,
      classic: (t) async {
        showTagEditor(home(t), 'Goa trip');
        await settle(t);
        await t.enterText(find.byType(TextField).last, 'Beach');
        await t.pump();
        await t.tap(find.widgetWithText(FilledButton, 'Save'));
        await settle(t);
      },
      modern: (t) async {
        await open(t, goCockpitTags);
        await tapText(t, 'Goa trip');
        await t.enterText(find.byType(TextField).last, 'Beach');
        await t.pump();
        await save(t);
      },
    );

    Future<void> twoTags() async {
      await goa();
      await spend('Test shop', 90, tags: ['Beach']);
    }

    paired(
      'a tag merged into another by its name',
      seed: twoTags,
      classic: (t) async {
        showTagEditor(home(t), 'Goa trip');
        await settle(t);
        await t.enterText(find.byType(TextField).last, 'Beach');
        await t.pump();
        await t.tap(find.widgetWithText(FilledButton, 'Merge'));
        await settle(t);
      },
      modern: (t) async {
        await open(t, goCockpitTags);
        await tapText(t, 'Goa trip');
        await t.enterText(find.byType(TextField).last, 'Beach');
        await t.pump();
        expect(button('Merge'), findsOneWidget);
        await save(t);
      },
    );

    Future<void> renamed() => finance.overrideBuiltinCategory(
      id: 'food',
      label: 'Eating',
      icon: categoryById('food').icon,
      color: categoryById('food').color,
    );

    Future<void> reset(WidgetTester t) async {
      showCategoryDialog(home(t), existing: categoryById('food'));
      await settle(t);
      await menu(t, 'Category actions', 'Reset to built-in');
      await t.tap(find.widgetWithText(FilledButton, 'Reset'));
      await settle(t);
      expect(categoryById('food').label, 'Food & Dining');
    }

    paired(
      'a built-in category reset',
      undo: false,
      seed: renamed,
      classic: reset,
      modern: reset,
    );

    paired(
      'a tag deleted',
      seed: goa,
      classic: (t) async {
        showTagEditor(home(t), 'Goa trip');
        await settle(t);
        await t.tap(find.text('Delete'));
        await settle(t);
      },
      modern: (t) async {
        await open(t, goCockpitTags);
        await tapText(t, 'Goa trip');
        await menu(t, 'Tag actions', 'Delete tag');
      },
    );
  });

  group('settings', () {
    paired(
      'the dark theme and the year',
      undo: false,
      classic: (t) async {
        await setting(t, 'Appearance');
        await tapText(t, 'Dark');
        await tapText(t, 'Nord');
        await tapText(t, 'April');
      },
      modern: (t) async {
        await setting(t, 'Appearance');
        await tapText(t, 'Dark');
        await tapText(t, 'Nord');
        await tapText(t, 'April');
      },
    );

    paired(
      'hidden income',
      undo: false,
      classic: (t) async {
        await setting(t, 'Privacy');
        await tapText(t, 'Hide income');
      },
      modern: (t) async {
        await setting(t, 'Privacy');
        await tapText(t, 'Hide income');
      },
    );

    paired(
      'ATM withdrawals moved to Cash',
      undo: false,
      classic: (t) async {
        await setting(t, 'SMS import');
        await tapText(t, 'Move ATM withdrawals to Cash');
      },
      modern: (t) async {
        await open(t, openSmsSettings);
        await tapText(t, 'Move ATM withdrawals to Cash');
      },
    );

    paired(
      'bank SMS read daily',
      undo: false,
      also: () => settings.autoImport.name,
      classic: (t) async {
        await setting(t, 'SMS import');
        await tapText(t, 'Daily');
      },
      modern: (t) async {
        await open(t, openSmsSettings);
        await tapText(t, 'Daily');
      },
    );

    paired(
      'no alert at 90% of a budget',
      undo: false,
      prefs: const {'monthly_budget_v1': 5000.0},
      classic: (t) async {
        await open(t, goNotificationSettings);
        await tapText(t, 'At 90% of budget');
      },
      modern: (t) async {
        await open(t, goNotificationSettings);
        await tapText(t, 'At 90%');
      },
    );

    testWidgets('the passphrase page turns protection on, and the switch off '
        'again', (tester) async {
      BackupPassphrase.iterations = 1000;
      addTearDown(() => BackupPassphrase.iterations = kBackupKdfIterations);
      Future<void> until(bool on) async {
        for (var i = 0; i < 100 && await BackupPassphrase.isOn() != on; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 30)),
          );
          await tester.pump();
        }
        await settle(tester);
      }

      await pumpHome(tester);
      await open(tester, openBackupAndData);
      await tapText(tester, 'Protect with a passphrase');
      expect(find.text('Set a backup passphrase'), findsOneWidget);
      await tester.enterText(
        find.byKey(const ValueKey('passphrase-first')),
        'tidal harbour 52',
      );
      await tester.enterText(
        find.byKey(const ValueKey('passphrase-second')),
        'tidal harbour 53',
      );
      await tester.pump();
      expect(tester.widget<LookButton>(button('Set')).onTap, isNull);
      await tester.enterText(
        find.byKey(const ValueKey('passphrase-second')),
        'tidal harbour 52',
      );
      await tester.pump();
      await tester.tap(button('Set'));
      await until(true);
      expect(await BackupPassphrase.isOn(), isTrue);
      expect(find.text('Set a backup passphrase'), findsNothing);
      await tapText(tester, 'Protect with a passphrase');
      // Classic asks before it stops protecting.
      final ask = find.byType(AlertDialog);
      if (ask.evaluate().isNotEmpty) {
        await tester.tap(
          find.descendant(of: ask, matching: find.byType(FilledButton)),
        );
      }
      await until(false);
      expect(await BackupPassphrase.isOn(), isFalse);
      await tester.pump(const Duration(seconds: 6));
    });

    for (final (old, name) in [
      ('Payments to check', 'Payments to check'),
      ('Unusual spending alerts', 'Spending is unusual'),
      ('Subscription price rises', 'A subscription costs more'),
      ('Weekly digest', 'The week is over'),
      ('Payment reminders', 'A bill is due'),
      ('Hide details in notifications', 'Hide details'),
    ]) {
      paired(
        '"$name" switched',
        undo: false,
        also: () =>
            '${[settings.importChecks, settings.unusualAlerts, settings.priceRiseAlerts, settings.weeklyDigest, settings.upcomingReminders, settings.hideNotificationDetails]}',
        classic: (t) async {
          await open(t, goNotificationSettings);
          await tapText(t, old);
        },
        modern: (t) async {
          await open(t, goNotificationSettings);
          await tapText(t, name);
        },
      );
    }

    paired(
      'the Drive schedule',
      undo: false,
      prefs: connected,
      seed: () async => _freq = null,
      also: () => '$_freq',
      classic: (t) async {
        await open(t, openBackupAndData);
        await tapText(t, 'Weekly');
        await _readFreq();
      },
      modern: (t) async {
        await open(t, openBackupAndData);
        await tapText(t, 'Weekly');
        await _readFreq();
      },
    );

    paired(
      'Delete all data, with the box ticked',
      undo: false,
      seed: () async {
        await spend('Test lunch', 200);
        await finance.addRule('test cafe', 'food');
      },
      classic: (t) async {
        await open(t, openBackupAndData);
        await tapText(t, 'Delete all data');
        await t.tap(find.byType(CheckboxListTile));
        await settle(t);
        await t.tap(find.text('Delete everything'));
        await settle(t);
        expect(finance.transactions, isEmpty);
      },
      modern: (t) async {
        await open(t, openBackupAndData);
        await tapText(t, 'Delete all data');
        expect(find.text('Delete all data?'), findsOneWidget);
        await t.tap(find.byType(CheckboxListTile));
        await settle(t);
        await t.tap(find.text('Delete everything'));
        await settle(t);
        expect(finance.transactions, isEmpty);
      },
    );

    Future<void> restore(
      WidgetTester t, {
      required bool replace,
      required Future<void> Function() ask,
    }) async {
      final other = FinanceProvider();
      await other.load();
      final backup = finance.exportData();
      backup['transactions'] = [
        for (final m in backup['transactions'] as List)
          {...(m as Map).cast<String, dynamic>(), 'id': 'tx_restored'},
      ];
      drive.media['m0'] = gzip.encode(utf8.encode(jsonEncode(backup)));
      await open(t, openBackupAndData);
      await ask();
      for (var i = 0; i < 20; i++) {
        await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)),
        );
        await t.pump(const Duration(milliseconds: 50));
      }
      expect(find.text('Choose a backup'), findsOneWidget);
      await tapText(t, 'This phone');
      for (var i = 0; i < 20; i++) {
        await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)),
        );
        await t.pump(const Duration(milliseconds: 50));
      }
      expect(finance.transactions, hasLength(replace ? 1 : 2));
    }

    for (final replace in [false, true]) {
      paired(
        'a Drive backup ${replace ? 'in place of' : 'merged into'} what is here',
        undo: false,
        prefs: connected,
        seed: () => spend('Test lunch', 200),
        classic: (t) => restore(
          t,
          replace: replace,
          ask: () async {
            await tapText(t, 'Import…');
            await tapText(t, 'From Google Drive');
            if (replace) await tapText(t, 'Replace');
            await save(t);
          },
        ),
        modern: (t) => restore(
          t,
          replace: replace,
          ask: () async {
            await tapText(t, 'Restore a backup');
            if (replace) await tapText(t, 'Replace');
            await t.tap(
              replace ? find.text('Replace and import') : button('Import'),
            );
            await settle(t);
          },
        ),
      );
    }

    testWidgets('another phone\'s backups go only after the question', (
      tester,
    ) async {
      await pumpHome(tester, prefs: connected);
      await open(tester, openBackupAndData);
      await tapText(tester, 'Restore a backup');
      await tester.tap(button('Import'));
      for (var i = 0; i < 10; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)),
        );
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(button('Delete'), findsOneWidget, reason: 'never this phone\'s');
      await tester.tap(button('Delete'));
      await settle(tester);
      expect(find.text('Delete 1 backup from Demo Phone Two?'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await settle(tester);
      expect(drive.deleted, isEmpty);
      await tester.tap(button('Delete'));
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('drive-group-delete')));
      for (var i = 0; i < 20; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)),
        );
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(drive.deleted, ['o0']);
      expect(find.text('Demo Phone Two'), findsNothing);
      await tester.pump(const Duration(seconds: 6));
    });

    for (final answer in ['Not a bank', 'Import from ZQXBNK']) {
      paired(
        'an unknown sender, $answer',
        undo: answer == 'Not a bank',
        seed: () => ImportHealth.recordUnreadable([
          for (final d in [3, 2, 1])
            (
              sender: 'AD-ZQXBNK-S',
              body: 'Txn of INR 75.00 done via ZQX card 4417 ref 1234',
              date: daysAgo(d),
              droppedButDone: false,
              unknownSender: true,
            ),
        ], now: now),
        classic: (t) async {
          show(
            t,
            const Scaffold(
              body: SingleChildScrollView(child: ImportHealthBanner()),
            ),
          );
          await settle(t);
          await tapText(t, answer);
        },
        modern: (t) async {
          await open(t, openSmsSettings);
          await tapText(t, answer);
        },
      );
    }
  });

  group('a bill of your own', () {
    Future<void> rent() => finance.addReminder(
      name: 'Test rent',
      dayOfMonth: now.day,
      expectedAmount: 500,
      categoryId: 'bills',
      anchorMonth: now.month,
    );
    Future<void> act(WidgetTester t, String action) async {
      showReminderActions(
        home(t),
        finance.reminders.single,
        DateTime(now.year, now.month, now.day),
      );
      await settle(t);
      await t.tap(find.text(action));
      await settle(t);
    }

    for (final action in ['Mark paid', 'Delete']) {
      paired(
        '$action from its actions',
        seed: rent,
        classic: (t) => act(t, action),
        modern: (t) => act(t, action),
      );
    }

    paired(
      'Add it now from its actions',
      seed: () => finance.addReminder(
        name: 'Test rent',
        dayOfMonth: now.day,
        expectedAmount: 500,
        categoryId: 'bills',
        anchorMonth: now.month,
        autoAdd: true,
      ),
      classic: (t) => act(t, 'Add it now'),
      modern: (t) => act(t, 'Add it now'),
    );

    testWidgets('waits for an earlier one still owed', (tester) async {
      await pumpHome(tester, seed: rent);
      showReminderActions(
        home(tester),
        finance.reminders.single,
        DateTime(now.year, now.month + 1, now.day),
        earlierOwed: DateTime(now.year, now.month, now.day),
      );
      await settle(tester);
      await tester.tap(find.text('Mark paid'));
      await settle(tester);
      expect(finance.reminders.single.lastPaidMonth, isNull);
      expect(find.byType(LookPage), findsOneWidget);
    });
  });

  group('the Month page\'s parts', () {
    testWidgets('a switch, the arrows and Reset store and keep', (
      tester,
    ) async {
      await pumpHome(tester);
      final classicLayout = jsonEncode(settings.toBackupMap());
      await open(tester, openMonthLayout);
      await tapText(tester, 'Top names');
      expect(settings.monthPartHidden(MonthPart.topNames), isTrue);
      expect(
        settings.monthParts(MonthPartPage.month),
        isNot(contains(MonthPart.topNames)),
      );
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      await settle(tester);
      await tap(tester, find.byTooltip('Move By category up'));
      expect(settings.monthPartOrder(MonthPartPage.month).take(2), [
        MonthPart.byCategory,
        MonthPart.dayByDay,
      ]);
      // Kept, on this phone only.
      final again = SettingsProvider();
      await again.load();
      expect(again.monthPartHidden(MonthPart.topNames), isTrue);
      expect(
        again.monthPartOrder(MonthPartPage.month).first,
        MonthPart.byCategory,
      );
      expect(jsonEncode(settings.toBackupMap()), classicLayout);

      await tester.tap(button('Reset'));
      await settle(tester);
      await tester.tap(find.widgetWithText(FilledButton, 'Reset'));
      await settle(tester);
      expect(
        settings.monthParts(MonthPartPage.month),
        MonthPart.of(MonthPartPage.month),
      );
    });

    testWidgets('holding and dragging moves a part', (tester) async {
      await pumpHome(tester);
      await open(tester, openMonthLayout);
      final from = tester.getCenter(find.text('Day by day'));
      final gesture = await tester.startGesture(from);
      await tester.pump(const Duration(milliseconds: 700));
      await gesture.moveBy(const Offset(0, 40));
      await tester.pump(const Duration(milliseconds: 100));
      await gesture.moveBy(const Offset(0, 40));
      await tester.pump(const Duration(milliseconds: 300));
      await gesture.up();
      await settle(tester);
      expect(
        settings.monthPartOrder(MonthPartPage.month).first,
        MonthPart.byCategory,
      );
    });

    testWidgets('a part of another page is shown or hidden, never moved', (
      tester,
    ) async {
      await pumpHome(tester, size: const Size(390, 1600));
      await open(tester, openMonthLayout);
      const years = 'This year vs last year';
      final handles = find.byIcon(Icons.drag_indicator);
      expect(handles, findsNWidgets(MonthPart.values.length - 1));
      final row = tester.getCenter(find.text(years)).dy;
      expect([
        for (final e in handles.evaluate())
          tester
              .getRect(find.byElementPredicate((x) => x == e))
              .inflate(12)
              .contains(Offset(28, row)),
      ], everyElement(isFalse));
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      await settle(tester);
      expect(find.byTooltip('Move $years up'), findsNothing);
      tester.platformDispatcher.textScaleFactorTestValue = 1;
      await settle(tester);
      await tapText(tester, years);
      expect(settings.monthPartHidden(MonthPart.years), isTrue);
    });
  });

  group('help and words', () {
    final classicWord = find.textContaining(RegExp('[Tt]ransaction'));

    testWidgets('each export says what leaves the app readable', (
      tester,
    ) async {
      await pumpHome(tester, size: const Size(390, 1600));
      showExportSheet(home(tester));
      await settle(tester);
      expect(find.textContaining('opens only with the passphrase'), findsOne);
      expect(find.textContaining('waiting for review'), findsOne);
      await tapText(tester, 'Spreadsheet (CSV)');
      expect(find.textContaining('does not cover a spreadsheet'), findsOne);
      await tapText(tester, 'PDF report');
      expect(find.textContaining('does not cover a PDF'), findsOne);
      expect(
        find.textContaining('income totals even with Hide income on'),
        findsOne,
      );
    });

    testWidgets('Classic\'s help stands beside each setting', (tester) async {
      await pumpHome(
        tester,
        prefs: {...connected, 'monthly_budget_v1': 5000.0},
        size: const Size(390, 2400),
      );
      await open(tester, openBackupAndData);
      expect(find.textContaining('nothing is uploaded on schedule'), findsOne);
      expect(find.textContaining('Third-party access'), findsOne);
      Navigator.of(home(tester)).pop();
      await settle(tester);
      await open(tester, goNotificationSettings);
      expect(find.textContaining('This week in the map'), findsOne);
      await tapText(tester, 'What counts as usual');
      expect(find.textContaining('up to 6 whole months'), findsOne);
      expect(find.textContaining('needs 2 whole months'), findsOne);
      Navigator.of(home(tester)).pop();
      await settle(tester);
      await open(tester, goCockpitRules);
      final builtin = finance.rules.where((r) => r.isBuiltIn).length;
      final line = tester
          .widgetList<LookLine>(find.byType(LookLine))
          .singleWhere((l) => l.title == 'Built-in rules');
      expect(line.sub, startsWith('$builtin '));
      await tapText(tester, 'Built-in rules');
      expect(find.textContaining('Checked after yours'), findsOne);
    });

    testWidgets('a phrase is saved in the words of its page', (tester) async {
      await pumpHome(tester);
      for (final (kind, end) in [
        ('Ignore it', 'are ignored now'),
        ('Hold it as spam', 'are held as spam now'),
      ]) {
        await open(tester, goCockpitImport);
        await tester.tap(button('Add'));
        await settle(tester);
        await tester.enterText(find.byType(TextField).last, 'mossy $end');
        await tester.pump();
        await tapText(tester, kind);
        await save(tester);
        expect(find.text('Messages that say "mossy $end" $end'), findsOne);
        expect(find.textContaining('when containing'), findsNothing);
        await tester.pump(const Duration(seconds: 6));
        Navigator.of(home(tester)).pop();
        await settle(tester);
      }
    });

    testWidgets('a payment is a payment everywhere', (tester) async {
      await pumpHome(
        tester,
        prefs: connected,
        size: const Size(390, 1600),
        seed: () async {
          await finance.addCategory(
            label: 'Pets',
            type: TxType.expense,
            icon: Icons.pets,
            color: Colors.teal,
          );
          await spend('Test vet', 450, category: customCategories.single.id);
          await spend('Test lunch', 200, tags: ['Goa trip']);
          await alerts([('ZEPHYR HALL', 210)]);
          await ImportHealth.recordUnreadable([
            for (final d in [2, 1])
              (
                sender: 'VM-HDFCBK',
                body: 'Txn of INR 75.00 done via card 4417 ref 1234',
                date: daysAgo(d),
                droppedButDone: true,
                unknownSender: false,
              ),
          ], now: now);
        },
      );
      Future<void> says(String words) async {
        expect(find.textContaining(words), findsWidgets);
        expect(classicWord, findsNothing, reason: words);
      }

      Future<void> home0() async {
        await tester.pump(const Duration(seconds: 6));
        Navigator.of(home(tester)).popUntil((r) => r.isFirst);
        await settle(tester);
      }

      final warnings = buildImportWarnings(
        await ImportHealth.load(now: now),
        const [],
        now,
      );
      showImportHealthSheet(home(tester), warnings);
      await settle(tester);
      await says('looked like payments');
      await home0();

      // A category reset, then one deleted.
      await finance.overrideBuiltinCategory(
        id: 'food',
        label: 'Eating',
        icon: categoryById('food').icon,
        color: categoryById('food').color,
      );
      await home0();
      showCategoryDialog(home(tester), existing: categoryById('food'));
      await settle(tester);
      await menu(tester, 'Category actions', 'Reset to built-in');
      await says('payments switch back too');
      await tester.tap(find.text('Cancel'));
      await home0();
      showCategoryDialog(home(tester), existing: customCategories.single);
      await settle(tester);
      await menu(tester, 'Category actions', 'Delete category');
      await says('1 payment moves to Other');
      await says('Move payments to');
      await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
      await settle(tester);
      await says('1 payment moved to Other');
      await home0();

      showRuleDialog(home(tester), patternSuggestion: 'zephyr hall');
      await settle(tester);
      await tester.tap(find.text('Eating').hitTestable().first);
      await settle(tester);
      await save(tester);
      await says('1 payment reclassified');
      await home0();

      showTagEditor(home(tester), 'Goa trip');
      await settle(tester);
      await menu(tester, 'Tag actions', 'Delete tag');
      await says('from 1 payment');
      await home0();

      await open(tester, openBackupAndData);
      await tapText(tester, 'Restore a backup');
      await tapText(tester, 'Replace');
      await says('Replace deletes your current 3 payments');
      await tapText(tester, 'Merge');
      await tester.tap(button('Import'));
      await settle(tester);
      await says('31 payments');
      await home0();
      await open(tester, openBackupAndData);
      await tapText(tester, 'Delete all data');
      await says('permanently deletes 3 payments');
      await says('Delete payments and accounts');
      await tester.tap(
        find.widgetWithText(FilledButton, 'Delete payments and accounts'),
      );
      await settle(tester);
      await says('Payments and accounts deleted');
    });
  });

  group('ways in', () {
    testWidgets('every Cockpit tab opens a New page over the map', (
      tester,
    ) async {
      await pumpHome(tester);
      for (final (go, title) in <(void Function(BuildContext), String)>[
        (goCockpitRules, 'Rules'),
        (goCockpitImport, 'What gets ignored'),
        (goCockpitCategories, 'Categories'),
        (goCockpitGroups, 'Groups'),
        (goCockpitTags, 'Tags'),
        (openMonthLayout, 'Month page'),
      ]) {
        go(home(tester));
        await settle(tester);
        final page = tester.widget<LookPage>(
          find.byType(LookPage).hitTestable(),
        );
        expect(page.title, title);
        expect(find.byType(TabBar), findsNothing, reason: title);
        await tester.binding.handlePopRoute();
        await settle(tester);
        expect(find.byType(MapMonth).hitTestable(), findsOneWidget);
      }
    });

    testWidgets('every line of Settings opens a New page', (tester) async {
      await pumpHome(
        tester,
        seed: () => finance.addAccount(
          name: 'Test Card',
          type: AccountType.creditCard,
          creditLimit: 1000,
        ),
      );
      show(tester, const SettingsScreen());
      await settle(tester);
      for (final line in [
        'Budgets',
        'Bills',
        'Subscriptions',
        'EMIs',
        'Categories, groups and tags',
        'Rules',
        'Card rewards',
        'Appearance',
        'Payments from SMS',
        'Notifications',
        'Month page',
        'Backup and data',
        'Privacy',
        'About',
      ]) {
        await tapText(tester, line);
        expect(find.text('Settings').hitTestable(), findsNothing, reason: line);
        expect(find.byType(LookPage).hitTestable(), findsOneWidget);
        expect(find.byType(AppBar), findsNothing, reason: line);
        expect(find.byType(ListTile), findsNothing, reason: line);
        expect(tester.takeException(), isNull, reason: line);
        await tester.binding.handlePopRoute();
        await settle(tester);
        expect(find.text('Settings').hitTestable(), findsOneWidget);
      }
    });

    testWidgets('the count of notices on is the count of switches on', (
      tester,
    ) async {
      await pumpHome(tester, prefs: {'monthly_budget_v1': 5000.0});
      show(tester, const SettingsScreen());
      await settle(tester);
      await reach(tester, find.text('Notifications'));
      expect(find.text('6 of 6 on'), findsOneWidget);
      await settings.setImportChecks(false);
      await settle(tester);
      expect(find.text('5 of 6 on'), findsOneWidget);
    });

    testWidgets('switching the look on an open page keeps the page', (
      tester,
    ) async {
      await pumpHome(tester);
      await setting(tester, 'Appearance');
      await tapText(tester, 'Classic');
      expect(settings.look, AppLook.classic);
      expect(find.text('Appearance'), findsWidgets);
      expect(find.byType(LookPage), findsNothing);
      await tapText(tester, 'Map');
      expect(find.byType(LookPage), findsWidgets);
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('every bill of an EMI plan has Classic\'s figures', (
    tester,
  ) async {
    final plan = EmiPlan(
      id: 'emi_test',
      label: 'Test phone',
      principal: 12000,
      months: 3,
      ratePct: 14,
      firstBill: DateTime(2026, 6, 6),
      setupDay: DateTime(2026, 5, 20),
    );
    final read = <AppLook, Set<String>>{};
    for (final look in AppLook.values) {
      await pumpHome(tester, look: look, size: const Size(390, 2400));
      showEmiBillsSheet(home(tester), plan, now: DateTime(2026, 7, 10));
      await settle(tester);
      expect(find.byKey(const ValueKey('emi-bill-3')), findsOneWidget);
      // Every sum on it, whatever words stand beside it.
      read[look] = {
        for (final t in tester.widgetList<Text>(
          find.descendant(
            of: look == AppLook.classic
                ? find.byType(BottomSheet)
                : find.byType(LookPage).hitTestable(),
            matching: find.byType(Text),
          ),
        ))
          ...RegExp(r'₹[\d,.]*\d').allMatches(t.data ?? '').map((m) => m[0]!),
      };
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 6));
    }
    expect(read[AppLook.map], isNotEmpty);
    expect(read[AppLook.map], read[AppLook.classic]);
  });

  testWidgets('a category of income is masked in Search while hidden', (
    tester,
  ) async {
    await pumpHome(
      tester,
      seed: () async {
        await settings.setHideIncome(true);
        await finance.addTransaction(
          type: TxType.income,
          categoryId: 'salary',
          amount: 7777,
          note: 'Test pay',
          date: daysAgo(0),
        );
      },
    );
    show(tester, const SearchScreen());
    await settle(tester);
    await tester.enterText(find.byType(TextField), 'salary');
    await settle(tester);
    await tapText(tester, 'Categories');
    expect(find.text(kMaskedAmount), findsWidgets);
    expect(find.textContaining('7,777'), findsNothing);
  });

  group('sizes', () {
    // What the Payments page is asked for, for a page about several.
    String? bulk;
    final pages = <String, Future<void> Function(WidgetTester, BuildContext)>{
      'settings': (t, c) async => show(t, const SettingsScreen()),
      'appearance': (t, c) async {},
      'privacy': (t, c) async {},
      'about': (t, c) async {},
      'payments from SMS': (t, c) async => openSmsSettings(c),
      'banks': (t, c) async => openBankSenders(c),
      'notifications': (t, c) async => goNotificationSettings(c),
      'backup': (t, c) async => openBackupAndData(c),
      'export': (t, c) async {
        showExportSheet(c);
      },
      'categories': (t, c) async => goCockpitCategories(c),
      'groups': (t, c) async => goCockpitGroups(c),
      'tags': (t, c) async => goCockpitTags(c),
      'new category': (t, c) async {
        showCategoryDialog(c);
      },
      'rules': (t, c) async => goCockpitRules(c),
      'new rule': (t, c) async {
        showRuleDialog(
          c,
          patternSuggestion: 'test cafe',
          categorySuggestion: 'health',
        );
      },
      'what gets ignored': (t, c) async => goCockpitImport(c),
      'test a message': (t, c) async => openTestMessage(
        c,
        sender: 'AD-ZQXBNK-S',
        body: 'Rs.450.00 spent on A/c XX4021 at TEST CAFE on 20-12-26.',
      ),
      'month page': (t, c) async => openMonthLayout(c),
      // Also set stands open: the rule sets a tag.
      'edit rule': (t, c) async {
        showRuleDialog(
          c,
          existing: finance.rules.firstWhere((r) => r.tags.isNotEmpty),
        );
      },
      'edit tag': (t, c) async {
        showTagEditor(c, 'Goa trip');
      },
      'split by category': (t, c) async {
        showCategorySplitSheet(c, finance.transactions.first);
      },
      'every EMI bill': (t, c) async {
        showEmiBillsSheet(
          c,
          EmiPlan(
            id: 'emi_test',
            label: 'Test phone',
            principal: 120000,
            months: 6,
            ratePct: 14,
            firstBill: daysAgo(40),
            setupDay: daysAgo(60),
          ),
          now: now,
        );
      },
      'a bill\'s actions': (t, c) async {
        showReminderActions(c, finance.reminders.single, daysAgo(0));
      },
      'not importing': (t, c) async {
        showImportHealthSheet(
          c,
          buildImportWarnings(await ImportHealth.load(now: now), const [], now),
        );
      },
      for (final (name, action) in const [
        ('tags for several', 'Tag'),
        ('date for several', 'Change date and time'),
        ('count in for several', 'Count in another month'),
        ('subscription for several', 'Mark as subscription'),
      ])
        name: (t, c) async => bulk = action,
    };
    for (final MapEntry(key: name, value: go) in pages.entries) {
      testWidgets('$name fits every phone, text size and theme', (
        tester,
      ) async {
        await pumpHome(
          tester,
          prefs: connected,
          seed: () async {
            await spend('Test cafe', 4500, tags: ['Goa trip']);
            await finance.addRule('test cafe', 'food', tags: ['Office']);
            await finance.addRule('test long shop name here', 'shopping');
            await finance.chooseSender('ZQXBNK', bank: true);
            await finance.addReminder(
              name: 'Test rent',
              dayOfMonth: now.day,
              categoryId: 'bills',
            );
            await ImportHealth.recordUnreadable([
              for (final d in [2, 1])
                (
                  sender: 'VM-HDFCBK',
                  body: 'Txn of INR 75.00 done via card 4417 ref 1234',
                  date: daysAgo(d),
                  droppedButDone: true,
                  unknownSender: false,
                ),
            ], now: now);
          },
        );
        bulk = null;
        // Not awaited past its own steps: some give back the page's future.
        unawaited(go(tester, home(tester)));
        await settle(tester);
        if (bulk case final action?) {
          await open(tester, goAllTransactions);
          await tester.tap(find.text('Select').hitTestable());
          await settle(tester);
          await tester.tap(find.text('Test cafe').hitTestable().first);
          await settle(tester);
          if (action == 'Tag') {
            await tester.tap(button('Tag'));
          } else {
            await tester.tap(button('More'));
            await settle(tester);
            await tapText(tester, action);
          }
          await settle(tester);
        }
        // These have no way in but their line.
        if (name == 'about') await setting(tester, 'About');
        if (name == 'appearance') await setting(tester, 'Appearance');
        if (name == 'privacy') await setting(tester, 'Privacy');
        expect(find.byType(LookPage), findsWidgets);
        final handle = tester.ensureSemantics();
        for (final mode in [ThemeMode.dark, ThemeMode.light]) {
          await settings.setMode(mode);
          // The whole page at once at ordinary text, where what a finger
          // taps is at its smallest. Contrast waits for the large text
          // below: thin small letters are read as paler than they are.
          tester.view.physicalSize = const Size(320, 3200);
          tester.platformDispatcher.textScaleFactorTestValue = 1;
          await settle(tester);
          await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
          await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
          for (final width in [320.0, 360.0, 390.0]) {
            for (final scale in [1.0, 1.3, 2.0]) {
              tester.view.physicalSize = Size(width, 700);
              tester.view.viewPadding = const FakeViewPadding(bottom: 48);
              tester.view.padding = const FakeViewPadding(bottom: 48);
              tester.platformDispatcher.textScaleFactorTestValue = scale;
              await tester.pump(const Duration(milliseconds: 300));
              await tester.pump(const Duration(milliseconds: 300));
              expect(
                tester.takeException(),
                isNull,
                reason: '$mode $width x$scale',
              );
              // Nothing to tap lies under the phone's own buttons. One in a
              // list is cut off at the list's end, and scrolls clear of it.
              for (final e
                  in find.byType(LookButton).hitTestable().evaluate()) {
                if (Scrollable.maybeOf(e) != null) continue;
                expect(
                  tester
                      .getBottomLeft(find.byElementPredicate((x) => x == e))
                      .dy,
                  lessThanOrEqualTo(652),
                  reason: '$mode $width x$scale',
                );
              }
            }
          }
          await expectLater(tester, meetsGuideline(textContrastGuideline));
          await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
          await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
        }
        handle.dispose();
        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(seconds: 6));
      });
    }
  });
}

/// The Drive schedule as stored, read by the test that changes it.
String? _freq;
Future<void> _readFreq() async => _freq =
    (await SharedPreferences.getInstance()).getString('drive_backup_frequency');
