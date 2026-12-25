import 'dart:math';

import 'package:flutter_test/flutter_test.dart';

import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';

import 'v280_test_utils.dart' show alert, dec, ledger;

/// What the rule editor says a save would change, against what the save then
/// does: [FinanceProvider.ruleOutcome].
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const out = ['food', 'entertainment', 'health', 'savings_out'];
  const into = ['salary', 'other_income'];
  // Two of them belong to built-in rules, which a save applies as well.
  const words = ['zephyr', 'mossy', 'hall', 'lane', 'plover', 'airtel', 'jio'];

  String facts(Tx t) =>
      '${t.categoryId}|${t.categoryGuessed}|${t.payee}|${t.tags.join(',')}';
  Map<String, Tx> rowsOf(FinanceProvider f) => {
    for (final t in [...f.transactions, ...f.pendingTransactions]) t.id: t,
  };

  test('is what the save does, row for row, over random saves', () async {
    final r = Random(21);
    String pick(List<String> of) => of[r.nextInt(of.length)];
    var moved = 0;
    var byOthers = 0;
    var dropped = 0;
    var pairs = 0;
    for (var k = 0; k < 500; k++) {
      final f = await ledger([
        for (var i = 0; i < 4 + r.nextInt(10); i++)
          alert(
            's$i',
            100.0 + i,
            dec(1 + i, 10),
            type: r.nextInt(3) == 0 ? TxType.income : TxType.expense,
            pending: r.nextInt(4) == 0,
            body: 'Rs.${100 + i} at ${pick(words)} ${pick(words)}',
          ).copyWith(
            userCategorized: r.nextInt(6) == 0,
            categoryGuessed: r.nextInt(5) == 0,
            unseen: r.nextInt(5) == 0,
            tags: r.nextInt(4) == 0 ? ['Own'] : const [],
            payee: r.nextInt(5) == 0 ? 'Typed' : '',
          ),
      ]);
      String payee() => r.nextInt(3) == 0 ? 'Payee ${r.nextInt(3)}' : '';
      List<String> tags() =>
          r.nextInt(3) == 0 ? ['Tag ${r.nextInt(3)}'] : const [];
      for (var i = 0; i < r.nextInt(5); i++) {
        await f.addRule(
          pick(words),
          r.nextInt(6) == 0 ? kSpamCategoryId : pick(r.nextBool() ? out : into),
          payee: payee(),
          tags: tags(),
        );
      }
      final own = f.rules.where((x) => !x.isBuiltIn).toList();
      final old = own.isNotEmpty && r.nextBool() ? pick2(own, r) : null;
      final pattern = [pick(words), if (r.nextBool()) pick(words)].join(' | ');
      final spam = r.nextInt(8) == 0;
      final more = tags();
      ClassifierRule draft(String id, String category) => ClassifierRule(
        id: id,
        pattern: pattern,
        categoryId: category,
        payee: spam ? '' : payee(),
        tags: spam ? const [] : more,
      );
      final rule = draft(old?.id ?? 'dry', spam ? kSpamCategoryId : pick(out));
      final others = own.where((x) => x.id != old?.id).toList();
      final oldTwin = others.isNotEmpty && r.nextInt(3) == 0
          ? pick2(others, r)
          : null;
      final twin = !spam && r.nextInt(3) == 0
          ? draft(oldTwin?.id ?? 'dry_twin', pick(into))
          : null;

      final told = (await f.ruleOutcome(
        rule,
        replacingRuleId: old?.id,
        twin: twin,
        replacingTwinId: twin == null ? null : oldTwin?.id,
        wanted: () => true,
      ))!;

      final before = rowsOf(f);
      Future<void> write(ClassifierRule x, ClassifierRule? replaces) =>
          replaces == null
          ? f.addRule(x.pattern, x.categoryId, payee: x.payee, tags: x.tags)
          : f.updateRule(x);
      await write(rule, old);
      if (twin != null) await write(twin, oldTwin);
      final after = rowsOf(f);

      final why = 'save $k: ${rule.pattern} to ${rule.categoryId}, twin $twin';
      expect(
        {for (final c in told.changed) c.was.id: facts(c.now)},
        {
          for (final MapEntry(:key, value: was) in before.entries)
            if (after[key] case final now? when facts(now) != facts(was))
              key: facts(now),
        },
        reason: why,
      );
      expect(told.dropped, before.length - after.length, reason: why);
      expect(told.byOthers, lessThanOrEqualTo(told.changed.length));
      final dates = [for (final c in told.changed) c.was.date];
      expect(dates, [...dates]..sort((a, b) => b.compareTo(a)), reason: why);
      moved += told.changed.length;
      byOthers += told.byOthers;
      dropped += told.dropped;
      if (twin != null) pairs++;
    }
    // Every kind came up, or the test says nothing.
    for (final n in [moved - byOthers, byOthers, dropped, pairs]) {
      expect(n, greaterThan(20));
    }
  });

  test('works through a long ledger in slices, and stops when asked', () async {
    final f = await ledger([
      for (var i = 0; i < 1000; i++)
        alert('s$i', 10.0 + i, dec(1, 0, i), body: 'Rs.$i at zephyr hall'),
    ]);
    const rule = ClassifierRule(
      id: 'dry',
      pattern: 'zephyr',
      categoryId: 'food',
    );
    var turns = 0;
    var counting = true;
    void turn() {
      if (!counting) return;
      turns++;
      Future<void>.delayed(Duration.zero, turn);
    }

    Future<void>.delayed(Duration.zero, turn);
    final told = await f.ruleOutcome(rule, wanted: () => true);
    counting = false;
    expect(told!.changed, hasLength(1000));
    expect(turns, greaterThan(5), reason: 'the page gets its turns');

    var asked = 0;
    expect(await f.ruleOutcome(rule, wanted: () => ++asked < 3), isNull);
    expect(asked, 3);
  });
}

T pick2<T>(List<T> of, Random r) => of[r.nextInt(of.length)];
