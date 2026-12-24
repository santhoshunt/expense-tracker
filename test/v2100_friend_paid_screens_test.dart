import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:expense_tracker/models/account.dart';
import 'package:expense_tracker/models/card_rewards.dart';
import 'package:expense_tracker/models/favourite.dart';
import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/screens/add_transaction_sheet.dart';
import 'package:expense_tracker/screens/classifiers_screen.dart';
import 'package:expense_tracker/screens/dashboard_screen.dart';
import 'package:expense_tracker/screens/people_screen.dart';
import 'package:expense_tracker/screens/transactions_screen.dart';
import 'package:expense_tracker/widgets/transaction_tile.dart';

import 'v270_test_utils.dart';

/// Someone else paid, on screen: the add and edit sheet's Split group, the
/// selection bar's refusals, the row line and a person's sheet. Names and
/// amounts are made up.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(resetStore);

  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  final split = find.byKey(const ValueKey('fold-split'));

  Future<String> meal(
    FinanceProvider p, {
    double amount = 400,
    String? paidBy = 'Ravi',
    String category = 'food',
    String note = 'Dinner',
  }) => p.addTransaction(
    type: TxType.expense,
    categoryId: category,
    amount: amount,
    note: note,
    date: today,
    owedTo: paidBy == null ? null : SplitShare(name: paidBy, amount: amount),
  );

  double youOwe(FinanceProvider p, String name) =>
      p.peopleBalances
          .where((b) => b.key == personKey(name))
          .firstOrNull
          ?.credit ??
      0;

  /// Opens Split, turns the group split on and picks who paid.
  Future<void> someonePaid(WidgetTester tester) async {
    await tapShown(tester, split);
    await tapShown(tester, find.text('Group split payment'));
    await tapShown(tester, find.text('Someone else paid'));
  }

  Future<void> pickAccount(WidgetTester tester, String name) async {
    await tapShown(tester, find.text('Account (optional)'));
    await tester.tap(find.text(name).last);
    await tester.pumpAndSettle();
  }

  group('a new entry', () {
    testWidgets('is made in one go: my share counts today and is owed', (
      tester,
    ) async {
      final p = await loaded();
      await meal(p, amount: 90, paidBy: 'Meena');
      await openSheet(tester, p);
      await tester.enterText(field('Amount'), '400');
      await someonePaid(tester);
      expect(field('Amount'), findsNothing);
      await tapShown(tester, find.widgetWithText(ActionChip, 'Meena'));
      expect(textOf(tester, 'Who paid'), 'Meena');
      await tester.enterText(field('Who paid'), 'Ravi');
      await tester.pumpAndSettle();
      expect(
        find.text(
          'You owe Ravi ₹400 for this. Enter only your part, not the whole '
          'bill.',
        ),
        findsOneWidget,
      );
      await save(tester);
      final t = p.transactions.firstWhere((t) => t.person == 'Ravi');
      expect((t.isFriendPaid, t.amount), (true, 400));
      expect((t.myShare, t.acctKey), (null, null));
      expect(p.expenseInMonth(now), 490);
      expect(p.spendOnDay(now).spent, 490);
      expect(youOwe(p, 'Ravi'), 400);
      expect(
        find.text('Added ${t.category.label} · ₹400, paid by Ravi'),
        findsOneWidget,
      );
      await tester.tap(find.text('Undo'));
      await tester.pumpAndSettle();
      expect(youOwe(p, 'Ravi'), 0);
    });

    testWidgets('with the whole bill typed first, takes the share worked out '
        'and gives the bill back', (tester) async {
      final p = await loaded();
      await openSheet(tester, p);
      await tester.enterText(field('Amount'), '1200');
      await tapShown(tester, split);
      await tapShown(tester, find.text('Group split payment'));
      await tester.enterText(field('Split evenly between'), '3');
      await tester.pumpAndSettle();
      await tapShown(tester, find.text('Someone else paid'));
      // At the top and in the group: one amount.
      expect(field('Your share'), findsNWidgets(2));
      expect(textOf(tester, 'Who paid'), '');
      for (final f in tester.widgetList<TextFormField>(field('Your share'))) {
        expect(f.controller!.text, '400.00');
      }
      await tapShown(tester, find.text('I paid'));
      expect(textOf(tester, 'Amount'), '1200');
      expect(textOf(tester, 'Your share'), '400.00');

      await tapShown(tester, find.text('Someone else paid'));
      await tester.enterText(field('Your share').last, '300+50');
      await tester.enterText(field('Who paid'), 'Ravi');
      await save(tester);
      expect(p.transactions.single.amount, 350);
      expect(youOwe(p, 'Ravi'), 350);
      expect(p.expenseInMonth(now), 350);
    });

    testWidgets('turning the split off gives the bill back too', (
      tester,
    ) async {
      final p = await loaded();
      await openSheet(tester, p);
      await tester.enterText(field('Amount'), '1200');
      await tapShown(tester, split);
      await tapShown(tester, find.text('Group split payment'));
      await tester.enterText(field('Your share'), '400');
      await tapShown(tester, find.text('Someone else paid'));
      expect(textOf(tester, 'Who paid'), '');
      await tapShown(tester, find.text('Group split payment'));
      expect(textOf(tester, 'Amount'), '1200');
      await save(tester);
      expect(p.transactions.single.amount, 1200);
      expect(p.transactions.single.person, isNull);
    });

    testWidgets('a bill typed with no share comes back whole', (tester) async {
      final p = await loaded();
      await openSheet(tester, p);
      await tester.enterText(field('Amount'), '1200');
      await someonePaid(tester);
      expect(textOf(tester, 'Who paid'), '');
      await tester.enterText(field('Your share').last, '400');
      await tapShown(tester, find.text('Group split payment'));
      expect(textOf(tester, 'Amount'), '1200');
      await save(tester);
      expect(p.transactions.single.amount, 1200);
      expect(p.expenseInMonth(now), 1200);
    });

    testWidgets('a share corrected there stays corrected under I paid', (
      tester,
    ) async {
      final p = await loaded();
      await openSheet(tester, p);
      await tester.enterText(field('Amount'), '1200');
      await tapShown(tester, split);
      await tapShown(tester, find.text('Group split payment'));
      await tester.enterText(field('Your share'), '400');
      await tapShown(tester, find.text('Someone else paid'));
      await tester.enterText(field('Your share').last, '350');
      await tapShown(tester, find.text('I paid'));
      expect(textOf(tester, 'Amount'), '1200');
      expect(textOf(tester, 'Your share'), '350.00');
      await save(tester);
      expect(p.transactions.single.amount, 1200);
      expect(p.transactions.single.myShare, 350);
    });

    testWidgets('a favourite tapped there is the new bill', (tester) async {
      final p = await loaded();
      for (final (id, name, amount) in [
        ('a', 'Big lunch', 1200.0),
        ('b', 'Snacks', 600.0),
      ]) {
        await p.saveFavourite(
          Favourite(
            id: id,
            name: name,
            categoryId: 'food',
            type: TxType.expense,
            amount: amount,
          ),
        );
      }
      await openSheet(tester, p);
      await tapShown(tester, find.text('Big lunch'));
      await tapShown(tester, split);
      await tapShown(tester, find.text('Group split payment'));
      await tester.enterText(field('Split evenly between'), '3');
      await tapShown(tester, find.text('Someone else paid'));
      await tapShown(tester, find.text('Snacks'));
      final share = tester.widget<TextFormField>(field('Your share').last);
      expect(share.controller!.text, '200.00');
      await tapShown(tester, find.text('I paid'));
      expect(textOf(tester, 'Amount'), '600.00');
      expect(textOf(tester, 'Your share'), '200.00');
      await tapShown(tester, find.text('Someone else paid'));
      await tapShown(tester, find.text('Group split payment'));
      expect(textOf(tester, 'Amount'), '600.00');
    });

    testWidgets('is spending also where Paid for Others is', (tester) async {
      setBuiltinOverrides({
        kPaidForOthersCategoryId: const TxCategory(
          id: kPaidForOthersCategoryId,
          label: 'Treats',
          icon: Icons.group,
          color: kNoCategoryColor,
          type: TxType.expense,
        ),
      });
      final p = await loaded();
      final id = await meal(p);
      await openSheet(tester, p, existing: rowOf(p, id));
      await tapShown(tester, find.byIcon(Icons.arrow_drop_down).first);
      await tester.enterText(find.byType(TextField).last, 'Treats');
      await tester.pumpAndSettle();
      await tester.tap(find.textContaining('Treats').last);
      await tester.pumpAndSettle();
      await save(tester);
      expect(rowOf(p, id).categoryId, kPaidForOthersCategoryId);
      expect(rowOf(p, id).isFriendPaid, isTrue);
      expect(youOwe(p, 'Ravi'), 400);
      expect(p.expenseInMonth(now), 400);
    });

    testWidgets('asks who paid, even from a closed group', (tester) async {
      final p = await loaded();
      await openSheet(tester, p);
      await tester.enterText(field('Amount'), '400');
      await someonePaid(tester);
      await tapShown(tester, find.text('Split'));
      expect(field('Who paid'), findsNothing);
      expect(find.text('Someone else paid'), findsOneWidget);
      await save(tester);
      expect(find.text('Enter who paid'), findsOneWidget);
      expect(p.transactions, isEmpty);
    });

    testWidgets('is on no account, whatever was picked before', (tester) async {
      final p = await loaded();
      final card = await p.addAccount(
        name: 'Quill Card',
        type: AccountType.creditCard,
      );
      await p.setCardRewards(
        card,
        const CardRewards(
          groups: [
            RewardGroup(id: 'g', categoryIds: {'food'}, rate: 5),
          ],
        ),
      );
      await openSheet(tester, p);
      await tester.enterText(field('Amount'), '400');
      await tester.enterText(field('Paid to'), 'Quince Cafe');
      await pickAccount(tester, 'Quill Card');
      expect(find.text('Rewards'), findsOneWidget);
      await someonePaid(tester);
      await tester.enterText(field('Who paid'), 'Ravi');
      await tester.pumpAndSettle();
      expect(find.text('Account (optional)'), findsNothing);
      expect(find.text('Rewards'), findsNothing);
      await tapShown(tester, find.text('Tags, subscription, count in'));
      expect(find.text('Subscription'), findsNothing);
      expect(find.textContaining('to mark a subscription'), findsNothing);
      await save(tester);
      final t = p.transactions.single;
      expect((t.acctKey, t.person), (null, 'Ravi'));
      expect(p.accountOutstanding(p.accountById(card)!) ?? 0, 0);
    });

    testWidgets('fits a small phone at the largest text', (tester) async {
      final p = await loaded();
      await openSheet(tester, p, size: const Size(320, 568), scale: 2);
      await tester.enterText(field('Amount'), '400');
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pumpAndSettle();
      for (final f in [
        find.text('Split'),
        find.text('Group split payment'),
        find.text('Someone else paid'),
      ]) {
        await Scrollable.ensureVisible(tester.element(f), alignment: 0.2);
        await tester.pumpAndSettle();
        await tester.tap(f);
        await tester.pumpAndSettle();
      }
      expect(field('Who paid'), findsOneWidget);
      // The whole label shows, inside its chip.
      final chip = tester.getRect(
        find.ancestor(
          of: find.text('Someone else paid').last,
          matching: find.byType(ChoiceChip),
        ),
      );
      final label = tester.getRect(find.text('Someone else paid').last);
      expect(chip.contains(label.topLeft), isTrue);
      expect(chip.contains(label.bottomRight), isTrue);
      final other = tester.getRect(find.widgetWithText(ChoiceChip, 'I paid'));
      expect(chip.top - other.bottom, 4);
    });

    testWidgets('people named under I paid stay behind', (tester) async {
      final p = await loaded();
      await openSheet(tester, p);
      await tester.enterText(field('Amount'), '1200');
      await tapShown(tester, split);
      await tapShown(tester, find.text('Group split payment'));
      await tapShown(tester, find.text('Add who owes what'));
      await tester.enterText(field('Name'), 'Arun');
      await tester.enterText(field('Owes'), '800');
      await tapShown(tester, find.text('Someone else paid'));
      expect(field('Name'), findsNothing);
      await tester.enterText(field('Who paid'), 'Ravi');
      await save(tester);
      final t = p.transactions.single;
      expect((t.amount, t.people.length, t.person), (400, 0, 'Ravi'));
      expect([for (final b in p.peopleBalances) b.name], ['Ravi']);
    });

    testWidgets('leaving it asks before the name is lost', (tester) async {
      final p = await loaded();
      await openSheet(tester, p);
      await someonePaid(tester);
      await tester.enterText(field('Who paid'), 'Ravi');
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('Discard changes?'), findsOneWidget);
    });
  });

  group('the edit sheet', () {
    testWidgets('shows who paid and keeps a settled debt settled', (
      tester,
    ) async {
      final p = await loaded();
      final id = await meal(p);
      await p.addTransaction(
        type: TxType.expense,
        categoryId: kPaidBackCategoryId,
        amount: 150,
        note: '',
        date: today,
        repaidBy: 'Ravi',
      );
      await p.settleShares('Ravi', billId: id);
      final owed = rowOf(p, id).owedTo;
      await openSheet(tester, p, existing: rowOf(p, id));
      expect(field('Your share'), findsOneWidget);
      expect(find.text('Ravi paid'), findsOneWidget);
      await tester.enterText(field('Note (optional)'), 'Late dinner');
      await save(tester);
      expect(rowOf(p, id).note, 'Late dinner');
      expect(rowOf(p, id).owedTo, owed);

      // Another spending category is the same debt.
      await openSheet(tester, p, existing: rowOf(p, id));
      await tapShown(tester, find.byIcon(Icons.arrow_drop_down).first);
      await tester.enterText(find.byType(TextField).last, 'Transport');
      await tester.pumpAndSettle();
      await tester.tap(find.textContaining('Transport').last);
      await tester.pumpAndSettle();
      await save(tester);
      expect(rowOf(p, id).categoryId, 'transport');
      expect(rowOf(p, id).owedTo, owed);
    });

    testWidgets('I paid clears the debt and takes an account; Undo puts '
        'both back', (tester) async {
      final p = await loaded();
      final bank = await p.addAccount(name: 'Quill', type: AccountType.bank);
      final id = await meal(p);
      await openSheet(tester, p, existing: rowOf(p, id));
      expect(find.text('Account (optional)'), findsNothing);
      await tapShown(tester, split);
      await tapShown(tester, find.text('I paid'));
      await tapShown(tester, find.text('Group split payment'));
      await pickAccount(tester, 'Quill');
      await save(tester);
      expect(rowOf(p, id).person, isNull);
      expect(rowOf(p, id).amount, 400);
      expect(p.accountBalance(p.accountById(bank)!), -400);
      expect(youOwe(p, 'Ravi'), 0);
      await tester.tap(find.text('Undo'));
      await tester.pumpAndSettle();
      expect(youOwe(p, 'Ravi'), 400);
      expect(rowOf(p, id).acctKey, isNull);
      expect(p.accountBalance(p.accountById(bank)!), 0);
    });

    testWidgets('money in or a transfer drops the choice, and the name with '
        'it', (tester) async {
      final p = await loaded();
      final id = await meal(p);
      await openSheet(tester, p, existing: rowOf(p, id));
      await tester.tap(find.text('Transfer'));
      await tester.pumpAndSettle();
      expect(split, findsNothing);
      await tapShown(tester, find.byIcon(Icons.arrow_drop_down).first);
      await tester.enterText(find.byType(TextField).last, 'Paid back');
      await tester.pumpAndSettle();
      await tester.tap(find.textContaining('Paid back').last);
      await tester.pumpAndSettle();
      expect(textOf(tester, 'To'), '', reason: 'a debt is not a payment');
      await tester.tap(find.text('Income'));
      await tester.pumpAndSettle();
      await save(tester);
      expect(rowOf(p, id).type, TxType.income);
      expect(rowOf(p, id).owedTo, isNull);
      expect(youOwe(p, 'Ravi'), 0);
    });

    testWidgets('offers the choice only on a hand-typed row with no '
        'account', (tester) async {
      final p = await loaded();
      final bank = await p.addAccount(name: 'Quill', type: AccountType.bank);
      final loose = await meal(p, paidBy: null);
      final placed = await meal(p, paidBy: null);
      await p.assignAccount(placed, bank);
      await p.importTransactions([
        Tx(
          id: 'sms',
          type: TxType.expense,
          categoryId: 'food',
          amount: 60,
          note: '',
          date: today,
          source: TxSource.sms,
        ),
      ], replace: false);
      for (final (id, offered) in [
        (loose, true),
        (placed, false),
        ('sms', false),
      ]) {
        await openSheet(tester, p, existing: rowOf(p, id));
        await tapShown(tester, split);
        await tapShown(tester, find.text('Group split payment'));
        expect(
          find.text('Someone else paid'),
          offered ? findsOneWidget : findsNothing,
          reason: id,
        );
        expect(field('Split evenly between'), findsOneWidget);
        await tester.pumpWidget(const SizedBox());
      }
      // And turns one into the other.
      await openSheet(tester, p, existing: rowOf(p, loose));
      await someonePaid(tester);
      await tester.enterText(field('Who paid'), 'Ravi');
      await save(tester);
      expect(rowOf(p, loose).isFriendPaid, isTrue);
      expect(youOwe(p, 'Ravi'), 400);
    });

    testWidgets('a purchase with a refund linked can\'t be someone '
        'else\'s', (tester) async {
      final p = await loaded();
      final id = await meal(p, paidBy: null);
      final back = await p.addTransaction(
        type: TxType.income,
        categoryId: 'other_income',
        amount: 100,
        note: '',
        date: today,
      );
      expect(await p.linkRefund(back, id), isTrue);
      await openSheet(tester, p, existing: rowOf(p, id));
      await someonePaid(tester);
      await tester.enterText(field('Who paid'), 'Ravi');
      await save(tester);
      expect(find.text(kRefundStopsPaidBack), findsOneWidget);
      expect(p.isLinkedRefund(rowOf(p, back)), isTrue);
      expect(p.expenseInMonth(now), 300);
    });

    testWidgets('has no Add again and no favourite', (tester) async {
      final p = await loaded();
      final id = await meal(p);
      await openSheet(tester, p, existing: rowOf(p, id));
      await tester.tap(find.byTooltip('Transaction actions'));
      await tester.pumpAndSettle();
      expect(find.text('Add again'), findsNothing);
      expect(find.text('Save as favourite'), findsNothing);
      expect(find.text('Delete transaction'), findsOneWidget);
    });
  });

  group('the selection bar', () {
    Future<void> more(WidgetTester tester, String key) async {
      await tester.tap(find.byTooltip('More actions'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(ValueKey('bulk-more-$key')));
      await tester.pumpAndSettle();
    }

    testWidgets('refuses an account and says why', (tester) async {
      final p = await loaded();
      await p.addAccount(name: 'Quill', type: AccountType.bank);
      final id = await meal(p);
      await meal(p, paidBy: null, note: 'Bus');
      await pumpApp(tester, p, const TransactionsScreen());
      await tester.longPress(find.text('Dinner'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Assign account'));
      await tester.pumpAndSettle();
      expect(
        find.text(
          'Someone else paid for this, not one of your accounts. If you paid, '
          'open it and pick I paid under Split.',
        ),
        findsOneWidget,
      );
      expect(find.text('Quill'), findsNothing);
      await tester.tap(find.text('Bus'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Assign account'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Someone else paid for one of these'),
        findsOneWidget,
      );
      expect(rowOf(p, id).acctKey, isNull);
    });

    testWidgets('refuses a pair and a refund', (tester) async {
      final p = await loaded();
      final id = await meal(p);
      await p.addTransaction(
        type: TxType.income,
        categoryId: 'other_income',
        amount: 400,
        note: 'Money in',
        date: today,
      );
      await pumpApp(tester, p, const TransactionsScreen());
      await tester.longPress(find.text('Dinner'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Money in'));
      await tester.pumpAndSettle();
      await more(tester, 'pair');
      expect(
        find.textContaining('it is not a move between your accounts'),
        findsOneWidget,
      );
      await more(tester, 'link-refund');
      expect(
        find.text("Someone else paid for this, so it can't take a refund."),
        findsOneWidget,
      );
      expect(rowOf(p, id).person, 'Ravi');
      expect(p.expenseInMonth(now), 400);
    });
  });

  testWidgets('Cockpit\'s Results moves it as the sheet does', (tester) async {
    final p = await loaded();
    final id = await meal(p);
    await pumpApp(
      tester,
      p,
      const ClassifiersScreen(initialTab: kCockpitTabTransactions),
    );
    Future<void> move(String category) async {
      await tester.tap(find.text('Dinner'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).last, category);
      await tester.pumpAndSettle();
      await tester.tap(find.text(category).last);
      await tester.pumpAndSettle();
    }

    await move('Transport');
    expect(rowOf(p, id).categoryId, 'transport');
    expect(youOwe(p, 'Ravi'), 400);
    await move('Borrowed');
    expect(rowOf(p, id).categoryId, kBorrowedCategoryId);
    expect(rowOf(p, id).person, isNull);
    expect(p.expenseInMonth(now), 0);
    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    expect(youOwe(p, 'Ravi'), 400);
    expect(p.expenseInMonth(now), 400);
  });

  testWidgets('the row says who paid and what is left', (tester) async {
    final p = await loaded();
    final id = await meal(p);
    Future<void> shows(String line) async {
      await pumpApp(
        tester,
        p,
        Builder(builder: (_) => TransactionTile(tx: rowOf(p, id))),
      );
      expect(find.text(line), findsOneWidget);
    }

    await shows('You owe ₹400 · Ravi paid');
    final back = await p.addTransaction(
      type: TxType.expense,
      categoryId: kPaidBackCategoryId,
      amount: 150,
      note: '',
      date: today,
      repaidBy: 'Ravi',
    );
    await shows('You owe ₹250 · Ravi paid');
    await p.updateTransaction(rowOf(p, back).copyWith(amount: 400));
    await shows('Settled · Ravi paid');
  });

  testWidgets('the row never cuts the figure off', (tester) async {
    for (final (name, size, scale) in [
      // The test font is about twice as wide as Roboto, so this stands for
      // 360 wide, where the amount still sits beside the text.
      ('Arun Balakrishnan', const Size(480, 800), 1.3),
      ('Arun Balakrishnan', const Size(320, 568), 2.0),
      ('Arun Kumar Balakrishnan Pillai', const Size(360, 800), 1.0),
    ]) {
      final p = await loaded();
      final id = await meal(p, amount: 1250, paidBy: name);
      await pumpApp(
        tester,
        p,
        Builder(builder: (_) => TransactionTile(tx: rowOf(p, id))),
        size: size,
        scale: scale,
      );
      final line = tester.renderObject<RenderParagraph>(
        find.descendant(
          of: find.textContaining('You owe'),
          matching: find.byType(RichText),
        ),
      );
      final at = line.text.toPlainText().indexOf('₹1,250');
      final boxes = line.getBoxesForSelection(
        TextSelection(baseOffset: at, extentOffset: at + '₹1,250'.length),
      );
      expect(boxes, isNotEmpty, reason: '$name at $scale');
      for (final b in boxes) {
        expect(b.bottom, lessThanOrEqualTo(line.size.height), reason: name);
        expect(b.right, lessThanOrEqualTo(line.size.width), reason: name);
      }
    }
  });

  testWidgets('the Overview says what is owed', (tester) async {
    final p = await loaded();
    await meal(p);
    await pumpApp(
      tester,
      p,
      const DashboardScreen(),
      size: const Size(400, 6000),
    );
    expect(find.text('You owe'), findsOneWidget);
    expect(find.text('Ravi'), findsOneWidget);
  });

  group('who owes who', () {
    testWidgets('lists the meal, pays it back, and settles it', (tester) async {
      final p = await loaded();
      final id = await meal(p);
      await pumpApp(tester, p, const PeopleScreen());
      await tester.tap(find.text('Ravi'));
      await tester.pumpAndSettle();
      expect(find.text('You owe ₹400.00'), findsOneWidget);
      expect(find.text('You owe them'), findsOneWidget);
      expect(find.text('Dinner'), findsOneWidget);
      // Nothing else went out: the meal is not offered as its own payment.
      expect(
        find.text('No money out from the last 90 days to link'),
        findsOneWidget,
      );
      await tester.tap(find.text('Pay back'));
      await tester.pumpAndSettle();
      expect(textOf(tester, 'Amount'), '400.00');
      await tester.enterText(field('Amount'), '100');
      await save(tester);
      expect(p.expenseInMonth(now), 400);
      expect(youOwe(p, 'Ravi'), 300);

      await tester.tap(find.text('Ravi'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Settle'));
      await tester.pumpAndSettle();
      expect(find.text('Marked what you owed Ravi settled'), findsOneWidget);
      expect(rowOf(p, id).owedTo!.paid, 100);
      expect(youOwe(p, 'Ravi'), 0);
      expect(p.expenseInMonth(now), 400);
    });

    testWidgets('starts one from the page and from a person', (tester) async {
      final p = await loaded();
      await pumpApp(tester, p, const PeopleScreen());
      await tester.tap(find.text('Someone paid for me'));
      await tester.pumpAndSettle();
      expect(textOf(tester, 'Who paid'), '');
      await tester.enterText(field('Your share').first, '400');
      await save(tester);
      expect(find.text('Enter who paid'), findsOneWidget);
      await tester.enterText(field('Who paid'), 'Ravi');
      await save(tester);
      expect(youOwe(p, 'Ravi'), 400);
      expect(p.expenseInMonth(now), 400);

      await tester.tap(find.text('Ravi'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Person actions'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('They paid for me'));
      await tester.pumpAndSettle();
      expect(textOf(tester, 'Who paid'), 'Ravi');
      await tester.enterText(field('Your share').last, '60');
      await save(tester);
      expect(youOwe(p, 'Ravi'), 460);
    });
  });
}
