import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:expense_tracker/look/balance_page.dart';
import 'package:expense_tracker/look/block_rows.dart';
import 'package:expense_tracker/look/every_bill.dart';
import 'package:expense_tracker/look/look_colors.dart';
import 'package:expense_tracker/look/look_parts.dart';
import 'package:expense_tracker/look/look_theme.dart';
import 'package:expense_tracker/look/map_month.dart';
import 'package:expense_tracker/look/see_saw.dart';
import 'package:expense_tracker/main.dart' show ExpenseTrackerApp;
import 'package:expense_tracker/models/account.dart';
import 'package:expense_tracker/models/card_rewards.dart';
import 'package:expense_tracker/models/emi_plan.dart';
import 'package:expense_tracker/models/spend_budget.dart';
import 'package:expense_tracker/models/subscription_cycle.dart';
import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/providers/settings_provider.dart';
import 'package:expense_tracker/screens/accounts_screen.dart';
import 'package:expense_tracker/screens/add_transaction_sheet.dart';
import 'package:expense_tracker/screens/app_nav.dart';
import 'package:expense_tracker/screens/card_rewards_page.dart';
import 'package:expense_tracker/screens/classifiers_screen.dart';
import 'package:expense_tracker/screens/cockpit_tabs.dart';
import 'package:expense_tracker/screens/dashboard_screen.dart';
import 'package:expense_tracker/screens/home_screen.dart';
import 'package:expense_tracker/screens/people_screen.dart';
import 'package:expense_tracker/screens/settings_screen.dart';
import 'package:expense_tracker/services/card_rewards.dart';
import 'package:expense_tracker/services/drive_backup_service.dart';
import 'package:expense_tracker/services/launch_actions.dart';
import 'package:expense_tracker/services/reminder_schedule.dart';
import 'package:expense_tracker/services/safe_to_spend.dart';
import 'package:expense_tracker/services/sms_parser.dart';
import 'package:expense_tracker/utils/contrast.dart';
import 'package:expense_tracker/utils/format.dart';
import 'package:expense_tracker/widgets/balance_breakdown.dart';
import 'package:expense_tracker/widgets/big_bills_sheet.dart';
import 'package:expense_tracker/widgets/budget_dialog.dart';
import 'package:expense_tracker/widgets/emi_plan_editor.dart';
import 'package:expense_tracker/widgets/lock_gate.dart';
import 'package:expense_tracker/widgets/reminder_editor_dialog.dart';

