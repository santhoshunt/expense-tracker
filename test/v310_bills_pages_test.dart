import 'dart:io';

import 'package:expense_tracker/look/look_parts.dart';
import 'package:expense_tracker/look/look_theme.dart';
import 'package:expense_tracker/models/account.dart';
import 'package:expense_tracker/models/emi_plan.dart';
import 'package:expense_tracker/models/reminder.dart';
import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/providers/settings_provider.dart';
import 'package:expense_tracker/screens/accounts_screen.dart';
import 'package:expense_tracker/screens/app_nav.dart';
import 'package:expense_tracker/screens/cockpit_tabs.dart';
import 'package:expense_tracker/screens/home_screen.dart';
import 'package:expense_tracker/screens/settings_screen.dart';
import 'package:expense_tracker/services/drive_backup_service.dart';
import 'package:expense_tracker/services/launch_actions.dart';
import 'package:expense_tracker/utils/format.dart';
import 'package:expense_tracker/widgets/lock_gate.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Bills, cards, rules, categories and accounts of v3.1.0, as they are seen
/// and touched. What is due is checked in v310_bills_due_test.dart.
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

  final today = DateTime(2026, 12, 30, 11, 20);
  setUp(() {
    FinanceProvider.figuresClock = () => today;
    setCustomCategories(const []);
    setBuiltinOverrides(const {});
    LaunchActions.instance.resetForTest();
    appLocked.value = false;
  });
  tearDown(() {
    FinanceProvider.figuresClock = DateTime.now;
    LaunchActions.instance.resetForTest();
    appLocked.value = true;
  });

  late FinanceProvider finance;
  late SettingsProvider settings;

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> pumpHome(
    WidgetTester tester, {
    required Future<void> Function() seed,
    AppLook look = AppLook.map,
    Map<String, Object> prefs = const {},
    Size size = const Size(390, 844),
    double textScale = 1,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    SharedPreferences.setMockInitialValues({'look_v1': look.name, ...prefs});
    finance = FinanceProvider();
    settings = SettingsProvider();
    await finance.load();
    await settings.load();
    await seed();
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: finance),
          ChangeNotifierProvider.value(value: settings),
          Provider<DriveBackupService>(create: (_) => DriveBackupService()),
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

  Future<void> open(
    WidgetTester tester,
    void Function(BuildContext) page,
  ) async {
    page(home(tester));
    await settle(tester);
  }

  Future<void> tap(WidgetTester tester, Finder f) async {
    await Scrollable.maybeOf(
      tester.element(f.first),
    )?.position.ensureVisible(tester.renderObject(f.first), alignment: 0.5);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(f.first);
    await settle(tester);
  }

  Finder line(String title) => find.widgetWithText(LookMoneyLine, title);
  Finder button(String title, String label) => find.descendant(
    of: line(title),
    matching: find.widgetWithText(LookButton, label),
  );

  Future<String> card(
    String name,
    double owes, {
    int? dueDay,
    int? statementDay,
  }) async {
    final id = await finance.addAccount(
      name: name,
      type: AccountType.creditCard,
      creditLimit: 200000,
    );
    await finance.setManualBalance(id, owes);
    await finance.setCardCycle(id, statementDay: statementDay, dueDay: dueDay);
    return id;
  }

  Future<void> remind(
    String name,
    int day,
    double? amount, {
    String category = 'bills',
    String? paidMonth,
  }) => finance.restoreReminder(
    Reminder(
      id: 'rem-$name',
      name: name,
      dayOfMonth: day,
      expectedAmount: amount,
      categoryId: category,
      lastPaidMonth: paidMonth,
    ),
  );

  Future<void> spend(
    String payee,
    double amount,
    DateTime date, {
    String category = 'entertainment',
    List<String> tags = const [],
  }) => finance.addTransaction(
    type: TxType.expense,
    categoryId: category,
    amount: amount,
    note: '',
    payee: payee,
    tags: tags,
    date: date,
  );

  EmiPlan phone(DateTime first, {double principal = 12000}) => EmiPlan(
    id: 'emi-phone',
    label: 'Phone',
    principal: principal,
    months: 12,
    ratePct: 0,
    firstBill: first,
    setupDay: DateTime(2020),
    chargedThrough: DateTime(2026, 12, 30),
  );

  /// The end of December: a card of the 2nd, a loan of the 5th, an EMI of
  /// the 4th, and pay on the 1st.
  Future<void> newYear() async {
    final bank = await finance.addAccount(
      name: 'Plover Bank',
      type: AccountType.bank,
    );
    await finance.setManualBalance(bank, 60000);
    await card('Kestrel', 13854, dueDay: 2, statementDay: 24);
    final kite = await card('Kite', 12000, dueDay: 20, statementDay: 4);
    await finance.saveEmiPlan(kite, phone(DateTime(2027, 1, 4)));
    await remind('Loan', 5, 14250, paidMonth: '2026-12');
    await remind('Help', 31, 4500);
    await remind('Rent', 12, 20000, paidMonth: '2026-12');
    await remind('Pay', 1, 90000, category: 'salary', paidMonth: '2026-12');
  }

  group('what is due', () {
    testWidgets('the tile and Bills look over the end of the month together', (
      tester,
    ) async {
      await pumpHome(
        tester,
        seed: () async {
          await newYear();
          await finance.markReminderPaid('rem-Help', DateTime(2026, 12, 31));
        },
        prefs: {'monthly_budget_v1': 90000.0},
      );
      expect(find.text('3 bills due'), findsOneWidget);
      expect(find.text('Next: Kestrel bill, Sat 2 Jan'), findsOneWidget);
      await tap(tester, find.text('3 bills due'));
      expect(find.text('3 bills due by 6 Jan'), findsOneWidget);
      // The card, the EMI and the loan, each once.
      expect(find.text('₹29,104'), findsOneWidget);
      for (final name in ['Kestrel bill', 'Phone EMI, Kite', 'Loan']) {
        expect(line(name), findsOneWidget, reason: name);
      }
      // The EMI is paid with its card's bill.
      expect(button('Phone EMI, Kite', 'Paid'), findsNothing);
      expect(
        find.text('The monthly budget counts only the bills of December.'),
        findsOneWidget,
      );

      // A mark, and its Undo, move nothing under the finger.
      await tester.ensureVisible(button('Kestrel bill', 'Paid'));
      await settle(tester);
      final at = tester.getRect(button('Kestrel bill', 'Paid'));
      await tester.tapAt(at.center);
      await settle(tester);
      expect(
        tester.getRect(button('Kestrel bill', 'Undo')).center.dy,
        at.center.dy,
      );
      expect(find.text('2 bills due by 6 Jan'), findsOneWidget);
      expect(finance.accounts[1].billPaidMonth, '2027-01');
      await tap(tester, button('Kestrel bill', 'Undo'));
      expect(find.text('3 bills due by 6 Jan'), findsOneWidget);
      expect(finance.accounts[1].billPaidMonth, isNull);
      await tap(tester, button('Loan', 'Paid'));
      expect(find.text('2 bills due by 6 Jan'), findsOneWidget);
      expect(finance.reminders.first.lastPaidMonth, '2027-01');
    });

    testWidgets('no bill in the week says up to which day', (tester) async {
      await pumpHome(tester, seed: () => remind('Rent', 12, 900));
      await finance.markReminderPaid('rem-Rent', DateTime(2026, 12, 12));
      await settle(tester);
      expect(find.text('No bills due'), findsOneWidget);
      expect(find.text('Nothing due by 6 Jan'), findsOneWidget);
      await tap(tester, find.text('No bills due'));
      expect(find.text('No bills due by 6 Jan'), findsOneWidget);
    });

    testWidgets('no word on the budget when every bill is of this month', (
      tester,
    ) async {
      await pumpHome(
        tester,
        seed: () => remind('Help', 31, 4500),
        prefs: {'monthly_budget_v1': 90000.0},
      );
      await open(tester, openLookBills);
      expect(line('Help'), findsOneWidget);
      expect(find.textContaining('The monthly budget counts'), findsNothing);
    });

    testWidgets('a card\'s bill and the reminder about it: one is to pay', (
      tester,
    ) async {
      await pumpHome(
        tester,
        seed: () async {
          await card('Kestrel', 4000, dueDay: 8, statementDay: 20);
          await remind('Kestrel card payment', 6, 4000, paidMonth: '2026-12');
        },
      );
      await open(tester, openLookBills);
      expect(find.text('1 bill due by 6 Jan'), findsOneWidget);
      expect(button('Kestrel card payment', 'Paid'), findsOneWidget);
      expect(
        find.descendant(
          of: line('Kestrel bill'),
          matching: find.textContaining('The same as a bill listed here'),
        ),
        findsOneWidget,
      );
    });
  });

  group('the balance ahead', () {
    final chart = find.byKey(const ValueKey('balance-line'));

    testWidgets('a drag along the line reads every day, and nothing moves', (
      tester,
    ) async {
      await pumpHome(tester, seed: newYear);
      await open(tester, openLookBills);
      // It opens on the lowest, the figure above it.
      expect(find.text('the lowest'), findsOneWidget);
      final figure = tester.widget<LookFigure>(find.byType(LookFigure).last);
      expect(find.text(figure.figure), findsWidgets);
      final at = tester.getRect(chart);
      expect(at.height, greaterThan(100));
      final drag = await tester.startGesture(
        at.centerLeft + const Offset(2, 0),
      );
      final read = <String>{};
      for (var x = 0.0; x < at.width; x += 4) {
        await drag.moveBy(const Offset(4, 0));
        await tester.pump();
        expect(tester.getRect(chart), at, reason: 'at $x');
        for (final t in tester.widgetList<Text>(find.byType(Text))) {
          if (t.data case final words?
              when words == 'Today' ||
                  words == 'Tomorrow' ||
                  RegExp(r'^\w{3} \d+ (Dec|Jan)$').hasMatch(words)) {
            read.add(words);
          }
        }
      }
      expect(read, hasLength(31));
      // The last of the 31 days: the rent and the EMI are gone from it.
      expect(find.text('Fri 29 Jan'), findsOneWidget);
      await drag.up();
      await tester.pump();
      expect(find.text('Fri 29 Jan'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('it is drawn from the balance of each day', (tester) async {
      await pumpHome(tester, seed: newYear);
      await open(tester, openLookBills);
      await tester.tapAt(
        tester.getRect(chart).centerRight - const Offset(3, 0),
      );
      await tester.pump();
      // 60,000 less the cards' 13,854 and 0, and less help, loan, rent and
      // EMI; pay in.
      final end = 60000.0 - 13854 - 4500 - 14250 - 20000 - 1000 + 90000;
      expect(find.text(fmtMoneyWhole(end)), findsWidgets);
      expect(find.text('Nothing due'), findsOneWidget);
    });

    testWidgets('a reader steps through the days', (tester) async {
      final handle = tester.ensureSemantics();
      await pumpHome(tester, seed: newYear);
      await open(tester, openLookBills);
      final node = find.bySemanticsLabel(
        RegExp('^Balance on each of the next 31 days'),
      );
      final before = tester.getSemantics(node).value;
      expect(before, contains('₹'));
      tester.semantics.increase(
        find.semantics.byLabel(RegExp('^Balance on each of the next 31 days')),
      );
      await tester.pump();
      expect(tester.getSemantics(node).value, isNot(before));
      handle.dispose();
    });

    testWidgets('a swipe up on it moves the page', (tester) async {
      await pumpHome(tester, seed: newYear);
      await open(tester, openLookBills);
      final top = tester.getTopLeft(chart).dy;
      await tester.drag(chart, const Offset(0, -150));
      await settle(tester);
      expect(tester.getTopLeft(chart).dy, lessThan(top - 80));
    });

    testWidgets('money in stays masked', (tester) async {
      await pumpHome(tester, seed: newYear);
      await tester.runAsync(() => settings.setHideIncome(true));
      await open(tester, openLookBills);
      final at = tester.getRect(chart);
      final drag = await tester.startGesture(
        at.centerLeft + const Offset(2, 0),
      );
      for (var x = 0.0; x < at.width; x += 4) {
        await drag.moveBy(const Offset(4, 0));
        await tester.pump();
        expect(find.textContaining('90,000'), findsNothing);
      }
      await drag.up();
      await tester.pump();
    });
  });

  testWidgets('Reminders is one of the four, and Settings opens it', (
    tester,
  ) async {
    await pumpHome(tester, seed: newYear, size: const Size(390, 2200));
    await open(tester, openLookBills);
    await tap(tester, find.widgetWithText(LookChip, 'Reminders'));
    expect(find.text('4 reminders'), findsOneWidget);
    expect(line('Rent'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await settle(tester);
    Navigator.of(
      home(tester),
    ).push(MaterialPageRoute<void>(builder: (_) => const SettingsScreen()));
    await settle(tester);
    await tap(tester, find.widgetWithText(LookLine, 'Reminders'));
    expect(
      tester.widget<LookChip>(find.widgetWithText(LookChip, 'Reminders')).on,
      isTrue,
    );
    expect(line('Rent'), findsOneWidget);
  });

  testWidgets('subscriptions are a list, the next payment first', (
    tester,
  ) async {
    await pumpHome(
      tester,
      seed: () async {
        for (final (name, amount, last) in [
          ('Films', 899.0, 5),
          ('Tunes', 119.0, 25),
          ('Paper', 320.0, 14),
        ]) {
          for (var m = 3; m >= 0; m--) {
            await spend(name, amount, DateTime(2026, 12, last - 30 * m, 9));
          }
        }
      },
    );
    await open(tester, goCockpitSubscriptions);
    expect(find.byType(LookBlock).hitTestable(), findsNothing);
    final tops = [
      for (final name in ['Films', 'Paper', 'Tunes'])
        tester.getTopLeft(line(name)).dy,
    ];
    expect(tops, [...tops]..sort());
    expect(tops.last, lessThan(700));
  });

  testWidgets('tags are a list, the largest first', (tester) async {
    await pumpHome(
      tester,
      seed: () async {
        final day = DateTime(2026, 12, 1, 9);
        await spend('A', 500, day, tags: ['trip']);
        await spend('B', 9000, day, tags: ['home']);
        await spend('C', 40, day, tags: ['work']);
        await spend('D', 700, day, tags: ['gifts']);
      },
    );
    await open(tester, goCockpitTags);
    expect(find.byType(LookBlock).hitTestable(), findsNothing);
    final tops = [
      for (final tag in ['home', 'gifts', 'trip', 'work'])
        tester.getTopLeft(find.textContaining(RegExp('^#?$tag\$')).first).dy,
    ];
    expect(tops, [...tops]..sort());
    expect({...tops}, hasLength(4));
  });

  testWidgets('a card leads with its bill, payments and spending, and its '
      'chart keeps what was picked', (tester) async {
    late String id;
    await pumpHome(
      tester,
      seed: () async {
        id = await card('Kestrel', 9000, dueDay: 2, statementDay: 24);
        final rows = {
          for (final d in [2, 9, 20])
            await finance.addTransaction(
              type: TxType.expense,
              categoryId: 'food',
              amount: 300,
              note: '',
              payee: 'Cafe',
              date: DateTime(2026, 12, d, 9),
            ),
        };
        await finance.assignAccountToMany(rows, id);
        await finance.saveEmiPlan(id, phone(DateTime(2027, 1, 24)));
      },
    );
    await open(tester, (c) => showLookAccount(c, id));
    double top(Finder f) => tester.getTopLeft(f.first).dy;
    final parts = [
      top(find.text('Next bill')),
      top(find.widgetWithText(LookLine, 'Payments')),
      top(find.textContaining('Spent this cycle')),
      top(find.text('EMI plans')),
      top(find.text('This card')),
    ];
    expect(parts, [...parts]..sort());

    await tap(tester, find.text('Month'));
    expect(find.textContaining('Spent this month'), findsOneWidget);
    final page = Scrollable.of(tester.element(find.text('This card')));
    page.position.jumpTo(page.position.maxScrollExtent);
    await settle(tester);
    page.position.jumpTo(0);
    await settle(tester);
    expect(find.textContaining('Spent this month'), findsOneWidget);
  });

  group('picking rules', () {
    for (final scale in [1.0, 1.3, 2.0]) {
      testWidgets('keeps the place, at text $scale', (tester) async {
        await pumpHome(
          tester,
          textScale: scale,
          seed: () async {
            for (var i = 0; i < 40; i++) {
              await finance.addRule(
                'shop ${'$i'.padLeft(2, '0')}${i % 7 == 0 ? ' with a long name that takes two lines' : ''}',
                i.isEven ? 'food' : 'bills',
              );
            }
          },
        );
        await open(tester, goCockpitRules);
        final page = Scrollable.of(
          tester.element(find.textContaining('shop 39')),
        ).position;
        Map<String, double> rows() => {
          for (final e in find.textContaining('shop ').hitTestable().evaluate())
            (e.widget as Text).data!: tester
                .getTopLeft(find.byElementPredicate((x) => x == e))
                .dy,
        };
        void same(Map<String, double> before, String when) {
          final after = rows();
          final both = before.keys.where(after.containsKey);
          expect(both, isNotEmpty, reason: when);
          for (final name in both) {
            expect(after[name], before[name], reason: '$name, $when');
          }
        }

        for (final offset in [480.0, 1400.0]) {
          page.jumpTo(offset);
          await settle(tester);
          final before = rows();
          final held = before.keys.elementAt(1);
          await tester.longPress(find.text(held));
          await settle(tester);
          expect(find.text('1 picked'), findsOneWidget);
          same(before, 'picking at $offset');
          expect(page.pixels, offset);
          await tester.tap(find.text('Cancel'));
          await settle(tester);
          same(before, 'left at $offset');
          // The same with Select and Back.
          await tester.tap(find.text('Select'));
          await settle(tester);
          same(before, 'Select at $offset');
          await tester.binding.handlePopRoute();
          await settle(tester);
          expect(find.text('Select'), findsOneWidget);
          same(before, 'Back at $offset');
        }

        // One held at the bottom comes up from behind the buttons.
        final low = rows().keys.last;
        await tester.longPress(find.text(low));
        await settle(tester);
        final cancel = tester.getTopLeft(find.text('Cancel')).dy;
        expect(tester.getBottomLeft(find.text(low)).dy, lessThan(cancel));
        expect(find.text(low).hitTestable(), findsOneWidget);
      });
    }
  });

  group('categories', () {
    testWidgets('one that came with the app shows its group', (tester) async {
      await pumpHome(
        tester,
        size: const Size(390, 2400),
        seed: () async {
          final needs = await finance.addGroup(
            label: 'Tern group',
            color: Colors.teal,
          );
          await finance.assignCategoryToGroup('food', needs);
        },
      );
      await open(tester, goCockpitCategories);
      expect(find.text('Tern group'), findsOneWidget);
      expect(
        find.bySemanticsLabel(RegExp(r'^Edit Food & Dining, Tern group$')),
        findsOneWidget,
      );
    });

    testWidgets('one in no group is tapped to choose one, with Undo', (
      tester,
    ) async {
      late String wants;
      await pumpHome(
        tester,
        size: const Size(390, 560),
        seed: () async {
          await finance.assignCategoryToGroup('food', null);
          wants = await finance.addGroup(
            label: 'Tern group',
            color: Colors.amber,
          );
        },
      );
      await open(tester, goCockpitGroups);
      final food = find.bySemanticsLabel(
        RegExp('^Choose a group for Food & Dining'),
      );
      expect(food, findsOneWidget);
      expect(tester.getSize(food).height, greaterThanOrEqualTo(48));
      await tester.ensureVisible(food);
      await settle(tester);
      final page = Scrollable.of(tester.element(find.text('In no group')));
      final place = page.position.pixels;
      expect(place, greaterThan(50));
      await tester.tap(food);
      await settle(tester);
      await tester.tap(find.text('Tern group').last);
      await settle(tester);
      expect(finance.groupIdOf('food'), wants);
      expect(food, findsNothing);
      expect(page.position.pixels, closeTo(place, 100));
      expect(find.text('Food & Dining is in Tern group'), findsOneWidget);
      await tester.tap(find.text('Undo'));
      await settle(tester);
      expect(finance.groupIdOf('food'), isNull);
      expect(food, findsOneWidget);
    });
  });

  testWidgets('money on a debit card linked to no bank is in a heading', (
    tester,
  ) async {
    await pumpHome(
      tester,
      seed: () async {
        for (final (name, type, amount) in [
          ('Plover Bank', AccountType.bank, 50000.0),
          ('Purse', AccountType.cash, 900.0),
          ('Kestrel', AccountType.creditCard, 4000.0),
          ('Tern Debit', AccountType.debitCard, 3000.0),
        ]) {
          final id = await finance.addAccount(name: name, type: type);
          await finance.setManualBalance(id, amount);
        }
      },
    );
    await open(tester, goAccounts);
    // 50,000 and 900 and 3,000, less 4,000.
    expect(find.text('₹49,900'), findsOneWidget);
    final cards = find.byKey(const ValueKey('accounts-creditCard'));
    for (final words in ['₹4,000 to pay', '₹3,000 on debit cards']) {
      expect(
        find.descendant(of: cards, matching: find.text(words)),
        findsOneWidget,
        reason: words,
      );
    }
  });

  for (final look in [AppLook.map, AppLook.space]) {
    testWidgets('these pages fit narrow phones and large text, in the '
        '${look.name} look', (tester) async {
      for (final width in [320.0, 360.0, 390.0]) {
        for (final scale in [1.0, 1.3, 2.0]) {
          late String id;
          await pumpHome(
            tester,
            look: look,
            size: Size(width, 700),
            textScale: scale,
            prefs: {'monthly_budget_v1': 90000.0},
            seed: () async {
              await newYear();
              id = finance.accounts[2].id;
              final debit = await finance.addAccount(
                name: 'Tern Debit',
                type: AccountType.debitCard,
              );
              await finance.setManualBalance(debit, 123456.78);
              final group = await finance.addGroup(
                label: 'Home and household',
                color: Colors.teal,
              );
              await finance.assignCategoryToGroup('food', group);
              await finance.addRule('shop one', 'food');
              await finance.addRule('shop two', 'food');
              await spend(
                'A',
                98765432,
                DateTime(2026, 12, 1),
                tags: ['a tag of quite some length'],
              );
            },
          );
          for (final (name, page) in <(String, void Function(BuildContext))>[
            ('bills', openLookBills),
            ('reminders', (c) => openLookBills(c, LookBills.values.last)),
            ('subscriptions', goCockpitSubscriptions),
            ('categories', goCockpitCategories),
            ('groups', goCockpitGroups),
            ('tags', goCockpitTags),
            ('rules', goCockpitRules),
            ('card', (c) => showLookAccount(c, id)),
            ('accounts', goAccounts),
          ]) {
            await open(tester, page);
            if (name == 'rules') {
              await tester.longPress(find.text('shop one'));
              await settle(tester);
            }
            for (var i = 0; i < 6; i++) {
              expect(
                tester.takeException(),
                isNull,
                reason: '$name at $width, text $scale',
              );
              await tester.drag(
                find.byType(Scrollable).hitTestable().last,
                const Offset(0, -500),
                warnIfMissed: false,
              );
              await tester.pump(const Duration(milliseconds: 100));
            }
            if (name == 'rules') await tester.binding.handlePopRoute();
            await settle(tester);
            if (name != 'accounts') await tester.binding.handlePopRoute();
            await settle(tester);
          }
          await tester.pumpWidget(const SizedBox());
        }
      }
    });
  }

  testWidgets('a balance nothing moves is said to stay, not to be the lowest', (
    tester,
  ) async {
    await pumpHome(
      tester,
      seed: () async {
        final id = await finance.addAccount(
          name: 'Test Bank',
          type: AccountType.bank,
        );
        await finance.setManualBalance(id, 43941);
      },
    );
    await open(tester, openLookBills);
    expect(find.text('₹43,941'), findsWidgets);
    expect(
      find.text('is what your balance stays at till Fri 29 Jan.'),
      findsOneWidget,
    );
    expect(find.text('no change'), findsOneWidget);
    expect(find.text('the lowest'), findsNothing);
  });
}
