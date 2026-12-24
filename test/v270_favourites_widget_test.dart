import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:expense_tracker/models/account.dart';
import 'package:expense_tracker/models/card_rewards.dart';
import 'package:expense_tracker/models/favourite.dart';
import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/screens/add_transaction_sheet.dart';
import 'package:expense_tracker/widgets/tag_editor_dialog.dart';

import 'v270_test_utils.dart';

/// v2.7.0 favourites on screen: saving one from the edit sheet, filling a
/// new entry from the chips, and the Favourites sheet.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(resetStore);

  const tea = Favourite(
    id: 'tea',
    name: 'Tea',
    categoryId: 'food',
    type: TxType.expense,
    amount: 60,
    payee: 'Larkspur Tea',
    note: 'Two cups',
    tags: ['Office'],
  );
  // No amount, and the rest empty.
  const bus = Favourite(
    id: 'bus',
    name: 'Bus',
    categoryId: 'transport',
    type: TxType.expense,
  );
  const pay = Favourite(
    id: 'pay',
    name: 'Tutoring',
    categoryId: 'salary',
    type: TxType.income,
    amount: 900,
    payee: 'Maple School',
  );

  Future<FinanceProvider> withFavourites([
    List<Favourite> list = const [tea, bus, pay],
  ]) async {
    final p = await loaded();
    for (final f in list) {
      await p.saveFavourite(f);
    }
    return p;
  }

  Finder chip(String id) => find.byKey(ValueKey('favourite-$id'));

  Future<void> tapChip(WidgetTester tester, String id) =>
      tapShown(tester, chip(id));

  String category(WidgetTester tester) => tester
      .widget<Text>(
        find.descendant(
          of: find.ancestor(
            of: find.text('Category'),
            matching: find.byType(InputDecorator),
          ),
          matching: find.textContaining(RegExp('Food|Transport|Salary|Other')),
        ),
      )
      .data!;

  group('chips', () {
    testWidgets('show on a plain new entry only', (tester) async {
      final p = await loaded();
      await openSheet(tester, p);
      expect(find.byKey(const ValueKey('favourite-chips')), findsNothing);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();

      await p.saveFavourite(tea);
      final id = await p.addTransaction(
        type: TxType.expense,
        categoryId: 'food',
        amount: 90,
        note: '',
        date: DateTime(2026, 9, 12, 13),
      );
      await openSheet(tester, p, existing: rowOf(p, id));
      expect(chip('tea'), findsNothing);
      await openSheet(
        tester,
        p,
        prefill: const TxPrefill(categoryId: 'food', amount: 5),
      );
      expect(chip('tea'), findsNothing);
      await tester.pumpWidget(const SizedBox());
      await openSheet(tester, p);
      expect(chip('tea'), findsOneWidget);
      // Above the amount, and a full target.
      expect(
        tester.getBottomLeft(chip('tea')).dy,
        lessThanOrEqualTo(tester.getTopLeft(field('Amount')).dy),
      );
      expect(tester.getSize(chip('tea')).height, greaterThanOrEqualTo(48));
    });

    testWidgets('a tap fills the form and saves nothing; Add then does', (
      tester,
    ) async {
      final p = await withFavourites();
      await openSheet(tester, p);
      await tapChip(tester, 'tea');
      expect(p.transactions, isEmpty);
      expect(textOf(tester, 'Amount'), '60.00');
      expect(textOf(tester, 'Paid to'), 'Larkspur Tea');
      expect(textOf(tester, 'Note (optional)'), 'Two cups');
      expect(find.text('# Office'), findsOneWidget, reason: 'the closed fold');
      await save(tester);
      final t = p.transactions.single;
      expect(t.categoryId, 'food');
      expect(t.amount, 60);
      expect(t.payee, 'Larkspur Tea');
      expect(t.note, 'Two cups');
      expect(t.tags, ['Office']);
      expect(p.favourites, hasLength(3));
    });

    testWidgets('another favourite clears what the last one filled', (
      tester,
    ) async {
      final p = await withFavourites();
      await openSheet(tester, p);
      await tapChip(tester, 'tea');
      await tapChip(tester, 'bus');
      expect(category(tester), 'Transport');
      expect(textOf(tester, 'Amount'), '');
      expect(textOf(tester, 'Paid to'), '');
      expect(textOf(tester, 'Note (optional)'), '');
      expect(find.text('# Office'), findsNothing);
      // An income one turns the kind over.
      await tapChip(tester, 'pay');
      expect(textOf(tester, 'Received from'), 'Maple School');
      expect(textOf(tester, 'Amount'), '900.00');
      await save(tester);
      expect(p.transactions.single.type, TxType.income);
    });

    testWidgets('an amount typed by hand stays, and so does what the '
        'favourite leaves empty', (tester) async {
      final p = await withFavourites();
      await openSheet(tester, p);
      await tester.enterText(field('Amount'), '75');
      await tester.enterText(field('Note (optional)'), 'With Tara');
      await tapChip(tester, 'bus');
      expect(textOf(tester, 'Amount'), '75');
      expect(textOf(tester, 'Note (optional)'), 'With Tara');
      await tapChip(tester, 'tea');
      expect(textOf(tester, 'Amount'), '75');
      expect(textOf(tester, 'Note (optional)'), 'Two cups');
      // Emptied by hand, it is no longer an amount to keep.
      await tester.enterText(field('Amount'), '');
      await tapChip(tester, 'tea');
      expect(textOf(tester, 'Amount'), '60.00');
      // What a favourite filled is a favourite's again, not typed.
      await tapChip(tester, 'pay');
      expect(textOf(tester, 'Amount'), '900.00');
      await tapChip(tester, 'bus');
      expect(textOf(tester, 'Amount'), '');
    });

    testWidgets('a points wallet favourite fills points worth its rupees, '
        'and a typed amount keeps its value', (tester) async {
      final p = await loaded();
      final wallet = await p.addAccount(
        name: 'Coins',
        type: AccountType.wallet,
        holdsPoints: true,
        pointValue: 0.25,
      );
      await p.saveFavourite(tea);
      await p.saveFavourite(
        Favourite(
          id: 'snack',
          name: 'Snack',
          categoryId: 'food',
          type: TxType.expense,
          amount: 50,
          accountId: wallet,
          walletCounted: true,
        ),
      );
      await openSheet(tester, p);
      await tapChip(tester, 'snack');
      expect(textOf(tester, 'Points'), '200');
      // Back to one with no account: rupees again, and the wallet goes.
      await tapChip(tester, 'tea');
      expect(textOf(tester, 'Amount'), '60.00');
      await tester.enterText(field('Amount'), '10');
      await tapChip(tester, 'snack');
      expect(textOf(tester, 'Points'), '40');
      await save(tester);
      final t = p.transactions.single;
      expect(t.amount, 10);
      expect(t.walletCounted, isTrue);
      expect(p.accountForKey(t.acctKey)!.id, wallet);
    });

    testWidgets('untouched points save the exact rupees of the favourite, '
        'retyped ones their own', (tester) async {
      final p = await loaded();
      final wallet = await p.addAccount(
        name: 'Coins',
        type: AccountType.wallet,
        holdsPoints: true,
        pointValue: 3,
      );
      await p.saveFavourite(tea.copyWith(amount: 100, accountId: wallet));
      for (final (typed, saved) in [(null, 100.0), ('33', 99.0)]) {
        await openSheet(tester, p);
        await tapChip(tester, 'tea');
        expect(textOf(tester, 'Points'), '33.33');
        if (typed != null) await tester.enterText(field('Points'), typed);
        await save(tester);
        expect(p.transactions.where((t) => t.amount == saved), hasLength(1));
        await tester.pumpWidget(const SizedBox());
      }
    });

    testWidgets("a favourite's wallet and cashback settings stay with its own "
        'account', (tester) async {
      final p = await loaded();
      Future<String> wallet(String name) =>
          p.addAccount(name: name, type: AccountType.wallet);
      Future<String> card(String name) async {
        final id = await p.addAccount(name: name, type: AccountType.creditCard);
        await p.setCardRewards(id, const CardRewards(baseRate: 1));
        return id;
      }

      final coins = await wallet('Coins');
      final tokens = await wallet('Tokens');
      final plum = await card('Plum card');
      final pear = await card('Pear card');
      Favourite on(String id, String name, String account) => Favourite(
        id: id,
        name: name,
        categoryId: 'food',
        type: TxType.expense,
        amount: 50,
        accountId: account,
        walletCounted: account == coins,
        cashbackOff: account == plum,
      );
      await p.saveFavourite(on('w', 'Wallet', coins));
      await p.saveFavourite(on('c', 'Card', plum));

      Future<Tx> added(String chipId, List<String> picks) async {
        final had = {for (final t in p.transactions) t.id};
        await openSheet(tester, p);
        await tapChip(tester, chipId);
        for (final name in picks) {
          await tapShown(tester, find.text('Account (optional)'));
          await tester.tap(find.text(name).last);
          await tester.pumpAndSettle();
        }
        await save(tester);
        await tester.pumpWidget(const SizedBox());
        return p.transactions.firstWhere((t) => !had.contains(t.id));
      }

      expect((await added('w', [])).walletCounted, isTrue);
      final moved = await added('w', ['Tokens']);
      expect(p.accountForKey(moved.acctKey)!.id, tokens);
      expect(moved.walletCounted, isFalse);
      expect((await added('w', ['Tokens', 'Coins'])).walletCounted, isTrue);
      expect((await added('c', [])).cashbackOff, isTrue);
      final other = await added('c', ['Pear card']);
      expect(p.accountForKey(other.acctKey)!.id, pear);
      expect(other.cashbackOff, isFalse);
    });

    testWidgets('a closed account is left out', (tester) async {
      final p = await loaded();
      final bank = await p.addAccount(name: 'Plum', type: AccountType.bank);
      await p.addAccount(name: 'Pear', type: AccountType.bank);
      await p.saveFavourite(tea.copyWith(accountId: bank));
      await p.closeAccount(bank);
      await openSheet(tester, p);
      await tapChip(tester, 'tea');
      await save(tester);
      expect(p.transactions.single.acctKey, isNull);
    });

    testWidgets('a category that is gone fills as Other of the direction it '
        'was saved with', (tester) async {
      final p = await withFavourites([
        tea.copyWith(categoryId: 'cat_gone'),
        pay.copyWith(categoryId: 'cat_gone_in'),
      ]);
      for (final (id, other, type) in [
        ('tea', 'other_expense', TxType.expense),
        ('pay', 'other_income', TxType.income),
      ]) {
        await openSheet(tester, p);
        await tapChip(tester, id);
        await save(tester);
        final t = p.transactions.singleWhere((t) => t.type == type);
        expect(t.categoryId, other);
        await tester.pumpWidget(const SizedBox());
      }
    });

    testWidgets('leaving expense drops a group split', (tester) async {
      final p = await withFavourites();
      await openSheet(tester, p);
      await tester.enterText(field('Amount'), '1000');
      await tapShown(tester, find.byKey(const ValueKey('fold-split')));
      await tapShown(tester, find.text('Group split payment'));
      await tapChip(tester, 'pay');
      await save(tester);
      expect(p.transactions.single.type, TxType.income);
      expect(p.transactions.single.myShare, isNull);
    });
  });

  group('Save as favourite', () {
    Future<(FinanceProvider, String, String)> row() async {
      final p = await loaded();
      final bank = await p.addAccount(name: 'Plum', type: AccountType.bank);
      final id = await p.addTransaction(
        type: TxType.expense,
        categoryId: 'food',
        amount: 60,
        note: 'Two cups',
        payee: 'Larkspur Tea',
        date: DateTime(2026, 9, 12, 13),
        tags: ['Office'],
      );
      await p.assignAccount(id, bank);
      return (p, id, bank);
    }

    Finder dialogField(String label) => find.descendant(
      of: find.byType(AlertDialog),
      matching: find.widgetWithText(TextField, label),
    );
    Future<void> saveDialog(WidgetTester tester) async {
      await tester.tap(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.widgetWithText(FilledButton, 'Save'),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('starts from the row, and keeps its details', (tester) async {
      final (p, id, bank) = await row();
      await openSheet(tester, p, existing: rowOf(p, id));
      await pickMenu(tester, 'Save as favourite');
      expect(
        tester.widget<TextField>(dialogField('Name')).controller!.text,
        'Larkspur Tea',
      );
      expect(
        tester.widget<TextField>(dialogField('Amount')).controller!.text,
        '60',
      );
      await tester.enterText(dialogField('Name'), ' Tea ');
      await saveDialog(tester);
      expect(find.text('Saved as a favourite'), findsOneWidget);
      expect(find.text('Edit transaction'), findsOneWidget);
      final f = p.favourites.single;
      expect(f.toJson()..remove('id'), {
        'name': 'Tea',
        'categoryId': 'food',
        'type': 'expense',
        'amount': 60,
        'payee': 'Larkspur Tea',
        'note': 'Two cups',
        'tags': ['Office'],
        'accountId': bank,
      });
      expect((await loaded()).favourites.single.toJson(), f.toJson());
    });

    testWidgets(
      'an empty amount is typed each time; a bad one and a taken name '
      'are refused',
      (tester) async {
        final (p, id, _) = await row();
        await p.saveFavourite(tea);
        await openSheet(tester, p, existing: rowOf(p, id));
        await pickMenu(tester, 'Save as favourite');
        await tester.enterText(dialogField('Name'), 'tea');
        await tester.pumpAndSettle();
        expect(find.text('That name is taken'), findsOneWidget);
        await tester.enterText(dialogField('Name'), 'Tea stall');
        for (final (text, says) in [
          ('0', 'Enter an amount, or leave it empty'),
          ('2000000000000', 'That amount is too large'),
        ]) {
          await tester.enterText(dialogField('Amount'), text);
          await tester.pumpAndSettle();
          expect(find.text(says), findsOneWidget);
          await saveDialog(tester);
          expect(find.byType(AlertDialog), findsOneWidget);
        }
        await tester.enterText(dialogField('Amount'), '');
        await tester.pumpAndSettle();
        expect(find.text('Leave empty to type it each time'), findsOneWidget);
        await saveDialog(tester);
        expect(p.favourites.last.name, 'Tea stall');
        expect(p.favourites.last.amount, isNull);
      },
    );

    testWidgets('a full list says so', (tester) async {
      final (p, id, _) = await row();
      for (var i = 0; i < kMaxFavourites; i++) {
        await p.saveFavourite(
          Favourite(
            id: 'n$i',
            name: 'N$i',
            categoryId: 'food',
            type: TxType.expense,
          ),
        );
      }
      await openSheet(tester, p, existing: rowOf(p, id));
      await pickMenu(tester, 'Save as favourite');
      expect(find.byType(AlertDialog), findsNothing);
      expect(
        find.textContaining('You have $kMaxFavourites favourites'),
        findsOneWidget,
      );
    });
  });

  group('the Favourites sheet', () {
    Future<FinanceProvider> open(
      WidgetTester tester, {
      Size size = const Size(400, 900),
      double scale = 1,
    }) async {
      final p = await withFavourites();
      await openSheet(tester, p, size: size, scale: scale);
      await tapShown(tester, find.text('Edit favourites'));
      return p;
    }

    Future<void> action(WidgetTester tester, String id, String item) async {
      await tester.tap(
        find.descendant(
          of: find.byKey(ValueKey('favourite-row-$id')),
          matching: find.byTooltip('Favourite actions'),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(item).last);
      await tester.pumpAndSettle();
    }

    testWidgets('lists, edits and deletes', (tester) async {
      final p = await open(tester);
      expect(find.text('Food & Dining · ₹60'), findsOneWidget);
      expect(find.text('Transport · Amount typed each time'), findsOneWidget);

      await action(tester, 'bus', 'Edit');
      await tester.enterText(
        find.widgetWithText(TextField, 'Amount').last,
        '25',
      );
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Save'));
      await tester.pumpAndSettle();
      expect(p.favourites[1].amount, 25);
      expect(p.favourites[1].name, 'Bus');
      expect(find.text('Transport · ₹25'), findsOneWidget);

      await action(tester, 'tea', 'Delete');
      expect(find.text('Removes "Tea". No payment changes.'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
      await tester.pumpAndSettle();
      expect([for (final f in p.favourites) f.id], ['bus', 'pay']);

      await save(tester);
      expect(find.text('Favourites'), findsNothing);
      expect(chip('tea'), findsNothing);
      expect(chip('bus'), findsOneWidget);
    });

    testWidgets('holds at 320dp and 2x text', (tester) async {
      await open(tester, size: const Size(320, 640), scale: 2);
      expect(tester.takeException(), isNull);
      expect(find.text('Favourites'), findsOneWidget);
      await action(tester, 'tea', 'Edit');
      expect(tester.takeException(), isNull);
    });
  });

  for (final (size, scale) in [
    (const Size(320, 568), 2.0),
    (const Size(360, 700), 1.3),
  ]) {
    testWidgets('the sheet holds at ${size.width.toInt()}dp and ${scale}x '
        'text with the keyboard up, chips and + showing', (tester) async {
      final p = await withFavourites([
        tea.copyWith(name: 'A long name for the evening tea stall'),
        bus,
        pay,
      ]);
      await openSheet(tester, p, size: size, scale: scale, keyboard: 260);
      expect(tester.takeException(), isNull);
      await tester.enterText(field('Amount'), '1250+380');
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('= ₹1,630'), findsOneWidget);
      expect(find.text('+ Add another amount'), findsOneWidget);
      // The long name is cut, so the next chip is in reach.
      expect(tester.getSize(chip('tea')).width, lessThan(size.width - 40));
      final button = find.byKey(const ValueKey('editor-save'));
      expect(
        tester.getRect(button).bottom,
        lessThanOrEqualTo(size.height - 260),
      );
      expect(button.hitTestable(), findsOneWidget);
    });
  }

  testWidgets("the tag editor's Undo puts a favourite's tags back", (
    tester,
  ) async {
    for (final delete in [true, false]) {
      resetStore();
      final p = await withFavourites();
      await p.addSavedTag('Office', null);
      await pumpApp(
        tester,
        p,
        Builder(
          builder: (context) => TextButton(
            onPressed: () => showTagEditor(context, 'Office'),
            child: const Text('open'),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      if (delete) {
        await tester.tap(find.text('Delete'));
      } else {
        await tester.enterText(find.widgetWithText(TextField, 'Name'), 'Work');
        await tester.pumpAndSettle();
        await tester.tap(find.text('Save'));
      }
      await tester.pumpAndSettle();
      expect(p.favourites.first.tags, delete ? isEmpty : ['Work']);
      await tester.tap(find.text('Undo'));
      await tester.pumpAndSettle();
      expect(p.favourites.first.tags, ['Office']);
      await tester.pumpWidget(const SizedBox());
    }
  });
}
