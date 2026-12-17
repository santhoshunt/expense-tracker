import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/providers/settings_provider.dart';
import 'package:expense_tracker/services/review_queue.dart';
import 'package:expense_tracker/services/sms_parser.dart';
import 'package:expense_tracker/services/transfer_pairing.dart';
import 'package:expense_tracker/utils/app_theme.dart';
import 'package:expense_tracker/utils/dates.dart';
import 'package:expense_tracker/utils/format.dart';
import 'package:expense_tracker/widgets/review_sheet.dart';

// v2.5.4 reviewer's proofs for the reference-held rows in the review sheet.
// SAFE tests pass on the change as it stands. DECISION and BUG tests are
// written to pass on the behaviour argued for, so they fail now. NOTE tests
// pin current behaviour worth knowing. Every name, number, amount and
// merchant below is invented.

const _inbox = 'VM-TEALBK';
const _key = 'TEAL:5528';

ParsedTxn _alert({
  required TxType type,
  required double amount,
  required String merchant,
  required DateTime date,
  required String? ref,
  required String body,
  String sender = _inbox,
  String acctKey = _key,
  bool spam = false,
}) => ParsedTxn(
  type: type,
  amount: amount,
  merchant: merchant,
  date: date,
  ref: ref,
  categoryId: type == TxType.expense ? 'other_expense' : 'other_income',
  sender: sender,
  rawBody: body,
  acctKey: acctKey,
  arrivedAt: date,
  spamSuspect: spam,
);

String _dmy(DateTime d) =>
    '${d.day.toString().padLeft(2, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-'
    '${(d.year % 100).toString().padLeft(2, '0')}';

List<String> _ids(Iterable<Tx> rows) => [for (final t in rows) t.id];

/// Every id a card (Cash withdrawals, Possible transfer, Possible refund)
/// offers an action on.
Set<String> _onCards(ReviewQueue q) => {
  for (final t in q.atm) t.id,
  for (final s in q.pairs) ...[s.out.id, s.incoming.id],
  for (final s in q.refunds) s.refund.id,
};

// --- ATM --------------------------------------------------------------------

const _atmRef = '611927305588';
final _atmAt = DateTime(2026, 8, 3, 18, 41, 7, 230);

ParsedTxn _atm(DateTime at, {String ref = _atmRef, double amount = 3000}) =>
    _alert(
      type: TxType.expense,
      amount: amount,
      merchant: 'ATM',
      date: at,
      ref: ref,
      body:
          'Rs.${amount.toStringAsFixed(2)} withdrawn at ATM from a/c XX5528 '
          'on ${_dmy(at)}. RRN $ref. -Teal Bank',
    );

/// The first withdrawal imported and left pending (a new account, automatic
/// moves to Cash off), then its same-reference copy 6 days later: two
/// pending rows.
Future<({FinanceProvider p, Tx original, Tx copy})> _twoPendingAtm() async {
  final p = FinanceProvider();
  await p.load();
  await p.addImported([_atm(_atmAt)]);
  final original = p.pendingTransactions.single;
  final (added, _, counted) = await p.addImported([
    _atm(_atmAt.add(const Duration(days: 6, milliseconds: 170))),
  ]);
  expect(added, 1);
  expect(counted, 0);
  final copy = p.pendingTransactions.singleWhere((t) => t.id != original.id);
  expect(p.isAtmCandidate(original), isTrue);
  expect(p.isAtmCandidate(copy), isTrue);
  return (p: p, original: original, copy: copy);
}

/// A confirmed withdrawal, then its copy 6 days later, pending and held.
Future<({FinanceProvider p, Tx original, Tx copy})> _confirmedAtmAndCopy({
  bool autoMove = false,
}) async {
  final p = FinanceProvider();
  await p.load();
  await p.addImported([_atm(_atmAt)]);
  await p.confirmAllPending();
  final original = p.transactions.single;
  if (autoMove) await p.setAtmAutoMove(true);
  await p.addImported([
    _atm(_atmAt.add(const Duration(days: 6, milliseconds: 170))),
  ]);
  final copy = p.pendingTransactions.singleWhere(
    (t) => t.externalRef == _atmRef,
  );
  return (p: p, original: original, copy: copy);
}

