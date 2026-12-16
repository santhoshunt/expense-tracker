import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:expense_tracker/models/account.dart';
import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/services/review_queue.dart' show HoldReason;
import 'package:expense_tracker/services/sms_parser.dart';

import 'ledger_test_files.dart';
import 'v240_ledger_store_test.dart' show doneFlags;

// v2.5.2 review round 1: proof tests for the bank-reference repeat rule and
// for the hand-assignment keys a split change, a spam drop and their Undos
// take and give back. Every name, number, amount and merchant is invented.

const _inbox = 'VM-HDFCBK';
const _notif = 'HDFC Bank';
const _ref = '660431278815';

ParsedTxn _parse(String sender, String body, DateTime at) {
  final p = SmsTxnParser.parse(sender, body, at, relaxedSender: true);
  if (p == null) throw StateError('fixture does not parse: $body');
  return p;
}

String _dmy(DateTime d) =>
    '${d.day.toString().padLeft(2, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-'
    '${(d.year % 100).toString().padLeft(2, '0')}';

/// The monthly instalment alert, naming [day] (the arrival's day when null).
ParsedTxn _instalment(DateTime at, {DateTime? day, String sender = _inbox}) =>
    _parse(
      sender,
      'Rs.3,180.00 debited from a/c XX2093 on ${_dmy(day ?? at)} to '
      'BRAMBLEFORD LOANS. Ref $_ref.',
      at,
    );

