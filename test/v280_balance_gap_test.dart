import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:expense_tracker/models/account.dart';
import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/providers/settings_provider.dart';
import 'package:expense_tracker/services/balance_gap.dart';
import 'package:expense_tracker/services/sms_parser.dart';

import 'v280_test_utils.dart';

/// v2.8.0's missing payment check over the ledger: what it reports, and
/// every case where it stays silent because the bank's figures can be
/// explained some other way. A false gap is worse than a missed one.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => FinanceProvider.figuresClock = () => noon);
  tearDown(() => FinanceProvider.figuresClock = DateTime.now);

  /// Each gap as "from-to:rupees", money in with a minus.
  List<String> found(FinanceProvider p) => [
    for (final g in p.balanceGaps())
      '${g.from.id}-${g.to.id}:${g.isOut ? '' : '-'}${g.amount}',
  ];

  Future<List<String>> gapsOf(List<Tx> txs, {List<Account>? accounts}) async =>
      found(await ledger(txs, accounts: accounts));

  group('reports', () {
    test('nothing when the payments add up', () async {
      expect(
        await gapsOf([
          alert('a', 500, dec(18, 10), bal: 9500),
          alert('b', 100, dec(19, 18), bal: 9400),
          alert('c', 2000, dec(19, 20), bal: 11400, type: TxType.income),
        ]),
        isEmpty,
      );
    });

    test('money out that is missing, dated midway', () async {
      final g = (await ledger(shortBy340())).balanceGaps().single;
      expect(g.accountId, 'b1');
      expect(g.isOut, isTrue);
      expect(g.amount, 340);
      expect((g.start, g.end), (dec(18, 10), dec(19, 18)));
      expect(g.addAt, dec(19, 2));
    });

    test('money in that is missing', () async {
      expect(
        await gapsOf([
          alert('a', 500, dec(18, 10), bal: 9500),
          alert('b', 100, dec(19, 18), bal: 9650),
        ]),
        ['a-b:-250.0'],
      );
    });

    test('a payment deleted from the ledger', () async {
      final p = await ledger([
        alert('a', 500, dec(18, 10), bal: 9500),
        alert('m', 340, dec(18, 20), bal: 9160),
        alert('b', 100, dec(19, 18), bal: 9060),
      ]);
      expect(found(p), isEmpty);
      await p.deleteTransaction('m');
      expect(found(p), ['a-b:340.0']);
    });

    test('a payment whose amount was changed, not one entered twice', () async {
      final p = await ledger(
        [
          alert('a', 500, dec(18, 10), bal: 9500),
          alert('m', 340, dec(18, 20), bal: 9160),
          typed('twice', 340, dec(18, 20, 5)),
        ],
        accounts: [
          bank(hand: ['twice']),
        ],
      );
      expect(found(p), isEmpty);
      final m = p.transactions.firstWhere((t) => t.id == 'm');
      await p.updateTransaction(m.copyWith(amount: 300));
      expect(found(p), ['a-m:40.0']);
    });

    test('the newest first, each on its own', () async {
      expect(
        await gapsOf([
          ...shortBy340(),
          alert('c', 10, dec(19, 21), bal: 9050),
          alert('d', 10, dec(20, 8), bal: 8965),
        ]),
        ['c-d:75.0', 'a-b:340.0'],
      );
    });

    test('nothing under a rupee, but a rupee', () async {
      Future<List<String>> off(double by) => gapsOf([
        alert('a', 500, dec(18, 10), bal: 9500),
        alert('b', 100, dec(19, 18), bal: 9400 - by),
      ]);
      expect(await off(0.99), isEmpty);
      expect(await off(1), ['a-b:1.0']);
    });
  });

  group('what counts between two alerts', () {
    test('rows with no balance of their own, hand-entered ones too', () async {
      final rows = [
        alert('a', 500, dec(18, 10), bal: 9500),
        alert('quiet', 200, dec(18, 12)),
        typed('hand', 60, dec(18, 13)),
        alert('b', 100, dec(19, 18), bal: 8800),
      ];
      expect(
        await gapsOf(
          rows,
          accounts: [
            bank(hand: ['hand']),
          ],
        ),
        ['a-b:340.0'],
      );
    });

    test('a category split once, at its total, on either alert', () async {
      final p = await ledger([
        alert('p', 500, dec(17, 10), bal: 10000),
        alert('a', 500, dec(18, 10), bal: 9500),
        alert('b', 100, dec(19, 18), bal: 9400),
      ]);
      for (final id in ['a', 'b']) {
        final whole = p.transactions.firstWhere((t) => t.id == id).amount;
        await p.splitTransaction(id, [
          (categoryId: 'food', amount: 30),
          (categoryId: 'shopping', amount: whole - 30),
        ]);
      }
      expect(found(p), isEmpty);

      final q = await ledger(shortBy340());
      await q.splitTransaction('b', [
        (categoryId: 'food', amount: 40),
        (categoryId: 'shopping', amount: 60),
      ]);
      expect(found(q), ['a-b:340.0']);
    });

    test('a group split at the whole bill, its share settled, and cash from '
        'an ATM once', () async {
      final p = await ledger([
        alert('a', 500, dec(18, 10), bal: 9500),
        alert('bill', 900, dec(18, 13), bal: 8600),
        alert('atm', 2000, dec(18, 16), body: 'Rs.2000 withdrawn at ATM'),
        alert('b', 100, dec(19, 18), bal: 6500),
      ]);
      Tx row(String id) => p.transactions.firstWhere((t) => t.id == id);
      await p.updateTransaction(
        row('bill').copyWith(
          myShare: 300,
          people: const [SplitShare(name: 'Asha', amount: 600)],
        ),
      );
      expect(found(p), isEmpty);
      await p.settleShares('Asha');
      expect(found(p), isEmpty);
      expect(await p.moveToCash('atm'), isNotNull);
      expect(found(p), isEmpty);
    });

    test('a linked debit card\'s rows, whose alert states the bank\'s '
        'balance', () async {
      final accounts = [
        bank(),
        bank(
          id: 'c1',
          name: 'Quill Debit',
          keys: {'HDFC:2468'},
          type: AccountType.debitCard,
          drawsFrom: 'b1',
        ),
      ];
      expect(
        await gapsOf([
          alert('a', 500, dec(18, 10), bal: 9500),
          alert('card', 100, dec(18, 18), key: 'HDFC:2468', bal: 9400),
          alert('b', 100, dec(19, 18), bal: 9060),
        ], accounts: accounts),
        ['card-b:240.0'],
      );
    });

    test('a notification copy, an old import and a moved alert only move the '
        'balance: their own figure is not trusted', () async {
      final p = await ledger([
        alert('a', 500, dec(18, 10), bal: 9500),
        alert('note', 100, dec(18, 11), bal: 94, sender: 'Quill Bank'),
        alert('old', 100, dec(18, 12), bal: 1, arrival: false),
        alert('b', 100, dec(19, 18), bal: 9200),
      ]);
      expect(found(p), isEmpty);
      expect(
        await gapsOf(
          [
            alert('a', 500, dec(18, 10), bal: 9500),
            alert('moved', 100, dec(18, 11), bal: 1, key: 'manual:moved'),
            alert('b', 100, dec(19, 18), bal: 9300),
          ],
          accounts: [
            bank(hand: ['moved']),
          ],
        ),
        isEmpty,
      );
    });
  });

  group('which accounts', () {
    test('only open banks with the check on', () async {
      for (final a in [
        bank(type: AccountType.creditCard),
        bank(type: AccountType.debitCard),
        bank(type: AccountType.savings),
        bank(closedAt: dec(20, 9)),
        bank(gapCheckOff: true),
      ]) {
        expect(
          await gapsOf(shortBy340(), accounts: [a]),
          isEmpty,
          reason: '${a.type.name} ${a.isClosed} ${a.gapCheckOff}',
        );
      }
    });

    test('the switch works at once, both ways', () async {
      final p = await ledger(shortBy340());
      await p.setGapCheck('b1', on: false);
      expect(found(p), isEmpty);
      await p.setGapCheck('b1', on: true);
      expect(found(p), ['a-b:340.0']);
    });

    test('silent when rows did not load; an unreadable account or anything '
        'else that failed stops nothing', () async {
      final rows = [for (final t in shortBy340()) t.toJson()];
      for (final (warning, prefs, gaps) in [
        (
          'some transactions',
          {
            'transactions_v1': jsonEncode([...rows, 7]),
          },
          0,
        ),
        (
          'some accounts',
          {
            'accounts_v1': jsonEncode([bank().toJson(), aside]),
          },
          1,
        ),
        ('rules', {'classifier_rules_v1': '{broken'}, 1),
      ]) {
        final p = await ledger(shortBy340(), prefs: prefs);
        expect(p.loadWarnings, [warning]);
        expect(found(p), hasLength(gaps), reason: warning);
      }
    });

    test('one number under two masks is one; a mask that ends two numbers is '
        'neither\'s', () async {
      Future<List<String>> masked(Set<String> keys, double bal) => gapsOf(
        [
          for (final k in keys.skip(2)) alert('o', 10, dec(17, 9), key: k),
          alert('a', 500, dec(18, 10), bal: 9500),
          alert('b', 100, dec(19, 18), key: 'HDFC:351', bal: bal),
        ],
        accounts: [bank(keys: keys)],
      );
      const two = {quill, 'HDFC:351'};
      expect(await masked(two, 9060), ['a-b:340.0']);
      expect(await masked(two, 9400), isEmpty);
      expect(await masked({...two, 'HDFC:9351'}, 9060), isEmpty);
    });

    test('two numbers on one account: each checked on its own, silent when '
        'the other\'s payments fall between', () async {
      const second = 'HDFC:8642';
      final both = [
        bank(keys: {quill, second}),
      ];
      expect(
        await gapsOf([
          alert('x', 10, dec(17, 9), key: second, bal: 700),
          ...shortBy340(),
        ], accounts: both),
        ['a-b:340.0'],
      );
      // 7351 alone is short by 340; with 8642's payment it adds up.
      expect(
        await gapsOf([
          ...shortBy340(),
          alert('y', 340, dec(18, 15), key: second),
        ], accounts: both),
        isEmpty,
      );
      // It adds up neither way, but whose money moved is not known.
      expect(
        await gapsOf([
          ...shortBy340(),
          alert('y', 25, dec(18, 15), key: second),
        ], accounts: both),
        isEmpty,
      );
      // Two real accounts merged: their balances are never compared.
      expect(
        await gapsOf([
          alert('a', 500, dec(18, 10), bal: 9500),
          alert('x', 10, dec(18, 11), key: second, bal: 700),
          alert('b', 100, dec(18, 12), bal: 9400),
          alert('z', 10, dec(18, 13), key: second, bal: 690),
        ], accounts: both),
        isEmpty,
      );
    });
  });

  group('silent when', () {
    test('the dates explain it: alerts that arrived out of order', () async {
      // Paid 10:00 then 10:05, the second alert arriving first.
      expect(
        await gapsOf([
          alert('p', 500, dec(18, 9), bal: 10000),
          alert('b', 50, dec(18, 10, 5), date: dec(18, 10, 5), bal: 9850),
          alert('a', 100, dec(18, 10, 20), date: dec(18, 10), bal: 9900),
        ]),
        isEmpty,
      );
    });

    test('a payment with no balance arrives after the alert that counts it, '
        'before and after the next alert', () async {
      final rows = [
        alert('a', 500, dec(18, 10), bal: 9500),
        alert('b', 100, dec(18, 11), bal: 9200),
        alert('late', 200, dec(18, 12), date: dec(18, 10, 30)),
      ];
      expect(await gapsOf(rows), isEmpty);
      expect(
        await gapsOf([...rows, alert('c', 10, dec(19, 9), bal: 9190)]),
        isEmpty,
      );
    });

    test('two alerts of one minute arrive swapped, with or without a later '
        'one', () async {
      final at = dec(18, 10);
      final rows = [
        alert('p', 500, dec(18, 9), bal: 10000),
        alert('b', 50, at.add(const Duration(seconds: 2)), date: at, bal: 9850),
        alert(
          'a',
          100,
          at.add(const Duration(seconds: 9)),
          date: at,
          bal: 9900,
        ),
      ];
      expect(await gapsOf(rows), isEmpty);
      expect(
        await gapsOf([...rows, alert('c', 10, dec(19, 9), bal: 9840)]),
        isEmpty,
      );
    });

    // The text gives a date and no clock time, so the date is no help.
    DateTime sec(int s) => dec(18, 11).add(Duration(seconds: s));

    test('a burst arrives out of order: two or three alerts, the ledger\'s '
        'first ones too', () async {
      final p = alert('p', 500, dec(18, 9), bal: 10000);
      const sent = {
        'a': (100.0, 9900.0),
        'b': (50.0, 9850.0),
        'c': (20.0, 9830.0),
      };
      for (final ids in ['ba', 'cba', 'bac', 'cab', 'acb', 'bca']) {
        final rows = [
          for (final (i, id) in ids.split('').indexed)
            alert(id, sent[id]!.$1, sec(7 * i), bal: sent[id]!.$2),
        ];
        expect(await gapsOf(rows), isEmpty, reason: '$ids first');
        expect(await gapsOf([p, ...rows]), isEmpty, reason: ids);
      }
      // Money in and out again: both orders add up inside the pair, and only
      // one of them from the alert before.
      expect(
        await gapsOf([
          p,
          alert('out', 50, sec(2), bal: 10000),
          alert('in', 50, sec(9), bal: 10050, type: TxType.income),
        ]),
        isEmpty,
      );
      // With no alert before them, neither order is known.
      expect(
        await gapsOf([
          alert('out', 50, sec(2), bal: 10000),
          alert('in', 50, sec(9), bal: 10050, type: TxType.income),
          alert('d', 20, dec(19, 9), bal: 9980),
        ]),
        isEmpty,
      );
    });

    test('a burst out of order holds an alert with no balance: nothing is '
        'known there', () async {
      expect(
        await gapsOf([
          alert('p', 500, dec(18, 9), bal: 10000),
          alert('b', 50, sec(2), bal: 9830),
          alert('q', 20, sec(5)),
          alert('a', 100, sec(9), bal: 9900),
        ]),
        isEmpty,
      );
    });

    test('but a real gap beside a burst is reported, and alerts in order are '
        'left so', () async {
      expect(
        await gapsOf([
          alert('p', 500, dec(18, 9), bal: 10000),
          alert('b', 50, sec(2), bal: 9510),
          alert('a', 100, sec(9), bal: 9560),
        ]),
        ['p-a:340.0'],
      );
      // 9,900 less 50 is what the first says: it is not out of order.
      expect(
        await gapsOf([
          alert('p', 500, dec(18, 9), bal: 9900),
          alert('b', 50, sec(2), bal: 9850),
          alert('a', 100, sec(9), bal: 9900),
        ]),
        ['b-a:-150.0'],
      );
      expect(
        await gapsOf([
          alert('p', 500, dec(18, 9), bal: 9900),
          alert('out', 50, sec(2), bal: 9850),
          alert('back', 50, sec(9), bal: 9900, type: TxType.income),
          alert('c', 100, dec(19, 9), bal: 9460),
        ]),
        ['back-c:340.0'],
      );
    });

    test('an alert with no balance arrives within 5 minutes of either end, '
        'on the wrong side of it', () async {
      Future<List<String>> late(double amount, DateTime at) => gapsOf([
        alert('a', 500, dec(18, 10), bal: 9500),
        alert('b', 100, dec(18, 11), bal: 9200),
        alert('late', amount, at),
      ]);
      expect(await late(200, sec(5)), isEmpty);
      expect(await late(200, dec(18, 9, 58)), isEmpty);
      expect(await late(150, sec(5)), ['a-b:200.0']);
      expect(await late(200, dec(18, 11, 6)), ['a-b:200.0']);
    });

    test('the next gap or gaps cancel it, even when the first is over 30 '
        'days old', () async {
      expect(
        await gapsOf([
          alert('a', 500, dec(17, 10), bal: 9500),
          alert('b', 100, dec(18, 10), bal: 9000),
          alert('c', 100, dec(18, 12), bal: 9150),
          alert('d', 100, dec(18, 14), bal: 9200),
          alert('e', 100, dec(18, 16), bal: 9100),
        ]),
        isEmpty,
      );
      expect(
        await gapsOf([
          alert('a', 500, DateTime(2026, 11, 10), bal: 9500),
          alert('b', 100, DateTime(2026, 11, 15), bal: 9000),
          alert('c', 100, dec(18, 12), bal: 9300),
        ]),
        isEmpty,
      );
    });

    test(
      'a row waits in review between the two, on it or on no account',
      () async {
        for (final key in [quill, null]) {
          Tx held(DateTime at) => alert('h', 9, at, key: key, pending: true);
          expect(
            await gapsOf([...shortBy340(), held(dec(18, 20))]),
            isEmpty,
            reason: '$key',
          );
          expect(await gapsOf([...shortBy340(), held(dec(20, 8))]), [
            'a-b:340.0',
          ], reason: '$key outside');
        }
      },
    );

    test('a hand-entered row just outside it, on the same days, is the '
        'missing amount: one row, never several together', () async {
      Future<List<String>> hand(Map<String, (double, DateTime)> rows) => gapsOf(
        [
          ...shortBy340(),
          for (final MapEntry(key: id, value: (amount, at)) in rows.entries)
            typed(id, amount, at),
        ],
        accounts: [bank(hand: rows.keys.toList())],
      );
      expect(await hand({'h': (340, dec(19, 21))}), isEmpty);
      expect(await hand({'h': (340, dec(18, 8))}), isEmpty);
      expect(await hand({'h': (120, dec(19, 21)), 'i': (220, dec(19, 22))}), [
        'a-b:340.0',
      ]);
      expect(await hand({'h': (300, dec(19, 21))}), ['a-b:340.0']);
      expect(await hand({'h': (340, dec(20, 9))}), ['a-b:340.0']);
    });

    test('a hand-entered row between the two is one the bank never had: a '
        'reminder added on its due date', () async {
      expect(
        await gapsOf(
          [
            alert('a', 500, dec(18, 10), bal: 9500),
            typed('rent', 1200, dec(18, 12)),
            alert('b', 100, dec(19, 18), bal: 9400),
          ],
          accounts: [
            bank(hand: ['rent']),
          ],
        ),
        isEmpty,
      );
    });

    test('a row on no account is the missing amount', () async {
      expect(
        await gapsOf([
          ...shortBy340(),
          typed('h', 340, dec(18, 20), assigned: false),
        ]),
        isEmpty,
      );
      expect(
        await gapsOf([
          ...shortBy340(),
          typed('h', 300, dec(18, 20), assigned: false),
        ]),
        ['a-b:340.0'],
      );
    });

    test('an alert naming no account, or on this bank\'s debit card with no '
        'bank picked, falls between', () async {
      // One another bank sent is not this bank's, whatever its amount.
      for (final (sender, amount, silent) in [
        ('VM-HDFCBK', 25.0, true),
        ('VM-PHONPE', 25.0, true),
        ('VM-ZZTOPQ', 25.0, true),
        ('VM-SBIINB', 25.0, false),
        ('VM-SBIINB', 340.0, false),
      ]) {
        expect(
          await gapsOf([
            ...shortBy340(),
            alert('n', amount, dec(18, 20), key: null, sender: sender),
          ]),
          silent ? isEmpty : ['a-b:340.0'],
          reason: '$sender $amount',
        );
      }
      expect(
        await gapsOf(
          [...shortBy340(), alert('n', 25, dec(18, 20), key: 'HDFC:2468')],
          accounts: [
            bank(),
            bank(
              id: 'c1',
              name: 'Quill Debit',
              keys: {'HDFC:2468'},
              type: AccountType.debitCard,
            ),
          ],
        ),
        isEmpty,
      );
    });

    test('the payment was moved to another account by hand, or sits on '
        'another account at the same bank', () async {
      Future<List<String>> on(String key, Account other) => gapsOf(
        [...shortBy340(), alert('m', 340, dec(18, 20), key: key)],
        accounts: [bank(), other],
      );
      expect(
        await on(
          'manual:m',
          bank(id: 'o', name: 'Fern Bank', keys: {'SBI:1357'}, hand: ['m']),
        ),
        isEmpty,
      );
      expect(
        await on('HDFC:9753', bank(id: 'o', keys: {'HDFC:9753'})),
        isEmpty,
      );
      // Another bank's own payment, or this bank's credit card, is not it.
      expect(await on('SBI:1357', bank(id: 'o', keys: {'SBI:1357'})), [
        'a-b:340.0',
      ]);
      expect(
        await on(
          'HDFC:9753',
          bank(id: 'o', keys: {'HDFC:9753'}, type: AccountType.creditCard),
        ),
        ['a-b:340.0'],
      );
    });

    test('a balance below zero lost its sign', () async {
      expect(
        await gapsOf([
          alert('a', 500, dec(18, 10), bal: 60),
          alert('b', 100, dec(18, 12), bal: 40),
          alert('c', 100, dec(18, 14), bal: 140),
          alert('d', 500, dec(18, 16), bal: 360, type: TxType.income),
        ]),
        isEmpty,
      );
    });

    test('an alert is dated after today', () async {
      expect(
        await gapsOf([
          alert('a', 500, dec(18, 10), bal: 9500),
          alert('b', 100, dec(19, 18), date: dec(25, 9), bal: 9060),
        ]),
        isEmpty,
      );
    });

    test('the alert is under 2 hours or over 30 days old, read without a '
        'ledger change', () async {
      final p = await ledger(shortBy340());
      final at = dec(19, 18);
      List<String> after(Duration age) {
        FinanceProvider.figuresClock = () => at.add(age);
        return found(p);
      }

      expect(after(const Duration(minutes: 119)), isEmpty);
      expect(after(const Duration(hours: 2)), ['a-b:340.0']);
      expect(after(const Duration(days: 30)), ['a-b:340.0']);
      expect(after(const Duration(days: 30, minutes: 1)), isEmpty);
    });
  });

  group('Ignore', () {
    test('is kept, undone, backed up, and another amount asks again', () async {
      final p = await ledger(shortBy340());
      final s = SettingsProvider();
      await s.load();
      final key = p.balanceGaps().single.key;
      await s.setGapIgnored(key, true);
      expect(p.balanceGaps(ignored: s.ignoredGaps), isEmpty);

      final again = SettingsProvider();
      await again.load();
      expect(again.ignoredGaps, {key});
      final backup = s.toBackupMap();
      await s.setGapIgnored(key, false);
      expect(p.balanceGaps(ignored: s.ignoredGaps), hasLength(1));
      await s.applyBackupMap(backup);
      expect(s.ignoredGaps, {key});

      final b = p.transactions.firstWhere((t) => t.id == 'b');
      await p.updateTransaction(b.copyWith(amount: 90));
      expect(p.balanceGaps(ignored: s.ignoredGaps).single.amount, 350);
    });
  });

  group('Add it', () {
    final cases = <String, List<Tx>>{
      'a normal pair': shortBy340(),
      'equal dates': [
        alert('a', 500, dec(19, 18), bal: 9500),
        alert(
          'b',
          100,
          dec(19, 18).add(const Duration(seconds: 20)),
          date: dec(19, 18),
          bal: 9060,
        ),
      ],
      'both dated at midnight, no time in the text': [
        alert('a', 500, dec(19, 9), date: dec(19, 0), bal: 9500),
        alert('b', 100, dec(19, 9, 1), date: dec(19, 0), bal: 9060),
      ],
      'the first dated after the second': [
        alert('a', 500, dec(19, 18), bal: 9500),
        alert('b', 100, dec(19, 18, 1), date: dec(19, 17, 40), bal: 9060),
      ],
      'both alerts held up overnight': [
        alert('a', 500, dec(19, 8), date: dec(18, 23, 50), bal: 9500),
        alert('b', 100, dec(19, 8, 1), date: dec(18, 23, 55), bal: 9060),
      ],
    };
    final before = alert('p', 200, dec(17, 9), bal: 10000);
    final later = alert('q', 60, dec(20, 8), bal: 9000);
    for (final MapEntry(key: name, value: pair) in cases.entries) {
      for (final (around, rows) in [
        ('alone', pair),
        ('after an earlier alert', [before, ...pair]),
        ('with a later alert', [...pair, later]),
        ('between two', [before, ...pair, later]),
      ]) {
        test(
          '$name, $around: today\'s balance stays and no gap is left',
          () async {
            final p = await ledger(rows);
            final g = p.balanceGaps().single;
            expect((g.from.id, g.to.id, g.amount), ('a', 'b', 340));
            expect(g.addAt.isBefore(g.end), isTrue);
            final was = p.accountBalance(p.accountById('b1')!);
            final id = await p.addTransaction(
              type: TxType.expense,
              categoryId: 'food',
              amount: g.amount,
              note: '',
              date: g.addAt,
            );
            await p.assignAccount(id, g.accountId);
            expect(p.accountBalance(p.accountById('b1')!), was);
            expect(found(p), isEmpty);
          },
        );
      }
    }
  });

  test('reads only: no row, account or total changes', () async {
    final p = await ledger(shortBy340());
    final was = (p.exportData().toString(), p.netWorth, p.totalExpense);
    expect(p.balanceGaps(), hasLength(1));
    expect((p.exportData().toString(), p.netWorth, p.totalExpense), was);
  });

  test('20,000 rows: searched once per change, then only read', () async {
    // 120 rows a day back from noon, a gap every 500th.
    var bal = 1e8;
    final rows = <Tx>[
      for (var i = 0; i < 20000; i++)
        alert(
          't$i',
          25,
          noon.subtract(Duration(minutes: 12 * (20000 - i))),
          bal: bal -= i % 500 == 499 ? 90 : 25,
        ),
    ];
    final p = await ledger(rows);
    final first = Stopwatch()..start();
    final gaps = p.balanceGaps();
    first.stop();
    expect(gaps, isNotEmpty);
    expect(gaps.every((g) => g.amount == 65), isTrue);
    final reads = Stopwatch()..start();
    for (var i = 0; i < 100; i++) {
      expect(identical(p.balanceGaps().first, gaps.first), isTrue);
    }
    reads.stop();
    // ignore: avoid_print
    print(
      'gap search over 20,000 rows: ${first.elapsedMilliseconds} ms; 100 '
      'reads after it: ${reads.elapsedMilliseconds} ms',
    );
    expect(first.elapsedMilliseconds, lessThan(2000));
  });

  // The inbox hands messages over newest first (SmsBridge.kt, DATE DESC) and
  // an import appends them in that order. Two alerts of one minute carry the
  // same date, so the older one sits later in the ledger and its balance
  // wins as today's. Real today; pinned here, not changed. The missing
  // payment check goes by arrival time and is not affected.
  test('newest first tie order: of two alerts dated the same minute in one '
      'scan, today\'s balance takes the older one\'s', () async {
    SharedPreferences.setMockInitialValues({});
    final p = await ledger([], accounts: const []);
    ParsedTxn scanned(String merchant, double amount, double bal, int sec) =>
        ParsedTxn(
          type: TxType.expense,
          amount: amount,
          merchant: merchant,
          date: dec(19, 18),
          ref: null,
          categoryId: 'food',
          acctKey: quill,
          balanceAfter: bal,
          sender: 'VM-HDFCBK',
          arrivedAt: dec(19, 18).add(Duration(seconds: sec)),
        );
    await p.addImported([
      scanned('Fernleaf', 50, 9850, 40), // the newer alert
      scanned('Brindle', 100, 9900, 5),
    ]);
    await p.confirmAllPending();
    final account = p.accounts.single;
    expect(p.transactionsForAccount(account.id).first.amount, 100);
    expect(p.accountBalance(account), 9900, reason: 'the bank last said 9,850');
    expect(p.balanceGaps(), isEmpty);
  });

  test('the ceiling: BalanceGap keeps paise exact', () {
    final g = BalanceGap(
      accountId: 'b1',
      from: alert('a', 1, dec(18, 10), bal: 1),
      to: alert('b', 1, dec(18, 11), bal: 1),
      paise: -12345,
    );
    expect(g.amount, 123.45);
    expect(g.isOut, isFalse);
    expect(g.key, 'a|b|-12345');
  });
}
