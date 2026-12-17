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
import 'package:expense_tracker/utils/format.dart';
import 'package:expense_tracker/widgets/review_sheet.dart';

// v2.5.4: a pending row another row with its bank reference holds as a
// possible duplicate waits under "Possible duplicates" only, never on the
// Cash withdrawals, Possible refund or Possible transfer cards, and its row
// names the row it may repeat. Every name, number, amount and merchant
// below is invented.

const _inbox = 'VM-PLUMBK';
const _key = 'PLUM:4417';

ParsedTxn _alert({
  required TxType type,
  required double amount,
  required String merchant,
  required DateTime date,
  required String? ref,
  required String body,
}) => ParsedTxn(
  type: type,
  amount: amount,
  merchant: merchant,
  date: date,
  ref: ref,
  categoryId: type == TxType.expense ? 'other_expense' : 'other_income',
  sender: _inbox,
  rawBody: body,
  acctKey: _key,
  arrivedAt: date,
);

String _dmy(DateTime d) =>
    '${d.day.toString().padLeft(2, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-'
    '${(d.year % 100).toString().padLeft(2, '0')}';

// --- ATM --------------------------------------------------------------------

const _atmRef = '508813720946';
final _atmAt = DateTime(2026, 7, 5, 19, 2, 13, 640);

ParsedTxn _atm(DateTime at, {String ref = _atmRef, double amount = 2000}) =>
    _alert(
      type: TxType.expense,
      amount: amount,
      merchant: 'ATM',
      date: at,
      ref: ref,
      body:
          'Rs.${amount.toStringAsFixed(2)} withdrawn at ATM from a/c XX4417 '
          'on ${_dmy(at)}. RRN $ref. -Plum Bank',
    );

/// A confirmed ATM withdrawal row, automatic moves to Cash off.
Future<FinanceProvider> _withAtmRow() async {
  final p = FinanceProvider();
  await p.load();
  await p.addImported([_atm(_atmAt)]);
  await p.confirmAllPending();
  expect(p.pendingTransactions, isEmpty);
  expect(p.atmAutoMove, isFalse);
  return p;
}

/// The same-reference withdrawal 7 days after [_withAtmRow]'s, imported:
/// held for review as a possible duplicate.
Future<Tx> _addAtmCopy(FinanceProvider p) async {
  final later = _atmAt.add(const Duration(days: 7, milliseconds: 260));
  final (added, _, counted) = await p.addImported([_atm(later)]);
  expect(added, 1);
  expect(counted, 0);
  return p.pendingTransactions.singleWhere((t) => t.externalRef == _atmRef);
}

// --- refund -----------------------------------------------------------------

const _refundRef = '7730158246';
final _buyAt = DateTime(2026, 7, 1, 11, 20, 5, 310);
final _refundAt = DateTime(2026, 7, 9, 16, 4, 41, 520);

ParsedTxn _refund(DateTime at) => _alert(
  type: TxType.income,
  amount: 1500,
  merchant: 'Corvale Mart',
  date: at,
  ref: _refundRef,
  body:
      'Refund of Rs.1500.00 from Corvale Mart on ${_dmy(at)}. Credited to '
      'a/c XX4417. Ref $_refundRef. -Plum Bank',
);

/// A confirmed purchase and a confirmed refund row for it, unlinked, so
/// the purchase has all of it left to refund.
Future<FinanceProvider> _withUnlinkedRefund([FinanceProvider? into]) async {
  final p = into ?? FinanceProvider();
  if (into == null) await p.load();
  await p.addImported([
    _alert(
      type: TxType.expense,
      amount: 1500,
      merchant: 'Corvale Mart',
      date: _buyAt,
      ref: null,
      body: 'Rs.1500.00 debited from a/c XX4417 on 01-07-26 at Corvale Mart.',
    ),
  ]);
  await p.confirmAllPending();
  await p.addImported([_refund(_refundAt)]);
  await p.confirmAllPending();
  final back = p.transactions.singleWhere((t) => t.type == TxType.income);
  await p.unlinkRefund(back.id);
  expect(
    p.transactions.singleWhere((t) => t.type == TxType.income).refundOf,
    isNull,
  );
  return p;
}