/// The notification's copy: no date in the text.
ParsedTxn _notifCopy(DateTime at) => _parse(
  _notif,
  'Rs.3,180.00 debited from a/c XX2093 to BRAMBLEFORD LOANS. Ref $_ref.',
  at,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    setCustomCategories(const []);
    setBuiltinOverrides(const {});
  });

  group('reference repeat rule (proof)', () {
    /// A ledger whose loan account has one confirmed row with no reference.
    Future<FinanceProvider> withConfirmedAccount() async {
      final p = FinanceProvider();
      await p.load();
      await p.addImported([
        _parse(
          _inbox,
          'Rs.95.00 debited from a/c XX2093 to WILLOWMERE CAFE',
          DateTime(2026, 5, 2, 12, 4, 7, 311),
        ),
      ]);
      await p.confirmTransaction(p.pendingTransactions.single.id);
      expect(p.pendingTransactions, isEmpty);
      return p;
    }

    List<Tx> refRows(FinanceProvider p) => [
      for (final t in [...p.transactions, ...p.pendingTransactions])
        if (t.externalRef == _ref) t,
    ];

    test('a late inbox alert naming a day a month back and its notification '
        'copy seconds later both wait, and confirming one keeps the other '
        'waiting', () async {
      final p = await withConfirmedAccount();
      final arrived = DateTime(2026, 7, 5, 10, 0, 0, 123);
      final late = _instalment(arrived, day: DateTime(2026, 6, 4));
      // Precondition: the inbox copy is dated by its text, a month before
      // it arrived; the notification copy by its arrival.
      expect(late.date.month, 6, reason: 'body date kept');
      final copy = _notifCopy(arrived.add(const Duration(seconds: 40)));
      expect(copy.date.month, 7);
      final (added, _, counted) = await p.addImported([late, copy]);
      // Dated a month apart, so neither import check drops the copy.
      expect(added, 2);
      expect(counted, 0, reason: 'one alert twice must not count twice');
      expect(refRows(p).where((t) => t.pending), hasLength(2));
      expect(
        p
            .reviewQueue(const {})
            .held[HoldReason.duplicate]
            ?.map((t) => t.id)
            .toSet(),
        {for (final t in refRows(p)) t.id},
      );

      await p.confirmTransaction(refRows(p).first.id);
      // The re-test after a confirm must not release the other copy.
      expect(refRows(p).where((t) => t.pending), hasLength(1));
    });

    test('a copy of month 2 is held even though month 1 is far away', () async {
      final p = await withConfirmedAccount();
      final m1 = DateTime(2026, 6, 5, 9, 1, 2, 101);
      final m2 = DateTime(2026, 7, 6, 9, 3, 4, 202);
      final m3 = DateTime(2026, 8, 5, 9, 5, 6, 303);
      final (a1, _, c1) = await p.addImported([_instalment(m1)]);
      final (a2, _, c2) = await p.addImported([_instalment(m2)]);
      final (a3, _, c3) = await p.addImported([_instalment(m3)]);
      expect((a1, c1, a2, c2, a3, c3), (1, 1, 1, 1, 1, 1));
      // A copy of month 2, naming a day five days on: 36 days from month
      // 1, 25 from month 3, but 5 from month 2.
      final copyAt = m2.add(const Duration(days: 5, minutes: 3));
      final (added, _, counted) = await p.addImported([_instalment(copyAt)]);
      expect(added, 1);
      expect(counted, 0);
    });

    test('three months and the notification copy of the first, read in one '
        'scan: the copy drops and every month counts', () async {
      final p = await withConfirmedAccount();
      final m1 = DateTime(2026, 6, 5, 9, 1, 2, 101);
      final (added, _, counted) = await p.addImported([
        _instalment(m1),
        _notifCopy(m1.add(const Duration(seconds: 25))),
        _instalment(DateTime(2026, 7, 5, 9, 3, 4, 202)),
        _instalment(DateTime(2026, 8, 5, 9, 5, 6, 303)),
      ]);
      expect(added, 3);
      expect(counted, 3);
    });

    test('a restore keeps arrival times, so next month still counts', () async {
      final p = await withConfirmedAccount();
      await p.addImported([_instalment(DateTime(2026, 6, 5, 9, 1, 2, 101))]);
      final backup = p.exportData();
      SharedPreferences.setMockInitialValues({});
      final q = FinanceProvider();
      await q.load();
      await q.importData(backup, replace: true);
      expect(refRows(q).single.receivedAt, isNotNull);
      final (added, _, counted) = await q.addImported([
        _instalment(DateTime(2026, 7, 5, 9, 3, 4, 202)),
      ]);
      expect(added, 1);
      expect(counted, 1);
    });

    test('a first month re-dated by hand next to month 2 holds month 2',
        () async {
      final p = await withConfirmedAccount();
      await p.addImported([_instalment(DateTime(2026, 6, 5, 9, 1, 2, 101))]);
      final first = refRows(p).single;
      await p.updateTransaction(
        first.copyWith(date: DateTime(2026, 7, 5, 8, 0)),
      );
      final (added, _, counted) = await p.addImported([
        _instalment(DateTime(2026, 7, 5, 9, 3, 4, 202)),
      ]);
      expect(added, 1);
      expect(counted, 0);
    });

    test('a first month re-dated by hand a month away still holds a copy '
        'by arrival', () async {
      final p = await withConfirmedAccount();
      final m1 = DateTime(2026, 6, 5, 9, 1, 2, 101);
      await p.addImported([_instalment(m1)]);
      final first = refRows(p).single;
      await p.updateTransaction(
        first.copyWith(date: DateTime(2026, 5, 1, 8, 0)),
      );
      // A copy naming a day six days after the first's arrival.
      final (added, _, counted) = await p.addImported([
        _instalment(m1.add(const Duration(days: 6, minutes: 2))),
      ]);
      expect(added, 1);
      expect(counted, 0);
    });
  });

  group('hand-assignment keys (proof)', () {
    Future<(FinanceProvider, String)> withPocket() async {
      final p = FinanceProvider();
      await p.load();
      final cash = await p.addAccount(name: 'Pocket', type: AccountType.cash);
      return (p, cash);
    }

    Future<String> payment(FinanceProvider p, double amount) =>
        p.addTransaction(
          type: TxType.expense,
          categoryId: 'shopping',
          amount: amount,
          note: 'Thistlecombe Market',
          date: DateTime(2026, 8, 9, 15, 20),
        );

    Future<Set<String>> keysAfterReload(String accountId) async {
      final again = FinanceProvider();
      await again.load();
      return again.accountById(accountId)!.keys;
    }

    test('a part added after the hand move shares the anchor key: merging '
        'drops the part and keeps the anchor on the account', () async {
      final (p, cash) = await withPocket();
      final id = await payment(p, 600);
      await p.assignAccount(id, cash);
      expect(p.accountById(cash)!.keys, {'manual:$id'});
      await p.splitTransaction(id, [
        (categoryId: 'shopping', amount: 400),
        (categoryId: 'food', amount: 200),
      ]);
      final part = p
          .splitPartsOf(p.transactions.firstWhere((t) => t.id == id))
          .last;
      expect(part.acctKey, 'manual:$id');
      final sid = part.splitId!;
      final change = await p.mergeSplit(sid);
      expect(p.accountById(cash)!.keys, {'manual:$id'});
      expect(
        p.accountForKey(p.transactions.single.acctKey)?.id,
        cash,
      );
      expect(await keysAfterReload(cash), {'manual:$id'});
      await p.undoSplitChange(change);
      expect(p.accountById(cash)!.keys, {'manual:$id'});
      for (final t in p.transactions) {
        expect(p.accountForKey(t.acctKey)?.id, cash, reason: t.id);
      }
    });

    test('undoing a re-split that added a part keeps every key of the '
        'parts that stay', () async {
      final (p, cash) = await withPocket();
      final id = await payment(p, 900);
      await p.splitTransaction(id, [
        (categoryId: 'shopping', amount: 600),
        (categoryId: 'food', amount: 300),
      ]);
      await p.assignAccount(id, cash);
      final keys = {...p.accountById(cash)!.keys};
      expect(keys, hasLength(2));
      final change = await p.splitTransaction(id, [
        (categoryId: 'shopping', amount: 500),
        (categoryId: 'food', amount: 300),
        (categoryId: 'bills', amount: 100),
      ]);
      expect(p.transactions, hasLength(3));
      await p.undoSplitChange(change);
      expect(p.transactions, hasLength(2));
      expect(p.accountById(cash)!.keys, keys);
      for (final t in p.transactions) {
        expect(p.accountForKey(t.acctKey)?.id, cash, reason: t.id);
      }
      expect(await keysAfterReload(cash), keys);
    });

    test('a spam drop, then the account merged into another, then Undo: '
        'the row comes back on the merged account', () async {
      final p = FinanceProvider();
      await p.load();
      final a = await p.addAccount(name: 'Heron Savings', type: AccountType.bank);
      final b = await p.addAccount(name: 'Larch Current', type: AccountType.bank);
      await p.addImported([
        _parse(
          _inbox,
          'Rs.149.00 debited from a/c XX8871 to GLIMMERFEN OFFERS',
          DateTime(2026, 8, 11, 19, 2, 33, 507),
        ),
      ]);
      final row = p.pendingTransactions.single;
      await p.assignAccount(row.id, a);
      expect(p.accountForKey('manual:${row.id}')?.id, a);
      final applied = await p.addRule('GLIMMERFEN', kSpamCategoryId);
      expect(applied.dropped.map((t) => t.id), [row.id]);
      await p.mergeAccounts(a, b);
      expect(p.accountById(a), isNull);
      await p.restoreEditedTransactions(applied.dropped, reAddMissing: true);
      expect(
        p.pendingTransactions.where((t) => t.id == row.id).single.acctKey,
        'manual:${row.id}',
      );
      // Before v2.5.2 the key stayed on Heron Savings and went with the
      // merge, so the restored row landed on Larch Current.
      expect(p.accountForKey('manual:${row.id}')?.id, b);
    });

    test('a merged split, then the account merged into another, then Undo: '
        'the part comes back on the merged account', () async {
      final p = FinanceProvider();
      await p.load();
      final a = await p.addAccount(name: 'Heron Savings', type: AccountType.bank);
      final b = await p.addAccount(name: 'Larch Current', type: AccountType.bank);
      final id = await payment(p, 900);
      await p.splitTransaction(id, [
        (categoryId: 'shopping', amount: 600),
        (categoryId: 'food', amount: 300),
      ]);
      await p.assignAccount(id, a);
      final part = p
          .splitPartsOf(p.transactions.firstWhere((t) => t.id == id))
          .last
          .id;
      final sid = p.transactions.firstWhere((t) => t.id == id).splitId!;
      expect(p.accountForKey('manual:$part')?.id, a);
      final change = await p.mergeSplit(sid);
      await p.mergeAccounts(a, b);
      expect(p.accountById(a), isNull);
      await p.undoSplitChange(change);
      expect(
        p.transactions.where((t) => t.id == part).single.acctKey,
        'manual:$part',
      );
      expect(p.accountForKey('manual:$part')?.id, b);
    });

    group('an Undo stopped at every call', () {
      setUp(() => FinanceProvider.useIsolateCodec = false);
      tearDown(() {
        useTestLedgerFiles();
        SharedPreferences.setMockInitialValues({});
      });

      Future<void> launchThatMayStop(Future<void> Function() body) async {
        final done = Completer<void>();
        runZonedGuarded(() async {
          try {
            await body();
          } catch (_) {}
          await pumpEventQueue();
          done.complete();
        }, (_, _) {});
        await done.future;
      }

      Future<FinanceProvider> boot(Phone phone) async {
        await phone.launch();
        final p = FinanceProvider();
        await p.load();
        await pumpEventQueue();
        await phone.settle();
        return p;
      }

      test("the add sheet's delete Undo never leaves the row back on a key "
          'no account holds', () async {
        final base = Phone({...doneFlags});
        final setup = await boot(base);
        final cash = await setup.addAccount(
          name: 'Pocket',
          type: AccountType.cash,
        );
        final id = await payment(setup, 275);
        await setup.assignAccount(id, cash);
        await pumpEventQueue();
        await base.settle();

        final failures = <String>[];
        var stops = 0;
        for (final mode in KillMode.values) {
          for (var n = 1; n < 200; n++) {
            final phone = base.copy();
            final kill = KillSwitch();
            await launchThatMayStop(() async {
              await phone.launch(kill: kill);
              final p = FinanceProvider();
              await p.load();
              final row = p.transactions.firstWhere((t) => t.id == id);
              await p.deleteTransaction(id);
              await pumpEventQueue();
              kill
                ..at = kill.calls + n
                ..mode = mode;
              await p.restoreEditedTransactions([row], reAddMissing: true);
            });
            if (!kill.fired) break;
            stops++;
            await phone.settle();
            final next = await boot(phone);
            final back = next.transactions.where((t) => t.id == id);
            if (back.isNotEmpty &&
                next.accountForKey(back.single.acctKey)?.id != cash) {
              failures.add('stopped at call $n of the Undo, ${mode.name}');
            }
          }
        }
        expect(stops, greaterThan(0));
        expect(failures, isEmpty);
      });
    });
  });
}
