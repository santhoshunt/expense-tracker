import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:expense_tracker/models/account.dart';
import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/utils/format.dart';
import 'package:expense_tracker/widgets/category_split_sheet.dart';
import 'package:expense_tracker/widgets/sum_field.dart';

import 'v270_test_utils.dart';

/// v2.7.0 sums: "120+80" in the add sheet's amounts and the category split
/// parts.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(resetStore);

  final plus = find.byTooltip('Add another amount');

  /// The Amount field's button, in words.
  final addMore = find.text('+ Add another amount');

  group('parseSum', () {
    test('adds the parts, rounded to paise', () {
      expect(parseSum('120+80'), 200);
      expect(parseSum(' 1,500 + ₹80.50 '), 1580.5);
      expect(parseSum('0.1+0.2'), 0.3);
      expect(parseSum('10.004+10.004'), 20.01);
      expect(parseSum('0+5'), 5);
    });

    test('a trailing + waits for its next part', () {
      expect(parseSum('120+'), 120);
      expect(parseSum('120+80+ '), 200);
    });

    test('a missing, negative or unreadable part is no sum', () {
      for (final s in ['+', '++5', '120++5', '120++', '120+-5', '1+x']) {
        expect(parseSum(s), isNull, reason: s);
        expect(sumProblem(s), 'Check the sum', reason: s);
      }
      expect(sumProblem('x'), isNull);
      expect(sumProblem('120+'), isNull);
      expect(parseSum('${'9' * 308}+${'9' * 308}'), isNull);
    });

    test('a leading + is a sign, as before sums', () {
      expect(parseSum('+5'), 5);
      expect(parseSum('+₹500'), 500);
      expect(parseSum('+5+3'), 8);
    });

    test('text with no + reads as parseAmount reads it', () {
      for (final s in ['', '120', '1,500', '-5', '₹ 0.12345', '5\u{2212}00']) {
        expect(parseSum(s), parseAmount(s), reason: s);
      }
      // parseAmount itself still takes no sum: rates and filters use it.
      expect(parseAmount('120+80'), isNull);
    });
  });

  testWidgets('a sum in Amount shows its total, turns into it when the field '
      'is left, and saves', (tester) async {
    final p = await loaded();
    await openSheet(tester, p);
    expect(addMore, findsNothing, reason: 'nothing to add to yet');
    await tester.enterText(field('Amount'), '120');
    await tester.pump();

    await tester.tap(addMore);
    await tester.pump();
    expect(textOf(tester, 'Amount'), '120+');
    expect(find.text('= ₹120'), findsOneWidget);
    // A second tap adds no second plus, and the field kept the focus.
    await tester.tap(addMore);
    await tester.pump();
    expect(textOf(tester, 'Amount'), '120+');
    expect(tester.testTextInput.hasAnyClients, isTrue);

    await tester.enterText(field('Amount'), '120+80');
    await tester.pump();
    expect(find.text('= ₹200'), findsOneWidget);

    FocusManager.instance.primaryFocus!.unfocus();
    await tester.pumpAndSettle();
    expect(textOf(tester, 'Amount'), '200.00');
    expect(addMore, findsNothing);
    expect(find.text('= ₹200'), findsNothing);

    await save(tester);
    expect(p.transactions.single.amount, 200);
  });

  testWidgets('the figure stays put as digits, the button and a total come '
      'and go, and an unfocused field keeps no room for them', (tester) async {
    final p = await loaded();
    // With the keyboard up, as while typing: the sheet is at its full height.
    await openSheet(tester, p, keyboard: 320);
    final kinds = find.text('Expense');
    Rect figure() => tester.getRect(field('Amount'));
    final empty = figure();
    final below = tester.getTopLeft(kinds).dy;
    expect(empty.center.dx, 200);
    for (final text in ['1', '120', '120+80']) {
      await tester.enterText(field('Amount'), text);
      await tester.pump();
      expect(figure().center.dx, 200, reason: text);
      expect(figure().top, empty.top, reason: text);
      expect(figure().height, empty.height, reason: text);
      final button = tester.getRect(
        find.ancestor(of: addMore, matching: find.byType(TextButton)),
      );
      expect(button.height, greaterThanOrEqualTo(48));
      expect(button.top, greaterThanOrEqualTo(figure().bottom));
    }
    await tester.enterText(field('Amount'), '120');
    await tester.pump();
    final focused = figure();
    expect(tester.getCenter(addMore).dx, moreOrLessEquals(200, epsilon: 1));
    FocusManager.instance.primaryFocus!.unfocus();
    await tester.pumpAndSettle();
    expect(figure(), focused);
    expect(tester.getTopLeft(kinds).dy, below);
  });

  testWidgets('a text past 8 characters steps the figure down, and one that '
      'still does not fit shows its end', (tester) async {
    final p = await loaded();
    await openSheet(tester, p, size: const Size(320, 640), scale: 2);
    Future<EditableTextState> typed(String text) async {
      await tester.enterText(field('Amount'), text);
      await tester.pumpAndSettle();
      return tester.state<EditableTextState>(
        find.descendant(
          of: field('Amount'),
          matching: find.byType(EditableText),
        ),
      );
    }

    double size(EditableTextState s) => s.widget.style.fontSize!;
    expect(size(await typed('12500.00')), 30);
    expect(size(await typed('125000.00')), lessThan(30));
    expect(size(await typed('120+80+45.50')), 20);
    final long = await typed('120+80+45.50+99+1000');
    expect(size(long), 20);
    final at = Scrollable.of(
      tester.element(
        find
            .descendant(
              of: find.byWidget(long.widget),
              matching: find.byType(CompositedTransformTarget),
            )
            .first,
      ),
    ).position;
    expect(at.maxScrollExtent, greaterThan(0));
    // Scrolled to the cursor, which sits a hair inside the end.
    expect(at.pixels, moreOrLessEquals(at.maxScrollExtent, epsilon: 2));
  });

  testWidgets('Tab leaves for the next field, not for the button', (
    tester,
  ) async {
    for (final labelled in [true, false]) {
      final amount = TextEditingController(text: '120');
      final next = FocusNode();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                SumField(
                  controller: amount,
                  onChanged: () {},
                  format: fmtFieldNumber,
                  labelled: labelled,
                  builder: (context, focus, plus) => Column(
                    children: [
                      TextField(
                        controller: amount,
                        focusNode: focus,
                        autofocus: true,
                        decoration: InputDecoration(
                          suffixIcon: labelled ? null : plus,
                        ),
                      ),
                      if (labelled) ?plus,
                    ],
                  ),
                ),
                TextField(focusNode: next),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(labelled ? addMore : plus, findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      expect(next.hasPrimaryFocus, isTrue, reason: 'labelled $labelled');
      await tester.pumpWidget(const SizedBox());
      amount.dispose();
      next.dispose();
    }
  });

  testWidgets('the + goes in at the cursor', (tester) async {
    final p = await loaded();
    await openSheet(tester, p);
    await tester.enterText(field('Amount'), '12080');
    tester.widget<TextFormField>(field('Amount')).controller!.selection =
        const TextSelection.collapsed(offset: 3);
    await tester.pump();
    await tester.tap(addMore);
    await tester.pump();
    final c = tester.widget<TextFormField>(field('Amount')).controller!;
    expect(c.text, '120+80');
    expect(c.selection, const TextSelection.collapsed(offset: 4));
  });

  testWidgets('Save takes a trailing + and refuses a broken sum', (
    tester,
  ) async {
    final p = await loaded();
    await openSheet(tester, p);
    await tester.enterText(field('Amount'), '120++5');
    await save(tester);
    expect(find.text('Check the sum'), findsOneWidget);
    expect(p.transactions, isEmpty);

    await tester.enterText(field('Amount'), '120+');
    await save(tester);
    expect(p.transactions.single.amount, 120);
  });

  testWidgets('sums in Amount and Owes give the share left over', (
    tester,
  ) async {
    final p = await loaded();
    await openSheet(tester, p);
    await tester.enterText(field('Amount'), '700+300');
    await tapShown(tester, find.byKey(const ValueKey('fold-split')));
    await tapShown(tester, find.text('Group split payment'));
    await tapShown(tester, find.text('Add who owes what'));
    await tester.enterText(field('Name'), 'Tara');
    await tester.enterText(field('Owes'), '150+100');
    await tester.pump();
    expect(find.text('= ₹250'), findsOneWidget);
    expect(find.text('Your share ₹750.00'), findsOneWidget);
    expect(plus, findsOneWidget, reason: 'the focused field only');

    await save(tester);
    final t = p.transactions.single;
    expect(t.amount, 1000);
    expect(t.people.single.amount, 250);
    expect(t.myShare, 750);
  });

  testWidgets('Owes sits under Name below 480dp, beside it from there, and '
      'neither moves as the + comes', (tester) async {
    for (final (width, stacked) in [
      (360.0, true),
      (479.0, true),
      (480.0, false),
    ]) {
      final p = await loaded();
      await openSheet(tester, p, size: Size(width, 900));
      await tester.enterText(field('Amount'), '1000');
      // The focused field would scroll back into view.
      FocusManager.instance.primaryFocus!.unfocus();
      await tester.pump();
      await tapShown(tester, find.byKey(const ValueKey('fold-split')));
      await tapShown(tester, find.text('Group split payment'));
      await tapShown(tester, find.text('Add who owes what'));
      List<Size> sizes() => [
        tester.getSize(field('Name')),
        tester.getSize(find.byTooltip('Remove person')),
        Size(tester.getSize(field('Owes')).width, 0),
      ];
      final before = sizes();
      expect(
        tester.getTopLeft(field('Owes')).dy >
            tester.getTopLeft(field('Name')).dy,
        stacked,
        reason: '$width',
      );
      await tester.enterText(field('Owes'), '120+80');
      await tester.pump();
      expect(plus, findsOneWidget);
      expect(sizes(), before, reason: '$width');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    }
  });

  testWidgets('Your share takes a sum, and one clears the people count', (
    tester,
  ) async {
    final p = await loaded();
    await openSheet(tester, p);
    await tester.enterText(field('Amount'), '900');
    await tapShown(tester, find.byKey(const ValueKey('fold-split')));
    await tapShown(tester, find.text('Group split payment'));
    await tester.enterText(find.byKey(const ValueKey('split-people')), '3');
    await tester.pump();
    expect(textOf(tester, 'Your share'), '300.00');
    await tester.enterText(field('Your share'), '100+50');
    await tester.pump();
    expect(find.text('= ₹150'), findsOneWidget);
    expect(textOf(tester, 'Split evenly between'), '');
    await save(tester);
    expect(p.transactions.single.myShare, 150);
  });

  testWidgets('a people count divides a sum', (tester) async {
    final p = await loaded();
    await openSheet(tester, p);
    await tester.enterText(field('Amount'), '500+400');
    await tapShown(tester, find.byKey(const ValueKey('fold-split')));
    await tapShown(tester, find.text('Group split payment'));
    await tester.enterText(find.byKey(const ValueKey('split-people')), '3');
    await tester.pump();
    expect(textOf(tester, 'Your share'), '300.00');
  });

  testWidgets('a points wallet shows no + and still reads a sum', (
    tester,
  ) async {
    final p = await loaded();
    final wallet = await p.addAccount(
      name: 'Coins',
      type: AccountType.wallet,
      holdsPoints: true,
      pointValue: 0.25,
    );
    await openSheet(tester, p);
    await tester.enterText(field('Amount'), '100');
    await tapShown(tester, find.text('Account (optional)'));
    await tester.tap(find.text('Coins').last);
    await tester.pumpAndSettle();
    expect(textOf(tester, 'Points'), '400');
    await tester.enterText(field('Points'), '300+100');
    await tester.pump();
    expect(addMore, findsNothing);
    expect(find.text('= ₹100.00'), findsOneWidget);
    await save(tester);
    final t = p.transactions.single;
    expect(t.amount, 100);
    expect(p.accountForKey(t.acctKey)!.id, wallet);
  });

  /// The category split editor on a ₹500 payment.
  Future<FinanceProvider> openParts(
    WidgetTester tester, {
    double width = 430,
  }) async {
    final p = await loaded();
    final id = await p.addTransaction(
      type: TxType.expense,
      categoryId: 'food',
      amount: 500,
      note: '',
      payee: 'Larkspur Mart',
      date: DateTime(2026, 9, 12, 13),
    );
    await pumpApp(
      tester,
      p,
      Builder(
        builder: (context) => TextButton(
          onPressed: () => showCategorySplitSheet(context, rowOf(p, id)),
          child: const Text('open'),
        ),
      ),
      size: Size(width, 900),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    return p;
  }

  testWidgets('a refused Save says why with a sum field focused', (
    tester,
  ) async {
    final p = await openParts(tester);
    await tester.tap(find.text('Category').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Transport').last);
    await tester.pumpAndSettle();
    await tester.enterText(field('Amount').first, '100');
    await tester.enterText(field('Amount').last, '120+80');
    await tester.pump();
    await save(tester);
    final why = find.textContaining('Parts add up to ₹300.00');
    expect(why, findsOneWidget);
    expect(find.text('200'), findsOneWidget, reason: 'the sum turned over');
    expect(p.transactions, hasLength(1));
    await tester.enterText(field('Amount').last, '120++5');
    await tester.pumpAndSettle();
    expect(why, findsNothing, reason: 'typing clears it');
    expect(find.text('Check the sum'), findsOneWidget);
  });

  testWidgets('a part stacks on a row under 480dp, and does not move as the '
      '+ comes', (tester) async {
    // The sheet's own margins take 40.
    for (final (width, stacked) in [(519.0, true), (520.0, false)]) {
      await openParts(tester, width: width);
      final category = find.text('Category').first;
      // From the category: the sheet itself grows as Left to assign shows.
      List<Object> places() => [
        tester.getTopLeft(field('Amount').first) - tester.getTopLeft(category),
        tester.getSize(field('Amount').first).width,
      ];
      expect(
        tester.getTopLeft(field('Amount').first).dy >
            tester.getTopLeft(category).dy + 20,
        stacked,
        reason: '$width',
      );
      final before = places();
      await tester.enterText(field('Amount').first, '120+80');
      await tester.pump();
      expect(plus, findsOneWidget);
      expect(places(), before, reason: '$width');
      await tester.pumpWidget(const SizedBox());
    }
  });

  testWidgets('category split parts take sums', (tester) async {
    final p = await openParts(tester);
    await tester.enterText(field('Amount').first, '120+80');
    await tester.pump();
    expect(find.text('= ₹200'), findsOneWidget);
    expect(plus, findsOneWidget);
    expect(find.text('Left to assign ₹300.00'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('split-use-left')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Category').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Transport').last);
    await tester.pumpAndSettle();
    await save(tester);
    expect(
      {for (final t in p.transactions) t.categoryId: t.amount},
      {'food': 200, 'transport': 300},
    );
  });
}
