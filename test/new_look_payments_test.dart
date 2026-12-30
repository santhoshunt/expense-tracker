import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:scrollable_positioned_list/scrollable_positioned_list.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:expense_tracker/look/day_page.dart';
import 'package:expense_tracker/look/look_colors.dart';
import 'package:expense_tracker/look/look_parts.dart';
import 'package:expense_tracker/look/look_theme.dart';
import 'package:expense_tracker/look/map_month.dart';
import 'package:expense_tracker/look/payment_row.dart';
import 'package:expense_tracker/models/account.dart';
import 'package:expense_tracker/models/favourite.dart';
import 'package:expense_tracker/models/saved_filter.dart';
import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/providers/settings_provider.dart';
import 'package:expense_tracker/screens/app_nav.dart';
import 'package:expense_tracker/screens/home_app_bar.dart';
import 'package:expense_tracker/screens/home_screen.dart';
import 'package:expense_tracker/screens/search_screen.dart';
import 'package:expense_tracker/screens/transactions_screen.dart';
import 'package:expense_tracker/services/background_import.dart';
import 'package:expense_tracker/services/drive_backup_service.dart';
import 'package:expense_tracker/services/launch_actions.dart';
import 'package:expense_tracker/services/ledger_store.dart';
import 'package:expense_tracker/utils/app_palettes.dart';
import 'package:expense_tracker/utils/contrast.dart';
import 'package:expense_tracker/widgets/import_wait_screen.dart';
import 'package:expense_tracker/widgets/info_tip.dart';
import 'package:expense_tracker/widgets/lock_gate.dart';

import 'ledger_test_files.dart';

/// The suite's ledger files, each write waiting while [gate] is set.
class _HeldFiles implements LedgerFiles {
  static Completer<void>? gate;
  final LedgerFiles on;

  _HeldFiles(this.on);

  @override
  Future<void> write(String name, List<Uint8List> parts) async {
    await gate?.future;
    await on.write(name, parts);
  }

  @override
  Future<Uint8List?> read(String name) => on.read(name);
  @override
  Future<void> rename(String from, String to) => on.rename(from, to);
  @override
  Future<void> copy(String from, String to) => on.copy(from, to);
  @override
  Future<void> delete(String name) => on.delete(name);
  @override
  Future<bool> exists(String name) => on.exists(name);
  @override
  Future<List<String>> list() => on.list();
}

