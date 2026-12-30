import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:scrollable_positioned_list/scrollable_positioned_list.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:expense_tracker/look/look_parts.dart';
import 'package:expense_tracker/look/look_theme.dart';
import 'package:expense_tracker/look/payment_row.dart';
import 'package:expense_tracker/models/account.dart';
import 'package:expense_tracker/models/saved_filter.dart';
import 'package:expense_tracker/models/spend_budget.dart';
import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/providers/settings_provider.dart';
import 'package:expense_tracker/screens/home_app_bar.dart';
import 'package:expense_tracker/screens/home_screen.dart';
import 'package:expense_tracker/screens/people_screen.dart';
import 'package:expense_tracker/screens/transactions_screen.dart';
import 'package:expense_tracker/services/drive_backup_service.dart';
import 'package:expense_tracker/services/launch_actions.dart';
import 'package:expense_tracker/utils/format.dart';
import 'package:expense_tracker/widgets/lock_gate.dart';
import 'package:expense_tracker/widgets/month_picker_sheet.dart';
import 'package:expense_tracker/widgets/review_sheet.dart';

/// v3.1.0's Payments: the month in view as the page's name, the row of four,
/// the Filter page of one line each, Review's one main button, and Who owes
/// who's Paid me.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final now = DateTime.now();
  late FinanceProvider finance;
  late SettingsProvider settings;

  setUp(() {
    setCustomCategories(const []);
    setBuiltinOverrides(const {});
    LaunchActions.instance.resetForTest();
    appLocked.value = false;
  });
  tearDown(() {
    LaunchActions.instance.resetForTest();
    appLocked.value = true;
    debugOnRebuildDirtyWidget = null;
  });

  Future<void> settle(WidgetTester tester, [int frames = 12]) async {
    for (var i = 0; i < frames; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Tx row(
    String id,
    DateTime date, {
    double amount = 100,
    String category = 'food',
    TxType type = TxType.expense,
    bool pending = false,
    String? payee,
    String? key,
  }) => Tx(
    id: id,
    type: type,
    categoryId: category,
    amount: amount,
    note: '',
    payee: payee ?? 'Shop $id',
    date: date,
    pending: pending,
    source: pending ? TxSource.sms : TxSource.manual,
    acctKey: key,
  );

  /// [each] payments in each of the last [months], three a day at most and
  /// none ahead of the clock; an income in each.
  List<Tx> ledger(int months, int each) => [
    for (var m = 0; m < months; m++)
      for (var i = 0; i < each; i++)
        row(
          'm${m}_$i',
          DateTime(
            now.year,
            now.month - m,
            m == 0 ? 1 : 28 - i % 27,
            0,
            i % 60,
          ),
          amount: 100.0 + i,
          category: i == 1 ? 'salary' : 'food',
          type: i == 1 ? TxType.income : TxType.expense,
        ),
  ];

  Future<void> pumpHome(
    WidgetTester tester, {
    List<Tx> rows = const [],
    Future<void> Function()? seed,
    Size size = const Size(390, 844),
    double textScale = 1,
    bool still = false,
    String look = 'map',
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
    SharedPreferences.setMockInitialValues({
      'look_v1': look,
      if (rows.isNotEmpty)
        'transactions_v1': jsonEncode([for (final t in rows) t.toJson()]),
    });
    finance = FinanceProvider();
    settings = SettingsProvider();
    // A ledger this large is read off the main isolate.
    await tester.runAsync(() async {
      await finance.load();
      await settings.load();
      await seed?.call();
    });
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
            navigatorObservers: [HoldTapsOnClose()],
            home: const HomeScreen(),
          ),
        ),
      ),
    );
    await settle(tester);
  }

  Finder said(Pattern words) => find.bySemanticsLabel(words);
  Finder button(String label) => find.widgetWithText(LookButton, label);
  final list = find.byType(ScrollablePositionedList);
  BuildContext home(WidgetTester tester) =>
      tester.element(find.byType(HomeScreen, skipOffstage: false));
  Future<void> tap(WidgetTester tester, Finder f) async {
    await tester.ensureVisible(f);
    await tester.pump();
    await tester.tap(f);
    await settle(tester);
  }

  Future<void> openPayments(WidgetTester tester) =>
      tap(tester, find.text('Payments').last);
  Tx byId(String id) => [
    ...finance.transactions,
    ...finance.pendingTransactions,
  ].firstWhere((t) => t.id == id);

  /// The month the page's top names, as a screen reader hears it.
  Finder top() => find
      .byWidgetPredicate(
        (w) =>
            w is Semantics &&
            RegExp(
              r'^Payments, .*, jump to month$',
            ).hasMatch(w.properties.label ?? ''),
        skipOffstage: false,
      )
      .last;
  String named(WidgetTester tester) => tester
      .widget<Semantics>(top())
      .properties
      .label!
      .replaceAll(RegExp('^Payments, |, jump to month\$'), '');

  /// The month of the first row in sight, from where the rows stand.
  String? inSight(WidgetTester tester) {
    if (list.evaluate().isEmpty) return null;
    final from = tester.getRect(list).top;
    final rows = [
      for (final e
          in find
              .descendant(of: list, matching: find.byType(LookPaymentRow))
              .evaluate())
        if (tester.getRect(find.byWidget(e.widget)) case final r
            when r.bottom > from + 0.5)
          (r.top, (e.widget as LookPaymentRow).tx.date),
    ]..sort((a, b) => a.$1.compareTo(b.$1));
    return rows.isEmpty ? null : fmtMonth(rows.first.$2);
  }

  DateTime back(int m) => DateTime(now.year, now.month - m);

  group('the month in view', () {
    testWidgets('is the page\'s name, follows the list both ways, and says '
        'what went out and came in', (tester) async {
      await pumpHome(tester, rows: ledger(4, 12));
      await openPayments(tester);
      expect(named(tester), fmtMonth(back(0)));
      final seen = <String>{};
      // The name may be one frame behind the rows, and is then right.
      Future<void> run(double by) async {
        for (var i = 0; i < 14; i++) {
          await tester.drag(list, Offset(0, by));
          await tester.pump();
          await tester.pump();
          expect(named(tester), inSight(tester) ?? named(tester));
          seen.add(named(tester));
        }
      }

      await run(-440);
      expect(seen, {for (var m = 0; m < 4; m++) fmtMonth(back(m))});
      // Income of 101, and the eleven others.
      expect(
        find.textContaining(RegExp(r'^₹1,\d+ out, ₹101 in$')),
        findsWidgets,
      );
      seen.clear();
      await run(440);
      expect(seen, contains(fmtMonth(back(0))));
    });

    testWidgets('a jump names the month at once and in every frame till it '
        'lands, with the month in view ticked', (tester) async {
      for (final still in [false, true]) {
        await pumpHome(tester, rows: ledger(14, 40), still: still);
        await openPayments(tester);
        Future<void> jump(int m) async {
          final month = fmtMonth(back(m));
          await tester.tap(top());
          await settle(tester);
          expect(find.text('Jump to month'), findsOneWidget);
          final ticked = tester.widget<LookLine>(
            find.ancestor(
              of: find.byIcon(Icons.check),
              matching: find.byType(LookLine),
            ),
          );
          expect(ticked.title, inSight(tester));
          final line = find.widgetWithText(LookLine, month);
          await tester.drag(find.byType(Scrollable).last, const Offset(0, 900));
          await settle(tester);
          await tester.scrollUntilVisible(
            line,
            100,
            scrollable: find.byType(Scrollable).last,
          );
          await tester.tap(line);
          for (var i = 0; i < 60; i++) {
            await tester.pump(const Duration(milliseconds: 16));
            // Under the sheet, while it closes, it is the month there was.
            if (named(tester) == month) break;
          }
          expect(named(tester), month);
          for (var i = 0; i < 60; i++) {
            await tester.pump(const Duration(milliseconds: 16));
            expect(named(tester), month, reason: 'frame $i, still $still');
          }
          expect(inSight(tester), month);
        }

        await jump(9);
        await jump(3);
        await jump(0);
        expect(find.widgetWithText(LookChip, 'Transfers'), findsOneWidget);
        await tester.pumpWidget(const SizedBox());
      }
    });

    testWidgets('scrolling 2,000 payments draws the top again only on another '
        'month, and never the page', (tester) async {
      await pumpHome(tester, rows: ledger(14, 150));
      await openPayments(tester);
      final drawn = <String, int>{};
      final runs = transactionsPipelineRuns;
      debugOnRebuildDirtyWidget = (e, _) {
        final name = '${e.widget.runtimeType}';
        drawn[name] = (drawn[name] ?? 0) + 1;
      };
      final names = <String>{};
      for (var i = 0; i < 12; i++) {
        await tester.fling(list, const Offset(0, -500), 9000);
        for (var j = 0; j < 40; j++) {
          await tester.pump(const Duration(milliseconds: 16));
        }
        names.add(inSight(tester)!);
      }
      debugOnRebuildDirtyWidget = null;
      expect(names.length, greaterThan(3));
      expect(drawn['TransactionsScreen'], isNull);
      expect(drawn['ListenableBuilder'] ?? 0, lessThan(20));
      expect(drawn['_PaymentsTop'] ?? 0, lessThan(20));
      expect(transactionsPipelineRuns, runs);
    });

    testWidgets('keeps one height and the rows their place as payments are '
        'chosen anywhere, and chooses its month', (tester) async {
      await pumpHome(tester, rows: ledger(4, 12));
      await openPayments(tester);
      for (var i = 0; i < 9; i++) {
        final at = tester.getRect(list).top;
        final rows = {
          for (final e in find.byType(LookPaymentRow).hitTestable().evaluate())
            (e.widget as LookPaymentRow).tx.id: tester.getRect(
              find.byWidget(e.widget),
            ),
        };
        final held = rows.entries.firstWhere(
          (r) => r.value.top > at + 60 && r.value.bottom < 600,
        );
        void still(String when) {
          expect(tester.getRect(list).top, at, reason: '$when, $i');
          for (final MapEntry(key: id, value: rect) in rows.entries) {
            if (rect.bottom > 600) continue;
            expect(
              tester.getRect(find.byKey(ValueKey(id))),
              rect,
              reason: '$when, $i',
            );
          }
        }

        await tester.longPressAt(held.value.centerRight - const Offset(40, 0));
        await tester.pump();
        still('first frame');
        await settle(tester);
        still('chosen');
        final month = tester.getRect(
          find.widgetWithText(LookLowButton, 'Select month'),
        );
        expect(month.height, greaterThanOrEqualTo(48));
        expect(month.bottom, lessThanOrEqualTo(at));
        expect(tester.getRect(button('All')).overlaps(month), isFalse);
        await tester.binding.handlePopRoute();
        await settle(tester);
        still('left');
        await tester.drag(list, const Offset(0, -230));
        await settle(tester);
      }
      final month = byId(
        (find.byType(LookPaymentRow).hitTestable().evaluate().first.widget
                as LookPaymentRow)
            .tx
            .id,
      ).date.month;
      await tap(tester, button('Select'));
      await tap(tester, find.text('Select month'));
      expect(find.text('12 selected'), findsOneWidget);
      // None left: the choice is over, as after a long press.
      await tap(tester, find.text('Select month'));
      expect(button('Select'), findsOneWidget);
      expect(month, isNot(now.month));
    });

    testWidgets('over another page: with its back arrow, whole at 320 wide '
        'and text 2.0', (tester) async {
      for (final (width, scale) in [
        (320.0, 2.0),
        (320.0, 1.0),
        (360.0, 1.3),
        (390.0, 1.0),
      ]) {
        await pumpHome(
          tester,
          rows: ledger(14, 12),
          size: Size(width, 700),
          textScale: scale,
        );
        openLookPayments(home(tester), const TxFilterRequest(query: 'shop'));
        await settle(tester);
        expect(find.byTooltip('Back').hitTestable(), findsOneWidget);
        expect(button('Filter 1').hitTestable(), findsOneWidget);
        for (var i = 0; i < 12; i++) {
          final name = find.descendant(of: top(), matching: find.byType(Text));
          expect(tester.widget<Text>(name).data, isNotEmpty);
          expect(
            tester.getRect(top()).right,
            lessThanOrEqualTo(tester.getRect(button('Filter 1')).left),
          );
          await tester.drag(list, const Offset(0, -900));
          await settle(tester, 3);
          expect(named(tester), inSight(tester));
        }
        expect(tester.takeException(), isNull, reason: '$width at $scale');
        // Select is in the menu where the name takes its room.
        if (button('Select').evaluate().isEmpty) {
          await tap(tester, find.byType(HomeMenu).last);
          await tap(tester, find.text('Select'));
        } else {
          await tap(tester, button('Select'));
        }
        expect(find.text('0 selected'), findsOneWidget);
        // The month in view, whole beside its button.
        final month = find.text(inSight(tester)!).last;
        expect(
          tester.getRect(month).right,
          lessThanOrEqualTo(
            tester.getRect(find.byType(LookLowButton).last).left,
          ),
          reason: '$width at $scale',
        );
        await tester.binding.handlePopRoute();
        await settle(tester);
        await tester.tap(find.byTooltip('Back').hitTestable());
        await settle(tester);
        expect(list.hitTestable(), findsNothing);
        await tester.pumpWidget(const SizedBox());
      }
    });

    testWidgets('an empty list has room for all that stands above it, 320 '
        'wide, text 2.0', (tester) async {
      final day = DateTime(now.year, now.month, now.day - 1, 9);
      await pumpHome(
        tester,
        rows: [
          row('a', day).copyWith(unseen: true),
          row('p', day, pending: true),
          row('q', day, amount: 70, pending: true, category: 'health'),
        ],
        size: const Size(320, 640),
        textScale: 2,
      );
      openLookPayments(home(tester), const TxFilterRequest(query: 'shop'));
      await settle(tester);
      expect(finance.unseenCount, 1);
      expect(find.textContaining('to review'), findsWidgets);
      final chip = find.widgetWithText(LookChip, 'Transfers').last;
      await tester.ensureVisible(chip);
      await settle(tester);
      await tester.tap(chip);
      await settle(tester);
      expect(tester.takeException(), isNull);
      // Nothing to select, and its room is the name's.
      expect(button('Select').hitTestable(), findsNothing);
      final clear = find.text('Clear search & filters');
      // Below the fold here: a drag gets there.
      for (var i = 0; i < 4; i++) {
        await tester.dragFrom(const Offset(160, 500), const Offset(0, -250));
        await settle(tester, 4);
      }
      expect(clear.hitTestable(), findsOneWidget);
      await tester.tap(clear);
      await settle(tester);
      expect(find.byType(LookPaymentRow, skipOffstage: false), findsWidgets);
      expect(tester.takeException(), isNull);
    });
    testWidgets('a long press keeps its place after a filter went with its '
        'tag or category', (tester) async {
      late String hobby;
      await pumpHome(
        tester,
        rows: ledger(6, 40),
        seed: () async {
          hobby = await finance.addCategory(
            label: 'Test hobby',
            type: TxType.expense,
            icon: Icons.label,
            color: Colors.teal,
          );
          await finance.setCategoryForMany({'m0_5', 'm0_6'}, hobby);
          await finance.setTagsForMany({'m0_2'}, add: {'Trip'}, remove: {});
        },
      );
      for (final (request, gone) in [
        (
          const TxFilterRequest(tag: 'Trip'),
          () => finance.setTagsForMany({'m0_2'}, add: {}, remove: {'Trip'}),
        ),
        (
          TxFilterRequest(categoryId: hobby),
          () => finance.deleteCategory(hobby),
        ),
      ]) {
        openLookPayments(home(tester), request);
        await settle(tester);
        await tester.runAsync(() async => gone());
        await settle(tester);
        final last = list.last;
        for (var i = 0; i < 4; i++) {
          await tester.drag(last, const Offset(0, -500));
          await settle(tester);
        }
        final row = tester.widget<LookPaymentRow>(
          find.byType(LookPaymentRow).hitTestable().at(2),
        );
        final held = find.byKey(ValueKey(row.tx.id)).last;
        final at = tester.getRect(held);
        await tester.longPressAt(at.centerRight - const Offset(40, 0));
        await settle(tester);
        expect(find.text('1 selected'), findsOneWidget);
        expect(tester.getRect(held), at);
        await tester.binding.handlePopRoute();
        await settle(tester);
        await tester.binding.handlePopRoute();
        await settle(tester);
      }
    });
    testWidgets('a payment deleted deep in the list, and its Undo, keep the '
        'place and name the right month in every frame', (tester) async {
      await pumpHome(tester, rows: ledger(6, 20));
      await openPayments(tester);
      for (var i = 0; i < 6; i++) {
        await tester.drag(list, const Offset(0, -600));
        await settle(tester, 3);
      }
      final month = named(tester);
      expect(month, isNot(fmtMonth(back(0))));
      final rows = [
        for (final e in find.byType(LookPaymentRow).hitTestable().evaluate())
          (e.widget as LookPaymentRow).tx,
      ];
      final above = tester.getRect(find.byKey(ValueKey(rows[1].id)));
      Future<void> frames(String when) async {
        for (var i = 0; i < 20; i++) {
          await tester.pump(const Duration(milliseconds: 50));
          expect(named(tester), month, reason: '$when, frame $i');
        }
        expect(inSight(tester), month, reason: when);
        expect(
          tester.getRect(find.byKey(ValueKey(rows[1].id))),
          above,
          reason: when,
        );
      }

      finance.deleteTransaction(rows[3].id).ignore();
      await frames('deleted');
      expect(find.byKey(ValueKey(rows[3].id)), findsNothing);
      finance.restoreTransaction(rows[3]).ignore();
      await frames('back');
      expect(find.byKey(ValueKey(rows[3].id)), findsOneWidget);
    });

    testWidgets('the list of months opens with the month in view in sight', (
      tester,
    ) async {
      for (final scale in [1.0, 2.0]) {
        await pumpHome(tester, rows: ledger(1, 3), textScale: scale);
        final months = [for (var m = 0; m < 40; m++) back(m)];
        showMonthPickerSheet(
          home(tester),
          title: 'Jump to month',
          months: months,
          selected: months[31],
        ).ignore();
        await settle(tester);
        expect(find.byIcon(Icons.check).hitTestable(), findsOneWidget);
        expect(find.text(fmtMonth(months[31])).hitTestable(), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      }
    });
    testWidgets('with nothing to list the page is called Payments', (
      tester,
    ) async {
      await pumpHome(tester, rows: ledger(1, 3));
      await openPayments(tester);
      expect(find.text('Payments'), findsOneWidget);
      final place = tester.getRect(find.widgetWithText(LookChip, 'Transfers'));
      await tap(tester, find.widgetWithText(LookChip, 'Transfers'));
      expect(find.text('Payments'), findsNWidgets(2));
      expect(find.textContaining('Nothing matches'), findsOneWidget);
      // The row of four is where it was, to go back with.
      expect(tester.getRect(find.widgetWithText(LookChip, 'Transfers')), place);
      await tap(tester, find.widgetWithText(LookChip, 'All'));
      expect(find.byType(LookPaymentRow), findsNWidgets(3));
    });
  });

  testWidgets('All, Spent, Came in, Transfers list theirs, and stay under the '
      'finger', (tester) async {
    await pumpHome(tester, rows: ledger(3, 12));
    await openPayments(tester);
    Rect chip(String label) =>
        tester.getRect(find.widgetWithText(LookChip, label));
    final place = chip('Came in');
    await tap(tester, find.widgetWithText(LookChip, 'Came in'));
    expect(chip('Came in'), place);
    expect(button('Filter 1'), findsOneWidget);
    expect(find.byType(LookPaymentRow), findsNWidgets(3));
    await tap(tester, find.widgetWithText(LookChip, 'Spent'));
    expect(chip('Came in'), place);
    expect(finance.transactions.any((t) => t.id == 'm0_1'), isTrue);
    expect(find.byKey(const ValueKey('m0_1')), findsNothing);
  });

  testWidgets('another filter, type or sort shows the list from its top, in '
      'the first frame; coming back from a payment keeps the place', (
    tester,
  ) async {
    late String card;
    await pumpHome(
      tester,
      rows: ledger(5, 30),
      seed: () async {
        card = await finance.addAccount(
          name: 'Test Card',
          type: AccountType.creditCard,
        );
        await finance.assignAccountToMany({
          for (var m = 0; m < 5; m++)
            for (var i = 0; i < 30; i += 2) 'm${m}_$i',
        }, card);
      },
    );
    await openPayments(tester);
    Future<void> deep() async {
      for (var i = 0; i < 8; i++) {
        await tester.drag(list, const Offset(0, -600));
        await settle(tester, 3);
      }
      expect(named(tester), isNot(fmtMonth(back(0))));
    }

    void atTop(String what) {
      expect(named(tester), fmtMonth(back(0)), reason: what);
      expect(
        find.widgetWithText(LookChip, 'Transfers'),
        findsOneWidget,
        reason: what,
      );
    }

    await deep();
    final kept = tester.getRect(
      find.byType(LookPaymentRow).hitTestable().at(2),
    );
    final id = tester
        .widget<LookPaymentRow>(find.byType(LookPaymentRow).hitTestable().at(2))
        .tx
        .id;
    await tester.tapAt(kept.centerRight - const Offset(30, 0));
    await settle(tester);
    await tap(tester, button('Save'));
    expect(tester.getRect(find.byKey(ValueKey(id))), kept);

    await tap(tester, button('Filter'));
    await tap(tester, find.byKey(const ValueKey('filter-account')));
    await tap(tester, find.widgetWithText(LookChip, 'Test Card'));
    await tester.tap(find.byKey(const ValueKey('filters-show')));
    await tester.pump();
    atTop('the frame after Show');
    await settle(tester);
    atTop('a filter');

    await deep();
    await tester.tap(find.byIcon(Icons.close));
    await tester.pump();
    atTop('a filter gone');
    await settle(tester);

    await deep();
    await tap(tester, find.byType(HomeMenu).last);
    await tap(tester, find.textContaining('Sort: '));
    await tap(tester, find.textContaining(RegExp('high')).last);
    atTop('a sort');
  });

  group('Filter', () {
    Future<void> everything() async {
      for (final (name, type) in [
        ('Test Purse', AccountType.cash),
        ('Test Bank', AccountType.bank),
        ('Test Card', AccountType.creditCard),
        ('Test Debit', AccountType.debitCard),
        ('Test Gold', AccountType.savings),
        ('Test Pay', AccountType.wallet),
      ]) {
        await finance.addAccount(name: name, type: type);
      }
      await finance.addBudget(
        name: 'Test eating',
        limit: 900,
        mode: BudgetMode.include,
        categoryIds: {'food'},
      );
      await finance.setTagsForMany({'m0_0'}, add: {'Trip'}, remove: {});
      await finance.saveFilter(
        SavedFilter(id: finance.newSavedFilterId(), name: 'Test saved'),
      );
    }

    Finder line(String id) => find.byKey(ValueKey('filter-$id'));

    testWidgets('a line for each on one screen, one open at a time, saying '
        'what is chosen', (tester) async {
      await pumpHome(tester, rows: ledger(2, 5), seed: everything);
      await openPayments(tester);
      await tap(tester, button('Filter'));
      const ids = [
        'saved', 'type', 'when', 'account', 'category', //
        'group', 'tag', 'budget', 'amount', 'words',
      ];
      for (final id in ids) {
        expect(line(id).hitTestable(), findsOneWidget, reason: id);
        expect(tester.getSize(line(id)).height, greaterThanOrEqualTo(48));
      }
      expect(said('Account, Any'), findsOneWidget);
      await tap(tester, line('account'));
      final kinds = ['Cash', 'Banks', 'Cards', 'Savings', 'Wallets'];
      final tops = [for (final k in kinds) tester.getTopLeft(find.text(k)).dy];
      expect(tops, [...tops]..sort());
      double at(String chip) =>
          tester.getTopLeft(find.widgetWithText(LookChip, chip)).dy;
      expect(at('Test Card'), inExclusiveRange(tops[2], tops[3]));
      expect(at('Test Debit'), inExclusiveRange(tops[2], tops[3]));
      await tap(tester, find.widgetWithText(LookChip, 'Test Card'));
      await tap(tester, line('category'));
      expect(find.widgetWithText(LookChip, 'Test Card'), findsNothing);
      expect(said('Account, Test Card'), findsOneWidget);
      await tap(tester, said('Health'));
      expect(said('Category, Health'), findsOneWidget);
      await tap(tester, said('Food & Dining'));
      expect(said('Category, 2 chosen'), findsOneWidget);
      await tap(tester, line('words'));
      await tester.enterText(
        find.byKey(const ValueKey('filters-words')),
        'tea',
      );
      await settle(tester);
      expect(said('Words, tea'), findsOneWidget);
      await tap(tester, button('Clear'));
      for (final gone in ['Account', 'Category', 'Words']) {
        expect(said('$gone, Any'), findsOneWidget);
      }
    });

    testWidgets('the line tapped stays under the finger as the one above it '
        'closes', (tester) async {
      await pumpHome(
        tester,
        rows: ledger(1, 3),
        seed: everything,
        size: const Size(390, 640),
      );
      await openPayments(tester);
      await tap(tester, button('Filter'));
      await tap(tester, line('category'));
      final page = find
          .ancestor(of: line('tag'), matching: find.byType(Scrollable))
          .first;
      await tester.scrollUntilVisible(line('tag'), 200, scrollable: page);
      await settle(tester);
      final was = tester.getRect(line('tag'));
      await tester.tapAt(was.center);
      await tester.pump();
      expect(tester.getRect(line('tag')).top, closeTo(was.top, 1));
      // The same tap twice opens it and closes nothing.
      await tester.tapAt(was.center);
      await settle(tester);
      expect(find.widgetWithText(LookChip, '# Trip'), findsOneWidget);
    });
  });

  group('Review', () {
    final day = DateTime(now.year, now.month, now.day - 1, 9);

    testWidgets('says how to confirm; the category it has is one button, one '
        'without has tiles', (tester) async {
      await pumpHome(
        tester,
        rows: [
          row('p', day, pending: true, payee: 'Alpha', category: 'shopping'),
          row(
            'q',
            day,
            amount: 70,
            pending: true,
            payee: 'Beta',
            category: 'to_sort_expense',
          ),
          row('r', day, amount: 45, pending: true, payee: 'Gamma'),
        ],
      );
      showReviewSheet(home(tester)).ignore();
      await settle(tester);
      expect(find.text('Tap a category to save'), findsOneWidget);
      expect(find.byType(CategoryTiles), findsOneWidget);
      final main = said('Save Alpha as Shopping');
      expect(
        tester
            .widget<LookButton>(
              find.ancestor(of: main, matching: find.byType(LookButton)),
            )
            .main,
        isTrue,
      );
      await tap(tester, main);
      expect((byId('p').pending, byId('p').categoryId), (false, 'shopping'));
      await tap(tester, said('Save Gamma as another category'));
      await tap(tester, said('Health').last);
      expect((byId('r').pending, byId('r').categoryId), (false, 'health'));
      await tap(tester, said('Discard Beta'));
      expect(finance.pendingTransactions, isEmpty);
    });

    testWidgets('names no category to tap when only a possible duplicate '
        'waits', (tester) async {
      await pumpHome(
        tester,
        rows: [row('a', day), row('p', day, pending: true)],
      );
      showReviewSheet(home(tester)).ignore();
      await settle(tester);
      expect(find.text('Possible duplicates'), findsOneWidget);
      expect(find.text('Tap a category to save'), findsNothing);
    });
    testWidgets('fits 320 wide and large text', (tester) async {
      for (final scale in [1.3, 2.0]) {
        await pumpHome(
          tester,
          size: const Size(320, 640),
          textScale: scale,
          rows: [
            row('p', day, pending: true, payee: 'Alpha', category: 'bills'),
          ],
        );
        showReviewSheet(home(tester)).ignore();
        await settle(tester);
        final change = button('Change');
        await tester.ensureVisible(change);
        await settle(tester);
        for (final b in [change, button('Discard')]) {
          expect(tester.getSize(b).height, greaterThanOrEqualTo(48));
        }
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      }
    });
  });

  group('Who owes who', () {
    Future<void> lent(String who, double amount, {int daysAgo = 3}) =>
        finance.addTransaction(
          type: TxType.expense,
          categoryId: kPaidForOthersCategoryId,
          amount: amount,
          note: '',
          date: DateTime(now.year, now.month, now.day - daysAgo),
          people: [SplitShare(name: who, amount: amount)],
        );
    Future<void> borrowed(String who, double amount) => finance.addTransaction(
      type: TxType.income,
      categoryId: kBorrowedCategoryId,
      amount: amount,
      note: '',
      date: DateTime(now.year, now.month, now.day - 2),
      owedTo: SplitShare(name: who, amount: amount),
    );

    testWidgets('Paid me records the money; both sums stand under the figure', (
      tester,
    ) async {
      await pumpHome(
        tester,
        seed: () async {
          await lent('Ravi', 800);
          await borrowed('Meera', 300);
        },
      );
      Navigator.of(home(tester))
          .push(MaterialPageRoute<void>(builder: (_) => const PeopleScreen()))
          .ignore();
      await settle(tester);
      expect(find.text('₹800 to get, ₹300 to pay'), findsOneWidget);
      expect(button('Settle'), findsNothing);
      final n = finance.transactions.length;
      await tap(tester, button('Paid me'));
      expect(find.text('Record repayment'), findsOneWidget);
      await tap(tester, button('Save'));
      expect(finance.transactions, hasLength(n + 1));
      expect(finance.totalOwed, 0);
      expect(
        finance.transactions
            .firstWhere((t) => t.categoryId == kRepaidToMeCategoryId)
            .amount,
        800,
      );
    });

    testWidgets('what is settled is folded on the person\'s page', (
      tester,
    ) async {
      await pumpHome(
        tester,
        seed: () async {
          await lent('Ravi', 800, daysAgo: 9);
          await finance.settleShares('Ravi');
          await lent('Ravi', 150);
        },
      );
      showPersonSheet(home(tester), personKey('Ravi')).ignore();
      await settle(tester);
      expect(find.text('Settled'), findsOneWidget);
      expect(find.text('₹800'), findsNothing);
      await tap(tester, find.text('Settled'));
      expect(find.text('₹800'), findsOneWidget);
    });
  });

  testWidgets('money in and money out chosen together pick a category under '
      'their own heading', (tester) async {
    await pumpHome(tester, rows: ledger(1, 3));
    await openPayments(tester);
    await tap(tester, button('Select'));
    await tap(tester, button('All'));
    await tap(tester, button('Category'));
    double y(Finder f) => tester.getTopLeft(f).dy;
    final out = y(find.text('Money out'));
    final into = y(find.text('Money in'));
    final moves = y(find.text('Money that only moves'));
    final others = [
      for (final e in find.widgetWithText(LookBlock, 'Other').evaluate())
        tester.getTopLeft(find.byWidget(e.widget)).dy,
    ];
    expect(others, hasLength(2));
    expect(others.first, inExclusiveRange(out, into));
    expect(others.last, inExclusiveRange(into, moves));
    // One side alone needs no heading.
    await tester.binding.handlePopRoute();
    await settle(tester);
    await tap(tester, find.text('Shop m0_1'));
    await tap(tester, button('Category'));
    expect(find.text('Money out'), findsNothing);
  });
}
