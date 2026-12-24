import 'dart:convert';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:expense_tracker/models/account.dart';
import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/screens/add_transaction_sheet.dart';
import 'package:expense_tracker/screens/category_management.dart';
import 'package:expense_tracker/screens/classifiers_screen.dart';
import 'package:expense_tracker/screens/people_screen.dart';
import 'package:expense_tracker/screens/transactions_screen.dart';
import 'package:expense_tracker/services/backup_service.dart';
import 'package:expense_tracker/utils/format.dart';

import 'v270_test_utils.dart';

/// The v2.9.0 fix round: money returned and money let go between two
/// people, and the paths that could drop a debt or turn it into spending.
/// Names and amounts are made up.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(resetStore);

  final sep = DateTime(2026, 9);

  Future<String> add(
    FinanceProvider p,
    String category,
    double amount, {
    DateTime? date,
    int day = 1,
    String? name,
    String note = '',
    double? myShare,
  }) {
    final c = categoryById(category);
    final whole = name == null ? null : SplitShare(name: name, amount: amount);
    return p.addTransaction(
      type: c.type,
      categoryId: category,
      amount: amount,
      note: note,
      date: date ?? DateTime(2026, 9, day, 10),
      people: [if (category == kPaidForOthersCategoryId) ?whole],
      owedTo: category == kBorrowedCategoryId ? whole : null,
      repaidBy: name,
      myShare: myShare,
    );
  }

  const lent = kPaidForOthersCategoryId;
  const borrowed = kBorrowedCategoryId;
  const repaid = kRepaidToMeCategoryId;
  const paidBack = kPaidBackCategoryId;

  PersonBalance of(FinanceProvider p, String name) =>
      p.peopleBalances.firstWhere((b) => b.key == personKey(name));

  double net(FinanceProvider p, String name) {
    final b = of(p, name);
    return b.owed - b.credit;
  }

  double sum(List<ShareLeft> list) => list.fold(0.0, (s, e) => s + e.left);

  /// What a person's sheet must always add up to: the net is what they owe
  /// line by line, less what the user owes line by line, with money paid
  /// beyond the debts shown on one side at most.
  void addsUp(FinanceProvider p, String name, {String? reason}) {
    final b = of(p, name);
    expect(b.owed == 0 || b.credit == 0, isTrue, reason: reason);
    expect(b.paidExtra == 0 || b.paidExtraToThem == 0, isTrue, reason: reason);
    expect(
      b.owed - b.credit,
      closeTo(
        sum(b.open) + b.paidExtraToThem - sum(b.mine) - b.paidExtra,
        0.001,
      ),
      reason: reason,
    );
  }

  group('an overpayment given back', () {
    // Money lent, repaid too much, the extra returned, then lent again; and
    // the mirror, for money borrowed.
    for (final (debt, back, returned) in [
      (lent, repaid, paidBack),
      (borrowed, paidBack, repaid),
    ]) {
      final sign = debt == lent ? 1 : -1;

      test('leaves the next debt whole ($debt)', () async {
        final p = await loaded();
        await add(p, debt, 1000, day: 1, name: 'Ravi');
        await add(p, back, 1250, day: 2, name: 'Ravi');
        expect(net(p, 'Ravi'), -250 * sign);
        await add(p, returned, 250, day: 3, name: 'Ravi');
        expect(net(p, 'Ravi'), 0);
        expect(of(p, 'Ravi').paidExtra, 0);
        expect(of(p, 'Ravi').paidExtraToThem, 0);

        final next = await add(p, debt, 300, day: 4, name: 'Ravi');
        expect(p.billOwed(next), 300);
        expect(net(p, 'Ravi'), 300 * sign);
        addsUp(p, 'Ravi');
        await p.settleShares('Ravi');
        expect(net(p, 'Ravi'), 0);
        // And the one after that.
        final last = await add(p, debt, 70, day: 5, name: 'Ravi');
        expect(p.billOwed(last), 70);
        expect(net(p, 'Ravi'), 70 * sign);
      });
    }

    test('never reopens a debt paid in full on the other side', () async {
      final p = await loaded();
      final got = await add(p, borrowed, 500, day: 1, name: 'Ravi');
      await add(p, paidBack, 500, day: 2, name: 'Ravi');
      await add(p, lent, 1000, day: 3, name: 'Ravi');
      await add(p, repaid, 1250, day: 4, name: 'Ravi');
      expect(p.billOwed(got), 0);
      expect(of(p, 'Ravi').paidExtra, 250);
      expect(net(p, 'Ravi'), -250);
    });

    test('money repaid ahead still pays the next debt', () async {
      final p = await loaded();
      await add(p, repaid, 250, day: 1, name: 'Ravi');
      final next = await add(p, lent, 300, day: 2, name: 'Ravi');
      expect(p.billOwed(next), 50);
    });

    // Money moves on any day: what a settled debt was paid with stays its
    // own, and a repayment added later with an earlier date still counts.
    for (final (debt, back, returned) in [
      (lent, repaid, paidBack),
      (borrowed, paidBack, repaid),
    ]) {
      test('never takes what a settled debt was paid with ($debt)', () async {
        final sign = debt == lent ? 1 : -1;
        final p = await loaded();
        await add(p, back, 250, day: 1, name: 'Ravi');
        final bill = await add(p, debt, 300, day: 5, name: 'Ravi');
        await p.settleShares('Ravi');
        expect(net(p, 'Ravi'), 0);
        // Dated between the two, when the ₹250 was still an extra.
        await add(p, returned, 250, day: 3, name: 'Ravi');
        expect(net(p, 'Ravi'), 250 * sign);
        expect(p.billOwed(bill), 0);
        addsUp(p, 'Ravi');
        await p.settleShares('Ravi');
        expect(net(p, 'Ravi'), 0);
      });
    }

    test('a loan dated before a part-paid settled one is owed whole', () async {
      final p = await loaded();
      await add(p, lent, 1000, day: 10, name: 'Ravi');
      await add(p, repaid, 400, day: 11, name: 'Ravi');
      await p.settleShares('Ravi');
      final older = await add(p, lent, 300, day: 2, name: 'Ravi');
      expect(p.billOwed(older), 300);
      expect(net(p, 'Ravi'), 300);
      addsUp(p, 'Ravi');
    });

    // Random histories of one person. Where nothing is deleted and debts
    // are added in date order, the net must also move by exactly what each
    // step says, whatever the dates of the repayments.
    for (final (name, exact, anyPaid) in [
      ('in order', true, false),
      ('repayments on any date', true, true),
      ('any dates, with deletes', false, true),
    ]) {
      test('every history adds up, and Mark all settled ends it '
          '($name)', () async {
        for (var seed = 0; seed < 60; seed++) {
          SharedPreferences.setMockInitialValues({});
          final p = await loaded();
          final r = Random(seed);
          var expected = 0.0;
          final steps = <String>[];
          for (var i = 0; i < 24; i++) {
            final b = p.peopleBalances.firstOrNull;
            final before = b == null ? 0.0 : b.owed - b.credit;
            List<Tx>? undo;
            switch (r.nextInt(10)) {
              case final k when k < 6 || b == null:
                final category = [lent, borrowed, repaid, paidBack][k % 4];
                final amount = (r.nextInt(40) + 1) * 25 + r.nextInt(4) * 0.25;
                steps.add('$category $amount');
                final debt = category == lent || category == borrowed;
                final anyDay = debt ? !exact : anyPaid;
                await add(
                  p,
                  category,
                  amount,
                  name: 'Ravi',
                  // A step a day, or any day of the history.
                  date: DateTime(2026, 9, anyDay ? r.nextInt(26) : i, 9, i),
                );
                expected += category == lent || category == paidBack
                    ? amount
                    : -amount;
              case 6:
                final open = [...b.open, ...b.mine];
                if (open.isEmpty) continue;
                final one = open[r.nextInt(open.length)];
                steps.add('settle one ${one.left}');
                undo = await p.settleShares('Ravi', billId: one.bill.id);
                expected -= one.bill.owedTo == null ? one.left : -one.left;
              case 7:
                steps.add('settle the extra');
                undo = await p.settleShares('Ravi', extraOnly: true);
                expected -= b.paidExtraToThem - b.paidExtra;
              case 8:
                steps.add('settle all');
                undo = await p.settleShares('Ravi');
                expected = 0;
                final after = of(p, 'Ravi');
                expect(
                  (
                    after.owed,
                    after.credit,
                    [...after.open, ...after.mine].length,
                  ),
                  (0, 0, 0),
                  reason: '$seed: $steps',
                );
              default:
                if (exact) continue;
                final t = p.transactions[r.nextInt(p.transactions.length)];
                steps.add('delete ${t.categoryId} ${t.amount}');
                await p.deleteTransaction(t.id);
                if (p.peopleBalances.isEmpty) continue;
            }
            addsUp(p, 'Ravi', reason: '$seed: $steps');
            if (exact) {
              expect(
                net(p, 'Ravi'),
                closeTo(expected, 0.001),
                reason: '$seed: $steps',
              );
            }
            if (undo != null && r.nextBool()) {
              steps.add('undo');
              await p.restoreEditedTransactions(undo);
              expect(net(p, 'Ravi'), before, reason: '$seed: $steps');
              expected = before;
              addsUp(p, 'Ravi', reason: '$seed: $steps');
            }
          }
          if (p.peopleBalances.isEmpty) continue;
          await p.settleShares('Ravi');
          expect(net(p, 'Ravi'), 0, reason: '$seed: $steps');
          addsUp(p, 'Ravi', reason: '$seed: $steps');
        }
      });
    }
  });

  group('letting go of what was paid beyond the debts', () {
    test('is kept on the newest repayments, and Undo brings it back', () async {
      final p = await loaded();
      await add(p, lent, 1000, day: 1, name: 'Ravi');
      final first = await add(p, repaid, 1100, day: 2, name: 'Ravi');
      final second = await add(p, repaid, 150, day: 3, name: 'Ravi');
      final undo = await p.settleShares('Ravi', extraOnly: true);
      expect(rowOf(p, second).letGo, 150);
      expect(rowOf(p, first).letGo, 100);
      expect(rowOf(p, first).repaidBy, 'Ravi');
      expect(net(p, 'Ravi'), 0);
      expect(of(p, 'Ravi').repayments, hasLength(2));
      // What is let go pays no later debt.
      final next = await add(p, lent, 300, day: 4, name: 'Ravi');
      expect(p.billOwed(next), 300);
      await p.deleteTransaction(next);
      await p.restoreEditedTransactions(undo);
      expect(net(p, 'Ravi'), -250);
    });

    test('is capped at the amount, goes with the name or the category, and '
        'means nothing unless settled', () async {
      final p = await loaded();
      final id = await add(p, repaid, 400, name: 'Ravi');
      await p.settleShares('Ravi');
      final marked = rowOf(p, id);
      await p.updateTransaction(marked.copyWith(amount: 150));
      expect(rowOf(p, id).letGo, 150);
      expect(net(p, 'Ravi'), 0);
      await p.updateTransaction(marked.copyWith(repaidBy: 'Kabir'));
      expect(rowOf(p, id).owedTo, isNull);
      expect(net(p, 'Kabir'), -400);
      await p.updateTransaction(
        marked.copyWith(owedTo: const SplitShare(name: 'Ravi', amount: 400)),
      );
      expect(rowOf(p, id).letGo, 0);
      await p.updateTransaction(marked);
      await p.setCategoryForMany({id}, 'gift');
      expect(rowOf(p, id).owedTo, isNull);
      // To Borrowed it is the whole amount, owed: not a settled part of it.
      await p.updateTransaction(marked);
      await p.setCategoryForMany({id}, borrowed);
      expect(rowOf(p, id).owedTo, const SplitShare(name: 'Ravi', amount: 400));
    });

    test('goes first when the amount is corrected downwards', () async {
      for (final (amount, letGo, owed) in [
        (1000.0, 0.0, 0.0),
        (1100.0, 100.0, 0.0),
        (900.0, 0.0, 100.0),
        (1300.0, 250.0, -50.0),
      ]) {
        SharedPreferences.setMockInitialValues({});
        final p = await loaded();
        await add(p, lent, 1000, day: 1, name: 'Ravi');
        final id = await add(p, repaid, 1250, day: 2, name: 'Ravi');
        await p.settleShares('Ravi', extraOnly: true);
        await p.updateTransaction(rowOf(p, id).copyWith(amount: amount));
        expect(rowOf(p, id).letGo, letGo, reason: '$amount');
        expect(net(p, 'Ravi'), owed, reason: '$amount');
      }
    });

    test('comes back from JSON, CSV and a relaunch', () async {
      final p = await loaded();
      await add(p, repaid, 400, name: 'Ravi');
      await add(p, paidBack, 90, name: 'Meena');
      await p.settleShares('Ravi');
      await p.settleShares('Meena');
      final json =
          jsonDecode(jsonEncode(p.exportData())) as Map<String, dynamic>;
      final csv = BackupService.buildCsv(p);
      final again = await loaded();
      expect((net(again, 'Ravi'), net(again, 'Meena')), (0, 0));
      SharedPreferences.setMockInitialValues({});
      final fromJson = await loaded();
      await fromJson.importData(json, replace: false);
      expect((net(fromJson, 'Ravi'), net(fromJson, 'Meena')), (0, 0));
      SharedPreferences.setMockInitialValues({});
      final fromCsv = await loaded();
      await fromCsv.importTransactions(
        BackupService.txsFromCsv(csv),
        replace: false,
      );
      expect((net(fromCsv, 'Ravi'), net(fromCsv, 'Meena')), (0, 0));
    });

    testWidgets('survives an edit of the note, and the sheet says it', (
      tester,
    ) async {
      final p = await loaded();
      final id = await add(p, repaid, 400, name: 'Ravi');
      await p.settleShares('Ravi');
      await openSheet(tester, p, existing: rowOf(p, id));
      await tester.enterText(field('Note (optional)'), 'By hand');
      await save(tester);
      expect(rowOf(p, id).note, 'By hand');
      expect(rowOf(p, id).letGo, 400);
      await tester.pumpWidget(const SizedBox());
      await pumpApp(tester, p, const PeopleScreen());
      await tester.tap(find.text('Settled (1)'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Ravi'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('${fmtMoney(400)} extra settled'),
        findsOneWidget,
      );
    });
  });

  test(
    'recording a card bill never takes a debt as its bank payment',
    () async {
      for (final category in [lent, paidBack]) {
        SharedPreferences.setMockInitialValues({});
        final p = await loaded();
        final bank = await p.addAccount(name: 'Bank', type: AccountType.bank);
        final card = await p.addAccount(
          name: 'Card',
          type: AccountType.creditCard,
        );
        await p.setCardCycle(card, dueDay: 10);
        final id = await add(p, category, 500, day: 3, name: 'Ravi');
        await p.assignAccount(id, bank);
        final before = net(p, 'Ravi');
        final result = await p.recordCardPayment(
          accountId: card,
          amount: 500,
          paidOn: DateTime(2026, 9, 3, 12),
          due: DateTime(2026, 9, 10),
        );
        expect(result!.pairId, isNull, reason: category);
        expect(net(p, 'Ravi'), before);
        expect(before, 500);
      }
    },
  );

  group('merging a file whose Paid for Others was changed', () {
    Map<String, dynamic> file(
      TxType type, {
      bool transfer = false,
      List<Tx> rows = const [],
    }) => {
      'app': 'expense_tracker',
      'version': 41,
      'transactions': [for (final t in rows) t.toJson()],
      'builtinOverrides': [
        {
          'id': lent,
          'label': 'Treats',
          'type': type.name,
          'icon': 'cafe',
          'color': 0xFF112233,
          if (transfer) 'transfer': true,
        },
      ],
    };
    Tx theirs(String id, TxType type, {List<SplitShare> people = const []}) =>
        Tx(
          id: id,
          type: type,
          categoryId: lent,
          amount: 200,
          note: '',
          date: DateTime(2026, 9, 6),
          people: people,
          myShare: people.isEmpty ? null : 120,
        );

    for (final (type, transfer) in [
      (TxType.income, true),
      (TxType.income, false),
      (TxType.expense, false),
    ]) {
      test('keeps the money lent here, and takes the look only '
          '(${type.name}, transfer: $transfer)', () async {
        final p = await loaded();
        final id = await add(p, lent, 500, name: 'Arun');
        await p.importData(
          file(type, transfer: transfer, rows: [theirs('f1', type)]),
          replace: false,
        );
        final c = categoryById(lent);
        expect((c.label, c.color), ('Treats', const Color(0xFF112233)));
        expect((c.type, c.isTransfer), (TxType.expense, true));
        expect(rowOf(p, id).isLent, isTrue);
        expect(net(p, 'Arun'), 500);
        // The file's own row keeps its direction and amount.
        final f1 = rowOf(p, 'f1');
        expect((f1.type, f1.amount), (type, 200));
        expect(
          f1.categoryId,
          type == TxType.expense
              ? lent
              : transfer
              ? kTransferInCategoryId
              : 'other_income',
        );
        // A transfer in the file is still neither income nor spending.
        expect(
          p.incomeInMonth(sep),
          transfer || type != TxType.income ? 0 : 200,
        );
        expect(p.expenseInMonth(sep), 0);
      });
    }

    test('into a phone that made it money in: money out stays out, and money '
        'lent keeps its person', () async {
      final p = await loaded();
      setBuiltinOverrides({
        lent: TxCategory(
          id: lent,
          label: 'Mine',
          icon: Icons.flight,
          color: kNoCategoryColor,
          type: TxType.income,
        ),
      });
      final data = file(
        TxType.expense,
        rows: [
          theirs('f1', TxType.expense),
          Tx(
            id: 'f2',
            type: TxType.expense,
            categoryId: lent,
            amount: 500,
            note: '',
            date: DateTime(2026, 9, 7),
            people: const [SplitShare(name: 'Zoya', amount: 500)],
          ),
        ],
      )..remove('builtinOverrides');
      await p.importData(data, replace: false);
      expect(rowOf(p, 'f1').categoryId, kTransferOutCategoryId);
      expect(rowOf(p, 'f2').type, TxType.expense);
      expect(net(p, 'Zoya'), 500);
      expect(p.expenseInMonth(sep), 0);
      expect(p.incomeInMonth(sep), 0);
    });

    test('a split the file counts as spending keeps its people', () async {
      final p = await loaded();
      await add(p, lent, 500, name: 'Arun');
      await p.importData(
        file(
          TxType.expense,
          rows: [
            theirs(
              'f1',
              TxType.expense,
              people: const [SplitShare(name: 'Zoya', amount: 80)],
            ),
          ],
        ),
        replace: false,
      );
      expect(rowOf(p, 'f1').categoryId, 'other_expense');
      expect(net(p, 'Zoya'), 80);
      expect(p.expenseInMonth(sep), 120);
    });

    test('turns no row around, named or not', () async {
      final p = await loaded();
      final id = await add(p, lent, 60);
      await p.importData(file(TxType.income), replace: false);
      expect(rowOf(p, id).type, TxType.expense);
      expect(categoryById(lent).type, TxType.expense);
      expect(p.incomeInMonth(sep), 0);
    });

    test('with no row here to harm, takes the change whole', () async {
      final p = await loaded();
      await p.importData(
        file(TxType.income, rows: [theirs('f1', TxType.income)]),
        replace: false,
      );
      expect(categoryById(lent).type, TxType.income);
      expect(rowOf(p, 'f1').categoryId, lent);
    });
  });

  group('changing the category', () {
    /// [id] filed under [category] by the edit sheet.
    Future<void> bySheet(
      WidgetTester tester,
      FinanceProvider p,
      String id,
      String kind,
      String category,
    ) async {
      await openSheet(tester, p, existing: rowOf(p, id));
      if (kind.isNotEmpty) {
        await tester.tap(find.text(kind));
        await tester.pumpAndSettle();
      }
      await tapShown(tester, find.byIcon(Icons.arrow_drop_down).first);
      final label = categoryById(category).label;
      await tester.enterText(find.byType(TextField).last, label);
      await tester.pumpAndSettle();
      await tester.tap(find.textContaining(label).last);
      await tester.pumpAndSettle();
      await save(tester);
      await tester.pumpWidget(const SizedBox());
    }

    for (final (from, kind, to) in [
      (lent, 'Expense', 'shopping'),
      (lent, '', paidBack),
      (paidBack, 'Expense', 'shopping'),
      (paidBack, '', lent),
      (borrowed, 'Income', 'gift'),
      (borrowed, '', repaid),
      (repaid, '', borrowed),
    ]) {
      testWidgets('by selection does what the sheet does: $from to $to', (
        tester,
      ) async {
        final p = await loaded();
        final now = DateTime.now();
        final one = await add(p, from, 500, name: 'Arun', date: now);
        final two = await add(p, from, 500, name: 'Meena', date: now);
        await p.setCategoryForMany({one}, to);
        await bySheet(tester, p, two, kind, to);
        final a = rowOf(p, one);
        final b = rowOf(p, two);
        expect((a.categoryId, b.categoryId), (to, to));
        expect(a.person == null, b.person == null);
        expect((a.isLent, a.myShare), (b.isLent, b.myShare));
        expect(
          (p.expenseInMonth(now), p.incomeInMonth(now)),
          (to == 'shopping' ? 1000 : 0, to == 'gift' ? 1000 : 0),
        );
        if (a.person != null) {
          expect((a.person, b.person), ('Arun', 'Meena'));
          expect(net(p, 'Arun'), net(p, 'Meena'));
          expect(net(p, 'Arun').abs(), 500);
        } else {
          expect(p.peopleBalances, isEmpty);
        }
      });
    }

    Future<(FinanceProvider, String, String)> refunded() async {
      final p = await loaded();
      final now = DateTime.now();
      final bought = await add(p, 'shopping', 900, date: now, note: 'Lamp');
      final back = await add(p, 'other_income', 200, date: now, note: 'Back');
      expect(await p.linkRefund(back, bought), isTrue);
      return (p, bought, back);
    }

    test('a rule leaves a purchase with a refund where it is', () async {
      final p = await loaded();
      Tx sms(String id) => Tx(
        id: id,
        type: TxType.expense,
        categoryId: 'shopping',
        amount: 900,
        note: '',
        smsBody: 'Rs 900 paid to QWERTYCORP $id',
        date: DateTime(2026, 9, 1),
        source: TxSource.sms,
      );
      await p.importTransactions([sms('a'), sms('b')], replace: false);
      final back = await add(p, 'other_income', 200, day: 3);
      expect(await p.linkRefund(back, 'a'), isTrue);
      await p.addRule('qwertycorp', paidBack);
      expect(rowOf(p, 'a').categoryId, 'shopping');
      expect(rowOf(p, 'b').categoryId, paidBack);
      expect(p.incomeInMonth(sep), 0);
    });

    test('nor does deleting its category move it there', () async {
      for (final target in [paidBack, lent]) {
        SharedPreferences.setMockInitialValues({});
        final p = await loaded();
        final own = await p.addCategory(
          label: 'Lamps',
          type: TxType.expense,
          icon: Icons.flight,
          color: kNoCategoryColor,
        );
        final bought = await add(p, own, 900);
        final plain = await add(p, own, 60);
        final back = await add(p, 'other_income', 200, day: 3);
        expect(await p.linkRefund(back, bought), isTrue);
        await p.deleteCategory(own, moveTo: target);
        expect(rowOf(p, bought).categoryId, 'other_expense');
        expect(rowOf(p, plain).categoryId, target);
        expect(p.incomeInMonth(sep), 0);
        expect(p.expenseInMonth(sep), 700);
      }
    });

    testWidgets('a purchase with a refund can\'t become Paid back or money '
        'lent in the sheet', (tester) async {
      final (p, bought, back) = await refunded();
      for (final category in [paidBack, lent]) {
        await openSheet(tester, p, existing: rowOf(p, bought));
        await tester.tap(find.text('Transfer'));
        await tester.pumpAndSettle();
        await tapShown(tester, find.byIcon(Icons.arrow_drop_down).first);
        final label = categoryById(category).label;
        await tester.enterText(find.byType(TextField).last, label);
        await tester.pumpAndSettle();
        await tester.tap(find.textContaining(label).last);
        await tester.pumpAndSettle();
        await tester.enterText(field('To'), 'Ravi');
        await save(tester);
        expect(find.text(kRefundStopsPaidBack), findsOneWidget);
        expect(rowOf(p, bought).categoryId, 'shopping');
        await tester.pumpWidget(const SizedBox());
      }
      expect(p.isLinkedRefund(rowOf(p, back)), isTrue);
      expect(p.incomeInMonth(DateTime.now()), 0);
    });

    testWidgets('in Cockpit\'s Results does the same, with the same refusal', (
      tester,
    ) async {
      final (p, bought, _) = await refunded();
      final loan = await add(
        p,
        lent,
        500,
        name: 'Arun',
        date: DateTime.now(),
        note: 'Bus tickets',
      );
      await pumpApp(
        tester,
        p,
        const ClassifiersScreen(initialTab: kCockpitTabTransactions),
      );
      Future<void> move(String row, String category) async {
        await tester.tap(find.text(row));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField).last, category);
        await tester.pumpAndSettle();
        await tester.tap(find.text(category).last);
        await tester.pumpAndSettle();
      }

      await move('Bus tickets', 'Shopping');
      expect(rowOf(p, loan).categoryId, 'shopping');
      expect(rowOf(p, loan).myShare, isNull);
      expect(p.expenseInMonth(DateTime.now()), 700 + 500);
      await move('Lamp', 'Paid back');
      expect(rowOf(p, bought).categoryId, 'shopping');
      expect(find.text(kRefundStopsPaidBack), findsOneWidget);
    });

    testWidgets('nor by selection', (tester) async {
      final (p, bought, back) = await refunded();
      expect(await p.setCategoryForMany({bought}, paidBack), 0);
      await pumpApp(tester, p, const TransactionsScreen());
      await tester.longPress(find.text('Lamp'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Set category'));
      await tester.pumpAndSettle();
      final sheet = find.byType(BottomSheet);
      await tester.enterText(
        find.descendant(of: sheet, matching: find.byType(TextField)),
        'Paid back',
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(of: sheet, matching: find.text('Paid back')).last,
      );
      await tester.pumpAndSettle();
      expect(find.text(kRefundStopsPaidBack), findsOneWidget);
      expect(rowOf(p, bought).categoryId, 'shopping');
      expect(p.isLinkedRefund(rowOf(p, back)), isTrue);
    });
  });

  testWidgets('a category keeps a name the user already gave another', (
    tester,
  ) async {
    final p = await loaded();
    await p.addCategory(
      label: 'Borrowed',
      type: TxType.income,
      icon: Icons.flight,
      color: kNoCategoryColor,
    );
    await pumpApp(
      tester,
      p,
      Builder(
        builder: (context) => TextButton(
          onPressed: () =>
              showCategoryDialog(context, existing: categoryById(borrowed)),
          child: const Text('open'),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    const taken = 'A category with this name already exists';
    expect(find.text(taken), findsNothing);
    // A new name that is taken is still refused.
    await tester.enterText(find.byType(TextField).first, 'Paid back');
    await tester.pumpAndSettle();
    expect(find.text(taken), findsOneWidget);
    await tester.enterText(find.byType(TextField).first, 'Borrowed');
    await tester.pumpAndSettle();
    expect(find.text(taken), findsNothing);
  });

  group('the toast', () {
    testWidgets('after I lent and I borrowed says who and how much', (
      tester,
    ) async {
      final p = await loaded();
      await pumpApp(tester, p, const PeopleScreen());
      for (final (button, label, says) in [
        ('I lent', 'To', 'Added money lent to Arun · ₹500'),
        ('I borrowed', 'From', 'Added money borrowed from Arun · ₹500'),
      ]) {
        await tester.tap(find.text(button));
        await tester.pumpAndSettle();
        await tester.enterText(field('Amount'), '500');
        await tester.enterText(field(label), 'Arun');
        await save(tester);
        expect(find.text(says), findsOneWidget);
      }
    });

    testWidgets('after Pay back names who was saved, and claims no repayment '
        'that is not one', (tester) async {
      final p = await loaded();
      final now = DateTime.now();
      await add(p, borrowed, 400, name: 'Ravi', date: now);
      Future<void> payBack() async {
        await pumpApp(tester, p, const PeopleScreen());
        await tester.tap(find.text('Ravi'));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('person-record')));
        await tester.pumpAndSettle();
      }

      await payBack();
      await tester.enterText(field('To'), 'Kabir');
      await save(tester);
      expect(find.text('Recorded a repayment to Kabir'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());

      await payBack();
      await tester.tap(find.text('Expense'));
      await tester.pumpAndSettle();
      await save(tester);
      expect(find.textContaining('Recorded a repayment'), findsNothing);
      expect(
        find.text(
          'Added ${p.transactions.first.category.label} · ${fmtMoney(400)}',
        ),
        findsOneWidget,
      );
    });
  });
}