/// The same-reference refund 7 days after [_withUnlinkedRefund]'s: held
/// for review as a possible duplicate, not linked.
Future<Tx> _addRefundCopy(FinanceProvider p) async {
  final later = _refundAt.add(const Duration(days: 7, milliseconds: 140));
  final (added, _, counted) = await p.addImported([_refund(later)]);
  expect(added, 1);
  expect(counted, 0);
  final copy = p.pendingTransactions.singleWhere(
    (t) => t.externalRef == _refundRef,
  );
  expect(copy.refundOf, isNull);
  return copy;
}

List<String> _ids(Iterable<Tx> rows) => [for (final t in rows) t.id];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    setCustomCategories(const []);
    setBuiltinOverrides(const {});
  });

  group('reviewQueue', () {
    test('a reference-held ATM withdrawal is not on the Cash withdrawals '
        'card; it waits as a possible duplicate', () async {
      final p = await _withAtmRow();
      final original = p.transactions.single;
      final copy = await _addAtmCopy(p);
      // What put it on the card before v2.5.4.
      expect(p.isAtmCandidate(copy), isTrue);

      final q = p.reviewQueue(const {});
      expect(q.atm, isEmpty);
      expect(q.pairs, isEmpty);
      expect(_ids(q.held[HoldReason.duplicate]!), [copy.id]);
      expect(q.sameRefAs.keys, [copy.id]);
      expect(q.sameRefAs[copy.id]!.id, original.id);
      // Still a row to review: the header and badges count it.
      expect(_ids(q.pending), [copy.id]);
      expect(q.badgeCount, 1);
    });

    test('a withdrawal nothing holds is still on the Cash withdrawals card',
        () async {
      final p = await _withAtmRow();
      final copy = await _addAtmCopy(p);
      await p.addImported([
        _atm(
          DateTime(2026, 7, 14, 8, 40, 2, 180),
          ref: '508813799012',
          amount: 3000,
        ),
      ]);
      final fresh = p.pendingTransactions.singleWhere((t) => t.amount == 3000);

      final q = p.reviewQueue(const {});
      expect(_ids(q.atm), [fresh.id]);
      expect(q.sameRefAs.containsKey(fresh.id), isFalse);
      expect(_ids(q.held[HoldReason.duplicate]!), [copy.id]);
    });

    test('a reference-held refund with a purchase to link is not on the '
        'Possible refund card; it waits as a possible duplicate', () async {
      final p = await _withUnlinkedRefund();
      final original = p.transactions.singleWhere(
        (t) => t.type == TxType.income,
      );
      final purchase = p.transactions.singleWhere(
        (t) => t.type == TxType.expense,
      );
      final copy = await _addRefundCopy(p);
      // What put it on the card before v2.5.4.
      expect(
        [for (final s in p.refundSuggestions([copy], const {})) s.purchase.id],
        [purchase.id],
      );

      final q = p.reviewQueue(const {});
      expect(q.refunds, isEmpty);
      expect(q.held.keys, [HoldReason.duplicate]);
      expect(_ids(q.held[HoldReason.duplicate]!), [copy.id]);
      expect(q.sameRefAs[copy.id]!.id, original.id);
    });

    test('a refund nothing holds still gets its suggestion', () async {
      final p = FinanceProvider();
      await p.load();
      final buy = Tx(
        id: 'buy',
        type: TxType.expense,
        categoryId: 'shopping',
        amount: 1200,
        note: 'Gadget Hollow',
        date: DateTime(2026, 10, 1, 18, 30),
        acctKey: _key,
      );
      final back = Tx(
        id: 'back',
        type: TxType.income,
        categoryId: 'other_income',
        amount: 1200,
        note: '',
        smsBody: 'Refund of Rs 1200.00 credited to a/c XX4417. -Plum Bank',
        source: TxSource.sms,
        sender: _inbox,
        acctKey: _key,
        externalRef: '7730150001',
        date: DateTime(2026, 10, 4, 10),
        receivedAt: DateTime(2026, 10, 4, 10),
        pending: true,
      );
      await p.restoreTransactions([buy, back]);

      final q = p.reviewQueue(const {});
      expect(q.sameRefAs, isEmpty);
      expect([
        for (final s in q.refunds) (s.refund.id, s.purchase.id),
      ], [('back', 'buy')]);
      expect(q.rows, isEmpty);
    });

    test('of two pending copies that came in at the same moment, the one '
        'stored first keeps its card', () async {
      final p = FinanceProvider();
      await p.load();
      final at = DateTime(2026, 10, 4, 10, 0, 0, 180);
      Tx back(String id) => Tx(
        id: id,
        type: TxType.income,
        categoryId: 'other_income',
        amount: 1200,
        note: '',
        smsBody: 'Refund of Rs 1200.00 credited to a/c XX4417. -Plum Bank',
        source: TxSource.sms,
        sender: _inbox,
        acctKey: _key,
        externalRef: '7730150002',
        date: at,
        receivedAt: at,
        pending: true,
      );
      await p.restoreTransactions([
        Tx(
          id: 'buy',
          type: TxType.expense,
          categoryId: 'shopping',
          amount: 1200,
          note: 'Gadget Hollow',
          date: DateTime(2026, 10, 1, 18, 30),
          acctKey: _key,
        ),
        back('backA'),
        back('backB'),
      ]);

      final q = p.reviewQueue(const {});
      expect(q.sameRefAs.keys, ['backB']);
      expect(q.sameRefAs['backB']!.id, 'backA');
      expect([for (final s in q.refunds) s.refund.id], ['backA']);
    });

    test('a reference-held withdrawal is not offered as a transfer leg',
        () async {
      final p = await _withAtmRow();
      final copy = await _addAtmCopy(p);
      // The same amount reaching another own account within the pair window.
      await p.addImported([
        ParsedTxn(
          type: TxType.income,
          amount: 2000,
          merchant: '',
          date: copy.date.add(const Duration(minutes: 20)),
          ref: '993301',
          categoryId: 'other_income',
          sender: 'VM-FERNBK',
          rawBody: 'Rs.2000.00 credited to a/c XX8820. Ref 993301. -Fern Bank',
          acctKey: 'FERN:8820',
          arrivedAt: copy.date.add(const Duration(minutes: 20)),
        ),
      ]);
      final credit = p.pendingTransactions.singleWhere(
        (t) => t.type == TxType.income,
      );
      // What put the pair on the Possible transfer card before v2.5.4.
      expect(
        suggestTransferPairs(
          [copy, credit],
          dismissed: const {},
          accountFor: p.accountForKey,
        ),
        hasLength(1),
      );

      final q = p.reviewQueue(const {});
      expect(
        [for (final s in q.pairs) ...[s.out.id, s.incoming.id]],
        isNot(contains(copy.id)),
      );
      expect(_ids(q.held[HoldReason.duplicate]!), [copy.id]);
      expect(q.pending.map((t) => t.id), contains(credit.id));
    });

    test('the line names the holding row nearest in time', () async {
      final p = await _withAtmRow();
      final first = await _addAtmCopy(p);
      final original = p.transactions.single;
      final later = _atmAt.add(const Duration(days: 16, milliseconds: 210));
      expect((await p.addImported([_atm(later)])).$1, 1);
      final second = p.pendingTransactions.singleWhere(
        (t) => t.id != first.id,
      );

      final q = p.reviewQueue(const {});
      // The second copy: 9 days from the first, 16 from the original.
      expect(q.sameRefAs[second.id]!.id, first.id);
      // The first copy: 7 days from the original, 9 from the second.
      expect(q.sameRefAs[first.id]!.id, original.id);
      expect(q.atm, isEmpty);
    });
  });

  group('review sheet', () {
    Widget screen(FinanceProvider p, SettingsProvider s, double scale) =>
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

    /// A held ATM copy, a held refund copy and an amount duplicate (no
    /// reference) on one ledger.
    Future<({FinanceProvider p, Tx atm, Tx refund, Tx dup})> ledger() async {
      final p = await _withAtmRow();
      await _withUnlinkedRefund(p);
      final atm = await _addAtmCopy(p);
      final refund = await _addRefundCopy(p);
      ParsedTxn cafe(DateTime at, String body) => _alert(
        type: TxType.expense,
        amount: 250,
        merchant: 'Lindenleaf Cafe',
        date: at,
        ref: null,
        body: body,
      );
      final cafeAt = DateTime(2026, 7, 13, 12, 5, 0, 140);
      await p.addImported([
        cafe(cafeAt, 'Rs.250.00 debited from a/c XX4417 at Lindenleaf Cafe.'),
      ]);
      // Counts at once: its account has confirmed rows and nothing holds it.
      expect(p.transactions.where((t) => t.amount == 250), hasLength(1));
      await p.addImported([
        cafe(
          cafeAt.add(const Duration(hours: 2, milliseconds: 120)),
          'Rs.250.00 spent on a/c XX4417 at Lindenleaf Cafe.',
        ),
      ]);
      final dup = p.pendingTransactions.singleWhere((t) => t.amount == 250);
      final q = p.reviewQueue(const {});
      expect(
        _ids(q.held[HoldReason.duplicate]!)..sort(),
        [atm.id, refund.id, dup.id]..sort(),
      );
      expect(q.sameRefAs.keys.toSet(), {atm.id, refund.id});
      return (p: p, atm: atm, refund: refund, dup: dup);
    }

    Future<void> open(WidgetTester tester, FinanceProvider p) async {
      tester.view.physicalSize = const Size(720, 3200);
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.reset);
      final s = SettingsProvider();
      await s.load();
      await tester.pumpWidget(screen(p, s, 1.3));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
    }

    String line(double amount, DateTime date) =>
        'Same bank reference as ${fmtMoneyTidy(amount)} on '
        '${fmtDateCompact(DateUtils.dateOnly(date)).replaceAll(' ', '\u{00A0}')}';

    Finder tileOf(String amountText) => find.ancestor(
      of: find.textContaining(amountText),
      matching: find.byType(ListTile),
    );

    testWidgets('a reference-held row shows the line, whole, at 360dp and '
        '1.3x text; an amount duplicate does not', (tester) async {
      final l = await ledger();
      await open(tester, l.p);
      expect(tester.takeException(), isNull);

      expect(find.text('Possible duplicates · 3'), findsOneWidget);
      expect(find.text('Cash withdrawals · 1'), findsNothing);
      expect(find.textContaining('Possible refund'), findsNothing);
      expect(find.textContaining('ATM withdrawal'), findsNothing);
      expect(find.text('Looks like a refund'), findsNothing);

      final atmLine = find.textContaining(
        line(2000, _atmAt),
        findRichText: true,
      );
      final refundLine = find.textContaining(
        line(1500, _refundAt),
        findRichText: true,
      );
      expect(atmLine, findsOneWidget);
      expect(refundLine, findsOneWidget);
      expect(
        find.textContaining('Same bank reference', findRichText: true),
        findsNWidgets(2),
      );
      // Each line sits in its own row, the amount duplicate has none.
      final atmTile = tileOf('−${fmtMoney(2000)}');
      final dupTile = tileOf('−${fmtMoney(250)}');
      expect(
        find.descendant(of: atmTile, matching: atmLine),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: dupTile,
          matching: find.textContaining(
            'Same bank reference',
            findRichText: true,
          ),
        ),
        findsNothing,
      );
      // Nothing cut: the whole line inside the sheet and its row.
      for (final f in [atmLine, refundLine]) {
        final para = tester.renderObject<RenderParagraph>(f);
        expect(para.didExceedMaxLines, isFalse);
        expect(tester.getTopRight(f).dx, lessThanOrEqualTo(360));
      }
      expect(
        tester.getBottomLeft(atmLine).dy,
        lessThanOrEqualTo(tester.getBottomLeft(atmTile).dy),
      );
    });

    testWidgets('Confirm counts a reference-held row as an ordinary row; '
        'Discard removes one', (tester) async {
      final l = await ledger();
      await open(tester, l.p);

      Finder button(String amountText, String tip) =>
          find.descendant(of: tileOf(amountText), matching: find.byTooltip(tip));

      await tester.tap(button('−${fmtMoney(2000)}', 'Confirm'));
      await tester.pumpAndSettle();
      final atm = l.p.transactions.singleWhere((t) => t.id == l.atm.id);
      expect(atm.pending, isFalse);
      expect(atm.pairId, isNull);
      expect(find.text('Possible duplicates · 2'), findsOneWidget);

      await tester.tap(button('+${fmtMoney(1500)}', 'Discard'));
      await tester.pumpAndSettle();
      expect(
        [...l.p.transactions, ...l.p.pendingTransactions].where(
          (t) => t.id == l.refund.id,
        ),
        isEmpty,
      );
      expect(find.text('Possible duplicates · 1'), findsOneWidget);
      expect(
        find.textContaining('Same bank reference', findRichText: true),
        findsNothing,
      );
    });
  });
}
