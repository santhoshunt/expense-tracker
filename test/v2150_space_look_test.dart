import 'dart:convert';
import 'dart:ui' as ui;

import 'package:expense_tracker/look/day_page.dart';
import 'package:expense_tracker/look/compare_page.dart';
import 'package:expense_tracker/look/history_page.dart';
import 'package:expense_tracker/look/look_colors.dart';
import 'package:expense_tracker/look/look_parts.dart';
import 'package:expense_tracker/look/look_theme.dart';
import 'package:expense_tracker/look/month_page.dart';
import 'package:expense_tracker/look/recap_page.dart';
import 'package:expense_tracker/look/space_paint.dart';
import 'package:expense_tracker/look/split_page.dart';
import 'package:expense_tracker/look/week_page.dart';
import 'package:expense_tracker/models/account.dart';
import 'package:expense_tracker/models/spend_budget.dart';
import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/providers/settings_provider.dart';
import 'package:expense_tracker/screens/accounts_screen.dart';
import 'package:expense_tracker/screens/add_transaction_sheet.dart';
import 'package:expense_tracker/screens/app_nav.dart';
import 'package:expense_tracker/screens/card_rewards_page.dart';
import 'package:expense_tracker/screens/category_management.dart';
import 'package:expense_tracker/screens/classifiers_screen.dart';
import 'package:expense_tracker/screens/cockpit_tabs.dart';
import 'package:expense_tracker/screens/home_screen.dart';
import 'package:expense_tracker/screens/people_screen.dart';
import 'package:expense_tracker/screens/search_screen.dart';
import 'package:expense_tracker/screens/settings_screen.dart';
import 'package:expense_tracker/services/drive_backup_service.dart';
import 'package:expense_tracker/services/spend_history.dart';
import 'package:expense_tracker/services/update_service.dart';
import 'package:expense_tracker/utils/contrast.dart';
import 'package:expense_tracker/widgets/balance_breakdown.dart';
import 'package:expense_tracker/widgets/budget_dialog.dart';
import 'package:expense_tracker/widgets/export_sheet.dart';
import 'package:expense_tracker/widgets/lock_gate.dart';
import 'package:expense_tracker/widgets/reminder_editor_dialog.dart';
import 'package:expense_tracker/widgets/review_sheet.dart';
import 'package:expense_tracker/widgets/tag_editor_dialog.dart';
import 'package:expense_tracker/widgets/update_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// v2.15.0: space as the dress of every page. The words stay easy to read,
/// the pages stay those of the map look, and a page at rest stands still.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDown(() => appLocked.value = true);

  final boundary = GlobalKey();
  late FinanceProvider finance;
  late SettingsProvider settings;

  Future<void> settle(WidgetTester tester, [int tenths = 16]) async {
    for (var i = 0; i < tenths; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  /// The pictures of space are read in real time.
  Future<void> readPictures(WidgetTester tester) => tester.runAsync(() async {
    for (var i = 0; i < 50; i++) {
      if ([
        'planets',
        'sky',
        'star',
        'ember',
        'system',
      ].every((n) => SpacePictures.instance[n] != null)) {
        return;
      }
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    fail('a picture of assets/space could not be read');
  });

  Future<void> seed() async {
    final now = DateTime.now();
    DateTime ago(int days) => now.subtract(Duration(days: days, hours: 1));
    final bank = await finance.addAccount(
      name: 'Plover Bank',
      type: AccountType.bank,
    );
    final card = await finance.addAccount(
      name: 'Kestrel Card',
      type: AccountType.creditCard,
      creditLimit: 100000,
    );
    final gold = await finance.addAccount(
      name: 'Gold RD',
      type: AccountType.savings,
    );
    await finance.setSavingsGoal(gold, 100000);
    for (final (i, (cat, name, sum)) in const [
      ('shopping', 'Orchard Stores', 8200.0),
      ('food', 'Blue Fern Cafe', 7450.0),
      ('bills', 'Lark Fibre', 6300.0),
      ('transport', 'Tern Cabs', 4150.0),
      ('health', 'Willow Clinic', 2600.0),
      ('education', 'Paper Heron', 2100.0),
      ('entertainment', 'Reel House', 1700.0),
      ('other_expense', 'Post Office', 160.0),
    ].indexed) {
      for (var m = 0; m < 4; m++) {
        final id = await finance.addTransaction(
          type: TxType.expense,
          categoryId: cat,
          amount: sum,
          note: '',
          payee: name,
          tags: cat == 'food' ? const ['Goa trip'] : const [],
          date: m == 0 ? ago(i % 3) : ago(m * 30 + i),
        );
        await finance.assignAccount(id, i.isEven ? bank : card);
      }
    }
    await finance.addTransaction(
      type: TxType.income,
      categoryId: 'salary',
      amount: 92000,
      note: '',
      payee: 'Studio Kite',
      date: ago(2),
    );
    await finance.setManualBalance(bank, 9150);
    await finance.setManualBalance(card, 12400);
    await finance.setManualBalance(gold, 60000);
    await finance.setCardCycle(
      card,
      statementDay: ago(6).day,
      dueDay: now.add(const Duration(days: 3)).day,
    );
    await finance.addReminder(
      name: 'Electricity',
      dayOfMonth: now.add(const Duration(days: 2)).day,
      expectedAmount: 1450,
      categoryId: 'bills',
    );
    await finance.addReminder(
      name: 'Water',
      dayOfMonth: now.add(const Duration(days: 4)).day,
      categoryId: 'bills',
    );
    await finance.addBudget(
      name: 'Eating',
      limit: 5000,
      mode: BudgetMode.include,
      categoryIds: {'food'},
    );
    for (final (name, sum, lent) in const [
      ('Asha Rao', 3200.0, true),
      ('Meera', 1850.0, false),
    ]) {
      await finance.addTransaction(
        type: lent ? TxType.expense : TxType.income,
        categoryId: lent ? kPaidForOthersCategoryId : kBorrowedCategoryId,
        amount: sum,
        note: '',
        people: lent ? [SplitShare(name: name, amount: sum)] : const [],
        owedTo: lent ? null : SplitShare(name: name, amount: sum),
        date: ago(1),
      );
    }
    await finance.addRule('fern cafe', 'food', tags: ['Office']);
  }

  Future<void> start(
    WidgetTester tester, {
    AppLook look = AppLook.space,
    double width = 390,
    double height = 844,
    double text = 1,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = Size(width, height);
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = text;
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    appLocked.value = false;
    SharedPreferences.setMockInitialValues({
      'look_v1': look.name,
      'theme_mode_v1': 'dark',
      'monthly_budget_v1': 60000.0,
      'transactions_v1': jsonEncode([
        Tx(
          id: 'p0',
          type: TxType.expense,
          categoryId: 'food',
          amount: 1530,
          note: 'Heron Diner',
          date: DateTime.now().subtract(const Duration(hours: 3)),
          pending: true,
        ).toJson(),
      ]),
    });
    finance = FinanceProvider();
    settings = SettingsProvider();
    await tester.runAsync(() async {
      await finance.load();
      await settings.load();
      await seed();
    });
    await tester.pumpWidget(
      RepaintBoundary(
        key: boundary,
        child: MultiProvider(
          providers: [
            ChangeNotifierProvider.value(value: finance),
            ChangeNotifierProvider.value(value: settings),
            Provider<DriveBackupService>(create: (_) => DriveBackupService()),
          ],
          child: Consumer<SettingsProvider>(
            builder: (_, s, _) => MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: appThemeFor(s.theme, Brightness.light),
              darkTheme: appThemeFor(s.theme, Brightness.dark),
              themeMode: s.mode,
              home: const HomeScreen(),
            ),
          ),
        ),
      ),
    );
    await settle(tester);
    if (look == AppLook.space) await readPictures(tester);
    await settle(tester, 3);
  }

  Future<void> stop(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 9));
  }

  final pages = <String, void Function(BuildContext)>{
    'the month map': (_) {},
    'Payments': (c) => AppNav.instance.openHomeTab(c, kHomeTabTransactions),
    'Accounts': (c) => AppNav.instance.openHomeTab(c, kHomeTabAccounts),
    'Add': (c) => showAddTransactionSheet(c),
    'a payment': (c) => showAddTransactionSheet(
      c,
      existing: finance.transactions.firstWhere((t) => t.categoryId == 'food'),
    ),
    'Review': (c) => showReviewSheet(c),
    'Search': (c) => Navigator.of(
      c,
    ).push(MaterialPageRoute<void>(builder: (_) => const SearchScreen())),
    'a day': (c) =>
        openLookDay(c, DateUtils.dateOnly(DateTime.now()), now: DateTime.now()),
    'the month': (c) => openLookMonth(c, DateTime.now()),
    'Trends': (c) =>
        openLookMonth(c, DateTime.now(), view: LookMonthView.trends),
    'the year': (c) =>
        openLookMonth(c, DateTime.now(), view: LookMonthView.year),
    'Day by day': (c) => openLookCompare(c, DateTime.now()),
    'a category': (c) => openLookHistory(
      c,
      const HistorySubject.category('food', 'Food & Dining'),
      DateTime.now(),
    ),
    'the week': (c) => openLookWeek(c, DateTime.now()),
    'the recap': (c) => openLookRecap(
      c,
      DateTime(DateTime.now().year, DateTime.now().month - 1),
    ),
    'By tag': (c) => openLookSplit(c, LookSplit.tags, DateTime.now()),
    'By group': (c) => openLookSplit(c, LookSplit.groups, DateTime.now()),
    for (final (i, name) in ['a bank', 'a card', 'savings'].indexed)
      name: (c) => showLookAccount(c, finance.accounts[i].id),
    'the balance': (c) => showBalanceBreakdownSheet(c, finance),
    'a new account': (c) => showAddAccountDialog(c),
    'rewards': (c) => openCardRewards(c, finance.accounts[1].id),
    'Who owes who': (c) => goPeople(c),
    'a person': (c) => showPersonSheet(c, personKey('Asha Rao')),
    'Budgets': (c) => goCockpitBudgets(c),
    'the monthly budget': (c) => openLookBudget(c),
    'a budget over its limit': (c) =>
        openLookBudget(c, id: finance.budgets.first.id),
    'a new budget': (c) => showBudgetDialog(c),
    'Bills': (c) => goBills(c),
    'Subscriptions': (c) => goCockpitSubscriptions(c),
    'EMIs': (c) => goCockpitEmis(c),
    'Big bills': (c) => openLookBigBills(c),
    'a new bill': (c) => showReminderEditor(c),
    'Settings': (c) => Navigator.of(
      c,
    ).push(MaterialPageRoute<void>(builder: (_) => const SettingsScreen())),
    'Notifications': (c) => goNotificationSettings(c),
    'Export': (c) => showExportSheet(c),
    'Categories': (c) => goCockpitCategories(c),
    'Groups': (c) => goCockpitGroups(c),
    'Tags': (c) => goCockpitTags(c),
    'a new category': (c) => showCategoryDialog(c),
    'Rules': (c) => goCockpitRules(c),
    'a tag': (c) => showTagEditor(c, 'Goa trip'),
    'a new rule': (c) => showRuleDialog(c, patternSuggestion: 'test cafe'),
    'the update': (c) => showUpdateSheet(
      c,
      UpdateList('2.14.0', [
        ReleaseOption(
          tag: 'v2.15.0',
          publishedAt: DateTime(2026, 12, 26),
          sizeBytes: 100 << 20,
          notes: 'One thing',
          downloadUrl: UpdateService.assetUrlFor('v2.15.0'),
        ),
      ]),
    ),
    'a date': (c) => showDatePicker(
      context: c,
      firstDate: DateTime(2020),
      lastDate: DateTime(2040),
    ).ignore(),
  };

  // Reached from another page by a tap.
  const within = {
    'Filter': ('Payments', 'Filter'),
    'Bills on a calendar': ('Bills', 'Show as a calendar'),
    'Appearance': ('Settings', 'Appearance'),
    'Privacy': ('Settings', 'Privacy'),
    'Backup and data': ('Settings', 'Backup and data'),
    'an account being edited': ('a card', 'Edit'),
  };

  Future<void> onEveryPage(
    WidgetTester tester,
    Future<void> Function(String name) look,
  ) async {
    BuildContext home() =>
        tester.element(find.byType(HomeScreen, skipOffstage: false));
    for (final name in [...pages.keys, ...within.keys]) {
      final (from, tap) = within[name] ?? (name, null);
      pages[from]!(home());
      await settle(tester);
      if (tap != null) {
        final line = find.text(tap);
        if (line.evaluate().isEmpty) {
          await tester.scrollUntilVisible(
            line,
            200,
            scrollable: find
                .byWidgetPredicate(
                  (w) =>
                      w is Scrollable && w.axisDirection == AxisDirection.down,
                )
                .hitTestable()
                .last,
          );
        }
        await Scrollable.ensureVisible(tester.element(line), alignment: 0.5);
        await tester.pump();
        await tester.tap(line);
        await settle(tester);
      }
      await look(name);
      Navigator.of(home()).popUntil((r) => r.isFirst);
      await settle(tester, 5);
      AppNav.instance.openHomeTab(home(), kHomeTabDashboard);
      await settle(tester, 5);
    }
  }

  /// The chart of a card's spending, Classic's own, is too wide for text
  /// twice as large on 320 in every look: below what a phone shows at first.
  bool tooWide(String name, double height, double text) =>
      const {'a card', 'an account being edited'}.contains(name) &&
      text == 2 &&
      height > 700;

  /// Every piece of text on screen with the part of it that shows, icons
  /// left out.
  List<(RenderParagraph, Rect)> words(WidgetTester tester) {
    final found = <(RenderParagraph, Rect)>[];
    final top = boundary.currentContext!.findRenderObject()!;
    void visit(RenderObject o, Rect clip) {
      if (o is RenderParagraph) {
        final said = o.text.toPlainText();
        final at = MatrixUtils.transformRect(
          o.getTransformTo(top),
          Offset.zero & o.size,
        ).intersect(clip);
        final icon = o.text.style?.fontFamily == 'MaterialIcons';
        if (!icon && said.trim().isNotEmpty && at.width > 1 && at.height > 1) {
          found.add((o, at));
        }
      }
      o.visitChildrenForSemantics((child) {
        var within = clip;
        if (o.describeApproximatePaintClip(child) case final cut?) {
          within = within.intersect(
            MatrixUtils.transformRect(o.getTransformTo(top), cut),
          );
        }
        if (within.width > 0 && within.height > 0) visit(child, within);
      });
    }

    visit(top, Offset.zero & tester.view.physicalSize);
    return found;
  }

  // As a phone shows it, then all of a long page at once.
  for (final (width, height, text) in const [
    (390.0, 844.0, 1.0),
    (390.0, 5000.0, 1.0),
    (360.0, 5000.0, 1.3),
    (320.0, 7000.0, 2.0),
  ]) {
    testWidgets('all words read at 4.5 to 1 on what is behind them, on every '
        'page, $width by $height, text $text', (tester) async {
      await start(tester, width: width, height: height, text: text);
      final poor = <String>[];
      InlineSpan clear(InlineSpan span) => span is! TextSpan
          ? span
          : TextSpan(
              text: span.text,
              style: (span.style ?? const TextStyle()).copyWith(
                color: Colors.transparent,
                decorationColor: Colors.transparent,
              ),
              children: span.children?.map(clear).toList(),
            );
      await onEveryPage(tester, (name) async {
        if (tooWide(name, height, text)) {
          tester.takeException();
          return;
        }
        final all = words(tester);
        final was = [for (final (o, _) in all) o.text];
        for (final (o, _) in all) {
          o.text = clear(o.text);
        }
        await tester.pump();
        final behind = (await tester.runAsync(() async {
          final box =
              boundary.currentContext!.findRenderObject()!
                  as RenderRepaintBoundary;
          final image = await box.toImage();
          final data = await image.toByteData();
          final width = image.width;
          image.dispose();
          return (data!, width);
        }))!;
        for (final (i, (o, at)) in all.indexed) {
          o.text = was[i];
          final ink = was[i].style?.color;
          // One that waits is faded, as in every look.
          if (ink == null || ink.a < 0.9) continue;
          var least = 99.0;
          for (var y = at.top.ceil(); y < at.bottom.floor(); y++) {
            for (var x = at.left.ceil(); x < at.right.floor(); x++) {
              final p = (y * behind.$2 + x) * 4;
              final under = Color.fromARGB(
                255,
                behind.$1.getUint8(p),
                behind.$1.getUint8(p + 1),
                behind.$1.getUint8(p + 2),
              );
              final ratio = contrastRatio(ink, under);
              if (ratio < least) least = ratio;
            }
          }
          if (least < 4.5) {
            poor.add(
              '$name: "${was[i].toPlainText()}" ${least.toStringAsFixed(2)}',
            );
          }
        }
        await tester.pump();
        expect(tester.takeException(), isNull, reason: name);
      });
      expect(poor, isEmpty, reason: poor.join('\n'));
      await stop(tester);
    }, timeout: const Timeout(Duration(minutes: 5)));
  }

  for (final (width, height, text) in const [
    (360.0, 760.0, 1.0),
    (360.0, 760.0, 1.3),
    (390.0, 844.0, 1.3),
    (320.0, 640.0, 2.0),
    (360.0, 5000.0, 1.3),
    (320.0, 7000.0, 2.0),
  ]) {
    testWidgets('every page fits, $width by $height, text $text', (
      tester,
    ) async {
      await start(tester, width: width, height: height, text: text);
      await onEveryPage(tester, (name) async {
        final wrong = tester.takeException();
        if (!tooWide(name, height, text)) {
          expect(wrong, isNull, reason: name);
        }
      });
      await stop(tester);
    }, timeout: const Timeout(Duration(minutes: 5)));
  }

  testWidgets('every page has the words and the buttons of the map look', (
    tester,
  ) async {
    // What names a drawing, and the comet's chart, which Trends has in space
    // alone.
    const drawing = [
      'is yours to spend. Solid is money you owe.',
      'Striped is what you still have.',
      'is more. Tap a day to see its bills.',
      // The look's own name, on Settings.
      ', Default accent',
    ];
    final said = <AppLook, Map<String, List<String>>>{};
    final taps = <AppLook, Map<String, List<String>>>{};
    final handle = tester.ensureSemantics();
    for (final look in [AppLook.map, AppLook.space]) {
      // Tall, so that all of a page is there.
      await start(tester, look: look, height: 6000);
      said[look] = {};
      taps[look] = {};
      await onEveryPage(tester, (name) async {
        said[look]![name] = [
          for (final (o, _) in words(tester))
            if (o.text.toPlainText() case final t
                when !drawing.any(t.contains) &&
                    !t.contains(RegExp(r'\d+:\d\d [AP]M')))
              t,
        ]..sort();
        final can = <String>[];
        void visit(SemanticsNode node) {
          final data = node.getSemanticsData();
          if (data.hasAction(SemanticsAction.tap)) {
            can.add(
              '${data.label.split('\n').where((l) => !drawing.any(l.contains)).join('\n')}'
              '|${data.tooltip}',
            );
          }
          node.visitChildren((n) {
            visit(n);
            return true;
          });
        }

        var root = tester.getSemantics(find.byType(MaterialApp));
        while (root.parent != null) {
          root = root.parent!;
        }
        visit(root);
        can.removeWhere((c) => c.contains(RegExp(r'\d+:\d\d [AP]M')));
        taps[look]![name] = can..sort();
      });
      await stop(tester);
    }
    for (final name in [...pages.keys, ...within.keys]) {
      // Space has no theme to choose.
      if (name == 'Trends' || name == 'Appearance') continue;
      expect(
        said[AppLook.space]![name],
        said[AppLook.map]![name],
        reason: name,
      );
      expect(
        taps[AppLook.space]![name],
        taps[AppLook.map]![name],
        reason: name,
      );
    }
    // Trends has all of the map look's, and the chart.
    final trends = [...said[AppLook.space]!['Trends']!];
    for (final t in said[AppLook.map]!['Trends']!) {
      expect(trends.remove(t), isTrue, reason: t);
    }
    expect(trends, isNotEmpty);
    handle.dispose();
  }, timeout: const Timeout(Duration(minutes: 5)));

  testWidgets('a look change keeps what was typed and where a list is', (
    tester,
  ) async {
    await start(tester, look: AppLook.map, height: 640);
    BuildContext home() =>
        tester.element(find.byType(HomeScreen, skipOffstage: false));
    showAddTransactionSheet(
      home(),
      existing: finance.transactions.firstWhere((t) => t.categoryId == 'food'),
    );
    await settle(tester);
    final field = find.byType(TextField).first;
    await tester.enterText(field, '4321');
    await settle(tester, 4);
    final list = tester.state<ScrollableState>(
      find
          .byWidgetPredicate(
            (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
          )
          .hitTestable()
          .first,
    );
    list.position.jumpTo(120);
    await tester.pump();
    for (final look in [AppLook.space, AppLook.map]) {
      await tester.runAsync(() => settings.setLook(look));
      await settle(tester, 6);
      expect(find.text('4321', skipOffstage: false), findsOneWidget);
      expect(list.mounted, isTrue);
      expect(list.position.pixels, 120);
    }
    expect(tester.takeException(), isNull);
    await stop(tester);
  });

  testWidgets('a page at rest draws nothing', (tester) async {
    await start(tester);
    await onEveryPage(tester, (name) async {
      // A caret blinks in every look.
      FocusManager.instance.primaryFocus?.unfocus();
      await settle(tester, 25);
      expect(tester.binding.hasScheduledFrame, isFalse, reason: name);
      // One sky, however the page is put together.
      expect(
        tester
            .widgetList<CustomPaint>(find.byType(CustomPaint))
            .where((w) => w.painter is SkyPainter),
        hasLength(1),
        reason: name,
      );
    });
    await stop(tester);
  }, timeout: const Timeout(Duration(minutes: 5)));

  testWidgets('Remove animations: a picture and the comet stand at once', (
    tester,
  ) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    await start(tester);
    openLookCompare(
      tester.element(find.byType(HomeScreen, skipOffstage: false)),
      DateTime.now(),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();
    final chart = tester
        .widgetList<CustomPaint>(find.byType(CustomPaint))
        .where((w) => '${w.painter.runtimeType}' == 'DayByDayPainter');
    expect(chart, hasLength(1));
    expect((chart.single.painter! as dynamic).flown, 1.0);
    await stop(tester);
  });

  testWidgets('the sky, a day and a block stay dark enough under words', (
    tester,
  ) async {
    await tester.runAsync(() async {
      SpacePictures.instance['sky'];
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    await readPictures(tester);
    Future<double> lightest(
      CustomPainter painter,
      Size size,
      Rect where, [
      Color under = const Color(0xFF05060C),
    ]) async => (await tester.runAsync(() async {
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder)
        ..drawRect(Offset.zero & size, Paint()..color = under);
      painter.paint(canvas, size);
      final image = await recorder.endRecording().toImage(
        size.width.ceil(),
        size.height.ceil(),
      );
      final data = (await image.toByteData())!;
      var most = 0.0;
      for (var y = where.top.ceil(); y < where.bottom.floor(); y++) {
        for (var x = where.left.ceil(); x < where.right.floor(); x++) {
          final p = (y * image.width + x) * 4;
          final light = Color.fromARGB(
            255,
            data.getUint8(p),
            data.getUint8(p + 1),
            data.getUint8(p + 2),
          ).computeLuminance();
          if (light > most) most = light;
        }
      }
      return most;
    }))!;

    expect(LookColors.space.bg, const Color(0xFF05060C));
    for (final size in const [Size(320, 640), Size(390, 844), Size(412, 915)]) {
      expect(
        await lightest(
          SkyPainter(),
          size,
          Rect.fromLTRB(12, 0, size.width - 12, size.height),
        ),
        lessThan(kSkyLight + 0.003),
      );
    }
    for (final share in [0.0, 0.05, 0.3, 0.6, 1.0]) {
      expect(
        await lightest(
          DayStarPainter(share),
          const Size(48, 54),
          const Rect.fromLTRB(0, 12, 48, 42),
        ),
        lessThan(kDayLight + 0.003),
        reason: '$share',
      );
    }
    for (final c in kCategories) {
      const size = Size(180, 110);
      expect(
        contrastRatioOf(
          LookColors.space.ink,
          await lightest(
            SpaceBlockPainter(
              id: c.id,
              color: blockColor(c.color),
              words: [Offset.zero & size],
            ),
            size,
            // Words keep at least this far from the edge.
            (Offset.zero & size).deflate(6),
            LookColors.space.panel,
          ),
        ),
        greaterThan(4.5),
        reason: c.label,
      );
    }
  });

  test("a block's planet keeps clear of its words", () {
    const name = Rect.fromLTWH(12, 10, 70, 22);
    const sum = Rect.fromLTWH(12, 80, 90, 26);
    const size = Size(180, 116);
    final (spot, r) = SpaceBlockPainter.best(size, const [name, sum]);
    final at = SpaceBlockPainter.centre(spot, r, size);
    expect(r, greaterThan(30));
    for (final w in const [name, sum]) {
      final near = Offset(
        at.dx.clamp(w.left, w.right),
        at.dy.clamp(w.top, w.bottom),
      );
      expect((at - near).distance, greaterThanOrEqualTo(r));
    }
    final (_, none) = SpaceBlockPainter.best(const Size(76, 56), const [
      Rect.fromLTWH(8, 4, 60, 48),
    ]);
    expect(SpaceBlockPainter.shown(none), 0);
  });

  testWidgets('a picture beside a figure is there in space alone, and gives '
      'way to a long one', (tester) async {
    for (final (look, figure, shows) in [
      (LookColors.space, '₹5', true),
      (LookColors.space, '−₹1,23,45,678', false),
      (LookColors.dark, '₹5', false),
    ]) {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 640);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(extensions: [look]),
          home: Material(
            child: Align(
              alignment: Alignment.topLeft,
              child: LookFigure(
                figure: figure,
                sub: 'spent so far',
                art: LookArt.system,
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(seconds: 1));
      final art = tester
          .widgetList<CustomPaint>(find.byType(CustomPaint))
          .where((w) => w.painter is SpacePicturePainter);
      expect(art, hasLength(shows ? 1 : 0), reason: '$figure $look');
    }
  });
}

double contrastRatioOf(Color ink, double light) =>
    (ink.computeLuminance() + 0.05) / (light + 0.05);