// --- refund -----------------------------------------------------------------

const _refundRef = '8841203376';

Tx _buy() => Tx(
  id: 'buy',
  type: TxType.expense,
  categoryId: 'shopping',
  amount: 1800,
  note: 'Ostrander Goods',
  date: DateTime(2026, 9, 1, 17, 10),
  acctKey: _key,
);

Tx _refundRow(String id, DateTime at, {bool pending = true}) => Tx(
  id: id,
  type: TxType.income,
  categoryId: 'other_income',
  amount: 1800,
  note: '',
  smsBody: 'Refund of Rs 1800.00 credited to a/c XX5528. -Teal Bank',
  source: TxSource.sms,
  sender: _inbox,
  acctKey: _key,
  externalRef: _refundRef,
  date: at,
  receivedAt: at,
  pending: pending,
);

final _backAt = DateTime(2026, 9, 4, 10, 2, 11, 310);

// --- transfer ---------------------------------------------------------------

/// A confirmed withdrawal, its held copy, and a credit of the same amount on
/// another own account 20 minutes after the copy.
Future<({FinanceProvider p, Tx copy, Tx credit})> _copyAndCredit() async {
  final l = await _confirmedAtmAndCopy();
  final at = l.copy.date.add(const Duration(minutes: 20));
  await l.p.addImported([
    _alert(
      type: TxType.income,
      amount: 3000,
      merchant: '',
      date: at,
      ref: '440187',
      sender: 'VM-MOSSBK',
      acctKey: 'MOSS:3391',
      body: 'Rs.3000.00 credited to a/c XX3391. Ref 440187. -Moss Bank',
    ),
  ]);
  final credit = l.p.pendingTransactions.singleWhere(
    (t) => t.type == TxType.income,
  );
  return (p: l.p, copy: l.copy, credit: credit);
}

// --- sheet ------------------------------------------------------------------

Widget _screen(FinanceProvider p, SettingsProvider s, double scale) =>
    MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: p),
        ChangeNotifierProvider.value(value: s),
      ],
      child: MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: TextButton(
                onPressed: () => showReviewSheet(context),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );

Future<void> _open(WidgetTester tester, FinanceProvider p, double scale) async {
  tester.view.physicalSize = const Size(720, 3200);
  tester.view.devicePixelRatio = 2;
  addTearDown(tester.view.reset);
  final s = SettingsProvider();
  await s.load();
  await tester.pumpWidget(_screen(p, s, scale));
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
}

