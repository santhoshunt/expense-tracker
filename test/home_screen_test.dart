import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:expense_tracker/models/account.dart';
import 'package:expense_tracker/models/spend_budget.dart';
import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/providers/settings_provider.dart';
import 'package:expense_tracker/screens/home_screen.dart';
import 'package:expense_tracker/screens/transactions_screen.dart';
import 'package:expense_tracker/services/drive_backup_service.dart';
import 'package:expense_tracker/utils/fiscal_year.dart';
import 'package:expense_tracker/utils/format.dart';
import 'package:expense_tracker/widgets/animated_fold.dart';
import 'package:expense_tracker/widgets/category_donut_chart.dart';
import 'package:expense_tracker/widgets/editor_sheet.dart';

import 'dashboard_test_utils.dart';

Widget app(FinanceProvider provider) => MultiProvider(
  providers: [
    ChangeNotifierProvider.value(value: provider),
    ChangeNotifierProvider(create: (_) => SettingsProvider()),
    // Never signs in under tests (platform channel absent → the scheduled
    // check's catch-all records the failure and moves on).
    Provider<DriveBackupService>(create: (_) => DriveBackupService()),
  ],
  child: const MaterialApp(home: HomeScreen()),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  /// Bounded pumps for flows that show the Settings screen: its Drive
  /// section keeps an INDETERMINATE progress bar up while the sign-in state
  /// loads (which never resolves under tests), so pumpAndSettle would time
  /// out. Two pumps advance past route/sheet/dialog transitions instead.
  Future<void> pumpThrough(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 700));
  }

  /// Settings is the app bar's own button, beside the ⋯ menu.
  Future<void> openSettings(WidgetTester tester) async {
    await tester.tap(find.byTooltip('Settings'));
    await pumpThrough(tester);
  }

  testWidgets('data actions moved to Settings; export sheet lists formats', (
    tester,
  ) async {
    final p = FinanceProvider();
    await p.load();
    await tester.pumpWidget(app(p));

    // The old data menu is gone; Settings is a bar button beside the ⋯.
    expect(find.byTooltip('More options'), findsNothing);
    expect(find.byTooltip('Settings'), findsOneWidget);
    expect(find.byTooltip('More'), findsOneWidget);

    await openSettings(tester);
    // Data sits on the Backup and data page, below Cloud backup: open the
    // page, then scroll the Data section into view.
    await tester.tap(find.text('Backup and data'));
    await pumpThrough(tester);
    await tester.scrollUntilVisible(
      find.text('Export…'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pump();
    expect(find.text('Export…'), findsOneWidget);
    expect(find.text('Import…'), findsOneWidget);
    expect(find.text('Delete all data'), findsOneWidget);

    await tester.tap(find.text('Export…'));
    await pumpThrough(tester);
    expect(find.text('Backup (JSON)'), findsOneWidget);
    expect(find.text('Transactions (CSV)'), findsOneWidget);
    expect(find.text('Report (PDF)'), findsOneWidget);
  });

  testWidgets('delete all asks for confirmation and clears data', (
    tester,
  ) async {
    final p = FinanceProvider();
    await p.load();
    await p.addTransaction(
      type: TxType.expense,
      categoryId: 'food',
      amount: 500,
      note: 'lunch',
      date: DateTime(2026, 7, 1),
    );
    await tester.pumpWidget(app(p));

    await openSettings(tester);
    await tester.tap(find.text('Backup and data'));
    await pumpThrough(tester);
    await tester.scrollUntilVisible(
      find.text('Delete all data'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pump();
    await tester.tap(find.text('Delete all data'));
    await pumpThrough(tester);

    expect(find.text('Delete all data?'), findsOneWidget);
    // Unticked, the button names what goes; ticked, everything.
    expect(find.text('Delete transactions and accounts'), findsOneWidget);
    // The box names everything the factory reset removes.
    expect(
      find.text(
        'Also delete rules, categories, groups, budgets, reminders, tags, '
        'tag colours, subscription marks, bills marked paid and merchant '
        'names',
      ),
      findsOneWidget,
    );
    // Only rules, categories and groups come back as built in.
    expect(
      find.text(
        'Built-in rules, categories and groups come back. Everything else '
        'listed is deleted.',
      ),
      findsOneWidget,
    );
    await tester.tap(find.byType(CheckboxListTile));
    await tester.pump();
    await tester.tap(find.text('Delete everything'));
    // Dialog closes, the busy barrier shows while the wipe persists, then
    // pops — three bounded pumps carry it through.
    await pumpThrough(tester);
    await pumpThrough(tester);

    expect(p.transactions, isEmpty);
  });

  testWidgets('editing an entry offers a delete button', (tester) async {
    final p = FinanceProvider();
    await p.load();
    await p.addTransaction(
      type: TxType.expense,
      categoryId: 'food',
      amount: 250,
      note: 'Lunch',
      date: DateTime(2026, 7, 1),
    );
    await tester.pumpWidget(app(p));

    // Open the Transactions tab and tap the entry to edit it.
    await tester.tap(find.text('Transactions').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Lunch'));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Transaction actions'));
    await tester.pumpAndSettle();
    expect(find.text('Delete transaction'), findsOneWidget);
    await tester.tap(find.text('Delete transaction'));
    await tester.pumpAndSettle();

    // Deletes act immediately — no confirmation dialog — and offer Undo.
    expect(p.transactions, isEmpty);
    expect(find.text('Undo'), findsOneWidget);

    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    expect(p.transactions.single.note, 'Lunch');
  });

  testWidgets('import action asks for merge or replace', (tester) async {
    final p = FinanceProvider();
    await p.load();
    await tester.pumpWidget(app(p));

    await openSettings(tester);
    await tester.tap(find.text('Backup and data'));
    await pumpThrough(tester);
    await tester.scrollUntilVisible(
      find.text('Import…'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pump();
    await tester.tap(find.text('Import…'));
    await pumpThrough(tester);

    // One sheet: the format chips and Merge or Replace together.
    expect(find.text('Import backup'), findsOneWidget);
    expect(find.text('Merge'), findsOneWidget);
    expect(find.text('Replace'), findsOneWidget);
    expect(find.text('Cancel'), findsNothing);
    final footer = find.byKey(const ValueKey('editor-save'));
    expect(
      find.descendant(of: footer, matching: find.text('Import')),
      findsOneWidget,
    );

    // Replace names itself on the button, in the error style.
    await tester.tap(find.text('Replace'));
    await pumpThrough(tester);
    expect(
      find.descendant(of: footer, matching: find.text('Replace and import')),
      findsOneWidget,
    );
    final scheme = Theme.of(tester.element(footer)).colorScheme;
    final fill = tester
        .widget<Material>(
          find.descendant(of: footer, matching: find.byType(Material)).first,
        )
        .color;
    expect(fill, scheme.error);

    // Back closes it without touching the file picker.
    await tester.binding.handlePopRoute();
    await pumpThrough(tester);
    expect(find.text('Merge'), findsNothing);
  });

  testWidgets('dashboard budget row deep-links to budget-filtered list', (
    tester,
  ) async {
    // Tall enough to build the Budgets rows under the cards above them.
    tester.view.physicalSize = const Size(800, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final p = FinanceProvider();
    await p.load();
    final now = DateTime.now();
    final month = DateTime(now.year, now.month, 1);
    await p.addTransaction(
      type: TxType.expense,
      categoryId: 'food',
      amount: 500,
      note: 'lunch',
      date: month,
    );
    await p.addTransaction(
      type: TxType.expense,
      categoryId: 'transport',
      amount: 200,
      note: 'cab',
      date: month,
    );
    await p.addBudget(
      name: 'Eating out',
      limit: 2000,
      mode: BudgetMode.include,
      categoryIds: {'food'},
    );
    await tester.pumpWidget(app(p));
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.text('Eating out'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Eating out'));
    await tester.pumpAndSettle();

    // The row now opens the detail sheet; the deep-link moved onto its
    // "View transactions" button.
    expect(find.text('Where it went'), findsOneWidget);
    await tester.ensureVisible(find.text('View transactions'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('View transactions'));
    await tester.pumpAndSettle();

    // Landed on Transactions with only the budget's rows.
    expect(find.text('lunch'), findsOneWidget);
    expect(find.text('cab'), findsNothing);
  });

  testWidgets('deleting the deep-linked budget un-filters the list cleanly', (
    tester,
  ) async {
    // Tall enough to build the Budgets rows under the cards above them.
    tester.view.physicalSize = const Size(800, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final p = FinanceProvider();
    await p.load();
    final now = DateTime.now();
    final month = DateTime(now.year, now.month, 1);
    await p.addTransaction(
      type: TxType.expense,
      categoryId: 'food',
      amount: 500,
      note: 'lunch',
      date: month,
    );
    await p.addTransaction(
      type: TxType.expense,
      categoryId: 'transport',
      amount: 200,
      note: 'cab',
      date: month,
    );
    await p.addBudget(
      name: 'Eating out',
      limit: 2000,
      mode: BudgetMode.include,
      categoryIds: {'food'},
    );
    await tester.pumpWidget(app(p));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Eating out'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Eating out'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('View transactions'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('View transactions'));
    await tester.pumpAndSettle();
    expect(find.text('cab'), findsNothing);

    // Delete the budget out from under the active filter: the stale id must
    // be pruned (not silently no-op with the badge still lit) and its chip
    // must disappear.
    await p.deleteBudget(p.budgets.single.id);
    await tester.pumpAndSettle();

    expect(find.text('lunch'), findsOneWidget);
    expect(find.text('cab'), findsOneWidget);
    expect(find.textContaining('Budget ·'), findsNothing);
  });

  testWidgets('By tags sits under By category and deep-links to the tag', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1080, 4000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final p = FinanceProvider();
    await p.load();
    final now = DateTime.now();
    final month = DateTime(now.year, now.month, 1);
    await p.addTransaction(
      type: TxType.expense,
      categoryId: 'food',
      amount: 500,
      note: 'lunch',
      date: month,
      tags: ['Goa trip'],
    );
    await p.addTransaction(
      type: TxType.expense,
      categoryId: 'transport',
      amount: 200,
      note: 'cab',
      date: month,
    );
    await tester.pumpWidget(app(p));
    await tester.pumpAndSettle();
    await openDashboardView(tester, 'Breakdown');

    final byCategory = tester.getTopLeft(find.text('By category')).dy;
    final byTags = tester.getTopLeft(find.text('By tags')).dy;
    final merchants = tester.getTopLeft(find.text('Top merchants')).dy;
    expect(byCategory < byTags && byTags < merchants, isTrue);

    // By tags starts folded.
    await openDashboardSection(tester, 'byTags');
    final tagRow = find
        .ancestor(
          of: find.text('Goa trip'),
          matching: find.byWidgetPredicate(
            (w) => w is InkWell && w.onTap != null,
          ),
        )
        .first;
    await tester.tap(tagRow);
    await tester.pumpAndSettle();
    expect(find.text('lunch'), findsOneWidget);
    expect(find.text('cab'), findsNothing);
  });

  testWidgets('dashboard category spending row deep-links to that category', (
    tester,
  ) async {
    final p = FinanceProvider();
    await p.load();
    final now = DateTime.now();
    final month = DateTime(now.year, now.month, 1);
    await p.addTransaction(
      type: TxType.expense,
      categoryId: 'food',
      amount: 500,
      note: 'lunch',
      date: month,
    );
    await p.addTransaction(
      type: TxType.expense,
      categoryId: 'transport',
      amount: 200,
      note: 'cab',
      date: month,
    );
    await tester.pumpWidget(app(p));
    await tester.pumpAndSettle();
    await openDashboardView(tester, 'Breakdown');

    // The dashboard list inflates lazily — scroll until the donut chart
    // (which sits right above the spending card) is built, then a bit more.
    final scrollable = verticalScrollable();
    await tester.scrollUntilVisible(
      find.byType(CategoryDonutChart),
      200,
      scrollable: scrollable,
    );
    await tester.drag(scrollable, const Offset(0, -300));
    await tester.pumpAndSettle();

    // "Food & Dining" also appears in the donut legend and recent tiles;
    // the spending row is the first tappable InkWell holding that text.
    final foodRow = find
        .ancestor(
          of: find.text('Food & Dining'),
          matching: find.byWidgetPredicate(
            (w) => w is InkWell && w.onTap != null,
          ),
        )
        .first;
    await tester.ensureVisible(foodRow);
    await tester.pumpAndSettle();
    await tester.tap(foodRow);
    await tester.pumpAndSettle();

    // The tap opens the category's history; its button opens the rows. The
    // records start this month, so the window is this month alone.
    expect(
      find.descendant(
        of: find.byType(BottomSheet),
        matching: find.text(fmtMonth(month)),
      ),
      findsOneWidget,
    );
    await tester.tap(find.text('View transactions'));
    await tester.pumpAndSettle();

    expect(find.text('lunch'), findsOneWidget);
    expect(find.text('cab'), findsNothing);
  });

  testWidgets('top merchants row deep-links to a merchant search', (
    tester,
  ) async {
    final p = FinanceProvider();
    await p.load();
    final now = DateTime.now();
    final month = DateTime(now.year, now.month, 1);
    await p.addTransaction(
      type: TxType.expense,
      categoryId: 'food',
      amount: 500,
      note: 'Zomato order',
      date: month,
    );
    await p.addTransaction(
      type: TxType.expense,
      categoryId: 'transport',
      amount: 200,
      note: 'cab',
      date: month,
    );
    await tester.pumpWidget(app(p));
    await tester.pumpAndSettle();
    await openDashboardView(tester, 'Breakdown');

    // Top merchants starts folded.
    await openDashboardSection(tester, 'merchants');

    // The merchants row shows the title-cased label, unique on screen.
    final row = find
        .ancestor(
          of: find.text('Zomato Order'),
          matching: find.byWidgetPredicate(
            (w) => w is InkWell && w.onTap != null,
          ),
        )
        .first;
    await tester.ensureVisible(row);
    await tester.pumpAndSettle();
    await tester.tap(row);
    await tester.pumpAndSettle();

    // The tap opens the merchant's history; its button opens the search.
    await tester.tap(find.text('View transactions'));
    await tester.pumpAndSettle();

    // Transactions tab: search pre-filled with the identity, list filtered.
    expect(find.text('Zomato order'), findsOneWidget);
    expect(find.text('cab'), findsNothing);
  });

  testWidgets('Next 7 days folds on Ahead with its count and opens to the '
      'due rows', (tester) async {
    final p = FinanceProvider();
    await p.load();
    final id = await p.addAccount(
      name: 'HDFC Card',
      type: AccountType.creditCard,
    );
    await p.setManualBalance(id, 5000); // outstanding → bill row appears
    await p.setCardCycle(id, dueDay: DateTime.now().day);
    tester.view.physicalSize = const Size(800, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(app(p));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Ahead'));
    await tester.pumpAndSettle();
    // Folded at first: the summary counts what is due.
    expect(find.text('1 due in the next 7 days'), findsOneWidget);

    await tester.tap(find.text('Next 7 days'));
    await tester.pumpAndSettle();
    expect(find.text('1 due'), findsOneWidget);
    expect(find.text('HDFC Card bill'), findsOneWidget);
  });

  testWidgets('the review sheet folds spam; Discard all discards with Undo', (
    tester,
  ) async {
    Tx pendingTx(String id, double amount, {bool spam = false}) => Tx(
      id: id,
      type: TxType.expense,
      categoryId: 'other_expense',
      amount: amount,
      note: 'row $id',
      date: DateTime(2026, 7, 1),
      pending: true,
      suspectedSpam: spam,
    );
    SharedPreferences.setMockInitialValues({
      'transactions_v1': jsonEncode([
        pendingTx('p1', 100).toJson(),
        pendingTx('p2', 200).toJson(),
        pendingTx('s1', 300, spam: true).toJson(),
      ]),
    });
    final p = FinanceProvider();
    await p.load();
    await tester.pumpWidget(app(p));
    await tester.tap(find.text('Transactions').last);
    await tester.pumpAndSettle();
    // No review card on the tab: the message button opens the sheet.
    expect(find.text('Imported from SMS'), findsNothing);
    await tester.tap(find.byTooltip('Review imports'));
    await tester.pumpAndSettle();

    expect(find.text('Imported from SMS'), findsOneWidget);
    expect(find.text('2 to review · 1 suspected spam'), findsOneWidget);
    expect(find.text('Suspected spam · 1'), findsOneWidget);

    // Spam waits folded while imports wait, and unfolds on a tap.
    AnimatedFold spamFold() => tester.widget<AnimatedFold>(
      find
          .descendant(
            of: find
                .ancestor(
                  of: find.text('Suspected spam · 1'),
                  matching: find.byType(Card),
                )
                .first,
            matching: find.byType(AnimatedFold),
          )
          .first,
    );
    expect(spamFold().collapsed, isTrue);
    await tester.tap(find.text('Suspected spam · 1'));
    await tester.pumpAndSettle();
    expect(spamFold().collapsed, isFalse);

    // Discard all: dialog → imports gone (spam untouched) → the sheet stays
    // on the spam, and its own toast offers Undo.
    await tester.tap(find.text('Discard all'));
    await tester.pumpAndSettle();
    expect(find.text('Discard all 2 imports?'), findsOneWidget);
    await tester.tap(find.text('Discard all').last);
    await tester.pumpAndSettle();

    expect(p.pendingTransactions.where((t) => !t.suspectedSpam), isEmpty);
    expect(p.pendingTransactions.where((t) => t.suspectedSpam), hasLength(1));
    expect(find.text('Imported from SMS'), findsOneWidget);
    expect(find.text('Discard all'), findsNothing);

    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    expect(p.pendingTransactions.where((t) => !t.suspectedSpam), hasLength(2));
  });

  testWidgets('month select-all and bulk delete with Undo', (tester) async {
    final p = FinanceProvider();
    await p.load();
    await p.addTransaction(
      type: TxType.expense,
      categoryId: 'food',
      amount: 500,
      note: 'lunch',
      date: DateTime(2026, 7, 1),
    );
    await p.addTransaction(
      type: TxType.expense,
      categoryId: 'transport',
      amount: 200,
      note: 'cab',
      date: DateTime(2026, 7, 2),
    );
    await tester.pumpWidget(app(p));
    await tester.tap(find.text('Transactions').last);
    await tester.pumpAndSettle();

    // The month-header button toggles the whole month in and out.
    await tester.tap(find.byTooltip('Select month'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Delete'), findsOneWidget);
    await tester.tap(find.byTooltip('Select month'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Delete'), findsNothing);

    await tester.tap(find.byTooltip('Select month'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Delete'));
    await tester.pumpAndSettle();
    expect(find.text('Delete 2 transactions?'), findsOneWidget);
    // The bar's own Delete label is on screen too.
    await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
    await tester.pumpAndSettle();

    expect(p.transactions, isEmpty);
    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    expect(p.transactions, hasLength(2));
  });

  testWidgets('filter sheet search narrows chips; selections stay visible', (
    tester,
  ) async {
    final p = FinanceProvider();
    await p.load();
    await p.addTransaction(
      type: TxType.expense,
      categoryId: 'food',
      amount: 100,
      note: 'lunch',
      date: DateTime(2026, 7, 1),
    );
    await tester.pumpWidget(app(p));

    await tester.tap(find.text('Transactions').last);
    await tester.pumpAndSettle();
    // The Filters button in the search field opens the sheet.
    await tester.tap(find.byTooltip('Filters'));
    await tester.pumpAndSettle();

    // Select Transport, then search for something it doesn't match.
    await tester.tap(find.byKey(const ValueKey('filters-section-categories')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.widgetWithText(FilterChip, 'Transport'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilterChip, 'Transport'));
    await tester.pump();

    final sheetSearch = find
        .descendant(
          of: find.byType(BottomSheet),
          matching: find.byType(TextField),
        )
        .first;
    await tester.enterText(sheetSearch, 'foo');
    await tester.pumpAndSettle();

    expect(find.widgetWithText(FilterChip, 'Food & Dining'), findsOneWidget);
    expect(find.widgetWithText(FilterChip, 'Health'), findsNothing);
    // The active selection can't disappear behind the query.
    expect(find.widgetWithText(FilterChip, 'Transport'), findsOneWidget);
  });

  testWidgets('SMS import button is absent on non-Android platforms', (
    tester,
  ) async {
    // Widget tests run with debugDefaultTargetPlatformOverride unset →
    // TargetPlatform.android by default; simulate iOS.
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;

    final p = FinanceProvider();
    await p.load();
    await tester.pumpWidget(app(p));

    expect(find.byIcon(Icons.sms_outlined), findsNothing);
    // Settings and the ⋯ menu are platform-independent and stay.
    expect(find.byTooltip('Settings'), findsOneWidget);
    expect(find.byTooltip('More'), findsOneWidget);

    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('the message button shows on the Transactions tab only', (
    tester,
  ) async {
    final p = FinanceProvider();
    await p.load();
    await tester.pumpWidget(app(p));
    await tester.pumpAndSettle();
    final sms = find.byTooltip('Review imports');

    expect(sms, findsNothing, reason: 'Dashboard');
    await tester.tap(find.text('Transactions').last);
    await tester.pumpAndSettle();
    expect(sms, findsOneWidget);
    await tester.tap(find.text('Accounts').last);
    await tester.pumpAndSettle();
    expect(sms, findsNothing);
  });

  testWidgets('the Transactions tab carries the pending-import count on '
      'every tab', (tester) async {
    Tx pendingTx(String id) => Tx(
      id: id,
      type: TxType.expense,
      categoryId: 'other_expense',
      amount: 100,
      note: 'row $id',
      date: DateTime(2026, 7, 1),
      pending: true,
    );
    SharedPreferences.setMockInitialValues({
      'transactions_v1': jsonEncode([
        pendingTx('p1').toJson(),
        pendingTx('p2').toJson(),
      ]),
    });
    final p = FinanceProvider();
    await p.load();
    await tester.pumpWidget(app(p));
    await tester.pumpAndSettle();

    final navCount = find.descendant(
      of: find.byType(NavigationBar),
      matching: find.text('2'),
    );
    // On the Dashboard, where the message button (and its badge) is gone.
    expect(find.byTooltip('Review imports'), findsNothing);
    expect(navCount, findsOneWidget);

    await tester.tap(find.text('Accounts').last);
    await tester.pumpAndSettle();
    expect(navCount, findsOneWidget);

    // Selected, the tab keeps it, and the message button shows its own.
    await tester.tap(find.text('Transactions').last);
    await tester.pumpAndSettle();
    expect(navCount, findsOneWidget);
    expect(
      find.descendant(
        of: find.byTooltip('Review imports'),
        matching: find.text('2'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('a By tags tap lists the tag rows of every type', (tester) async {
    tester.view.physicalSize = const Size(1080, 4000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final p = FinanceProvider();
    await p.load();
    final now = DateTime.now();
    final month = DateTime(now.year, now.month, 1);
    await p.addTransaction(
      type: TxType.expense,
      categoryId: 'food',
      amount: 500,
      note: 'lunch',
      date: month,
      tags: ['Goa trip'],
    );
    await p.addTransaction(
      type: TxType.expense,
      categoryId: kSavingsTransferCategoryId,
      amount: 2000,
      note: 'trip fund',
      date: month,
      tags: ['Goa trip'],
    );
    await tester.pumpWidget(app(p));
    await tester.pumpAndSettle();
    await openDashboardView(tester, 'Breakdown');
    await openDashboardSection(tester, 'byTags');
    final tagRow = find
        .ancestor(
          of: find.text('Goa trip'),
          matching: find.byWidgetPredicate(
            (w) => w is InkWell && w.onTap != null,
          ),
        )
        .first;
    await tester.tap(tagRow);
    await tester.pumpAndSettle();
    // The All tab, so the money-out transfer the tag total counts is
    // listed beside the expense.
    expect(find.text('lunch'), findsOneWidget);
    expect(find.text('trip fund'), findsOneWidget);
  });

  testWidgets('search matches amount, category label and account name', (
    tester,
  ) async {
    Tx row(String id, String note, String cat, double amount, {String? acct}) =>
        Tx(
          id: id,
          type: TxType.expense,
          categoryId: cat,
          amount: amount,
          note: note,
          date: DateTime(2026, 7, 1),
          acctKey: acct,
        );
    SharedPreferences.setMockInitialValues({
      'transactions_v1': jsonEncode([
        row('c', 'coffee', 'food', 120, acct: 'HDFC:1234').toJson(),
        row('t', 'cab', 'transport', 340).toJson(),
      ]),
    });
    final p = FinanceProvider();
    await p.load();
    final owner = p.accountForKey('HDFC:1234');
    if (owner != null) {
      await p.renameAccount(owner.id, 'Salary Account');
    } else {
      final id = await p.addAccount(
        name: 'Salary Account',
        type: AccountType.bank,
      );
      expect(await p.addAccountKey(id, 'HDFC:1234'), isTrue);
    }
    await tester.pumpWidget(app(p));
    await tester.tap(find.text('Transactions').last);
    await tester.pumpAndSettle();
    expect(find.text('coffee'), findsOneWidget);
    expect(find.text('cab'), findsOneWidget);

    Future<void> search(String q) async {
      await tester.enterText(find.byType(TextField).first, q);
      await tester.pump(const Duration(milliseconds: 300)); // debounce
      await tester.pumpAndSettle();
    }

    await search('340');
    expect(find.text('cab'), findsOneWidget);
    expect(find.text('coffee'), findsNothing);

    await search('transport');
    expect(find.text('cab'), findsOneWidget);
    expect(find.text('coffee'), findsNothing);

    await search('salary');
    expect(find.text('coffee'), findsOneWidget);
    expect(find.text('cab'), findsNothing);
  });

  testWidgets('date range filter keeps whole days and shows a chip', (
    tester,
  ) async {
    final p = FinanceProvider();
    await p.load();
    Future<void> add(String note, DateTime date) => p.addTransaction(
      type: TxType.expense,
      categoryId: 'food',
      amount: 10,
      note: note,
      date: date,
    );
    await add('early', DateTime(2026, 7, 1, 12));
    await add('mid', DateTime(2026, 7, 7, 9));
    await add('edge', DateTime(2026, 7, 10, 23, 30));
    await add('late', DateTime(2026, 7, 11, 0, 10));

    Widget screen(TxFilterRequest? req, int token) => MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: p),
        ChangeNotifierProvider(create: (_) => SettingsProvider()),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: TransactionsScreen(request: req, filterToken: token),
        ),
      ),
    );
    await tester.pumpWidget(screen(null, 0));
    await tester.pumpAndSettle();
    expect(find.text('early'), findsOneWidget);
    expect(find.text('late'), findsOneWidget);

    final range = DateTimeRange(
      start: DateTime(2026, 7, 5),
      end: DateTime(2026, 7, 10),
    );
    await tester.pumpWidget(screen(TxFilterRequest(range: range), 1));
    await tester.pumpAndSettle();

    expect(find.text('mid'), findsOneWidget);
    expect(find.text('edge'), findsOneWidget, reason: 'end day inclusive');
    expect(find.text('early'), findsNothing);
    expect(find.text('late'), findsNothing);
    expect(find.text('5 till 10 Jul 2026'), findsOneWidget);

    // Dismissing the chip clears the range.
    await tester.tap(find.byTooltip('Remove 5 till 10 Jul 2026'));
    await tester.pumpAndSettle();
    expect(find.text('early'), findsOneWidget);
    expect(find.text('late'), findsOneWidget);
  });

  testWidgets('Set budget in a category row\'s ⋮ opens a prefilled budget', (
    tester,
  ) async {
    final p = FinanceProvider();
    await p.load();
    await p.addTransaction(
      type: TxType.expense,
      categoryId: 'food',
      amount: 800,
      note: 'groceries',
      date: DateTime.now(),
    );
    await tester.pumpWidget(app(p));
    await tester.pumpAndSettle();
    await openDashboardView(tester, 'Breakdown');

    // Only the category rows carry a ⋮ (the donut above them has no
    // legend). The list is lazy, so scroll until the row itself is built.
    final menu = find.descendant(
      of: find
          .ancestor(
            of: find.text('Food & Dining'),
            matching: find.byWidgetPredicate(
              (w) => w is InkWell && w.onTap != null,
            ),
          )
          .first,
      matching: find.byTooltip('More'),
    );
    // Scroll until the row itself is built. By hand, not
    // scrollUntilVisible: the By group row below can mount in the same
    // scroll step, and that helper needs exactly one match.
    for (var i = 0; i < 20 && menu.evaluate().isEmpty; i++) {
      await tester.drag(verticalScrollable(), const Offset(0, -300));
      await tester.pumpAndSettle();
    }
    await tester.ensureVisible(menu);
    await tester.pumpAndSettle();
    await tester.tap(menu);
    await tester.pumpAndSettle();
    expect(find.text('See history'), findsOneWidget);
    await tester.tap(find.text('Set budget'));
    await tester.pumpAndSettle();

    expect(find.text('New monthly budget'), findsOneWidget);
    expect(find.widgetWithText(TextField, 'Food & Dining'), findsOneWidget);
    final fields = find.descendant(
      of: find.byType(EditorSheetBody),
      matching: find.byType(TextField),
    );
    await tester.enterText(fields.at(1), '5000');
    await tester.pump();
    await tester.tap(find.text('Create budget'));
    await tester.pumpAndSettle();

    final b = p.budgets.single;
    expect(b.name, 'Food & Dining');
    expect(b.mode, BudgetMode.include);
    expect(b.categoryIds, {'food'});
    expect(b.limit, 5000);
    // The row now shows the cap beside the spend.
    expect(find.textContaining(' / ₹'), findsOneWidget);

    // The menu now edits that budget instead of creating another.
    await tester.tap(menu);
    await tester.pumpAndSettle();
    expect(find.text('Set budget'), findsNothing);
    await tester.tap(find.text('Edit budget'));
    await tester.pumpAndSettle();
    expect(find.text('Edit budget'), findsOneWidget);
  });

  testWidgets('Year view swaps the month sections for the year', (
    tester,
  ) async {
    final p = FinanceProvider();
    await p.load();
    await p.addTransaction(
      type: TxType.expense,
      categoryId: 'food',
      amount: 800,
      note: 'groceries',
      date: DateTime.now(),
    );
    await tester.pumpWidget(app(p));
    await tester.pumpAndSettle();
    final year = DateTime.now().year;
    final list = verticalScrollable();
    final monthLabel = find.text(
      fmtMonth(DateTime(year, DateTime.now().month)),
    );
    expect(monthLabel, findsOneWidget);

    // The scope switch and the PDF export are in the app bar's ⋯ menu.
    await tester.tap(find.byTooltip('More'));
    await tester.pumpAndSettle();
    expect(find.text('Month report (PDF)'), findsOneWidget);
    expect(find.text('Year report (PDF)'), findsNothing);
    await tester.tap(find.text('Year view'));
    await tester.pumpAndSettle();
    expect(
      find.text('$year'),
      findsOneWidget,
      reason: 'selector shows the year',
    );
    expect(monthLabel, findsNothing);

    // The chart lives on Trends; the dashboard list is lazy, so scroll the
    // section into view.
    await openDashboardView(tester, 'Trends');
    await tester.scrollUntilVisible(
      find.text('Months of $year'),
      300,
      scrollable: list,
    );
    expect(find.text('Months of $year'), findsOneWidget);
    expect(find.text('Last 6 months'), findsNothing);
    expect(
      find.text('This month so far'),
      findsNothing,
      reason: 'a month comparison has no meaning over a year',
    );

    // The heatmap is a month-only Breakdown section, so the year view drops
    // it there too.
    await openDashboardView(tester, 'Breakdown');
    expect(find.text('Spending heatmap'), findsNothing);

    // Back to Month: the menu now offers the year's PDF and Month view, and
    // the month-only sections return. The app bar's ⋮: Breakdown rows have
    // their own.
    await tester.tap(
      find.descendant(
        of: find.byType(AppBar),
        matching: find.byTooltip('More'),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Year report (PDF)'), findsOneWidget);
    await tester.tap(find.text('Month view'));
    await tester.pumpAndSettle();
    // The selector is the app bar title, never scrolled away.
    expect(monthLabel, findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('Spending heatmap'),
      300,
      scrollable: list,
    );
    expect(find.text('Spending heatmap'), findsOneWidget);

    await openDashboardView(tester, 'Trends');
    await tester.scrollUntilVisible(
      find.text('Last 6 months'),
      300,
      scrollable: list,
    );
    expect(find.text('Last 6 months'), findsOneWidget);
  });

  testWidgets('an April start makes the Year view the financial year', (
    tester,
  ) async {
    final p = FinanceProvider();
    await p.load();
    final now = DateTime.now();
    final fy = yearStartOf(now, 4);
    Future<void> spend(double amount, DateTime date) => p.addTransaction(
      type: TxType.expense,
      categoryId: 'food',
      amount: amount,
      note: 'groceries',
      date: date,
    );
    // Records reach back to the start of last year, so the comparison has
    // a fair baseline.
    await spend(100, DateTime(fy - 1, 4, 1));
    await spend(300, DateTime(now.year - 1, now.month, 1));
    // Midnight today: inside this year so far, never in the future.
    final today = DateTime(now.year, now.month, now.day);
    await spend(800, today);
    await p.addTransaction(
      type: TxType.expense,
      categoryId: kSavingsTransferCategoryId,
      amount: 2500,
      note: 'Recurring deposit',
      date: today,
    );
    final s = SettingsProvider();
    await s.load();
    await s.setYearStart(YearStart.april);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: p),
          ChangeNotifierProvider.value(value: s),
          Provider<DriveBackupService>(create: (_) => DriveBackupService()),
        ],
        child: const MaterialApp(home: HomeScreen()),
      ),
    );
    await tester.pumpAndSettle();
    await toggleYearView(tester);
    final label = yearLabel(fy, 4);
    expect(find.text(label), findsOneWidget, reason: 'selector names the FY');

    await openDashboardView(tester, 'Trends');
    final list = verticalScrollable();
    await tester.scrollUntilVisible(
      find.text('This year vs last year'),
      300,
      scrollable: list,
    );
    expect(find.text('This year vs last year'), findsWidgets);
    await tester.scrollUntilVisible(
      find.text('Months of $label'),
      300,
      scrollable: list,
    );
    expect(find.text('Months of $label'), findsOneWidget);

    // Saved opens the year's savings rows under the year's chip. "To
    // savings" is a transfer, so they list on All, not Expense.
    await openDashboardView(tester, 'Overview');
    final saved = find.text('Saved');
    await tester.scrollUntilVisible(saved, -300, scrollable: list);
    // The label is the tip; the figure under it opens the rows.
    await tester.tap(statFigure('Saved'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Remove $label'), findsOneWidget);
    expect(find.text('Recurring deposit'), findsOneWidget);
  });

  /// Breakdown's Top merchants with one FD row, its ⋮ Rename open.
  Future<FinanceProvider> openRenameMerchant(WidgetTester tester) async {
    final now = DateTime.now();
    SharedPreferences.setMockInitialValues({
      'transactions_v1': jsonEncode([
        Tx(
          id: 'fd1',
          type: TxType.expense,
          categoryId: 'other_expense',
          amount: 5000,
          note: '',
          smsBody:
              'Rs.5000.00 debited from a/c XX1234 to FD NO 12345 on 01-07-26.',
          date: DateTime(now.year, now.month, 1, 10),
          source: TxSource.sms,
          sender: 'VM-HDFCBK',
        ).toJson(),
      ]),
    });
    final p = FinanceProvider();
    await p.load();
    await tester.pumpWidget(app(p));
    await tester.pumpAndSettle();
    await openDashboardView(tester, 'Breakdown');
    await openDashboardSection(tester, 'merchants');

    final row = find
        .ancestor(
          of: find.text('Fd No 12345'),
          matching: find.byWidgetPredicate(
            (w) => w is InkWell && w.onTap != null,
          ),
        )
        .first;
    await tester.scrollUntilVisible(
      find.text('Fd No 12345'),
      300,
      scrollable: verticalScrollable(),
    );
    await tester.pumpAndSettle();
    // No long-press any more: the row's ⋮ holds Rename.
    expect(tester.widget<InkWell>(row).onLongPress, isNull);
    await tester.tap(
      find.descendant(of: row, matching: find.byTooltip('More')),
    );
    await tester.pumpAndSettle();
    expect(find.text('See history'), findsOneWidget);
    await tester.tap(find.text('Rename'));
    await tester.pumpAndSettle();
    return p;
  }

  testWidgets('Rename in a Top merchant\'s ⋮ renames it everywhere', (
    tester,
  ) async {
    final p = await openRenameMerchant(tester);
    expect(find.text('Rename merchant'), findsOneWidget);
    await tester.enterText(
      find.widgetWithText(TextField, 'Fd No 12345'),
      'HDFC FD',
    );
    // Save enables on the rebuild that follows the typed name.
    await tester.pump();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    expect(p.merchantAlias('fd no 12345'), 'HDFC FD');
    expect(find.text('HDFC FD'), findsOneWidget);
    expect(find.text('Fd No 12345'), findsNothing);
  });

  testWidgets('an empty merchant name cannot be saved, and a rename offers '
      'Undo', (tester) async {
    final p = await openRenameMerchant(tester);
    final field = find.descendant(
      of: find.byType(AlertDialog),
      matching: find.byType(TextField),
    );
    await tester.enterText(field, '');
    await tester.pump();
    final save = find.widgetWithText(FilledButton, 'Save');
    expect(tester.widget<FilledButton>(save).onPressed, isNull);

    await tester.enterText(field, 'HDFC FD');
    await tester.pump();
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(p.merchantAlias('fd no 12345'), 'HDFC FD');

    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    expect(p.merchantAlias('fd no 12345'), isNull);
  });

  testWidgets('Top merchants explains itself when nothing is identifiable', (
    tester,
  ) async {
    final p = FinanceProvider();
    await p.load();
    // Spending this month, but only to a phone number: no merchant identity.
    await p.addTransaction(
      type: TxType.expense,
      categoryId: 'other_expense',
      amount: 300,
      note: '9215676766',
      date: DateTime.now(),
    );
    await tester.pumpWidget(app(p));
    await tester.pumpAndSettle();
    await openDashboardView(tester, 'Breakdown');

    // Scroll until the hint itself is on screen (the header alone can be
    // visible while the card below it is still off-stage).
    await openDashboardSection(tester, 'merchants');
    final list = verticalScrollable();
    final hint = find.textContaining('No identifiable merchants in');
    await tester.scrollUntilVisible(hint, 300, scrollable: list);
    expect(hint, findsOneWidget);
    expect(find.text('Top merchants'), findsOneWidget);
  });
}
