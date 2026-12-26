import 'dart:math';

import 'package:flutter_test/flutter_test.dart';

import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';

import 'v280_test_utils.dart' show alert, dec, ledger;

/// "Would change" against the save where one payment's move hangs on another
/// row: a purchase with a refund is kept out of Paid back, and the save
/// itself can break or make that link, by moving the refund, dropping it or
/// parting a transfer pair. Invented rows only.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const out = [
    kPaidBackCategoryId,
    kPaidBackCategoryId,
    'food',
    'transfer_out',
    'savings_out',
  ];
  const into = [
    kBorrowedCategoryId,
    kRepaidToMeCategoryId,
    'salary',
    'transfer_in',
  ];
  const words = ['zephyr', 'mossy', 'plover', 'lantern'];

  String facts(Tx t) =>
      '${t.categoryId}|${t.categoryGuessed}|${t.payee}|${t.tags.join(',')}';
  Map<String, Tx> rowsOf(FinanceProvider f) => {
    for (final t in [...f.transactions, ...f.pendingTransactions]) t.id: t,
  };

  /// Saves [rule], then [twin], as the rule page does.
  Future<void> save(
    FinanceProvider f,
    ClassifierRule rule,
    ClassifierRule? twin, {
    void Function()? between,
  }) async {
    await f.addRule(
      rule.pattern,
      rule.categoryId,
      payee: rule.payee,
      tags: rule.tags,
    );
    if (twin == null) return;
    between?.call();
    await f.addRule(
      twin.pattern,
      twin.categoryId,
      payee: twin.payee,
      tags: twin.tags,
    );
  }

  Map<String, String> changes(Map<String, Tx> before, Map<String, Tx> after) =>
      {
        for (final MapEntry(:key, value: was) in before.entries)
          if (after[key] case final now? when facts(now) != facts(was))
            key: facts(now),
      };

  test('a pair the first rule parts keeps its purchase out of Paid back, as '
      'the save does', () async {
    // The purchase is one leg of a transfer, so its refund does not count
    // yet. The rule moves the other leg, which parts the pair: from then on
    // the refund counts, and the second rule may not move the purchase.
    final f = await ledger([
      alert(
        'buy',
        900,
        dec(3, 10),
        body: 'Rs.900 at zephyr lane',
      ).copyWith(categoryId: 'transfer_out', pairId: 'pair_1'),
      alert(
        'leg',
        900,
        dec(3, 11),
        type: TxType.income,
        body: 'Rs.900 from zephyr lane',
      ).copyWith(categoryId: 'transfer_in', pairId: 'pair_1'),
      alert(
        'back',
        200,
        dec(5, 10),
        type: TxType.income,
        body: 'Rs.200 from mossy hall',
      ).copyWith(refundOf: 'buy'),
    ]);
    const rule = ClassifierRule(
      id: 'dry',
      pattern: 'zephyr',
      categoryId: 'salary',
    );
    const twin = ClassifierRule(
      id: 'dry_twin',
      pattern: 'zephyr',
      categoryId: kPaidBackCategoryId,
    );
    final told = (await f.ruleOutcome(rule, twin: twin, wanted: () => true))!;
    final before = rowsOf(f);
    await save(f, rule, twin);
    final after = rowsOf(f);
    expect(after['buy']!.categoryId, 'transfer_out');
    expect({
      for (final c in told.changed) c.was.id: facts(c.now),
    }, changes(before, after));
  });

  test('is what the save does with refunds, pairs and money between people, '
      'over random ledgers', () async {
    final r = Random(300);
    String pick(List<String> of) => of[r.nextInt(of.length)];
    var links = 0;
    var kept = 0;
    var dropped = 0;
    var twins = 0;
    for (var k = 0; k < 4000; k++) {
      var pairs = 0;
      final n = 5 + r.nextInt(8);
      final types = [
        for (var i = 0; i < n; i++)
          r.nextInt(5) < 2 ? TxType.income : TxType.expense,
      ];
      final rows = [
        for (final (i, type) in types.indexed)
          alert(
            's$i',
            type == TxType.income ? 100 : 100.0 * (1 + r.nextInt(4)),
            dec(1 + r.nextInt(6), 10),
            type: type,
            pending: r.nextInt(8) == 0,
            body: 'Rs.${100 + i} at ${pick(words)} ${pick(words)}',
          ).copyWith(
            unseen: r.nextInt(4) == 0,
            userCategorized: r.nextInt(8) == 0,
            categoryId: r.nextInt(5) == 0
                ? pick(type == TxType.income ? into.sublist(2) : out.sublist(2))
                : null,
            tags: r.nextInt(5) == 0 ? ['Own'] : null,
          ),
      ];
      final buys = [
        for (final t in rows)
          if (t.type == TxType.expense) t.id,
      ];
      for (var i = 0; i < rows.length; i++) {
        if (rows[i].type == TxType.income &&
            buys.isNotEmpty &&
            r.nextInt(3) > 0) {
          rows[i] = rows[i].copyWith(refundOf: pick(buys));
        }
      }
      // Some purchases are a transfer pair's leg.
      for (var i = 0; i + 1 < rows.length; i++) {
        final (a, b) = (rows[i], rows[i + 1]);
        if (a.type == b.type || r.nextInt(3) > 0) continue;
        if (a.pairId != null || b.pairId != null) continue;
        Tx leg(Tx t) => t.copyWith(
          pairId: 'pair_$i',
          pending: false,
          categoryId: t.type == TxType.expense ? 'transfer_out' : 'transfer_in',
        );
        rows[i] = leg(a);
        rows[i + 1] = leg(b);
        pairs++;
      }
      final f = await ledger(rows);
      for (var i = 0; i < r.nextInt(3); i++) {
        await f.addRule(
          pick(words),
          r.nextInt(5) == 0 ? kSpamCategoryId : pick(r.nextBool() ? out : into),
          tags: r.nextInt(3) == 0 ? ['Tag ${r.nextInt(2)}'] : const [],
        );
      }
      // The one sorted first: the page saves the picked direction, then the
      // other one.
      final outFirst = r.nextBool();
      final pattern = [pick(words), if (r.nextBool()) pick(words)].join(' | ');
      ClassifierRule draft(String id, String category) => ClassifierRule(
        id: id,
        pattern: pattern,
        categoryId: category,
        tags: r.nextInt(3) == 0 ? ['Tag ${r.nextInt(2)}'] : const [],
      );
      final spam = r.nextInt(10) == 0;
      final rule = draft(
        'dry',
        spam ? kSpamCategoryId : pick(outFirst ? out : into),
      );
      final twin = !spam && r.nextInt(3) > 0
          ? draft('dry_twin', pick(outFirst ? into : out))
          : null;

      final told = (await f.ruleOutcome(rule, twin: twin, wanted: () => true))!;
      final before = rowsOf(f);
      links += before.values.where(f.isLinkedRefund).length;
      // The save must not hang on what a screen asked for before it: every
      // other time the figures are read between the two writes, as a frame
      // does, and the first write finds none worked out.
      final read = r.nextBool();
      if (r.nextBool()) f.notifyListeners();
      void ask() => before.values.forEach(f.refundedFor);
      if (read) ask();
      await save(f, rule, twin, between: read ? ask : null);
      final after = rowsOf(f);

      final why =
          'ledger $k: ${rule.pattern} to ${rule.categoryId}, '
          'twin ${twin?.categoryId}, $pairs pairs';
      expect(
        {for (final c in told.changed) c.was.id: facts(c.now)},
        changes(before, after),
        reason: why,
      );
      expect(told.dropped, before.length - after.length, reason: why);
      kept += told.changed
          .where((c) => c.now.categoryId == c.was.categoryId)
          .length;
      dropped += told.dropped;
      if (twin != null) twins++;
    }
    for (final n in [links, kept, dropped, twins]) {
      expect(n, greaterThan(100));
    }
  }, timeout: const Timeout(Duration(minutes: 5)));

  test(
    'the first rule that matches wins, whatever its words look like',
    () async {
      final r = Random(17);
      // Few letters, so words sit inside each other, meet word edges and share
      // beginnings; short ones, digits, signs, capitals and other scripts too.
      const bits = ['a', 'b', 'ab', 'AB', '1', '12', ' ', '-', '&', 'é', 'அ'];
      String text(int n) =>
          [for (var i = 0; i < n; i++) bits[r.nextInt(bits.length)]].join();
      var none = 0;
      var won = 0;
      for (var k = 0; k < 300; k++) {
        final rows = [
          for (var i = 0; i < 12; i++)
            alert(
              's$i',
              10.0 + i,
              dec(1 + i, 10),
              type: r.nextBool() ? TxType.income : TxType.expense,
              body: 'x${text(1 + r.nextInt(14))}',
            ),
        ];
        final f = await ledger(rows);
        await f.restoreRules([
          for (var i = 0; i < 8; i++)
            ClassifierRule(
              id: 'r$i',
              pattern: [
                for (var j = 0; j <= r.nextInt(3); j++) text(1 + r.nextInt(4)),
              ].join(' | '),
              categoryId: r.nextBool() ? 'food' : 'salary',
            ),
        ], reapply: false);
        final wins = <String, int>{};
        for (final t in rows) {
          final rule = f.rules
              .where(
                (x) =>
                    x.matches(t.smsBody) &&
                    categoryById(x.categoryId).type == t.type,
              )
              .firstOrNull;
          rule == null ? none++ : won++;
          if (rule != null) wins[rule.id] = (wins[rule.id] ?? 0) + 1;
        }
        expect(
          {
            for (final MapEntry(:key, :value) in f.ruleUses.entries)
              key: value.count,
          },
          wins,
          reason: 'ledger $k',
        );
      }
      expect(none, greaterThan(200));
      expect(won, greaterThan(200));
    },
  );
}