final _anyLine = find.textContaining('Same bank reference', findRichText: true);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    setCustomCategories(const []);
    setBuiltinOverrides(const {});
  });

  group('both copies pending', () {
    // Removed in the fix round: "SAFE: two pending same-reference
    // withdrawals hold each other" and "SAFE: two pending same-reference
    // refunds hold each other" pinned the behaviour the two DECISION tests
    // below replace (only the later copy is held).

    test('SAFE: Discard on the copy puts the original back on the Cash '
        'withdrawals card', () async {
      final l = await _twoPendingAtm();
      await l.p.deleteTransaction(l.copy.id);
      final q = l.p.reviewQueue(const {});
      expect(_ids(q.atm), [l.original.id]);
      expect(q.sameRefAs, isEmpty);
    });

    test('NOTE: Confirm on the original first counts it as spending and '
        'takes it off the Cash withdrawals card (the edit sheet\'s Move to '
        'Cash covers it from then on)', () async {
      final l = await _twoPendingAtm();
      await l.p.confirmTransaction(l.original.id);
      final q = l.p.reviewQueue(const {});
      final original = l.p.transactions.singleWhere(
        (t) => t.id == l.original.id,
      );
      expect(original.pending, isFalse);
      expect(original.pairId, isNull);
      expect(q.atm, isEmpty);
      expect(_ids(q.held[HoldReason.duplicate]!), [l.copy.id]);
    });

    test('DECISION: the earlier-arrived of two pending copies keeps its Cash '
        'withdrawals card (the import never held it)', () async {
      final l = await _twoPendingAtm();
      final q = l.p.reviewQueue(const {});
      expect(_ids(q.atm), [l.original.id]);
      expect(q.sameRefAs.containsKey(l.original.id), isFalse);
      expect(q.sameRefAs[l.copy.id]!.id, l.original.id);
    });

    test('DECISION: the earlier of two pending same-reference refunds keeps '
        'its Possible refund card', () async {
      final p = FinanceProvider();
      await p.load();
      final later = _backAt.add(const Duration(days: 5, milliseconds: 240));
      await p.restoreTransactions([
        _buy(),
        _refundRow('back1', _backAt),
        _refundRow('back2', later),
      ]);
      final q = p.reviewQueue(const {});
      expect([
        for (final s in q.refunds) (s.refund.id, s.purchase.id),
      ], [('back1', 'buy')]);
      expect(q.sameRefAs.keys, ['back2']);
    });
  });

  group('Link through the edit sheet', () {
    test('NOTE: a held refund copy can still be linked by hand, which '
        'confirms and counts it', () async {
      final p = FinanceProvider();
      await p.load();
      final later = _backAt.add(const Duration(days: 5, milliseconds: 240));
      await p.restoreTransactions([
        _buy(),
        _refundRow('back1', _backAt, pending: false),
        _refundRow('back2', later),
      ]);
      final q = p.reviewQueue(const {});
      expect(q.sameRefAs['back2']!.id, 'back1');
      expect(q.refunds.where((s) => s.refund.id == 'back2'), isEmpty);

      expect(await p.linkRefund('back2', 'buy'), isTrue);
      final copy = p.transactions.singleWhere((t) => t.id == 'back2');
      expect(copy.pending, isFalse);
      expect(copy.refundOf, 'buy');
    });

    testWidgets('DECISION: tapping a held refund row opens an edit sheet that '
        'offers no "Link to a purchase"', (tester) async {
      final p = FinanceProvider();
      await p.load();
      final later = _backAt.add(const Duration(days: 5, milliseconds: 240));
      await p.restoreTransactions([
        _buy(),
        _refundRow('back1', _backAt, pending: false),
        _refundRow('back2', later),
      ]);
      await _open(tester, p, 1.0);
      expect(_anyLine, findsOneWidget);
      await tester.tap(_anyLine);
      await tester.pumpAndSettle();
      // The edit sheet is open: it has text fields, the review sheet none.
      expect(find.byType(TextField), findsWidgets);
      expect(find.text('Link to a purchase'), findsNothing);
    });
  });

  group('nearest holder: never an empty reduce', () {
    test('SAFE: a holder with no arrival time far away holds; the nearer '
        'timed holder is the one named', () async {
      final p = FinanceProvider();
      await p.load();
      Tx sms(String id, DateTime at, {bool timed = true, bool pending = false}) =>
          Tx(
            id: id,
            type: TxType.expense,
            categoryId: 'other_expense',
            amount: 900,
            note: 'Harrowgate Fuel',
            smsBody: 'Rs 900.00 debited from a/c XX5528. Ref 3310557.',
            source: TxSource.sms,
            sender: _inbox,
            acctKey: _key,
            externalRef: '3310557',
            date: at,
            receivedAt: timed ? at : null,
            pending: pending,
          );
      final t0 = DateTime(2026, 10, 20, 9, 30, 0, 120);
      await p.restoreTransactions([
        sms('legacy', t0.subtract(const Duration(days: 60)), timed: false),
        sms('near', t0.subtract(const Duration(days: 4))),
        sms('copy', t0, pending: true),
      ]);
      final q = p.reviewQueue(const {});
      expect(q.sameRefAs['copy']!.id, 'near');
      expect(_ids(q.held[HoldReason.duplicate]!), ['copy']);
    });

    test('SAFE: a pending row with no arrival time is held by a timed row '
        '90 days away and names it', () async {
      final p = FinanceProvider();
      await p.load();
      final t0 = DateTime(2026, 10, 20, 9, 30, 0, 120);
      Tx row(String id, DateTime at, DateTime? came, bool pending) => Tx(
        id: id,
        type: TxType.expense,
        categoryId: 'other_expense',
        amount: 900,
        note: '',
        smsBody: 'Rs 900.00 debited from a/c XX5528. Ref 3310558.',
        source: TxSource.sms,
        sender: _inbox,
        acctKey: _key,
        externalRef: '3310558',
        date: at,
        receivedAt: came,
        pending: pending,
      );
      final far = t0.subtract(const Duration(days: 90));
      await p.restoreTransactions([
        row('far', far, far, false),
        row('copy', t0, null, true),
      ]);
      final q = p.reviewQueue(const {});
      expect(q.sameRefAs['copy']!.id, 'far');
    });

    test('SAFE: a manual row carrying the reference holds by its date and is '
        'named', () async {
      final p = FinanceProvider();
      await p.load();
      final t0 = DateTime(2026, 10, 20, 9, 30, 0, 120);
      await p.restoreTransactions([
        Tx(
          id: 'manual',
          type: TxType.expense,
          categoryId: 'other_expense',
          amount: 900,
          note: 'typed',
          acctKey: _key,
          externalRef: '3310559',
          date: t0.subtract(const Duration(days: 3)),
        ),
        Tx(
          id: 'copy',
          type: TxType.expense,
          categoryId: 'other_expense',
          amount: 900,
          note: '',
          smsBody: 'Rs 900.00 debited from a/c XX5528. Ref 3310559.',
          source: TxSource.sms,
          sender: _inbox,
          acctKey: _key,
          externalRef: '3310559',
          date: t0,
          receivedAt: t0,
          pending: true,
        ),
      ]);
      final q = p.reviewQueue(const {});
      expect(q.sameRefAs['copy']!.id, 'manual');
    });

    test('SAFE: a row of the other direction with the same reference holds '
        'nothing', () async {
      final l = await _confirmedAtmAndCopy();
      // The original turned into money in by the user.
      final turned = l.original.copyWith(type: TxType.income);
      await l.p.deleteTransaction(l.original.id);
      await l.p.restoreTransactions([turned]);
      final q = l.p.reviewQueue(const {});
      expect(q.sameRefAs, isEmpty);
      expect(_ids(q.atm), [l.copy.id]);
    });

    test('NOTE: a suspected-spam row with the reference is enough to hold a '
        'row, and the line names that spam row', () async {
      final p = FinanceProvider();
      await p.load();
      final t0 = DateTime(2026, 10, 20, 9, 30, 0, 120);
      Tx row(String id, DateTime at, bool spam) => Tx(
        id: id,
        type: TxType.expense,
        categoryId: 'other_expense',
        amount: 900,
        note: '',
        smsBody: 'Rs 900.00 debited from a/c XX5528. Ref 3310560.',
        source: TxSource.sms,
        sender: _inbox,
        acctKey: _key,
        externalRef: '3310560',
        date: at,
        receivedAt: at,
        pending: true,
        suspectedSpam: spam,
      );
      await p.restoreTransactions([
        row('spam', t0.subtract(const Duration(hours: 5)), true),
        row('real', t0, false),
      ]);
      final q = p.reviewQueue(const {});
      expect(q.sameRefAs.keys, ['real']);
      expect(q.sameRefAs['real']!.id, 'spam');
      expect(_ids(q.spam), ['spam']);
    });

    test('SAFE: randomised ledgers never throw; the held set and the named '
        'row match an independent recomputation of the reference rule', () async {
      // Coverage of the reduce: rows held, rows with several holders, and
      // holders with no arrival time.
      var held = 0;
      var several = 0;
      var untimedHolder = 0;
      for (var seed = 1; seed <= 25; seed++) {
        SharedPreferences.setMockInitialValues({});
        final rnd = Random(seed);
        final p = FinanceProvider();
        await p.load();
        const refs = ['50011', '50012', '50013', '50014', '50015'];
        final base = DateTime(2026, 6, 1, 8);
        final rows = <Tx>[];
        for (var i = 0; i < 160; i++) {
          final type = rnd.nextInt(10) < 7 ? TxType.expense : TxType.income;
          final sms = rnd.nextInt(10) < 8;
          final at = base.add(
            Duration(
              days: rnd.nextInt(90),
              minutes: rnd.nextInt(1440),
              milliseconds: rnd.nextInt(1000),
            ),
          );
          final ref = rnd.nextInt(10) < 2 ? null : refs[rnd.nextInt(refs.length)];
          rows.add(
            Tx(
              id: 's${seed}_$i',
              type: type,
              categoryId: type == TxType.expense
                  ? 'other_expense'
                  : 'other_income',
              amount: [400.0, 900.0, 1250.0][rnd.nextInt(3)],
              note: '',
              smsBody: sms ? 'Rs debited a/c XX5528. Ref $ref.' : '',
              source: sms ? TxSource.sms : TxSource.manual,
              sender: sms ? _inbox : '',
              acctKey: rnd.nextBool() ? _key : 'TEAL:7710',
              externalRef: ref,
              date: at,
              receivedAt: sms && rnd.nextInt(10) >= 2 ? at : null,
              pending: sms && rnd.nextInt(10) < 4,
              suspectedSpam: sms && rnd.nextInt(20) == 0,
            ),
          );
        }
        await p.restoreTransactions(rows);
        final all = [...p.transactions, ...p.pendingTransactions];

        final q = p.reviewQueue(const {});

        DateTime? cameIn(Tx t) =>
            t.source == TxSource.sms ? t.receivedAt : t.date;
        bool holds(Tx t, Tx o) {
          if (o.id == t.id) return false;
          final a = cameIn(t);
          final b = cameIn(o);
          if (a == null || b == null) return true;
          return calendarDaysBetween(b, a).abs() < kRefRepeatMinDays;
        }

        DateTime at(Tx r) =>
            (r.source == TxSource.sms ? r.receivedAt : null) ?? r.date;
        // Fix round: a pending holder holds only when it came in first
        // (ties to the row stored first), as the import holds only the
        // newer alert.
        bool cameFirst(Tx o, Tx t) {
          final c = at(o).compareTo(at(t));
          if (c != 0) return c < 0;
          return rows.indexWhere((r) => r.id == o.id) <
              rows.indexWhere((r) => r.id == t.id);
        }

        final cards = _onCards(q);
        final dupIds = _ids(q.held[HoldReason.duplicate] ?? const []).toSet();
        for (final t in q.pending) {
          final holders = [
            for (final o in all)
              if (t.externalRef != null &&
                  t.externalRef!.isNotEmpty &&
                  o.type == t.type &&
                  o.externalRef == t.externalRef &&
                  holds(t, o) &&
                  (!o.pending || cameFirst(o, t)))
                o,
          ];
          expect(
            q.sameRefAs.containsKey(t.id),
            holders.isNotEmpty,
            reason: 'seed $seed row ${t.id}',
          );
          if (holders.isEmpty) continue;
          held++;
          if (holders.length > 1) several++;
          if (holders.any((o) => cameIn(o) == null)) untimedHolder++;
          final named = q.sameRefAs[t.id]!;
          final best = holders
              .map((o) => at(o).difference(at(t)).abs())
              .reduce((a, b) => a < b ? a : b);
          expect(named.id, isNot(t.id));
          expect(named.type, t.type);
          expect(named.externalRef, t.externalRef);
          expect(at(named).difference(at(t)).abs(), best);
          expect(cards.contains(t.id), isFalse);
          expect(dupIds.contains(t.id), isTrue);
        }
        for (final k in q.sameRefAs.keys) {
          expect(_ids(q.pending), contains(k));
        }
      }
      // ignore: avoid_print
      print('randomised: $held held, $several with several holders, '
          '$untimedHolder with a holder with no arrival time');
      expect(held, greaterThan(100));
      expect(several, greaterThan(50));
      expect(untimedHolder, greaterThan(20));
    });

    test('SAFE: a withdrawal 25 calendar days after a same-reference row is '
        'free for the Cash withdrawals card; one 24 days after is held',
        () async {
      for (final (days, isHeld) in [(25, false), (24, true)]) {
        SharedPreferences.setMockInitialValues({});
        final p = FinanceProvider();
        await p.load();
        await p.addImported([_atm(_atmAt)]);
        await p.confirmAllPending();
        final original = p.transactions.single;
        await p.addImported([
          _atm(_atmAt.add(Duration(days: days, milliseconds: 130))),
        ]);
        final later = p.pendingTransactions.singleWhere(
          (t) => t.externalRef == _atmRef,
        );
        final q = p.reviewQueue(const {});
        expect(q.sameRefAs.containsKey(later.id), isHeld, reason: '$days');
        expect(_ids(q.atm), isHeld ? isEmpty : [later.id], reason: '$days');
        if (isHeld) expect(q.sameRefAs[later.id]!.id, original.id);
      }
    });
  });

  group('the import and the queue', () {
    test('SAFE: with automatic moves on, the import leaves the held copy '
        'pending and the queue keeps it off the card', () async {
      final l = await _confirmedAtmAndCopy(autoMove: true);
      expect(l.copy.pending, isTrue);
      expect(l.copy.pairId, isNull);
      final q = l.p.reviewQueue(const {});
      expect(q.atm, isEmpty);
      expect(q.sameRefAs[l.copy.id]!.id, l.original.id);
    });

    test('SAFE: the queue rebuilds its pool: deleting the holder frees the '
        'copy for the Cash withdrawals card', () async {
      final l = await _confirmedAtmAndCopy();
      expect(l.p.reviewQueue(const {}).atm, isEmpty);
      await l.p.deleteTransaction(l.original.id);
      final q = l.p.reviewQueue(const {});
      expect(q.sameRefAs, isEmpty);
      expect(_ids(q.atm), [l.copy.id]);
    });
  });

  group('the other leg of a would-be transfer', () {
    test('SAFE: the credit waits as a plain row under Possible transfer with '
        'no card and no Confirm N', () async {
      final l = await _copyAndCredit();
      final q = l.p.reviewQueue(const {});
      expect(q.pairs, isEmpty);
      expect(_ids(q.held[HoldReason.transferLeg]!), [l.credit.id]);
      expect(q.sameRefAs.containsKey(l.credit.id), isFalse);
    });

    test('SAFE: Confirm on the copy brings the pair card back for the '
        'credit', () async {
      final l = await _copyAndCredit();
      await l.p.confirmTransaction(l.copy.id);
      final q = l.p.reviewQueue(const {});
      expect([
        for (final s in q.pairs) (s.out.id, s.incoming.id),
      ], [(l.copy.id, l.credit.id)]);
    });

    test('SAFE: Discard on the copy moves the credit out of Possible '
        'transfer', () async {
      final l = await _copyAndCredit();
      await l.p.deleteTransaction(l.copy.id);
      final q = l.p.reviewQueue(const {});
      expect(q.held[HoldReason.transferLeg], isNull);
      expect(_ids(q.rows), contains(l.credit.id));
    });

    test('SAFE: feeding the pairing free rows instead of all pending rows '
        'drops no spam pair: the pairing skips spam anyway', () async {
      final l = await _copyAndCredit();
      expect(
        suggestTransferPairs(
          [l.copy, l.credit],
          dismissed: const {},
          accountFor: l.p.accountForKey,
        ),
        hasLength(1),
      );
      expect(
        suggestTransferPairs(
          [
            Tx(
              id: l.copy.id,
              type: l.copy.type,
              categoryId: l.copy.categoryId,
              amount: l.copy.amount,
              note: l.copy.note,
              smsBody: l.copy.smsBody,
              source: l.copy.source,
              sender: l.copy.sender,
              acctKey: l.copy.acctKey,
              externalRef: l.copy.externalRef,
              date: l.copy.date,
              receivedAt: l.copy.receivedAt,
              pending: true,
              suspectedSpam: true,
            ),
            l.credit,
          ],
          dismissed: const {},
          accountFor: l.p.accountForKey,
        ),
        isEmpty,
      );
    });
  });

  group('cost', () {
    test('SAFE: the queue is built once per change', () async {
      final l = await _confirmedAtmAndCopy();
      expect(
        identical(l.p.reviewQueue(const {}), l.p.reviewQueue(<String>{})),
        isTrue,
      );
    });

    test('SAFE (smoke, not a benchmark): 6,000 rows with long monthly '
        'reference buckets build in well under a second', () async {
      final p = FinanceProvider();
      await p.load();
      final base = DateTime(2024, 1, 3, 9);
      final rows = <Tx>[];
      for (var i = 0; i < 6000; i++) {
        final at = base.add(Duration(hours: 7 * i, milliseconds: i % 1000));
        // 30 references reused month after month: buckets of 200 rows.
        final ref = 'M${(i % 30).toString().padLeft(4, '0')}';
        final pending = i >= 5700;
        rows.add(
          Tx(
            id: 'r$i',
            type: TxType.expense,
            categoryId: 'other_expense',
            amount: 100.0 + (i % 50),
            note: '',
            smsBody: 'Rs debited a/c XX5528. Ref $ref.',
            source: TxSource.sms,
            sender: _inbox,
            acctKey: _key,
            externalRef: ref,
            date: at,
            receivedAt: at,
            pending: pending,
          ),
        );
      }
      await p.restoreTransactions(rows);
      final sw = Stopwatch()..start();
      final q = p.reviewQueue(const {});
      sw.stop();
      // ignore: avoid_print
      print('reviewQueue over 6000 rows: ${sw.elapsedMilliseconds} ms, '
          '${q.sameRefAs.length} held by reference');
      expect(q.pending, hasLength(300));
      expect(sw.elapsedMilliseconds, lessThan(1000));
    });
  });

  group('the line', () {
    testWidgets('SAFE: warning colour, no en or em dash, a non-breaking '
        'space inside the date, whole at 360dp and 2.0x text', (tester) async {
      final l = await _confirmedAtmAndCopy();
      await _open(tester, l.p, 2.0);
      expect(tester.takeException(), isNull);
      expect(_anyLine, findsOneWidget);
      final para = tester.renderObject<RenderParagraph>(_anyLine);
      final text = para.text.toPlainText();
      expect(text.contains('\u{2013}'), isFalse);
      expect(text.contains('\u{2014}'), isFalse);
      expect(
        text,
        endsWith(
          'on ${fmtDateCompact(DateUtils.dateOnly(l.original.date)).replaceAll(' ', '\u{00A0}')}',
        ),
      );
      expect(text, contains('\u{00A0}'));
      expect(para.didExceedMaxLines, isFalse);
      expect(tester.getTopRight(_anyLine).dx, lessThanOrEqualTo(360));
      final ctx = tester.element(_anyLine);
      expect(para.text.style?.color, AppColors.of(ctx).orange);
    });

    testWidgets('BUG (low): a split holder is named by its anchor part, so '
        'the line shows ₹1,000 for a ₹3,000 copy', (tester) async {
      final l = await _confirmedAtmAndCopy();
      await l.p.splitTransaction(l.original.id, const [
        (categoryId: 'bills', amount: 1000),
        (categoryId: 'shopping', amount: 2000),
      ]);
      final q = l.p.reviewQueue(const {});
      expect(q.sameRefAs[l.copy.id]!.id, l.original.id);
      await _open(tester, l.p, 1.0);
      // Fix round: the "what it shows now" check (the anchor's own ₹1,000
      // part, findsOneWidget) contradicted the check below and is now
      // findsNothing.
      expect(
        find.textContaining(
          'Same bank reference as ${fmtMoneyTidy(1000)} on',
          findRichText: true,
        ),
        findsNothing,
      );
      // What it should show: the payment the copy repeats.
      expect(
        find.textContaining(
          'Same bank reference as ${fmtMoneyTidy(3000)} on',
          findRichText: true,
        ),
        findsOneWidget,
      );
    });

    testWidgets('BUG (low): a holder from another year is named with no '
        'year', (tester) async {
      final p = FinanceProvider();
      await p.load();
      // A row stored before arrival times were kept holds at any distance.
      final old = DateTime(2025, 11, 5, 13, 20);
      final t0 = DateTime(2026, 1, 3, 10, 15, 0, 160);
      Tx row(String id, DateTime at, DateTime? came, bool pending) => Tx(
        id: id,
        type: TxType.expense,
        categoryId: 'other_expense',
        amount: 700,
        note: '',
        smsBody: 'Rs 700.00 debited from a/c XX5528. Ref 2290471.',
        source: TxSource.sms,
        sender: _inbox,
        acctKey: _key,
        externalRef: '2290471',
        date: at,
        receivedAt: came,
        pending: pending,
      );
      await p.restoreTransactions([
        row('old', old, null, false),
        row('copy', t0, t0, true),
      ]);
      expect(p.reviewQueue(const {}).sameRefAs['copy']!.id, 'old');
      await _open(tester, p, 1.0);
      final text = tester
          .renderObject<RenderParagraph>(_anyLine)
          .text
          .toPlainText();
      expect(text, contains('2025'));
    });
  });
}
