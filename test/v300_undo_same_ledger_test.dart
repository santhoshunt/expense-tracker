import 'dart:convert';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:expense_tracker/look/payment_row.dart' show fileUnder;
import 'package:expense_tracker/models/account.dart';
import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/utils/dates.dart' show monthKey;

import 'v280_test_utils.dart' show alert, bank, dec, ledger, typed;

/// Undo leaves the ledger as it was before the action: the backup reads the
/// same and so does every figure. Invented rows only.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  /// The backup, and beside it what screens work out from the rows. The keys
  /// of an account and the records of deleted alerts are sets: their order is
  /// not compared (the records' only says which goes first past 5,000).
  Map<String, Object?> stateOf(FinanceProvider f) {
    final data = jsonDecode(jsonEncode(f.exportData())) as Map<String, dynamic>;
    for (final a in data['accounts'] as List) {
      ((a as Map)['keys'] as List).sort();
    }
    (data['discardedImports'] as List).sort();
    return {
      ...data,
      'balances': {for (final a in f.accounts) a.id: f.accountBalance(a)},
      'shown': [for (final t in f.transactions) t.id],
      'waiting': [for (final t in f.pendingTransactions) t.id],
      'texts': [for (final t in f.transactions) t.smsBody],
      'refunds': {
        for (final t in f.transactions)
          if (f.refundPurchaseOf(t) case final p?) t.id: p.id,
      },
      'net': [f.totalIncome, f.totalExpense, f.totalSavingsTransfers],
      'people': '${f.peopleBalances}',
    };
  }

  /// Which parts of [was] and [now] differ, with both sides.
  Map<String, Object?> differences(
    Map<String, Object?> was,
    Map<String, Object?> now,
  ) => {
    for (final k in {...was.keys, ...now.keys})
      if (jsonEncode(was[k]) != jsonEncode(now[k])) k: [was[k], now[k]],
  };

  Tx row(FinanceProvider f, String id) => [
    ...f.transactions,
    ...f.pendingTransactions,
  ].singleWhere((t) => t.id == id);

  /// An alert the phone read from another app's notification.
  Tx copyOf(String id, double amount, DateTime at) =>
      alert(id, amount, at, sender: 'Quill App', body: 'Paid $amount, $id');

  /// A ledger with ties, pairs, refunds, splits, reminders, hand-assigned
  /// rows and a wallet, a few of its rows deleted for good before.
  Future<FinanceProvider> random(Random r) async {
    String pick(List<String> of) => of[r.nextInt(of.length)];
    final n = 8 + r.nextInt(8);
    final rows = <Tx>[];
    final hand = <String>[];
    for (var i = 0; i < n; i++) {
      final id = 's$i';
      final type = r.nextInt(3) == 0 ? TxType.income : TxType.expense;
      // Few moments, so many rows share one.
      final at = dec(1 + r.nextInt(4), 10);
      final amount = 100.0 * (1 + r.nextInt(3));
      if (r.nextInt(4) == 0) {
        rows.add(typed(id, amount, at, type: type));
        hand.add(id);
        continue;
      }
      rows.add(
        alert(
          id,
          amount,
          at,
          type: type,
          key: pick(['HDFC:7351', 'HDFC:7351', 'PAYTM:wallet']),
          bal: r.nextInt(3) == 0 ? 5000.0 + r.nextInt(50) : null,
          arrival: r.nextBool(),
          pending: r.nextInt(6) == 0,
        ).copyWith(
          unseen: r.nextInt(4) == 0,
          tags: r.nextInt(3) == 0 ? ['Trip'] : null,
          walletCounted: r.nextInt(3) == 0,
          countIn: r.nextInt(5) == 0 ? DateTime(2026, 11) : null,
        ),
      );
    }
    for (var i = 0; i + 1 < rows.length; i++) {
      final (a, b) = (rows[i], rows[i + 1]);
      if (a.type == b.type || a.pairId != null || r.nextInt(3) > 0) continue;
      Tx leg(Tx t) => t.copyWith(
        pairId: 'pair_$i',
        // No leg of a pair sits on a wallet.
        acctKey: t.acctKey == 'PAYTM:wallet' ? 'HDFC:7351' : null,
        pending: false,
        categoryId: t.type == TxType.expense ? 'transfer_out' : 'transfer_in',
      );
      rows[i] = leg(a);
      rows[i + 1] = leg(b);
    }
    final buys = [
      for (final t in rows)
        if (t.type == TxType.expense) t.id,
    ];
    for (var i = 0; i < rows.length; i++) {
      if (rows[i].type == TxType.income && buys.isNotEmpty && r.nextBool()) {
        rows[i] = rows[i].copyWith(refundOf: pick(buys));
      }
    }
    // One bill's payments of three months, the newest first as a scan of
    // the inbox leaves them, or the oldest first. Two copies of one alert.
    final bills = [
      for (var m = 0; m < 3; m++)
        alert(
          'bill$m',
          499,
          DateTime(2026, 10 + m, 5, 9),
          pending: true,
          key: 'HDFC:7351',
        ),
    ];
    rows
      ..insertAll(r.nextInt(rows.length), r.nextBool() ? bills : bills.reversed)
      ..add(copyOf('copy1', 77, dec(6, 9)))
      ..insert(0, copyOf('copy2', 77, dec(6, 9)))
      ..add(copyOf('gone', 55, dec(6, 9)));
    final f = await ledger(
      rows,
      accounts: [
        bank(hand: hand),
        bank(
          id: 'w1',
          name: 'Purse',
          keys: {'PAYTM:wallet'},
          type: AccountType.wallet,
        ),
      ],
    );
    await f.addReminder(
      name: 'Net at home',
      dayOfMonth: 5,
      expectedAmount: 499,
      categoryId: 'bills',
    );
    await f.updateReminder(
      f.reminders.single.copyWith(createdOn: '2026-10-01'),
    );
    await f.confirmTransactions(['bill0', 'bill1', 'bill2']);
    // Deleted for good earlier, one of them alike to a row that stays.
    await f.deleteTransactions(['gone', if (r.nextBool()) 'copy1']);
    for (final t in f.transactions.toList()) {
      if (r.nextInt(5) == 0 && f.canSplit(t)) {
        final half = t.type == TxType.expense
            ? ['food', 'health']
            : ['salary', 'other_income'];
        await f.splitTransaction(t.id, [
          (categoryId: half[0], amount: t.amount - 40),
          (categoryId: half[1], amount: 40),
        ]);
      }
    }
    return f;
  }

  Set<String> some(Random r, FinanceProvider f, {bool waiting = false}) {
    final ids = [
      for (final t in [
        ...f.transactions,
        if (waiting) ...f.pendingTransactions,
      ])
        t.id,
    ]..shuffle(r);
    return ids.take(1 + r.nextInt(ids.length)).toSet();
  }

  test('one leg of a pair deleted among others is linked again', () async {
    final f = await ledger([
      alert(
        'out',
        900,
        dec(3, 10),
      ).copyWith(categoryId: 'transfer_out', pairId: 'pair_1'),
      alert(
        'in',
        900,
        dec(3, 11),
        type: TxType.income,
      ).copyWith(categoryId: 'transfer_in', pairId: 'pair_1'),
      alert('food', 90, dec(4, 11)),
    ]);
    final removed = await f.deleteTransactions(['food', 'out']);
    expect(removed, hasLength(2), reason: 'the toast counts these');
    expect(row(f, 'in').pairId, isNull);
    await f.restoreTransactions(removed);
    expect(f.pairPartnerOf(row(f, 'out'))?.id, 'in');
  });

  test('a leg linked elsewhere, or no longer a transfer, is left alone '
      'by the Undo', () async {
    Future<FinanceProvider> pair() => ledger([
      alert(
        'out',
        900,
        dec(3, 10),
      ).copyWith(categoryId: 'transfer_out', pairId: 'pair_1'),
      alert(
        'in',
        900,
        dec(3, 11),
        type: TxType.income,
      ).copyWith(categoryId: 'transfer_in', pairId: 'pair_1'),
      alert('other', 900, dec(3, 12)),
    ]);
    var f = await pair();
    var removed = await f.deleteTransactions(['out']);
    final again = await f.pairTransactions('other', 'in');
    await f.restoreTransactions(removed);
    expect(row(f, 'in').pairId, again);
    expect(row(f, 'other').pairId, again);
    expect(row(f, 'out').pairId, isNull);

    f = await pair();
    removed = await f.deleteTransactions(['out']);
    await f.updateTransaction(row(f, 'in').copyWith(categoryId: 'salary'));
    await f.restoreTransactions(removed);
    expect(row(f, 'in').categoryId, 'salary');
    expect(row(f, 'in').pairId, isNull);
    expect(row(f, 'out').pairId, isNull);
  });

  test('rows that share a moment keep their order, so the balance and the '
      'refund that counts do', () async {
    final f = await ledger(
      [
        alert('a', 100, dec(3, 10), bal: 4000, arrival: false),
        alert('b', 100, dec(3, 10), bal: 3900, arrival: false),
        typed('buy', 300, dec(2, 10)),
        typed(
          'back1',
          200,
          dec(4, 10),
          type: TxType.income,
        ).copyWith(refundOf: 'buy'),
        typed(
          'back2',
          200,
          dec(4, 10),
          type: TxType.income,
        ).copyWith(refundOf: 'buy'),
      ],
      accounts: [
        bank(hand: ['buy', 'back1', 'back2']),
      ],
    );
    expect(f.isLinkedRefund(row(f, 'back1')), isTrue);
    final before = stateOf(f);
    final removed = await f.deleteTransactions(['a', 'back1']);
    await f.restoreTransactions(removed);
    expect(differences(before, stateOf(f)), isEmpty);
    // The same for one row, through its own page.
    for (final id in ['a', 'back1']) {
      final tx = row(f, id);
      final partner = await f.deleteTransaction(id);
      await f.restoreEditedTransactions([tx, ?partner], reAddMissing: true);
      expect(differences(before, stateOf(f)), isEmpty, reason: id);
    }
  });

  test('a row added since the delete stays after the ones put back', () async {
    final f = await ledger([
      for (final id in ['a', 'b', 'c']) alert(id, 100, dec(3, 10)),
    ]);
    final removed = await f.deleteTransactions(['c', 'a']);
    final id = await f.addTransaction(
      type: TxType.expense,
      categoryId: 'food',
      amount: 5,
      note: '',
      date: dec(3, 10),
    );
    await f.restoreTransactions(removed);
    expect(
      [for (final t in f.exportData()['transactions'] as List) t['id']],
      ['a', 'b', 'c', id],
    );
  });

  test('a bill marked paid by a deleted payment is paid again, whatever the '
      'order of the rows', () async {
    for (final order in [
      [0, 1, 2],
      [2, 1, 0],
      [1, 2, 0],
    ]) {
      final f = await ledger([
        for (final m in order)
          alert('bill$m', 499, DateTime(2026, 10 + m, 5, 9), pending: true),
      ]);
      await f.addReminder(
        name: 'Net at home',
        dayOfMonth: 5,
        expectedAmount: 499,
        categoryId: 'bills',
      );
      final mark = f.reminders.single;
      await f.updateReminder(mark.copyWith(createdOn: '2026-10-01'));
      await f.confirmTransactions(['bill0', 'bill1', 'bill2']);
      expect(f.reminders.single.lastPaidMonth, '2026-12');
      final removed = await f.deleteTransactions(['bill1', 'bill2']);
      expect(
        f.reminders.single.lastPaidMonth,
        monthKey(DateTime(2026, 10)),
        reason: 'stored $order: both payments are gone',
      );
      await f.restoreTransactions(removed);
      expect(f.reminders.single.lastPaidMonth, '2026-12', reason: '$order');
    }
  });

  test('an alert deleted before stays forgotten when one just like it is '
      'deleted and put back', () async {
    final f = await ledger([
      copyOf('copy1', 77, dec(6, 9)),
      copyOf('copy2', 77, dec(6, 9)),
    ]);
    await f.deleteTransactions(['copy1']);
    final before = f.exportData()['discardedImports'] as List;
    final removed = await f.deleteTransactions(['copy2']);
    await f.restoreTransactions(removed);
    expect(
      f.exportData()['discardedImports'],
      unorderedEquals(before),
      reason: 'a rescan must not bring copy1 back',
    );
  });

  group('over random ledgers', () {
    Future<void> each(
      String what,
      Future<void> Function(Random r, FinanceProvider f) act, {
      int runs = 400,
    }) async {
      final found = <String, int>{};
      Object? first;
      for (var k = 0; k < runs; k++) {
        final r = Random(3000 + k);
        final f = await random(r);
        final before = stateOf(f);
        await act(r, f);
        final diff = differences(before, stateOf(f));
        for (final d in diff.keys) {
          found[d] = (found[d] ?? 0) + 1;
        }
        if (diff.isNotEmpty) first ??= 'ledger $k: $diff';
      }
      expect(found, isEmpty, reason: '$what, $first');
    }

    test('the Undo of a bulk delete', () async {
      await each('bulk delete', (r, f) async {
        final removed = await f.deleteTransactions(some(r, f, waiting: true));
        await f.restoreTransactions(removed);
      });
    });

    test('the Undo of Discard all', () async {
      await each('discard all', (r, f) async {
        final removed = await f.discardAllPending();
        await f.restoreTransactions(removed);
      });
    });

    test('the Undo of one delete, from its page and from review', () async {
      await each('single delete', (r, f) async {
        final id = some(r, f, waiting: true).first;
        final tx = row(f, id);
        if (tx.splitId != null) {
          final removed = await f.deleteTransactions([
            for (final p in f.splitPartsOf(tx)) p.id,
          ]);
          return f.restoreTransactions(removed);
        }
        final partner = await f.deleteTransaction(id);
        if (tx.pending) return f.restoreTransaction(tx);
        await f.restoreEditedTransactions([tx, ?partner], reAddMissing: true);
      });
    });

    testWidgets('the Undo of a bulk category change', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: SizedBox())),
      );
      final context = tester.element(find.byType(SizedBox).first);
      await tester.runAsync(
        () => each('category', (r, f) async {
          final to = [
            'food',
            'salary',
            'transfer_out',
            'transfer_in',
            kPaidBackCategoryId,
            kBorrowedCategoryId,
          ][r.nextInt(6)];
          final moved = await fileUnder(context, f, some(r, f), to);
          if (moved != null) await f.restoreEditedTransactions(moved.before);
        }),
      );
    });

    test('the Undo of bulk tags, Count in and date', () async {
      await each('tags', (r, f) async {
        final before = await f.setTagsForMany(
          some(r, f),
          add: {'Home'},
          remove: {'Trip'},
        );
        await f.restoreEditedTransactions(before);
      });
      await each('count in', (r, f) async {
        final ids = some(r, f);
        final before = f.withSplitSiblings(ids);
        await f.setCountInForMany(ids, DateTime(2027));
        await f.restoreEditedTransactions(before);
      });
      await each('date', (r, f) async {
        final ids = some(r, f);
        final before = f.withSplitSiblings(ids);
        await f.setDateTimeForMany(ids, dec(9, 9));
        await f.restoreEditedTransactions(before);
      });
    });

    test('the Undo of Count as spending', () async {
      await each('counted', (r, f) async {
        final tx = row(f, some(r, f).first);
        await f.updateTransaction(
          tx.copyWith(walletCounted: !tx.walletCounted),
        );
        await f.restoreEditedTransactions([tx]);
      });
    });
  });
}