/// The new look's Accounts, Rewards, Who owes who, Budgets and Bills. Each
/// action that changes data runs once in Classic and once in New over the
/// same ledger, and must store the same.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // The phone's own font: the test font's letters are twice as wide.
  setUpAll(() async {
    // Beside the engine that runs the test: artifacts/material_fonts.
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
  DateTime inDays(int d) => DateTime(now.year, now.month, now.day + d);
  late FinanceProvider finance;
  late SettingsProvider settings;

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> pumpHome(
    WidgetTester tester, {
    AppLook look = AppLook.map,
    Map<String, Object> prefs = const {},
    Future<void> Function()? seed,
    Size size = const Size(390, 844),
    double textScale = 1,
    bool still = false,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    if (still) {
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
    }
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    SharedPreferences.setMockInitialValues({'look_v1': look.name, ...prefs});
    finance = FinanceProvider();
    settings = SettingsProvider();
    await finance.load();
    await settings.load();
    await seed?.call();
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
            // As the app has it: see 'the app itself holds taps'.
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
    for (var i = 0; i < 25 && f.evaluate().isEmpty; i++) {
      await tester.drag(
        find.byType(Scrollable).hitTestable().last,
        const Offset(0, -250),
        warnIfMissed: false,
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
    await Scrollable.ensureVisible(tester.element(f.first), alignment: 0.5);
    await tester.pump(const Duration(milliseconds: 400));
  }

  Future<void> tap(WidgetTester tester, Finder f) async {
    await reach(tester, f);
    await tester.tap(f.first);
    await settle(tester);
  }

  Future<void> back(WidgetTester tester) async {
    await tester.binding.handlePopRoute();
    await settle(tester);
  }

  Finder button(String label) => find.widgetWithText(LookButton, label);
  Finder said(Pattern words) => find.bySemanticsLabel(words);
  Account named(String name) =>
      finance.accounts.firstWhere((a) => a.name == name);

  /// Everything stored, in words that are the same on two runs: ids in the
  /// order they come and no clock times.
  String stored() {
    final ids = <String, String>{};
    return jsonEncode([finance.exportData(), settings.toBackupMap()])
        .replaceAllMapped(
          RegExp(r'[a-z]+_\d{12,}(_\d+)?|"(g|manual:)?\d{13,}[-_\d]*"'),
          (m) => ids.putIfAbsent(m[0]!, () => 'id${ids.length}'),
        )
        .replaceAll(RegExp(r'T\d\d:\d\d:\d\d(\.\d+)?Z?'), '')
        .replaceAll(RegExp(r'"exportedAt":"[^"]*"'), '');
  }

  /// Runs an action in Classic and in New over the same [seed]. Both change
  /// something, store the same, and with [undo] go back to how it was.
  void paired(
    String name, {
    required Future<void> Function() seed,
    required Future<void> Function(WidgetTester tester) classic,
    required Future<void> Function(WidgetTester tester) modern,
    String? says,
    bool undo = true,
    Map<String, Object> prefs = const {},
  }) => testWidgets('Classic and New store the same: $name', (tester) async {
    final after = <String>[];
    final undone = <String>[];
    for (final look in [AppLook.classic, AppLook.map]) {
      await pumpHome(tester, look: look, seed: seed, prefs: prefs);
      final before = stored();
      await (look == AppLook.classic ? classic : modern)(tester);
      expect(stored(), isNot(before), reason: '$look changed nothing');
      after.add(stored());
      if (says != null) expect(find.text(says), findsWidgets, reason: '$look');
      if (undo) {
        await tester.tap(find.text('Undo').last);
        await settle(tester);
        expect(stored(), before, reason: 'Undo in $look');
        undone.add(stored());
      }
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 6));
    }
    expect(after[1], after[0]);
    if (undo) expect(undone[1], undone[0]);
  });

  Future<String> spend(
    String payee,
    double amount, {
    String category = 'food',
    DateTime? date,
    String? on,
    List<String> tags = const [],
  }) async {
    final id = await finance.addTransaction(
      type: TxType.expense,
      categoryId: category,
      amount: amount,
      note: payee,
      payee: payee,
      tags: tags,
      date: date ?? DateTime(now.year, now.month, 1, 0, 0, 1),
    );
    if (on != null) await finance.assignAccount(id, on);
    return id;
  }

  Future<void> lent(String name, double amount, {int daysAgo = 5}) =>
      finance.addTransaction(
        type: TxType.expense,
        categoryId: kPaidForOthersCategoryId,
        amount: amount,
        note: '',
        date: inDays(-daysAgo),
        people: [SplitShare(name: name, amount: amount)],
      );
  Future<void> borrowed(String name, double amount, {int daysAgo = 4}) =>
      finance.addTransaction(
        type: TxType.income,
        categoryId: kBorrowedCategoryId,
        amount: amount,
        note: '',
        date: inDays(-daysAgo),
        owedTo: SplitShare(name: name, amount: amount),
      );

  /// A bank, cash and a card whose bill is out and due in three days.
  Future<void> accounts() async {
    final bank = await finance.addAccount(
      name: 'Test Bank',
      type: AccountType.bank,
    );
    await finance.setManualBalance(bank, 50000);
    final cash = await finance.addAccount(
      name: 'Test Purse',
      type: AccountType.cash,
    );
    await finance.setManualBalance(cash, 900);
    final card = await finance.addAccount(
      name: 'Test Card',
      type: AccountType.creditCard,
      creditLimit: 100000,
    );
    await finance.setManualBalance(card, 4000);
    await finance.setCardCycle(
      card,
      statementDay: inDays(-6).day,
      dueDay: inDays(3).day,
    );
  }

  Future<void> bill(
    String name, {
    double? amount = 700,
    int days = 0,
    String category = 'bills',
    SubscriptionCycle cycle = SubscriptionCycle.monthly,
    bool autoAdd = false,
    String? account,
  }) => finance.addReminder(
    name: name,
    dayOfMonth: inDays(days).day,
    expectedAmount: amount,
    categoryId: category,
    cycle: cycle,
    anchorMonth: inDays(days).month,
    autoAdd: autoAdd,
    accountId: account,
  );

  group('data', () {
    paired(
      'a card bill marked paid from its page',
      seed: accounts,
      says: 'Test Card bill marked paid',
      classic: (t) async {
        showCardBillActions(home(t), named('Test Card'));
        await settle(t);
        await tap(t, find.textContaining('Mark').first);
      },
      modern: (t) async {
        showLookAccount(home(t), named('Test Card').id);
        await settle(t);
        await tap(t, button('Paid'));
      },
    );

    paired(
      'a card bill marked unpaid',
      seed: () async {
        await accounts();
        await finance.markCardBillPaid(named('Test Card').id, inDays(3));
      },
      says: 'Test Card bill marked unpaid',
      classic: (t) async {
        showCardBillActions(home(t), named('Test Card'));
        await settle(t);
        await tap(t, find.text('Mark unpaid'));
      },
      modern: (t) async {
        goBills(home(t));
        await settle(t);
        await tap(t, button('Mark unpaid'));
      },
    );

    for (final (what, amount) in [('a bill', 700.0), ('no amount', null)]) {
      paired(
        'Paid on Bills, $what',
        seed: () => bill('Test power', amount: amount),
        undo: false,
        classic: (t) async {
          showReminderActions(home(t), finance.reminders.single, inDays(0));
          await settle(t);
          await tap(t, find.text('Mark paid'));
        },
        modern: (t) async {
          goBills(home(t));
          await settle(t);
          await tap(t, button('Paid'));
          expect(find.text('Test power marked paid'), findsOneWidget);
          final paid = stored();
          // The row's own Undo, then Paid again.
          await tap(t, button('Undo'));
          expect(stored(), isNot(paid));
          await tap(t, button('Paid'));
          expect(stored(), paid);
        },
      );
    }

    paired(
      'Paid and Undo on Bills, a payment the app spotted',
      seed: () async {
        for (var m = 1; m <= 4; m++) {
          await spend(
            'Test Tunes',
            119,
            // Due again this month, whatever day it is run on.
            date: DateTime(now.year, now.month - m, math.min(now.day, 28)),
            category: 'entertainment',
          );
        }
      },
      classic: (t) async {
        final hit = finance.reminders;
        expect(hit, isEmpty);
        await showBillsDueSheetFor(t, home(t));
        await tap(t, find.text('Paid'));
      },
      modern: (t) async {
        goBills(home(t));
        await settle(t);
        await tap(t, button('Paid'));
      },
    );

    paired(
      'Add it now',
      seed: () => bill('Test pocket', autoAdd: true, days: 1),
      says: 'Added Test pocket',
      classic: (t) async {
        showReminderActions(home(t), finance.reminders.single, inDays(1));
        await settle(t);
        await tap(t, find.text('Add it now'));
      },
      modern: (t) async {
        goBills(home(t));
        await settle(t);
        // Never a one-tap Paid: it records its own payment.
        expect(button('Paid'), findsNothing);
        await tap(t, find.text('Test pocket'));
        await tap(t, find.text('Add it now'));
      },
    );

    paired(
      'a reminder marked unpaid',
      seed: () async {
        await bill('Test rent');
        await finance.markReminderPaid(finance.reminders.single.id, inDays(0));
      },
      says: 'Marked "Test rent" unpaid',
      classic: (t) async {
        AppNav.instance.openCockpit(home(t), kCockpitTabReminders);
        await settle(t);
        await tap(t, find.text('Mark unpaid'));
      },
      modern: (t) async {
        goBills(home(t));
        await settle(t);
        await tap(t, find.text('All reminders'));
        await tap(t, button('Mark unpaid'));
      },
    );

    paired(
      'a subscription hidden',
      seed: () async {
        for (var m = 1; m <= 4; m++) {
          await spend('Test Tunes', 119, date: inDays(-28 * m));
        }
      },
      says: 'Hid "Test Tunes"',
      classic: (t) async {
        goCockpitSubscriptions(home(t));
        await settle(t);
        await tap(t, find.text('Test Tunes'));
        await tap(t, find.text('Hide'));
      },
      modern: (t) async {
        goCockpitSubscriptions(home(t));
        await settle(t);
        await tap(t, find.text('Test Tunes'));
        await tap(t, find.text('Hide'));
        // Listed apart, with a way back.
        await reach(t, button('Unhide'));
      },
    );

    paired(
      'everything with a person settled from the list',
      seed: () async {
        await lent('Ravi', 800);
        await lent('Ravi', 150, daysAgo: 2);
      },
      says: 'Marked Ravi settled',
      classic: (t) async {
        showPersonSheet(home(t), personKey('Ravi'));
        await settle(t);
        await tap(t, find.byTooltip('Person actions'));
        await tap(t, find.text('Mark all settled'));
      },
      modern: (t) async {
        goPeople(home(t));
        await settle(t);
        // The amount it settles stands beside it.
        expect(find.text('₹950'), findsWidgets);
        await tap(t, button('Settle'));
      },
    );

    paired(
      'one loan settled on the person\'s page',
      seed: () => borrowed('Meera', 420),
      says: 'Marked what you owed Meera settled',
      classic: (t) async {
        showPersonSheet(home(t), personKey('Meera'));
        await settle(t);
        await tap(t, find.text('Settle'));
      },
      modern: (t) async {
        showPersonSheet(home(t), personKey('Meera'));
        await settle(t);
        await tap(t, button('Settle'));
      },
    );

    paired(
      'a payment linked as paid back',
      seed: () async {
        await lent('Ravi', 800);
        await finance.addTransaction(
          type: TxType.income,
          categoryId: 'other_income',
          amount: 800,
          note: 'Test transfer',
          date: inDays(-1),
        );
      },
      says: 'Linked ₹800.00 from Ravi',
      classic: (t) async {
        showPersonSheet(home(t), personKey('Ravi'));
        await settle(t);
        await tap(t, find.byKey(const ValueKey('person-link')));
        await tap(t, find.textContaining('Test transfer'));
      },
      modern: (t) async {
        showPersonSheet(home(t), personKey('Ravi'));
        await settle(t);
        await tap(t, button('Link payment'));
        await tap(t, find.textContaining('Test transfer'));
      },
    );

    Future<void> person(WidgetTester t, String name) async {
      showPersonSheet(home(t), personKey(name));
      await settle(t);
    }

    paired(
      'money paid back, both ways',
      seed: () async {
        await lent('Ravi', 800);
        await borrowed('Meera', 420);
      },
      says: 'Recorded a repayment to Meera',
      classic: (t) async {
        await person(t, 'Meera');
        await tap(t, find.byKey(const ValueKey('person-record')));
        await tap(t, find.byKey(const ValueKey('editor-save')));
      },
      modern: (t) async {
        await person(t, 'Meera');
        await tap(t, button('Pay back'));
        await tap(t, find.text('Save').last);
      },
    );

    paired(
      'money a person paid back',
      seed: () => lent('Ravi', 800),
      says: 'Recorded a repayment from Ravi',
      classic: (t) async {
        await person(t, 'Ravi');
        await tap(t, find.byKey(const ValueKey('person-record')));
        await tap(t, find.byKey(const ValueKey('editor-save')));
      },
      modern: (t) async {
        await person(t, 'Ravi');
        await tap(t, button('Paid me'));
        await tap(t, find.text('Save').last);
      },
    );

    paired(
      'the missing payment check turned off',
      seed: accounts,
      says: 'Missing payment check off',
      classic: (t) async {
        await tap(t, find.text('Accounts').last);
        await tap(t, find.text('Test Bank'));
        await tap(t, find.byTooltip('Account options'));
        await tap(t, find.text('Missing payment check'));
      },
      modern: (t) async {
        showLookAccount(home(t), named('Test Bank').id);
        await settle(t);
        await tap(t, find.text('Missing payment check'));
      },
    );

    paired(
      'a budget made for some categories',
      seed: () => spend('Test lunch', 250),
      undo: false,
      classic: (t) async {
        showBudgetDialog(home(t));
        await settle(t);
        await tap(t, find.text('Monthly budget').last);
        await t.enterText(find.byKey(const ValueKey('budget-name')), 'Eating');
        await t.enterText(find.byKey(const ValueKey('budget-limit')), '6000');
        await tap(t, find.byKey(const ValueKey('budget-what-counts')));
        await tap(t, find.text('Only these'));
        await tap(t, find.text('Food & Dining'));
        await tap(t, find.text('Create budget'));
      },
      modern: (t) async {
        showBudgetDialog(home(t));
        await settle(t);
        await t.enterText(find.byKey(const ValueKey('budget-name')), 'Eating');
        await t.enterText(find.byKey(const ValueKey('budget-limit')), '6000');
        await settle(t);
        // Open from the start.
        await tap(t, find.text('Only these'));
        await tap(t, find.text('Food & Dining'));
        await tap(t, button('Create budget'));
      },
    );

    paired(
      'the monthly budget typed in',
      seed: () => spend('Test lunch', 250),
      undo: false,
      classic: (t) async {
        goCockpitBudgets(home(t));
        await settle(t);
        await t.enterText(find.byType(TextField).first, '45,000');
        await t.testTextInput.receiveAction(TextInputAction.done);
        await settle(t);
      },
      modern: (t) async {
        openLookBudget(home(t));
        await settle(t);
        expect(find.text('None'), findsOneWidget);
        await tap(t, find.widgetWithText(LookChip, 'Type it'));
        await t.enterText(find.byType(TextField).last, '45,000');
        await t.pump();
        await tap(t, find.text('Save'));
        expect(find.text('Budget set to ₹45,000'), findsOneWidget);
        await tap(t, find.text('Undo'));
        expect(settings.monthlyBudget, 0);
        await tap(t, find.widgetWithText(LookChip, '₹500'));
        expect(settings.monthlyBudget, 500);
        expect(find.text('Budget set to ₹500'), findsOneWidget);
        await tap(t, find.widgetWithText(LookChip, 'Type it'));
        await t.enterText(find.byType(TextField).last, '45000');
        await t.pump();
        await tap(t, find.text('Save'));
      },
    );

    paired(
      'a budget\'s limit',
      seed: () async {
        await spend('Test lunch', 700);
        await finance.addBudget(
          name: 'Test food',
          limit: 500,
          mode: BudgetMode.include,
          categoryIds: {'food'},
        );
      },
      undo: false,
      classic: (t) async {
        showBudgetDialog(home(t), existing: finance.budgets.single);
        await settle(t);
        await t.enterText(find.byKey(const ValueKey('budget-limit')), '1000');
        await t.pump();
        await tap(t, find.text('Save'));
      },
      modern: (t) async {
        openLookBudget(home(t), id: finance.budgets.single.id);
        await settle(t);
        final before = stored();
        await tap(t, find.widgetWithText(LookChip, '₹1,000'));
        await tap(t, find.text('Undo'));
        expect(stored(), before);
        await tap(t, find.widgetWithText(LookChip, '₹1,000'));
      },
    );

    paired(
      'a budget deleted from its editor',
      seed: () => finance.addBudget(
        name: 'Test food',
        limit: 500,
        mode: BudgetMode.include,
        categoryIds: {'food'},
      ),
      says: 'Deleted budget "Test food"',
      classic: (t) async {
        goCockpitBudgets(home(t));
        await settle(t);
        await tap(t, find.text('Test food'));
        await tap(t, find.byTooltip('Budget actions'));
        await tap(t, find.text('Delete budget'));
      },
      modern: (t) async {
        goCockpitBudgets(home(t));
        await settle(t);
        await tap(t, find.text('Test food'));
        await tap(t, button('Edit'));
        await tap(t, find.byTooltip('Budget actions'));
        await tap(t, find.text('Delete budget'));
        // Its page has gone with it.
        expect(find.byType(LookBudgetsPage).hitTestable(), findsOneWidget);
      },
    );

    Future<void> card() async {
      await accounts();
      await finance.setCardRewards(
        named('Test Card').id,
        const CardRewards(
          groups: [
            RewardGroup(
              id: 'g1',
              name: 'Test dining',
              categoryIds: {'food'},
              rate: 5,
              cap: 100,
            ),
          ],
          baseRate: 1,
        ),
      );
    }

    Future<void> rewards(WidgetTester t) async {
      openCardRewards(home(t), named('Test Card').id);
      await settle(t);
    }

    for (final (what, words) in [
      ('points in place of cashback', 'Points'),
      ('whole ₹100s only', 'Count whole ₹100s only'),
    ]) {
      paired(
        'rewards, $what',
        seed: card,
        undo: false,
        classic: (t) async {
          await rewards(t);
          await tap(
            t,
            words == 'Points' ? find.text('Points') : find.byType(Switch),
          );
        },
        modern: (t) async {
          await rewards(t);
          await tap(
            t,
            words == 'Points'
                ? find.widgetWithText(LookChip, 'Points')
                : find.text(words),
          );
        },
      );
    }

    paired(
      'rewards, the rate of everything else',
      seed: card,
      undo: false,
      classic: (t) async {
        await rewards(t);
        await t.enterText(find.byType(TextField).first, '2.5');
        await settle(t);
      },
      modern: (t) async {
        await rewards(t);
        await t.enterText(find.byType(TextField).first, '2.5');
        await settle(t);
      },
    );

    paired(
      'an account closed',
      seed: accounts,
      says: 'Closed "Test Bank"',
      classic: (t) async {
        closeAccountFlow(home(t), named('Test Bank'));
        await settle(t);
        await tap(t, find.widgetWithText(FilledButton, 'Close account'));
      },
      modern: (t) async {
        showLookAccount(home(t), named('Test Bank').id);
        await settle(t);
        await tap(t, button('Edit'));
        await tap(t, find.text('Close'));
        await tap(t, find.widgetWithText(FilledButton, 'Close account'));
        // Still there, saying so, with a way back.
        await reach(t, find.text('Reopen'));
      },
    );

    paired(
      'a closed account reopened',
      seed: () async {
        await accounts();
        await finance.closeAccount(named('Test Bank').id);
      },
      undo: false,
      classic: (t) => finance.reopenAccount(named('Test Bank').id),
      modern: (t) async {
        await tap(t, find.text('Accounts').last);
        await tap(t, find.text('Closed accounts'));
        await tap(t, find.text('Test Bank'));
        await tap(t, find.text('Reopen'));
      },
    );

    paired(
      'a bill made in its editor',
      seed: accounts,
      undo: false,
      classic: (t) async {
        showReminderEditor(home(t));
        await settle(t);
        await t.enterText(find.byKey(const ValueKey('reminder-name')), 'Gas');
        await t.enterText(find.byKey(const ValueKey('reminder-amount')), '900');
        await tap(t, find.text('Quarterly'));
        await tap(t, find.text('Create'));
      },
      modern: (t) async {
        goBills(home(t));
        await settle(t);
        await tap(t, button('Add'));
        await t.enterText(find.byKey(const ValueKey('reminder-name')), 'Gas');
        await t.enterText(find.byKey(const ValueKey('reminder-amount')), '900');
        await tap(t, find.text('Every 3 months'));
        await tap(t, button('Create'));
        expect(find.byType(LookBillsPage).hitTestable(), findsOneWidget);
      },
    );

    paired(
      'a trip budget made in its editor',
      seed: () => spend('Test lunch', 250),
      undo: false,
      classic: (t) async {
        showBudgetDialog(home(t));
        await settle(t);
        await tap(t, find.text('Trip or event'));
        await t.enterText(
          find.byKey(const ValueKey('trip-name')),
          'Test hills',
        );
        await t.enterText(find.byKey(const ValueKey('trip-limit')), '9000');
        await t.pump();
        await tap(t, find.text('Create trip budget'));
      },
      modern: (t) async {
        goCockpitBudgets(home(t));
        await settle(t);
        await tap(t, button('Add'));
        // What was typed goes along when the kind changes.
        await t.enterText(
          find.byKey(const ValueKey('budget-name')),
          'Test hills',
        );
        await t.enterText(find.byKey(const ValueKey('budget-limit')), '9000');
        await t.pump();
        await tap(t, find.widgetWithText(LookChip, 'A trip'));
        await tap(t, button('Create trip budget'));
      },
    );

    paired(
      'an EMI made in its editor',
      seed: accounts,
      undo: false,
      classic: (t) => _newEmi(t, () async {
        showEmiPlanEditor(home(t), card: named('Test Card'));
        await settle(t);
      }, tap),
      modern: (t) => _newEmi(t, () async {
        goCockpitEmis(home(t));
        await settle(t);
        await tap(t, button('Add'));
      }, tap),
    );

    for (final type in [
      AccountType.bank,
      AccountType.creditCard,
      AccountType.savings,
      AccountType.wallet,
      AccountType.cash,
    ]) {
      paired(
        'a new account, ${type.name}',
        seed: () async {},
        undo: false,
        classic: (t) async {
          showAddAccountDialog(home(t));
          await settle(t);
          await tap(t, find.byKey(ValueKey('account-type-${type.name}')));
          await t.enterText(find.byKey(const ValueKey('account-name')), 'Mine');
          await t.pump();
          await tap(t, find.text('Create'));
        },
        modern: (t) async {
          await tap(t, find.text('Accounts').last);
          await tap(t, button('Add'));
          await tap(t, find.byKey(ValueKey('account-type-${type.name}')));
          await t.enterText(find.byKey(const ValueKey('account-name')), 'Mine');
          await t.pump();
          await tap(t, button('Create'));
        },
      );
    }

    /// What Classic's More lists for an account, reached in either look.
    Future<void> setting(WidgetTester t, String account, String label) async {
      if (settings.look == AppLook.classic) {
        await tap(t, find.text('Accounts').last);
        await tap(t, find.text(account));
        await tap(t, find.byTooltip('Account options'));
      } else {
        showLookAccount(home(t), named(account).id);
        await settle(t);
        await tap(t, button('Edit'));
      }
      await tap(t, find.text(label).last);
    }

    Future<void> type(WidgetTester t, String text) async {
      await t.enterText(find.byType(TextField).last, text);
      await settle(t);
      await tap(t, find.text('Save').last);
    }

    void same(
      String name, {
      required Future<void> Function() seed,
      required Future<void> Function(WidgetTester t) run,
      String? says,
      bool undo = true,
    }) => paired(
      name,
      seed: seed,
      says: says,
      undo: undo,
      classic: run,
      modern: run,
    );

    Future<void> more() async {
      await accounts();
      final rd = await finance.addAccount(
        name: 'Test RD',
        type: AccountType.savings,
      );
      await finance.setManualBalance(rd, 60000);
      await finance.addAccount(name: 'Test Nest', type: AccountType.bank);
      await finance.addAccount(name: 'Test Tin', type: AccountType.cash);
      await finance.addAccountKey(named('Test Bank').id, 'PLOVER:1234');
      await finance.saveEmiPlan(
        named('Test Card').id,
        EmiPlan(
          id: finance.newEmiPlanId(),
          label: 'Test phone',
          principal: 1200,
          months: 12,
          ratePct: 12,
          firstBill: inDays(6),
          setupDay: inDays(0),
        ),
      );
    }

    for (final (account, label, typed, says) in [
      ('Test Bank', 'Name', 'Test Main', 'Renamed to "Test Main"'),
      (
        'Test Bank',
        'Low balance alert',
        '5000',
        'Low balance alert set below ₹5,000',
      ),
      ('Test RD', 'Savings goal', '90000', 'Goal set to ₹90,000'),
      ('Test Card', 'Credit limit', '150000', 'Credit limit set to ₹1,50,000'),
      ('Test Bank', 'Balance', '48000', null),
      ('Test Card', 'Outstanding', '4500', null),
    ]) {
      same(
        'Edit, $label',
        seed: more,
        says: says,
        run: (t) async {
          await setting(t, account, label);
          await type(t, typed);
        },
      );
    }

    same(
      'Edit, Outstanding typed without the EMI',
      seed: more,
      run: (t) async {
        await setting(t, 'Test Card', 'Outstanding');
        await tap(t, find.byKey(const ValueKey('set-outstanding-emi')));
        await type(t, '4500');
        // 4,500 and the 1,200 not billed yet.
        expect(finance.cardDue(named('Test Card')), closeTo(4500, 0.01));
      },
    );

    same(
      'Edit, statement and due days',
      seed: more,
      says: 'Statement and due days saved',
      run: (t) async {
        await setting(t, 'Test Card', 'Statement and due');
        await tap(t, find.byKey(const ValueKey('cycle-due')));
        // A day beside the one set, which the list opens at.
        final due = inDays(3).day;
        final other = due == 1 ? 2 : due - 1;
        await tap(
          t,
          find.textContaining(RegExp('^$other(st|nd|rd|th)\$')).last,
        );
        await tap(t, find.text('Save').last);
      },
    );

    same(
      'a number unlinked',
      seed: more,
      says: 'Unlinked PLOVER ••1234',
      run: (t) async {
        await setting(t, 'Test Bank', 'Linked numbers');
        await tap(t, find.byTooltip('Unlink'));
      },
    );

    same(
      'a number linked by hand',
      seed: more,
      undo: false,
      run: (t) async {
        await setting(t, 'Test Nest', 'Linked numbers');
        await tap(t, find.text('Add number'));
        await tap(t, find.text('Pick a bank'));
        await tap(t, find.text(SmsTxnParser.knownBankCodes.first).last);
        await t.enterText(find.byType(TextField).last, '4321');
        await settle(t);
        await tap(t, find.widgetWithText(FilledButton, 'Add').last);
        expect(named('Test Nest').linkedByHand, hasLength(1));
      },
    );

    same(
      'another Cash for ATM withdrawals',
      seed: more,
      undo: false,
      run: (t) => setting(t, 'Test Tin', 'Use for ATM withdrawals'),
    );

    same(
      'an account deleted',
      seed: more,
      undo: false,
      run: (t) async {
        await setting(t, 'Test Tin', 'Delete');
        await tap(t, find.widgetWithText(FilledButton, 'Delete'));
        expect(finance.accounts.where((a) => a.name == 'Test Tin'), isEmpty);
      },
    );

    Future<void> merge(WidgetTester t, String label) async {
      await setting(t, 'Test Bank', label);
      await tap(t, find.text('Test Nest').last);
      await tap(t, find.widgetWithText(FilledButton, 'Merge'));
    }

    paired(
      'two accounts merged',
      seed: more,
      undo: false,
      classic: (t) => merge(t, 'Merge'),
      modern: (t) async {
        await merge(t, 'Merge with another account');
        // Its page is about an account that is gone.
        expect(find.byType(LookAccountPage), findsNothing);
      },
    );

    Future<void> pay(WidgetTester t) async {
      await t.enterText(find.byKey(const ValueKey('payment-amount')), '3000');
      await t.pump();
      await tap(t, find.text('Save').last);
    }

    paired(
      'a card payment recorded',
      seed: more,
      says: 'Recorded ₹3,000.00 payment',
      classic: (t) async {
        showCardBillActions(home(t), named('Test Card'));
        await settle(t);
        await tap(t, find.textContaining('Record'));
        await pay(t);
      },
      modern: (t) async {
        showLookAccount(home(t), named('Test Card').id);
        await settle(t);
        await tap(t, find.text('Record a payment'));
        await pay(t);
      },
    );

    same(
      'cash counted, the gap logged as spent',
      seed: accounts,
      run: (t) async {
        await tap(t, find.text('Accounts').last);
        await tap(t, find.text('Count cash'));
        await t.enterText(find.byType(TextField).last, '500');
        await settle(t);
        await tap(t, find.text('Log ₹400 as spent'));
      },
    );

    Future<void> plan(WidgetTester t) async {
      goCockpitEmis(home(t));
      await settle(t);
      await tap(t, find.text('Test phone'));
    }

    same(
      'an EMI plan deleted',
      seed: more,
      says: 'Deleted EMI plan "Test phone"',
      run: (t) async {
        await plan(t);
        await tap(t, find.byTooltip('EMI plan actions'));
        await tap(t, find.text('Delete EMI plan'));
      },
    );

    Future<void> gas(WidgetTester t, String action) async {
      if (settings.look == AppLook.classic) {
        showReminderActions(home(t), finance.reminders.single, inDays(0));
        await settle(t);
      } else {
        goBills(home(t));
        await settle(t);
        await tap(t, find.text('Test gas'));
      }
      await tap(t, find.text(action));
    }

    same(
      'a bill edited',
      seed: () => bill('Test gas'),
      undo: false,
      run: (t) async {
        await gas(t, 'Edit');
        await t.enterText(find.byKey(const ValueKey('reminder-amount')), '950');
        await settle(t);
        await tap(t, find.text('Save').last);
      },
    );

    same(
      'a bill deleted',
      seed: () => bill('Test gas'),
      run: (t) => gas(t, 'Delete'),
    );

    same(
      'a hidden payment shown again',
      seed: () async {
        for (var m = 1; m <= 4; m++) {
          await spend('Test Tunes', 119, date: inDays(-28 * m));
        }
        await settings.hideUpcoming(regularPayments(finance, now).single.key);
      },
      undo: false,
      run: (t) async {
        goCockpitSubscriptions(home(t));
        await settle(t);
        if (settings.look == AppLook.classic) {
          await tap(t, find.text('Hidden (1)'));
        }
        await tap(t, find.text('Unhide'));
      },
    );

    paired(
      'a card\'s rewards removed',
      seed: card,
      says: 'Removed card rewards',
      classic: (t) async {
        await rewards(t);
        await tap(t, find.byTooltip('Rewards actions'));
        await tap(t, find.text('Remove rewards'));
      },
      modern: (t) async {
        await rewards(t);
        await tap(t, find.text('Remove rewards'));
      },
    );

    same(
      'a reward group changed',
      seed: card,
      undo: false,
      run: (t) async {
        await rewards(t);
        await tap(t, find.textContaining('Test dining'));
        await t.enterText(find.byKey(const ValueKey('reward-group-rate')), '4');
        await settle(t);
        await tap(t, find.text('Save').last);
      },
    );

    same(
      'a reward group deleted',
      seed: card,
      says: 'Deleted reward group',
      run: (t) async {
        await rewards(t);
        await tap(t, find.textContaining('Test dining'));
        await tap(t, find.byTooltip('Group actions'));
        await tap(t, find.text('Delete group'));
      },
    );

    Future<void> group(WidgetTester t, Finder add) async {
      await rewards(t);
      await tap(t, add);
      await t.enterText(find.byKey(const ValueKey('reward-group-name')), 'New');
      await t.enterText(find.byKey(const ValueKey('reward-group-rate')), '3');
      await settle(t);
      await tap(t, find.text('Merchant words'));
      await t.enterText(
        find.widgetWithText(TextField, 'Add a merchant word'),
        'kestrel',
      );
      await settle(t);
      await tap(t, find.text('Save').last);
    }

    paired(
      'a reward group added',
      seed: card,
      undo: false,
      classic: (t) => group(t, find.text('Add a group')),
      modern: (t) => group(t, button('Add')),
    );

    for (final (tapped, inNew, amount, person) in [
      ('I lent', 'I lent', 'Amount', 'To'),
      ('I borrowed', 'I borrowed', 'Amount', 'From'),
      ('Someone paid for me', 'They paid', 'Your share', 'Who paid'),
    ]) {
      Future<void> add(WidgetTester t, Finder from, Finder save) async {
        goPeople(home(t));
        await settle(t);
        await tap(t, from);
        for (final (field, value) in [(amount, '640'), (person, 'Asha')]) {
          final f = find.widgetWithText(TextField, field);
          await reach(t, f);
          await t.enterText(f.first, value);
          await settle(t);
        }
        await tap(t, save);
      }

      paired(
        '$tapped, with a name',
        seed: accounts,
        undo: false,
        classic: (t) => add(
          t,
          find.text(tapped),
          find.byKey(const ValueKey('editor-save')),
        ),
        modern: (t) => add(t, button(inNew), button('Save')),
      );
    }

    same(
      'what a person paid extra, settled',
      seed: () async {
        await lent('Ravi', 100);
        await finance.addTransaction(
          type: TxType.income,
          categoryId: kRepaidToMeCategoryId,
          amount: 150,
          note: '',
          date: inDays(-1),
          repaidBy: 'Ravi',
        );
      },
      says: 'Settled the extra Ravi paid',
      run: (t) async {
        showPersonSheet(home(t), personKey('Ravi'));
        await settle(t);
        await tap(t, find.text('Settle'));
      },
    );

    testWidgets('a new debit card draws from the bank picked', (tester) async {
      await pumpHome(tester, seed: accounts);
      showAddAccountDialog(home(tester));
      await settle(tester);
      await tap(tester, find.text('Debit card'));
      await tester.enterText(
        find.byKey(const ValueKey('account-name')),
        'Test Debit',
      );
      await tap(tester, find.text('Draws from'));
      await tap(tester, find.text('Test Bank').last);
      await tap(tester, button('Create'));
      final made = named('Test Debit');
      expect(made.type, AccountType.debitCard);
      expect(finance.linkedAccountOf(made)?.name, 'Test Bank');
    });
  });

  group('one tap', () {
    testWidgets('a second fast tap on Paid lands on nothing', (tester) async {
      await pumpHome(
        tester,
        seed: () async {
          await bill('Test one');
          await bill('Test two');
        },
      );
      goBills(home(tester));
      await settle(tester);
      await reach(tester, button('Paid'));
      final at = tester.getCenter(button('Paid').first);
      await tester.tapAt(at);
      await tester.pump(const Duration(milliseconds: 50));
      // Where Paid stood is Undo now.
      await tester.tapAt(at);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tapAt(at);
      await settle(tester);
      expect(
        finance.reminders.where((r) => r.lastPaidMonth != null),
        hasLength(1),
      );
    });

    testWidgets('a second fast tap on Settle settles one person', (
      tester,
    ) async {
      await pumpHome(
        tester,
        seed: () async {
          await lent('Ravi', 800);
          await lent('Asha', 500);
        },
      );
      goPeople(home(tester));
      await settle(tester);
      await reach(tester, button('Settle'));
      final at = tester.getCenter(button('Settle').first);
      for (var i = 0; i < 3; i++) {
        await tester.tapAt(at);
        await tester.pump(const Duration(milliseconds: 60));
      }
      await settle(tester);
      expect(finance.totalOwed, 500);
    });

    testWidgets('a second fast tap on Unhide shows one payment again', (
      tester,
    ) async {
      await pumpHome(
        tester,
        seed: () async {
          for (var m = 1; m <= 4; m++) {
            await spend('Test Tunes', 119, date: inDays(-28 * m));
            await spend('Test Films', 499, date: inDays(-28 * m));
          }
          for (final h in regularPayments(finance, now)) {
            await settings.hideUpcoming(h.key);
          }
        },
      );
      expect(settings.hiddenUpcoming, hasLength(2));
      goCockpitSubscriptions(home(tester));
      await settle(tester);
      await reach(tester, button('Unhide'));
      final at = tester.getCenter(button('Unhide').first);
      for (var i = 0; i < 6; i++) {
        await tester.tapAt(at);
        await tester.pump(const Duration(milliseconds: 60));
      }
      expect(settings.hiddenUpcoming, hasLength(1));
    });

    testWidgets('a second fast tap on Reopen opens and changes nothing', (
      tester,
    ) async {
      await pumpHome(
        tester,
        seed: () async {
          await accounts();
          await finance.closeAccount(named('Test Bank').id);
        },
      );
      showLookAccount(home(tester), named('Test Bank').id);
      await settle(tester);
      await reach(tester, find.text('Reopen'));
      final at = tester.getCenter(find.text('Reopen'));
      for (var i = 0; i < 5; i++) {
        await tester.tapAt(at);
        await tester.pump(const Duration(milliseconds: 60));
      }
      await settle(tester);
      expect(named('Test Bank').isClosed, isFalse);
      expect(named('Test Bank').gapCheckOff, isFalse);
      expect(find.byType(LookAccountPage).hitTestable(), findsOneWidget);
    });

    testWidgets('a second fast tap on Create makes one account', (
      tester,
    ) async {
      await pumpHome(tester);
      showAddAccountDialog(home(tester));
      await settle(tester);
      await tap(tester, find.text('Cash'));
      await tester.enterText(
        find.byKey(const ValueKey('account-name')),
        'Test Purse',
      );
      await tester.pump();
      final at = tester.getCenter(button('Create'));
      for (var i = 0; i < 3; i++) {
        await tester.tapAt(at);
        await tester.pump(const Duration(milliseconds: 40));
      }
      await settle(tester);
      expect(finance.accounts, hasLength(1));
    });
  });

  group('two fast taps', () {
    Future<void> twice(WidgetTester t, Offset at, int gap) async {
      await t.tapAt(at);
      await t.pump(Duration(milliseconds: gap));
      await t.tapAt(at);
      await settle(t);
    }

    testWidgets('on an action of a bill leave the bills behind alone', (
      tester,
    ) async {
      for (final action in ['Mark paid', 'Delete']) {
        for (final gap in [60, 150, 250]) {
          await pumpHome(
            tester,
            seed: () async {
              for (var i = 0; i < 9; i++) {
                await bill('Bill $i', amount: 100.0 + i);
              }
            },
          );
          goBills(home(tester));
          await settle(tester);
          await tap(tester, find.text('Bill 1'));
          final tile = find.widgetWithText(LookLine, action);
          // Over the Paid buttons of the lines beneath.
          final at = Offset(
            tester.getTopRight(tile).dx - 45,
            tester.getCenter(tile).dy,
          );
          await twice(tester, at, gap);
          expect(
            [
              for (final r in finance.reminders)
                if (r.lastPaidMonth != null) r.name,
            ],
            action == 'Mark paid' ? ['Bill 1'] : isEmpty,
            reason: '$action, $gap ms',
          );
          expect(find.byType(BottomSheet), findsNothing);
          await tester.pumpWidget(const SizedBox());
          await tester.pump(const Duration(seconds: 6));
        }
      }
    });

    testWidgets('on Unlink take one number, and Undo returns it', (
      tester,
    ) async {
      for (final gap in [60, 150, 250]) {
        await pumpHome(
          tester,
          seed: () async {
            await accounts();
            for (final n in ['1234', '5678', '9012']) {
              await finance.addAccountKey(named('Test Bank').id, 'PLOVER:$n');
            }
          },
        );
        showLinkedNumbersSheet(home(tester), named('Test Bank'));
        await settle(tester);
        await twice(
          tester,
          tester.getCenter(find.byTooltip('Unlink').first),
          gap,
        );
        expect(named('Test Bank').keys, hasLength(2), reason: '$gap ms');
        await tap(tester, find.text('Undo'));
        expect(named('Test Bank').keys, hasLength(3));
        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(seconds: 6));
      }
    });

    testWidgets('on a line of a page that closes with it press nothing '
        'beneath', (tester) async {
      await pumpHome(
        tester,
        seed: () async {
          await lent('Ravi', 800);
          await lent('Ravi', 100, daysAgo: 3);
        },
      );
      showPersonSheet(home(tester), personKey('Ravi'));
      await settle(tester);
      await tap(tester, button('More'));
      await twice(tester, tester.getCenter(find.text('Mark all settled')), 100);
      expect(find.text('Marked Ravi settled'), findsOneWidget);
      expect(find.byType(LookPage).hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('the app itself holds taps', (tester) async {
      await tester.pumpWidget(const ExpenseTrackerApp());
      expect(
        tester
            .widget<MaterialApp>(find.byType(MaterialApp))
            .navigatorObservers!
            .whereType<HoldTapsOnClose>(),
        hasLength(1),
      );
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 6));
    });

    testWidgets('a closing sheet holds taps in New, and none in Classic', (
      tester,
    ) async {
      for (final look in AppLook.values) {
        await pumpHome(tester, look: look, seed: () => bill('Test power'));
        showReminderActions(home(tester), finance.reminders.single, inDays(0));
        await settle(tester);
        await tester.tap(find.text('Mark paid'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(
          find.byWidgetPredicate((w) => '${w.runtimeType}' == '_TapHold'),
          look != AppLook.classic ? findsOneWidget : findsNothing,
          reason: look.name,
        );
        await settle(tester);
        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(seconds: 6));
      }
    });

    testWidgets('leave a digit typed right after a pick alone', (tester) async {
      for (final gap in [60, 250, 350]) {
        await pumpHome(
          tester,
          seed: () async {
            for (var i = 0; i < 7; i++) {
              await finance.addAccount(
                name: 'Test Bank $i',
                type: AccountType.bank,
              );
            }
          },
        );
        showAddTransactionSheet(home(tester));
        await settle(tester);
        await tap(tester, find.textContaining(RegExp('^All ')));
        await tester.tap(find.text('Test Bank 1').hitTestable().first);
        for (var ms = 0; ms < gap; ms += 10) {
          await tester.pump(const Duration(milliseconds: 10));
        }
        for (final digit in ['3', '4', '5']) {
          await tester.tap(find.widgetWithText(LookBlock, digit).first);
          await tester.pump(const Duration(milliseconds: 200));
        }
        await settle(tester);
        await tap(tester, find.widgetWithText(LookBlock, 'Food'));
        expect(finance.transactions.single.amount, 345, reason: '$gap ms');
        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(seconds: 6));
      }
    });

    testWidgets('leave Undo and a swipe right after a sheet alone', (
      tester,
    ) async {
      await pumpHome(
        tester,
        seed: () async {
          for (var i = 0; i < 14; i++) {
            await bill('Bill $i', amount: 100.0 + i);
          }
        },
      );
      goBills(home(tester));
      await settle(tester);
      await tap(tester, find.text('Bill 1'));
      await tester.tap(find.text('Mark paid'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      final list = Scrollable.of(tester.element(find.text('Bill 5')));
      final from = list.position.pixels;
      await tester.dragFrom(const Offset(120, 300), const Offset(0, -120));
      await tester.pump(const Duration(milliseconds: 20));
      expect(list.position.pixels, greaterThan(from));
      // The actions are a page now: the toast is up once it has gone.
      await tester.pump(const Duration(milliseconds: 250));
      await tester.tap(find.text('Undo'));
      await settle(tester);
      expect(finance.reminders.where((r) => r.lastPaidMonth != null), isEmpty);
    });

    testWidgets('on an amount of Set to save the first, though the amounts '
        'change under the finger', (tester) async {
      for (final gap in [60, 150, 250]) {
        await pumpHome(tester, prefs: {'monthly_budget_v1': 60000.0});
        openLookBudget(home(tester));
        await settle(tester);
        final chip = find.widgetWithText(LookChip, '₹65,000');
        await reach(tester, chip);
        await twice(tester, tester.getCenter(chip), gap);
        expect(settings.monthlyBudget, 65000, reason: '$gap ms');
        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(seconds: 6));
      }
    });
  });

  group('blocks', () {
    LookTile tile(int i, double money, {String sub = 'Due Mon 28 Dec'}) => (
      key: ValueKey('t$i'),
      name: 'Test Bank $i',
      figure: fmtMoneyTidy(money),
      sub: sub,
      weight: money,
      color: null,
      planet: null,
      striped: i.isEven,
      spoken: 'Test Bank $i',
      onTap: () {},
    );

    testWidgets('none is larger than one with more money, and the rows are '
        'full', (tester) async {
      addTearDown(tester.view.reset);
      tester.view.devicePixelRatio = 1;
      for (final (width, scale) in [(390.0, 1.0), (320.0, 1.3), (320.0, 2.0)]) {
        for (final n in [1, 2, 3, 5, 8]) {
          for (final money in [
            [for (var i = 0; i < n; i++) 90000.0 / (i * i * i + 1)],
            [for (var i = 0; i < n; i++) 5000.0],
            [for (var i = 0; i < n; i++) 9000.0 - i * 700],
            [for (var i = 0; i < n; i++) i == 0 ? 72450.0 : 130.0 + i],
          ]) {
            tester.view.physicalSize = Size(width, 4000);
            await tester.pumpWidget(
              MaterialApp(
                home: MediaQuery(
                  data: MediaQueryData(
                    size: Size(width, 4000),
                    textScaler: TextScaler.linear(scale),
                  ),
                  child: Material(
                    child: SingleChildScrollView(
                      child: LookBlocks([
                        // In no order: the map sorts them.
                        for (final (i, m) in money.indexed.toList().reversed)
                          tile(i, m),
                      ]),
                    ),
                  ),
                ),
              ),
            );
            final why = '$n of $money, $width wide at $scale';
            expect(tester.takeException(), isNull, reason: why);
            final rects = [
              for (var i = 0; i < n; i++)
                tester.getRect(find.byKey(ValueKey('t$i'))),
            ];
            double area(Rect r) => r.width * r.height;
            for (var i = 0; i < n; i++) {
              for (var j = 0; j < n; j++) {
                if (money[i] > money[j]) {
                  expect(
                    area(rects[i]),
                    greaterThanOrEqualTo(area(rects[j]) - 1),
                    reason: '$i and $j, $why',
                  );
                  // Nor wider, in the rows below the first.
                  if (rects[i].top > rects.first.top) {
                    expect(
                      rects[i].width,
                      greaterThanOrEqualTo(rects[j].width - 1),
                      reason: '$i and $j, $why',
                    );
                  }
                }
              }
            }
            // Row by row from edge to edge.
            for (final top in {for (final r in rects) r.top}) {
              final row = [
                for (final r in rects)
                  if (r.top == top) r,
              ]..sort((a, b) => a.left.compareTo(b.left));
              expect(row.first.left, closeTo(12, 0.5), reason: why);
              expect(row.last.right, closeTo(width - 12, 0.5), reason: why);
              expect({for (final r in row) r.height}, hasLength(1));
            }
          }
        }
      }
    });

    testWidgets('of Accounts and Subscriptions go by their money', (
      tester,
    ) async {
      await pumpHome(
        tester,
        seed: () async {
          for (final (name, type, amount) in [
            ('Test Main', AccountType.bank, 72450.0),
            ('Test Nest', AccountType.bank, 18000.0),
            ('Test Purse', AccountType.cash, 2300.0),
            ('Test Blue', AccountType.creditCard, 18739.56),
            ('Test Red', AccountType.creditCard, 6400.0),
          ]) {
            final id = await finance.addAccount(name: name, type: type);
            await finance.setManualBalance(id, amount);
          }
          for (var m = 1; m <= 4; m++) {
            await spend('Test Tunes', 119, date: inDays(-28 * m));
            await spend('Test Films', 499, date: inDays(-28 * m));
            await spend('Test Drawer', 130, date: inDays(-28 * m));
          }
        },
      );
      double area(Finder f) {
        final s = tester.getSize(f);
        return s.width * s.height;
      }

      void falls(List<Finder> blocks) {
        for (var i = 1; i < blocks.length; i++) {
          expect(
            area(blocks[i - 1]),
            greaterThanOrEqualTo(area(blocks[i]) - 1),
            reason: '$i',
          );
        }
      }

      goCockpitSubscriptions(home(tester));
      await settle(tester);
      falls([
        for (final n in ['Films', 'Drawer', 'Tunes'])
          find.widgetWithText(LookBlock, 'Test $n'),
      ]);
    });
  });

  group('Accounts', () {
    testWidgets('every account stands under its kind, and a button shows one '
        'kind alone', (tester) async {
      await pumpHome(
        tester,
        size: const Size(390, 3000),
        seed: () async {
          for (final (name, type, amount) in [
            ('Test Purse', AccountType.cash, 500.0),
            ('Test Main', AccountType.bank, 9000.0),
            ('Test Blue', AccountType.bank, 4000.0),
            ('Test Red', AccountType.creditCard, 1200.0),
            ('Test Debit', AccountType.debitCard, 0.0),
            ('Test Gold', AccountType.savings, 60000.0),
            ('Test Pay', AccountType.wallet, 640.0),
          ]) {
            final id = await finance.addAccount(
              name: name,
              type: type,
              creditLimit: type == AccountType.creditCard ? 50000 : null,
            );
            if (amount > 0) await finance.setManualBalance(id, amount);
          }
        },
      );
      await tap(tester, find.text('Accounts').last);
      Finder part(String kind) => find.byKey(ValueKey('accounts-$kind'));
      Finder at(String name) =>
          find.byKey(ValueKey('account-${named(name).id}'));
      const under = {
        'cash': ['Test Purse'],
        'bank': ['Test Main', 'Test Blue'],
        'creditCard': ['Test Red', 'Test Debit'],
        'savings': ['Test Gold'],
        'wallet': ['Test Pay'],
      };
      var last = 0.0;
      for (final MapEntry(key: kind, value: names) in under.entries) {
        final top = tester.getTopLeft(part(kind)).dy;
        expect(top, greaterThan(last), reason: kind);
        last = top;
        for (final n in names) {
          expect(
            find.descendant(of: part(kind), matching: at(n)),
            findsOneWidget,
            reason: n,
          );
        }
      }
      Finder says(String kind, String words) =>
          find.descendant(of: part(kind), matching: find.text(words));
      expect(says('bank', '₹13,000'), findsOneWidget);
      expect(says('creditCard', '₹1,200 to pay'), findsOneWidget);
      expect(says('cash', 'Count cash'), findsOneWidget);

      await tap(tester, find.widgetWithText(LookChip, 'Cards'));
      expect(part('creditCard'), findsOneWidget);
      for (final kind in ['cash', 'bank', 'savings', 'wallet']) {
        expect(part(kind), findsNothing, reason: kind);
      }
      // A link from elsewhere shows its kind; a debit card is with the cards.
      AppNav.instance.openAccounts(home(tester), type: AccountType.bank);
      await settle(tester);
      expect(part('bank'), findsOneWidget);
      expect(part('creditCard'), findsNothing);
      await tap(tester, at('Test Blue'));
      expect(find.byType(LookAccountPage), findsOneWidget);
      await tester.binding.handlePopRoute();
      await settle(tester);
      expect(part('bank'), findsOneWidget);
      await tap(tester, find.widgetWithText(LookChip, 'All'));
      expect(says('wallet', '₹640, not in the balance'), findsOneWidget);

      // The kind shown goes with its last account.
      await tap(tester, find.widgetWithText(LookChip, 'Savings'));
      await tester.runAsync(() => finance.closeAccount(named('Test Gold').id));
      await settle(tester);
      expect(part('bank'), findsOneWidget);
      await tester.runAsync(() => finance.reopenAccount(named('Test Gold').id));
      await settle(tester);
      expect(part('bank'), findsOneWidget);
      expect(part('savings'), findsOneWidget);
    });

    testWidgets('a link to one kind opens at its top, a widget at them all', (
      tester,
    ) async {
      await pumpHome(
        tester,
        size: const Size(360, 700),
        seed: () async {
          await accounts();
          for (var i = 0; i < 12; i++) {
            await finance.addAccount(
              name: 'Test RD $i',
              type: AccountType.savings,
            );
          }
        },
      );
      await tap(tester, find.text('Accounts').last);
      await reach(tester, find.text('How the balance adds up'));
      AppNav.instance.openAccounts(home(tester), type: AccountType.savings);
      await settle(tester);
      expect(find.text('Test RD 0').hitTestable(), findsOneWidget);
      expect(
        find.widgetWithText(LookChip, 'Savings').hitTestable(),
        findsOneWidget,
      );
      LaunchActions.instance.pending.value = LaunchAction.openAccounts;
      await settle(tester);
      expect(find.byKey(const ValueKey('accounts-bank')), findsOneWidget);
    });

    testWidgets('an account with no payments left says so in every kind', (
      tester,
    ) async {
      await pumpHome(
        tester,
        size: const Size(390, 2600),
        seed: () async {
          await accounts();
          final rd = await finance.addAccount(
            name: 'Test RD',
            type: AccountType.savings,
          );
          await finance.setManualBalance(rd, 60000);
          final debit = await finance.addAccount(
            name: 'Test Debit',
            type: AccountType.debitCard,
          );
          await finance.linkDebitCard(debit, named('Test Bank').id);
          await finance.addAccount(name: 'Test Old', type: AccountType.bank);
          await finance.addAccount(name: 'Test Tin', type: AccountType.cash);
          // Numbers from alerts whose payments have all moved away.
          for (final (n, key) in [
            ('Test Old', '6666'),
            ('Test Card', '7777'),
            ('Test RD', '8888'),
            ('Test Debit', '9999'),
          ]) {
            await finance.addAccountKey(
              named(n).id,
              'PLOVER:$key',
              byHand: false,
            );
          }
        },
      );
      await tap(tester, find.text('Accounts').last);
      expect(finance.savingsBalanceTotal, 0);
      expect(find.text('Not counted. No payments use it'), findsNWidgets(3));
      // It is in no total, so the figure is not red and not in the heading.
      final card = tester.widget<LookMoneyLine>(
        find.byKey(ValueKey('account-${named('Test Card').id}')),
      );
      expect(card.figure, '₹4,000');
      expect(card.figureColor, isNull);
      expect(find.textContaining('to pay'), findsNothing);
      expect(
        find.text('Draws from Test Bank. Not counted. No payments use it'),
        findsOneWidget,
      );
      goBills(home(tester));
      await settle(tester);
      expect(
        find.textContaining('Not counted. No payments use the card'),
        findsWidgets,
      );
      expect(find.textContaining('Already in your balance'), findsNothing);
    });

    testWidgets('below zero with no card says which account is', (
      tester,
    ) async {
      await pumpHome(
        tester,
        seed: () async {
          final id = await finance.addAccount(
            name: 'Test Bank',
            type: AccountType.bank,
          );
          await finance.setManualBalance(id, -500);
        },
      );
      showBalanceBreakdownSheet(home(tester), finance);
      await settle(tester);
      expect(find.text('Test Bank is below zero.'), findsOneWidget);
      expect(find.textContaining('Your cards'), findsNothing);
    });

    testWidgets('Savings and Wallets on Your balance open their part', (
      tester,
    ) async {
      await pumpHome(
        tester,
        size: const Size(390, 600),
        seed: () async {
          await accounts();
          for (final (name, type) in [
            ('Test RD', AccountType.savings),
            ('Test Purse 2', AccountType.wallet),
          ]) {
            final id = await finance.addAccount(name: name, type: type);
            await finance.setManualBalance(id, 700);
          }
        },
      );
      for (final (line, name) in [
        ('Savings', 'Test RD'),
        ('Wallets', 'Test Purse 2'),
      ]) {
        showBalanceBreakdownSheet(home(tester), finance);
        await settle(tester);
        await tap(tester, find.text(line));
        expect(find.byType(LookBalancePage), findsNothing);
        expect(find.textContaining(name).hitTestable(), findsOneWidget);
      }
    });

    testWidgets('shows every kind, and a tap opens its page', (tester) async {
      await pumpHome(
        tester,
        seed: () async {
          await accounts();
          final rd = await finance.addAccount(
            name: 'Test RD',
            type: AccountType.savings,
          );
          await finance.setManualBalance(rd, 60000);
          await finance.setSavingsGoal(rd, 100000);
          await finance.addAccount(
            name: 'Test Wallet',
            type: AccountType.wallet,
          );
          final debit = await finance.addAccount(
            name: 'Test Debit',
            type: AccountType.debitCard,
          );
          await finance.linkDebitCard(debit, named('Test Bank').id);
          final old = await finance.addAccount(
            name: 'Test Old',
            type: AccountType.bank,
          );
          await finance.closeAccount(old);
          await lent('Ravi', 1450);
        },
      );
      await tap(tester, find.text('Accounts').last);
      expect(find.text(fmtMoneyTidy(finance.netWorth)), findsOneWidget);
      final card = tester.widget<LookMoneyLine>(
        find.byKey(ValueKey('account-${named('Test Card').id}')),
      );
      expect(card.figure, '₹4,000');
      final due = inDays(3);
      expect(
        card.sub,
        'Due ${due.year == DateTime.now().year ? fmtCountIn(due) : fmtDate(due)}',
      );
      expect(
        card.figureColor,
        LookColors.of(tester.element(find.text('Cards').first)).out,
      );
      expect(find.text('₹4,000 to pay'), findsOneWidget);
      await reach(tester, find.text('You are owed ₹1,450 in all'));
      expect(find.text('Test Old'), findsNothing);
      for (final name in [
        'Test Bank',
        'Test Purse',
        'Test Card',
        'Test Debit',
        'Test RD',
        'Test Wallet',
      ]) {
        AppNav.instance.openAccounts(home(tester));
        await settle(tester);
        await tap(tester, find.text(name));
        expect(find.byType(LookAccountPage), findsOneWidget, reason: name);
        await back(tester);
      }
      await tap(tester, find.text('Closed accounts'));
      expect(find.text('Test Old'), findsOneWidget);
    });

    testWidgets('a page leaves when its account goes', (tester) async {
      await pumpHome(tester, seed: accounts);
      await tap(tester, find.text('Accounts').last);
      await tap(tester, find.text('Test Purse'));
      await tap(tester, button('Edit'));
      await tap(tester, find.text('Delete'));
      await tap(tester, find.widgetWithText(FilledButton, 'Delete'));
      expect(finance.accounts.where((a) => a.name == 'Test Purse'), isEmpty);
      expect(find.byType(LookAccountPage), findsNothing);
      expect(find.byType(AccountsScreen).hitTestable(), findsOneWidget);
    });

    testWidgets('Edit lists every setting Classic\'s More has', (tester) async {
      for (final name in ['Test Bank', 'Test Card', 'Test Purse']) {
        final lists = <List<String>>[];
        for (final look in [AppLook.classic, AppLook.map]) {
          await pumpHome(tester, look: look, seed: accounts);
          if (look == AppLook.classic) {
            showModalBottomSheet<void>(
              context: home(tester),
              isScrollControlled: true,
              builder: (_) => AccountActionsSheet(account: named(name)),
            );
            await settle(tester);
          } else {
            showLookAccount(home(tester), named(name).id);
            await settle(tester);
            await tap(tester, button('Edit'));
          }
          lists.add([
            for (final t in tester.widgetList<Text>(find.byType(Text)))
              if (t.data != null) t.data!,
          ]);
          await tester.pumpWidget(const SizedBox());
        }
        for (final label in const [
          'Name',
          'Linked numbers',
          'Type',
          'Credit limit',
          'Statement and due dates',
          'Rewards',
          'EMI plans',
          'Outstanding',
          'Balance',
          'Low balance alert',
          'Missing payment check',
        ]) {
          expect(
            lists[1].contains(label),
            lists[0].contains(label),
            reason: '$name: $label',
          );
        }
      }
    });

    testWidgets('the balance page adds up to the balance', (tester) async {
      await pumpHome(tester, seed: accounts);
      showBalanceBreakdownSheet(home(tester), finance);
      await settle(tester);
      expect(find.byType(LookBalancePage), findsOneWidget);
      expect(find.text('₹46,900'), findsOneWidget);
      expect(find.text('₹50,900'), findsOneWidget);
      expect(find.text('Test Card'), findsOneWidget);
      expect(find.text('See what is due'), findsNothing);
    });

    testWidgets('below zero it says so and leads to the bills', (tester) async {
      await pumpHome(
        tester,
        seed: () async {
          await accounts();
          await finance.setManualBalance(named('Test Card').id, 90000);
        },
      );
      showBalanceBreakdownSheet(home(tester), finance);
      await settle(tester);
      expect(
        find.text('Your cards owe more than your banks hold.'),
        findsOneWidget,
      );
      await tap(tester, button('See what is due'));
      expect(find.byType(LookBillsPage), findsOneWidget);
    });

    testWidgets('hidden income stays hidden without accounts', (tester) async {
      await pumpHome(
        tester,
        prefs: {'hide_income_v1': true},
        seed: () async {
          await settings.setHideIncome(true);
          await finance.addTransaction(
            type: TxType.income,
            categoryId: 'salary',
            amount: 7777,
            note: 'Test pay',
            date: inDays(-1),
          );
        },
      );
      showBalanceBreakdownSheet(home(tester), finance);
      await settle(tester);
      expect(find.text(kMaskedAmount), findsOneWidget);
    });
  });

  test('what each reward group earned adds up to the whole', () {
    const a = RewardGroup(id: 'a', categoryIds: {'food'}, rate: 5, cap: 20);
    const b = RewardGroup(id: 'b', categoryIds: {'transport'}, rate: 2);
    final e = estimateRewards(const CardRewards(groups: [a, b], baseRate: 1), [
      (group: a, amount: 1000),
      (group: b, amount: 500),
      (group: null, amount: 300),
    ]);
    expect(e.byGroup, {'a': 20, 'b': 10});
    expect(e.base, 3);
    expect(e.earned, 33);
    expect(e.capped, isTrue);
  });

  group('the see-saw', () {
    Future<double> lean(WidgetTester tester) async {
      final t = tester.widget<Transform>(
        find
            .descendant(
              of: find.byType(SeeSaw),
              matching: find.byType(Transform),
            )
            .first,
      );
      return t.transform.storage[1];
    }

    test('leans to the heavier side, level when even or empty', () {
      expect(seeSawTilt(0, 0), 0);
      expect(seeSawTilt(500, 500), 0);
      expect(seeSawTilt(800, 420), lessThan(0));
      expect(seeSawTilt(100, 420), greaterThan(0));
      expect(seeSawTilt(800, 0), -11);
      expect(seeSawTilt(0, 1), 11);
    });

    testWidgets('settles once, never past its place, and not again', (
      tester,
    ) async {
      await pumpHome(tester, seed: () => lent('Ravi', 800));
      goPeople(home(tester));
      await tester.pump();
      final seen = <double>[];
      for (var i = 0; i < 40; i++) {
        await tester.pump(const Duration(milliseconds: 40));
        if (find.byType(SeeSaw).evaluate().isNotEmpty) {
          seen.add(await lean(tester));
        }
      }
      for (var i = 1; i < seen.length; i++) {
        expect(seen[i], lessThanOrEqualTo(seen[i - 1] + 1e-9));
      }
      final still = seen.last;
      // A change elsewhere does not play it again.
      await finance.addSavedTag('Test', null);
      await tester.pump();
      expect(await lean(tester), still);
    });

    testWidgets('stands still with Remove animations', (tester) async {
      await pumpHome(tester, still: true, seed: () => lent('Ravi', 800));
      goPeople(home(tester));
      await tester.pump();
      await tester.pump();
      final first = await lean(tester);
      await settle(tester);
      expect(await lean(tester), first);
      expect(first, lessThan(0));
    });

    testWidgets('one, twelve, even, one side, long names, nobody: fits', (
      tester,
    ) async {
      final names = [for (var i = 0; i < 12; i++) 'Test Person $i'];
      for (final (left, right) in [
        ([('Ravi', 800.0)], <(String, double)>[]),
        (<(String, double)>[], [('Meera', 420.0)]),
        ([('Ravi', 500.0)], [('Meera', 500.0)]),
        (
          [('Venkatasubramaniam Raghunathan', 99999.0), ('Al', 1.0)],
          [('Maximilienne Featherstonehaugh', 420.0)],
        ),
        (
          [for (var i = 0; i < 8; i++) (names[i], 100.0 + i * 90)],
          [for (var i = 8; i < 12; i++) (names[i], 60.0 + i * 40)],
        ),
        (<(String, double)>[], <(String, double)>[]),
      ]) {
        for (final (width, scale) in [(390.0, 1.0), (320.0, 2.0)]) {
          await pumpHome(
            tester,
            size: Size(width, 700),
            textScale: scale,
            seed: () async {
              for (final (n, a) in left) {
                await lent(n, a);
              }
              for (final (n, a) in right) {
                await borrowed(n, a);
              }
            },
          );
          goPeople(home(tester));
          await settle(tester);
          await settle(tester);
          expect(tester.takeException(), isNull);
          // Every block on the page, and one as big as a finger.
          for (final block
              in find
                  .descendant(
                    of: find.byType(SeeSaw),
                    matching: find.byType(InkWell),
                  )
                  .evaluate()) {
            final rect = tester.getRect(find.byWidget(block.widget));
            expect(rect.left, greaterThanOrEqualTo(-0.5));
            expect(rect.right, lessThanOrEqualTo(width + 0.5));
            expect(
              (block.renderObject! as RenderBox).size.shortestSide,
              greaterThanOrEqualTo(48),
            );
          }
          if (left.isEmpty && right.isEmpty) {
            expect(find.text('Nobody owes anything right now.'), findsWidgets);
          }
          if (left.length == 8) {
            expect(
              said(RegExp('more people, in the list below')),
              findsWidgets,
            );
          }
          await tester.pumpWidget(const SizedBox());
        }
      }
    });

    testWidgets('a block opens the person; Pay starts at what is owed', (
      tester,
    ) async {
      await pumpHome(tester, seed: () => borrowed('Meera', 420));
      goPeople(home(tester));
      await settle(tester);
      await tester.tap(said('You owe Meera ₹420'));
      await settle(tester);
      expect(find.text('You owe Meera'), findsWidgets);
      await back(tester);
      await tap(tester, button('Pay'));
      // Nothing is recorded by the tap itself.
      expect(finance.totalYouOwe, 420);
      expect(tester.takeException(), isNull);
    });
  });

  group('Who owes who', () {
    testWidgets('sides equal in paise are even', (tester) async {
      await pumpHome(
        tester,
        seed: () async {
          await lent('Ravi', 100.10);
          await lent('Asha', 200.20);
          await borrowed('Meera', 300.30);
        },
      );
      goPeople(home(tester));
      await settle(tester);
      expect(
        find.text('to pay or to get. The two sides are even.'),
        findsOneWidget,
      );
    });

    testWidgets('settling someone owed both ways names both amounts', (
      tester,
    ) async {
      await pumpHome(
        tester,
        seed: () async {
          await lent('Ravi', 800, daysAgo: 7);
          await borrowed('Ravi', 500);
        },
      );
      goPeople(home(tester));
      await settle(tester);
      expect(find.textContaining(', 2 open'), findsOneWidget);
      final before = stored();
      await tap(tester, button('Settle'));
      expect(
        find.text('Settled ₹800 Ravi owed you and ₹500 you owed Ravi'),
        findsOneWidget,
      );
      await tap(tester, find.text('Undo'));
      expect(stored(), before);
    });
  });

  group('Budgets', () {
    Finder chip(String label) => find.widgetWithText(LookChip, label);

    testWidgets('Set to offers amounts beside a limit that holds', (
      tester,
    ) async {
      for (final (limit, spent, offered) in [
        (60000.0, 25487.0, ['₹55,000', '₹65,000', '₹70,000']),
        (60000.0, 57000.0, ['₹65,000', '₹70,000']),
        (3000.0, 700.0, ['₹2,500', '₹3,500', '₹4,000']),
        (12500.0, 700.0, ['₹12,000', '₹13,000', '₹14,000']),
        // Over it, or none: from what is spent, as before.
        (3000.0, 3590.0, ['₹4,000', '₹4,500', '₹5,000']),
        (0.0, 3590.0, ['₹4,000', '₹4,500', '₹5,000']),
      ]) {
        await pumpHome(
          tester,
          prefs: {'monthly_budget_v1': limit},
          seed: () => spend('Test lunch', spent),
        );
        openLookBudget(home(tester));
        await settle(tester);
        expect(
          [
            for (final c in tester.widgetList<LookChip>(find.byType(LookChip)))
              c.label,
          ],
          [...offered, 'Type it'],
          reason: '$spent of $limit',
        );
        await tap(tester, chip(offered.first));
        expect(fmtMoneyWhole(settings.monthlyBudget), offered.first);
        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(seconds: 6));
      }
    });

    testWidgets('one or two categories are named', (tester) async {
      await pumpHome(
        tester,
        seed: () async {
          for (final (name, mode, ids) in [
            ('Test one', BudgetMode.include, {'food'}),
            ('Test two', BudgetMode.include, {'food', 'transport'}),
            ('Test not', BudgetMode.exclude, {'shopping'}),
            ('Test three', BudgetMode.include, {'food', 'bills', 'health'}),
          ]) {
            await finance.addBudget(
              name: name,
              limit: 500,
              mode: mode,
              categoryIds: ids,
            );
          }
        },
      );
      goCockpitBudgets(home(tester));
      await settle(tester);
      for (final words in [
        'Only Food & Dining',
        'Only Food & Dining and Transport',
        'All except Shopping',
        'Only 3 categories',
      ]) {
        expect(find.textContaining(RegExp('\\. $words\$')), findsOneWidget);
      }
      await tap(tester, find.text('Test one'));
      await reach(tester, find.textContaining('Only Food & Dining.'));
    });

    testWidgets('lists the monthly one, your own and every trip', (
      tester,
    ) async {
      await pumpHome(
        tester,
        prefs: {'monthly_budget_v1': 1000.0},
        seed: () async {
          await spend('Test lunch', 1250);
          await finance.addBudget(
            name: 'Test food',
            limit: 2500,
            mode: BudgetMode.include,
            categoryIds: {'food'},
          );
          for (final (name, from, to) in [
            ('Test now', -1, 2),
            ('Test soon', 5, 8),
            ('Test over', -40, -30),
          ]) {
            await finance.addBudget(
              name: name,
              limit: 900,
              mode: BudgetMode.include,
              categoryIds: const {},
              tag: name,
              range: DateTimeRange(start: inDays(from), end: inDays(to)),
            );
          }
        },
      );
      goCockpitBudgets(home(tester));
      await settle(tester);
      expect(find.text('over the ₹1,000 budget'), findsOneWidget);
      expect(find.text('125%'), findsOneWidget);
      expect(find.text('50%'), findsOneWidget);
      for (final name in ['Test food', 'Test now', 'Test soon', 'Test over']) {
        await reach(tester, find.text(name));
      }
      expect(find.textContaining('Starts in 5 days'), findsOneWidget);
      expect(find.textContaining('a day'), findsNothing);
      await tap(tester, find.text('Test now'));
      expect(find.textContaining('a day'), findsNothing);
    });

    testWidgets('a past month opens on its own, with no limit to set', (
      tester,
    ) async {
      final before = DateTime(now.year, now.month - 1, 3);
      await pumpHome(
        tester,
        prefs: {'monthly_budget_v1': 1000.0},
        seed: () => spend('Test lunch', 400, date: before),
      );
      openLookBudget(home(tester));
      await settle(tester);
      await tap(tester, find.text(fmtMonth(before)));
      expect(find.text('Monthly, ${fmtMonth(before)}'), findsOneWidget);
      expect(find.text('spent of ₹1,000'), findsOneWidget);
      expect(find.text('Set to'), findsNothing);
      await tap(tester, find.text('Payments'));
      expect(find.text('Test lunch'), findsOneWidget);
    });
  });

  group('Bills', () {
    Future<void> everything() async {
      await accounts();
      await spend('Test lunch', 250);
      await bill('Test rent', amount: 18000, days: 0);
      await bill('Test power', amount: null);
      await bill('Test insurance', days: 200, cycle: SubscriptionCycle.yearly);
      await finance.saveEmiPlan(
        named('Test Card').id,
        EmiPlan(
          id: finance.newEmiPlanId(),
          label: 'Test phone',
          principal: 1200,
          months: 12,
          ratePct: 12,
          firstBill: inDays(6),
          setupDay: inDays(0),
        ),
      );
    }

    const tall = Size(420, 5000);
    LookMoneyLine line(WidgetTester t, String title) =>
        t.widget(find.widgetWithText(LookMoneyLine, title));
    Iterable<String> calendar(WidgetTester t) => [
      for (final b in t.widgetList<LookBlock>(find.byType(LookBlock)))
        if (b.label.contains(RegExp(r'\d bills?'))) b.label,
    ];

    testWidgets('a reminder about a card\'s bill is that bill, once', (
      tester,
    ) async {
      for (final (name, category) in [
        ('Test Card payment', 'bills'),
        ('Pay Test Card', kCardBillCategoryId),
      ]) {
        await pumpHome(
          tester,
          size: tall,
          seed: () async {
            await accounts();
            await bill(name, amount: 4000, days: 3, category: category);
          },
        );
        goBills(home(tester));
        await settle(tester);
        final sub = line(tester, name).sub;
        expect(sub, contains('The same as a bill listed here'));
        expect(sub, isNot(contains('savings')));
        await tap(tester, find.text('Show as a calendar'));
        expect(calendar(tester), hasLength(1));
        expect(calendar(tester).single, contains('1 bill, ₹4,000'));
        await tester.pumpWidget(const SizedBox());
      }
    });

    testWidgets('lists a bill of the coming month with no amount, and a card '
        'the app does not know as a bill', (tester) async {
      await pumpHome(
        tester,
        size: tall,
        seed: () async {
          await accounts();
          await bill('Test blank', amount: null, days: 10);
          await bill('Test far', amount: null, days: 20);
          await bill(
            'Pay Quill card',
            amount: 900,
            days: 7,
            category: kCardBillCategoryId,
          );
        },
      );
      goBills(home(tester));
      await settle(tester);
      expect(line(tester, 'Test blank').sub, contains('No amount set'));
      expect(line(tester, 'Test far').sub, contains('No amount set'));
      expect(line(tester, 'Pay Quill card').sub, isNot(contains('savings')));
    });

    testWidgets('paid, marked unpaid and paid again, a bill shows once', (
      tester,
    ) async {
      await pumpHome(tester, size: tall, seed: accounts);
      goBills(home(tester));
      await settle(tester);
      for (final label in ['Paid', 'Mark unpaid', 'Paid']) {
        await tap(tester, button(label));
      }
      expect(find.text('Marked paid'), findsOneWidget);
      await tap(tester, button('Undo'));
      expect(find.text('Marked paid'), findsNothing);
      expect(button('Paid'), findsOneWidget);
    }, skip: inDays(3).month != now.month);

    testWidgets('a bill an alert pays while its actions are open', (
      tester,
    ) async {
      await pumpHome(tester, seed: () => bill('Test power'));
      goBills(home(tester));
      await settle(tester);
      await tap(tester, find.text('Test power'));
      final r = finance.reminders.single;
      await finance.markReminderPaid(r.id, inDays(0));
      await settle(tester);
      final paid = stored();
      await tap(tester, find.text('Mark paid'));
      expect(tester.takeException(), isNull);
      expect(find.text('Test power marked paid'), findsOneWidget);
      // Undo takes back this tap, not the alert's mark.
      await tap(tester, find.text('Undo'));
      expect(stored(), paid);
    });

    testWidgets('All reminders masks money in while income is hidden', (
      tester,
    ) async {
      await pumpHome(
        tester,
        seed: () async {
          await settings.setHideIncome(true);
          await bill('Test pay', amount: 7777, category: 'salary', days: 2);
          await bill('Test rent', amount: 900);
        },
      );
      goBills(home(tester));
      await settle(tester);
      await tap(tester, find.text('All reminders'));
      expect(line(tester, 'Test pay').figure, kMaskedAmount);
      expect(line(tester, 'Test rent').figure, '₹900');
    });

    testWidgets('the tile and the page count the same bills', (tester) async {
      await pumpHome(tester, seed: everything);
      final tile = find.textContaining(RegExp(r'^\d+ bills? due$'));
      final words = tester.widget<Text>(tile).data!;
      await tap(tester, tile);
      expect(find.textContaining('$words by '), findsOneWidget);
      final n = int.parse(words.split(' ').first);
      expect(
        n,
        everyBillThisMonth(
          finance,
          computeSafeToSpend(
            finance,
            cap: 1,
            patterns: regularPayments(finance, now),
            hidden: const {},
            now: now,
          )!.bills,
          now,
        ).length,
      );
      for (final name in ['Test rent', 'Test power', 'Test Card bill']) {
        await reach(tester, find.text(name));
      }
      await back(tester);
      expect(find.byType(MapMonth).hitTestable(), findsOneWidget);
    });

    testWidgets('the lowest balance is Classic\'s own', (tester) async {
      await pumpHome(tester, look: AppLook.classic, seed: everything);
      LaunchActions.instance.pending.value = LaunchAction.openAhead;
      await settle(tester);
      await settle(tester);
      final low = find.textContaining(RegExp('^Lowest · '));
      final classic = tester
          .widgetList<Text>(
            find.descendant(
              of: find.ancestor(of: low, matching: find.byType(Column)).first,
              matching: find.byType(Text),
            ),
          )
          .last
          .data!;
      await tester.runAsync(() => settings.setLook(AppLook.map));
      await settle(tester);
      goBills(home(tester));
      await settle(tester);
      expect(
        tester
            .widget<LookFigure>(find.byType(LookFigure).hitTestable().first)
            .figure,
        classic,
      );
    });

    testWidgets('a later date waits for the earlier one', (tester) async {
      // Yesterday's, so the next one is inside the 31 days. On the 1st that
      // is last month's, before the reminder was made: today's then.
      await pumpHome(
        tester,
        seed: () => bill('Test rent', amount: 500, days: now.day == 1 ? 0 : -1),
      );
      goBills(home(tester));
      await settle(tester);
      final marks = BillMarks(finance, now);
      final later = DueBill(
        due: reminderDueDatesBetween(
          finance.reminders.single,
          inDays(1),
          inDays(35),
        ).first,
        label: 'Test rent',
        amount: 500,
        reminderId: finance.reminders.single.id,
      );
      final first = marks.payFirstFor(later);
      expect(first, startsWith('Mark '));
      if (now.day > 1) expect(find.textContaining(first!), findsWidgets);
    });

    testWidgets('all reminders, the calendar and the big bills', (
      tester,
    ) async {
      await pumpHome(tester, seed: everything);
      goBills(home(tester));
      await settle(tester);
      await tap(tester, find.text('All reminders'));
      for (final name in ['Test rent', 'Test power', 'Test insurance']) {
        expect(find.text(name), findsOneWidget);
      }
      await back(tester);
      await tap(tester, find.text('Show as a calendar'));
      expect(settings.aheadCalendar, isFalse);
      await tester.tap(said(RegExp('^Today, .* bills?, ')));
      await settle(tester);
      expect(find.text('Due'), findsOneWidget);
      expect(find.text('Test rent'), findsOneWidget);
      await back(tester);
      await back(tester);
      await tap(tester, find.text('Big bills ahead'));
      expect(find.byType(BigBillsStrip), findsOneWidget);
      expect(find.text('Test insurance'), findsOneWidget);
    });

    testWidgets('money in is masked while income is hidden', (tester) async {
      await pumpHome(
        tester,
        seed: () async {
          await settings.setHideIncome(true);
          await bill('Test pay', amount: 7777, category: 'salary', days: 2);
          await spend('Test lunch', 100);
        },
      );
      goBills(home(tester));
      await settle(tester);
      await reach(tester, find.text('Test pay'));
      expect(find.text(kMaskedAmount), findsWidgets);
      expect(find.text('+₹7,777'), findsNothing);
    });
  });

  group('links and widgets', () {
    Future<void> data() async {
      await accounts();
      await spend('Test lunch', 250);
      await bill('Test rent');
      await bill('Test insurance', days: 40, cycle: SubscriptionCycle.yearly);
      await finance.addBudget(
        name: 'Test food',
        limit: 500,
        mode: BudgetMode.include,
        categoryIds: {'food'},
      );
    }

    const prefs = <String, Object>{'monthly_budget_v1': 9000.0};
    final lands = {
      LaunchAction.openBudget: ('Monthly budget', '₹8,750 left'),
      LaunchAction.openBudgets: ('Budgets', 'Test food'),
      LaunchAction.openUpcoming: ('Bills', 'Test rent'),
      LaunchAction.openBigBills: ('Big bills ahead', 'Test insurance'),
      LaunchAction.openAhead: ('Bills', 'Coming up'),
    };
    void landed(LaunchAction action) {
      final (title, about) = lands[action]!;
      expect(find.text(title).hitTestable(), findsOneWidget);
      expect(find.text(about).hitTestable(), findsOneWidget);
      if (action == LaunchAction.openAhead) {
        expect(
          find.textContaining('is the lowest your balance gets').hitTestable(),
          findsOneWidget,
        );
      }
    }

    for (final action in lands.keys) {
      testWidgets('New, ${action.name} on the map: its own page, once, and '
          'Back is the map', (tester) async {
        await pumpHome(tester, prefs: prefs, seed: data);
        for (var i = 0; i < 2; i++) {
          LaunchActions.instance.pending.value = action;
          await settle(tester);
          landed(action);
        }
        await back(tester);
        expect(find.byType(MapMonth).hitTestable(), findsOneWidget);
        expect(find.byType(DashboardScreen).hitTestable(), findsNothing);
        expect(tester.takeException(), isNull);
      });

      testWidgets('New, ${action.name} starts the app: the same', (
        tester,
      ) async {
        LaunchActions.instance.pending.value = action;
        await pumpHome(tester, prefs: prefs, seed: data);
        await settle(tester);
        landed(action);
        await back(tester);
        expect(find.byType(MapMonth).hitTestable(), findsOneWidget);
      });

      testWidgets('New, ${action.name} waits for the app lock', (tester) async {
        appLocked.value = true;
        LaunchActions.instance.pending.value = action;
        await pumpHome(tester, prefs: prefs, seed: data);
        await settle(tester);
        expect(find.byType(LookPage), findsNothing);
        expect(LaunchActions.instance.pending.value, action);
        appLocked.value = false;
        await settle(tester);
        landed(action);
        await back(tester);
        expect(find.byType(MapMonth).hitTestable(), findsOneWidget);
      });
    }

    for (final action in [
      ...lands.keys,
      LaunchAction.openRecap,
      LaunchAction.openPace,
      LaunchAction.openBreakdown,
      LaunchAction.openThisWeek,
      LaunchAction.openHeatmap,
    ]) {
      testWidgets('Classic, ${action.name}: the Dashboard, as ever', (
        tester,
      ) async {
        await pumpHome(tester, look: AppLook.classic, prefs: prefs, seed: data);
        LaunchActions.instance.pending.value = action;
        await settle(tester);
        await settle(tester);
        expect(find.byType(DashboardScreen), findsOneWidget);
        expect(find.byType(LookPage), findsNothing);
        final sheet =
            action == LaunchAction.openBigBills ||
            action == LaunchAction.openThisWeek;
        expect(find.byType(BottomSheet), sheet ? findsWidgets : findsNothing);
        final section = switch (action) {
          LaunchAction.openBudget => '₹9,000',
          LaunchAction.openBudgets => 'Test food',
          LaunchAction.openUpcoming => 'Next 7 days',
          LaunchAction.openAhead => 'Expected balance',
          LaunchAction.openBigBills => 'Big bills ahead',
          _ => null,
        };
        if (section != null) {
          expect(find.textContaining(section).hitTestable(), findsWidgets);
        }
      });
    }

    testWidgets('the menus and jumps open the New pages', (tester) async {
      await pumpHome(tester, prefs: prefs, seed: data);
      final context = home(tester);
      for (final (go, page) in [
        (goCockpitBudgets, LookBudgetsPage),
        (goCockpitSubscriptions, LookBillsPage),
        (goCockpitEmis, LookBillsPage),
        (goBills, LookBillsPage),
      ]) {
        go(context);
        await settle(tester);
        expect(find.byType(page), findsOneWidget);
        expect(find.byType(CockpitGroupPage), findsNothing);
        await back(tester);
        expect(find.byType(MapMonth).hitTestable(), findsOneWidget);
      }
      AppNav.instance.openCockpit(context, kCockpitTabRules);
      await settle(tester);
      // A page over the map, with no Cockpit under it: Settings lists it all.
      expect(find.text('Your rules'), findsOneWidget);
      expect(find.byType(TabBar), findsNothing);
      await back(tester);
      expect(find.byType(MapMonth).hitTestable(), findsOneWidget);
      Navigator.of(
        context,
      ).push(MaterialPageRoute<void>(builder: (_) => const SettingsScreen()));
      await settle(tester);
      await tap(tester, find.text('EMIs'));
      expect(find.text('No EMI plans'), findsOneWidget);
    });

    testWidgets('what is left on the map opens the budget of the month shown', (
      tester,
    ) async {
      final before = DateTime(now.year, now.month - 1, 3);
      await pumpHome(
        tester,
        prefs: prefs,
        seed: () async {
          await data();
          await spend('Test old lunch', 400, date: before);
        },
      );
      await tap(tester, find.byTooltip('Previous month'));
      await tap(tester, find.textContaining('of ₹9,000'));
      expect(find.text('Monthly, ${fmtMonth(before)}'), findsOneWidget);
      expect(find.text('₹400'), findsWidgets);
      await back(tester);
      expect(find.byType(MapMonth).hitTestable(), findsOneWidget);
    });

    testWidgets('a card\'s widget opens the card\'s page', (tester) async {
      await pumpHome(tester, prefs: prefs, seed: data);
      LaunchActions.instance.onNotificationPayload(
        '$kOpenCardLaunchPrefix${named('Test Card').id}',
      );
      await settle(tester);
      await settle(tester);
      expect(find.byType(LookAccountPage), findsOneWidget);
      expect(find.text('Next bill'), findsOneWidget);
    });
  });

  group('reading', () {
    Future<void> full() async {
      await accounts();
      await finance.addAccount(
        name: 'International Cooperative Savings Union',
        type: AccountType.bank,
      );
      await lent('Venkatasubramaniam Raghunathan', 125000);
      await borrowed('Meera', 420);
      await bill('Test rent', amount: 125000);
      await bill('Test pocket', autoAdd: true, days: 1);
      for (var m = 0; m < 4; m++) {
        await spend('Test Tunes', 119, date: inDays(-28 * m - 3));
      }
      await finance.addBudget(
        name: 'Test food',
        limit: 500,
        mode: BudgetMode.include,
        categoryIds: {'food'},
      );
    }

    /// Every new page, each open over Home while [look] runs.
    Future<void> onEveryPage(
      WidgetTester tester,
      Future<void> Function(String page) look,
    ) async {
      final context = home(tester);
      for (final (name, open) in <(String, void Function())>[
        ('bank', () => showLookAccount(context, named('Test Bank').id)),
        ('card', () => showLookAccount(context, named('Test Card').id)),
        ('balance', () => showBalanceBreakdownSheet(context, finance)),
        ('rewards', () => openCardRewards(context, named('Test Card').id)),
        ('new account', () => showAddAccountDialog(context)),
        (
          'new debit card',
          () =>
              showAddAccountDialog(context, initialType: AccountType.debitCard),
        ),
        ('people', () => goPeople(context)),
        (
          'person',
          () => showPersonSheet(
            context,
            personKey('Venkatasubramaniam Raghunathan'),
          ),
        ),
        ('budgets', () => goCockpitBudgets(context)),
        ('monthly', () => openLookBudget(context)),
        (
          'budget',
          () => openLookBudget(context, id: finance.budgets.single.id),
        ),
        ('new budget', () => showBudgetDialog(context)),
        ('bills', () => goBills(context)),
        ('subscriptions', () => goCockpitSubscriptions(context)),
        ('emis', () => goCockpitEmis(context)),
        ('big bills', () => openLookBigBills(context)),
        ('new bill', () => showReminderEditor(context)),
        ('new emi', () => showEmiPlanEditor(context, card: named('Test Card'))),
      ]) {
        open();
        await settle(tester);
        await look(name);
        expect(tester.takeException(), isNull, reason: name);
        await back(tester);
      }
      // Pages one tap further in.
      for (final (open, way) in <(void Function(), Finder)>[
        (() => showLookAccount(context, named('Test Card').id), button('Edit')),
        (() => goBills(context), find.text('All reminders')),
        (() => goBills(context), find.text('Show as a calendar')),
      ]) {
        open();
        await settle(tester);
        await tap(tester, way);
        await look('$way');
        expect(tester.takeException(), isNull, reason: '$way');
        await back(tester);
        await back(tester);
      }
    }

    testWidgets('every page fits 320 wide with large text, no word broken', (
      tester,
    ) async {
      for (final scale in [1.3, 2.0]) {
        await pumpHome(
          tester,
          size: const Size(320, 640),
          textScale: scale,
          prefs: {'monthly_budget_v1': 60000.0},
          seed: full,
        );
        final broken = <String>{};
        Future<void> read(String page) async {
          for (var i = 0; i < 12; i++) {
            for (final e in find.byType(RichText).evaluate()) {
              final text = e.renderObject! as RenderParagraph;
              final words = text.text.toPlainText();
              for (final m in RegExp(r'[A-Za-z]{2,}').allMatches(words)) {
                final lines = {
                  for (final b in text.getBoxesForSelection(
                    TextSelection(baseOffset: m.start, extentOffset: m.end),
                  ))
                    b.top.round(),
                };
                if (lines.length > 1) broken.add('${m[0]} in "$words", $page');
              }
            }
            await tester.drag(
              find.byType(Scrollable).hitTestable().last,
              const Offset(0, -350),
              warnIfMissed: false,
            );
            await tester.pump(const Duration(milliseconds: 300));
          }
        }

        await tap(tester, find.text('Accounts').last);
        await read('accounts');
        await onEveryPage(tester, read);
        // One name wider than the whole page at twice the size.
        if (scale == 2) {
          broken.removeWhere((b) => b.startsWith('Venkatasubramaniam in'));
        }
        expect(broken, isEmpty, reason: 'at $scale');
        await tester.pumpWidget(const SizedBox());
      }
    });

    testWidgets('a page\'s last line stays clear of the phone\'s buttons', (
      tester,
    ) async {
      const bar = FakeViewPadding(bottom: 48);
      tester.view.viewPadding = bar;
      tester.view.padding = bar;
      await pumpHome(tester, size: const Size(320, 560), seed: full);
      await onEveryPage(tester, (page) async {
        for (var i = 0; i < 12; i++) {
          await tester.drag(
            find.byType(Scrollable).hitTestable().last,
            const Offset(0, -600),
            warnIfMissed: false,
          );
          await tester.pump(const Duration(milliseconds: 100));
        }
        await settle(tester);
        for (final type in [LookButton, LookLine, LookMoneyLine, LookNote]) {
          final all = find.byType(type).hitTestable();
          for (var i = 0; i < all.evaluate().length; i++) {
            expect(
              tester.getRect(all.at(i)).bottom,
              lessThanOrEqualTo(560 - 48),
              reason: '$type on $page',
            );
          }
        }
      });
    });

    test('words on every block colour can be read', () {
      for (final c in const [
        kOwesYou,
        kYouOwe,
        Color(0xFFF3D36B),
        Color(0xFF7FC0FA),
        Color(0xFF6ADBB8),
        Color(0xFFFFB572),
        Color(0xFFDAD9FF),
        Color(0xFF8683F5),
      ]) {
        expect(contrastRatio(c, kBlockInk), greaterThan(4.5));
      }
      for (final look in [LookColors.dark, LookColors.light]) {
        for (final ink in [look.ink, look.mute, look.out, look.income]) {
          expect(contrastRatio(ink, look.bg), greaterThan(4.5));
        }
        expect(contrastRatio(look.ink, look.hatch), greaterThan(4.5));
      }
    });
  });
}

Future<void> _newEmi(
  WidgetTester t,
  Future<void> Function() open,
  Future<void> Function(WidgetTester, Finder) tap,
) async {
  await open();
  for (final (key, value) in [
    ('emi-label', 'Test phone'),
    ('emi-amount', '12000'),
    ('emi-months', '6'),
    ('emi-rate', '12'),
  ]) {
    await t.enterText(find.byKey(ValueKey(key)), value);
  }
  await t.pump();
  await tap(t, find.text('Create'));
}

/// Classic's Due this month, over the bills its budget card lists.
Future<void> showBillsDueSheetFor(WidgetTester t, BuildContext context) async {
  final finance = context.read<FinanceProvider>();
  final settings = context.read<SettingsProvider>();
  showBillsDueSheet(
    context,
    computeSafeToSpend(
      finance,
      cap: 1,
      patterns: regularPayments(finance, DateTime.now()),
      hidden: settings.hiddenUpcoming,
      now: DateTime.now(),
    )!.bills,
  );
  for (var i = 0; i < 12; i++) {
    await t.pump(const Duration(milliseconds: 100));
  }
}