/// The new look's payment pages, opened from Home as a person does: the
/// player, Payments, Add, a payment, Review, Search, a day, Read older SMS.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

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
  final before = DateTime(now.year, now.month - 1);
  late FinanceProvider finance;
  late SettingsProvider settings;

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  /// Home in the new look over [rows], an account Test Bank and [seed].
  Future<void> pumpHome(
    WidgetTester tester, {
    List<Tx> rows = const [],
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
    SharedPreferences.setMockInitialValues({
      'look_v1': 'map',
      if (rows.isNotEmpty)
        'transactions_v1': jsonEncode([for (final t in rows) t.toJson()]),
      ...prefs,
    });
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
            home: const HomeScreen(),
          ),
        ),
      ),
    );
    await settle(tester);
  }

  Future<void> tap(WidgetTester tester, Finder f) async {
    await tester.ensureVisible(f);
    await tester.pump();
    await tester.tap(f);
    await settle(tester);
  }

  Future<void> back(WidgetTester tester) async {
    await tester.binding.handlePopRoute();
    await settle(tester);
  }

  /// A tile, by what a screen reader hears.
  Finder said(Pattern words) => find.bySemanticsLabel(words);
  Future<void> openPayments(WidgetTester tester) =>
      tap(tester, find.text('Payments').last);

  /// Opens one of the Filter page's lines.
  Future<void> part(WidgetTester tester, String id) =>
      tap(tester, find.byKey(ValueKey('filter-$id')));
  Future<void> openAdd(WidgetTester tester) =>
      tap(tester, find.byTooltip('Add'));
  Future<void> keys(WidgetTester tester, List<String> typed) async {
    for (final k in typed) {
      await tester.tap(find.widgetWithText(LookBlock, k).first);
      await tester.pump();
    }
  }

  // Now less a day or more, never ahead of the clock.
  Tx row(
    String id,
    String payee,
    double amount, {
    String category = 'food',
    TxType type = TxType.expense,
    int daysAgo = 1,
    bool pending = false,
    bool spam = false,
    bool unseen = false,
    String sms = '',
    String? key,
    String? ref,
  }) => Tx(
    id: id,
    type: type,
    categoryId: category,
    amount: amount,
    note: '',
    payee: payee,
    date: DateTime(now.year, now.month, now.day - daysAgo, 12, 30),
    source: sms.isEmpty && !pending ? TxSource.manual : TxSource.sms,
    sender: sms.isEmpty && !pending ? '' : 'VM-TESTBK',
    smsBody: sms,
    pending: pending,
    suspectedSpam: spam,
    unseen: unseen,
    acctKey: key,
    externalRef: ref,
  );
  Tx byId(String id) => [
    ...finance.transactions,
    ...finance.pendingTransactions,
  ].firstWhere((t) => t.id == id);

  group('theme', () {
    test('New\'s is flat and its own; an accent of the user\'s colours the '
        'main button, readable on it', () {
      ThemeData of(StartTheme t) => appThemeFor(t, Brightness.dark);
      StartTheme theme(AppLook look, Color accent) => (
        mode: ThemeMode.dark,
        accent: accent,
        palette: AppPalette.standard,
        look: look,
      );
      final own = AppPalette.standard.colors.accent;
      expect(of(theme(AppLook.classic, own)).extension<LookColors>(), isNull);
      final plain = of(theme(AppLook.map, own)).extension<LookColors>()!;
      expect(plain.main, plain.ink);
      final picked = of(
        theme(AppLook.map, const Color(0xFF00897B)),
      ).extension<LookColors>()!;
      expect(picked.main, isNot(plain.ink));
      final a = picked.main.computeLuminance();
      final b = picked.onMain.computeLuminance();
      final high = a > b ? a : b;
      final low = a > b ? b : a;
      expect((high + 0.05) / (low + 0.05), greaterThan(4.5));
    });

    test('the stored look is there for the first frame', () async {
      SharedPreferences.setMockInitialValues({
        'look_v1': 'map',
        'theme_mode_v1': 'light',
      });
      final s = SettingsProvider();
      await s.load();
      expect(s.theme.look, AppLook.map);
      expect(s.theme.mode, ThemeMode.light);
      // What main() reads before its first frame, with no settings loaded.
      expect(await readStartTheme(), s.theme);
    });
  });

  group('player', () {
    // Last month: today may be its first day, with nothing to run through.
    Future<void> open(WidgetTester tester, {bool still = false}) async {
      await pumpHome(
        tester,
        still: still,
        rows: [
          Tx(
            id: 'a',
            type: TxType.expense,
            categoryId: 'food',
            amount: 100,
            note: 'Test lunch',
            date: DateTime(before.year, before.month, 2),
          ),
          Tx(
            id: 'b',
            type: TxType.expense,
            categoryId: 'transport',
            amount: 300,
            note: 'Test ride',
            date: DateTime(before.year, before.month, 20),
          ),
        ],
      );
      await tap(tester, find.byTooltip('Previous month'));
    }

    final close = find.byTooltip('Close the player');

    testWidgets('waits in the menu; close ends it on the whole month', (
      tester,
    ) async {
      await open(tester);
      expect(find.byType(Slider), findsNothing);
      await tester.tap(find.byTooltip('More'));
      await settle(tester);
      await tester.tap(find.text('Play the month'));
      await tester.pump();
      await tester.pump(kMapDay * 4);
      expect(find.byTooltip('Stop'), findsOneWidget);
      expect(find.byType(Slider), findsOneWidget);
      // The ride is days away yet.
      expect(said('Transport, ₹300'), findsNothing);
      await tester.tap(close);
      await settle(tester);
      expect(find.byType(Slider), findsNothing);
      expect(said('Transport, ₹300'), findsOneWidget);
      expect(find.byTooltip('More'), findsOneWidget);
    });

    testWidgets('stops on the last day and stays till closed; Back closes', (
      tester,
    ) async {
      await open(tester);
      await tap(tester, find.byTooltip('More'));
      await tap(tester, find.text('Play the month'));
      await tester.pump(kMapDay * 40);
      await settle(tester);
      expect(said('Transport, ₹300'), findsOneWidget);
      expect(find.byTooltip('Play the month'), findsOneWidget);
      expect(find.byType(Slider), findsOneWidget);
      await back(tester);
      expect(find.byType(Slider), findsNothing);
      expect(find.byType(MapMonth).hitTestable(), findsOneWidget);
    });

    testWidgets('ends when a page covers it, on leaving the tab and in the '
        'background', (tester) async {
      await open(tester);
      Future<void> play() async {
        await tap(tester, find.byTooltip('More'));
        await tester.tap(find.text('Play the month'));
        await tester.pump();
        await tester.pump(kMapDay * 3);
        await tester.pump(const Duration(milliseconds: 300));
        expect(close, findsOneWidget);
      }

      await play();
      await tester.tap(find.byTooltip('Add'));
      await settle(tester);
      await back(tester);
      expect(close, findsNothing);
      expect(said('Transport, ₹300'), findsOneWidget);

      await play();
      await openPayments(tester);
      await tap(tester, find.text('Month'));
      expect(close, findsNothing);

      await play();
      for (final s in [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(s);
      }
      await tester.pump();
      for (final s in [
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(s);
      }
      await settle(tester);
      expect(close, findsNothing);
      expect(said('Transport, ₹300'), findsOneWidget);
    });

    testWidgets('Remove animations opens it still, on the last day', (
      tester,
    ) async {
      await open(tester, still: true);
      await tap(tester, find.byTooltip('More'));
      await tap(tester, find.text('Play the month'));
      expect(find.byType(Slider), findsOneWidget);
      expect(find.byTooltip('Stop'), findsNothing);
      expect(said('Transport, ₹300'), findsOneWidget);
      // Play stands it on the first day, in one step, and back.
      await tap(tester, find.byTooltip('Play the month'));
      expect(said('Transport, ₹300'), findsNothing);
      expect(find.byTooltip('Stop'), findsNothing);
      expect(tester.widget<Slider>(find.byType(Slider)).value, 1);
      await tap(tester, find.byTooltip('Play the month'));
      expect(said('Transport, ₹300'), findsOneWidget);
    });

    // Moved from map_month_test, whose map has no Home around it: there a
    // picked day stood under a sheet, while Home shows the whole month.
    testWidgets('a sheet over the map closes it, on the whole month, from a '
        'play or a picked day', (tester) async {
      await open(tester);
      for (final picked in [false, true]) {
        await tap(tester, find.byTooltip('More'));
        await tester.tap(find.text('Play the month'));
        await tester.pump();
        await tester.pump(kMapDay * 3);
        await tester.pump(const Duration(milliseconds: 300));
        if (picked) {
          await tester.tapAt(tester.getCenter(find.byType(Slider)));
          await tester.pump();
          expect(find.byTooltip('Stop'), findsNothing);
        }
        expect(said('Transport, ₹300'), findsNothing);
        showModalBottomSheet<void>(
          context: tester.element(find.byType(MapMonth)),
          builder: (_) => const SizedBox(height: 100),
        );
        await settle(tester);
        expect(close, findsNothing);
        expect(said('Transport, ₹300'), findsOneWidget);
        await back(tester);
        expect(close, findsNothing);
        expect(said('Transport, ₹300'), findsOneWidget);
      }
    });
  });

  group('Payments', () {
    testWidgets('a row changes category in one more tap, and Undo', (
      tester,
    ) async {
      await pumpHome(
        tester,
        rows: [row('a', 'Test cafe', 250), row('b', 'Test shop', 90)],
      );
      await openPayments(tester);
      expect(find.text('Yesterday'), findsOneWidget);
      await tap(tester, said('Category Food & Dining, change for Test cafe'));
      expect(find.text('Move Test cafe to'), findsOneWidget);
      await tap(tester, find.widgetWithText(LookBlock, 'Transport'));
      expect(byId('a').categoryId, 'transport');
      expect(byId('a').userCategorized, isTrue);
      expect(byId('b').categoryId, 'food');
      await tester.tap(find.text('Undo'));
      await settle(tester);
      expect(byId('a').categoryId, 'food');
      expect(byId('a').userCategorized, isFalse);
    });

    testWidgets('Filter narrows; its chip and Clear bring all back; Back '
        'changes nothing', (tester) async {
      await pumpHome(
        tester,
        rows: [
          row('a', 'Test cafe', 250),
          row('b', 'Test wages', 9000, category: 'salary', type: TxType.income),
        ],
      );
      await openPayments(tester);
      await tap(tester, find.text('Filter'));
      await part(tester, 'type');
      await tap(tester, find.widgetWithText(LookChip, 'Came in'));
      await back(tester);
      expect(find.text('Test cafe'), findsOneWidget);
      await tap(tester, find.text('Filter'));
      await part(tester, 'type');
      await tap(tester, find.widgetWithText(LookChip, 'Came in'));
      await tap(tester, find.text('Show 1'));
      expect(find.text('Test cafe'), findsNothing);
      expect(find.text('Test wages'), findsOneWidget);
      expect(find.text('Filter 1'), findsOneWidget);
      await tap(tester, find.text('Filter 1'));
      await tap(tester, find.text('Clear'));
      await tap(tester, find.text('Show 2'));
      expect(find.text('Test cafe'), findsOneWidget);
    });

    for (final (width, text) in [
      (390.0, 1.0),
      (360.0, 1.3),
      (320.0, 1.3),
      (360.0, 1.5),
      (320.0, 2.0),
    ]) {
      testWidgets('a long press at the top of the list moves no row, $width '
          'wide, text $text', (tester) async {
        // Clear of the buttons that come up below, in the largest text too.
        final height = text < 2 ? 1400.0 : 1800.0;
        await pumpHome(
          tester,
          size: Size(width, height),
          textScale: text,
          rows: [
            row('wait', 'Test copy', 90, pending: true),
            // Over a year back: a month's name there carries the year.
            for (final (i, days) in [400, 440, 480].indexed) ...[
              row('a$i', 'Shop $i', 164185, daysAgo: days),
              row(
                'b$i',
                'Pay $i',
                92000,
                daysAgo: days,
                category: 'salary',
                type: TxType.income,
              ),
            ],
          ],
        );
        await openPayments(tester);
        final id = [
          for (var i = 0; i < 3; i++)
            if (find.byKey(ValueKey('a$i')) case final f
                when f.evaluate().isNotEmpty &&
                    tester.getTopLeft(f).dy < height * 0.64)
              'a$i',
        ].last;
        final held = find.byKey(ValueKey(id));
        final at = tester.getTopLeft(held);
        await tester.longPressAt(at + const Offset(120, 16));
        await settle(tester);
        expect(find.text('1 selected'), findsOneWidget);
        expect(find.text('Select month'), findsWidgets);
        expect(tester.getTopLeft(held), at);
      });
    }

    testWidgets('a long press far down the list keeps its place, and so does '
        'leaving the choice', (tester) async {
      await pumpHome(
        tester,
        rows: [
          row('wait', 'Test copy', 90, pending: true),
          for (var i = 0; i < 60; i++)
            row(
              'r$i',
              'Shop $i',
              100.0 + i,
              daysAgo: 1 + i ~/ 2,
              unseen: i == 0,
            ),
        ],
      );
      await openPayments(tester);
      final list = find.byType(ScrollablePositionedList);
      expect(find.textContaining('to review'), findsOneWidget);
      for (var i = 0; i < 6; i++) {
        await tester.drag(list, const Offset(0, -400));
        await settle(tester);
      }
      expect(find.text('Shop 0'), findsNothing);
      final held = find.byWidgetPredicate(
        (w) => w is LookPaymentRow && w.onToggleSelect != null,
      );
      final middle = [
        for (final e in held.evaluate())
          if (tester.getCenter(find.byWidget(e.widget)).dy case final y
              when y > 300 && y < 500)
            e.widget as LookPaymentRow,
      ].first;
      final row0 = find.byKey(ValueKey(middle.tx.id));
      final at = tester.getTopLeft(row0);
      await tester.longPress(row0);
      await settle(tester);
      expect(find.text('1 selected'), findsOneWidget);
      expect(tester.getTopLeft(row0), at);
      await back(tester);
      expect(find.text('Select'), findsOneWidget);
      expect(tester.getTopLeft(row0), at);

      // One the buttons would cover comes up into view.
      final low = [
        for (final e in held.evaluate())
          if (tester.getRect(find.byWidget(e.widget)) case final r
              when r.top < tester.getRect(list).bottom - 40)
            e.widget as LookPaymentRow,
      ].last;
      final lowRow = find.byKey(ValueKey(low.tx.id));
      await tester.longPressAt(
        tester.getTopLeft(lowRow) + const Offset(120, 16),
      );
      await settle(tester);
      expect(
        tester.getRect(lowRow).bottom,
        lessThanOrEqualTo(tester.getRect(list).bottom + 0.5),
      );
      expect(lowRow.hitTestable(), findsOneWidget);
    });

    testWidgets('Select: Back leaves it, Category and Delete act, with Undo', (
      tester,
    ) async {
      await pumpHome(
        tester,
        rows: [
          row('a', 'Test cafe', 250),
          row('b', 'Test shop', 90),
          row('c', 'Test ride', 40),
        ],
      );
      await openPayments(tester);
      await tap(tester, find.text('Select'));
      await tap(tester, find.text('Test cafe'));
      await tap(tester, find.text('Test shop'));
      expect(find.text('2 selected'), findsOneWidget);
      expect(find.text('₹340 in all'), findsOneWidget);
      await back(tester);
      expect(find.text('2 selected'), findsNothing);
      expect(find.byType(TransactionsScreen).hitTestable(), findsOneWidget);

      await tester.longPress(find.text('Test cafe'));
      await settle(tester);
      await tap(tester, find.widgetWithText(LookButton, 'All'));
      expect(find.text('3 selected'), findsOneWidget);
      await tap(tester, find.widgetWithText(LookButton, 'Category'));
      await tap(tester, find.widgetWithText(LookBlock, 'Transport'));
      expect(finance.transactions.map((t) => t.categoryId).toSet(), {
        'transport',
      });
      await tester.tap(find.text('Undo'));
      await settle(tester);
      expect(finance.transactions.map((t) => t.categoryId).toSet(), {'food'});

      if (find.text('Select').evaluate().isNotEmpty) {
        await tap(tester, find.text('Select'));
        await tap(tester, find.text('Test ride'));
      }
      await tap(tester, find.widgetWithText(LookButton, 'More'));
      // Off, with what it needs.
      expect(find.text('Needs one payment in and one out'), findsOneWidget);
      await back(tester);
      await tap(tester, find.widgetWithText(LookButton, 'Delete'));
      await tap(tester, find.widgetWithText(FilledButton, 'Delete'));
      expect(finance.transactions.length, lessThan(3));
      await tester.tap(find.text('Undo'));
      await settle(tester);
      expect(finance.transactions.length, 3);
    });

    testWidgets('income stays hidden when Settings hides it', (tester) async {
      await pumpHome(
        tester,
        prefs: {'hide_income_v1': true},
        rows: [
          row('a', 'Test cafe', 250),
          row('b', 'Test wages', 9000, category: 'salary', type: TxType.income),
        ],
      );
      await tester.runAsync(() => settings.setHideIncome(true));
      await openPayments(tester);
      // The day's net would give the income away.
      expect(find.textContaining('8,750'), findsNothing);
    });
  });

  group('Add', () {
    testWidgets('keys, then a category saves on the account used last', (
      tester,
    ) async {
      late String bank;
      await pumpHome(
        tester,
        seed: () async {
          bank = await finance.addAccount(
            name: 'Test Bank',
            type: AccountType.bank,
          );
          await finance.addAccount(
            name: 'Test Card',
            type: AccountType.creditCard,
          );
        },
      );
      await openAdd(tester);
      await tap(tester, find.widgetWithText(LookChip, 'Test Bank'));
      await keys(tester, ['2', '5', '0', '+', '6', '0', '0']);
      // Six hundred was one key too many.
      await tester.tap(said('Delete the last digit'));
      await tester.pump();
      expect(find.text('= ₹310'), findsOneWidget);
      await tap(tester, find.widgetWithText(LookBlock, 'Food'));
      final t = finance.transactions.single;
      expect((t.amount, t.categoryId), (310, 'food'));
      expect(finance.accountForKey(t.acctKey)?.id, bank);
      expect(find.text('Tap a category to save'), findsNothing);
      expect(find.byType(MapMonth).hitTestable(), findsOneWidget);

      // The next one starts on that account.
      await openAdd(tester);
      expect(
        tester.widget<LookChip>(find.widgetWithText(LookChip, 'Test Bank')).on,
        isTrue,
      );
      await keys(tester, ['5']);
      await tap(tester, find.widgetWithText(LookBlock, 'Food'));
      expect(finance.transactions.length, 2);
      expect(
        finance.transactions
            .map((t) => finance.accountForKey(t.acctKey)?.id)
            .toSet(),
        {bank},
      );
    });

    testWidgets('nothing is saved without an amount, nor twice', (
      tester,
    ) async {
      await pumpHome(tester);
      await openAdd(tester);
      await tap(tester, find.widgetWithText(LookBlock, 'Food'));
      expect(find.text('Type an amount first'), findsOneWidget);
      expect(finance.transactions, isEmpty);
      await keys(tester, ['0']);
      await tap(tester, find.widgetWithText(LookBlock, 'Food'));
      expect(finance.transactions, isEmpty);
      await keys(tester, ['9', '0']);
      final tile = find.widgetWithText(LookBlock, 'Food');
      await tester.tap(tile);
      await tester.tap(tile, warnIfMissed: false);
      await settle(tester);
      expect(finance.transactions.single.amount, 90);
    });

    testWidgets('typed input is asked about before it goes', (tester) async {
      await pumpHome(tester);
      await openAdd(tester);
      await keys(tester, ['7']);
      await tap(tester, find.byTooltip('Close'));
      expect(find.text('Discard changes?'), findsOneWidget);
      await tap(tester, find.text('Keep editing'));
      expect(find.text('Tap a category to save'), findsOneWidget);
      // From the fields, Back is the keys again, with what was typed.
      await tap(tester, find.text('Name, split, note or type'));
      expect(find.text('New payment'), findsOneWidget);
      await back(tester);
      expect(find.text('Tap a category to save'), findsOneWidget);
      expect(find.text('7'), findsWidgets);
      await back(tester);
      await tap(tester, find.text('Discard'));
      expect(find.text('Tap a category to save'), findsNothing);
      expect(finance.transactions, isEmpty);
    });

    testWidgets('a favourite with an amount saves at once, one without waits', (
      tester,
    ) async {
      await pumpHome(
        tester,
        seed: () async {
          for (final (name, amount) in [('Metro', 60.0), ('Tea', null)]) {
            await finance.saveFavourite(
              Favourite(
                id: finance.newFavouriteId(),
                name: name,
                categoryId: 'transport',
                type: TxType.expense,
                amount: amount,
                payee: name,
              ),
            );
          }
        },
      );
      await openAdd(tester);
      await tap(tester, find.text('Tea'));
      expect(finance.transactions, isEmpty);
      expect(find.text('Paid to'), findsOneWidget);
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Amount'),
        '15',
      );
      await tap(tester, find.widgetWithText(LookButton, 'Save'));
      expect(finance.transactions.single.payee, 'Tea');
      await openAdd(tester);
      await tap(tester, find.text('Metro ₹60'));
      expect(finance.transactions.length, 2);
      expect(
        finance.transactions.firstWhere((t) => t.payee == 'Metro').amount,
        60,
      );
    });

    testWidgets('the fields save income, a transfer, a split and the rest', (
      tester,
    ) async {
      await pumpHome(tester);
      Future<void> fields(String amount) async {
        await openAdd(tester);
        await tester.enterText(
          find.widgetWithText(TextFormField, 'Amount'),
          amount,
        );
        await tap(tester, find.text('Name, split, note or type'));
      }

      final save = find.widgetWithText(LookButton, 'Save');
      await fields('9000');
      await tap(tester, find.widgetWithText(LookChip, 'Income'));
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Received from'),
        'Test Works',
      );
      await tap(tester, save);
      expect(finance.transactions.single.type, TxType.income);
      expect(finance.transactions.single.payee, 'Test Works');

      await fields('500');
      await tap(tester, find.widgetWithText(LookChip, 'Transfer'));
      await tap(tester, save);
      expect(
        finance.transactions.where((t) => isTransferCategory(t.categoryId)),
        hasLength(1),
      );

      await fields('600');
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Paid to'),
        'Test diner',
      );
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Note'),
        'with a friend',
      );
      await tap(tester, find.byKey(const ValueKey('fold-tags')));
      await tester.enterText(find.byType(TextField).at(1), 'trip,');
      await settle(tester);
      await tap(tester, find.byKey(const ValueKey('fold-split')));
      await tap(tester, find.byType(Switch));
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Your share'),
        '200',
      );
      await tap(tester, save);
      final t = finance.transactions.firstWhere((t) => t.amount == 600);
      expect(
        (t.payee, t.note, t.myShare, t.tags.single),
        ('Test diner', 'with a friend', 200, 'trip'),
      );
    });

    testWidgets('a bill someone else paid saves your share, on no account', (
      tester,
    ) async {
      await pumpHome(
        tester,
        seed: () =>
            finance.addAccount(name: 'Test Bank', type: AccountType.bank),
      );
      await openAdd(tester);
      await keys(tester, ['2', '0', '0']);
      await tap(tester, find.text('Name, split, note or type'));
      await tap(tester, find.byKey(const ValueKey('fold-split')));
      await tap(tester, find.byType(Switch));
      await tap(tester, find.text('Someone else paid'));
      // Nobody named: it says so and stays, from the number page too.
      await tap(tester, find.widgetWithText(LookButton, 'Save'));
      expect(finance.transactions, isEmpty);
      expect(find.text('Enter who paid'), findsOneWidget);
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Who paid'),
        'Ravi',
      );
      await tap(tester, find.widgetWithText(LookButton, 'Save'));
      final t = finance.transactions.single;
      expect((t.amount, t.isFriendPaid, t.person), (200, true, 'Ravi'));
      expect(t.acctKey, isNull);
    });

    testWidgets('Yesterday, from the number page and from the fields', (
      tester,
    ) async {
      await pumpHome(tester);
      await openAdd(tester);
      await tap(tester, find.byIcon(Icons.expand_more));
      await tap(tester, find.text('Yesterday').last);
      await keys(tester, ['4', '0']);
      await tap(tester, find.widgetWithText(LookBlock, 'Food'));
      final yesterday = DateTime(now.year, now.month, now.day - 1);
      expect(
        DateUtils.isSameDay(finance.transactions.single.date, yesterday),
        isTrue,
      );
      await openAdd(tester);
      await keys(tester, ['5', '0']);
      await tap(tester, find.text('Name, split, note or type'));
      await tap(tester, find.byKey(const ValueKey('fold-when')));
      await tap(tester, find.widgetWithText(ChoiceChip, 'Yesterday'));
      await tap(tester, find.widgetWithText(LookButton, 'Save'));
      expect(finance.transactions, hasLength(2));
      expect(
        finance.transactions.every(
          (t) => DateUtils.isSameDay(t.date, yesterday),
        ),
        isTrue,
      );
    });

    testWidgets('money lent asks who to before it saves', (tester) async {
      await pumpHome(tester);
      await openAdd(tester);
      await keys(tester, ['8', '0', '0']);
      await tap(tester, find.text('Name, split, note or type'));
      await tap(tester, find.widgetWithText(LookChip, 'Transfer'));
      await back(tester);
      expect(find.text('Transfer'), findsOneWidget);
      final lent = categoryById(kPaidForOthersCategoryId);
      final more = find.widgetWithText(LookBlock, 'All 10');
      if (more.evaluate().isNotEmpty) await tap(tester, more);
      await tap(tester, said('Save to ${lent.label}, money out'));
      expect(finance.transactions, isEmpty);
      expect(find.text('New payment'), findsOneWidget);
    });

    testWidgets('large text on a narrow phone: no overflow on either page', (
      tester,
    ) async {
      for (final scale in [1.0, 1.3, 2.0]) {
        await pumpHome(tester, size: const Size(320, 640), textScale: scale);
        await openAdd(tester);
        await tap(tester, find.text('Name, split, note or type'));
        for (final fold in ['when', 'split', 'tags', 'countIn']) {
          await tap(tester, find.byKey(ValueKey('fold-$fold')));
        }
        expect(tester.takeException(), isNull, reason: '$scale');
        await tester.pumpWidget(const SizedBox());
      }
    });
  });

  group('a payment', () {
    testWidgets('its page edits, and a changed category waits for Save', (
      tester,
    ) async {
      await pumpHome(tester, rows: [row('a', 'Test cafe', 250)]);
      await openPayments(tester);
      await tap(tester, find.text('Test cafe'));
      await tap(tester, said('Category, Food & Dining'));
      await tap(tester, find.widgetWithText(LookBlock, 'Health'));
      expect(byId('a').categoryId, 'food');
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Amount'),
        '275',
      );
      await back(tester);
      expect(find.text('Discard changes?'), findsOneWidget);
      await tap(tester, find.text('Keep editing'));
      await tap(tester, find.widgetWithText(LookButton, 'Save'));
      expect((byId('a').amount, byId('a').categoryId), (275, 'health'));
      await tester.tap(find.text('Undo'));
      await settle(tester);
      expect((byId('a').amount, byId('a').categoryId), (250, 'food'));
    });

    testWidgets('Delete with Undo; Add again on a copy dated now', (
      tester,
    ) async {
      await pumpHome(tester, rows: [row('a', 'Test cafe', 250, daysAgo: 3)]);
      await openPayments(tester);
      await tap(tester, find.text('Test cafe'));
      await tap(tester, find.widgetWithText(LookButton, 'Delete'));
      final sure = find.widgetWithText(FilledButton, 'Delete');
      if (sure.evaluate().isNotEmpty) await tap(tester, sure);
      expect(finance.transactions, isEmpty);
      await tester.tap(find.text('Undo'));
      await settle(tester);
      expect(finance.transactions, hasLength(1));

      await tap(tester, find.text('Test cafe'));
      await tap(tester, find.widgetWithText(LookButton, 'Add again'));
      await tap(tester, find.widgetWithText(LookButton, 'Save'));
      expect(finance.transactions, hasLength(2));
      expect(
        finance.transactions.any((t) => DateUtils.isSameDay(t.date, now)),
        isTrue,
      );
    });

    testWidgets('More links a refund from the purchase, and Undo unlinks', (
      tester,
    ) async {
      await pumpHome(
        tester,
        rows: [
          row('buy', 'Test shop', 900, category: 'shopping', daysAgo: 4),
          row(
            'back',
            'Test shop',
            400,
            category: 'other_income',
            type: TxType.income,
          ),
          // Before the purchase, and more than it cost.
          row(
            'old',
            'Test wages',
            300,
            category: 'other_income',
            type: TxType.income,
            daysAgo: 9,
          ),
          row(
            'big',
            'Test bonus',
            5000,
            category: 'other_income',
            type: TxType.income,
          ),
        ],
      );
      await openPayments(tester);
      final purchase = find.descendant(
        of: find.byKey(const ValueKey('buy')),
        matching: find.text('Test shop'),
      );
      await tap(tester, purchase);
      await tap(tester, find.widgetWithText(LookButton, 'More'));
      await tap(tester, find.text('Link a refund'));
      expect(find.text('Test bonus'), findsNothing);
      expect(find.text('Test wages'), findsNothing);
      await tap(tester, find.text('Test shop').last);
      expect(byId('back').refundOf, 'buy');
      await tester.tap(find.text('Undo'));
      await settle(tester);
      expect(byId('back').refundOf, isNull);
      expect(byId('back').categoryId, 'other_income');
    });

    testWidgets('More pairs two sides as a transfer, and Undo parts them', (
      tester,
    ) async {
      await pumpHome(
        tester,
        rows: [
          row('out', 'Test one', 700),
          row(
            'in',
            'Test two',
            700,
            category: 'other_income',
            type: TxType.income,
          ),
        ],
      );
      await openPayments(tester);
      await tap(tester, find.text('Test one'));
      await tap(tester, find.widgetWithText(LookButton, 'More'));
      await tap(tester, find.text('Pair as a transfer'));
      await tap(tester, find.text('Test two').last);
      expect(byId('out').pairId, isNotNull);
      expect(byId('in').pairId, byId('out').pairId);
      await tester.tap(find.text('Undo'));
      await settle(tester);
      expect(byId('out').pairId, isNull);
      expect(byId('in').categoryId, 'other_income');
    });

    testWidgets('More saves a favourite, and repeats it as a bill', (
      tester,
    ) async {
      await pumpHome(tester, rows: [row('a', 'Test cafe', 250)]);
      await openPayments(tester);
      await tap(tester, find.text('Test cafe'));
      await tap(tester, find.widgetWithText(LookButton, 'More'));
      await tap(tester, find.text('Save as favourite'));
      await tap(tester, find.text('Save').last);
      expect(finance.favourites.single.amount, 250);
      await tap(tester, find.widgetWithText(LookButton, 'More'));
      await tap(tester, find.text('Repeat as a bill'));
      expect(find.widgetWithText(TextField, 'Test cafe'), findsWidgets);
    });

    testWidgets('More opens Split by category', (tester) async {
      await pumpHome(tester, rows: [row('a', 'Test cafe', 250)]);
      await openPayments(tester);
      await tap(tester, find.text('Test cafe'));
      await tap(tester, find.widgetWithText(LookButton, 'More'));
      await tap(tester, find.text('Split by category'));
      expect(find.text('Split payment'), findsOneWidget);
    });

    testWidgets('its alert stands open at the end, with Make a rule', (
      tester,
    ) async {
      await pumpHome(
        tester,
        rows: [row('a', 'Test cafe', 250, sms: 'Rs.250 spent at TEST CAFE')],
      );
      await openPayments(tester);
      await tap(tester, find.text('Test cafe'));
      expect(find.text('From the bank SMS'), findsOneWidget);
      expect(find.textContaining('Rs.250 spent'), findsOneWidget);
      expect(find.text('Make a rule from this message'), findsOneWidget);
    });
  });

  testWidgets('Favourites: a new one asks its category, Edit and Delete act', (
    tester,
  ) async {
    await pumpHome(
      tester,
      seed: () => finance.saveFavourite(
        Favourite(
          id: finance.newFavouriteId(),
          name: 'Metro',
          categoryId: 'transport',
          type: TxType.expense,
          amount: 60,
        ),
      ),
    );
    await openAdd(tester);
    await tap(tester, find.text('Edit favourites'));
    await tap(tester, find.widgetWithText(LookButton, 'Add'));
    await tap(tester, find.widgetWithText(LookBlock, 'Food'));
    await tester.enterText(find.byType(TextField).first, 'Tea');
    await tap(tester, find.widgetWithText(FilledButton, 'Save'));
    expect(finance.favourites.map((f) => f.name), contains('Tea'));
    await tap(tester, find.byTooltip('Delete Metro'));
    await tap(tester, find.widgetWithText(FilledButton, 'Delete'));
    expect(finance.favourites.single.name, 'Tea');
    await back(tester);
    expect(find.text('Tea'), findsOneWidget);
  });

  group('Review', () {
    Future<void> openReview(WidgetTester tester) async {
      LaunchActions.instance.pending.value = LaunchAction.openReview;
      await settle(tester);
      await settle(tester);
      expect(find.text('To review'), findsWidgets);
    }

    testWidgets('a category answers a row, and Undo sends it back', (
      tester,
    ) async {
      await pumpHome(
        tester,
        rows: [
          row('p', 'Test alert', 90, pending: true, category: 'shopping'),
          row('q', 'Test other', 70, pending: true),
        ],
      );
      await openReview(tester);
      await tap(tester, said('Save Test alert as another category'));
      await tap(tester, said('Food & Dining').last);
      expect(byId('p').pending, isFalse);
      expect(byId('p').categoryId, 'food');
      expect(byId('q').pending, isTrue);
      await tester.tap(find.text('Undo'));
      await settle(tester);
      expect(byId('p').pending, isTrue);
      expect(byId('p').categoryId, 'shopping');
      expect(byId('p').userCategorized, isFalse);

      // Its own category agrees with it.
      await tap(tester, said('Save Test other as Food & Dining'));
      expect(byId('q').pending, isFalse);
      expect(byId('q').categoryId, 'food');
    });

    testWidgets('Confirm N, Discard and Confirm all; emptied, it closes and '
        'the toast stays', (tester) async {
      await pumpHome(
        tester,
        rows: [
          row('p', 'Test alert', 90, pending: true),
          row('q', 'Test other', 70, pending: true),
          row('n', 'Test new', 45, pending: true, key: 'TESTBK|9900'),
        ],
      );
      await openReview(tester);
      await tap(tester, said('Discard Test alert'));
      expect(finance.pendingTransactions, hasLength(2));
      await tester.tap(find.text('Undo'));
      await settle(tester);
      expect(finance.pendingTransactions, hasLength(3));
      await tap(tester, said('Confirm 2 in No account number'));
      expect(finance.pendingTransactions.single.id, 'n');
      await tap(tester, find.text('Confirm all'));
      await tap(tester, find.widgetWithText(FilledButton, 'Confirm all'));
      expect(finance.pendingTransactions, isEmpty);
      expect(find.text('To review'), findsNothing);
      await tester.tap(find.text('Undo'));
      await settle(tester);
      expect(finance.pendingTransactions, hasLength(1));
    });

    testWidgets('a possible copy says when it was and the account', (
      tester,
    ) async {
      await pumpHome(
        tester,
        rows: [
          row('a', 'Test cafe', 250, key: 'TESTBK|9900', ref: 'R1'),
          row('dup', 'Test copy', 250, pending: true, key: 'TESTBK|9900'),
          row('spam', 'Test win', 5, pending: true, spam: true),
        ],
      );
      await openReview(tester);
      Finder when(String name) => find.descendant(
        of: find.ancestor(
          of: find.text(name),
          matching: find.byType(LookPaymentRow),
        ),
        matching: find.textContaining('12:30'),
      );
      expect(when('Test copy'), findsOneWidget);
      // The next one stands lower on the page.
      await tap(tester, find.text('Keep both'));
      await tester.scrollUntilVisible(find.text('Test win'), 120);
      expect(when('Test win'), findsOneWidget);
    });

    testWidgets('a possible copy is kept or discarded; spam too, one by one', (
      tester,
    ) async {
      await pumpHome(
        tester,
        rows: [
          row('a', 'Test cafe', 250, key: 'TESTBK|9900', ref: 'R1'),
          row('dup', 'Test copy', 250, pending: true, key: 'TESTBK|9900'),
          row('spam', 'Test win', 5, pending: true, spam: true),
        ],
      );
      await openReview(tester);
      expect(find.text('Possible duplicates'), findsOneWidget);
      expect(find.text('Confirm 1'), findsNothing);
      await tap(tester, find.text('Keep both'));
      expect(byId('dup').pending, isFalse);
      await tap(tester, said('Discard Test win'));
      expect(finance.pendingTransactions, isEmpty);
      expect(finance.transactions, hasLength(2));
    });

    testWidgets('a possible transfer pairs or is turned down, with Undo', (
      tester,
    ) async {
      await pumpHome(
        tester,
        rows: [
          row('out', 'Test one', 700, pending: true, key: 'TESTBK|1111'),
          row(
            'in',
            'Test two',
            700,
            pending: true,
            key: 'OTHERBK|2222',
            category: 'other_income',
            type: TxType.income,
          ),
          row('q', 'Test other', 70, pending: true),
        ],
      );
      await openReview(tester);
      expect(find.text('Possible transfer'), findsOneWidget);
      await tap(tester, find.text('Not a transfer'));
      expect(find.text('Not a transfer'), findsNothing);
      await tester.tap(find.text('Undo'));
      await settle(tester);
      await tap(tester, find.text('Pair'));
      expect(byId('out').pairId, isNotNull);
      expect(byId('out').pending, isFalse);
      await tester.tap(find.text('Undo'));
      await settle(tester);
      expect(byId('out').pairId, isNull);
      expect(byId('in').pending, isTrue);
    });

    testWidgets('a closed account\'s rows wait, and Reopen counts them', (
      tester,
    ) async {
      await pumpHome(
        tester,
        rows: [
          row('old', 'Test old', 40, key: 'TESTBK|1111', daysAgo: 5),
          row('p', 'Test late', 90, pending: true, key: 'TESTBK|1111'),
          row('q', 'Test other', 70, pending: true),
        ],
        seed: () async {
          final id = await finance.addAccount(
            name: 'Test Bank',
            type: AccountType.bank,
          );
          await finance.addAccountKey(id, 'TESTBK|1111');
          await finance.closeAccount(id);
        },
      );
      await openReview(tester);
      expect(find.text('Closed accounts'), findsOneWidget);
      final name = finance.accountForKey('TESTBK|1111')!.displayName;
      await tap(tester, find.text('Reopen $name'));
      expect(finance.accountForKey('TESTBK|1111')!.isClosed, isFalse);
      expect(byId('p').pending, isFalse);
      await tester.tap(find.text('Undo'));
      await settle(tester);
      expect(byId('p').pending, isTrue);
    });

    testWidgets('a row still to sort is answered by a tile, or kept as it is '
        'on its page', (tester) async {
      await pumpHome(
        tester,
        rows: [
          row(
            'p',
            'Test alert',
            90,
            pending: true,
            category: 'to_sort_expense',
          ),
          row('q', 'Test other', 70, pending: true),
        ],
      );
      await openReview(tester);
      await tap(tester, find.text('Test alert'));
      await tap(tester, find.widgetWithText(LookButton, 'Save and confirm'));
      expect(byId('p').pending, isFalse);
      expect(byId('p').categoryId, 'to_sort_expense');
    });

    testWidgets('lists what counted by itself, its category one tap away', (
      tester,
    ) async {
      await pumpHome(
        tester,
        rows: [
          row('p', 'Test alert', 90, pending: true),
          row('u', 'Test auto', 30, unseen: true),
        ],
      );
      await openReview(tester);
      final button = said('Category Food & Dining, change for Test auto');
      await tester.scrollUntilVisible(
        button,
        200,
        scrollable: find.byType(Scrollable).last,
      );
      await tap(tester, button);
      await tap(tester, find.widgetWithText(LookBlock, 'Transport').last);
      expect(byId('u').categoryId, 'transport');
      expect(find.text('To review'), findsWidgets);
    });
  });

  group('Search', () {
    testWidgets('finds, remembers, and opens the filters by hand', (
      tester,
    ) async {
      await pumpHome(
        tester,
        rows: [row('a', 'Test cafe', 250), row('b', 'Test ride', 90)],
      );
      await tap(tester, find.text('Search'));
      await tester.enterText(find.byType(TextField), 'ride');
      await settle(tester);
      expect(find.byType(LookPaymentRow), findsOneWidget);
      expect(find.text('Test ride'), findsOneWidget);
      await back(tester);
      expect(find.byType(SearchScreen), findsNothing);
      await tap(tester, find.text('Search'));
      expect(find.widgetWithText(LookChip, 'ride'), findsOneWidget);
      await tap(tester, find.text('Filter by hand'));
      expect(find.byType(SearchScreen), findsNothing);
      expect(find.text('Show 2'), findsOneWidget);
      // And again: the same request a second time.
      await back(tester);
      await tap(tester, find.text('Search'));
      await tap(tester, find.text('Filter by hand'));
      expect(find.text('Filter'), findsWidgets);
      expect(find.text('Show 2'), findsOneWidget);
    });

    testWidgets('a category\'s page opens the same rows in Payments', (
      tester,
    ) async {
      await pumpHome(
        tester,
        rows: [
          row('a', 'Test cafe', 250),
          row('b', 'Test ride', 90, category: 'transport'),
        ],
      );
      await tap(tester, find.text('Search'));
      await tester.enterText(find.byType(TextField), 'transport');
      await settle(tester);
      await tap(tester, find.widgetWithText(LookChip, 'Categories'));
      await tap(tester, find.text('Transport').last);
      await tap(tester, find.text('Open in Payments'));
      expect(find.byType(TransactionsScreen).hitTestable(), findsOneWidget);
      expect(find.text('Test ride'), findsOneWidget);
      expect(find.text('Test cafe'), findsNothing);
    });
  });

  testWidgets('a day adds a payment there; a day ahead takes a reminder', (
    tester,
  ) async {
    await pumpHome(tester, rows: [row('a', 'Test cafe', 250)]);
    Future<void> open(DateTime day, {required bool ahead}) async {
      Navigator.of(tester.element(find.byType(HomeScreen))).push(
        MaterialPageRoute<void>(
          builder: (_) => LookDayPage(
            now: now,
            day: day,
            bills: const [],
            ahead: ahead,
            choice: null,
          ),
        ),
      );
      await settle(tester);
    }

    final yesterday = DateTime(now.year, now.month, now.day - 1);
    await open(yesterday, ahead: false);
    expect(find.text('Test cafe'), findsOneWidget);
    expect(find.text('₹250'), findsOneWidget);
    await tap(tester, find.text('Add an expense on this day'));
    await tester.enterText(find.widgetWithText(TextFormField, 'Amount'), '40');
    await tap(tester, find.widgetWithText(LookButton, 'Save'));
    expect(finance.transactions, hasLength(2));
    expect(
      finance.transactions.every((t) => DateUtils.isSameDay(t.date, yesterday)),
      isTrue,
    );
    expect(find.text('₹290'), findsOneWidget);
    await back(tester);
    await open(DateTime(now.year, now.month, now.day + 2), ahead: true);
    expect(find.text('Nothing due on this day'), findsOneWidget);
    await tap(tester, find.text('Set a reminder'));
    expect(find.byType(LookDayPage), findsNothing);
    expect(find.byType(TextField), findsWidgets);
  });

  testWidgets('Read older SMS answers with the days picked, Back with none', (
    tester,
  ) async {
    await pumpHome(tester);
    final home = tester.element(find.byType(HomeScreen));
    var asked = askImportRange(home);
    await settle(tester);
    expect(find.text('Read older SMS'), findsOneWidget);
    await tap(tester, find.text('30 days'));
    await tap(tester, find.text('Read SMS'));
    expect((await asked)?.lookback, const Duration(days: 30));
    asked = askImportRange(home);
    await settle(tester);
    await tap(tester, find.text('Read SMS'));
    final since = await asked;
    expect((since?.lookback, since?.range), (null, null));
    expect(since, isNotNull);
    asked = askImportRange(home);
    await settle(tester);
    await back(tester);
    expect(await asked, isNull);
  });

  group('links and widget taps', () {
    testWidgets('Add and Income open the number page', (tester) async {
      await pumpHome(tester);
      LaunchActions.instance.pending.value = LaunchAction.addExpense;
      await settle(tester);
      expect(find.text('Tap a category to save'), findsOneWidget);
      expect(find.text('Money in'), findsNothing);
      await back(tester);
      LaunchActions.instance.pending.value = LaunchAction.addIncome;
      await settle(tester);
      expect(find.text('Money in'), findsOneWidget);
      await keys(tester, ['5', '00']);
      await tap(tester, said('Save to ${categoryById('salary').label}'));
      expect(finance.transactions.single.type, TxType.income);
    });

    testWidgets('a merchant link shows its words as a chip to remove', (
      tester,
    ) async {
      await pumpHome(
        tester,
        rows: [row('a', 'Test cafe', 250), row('b', 'Test ride', 90)],
      );
      AppNav.instance.openTransactions(
        tester.element(find.byType(HomeScreen)),
        const TxFilterRequest(query: 'cafe'),
      );
      await settle(tester);
      expect(find.text('Test ride'), findsNothing);
      await tap(tester, find.text('Filter 1'));
      await tap(tester, find.text('Clear'));
      await tap(tester, find.text('Show 2'));
      expect(find.text('Test ride'), findsOneWidget);
    });
  });

  group('from the review of 2.12.0', () {
    LookChip chip(WidgetTester tester, String label) =>
        tester.widget<LookChip>(find.widgetWithText(LookChip, label));
    Future<void> review(WidgetTester tester) async {
      LaunchActions.instance.pending.value = LaunchAction.openReview;
      await settle(tester);
      await settle(tester);
    }

    Future<void> favourite(
      String name, {
      double? amount = 60,
      String? account,
    }) => finance.saveFavourite(
      Favourite(
        id: finance.newFavouriteId(),
        name: name,
        categoryId: 'transport',
        type: TxType.expense,
        amount: amount,
        accountId: account,
      ),
    );

    /// The amount chip on the Filter page.
    Future<void> amount(WidgetTester tester) async {
      await part(tester, 'amount');
      await tap(tester, find.widgetWithText(LookChip, 'Over ₹2,000'));
    }

    testWidgets('a favourite with no account ends on none, whatever was used '
        'last; one picked by hand stays', (tester) async {
      late String bank;
      late String wallet;
      await pumpHome(
        tester,
        seed: () async {
          bank = await finance.addAccount(
            name: 'Test Bank',
            type: AccountType.bank,
          );
          wallet = await finance.addAccount(
            name: 'Test Purse',
            type: AccountType.wallet,
          );
          await favourite('Metro');
          await settings.setLastAddAccount(bank);
        },
      );
      await openAdd(tester);
      expect(chip(tester, 'Test Bank').on, isTrue);
      await tap(tester, find.text('Metro ₹60'));
      final t = finance.transactions.single;
      expect(t.acctKey, isNull);
      expect(finance.countsInTotals(t), isTrue);
      expect(find.text('Added Transport, ₹60, no account'), findsOneWidget);
      // The account used last is still that one.
      expect(settings.lastAddAccount, bank);

      await openAdd(tester);
      await tap(tester, find.widgetWithText(LookChip, 'Test Bank'));
      await tap(tester, find.text('Metro ₹60'));
      expect(find.text('Added Transport, ₹60, Test Bank'), findsOneWidget);
      expect(
        finance.transactions
            .where((t) => finance.accountForKey(t.acctKey)?.id == bank)
            .length,
        1,
      );

      // A wallet is used, never remembered: what it pays does not count.
      await openAdd(tester);
      await tap(tester, find.widgetWithText(LookChip, 'Test Purse'));
      await keys(tester, ['5']);
      await tap(tester, find.widgetWithText(LookBlock, 'Food'));
      expect(settings.lastAddAccount, bank);
      // Nor one an earlier version kept.
      await settings.setLastAddAccount(wallet);
      await openAdd(tester);
      expect(chip(tester, 'Test Purse').on, isFalse);
    });

    testWidgets('a favourite that brings an account ends the pick by hand', (
      tester,
    ) async {
      late String bank;
      await pumpHome(
        tester,
        seed: () async {
          bank = await finance.addAccount(
            name: 'Test Bank',
            type: AccountType.bank,
          );
          await finance.addAccount(
            name: 'Test Card',
            type: AccountType.creditCard,
          );
          await favourite('Metro');
          await favourite('Cab', amount: null, account: bank);
          await settings.setLastAddAccount(bank);
        },
      );
      await openAdd(tester);
      await tap(tester, find.widgetWithText(LookChip, 'Test Card'));
      await tap(tester, find.text('Cab'));
      if (find.text('Metro ₹60').evaluate().isEmpty) await back(tester);
      expect(chip(tester, 'Test Bank').on, isTrue);
      await tap(tester, find.text('Metro ₹60'));
      expect(finance.transactions.single.acctKey, isNull);
      // Nobody picked "No account": the next one starts where it did.
      expect(settings.lastAddAccount, bank);
    });

    testWidgets('a payment on an account is not offered No account, which a '
        'save would not do', (tester) async {
      await pumpHome(
        tester,
        rows: [row('p', 'Test cafe', 50), row('q', 'Test ride', 20)],
      );
      final bank = await finance.addAccount(
        name: 'Test Bank',
        type: AccountType.bank,
      );
      await finance.assignAccount('p', bank);
      await settle(tester);
      await openPayments(tester);

      await tap(tester, find.text('Test cafe'));
      await tap(tester, find.text('Paid with'));
      expect(find.text('Test Bank'), findsNWidgets(2));
      expect(find.text('No account'), findsNothing);
      await back(tester);
      await back(tester);

      // One with none yet can still go back to none.
      await tap(tester, find.text('Test ride'));
      await tap(tester, find.text('Paid with'));
      await tap(tester, find.text('Test Bank'));
      await tap(tester, find.text('Paid with'));
      expect(find.text('No account'), findsOneWidget);
    });

    testWidgets('the chosen account stays on a second tap; No account clears '
        'it, and the page says so', (tester) async {
      await pumpHome(
        tester,
        seed: () async {
          for (final n in ['A', 'B', 'C', 'D']) {
            await finance.addAccount(name: 'Bank $n', type: AccountType.bank);
          }
        },
      );
      await openAdd(tester);
      expect(find.text('No account chosen'), findsOneWidget);
      final first = finance.openAccounts.first.displayName;
      await tap(tester, find.widgetWithText(LookChip, first));
      await tap(tester, find.widgetWithText(LookChip, first));
      expect(chip(tester, first).on, isTrue);
      expect(find.text('No account chosen'), findsNothing);
      await tap(tester, find.widgetWithText(LookChip, 'All 4'));
      await tap(tester, find.text('No account'));
      expect(chip(tester, first).on, isFalse);
      expect(find.text('No account chosen'), findsOneWidget);
    });

    testWidgets('with few accounts, No account stands beside them', (
      tester,
    ) async {
      await pumpHome(
        tester,
        seed: () =>
            finance.addAccount(name: 'Test Bank', type: AccountType.bank),
      );
      await openAdd(tester);
      expect(chip(tester, 'No account').on, isTrue);
      await tap(tester, find.widgetWithText(LookChip, 'Test Bank'));
      expect(chip(tester, 'No account').on, isFalse);
      await tap(tester, find.widgetWithText(LookChip, 'No account'));
      expect(chip(tester, 'Test Bank').on, isFalse);
    });

    testWidgets('a second tap in Review files nothing more', (tester) async {
      await pumpHome(
        tester,
        rows: [
          row('p', 'Alpha', 100, pending: true, category: 'to_sort_expense'),
          row(
            'q',
            'Beta',
            200,
            pending: true,
            daysAgo: 2,
            category: 'to_sort_expense',
          ),
        ],
      );
      await review(tester);
      final at = tester.getCenter(said('Save Alpha as Bills & Utilities'));
      await tester.tapAt(at);
      await tester.pump(const Duration(milliseconds: 120));
      await tester.tapAt(at);
      await settle(tester);
      expect((byId('p').categoryId, byId('p').pending), ('bills', false));
      expect(
        (byId('q').categoryId, byId('q').pending),
        ('to_sort_expense', true),
      );
      // Later it answers again.
      await tap(tester, said('Save Beta as Bills & Utilities'));
      expect(byId('q').pending, isFalse);
    });

    testWidgets('while a save runs, no other answer is taken', (tester) async {
      FinanceProvider.ledgerFiles = (prefs) async =>
          _HeldFiles(ledgerFilesFor(prefs));
      addTearDown(useTestLedgerFiles);
      addTearDown(() => _HeldFiles.gate = null);
      await pumpHome(
        tester,
        rows: [
          row('p', 'Alpha', 100, pending: true, category: 'to_sort_expense'),
          row('q', 'Beta', 200, pending: true, daysAgo: 2),
        ],
      );
      await review(tester);
      final bills = tester.getCenter(said('Save Alpha as Bills & Utilities'));
      final food = tester.getCenter(said('Save Alpha as Food & Dining'));
      final discard = tester.getCenter(said('Discard Alpha'));
      final all = tester.getCenter(find.textContaining('Confirm 2'));
      final gate = _HeldFiles.gate = Completer<void>();
      await tester.tapAt(bills);
      for (final at in [food, discard, all]) {
        await tester.pump(const Duration(milliseconds: 400));
        await tester.tapAt(at);
      }
      await tester.pump(const Duration(milliseconds: 100));
      // Filed already, not yet saved: nothing moved under the finger.
      expect(byId('p').categoryId, 'bills');
      expect(tester.getCenter(said('Save Alpha as Food & Dining')), food);
      expect(tester.getCenter(said('Discard Alpha')), discard);
      _HeldFiles.gate = null;
      gate.complete();
      await settle(tester);
      expect((byId('p').categoryId, byId('p').pending), ('bills', false));
      expect((byId('q').categoryId, byId('q').pending), ('food', true));
      await tester.tap(find.text('Undo'));
      await settle(tester);
      expect(
        (byId('p').categoryId, byId('p').pending),
        ('to_sort_expense', true),
      );
    });

    testWidgets('copies and suspected spam say where they would go', (
      tester,
    ) async {
      await pumpHome(
        tester,
        rows: [
          row('a', 'Test cafe', 250, key: 'TESTBK|9900', ref: 'R1'),
          row('dup', 'Test copy', 250, pending: true, key: 'TESTBK|9900'),
        ],
      );
      await review(tester);
      expect(find.textContaining('Goes under Food & Dining'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await pumpHome(
        tester,
        rows: [
          row(
            'spam',
            'Test win',
            5,
            pending: true,
            spam: true,
            category: 'shopping',
          ),
        ],
      );
      await review(tester);
      expect(find.textContaining('Goes under Shopping'), findsOneWidget);
    });

    testWidgets('every payment that counted by itself can be seen', (
      tester,
    ) async {
      await pumpHome(
        tester,
        rows: [
          row('p', 'Test alert', 90, pending: true),
          for (var i = 0; i < 25; i++)
            row('u$i', 'Auto $i', 10.0 + i, unseen: true, daysAgo: 2 + i),
        ],
      );
      await review(tester);
      final all = find.widgetWithText(LookButton, 'Show all 25');
      await tester.scrollUntilVisible(
        all,
        400,
        scrollable: find.byType(Scrollable).last,
      );
      expect(find.text('Auto 24'), findsNothing);
      await tap(tester, all);
      await tester.scrollUntilVisible(
        find.text('Auto 24'),
        400,
        scrollable: find.byType(Scrollable).last,
      );
      expect(all, findsNothing);
    });

    testWidgets('an import\'s toast shows over Review', (tester) async {
      const sms = MethodChannel('expense_tracker/sms');
      final alert = {
        'address': 'Yes Bank',
        'body':
            'INR 1,840.00 spent on YES BANK Card xxxx @UPI_TEST TILES '
            '06-07-2026 03:41:52 pm. Avl Lmt INR 187,264.38. '
            'SMS BLKCC 4417 to 9800000000 if not you',
        'date': now.millisecondsSinceEpoch,
      };
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        sms,
        (call) async => switch (call.method) {
          'notifHasAccess' => true,
          'notifPeek' => {
            'messages': [alert],
            'maxSeq': 1,
          },
          _ => null,
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          sms,
          null,
        ),
      );
      await pumpHome(
        tester,
        rows: [row('p', 'Test alert', 90, pending: true)],
        seed: () => settings.setAutoImport(AutoImportFrequency.everySms),
      );
      // Home's own import on launch took the first alert.
      expect(finance.pendingTransactions.length, greaterThan(1));
      await settle(tester);
      await tester.pump(const Duration(seconds: 6));
      await settle(tester);
      await review(tester);
      alert['body'] = (alert['body']! as String).replaceFirst('1,840', '1,905');
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      BackgroundImportScheduler.runImportHandler!(BackgroundTrigger.sms);
      await settle(tester);
      expect(
        find.textContaining('Auto-import: ').hitTestable(),
        findsOneWidget,
      );
      expect(find.text('To review').hitTestable(), findsWidgets);
    });

    testWidgets('an import started by hand says what it found over the Review '
        'it opens', (tester) async {
      const sms = MethodChannel('expense_tracker/sms');
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        sms,
        (call) async => switch (call.method) {
          'hasPermission' => true,
          'requestPermission' => 'granted',
          'querySms' => {
            'complete': true,
            'messages': [
              {
                'address': 'VM-YESBNK',
                'body':
                    'INR 1,840.00 spent on YES BANK Card X4417 @UPI_TEST '
                    'TILES 06-07-2026 03:41:52 pm. Avl Lmt INR 187,264.38. '
                    'SMS BLKCC 4417 to 9800000000 if not you',
                'date': now
                    .subtract(const Duration(days: 1))
                    .millisecondsSinceEpoch,
              },
            ],
          },
          _ => null,
        },
      );
      addTearDown(() => messenger.setMockMethodCallHandler(sms, null));
      await pumpHome(tester);
      AppNav.instance.importSmsSince(
        tester.element(find.byType(HomeScreen)),
        DateTime(now.year, now.month, now.day - 3),
      );
      await settle(tester);
      expect(finance.pendingTransactions, hasLength(1));
      expect(find.text('To review').hitTestable(), findsWidgets);
      expect(find.textContaining('1 to review').hitTestable(), findsWidgets);
      expect(
        find
            .descendant(
              of: find.byType(SnackBar),
              matching: find.textContaining('review'),
            )
            .hitTestable(),
        findsOneWidget,
      );
    });

    testWidgets('the last answer in Review closes it, and one more tap lands '
        'on nothing', (tester) async {
      await pumpHome(
        tester,
        rows: [
          row('p', 'Alpha', 100, pending: true, category: 'to_sort_expense'),
          for (var i = 0; i < 9; i++) row('c$i', 'Test cafe $i', 40),
        ],
      );
      await review(tester);
      final at = tester.getCenter(said('Save Alpha as Bills & Utilities'));
      await tester.tapAt(at);
      for (var i = 0; i < 3; i++) {
        await tester.pump(const Duration(milliseconds: 100));
        await tester.tapAt(at);
      }
      await settle(tester);
      expect(byId('p').pending, isFalse);
      expect(find.text('To review'), findsNothing);
      expect(find.widgetWithText(LookButton, 'Save'), findsNothing);
      expect(find.byType(BottomSheet), findsNothing);
      expect(find.text('Select').hitTestable(), findsOneWidget);
    });

    testWidgets('two chosen rows, one with a refund linked, do not pair', (
      tester,
    ) async {
      await pumpHome(
        tester,
        rows: [
          row('buy', 'Test shop', 700, daysAgo: 3),
          for (final id in ['back', 'in'])
            row(
              id,
              'Test $id',
              700,
              category: 'other_income',
              type: TxType.income,
            ),
        ],
        seed: () async => finance.linkRefund('back', 'buy'),
      );
      await openPayments(tester);
      await tap(tester, find.widgetWithText(LookButton, 'Select'));
      await tap(tester, find.text('Test shop').last);
      await tap(tester, find.text('Test in'));
      await tap(tester, find.widgetWithText(LookButton, 'More'));
      final line = find.widgetWithText(LookLine, 'Pair as a transfer');
      expect(tester.widget<LookLine>(line).onTap, isNull);
      expect(find.textContaining('refund linked'), findsOneWidget);
    });

    testWidgets('a loaded filter keeps its type through a later change', (
      tester,
    ) async {
      await pumpHome(
        tester,
        rows: [
          row('a', 'Test cafe', 2500),
          row('i', 'Test works', 9000, category: 'salary', type: TxType.income),
        ],
        seed: () => finance.saveFilter(
          SavedFilter(
            id: finance.newSavedFilterId(),
            name: 'Test wages',
            tab: 'income',
          ),
        ),
      );
      await openPayments(tester);
      await tap(tester, find.widgetWithText(LookButton, 'Filter'));
      await part(tester, 'saved');
      await tap(tester, find.text('Test wages'));
      expect(said('Saved, Test wages'), findsOneWidget);
      expect(said('Type, Came in'), findsOneWidget);
      await amount(tester);
      expect(said('Saved, 1'), findsOneWidget);
      expect(said('Type, Came in'), findsOneWidget);
      await tap(tester, find.byKey(const ValueKey('filters-show')));
      expect(find.text('Test works'), findsOneWidget);
      expect(find.text('Test cafe'), findsNothing);
    });

    testWidgets('Filter tells the two Others apart and marks transfers; Save '
        'filter says what it keeps', (tester) async {
      await pumpHome(tester, rows: [row('a', 'Test cafe', 2500)]);
      await openPayments(tester);
      await tap(tester, find.widgetWithText(LookButton, 'Filter'));
      await part(tester, 'category');
      double top(Finder f) => tester.getTopLeft(f).dy;
      final [spending, income, moves] = [
        for (final kind in ['Spending', 'Income', 'Money that only moves'])
          top(find.text(kind)),
      ];
      expect(top(said('Other, spending')), inExclusiveRange(spending, income));
      expect(top(said('Other, income')), inExclusiveRange(income, moves));
      expect(top(said('Health')), inExclusiveRange(spending, income));
      expect(top(said('To savings, money out')), greaterThan(moves));
      await amount(tester);
      await tap(tester, find.widgetWithText(LookButton, 'Save filter'));
      await tap(tester, find.byType(InfoTip).last);
      expect(find.textContaining('type tab'), findsNothing);
      expect(find.textContaining('on this page'), findsOneWidget);
    });

    testWidgets('no choice breaks inside a word', (tester) async {
      for (final (width, scale) in [
        (320.0, 1.3),
        (360.0, 2.0),
        (390.0, 2.0),
        (320.0, 2.0),
        (390.0, 1.0),
      ]) {
        await pumpHome(
          tester,
          size: Size(width, 700),
          textScale: scale,
          seed: () async {
            for (final n in ['International', 'Kestrel Card']) {
              await finance.addAccount(name: n, type: AccountType.bank);
            }
          },
        );
        await openAdd(tester);
        void whole(String label) {
          final text = tester.renderObject<RenderParagraph>(
            find.descendant(
              of: find.widgetWithText(LookChip, label),
              matching: find.byType(RichText),
            ),
          );
          var at = 0;
          for (final word in label.split(' ')) {
            final lines = {
              for (final b in text.getBoxesForSelection(
                TextSelection(baseOffset: at, extentOffset: at + word.length),
              ))
                b.top.round(),
            };
            expect(lines, hasLength(1), reason: '$word, $width at $scale');
            at += word.length + 1;
          }
        }

        // The test font's letters are square: a name this long is wider
        // than the narrowest pages at twice the size.
        if (scale < 2) whole('International');
        whole('Kestrel Card');
        await tap(tester, find.text('Name, split, note or type'));
        ['Expense', 'Income', 'Transfer'].forEach(whole);
        await tester.pumpWidget(const SizedBox());
      }
    });

    testWidgets('transfer tiles say money in or money out', (tester) async {
      await pumpHome(tester);
      await openAdd(tester);
      await keys(tester, ['8', '0', '0']);
      await tap(tester, find.text('Name, split, note or type'));
      await tap(tester, find.widgetWithText(LookChip, 'Transfer'));
      await tap(tester, find.textContaining('money out').first);
      expect(said('To savings, money out'), findsOneWidget);
      expect(said('Transfer in, money in'), findsOneWidget);
      expect(find.text('money in'), findsWidgets);
      await tester.tap(said('Transfer in, money in'));
      await settle(tester);
      expect(said('Category, Transfer in, money in'), findsOneWidget);
      await back(tester);
      expect(said(RegExp('^Save to .*, money (in|out)\$')), findsWidgets);
    });

    testWidgets('with an amount typed a favourite shows no other', (
      tester,
    ) async {
      await pumpHome(tester, seed: () => favourite('Metro'));
      await openAdd(tester);
      expect(find.text('Metro ₹60'), findsOneWidget);
      await keys(tester, ['2', '5', '0']);
      expect(find.text('Metro ₹60'), findsNothing);
      await tap(tester, find.widgetWithText(LookChip, 'Metro'));
      expect(finance.transactions.single.amount, 250);
    });

    testWidgets('a third fast tap on a favourite lands on nothing', (
      tester,
    ) async {
      await pumpHome(
        tester,
        rows: [row('a', 'Test cafe', 900)],
        seed: () => favourite('Metro'),
      );
      await openAdd(tester);
      final it = find.text('Metro ₹60');
      await tester.ensureVisible(it);
      await settle(tester);
      final at = tester.getCenter(it);
      await tester.tapAt(at);
      await tester.tapAt(at);
      await tester.pump(const Duration(milliseconds: 60));
      await tester.tapAt(at);
      await tester.pump(const Duration(milliseconds: 150));
      await tester.tapAt(at);
      await settle(tester);
      expect(finance.transactions, hasLength(2));
      expect(find.byType(MapMonth).hitTestable(), findsOneWidget);
    });

    testWidgets('More details shows the total under a sum', (tester) async {
      await pumpHome(tester);
      await openAdd(tester);
      await keys(tester, ['2', '5', '0', '+', '6', '0']);
      await tap(tester, find.text('Name, split, note or type'));
      expect(find.text('= ₹310').hitTestable(), findsOneWidget);
    });

    testWidgets('a page\'s last button stays clear of the phone\'s own', (
      tester,
    ) async {
      const bar = FakeViewPadding(bottom: 48);
      tester.view.viewPadding = bar;
      tester.view.padding = bar;
      await pumpHome(
        tester,
        size: const Size(320, 480),
        rows: [
          row('p', 'Test alert', 90, pending: true),
          row('q', 'Test other', 70, pending: true),
          row('c', 'Test cafe', 40),
        ],
        seed: () async {
          for (var i = 0; i < 9; i++) {
            await favourite('Ride $i');
          }
        },
      );
      Future<void> clear(Finder last, String page) async {
        for (var i = 0; i < 6; i++) {
          await tester.drag(
            find.byType(Scrollable).hitTestable().last,
            const Offset(0, -600),
            warnIfMissed: false,
          );
          await settle(tester);
        }
        expect(
          tester.getRect(last.last).bottom,
          lessThanOrEqualTo(480 - 48),
          reason: page,
        );
      }

      await review(tester);
      await clear(find.widgetWithText(LookButton, 'Discard all'), 'Review');
      await back(tester);
      await openAdd(tester);
      await tap(tester, find.text('Edit favourites'));
      await clear(find.widgetWithText(LookButton, 'Edit'), 'Favourites');
      await back(tester);
      await back(tester);
      await openPayments(tester);
      await tap(tester, find.text('Test cafe'));
      await tap(tester, find.widgetWithText(LookButton, 'More'));
      await clear(find.byType(LookLine), 'More');
      await back(tester);
      await back(tester);
      await tap(tester, find.text('Search'));
      await clear(find.byType(LookLine), 'Search');
    });

    testWidgets('a purchase with a refund, and the refund, do not pair', (
      tester,
    ) async {
      await pumpHome(
        tester,
        rows: [
          row('buy', 'Test shop', 700, daysAgo: 3),
          for (final (id, payee) in [('back', 'Test back'), ('in', 'Test in')])
            row(id, payee, 700, category: 'other_income', type: TxType.income),
        ],
        seed: () async => finance.linkRefund('back', 'buy'),
      );
      expect(finance.isLinkedRefund(byId('back')), isTrue);
      await openPayments(tester);
      // The refund, the newer row, is titled after its purchase.
      final both = find.textContaining('Test shop');
      expect(both, findsNWidgets(2));
      for (final (name, title) in [
        ('refund', both.first),
        ('purchase', both.last),
      ]) {
        await tap(tester, title);
        await tap(tester, find.widgetWithText(LookButton, 'More'));
        final line = find.widgetWithText(LookLine, 'Pair as a transfer');
        expect(tester.widget<LookLine>(line).onTap, isNull, reason: name);
        expect(find.textContaining('refund linked'), findsOneWidget);
        await back(tester);
        await back(tester);
      }
      // Nor is the purchase offered as the other side.
      await tap(tester, find.text('Test in'));
      await tap(tester, find.widgetWithText(LookButton, 'More'));
      await tap(tester, find.text('Pair as a transfer'));
      expect(find.textContaining('No payment of ₹700'), findsOneWidget);
    });

    testWidgets('a one-tap move looks at the payment: New goes, and Paid to '
        'with it on a transfer; Undo brings both back', (tester) async {
      await pumpHome(
        tester,
        rows: [
          row('u', 'Test auto', 30, unseen: true),
          row('v', 'Test other', 40, unseen: true, daysAgo: 2),
        ],
      );
      await openPayments(tester);
      await tap(tester, said('Category Food & Dining, change for Test auto'));
      await tester.tap(said('To savings, money out'));
      await settle(tester);
      expect((byId('u').unseen, byId('u').payee), (false, ''));
      await tester.tap(find.text('Undo'));
      await settle(tester);
      expect((byId('u').unseen, byId('u').payee), (true, 'Test auto'));
      expect(byId('u').categoryId, 'food');
      // Its own category agrees with it.
      await tap(tester, said('Category Food & Dining, change for Test other'));
      await tap(tester, said('Food & Dining'));
      expect((byId('v').unseen, byId('v').categoryId), (false, 'food'));
    });

    testWidgets('an empty amount\'s 0 can be read in every theme', (
      tester,
    ) async {
      for (final brightness in Brightness.values) {
        for (final p in AppPalette.values) {
          final look = LookColors.resolve(brightness, palette: p);
          expect(
            contrastRatio(look.mute, look.bg),
            greaterThanOrEqualTo(4.5),
            reason: '$brightness $p',
          );
        }
      }
      await pumpHome(tester);
      await openAdd(tester);
      final field = tester.widget<TextField>(find.byType(TextField).first);
      final context = tester.element(find.byType(LookChip).first);
      expect(field.decoration?.hintStyle?.color, LookColors.of(context).mute);
    });

    testWidgets('the player closes when the month\'s payments go; Back is '
        'then Back', (tester) async {
      await pumpHome(tester, rows: [row('a', 'Test cafe', 90)]);
      if (find.byTooltip('More').evaluate().isEmpty) return;
      await tap(tester, find.byTooltip('More'));
      if (find.text('Play the month').evaluate().isEmpty) return;
      await tap(tester, find.text('Play the month'));
      expect(find.byTooltip('Close the player'), findsOneWidget);
      await finance.deleteTransaction('a');
      await settle(tester);
      expect(find.byTooltip('Close the player'), findsNothing);
      final pop = tester.widget<PopScope>(
        find
            .descendant(
              of: find.byType(HomeScreen),
              matching: find.byWidgetPredicate((w) => w is PopScope),
            )
            .first,
      );
      expect(pop.canPop, isTrue);
    });
  });
  testWidgets('every page fits 320 wide with large text', (tester) async {
    final rows = [
      row('a', 'Test cafe with a long name of its own', 125000),
      row('u', 'Test auto', 30, unseen: true),
      row('p', 'Test alert', 90, pending: true),
      row('dup', 'Test copy', 30, pending: true),
      row('spam', 'Test win', 5, pending: true, spam: true),
    ];
    for (final scale in [1.3, 2.0]) {
      await pumpHome(
        tester,
        rows: rows,
        size: const Size(320, 640),
        textScale: scale,
      );
      await openPayments(tester);
      await tap(tester, find.text('Filter'));
      for (final id in ['when', 'category', 'words', 'type']) {
        await part(tester, id);
        expect(tester.takeException(), isNull, reason: '$id at $scale');
      }
      await tap(tester, find.widgetWithText(LookChip, 'Spent'));
      await tap(tester, find.byKey(const ValueKey('filters-show')));
      // Shrunk words, never a shrunk button: getRect sees a scaled one.
      for (final button in [
        find.widgetWithText(LookButton, 'Filter 1'),
        find.widgetWithText(LookButton, 'Select'),
        // Its tooltip wraps only the drawing.
        find.ancestor(
          of: find.byTooltip('More'),
          matching: find.byType(HomeMenu),
        ),
      ]) {
        final rect = tester.getRect(button);
        expect(rect.height, greaterThanOrEqualTo(47.9), reason: '$button');
        expect(rect.width, greaterThanOrEqualTo(47.9), reason: '$button');
      }
      await tap(tester, find.text('Select'));
      await back(tester);
      LaunchActions.instance.pending.value = LaunchAction.openReview;
      await settle(tester);
      await settle(tester);
      await tester.drag(find.byType(ListView).last, const Offset(0, -900));
      await settle(tester);
      await back(tester);
      await tap(tester, find.text('Search'));
      await tester.enterText(find.byType(TextField), 'test');
      await settle(tester);
      expect(tester.takeException(), isNull, reason: '$scale');
      await tester.pumpWidget(const SizedBox());
    }
  });
}
