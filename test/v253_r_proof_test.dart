import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/services/review_queue.dart';
import 'package:expense_tracker/services/sms_parser.dart';

import 'ledger_test_files.dart';

// Reviewer's proof tests for the v2.5.3 change to [refSeen]: a row stored
// before arrival times were kept drops an alert with its reference only
// when it holds that alert's very text, or none.
//
// Groups:
//  * "BUG" tests are written for the correct behaviour and fail now.
//  * "PRE-EXISTING" tests show the same mechanism against a newer row; they
//    fail now and failed before the change too.
//  * "COST" tests pass and record a duplicate held for review.
//  * "SAFE" tests pass and record cases the change handles.
//
// Every name, number, amount and merchant below is invented.

const _inbox = 'VM-HDFCBK';
const _notif = 'HDFC Bank';
const _key = 'HDFC:6205';

/// A bank alert built by hand, as refund_core_test.dart does. [arrived]
/// null makes the row it imports a row with no arrival time, as v2.3.3
/// stored it.
ParsedTxn _alert({
  required TxType type,
  required double amount,
  required String merchant,
  required DateTime date,
  required String? ref,
  required String sender,
  required String body,
  DateTime? arrived,
}) => ParsedTxn(
  type: type,
  amount: amount,
  merchant: merchant,
  date: date,
  ref: ref,
  categoryId: type == TxType.expense ? 'other_expense' : 'other_income',
  sender: sender,
  rawBody: body,
  acctKey: _key,
  arrivedAt: arrived,
);

ParsedTxn _parse(String sender, String body, DateTime at) {
  final p = SmsTxnParser.parse(sender, body, at, relaxedSender: true);
  if (p == null) throw StateError('fixture does not parse: $body');
  return p;
}

/// [p] as v2.3.3 and earlier handed it over: no arrival time.
ParsedTxn _withoutArrival(ParsedTxn p) => ParsedTxn(
  type: p.type,
  amount: p.amount,
  merchant: p.merchant,
  date: p.legacyDate ?? p.date,
  ref: p.ref,
  categoryId: p.categoryId,
  sender: p.sender,
  rawBody: p.rawBody,
  spamSuspect: p.spamSuspect,
  acctKey: p.acctKey,
  balanceAfter: p.balanceAfter,
  isCard: p.isCard,
  isDebitCard: p.isDebitCard,
);

String _dmy(DateTime d) =>
    '${d.day.toString().padLeft(2, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-'
    '${(d.year % 100).toString().padLeft(2, '0')}';

const _loanRef = '630918274455';

ParsedTxn _instalment(DateTime at, {String sender = _inbox}) => _parse(
  sender,
  'Rs.2,615.00 debited from a/c XX6205 on ${_dmy(at)} to TARNBROOK '
  'HOUSING. Ref $_loanRef.',
  at,
);

final _july = DateTime(2026, 7, 5, 9, 12, 33, 410);

/// A ledger holding the July instalment as v2.3.3 stored it, confirmed.
Future<FinanceProvider> _withOlderInstalment() async {
  final p = FinanceProvider();
  await p.load();
  await p.addImported([_withoutArrival(_instalment(_july))]);
  final old = p.pendingTransactions.single;
  expect(old.receivedAt, isNull);
  await p.confirmTransaction(old.id);
  expect(p.pendingTransactions, isEmpty);
  return p;
}

// --- refund fixtures --------------------------------------------------------

const _refundRef = '6620194473';
final _buyAt = DateTime(2026, 7, 1, 11, 20, 5, 310);
final _refundAt = DateTime(2026, 7, 9, 16, 4, 41, 520);
const _buyBody =
    'Rs.1500.00 debited from a/c XX6205 on 01-07-26 at Quillon Store.';
// The notification's copy, cut short after the reference.
const _refundCut =
    'Refund of Rs.1500.00 from Quillon Store on 09-07-26. Credited to a/c '
    'XX6205. Ref $_refundRef';
// The inbox's copy of the same SMS, whole.
const _refundFull = '$_refundCut. -HDFC Bank';

/// A confirmed purchase and a confirmed, unlinked refund row for it. With
/// [legacy] the refund row has no arrival time (stored by v2.3.3) and came
/// from the notification; otherwise it came from the inbox since v2.3.4.
Future<FinanceProvider> _withUnlinkedRefund({
  required bool legacy,
  bool unlink = true,
}) async {
  final p = FinanceProvider();
  await p.load();
  await p.addImported([
    _alert(
      type: TxType.expense,
      amount: 1500,
      merchant: 'Quillon Store',
      date: _buyAt,
      ref: null,
      sender: _inbox,
      body: _buyBody,
      arrived: _buyAt,
    ),
  ]);
  await p.confirmAllPending();
  await p.addImported([
    _alert(
      type: TxType.income,
      amount: 1500,
      merchant: 'Quillon Store',
      date: _refundAt,
      ref: _refundRef,
      sender: legacy ? _notif : _inbox,
      body: legacy ? _refundCut : _refundFull,
      arrived: legacy ? null : _refundAt,
    ),
  ]);
  await p.confirmAllPending();
  final back = p.transactions.singleWhere((t) => t.type == TxType.income);
  // The user tapped Unlink (or the refund predates linking).
  if (unlink) await p.unlinkRefund(back.id);
  final now = p.transactions.singleWhere((t) => t.type == TxType.income);
  expect(now.refundOf, unlink ? isNull : isNotNull);
  expect(now.pending, isFalse);
  expect(now.receivedAt == null, legacy);
  return p;
}

// --- ATM fixtures -----------------------------------------------------------

const _atmRef = '771204588301';
final _atmAt = DateTime(2026, 7, 5, 19, 2, 13, 640);
const _atmCut =
    'Rs.2000.00 withdrawn at ATM from a/c XX6205 on 05-07-26. '
    'RRN $_atmRef';
const _atmFull = '$_atmCut. -HDFC Bank';

/// A confirmed ATM withdrawal row. With [legacy] it has no arrival time and
/// came from the notification; otherwise it came from the inbox.
Future<FinanceProvider> _withAtmRow({required bool legacy}) async {
  final p = FinanceProvider();
  await p.load();
  await p.addImported([
    _alert(
      type: TxType.expense,
      amount: 2000,
      merchant: 'ATM',
      date: _atmAt,
      ref: _atmRef,
      sender: legacy ? _notif : _inbox,
      body: legacy ? _atmCut : _atmFull,
      arrived: legacy ? null : _atmAt,
    ),
  ]);
  await p.confirmAllPending();
  expect(p.pendingTransactions, isEmpty);
  expect(p.transactions.single.receivedAt == null, legacy);
  await p.setAtmAutoMove(true);
  return p;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    setCustomCategories(const []);
    setBuiltinOverrides(const {});
  });

  group('BUG: a copy of an older row that the change now lets in counts at '
      'once', () {
    test('BUG: the inbox copy of an older unlinked refund row from a '
        'notification is linked and counted past the duplicate hold',
        () async {
      final p = await _withUnlinkedRefund(legacy: true);
      // v2.5.2 dropped this copy (the older row's reference); now it
      // imports. The duplicate hold would keep it in review, but the sure
      // refund link runs first.
      final (_, _, counted) = await p.addImported([
        _alert(
          type: TxType.income,
          amount: 1500,
          merchant: 'Quillon Store',
          date: _refundAt.add(const Duration(seconds: 3, milliseconds: 215)),
          ref: _refundRef,
          sender: _inbox,
          body: _refundFull,
          arrived: _refundAt.add(const Duration(seconds: 3, milliseconds: 215)),
        ),
      ]);
      expect(counted, 0, reason: 'a copy of a stored refund must not count');
      expect(p.transactions.where((t) => t.refundOf != null), isEmpty);
    });

    test('BUG: with ATM moves on, the inbox copy of an older ATM row from a '
        'notification is moved to Cash and counted past the duplicate hold',
        () async {
      final p = await _withAtmRow(legacy: true);
      final copyAt = _atmAt.add(const Duration(seconds: 4, milliseconds: 180));
      final (_, _, counted) = await p.addImported([
        _alert(
          type: TxType.expense,
          amount: 2000,
          merchant: 'ATM',
          date: copyAt,
          ref: _atmRef,
          sender: _inbox,
          body: _atmFull,
          arrived: copyAt,
        ),
      ]);
      expect(counted, 0, reason: 'a copy of a stored withdrawal must not count');
      expect(
        p.transactions.where(
          (t) => t.externalRef == _atmRef && t.receivedAt != null,
        ),
        everyElement(predicate<Tx>((t) => t.pending && t.pairId == null)),
      );
    });
  });

  group('PRE-EXISTING: the same two paths skip the hold for a newer row too',
      () {
    test('PRE-EXISTING: a same-reference refund 7 days after a newer '
        'unlinked refund is linked and counted past the duplicate hold',
        () async {
      final p = await _withUnlinkedRefund(legacy: false);
      final later = _refundAt.add(const Duration(days: 7, milliseconds: 140));
      final (added, _, counted) = await p.addImported([
        _alert(
          type: TxType.income,
          amount: 1500,
          merchant: 'Quillon Store',
          date: later,
          ref: _refundRef,
          sender: _inbox,
          body:
              'Refund of Rs.1500.00 from Quillon Store on ${_dmy(later)}. '
              'Credited to a/c XX6205. Ref $_refundRef. -HDFC Bank',
          arrived: later,
        ),
      ]);
      expect(added, 1);
      // _refHolds holds a same-reference row 4 to 24 days apart.
      expect(counted, 0);
    });

    test('PRE-EXISTING: with ATM moves on, a same-reference withdrawal 7 '
        'days after a newer one is moved to Cash past the duplicate hold',
        () async {
      final p = await _withAtmRow(legacy: false);
      final later = _atmAt.add(const Duration(days: 7, milliseconds: 260));
      final (added, _, counted) = await p.addImported([
        _alert(
          type: TxType.expense,
          amount: 2000,
          merchant: 'ATM',
          date: later,
          ref: _atmRef,
          sender: _inbox,
          body:
              'Rs.2000.00 withdrawn at ATM from a/c XX6205 on '
              '${_dmy(later)}. RRN $_atmRef. -HDFC Bank',
          arrived: later,
        ),
      ]);
      expect(added, 1);
      expect(counted, 0);
    });
  });

  group('COST: held for review where v2.5.2 dropped', () {
    test('COST: the inbox copy of an older notification row whose text was '
        'cut short is held as a possible duplicate', () async {
      final p = FinanceProvider();
      await p.load();
      final full = _instalment(_july);
      // The notification's text, cut after the reference.
      final cut = full.rawBody.substring(0, full.rawBody.length - 1);
      expect(cut, endsWith(_loanRef));
      await p.addImported([
        _alert(
          type: TxType.expense,
          amount: full.amount,
          merchant: full.merchant,
          date: full.legacyDate ?? full.date,
          ref: _loanRef,
          sender: _notif,
          body: cut,
        ),
      ]);
      final old = p.pendingTransactions.single;
      expect(old.receivedAt, isNull);
      await p.confirmTransaction(old.id);

      final copy = _instalment(
        _july.add(const Duration(seconds: 3, milliseconds: 215)),
      );
      expect(copy.ref, _loanRef);
      final (added, _, counted) = await p.addImported([copy]);
      expect(added, 1, reason: 'v2.5.2 dropped this copy');
      expect(counted, 0);
      final held = p.reviewQueue(const {}).held;
      expect(held.keys, [HoldReason.duplicate]);
    });

    test('COST: the rewritten v2.5.2 test row is held for the duplicate '
        'reason, not some other one', () async {
      final p = await _withOlderInstalment();
      final (added, _, counted) = await p.addImported([
        _instalment(DateTime(2026, 8, 14, 9, 14, 2, 120)),
      ]);
      expect(added, 1);
      expect(counted, 0);
      expect(p.reviewQueue(const {}).held.keys, [HoldReason.duplicate]);
    });
  });

  group('SAFE', () {
    test('SAFE: a backup round trip leaves the older row without text, so a '
        'rescan and next month both drop (the accepted limit)', () async {
      final p = await _withOlderInstalment();
      final data =
          jsonDecode(jsonEncode(p.exportData())) as Map<String, dynamic>;
      await p.importData(data, replace: true);
      final row = p.transactions.single;
      expect(row.receivedAt, isNull);
      expect(row.smsBody, isEmpty);
      expect(row.externalRef, _loanRef);

      expect((await p.addImported([_instalment(_july)])).$1, 0);
      final august = _july.add(const Duration(days: 30, milliseconds: 180));
      expect((await p.addImported([_instalment(august)])).$1, 0);
      expect(p.transactions, hasLength(1));
    });

    test('SAFE: a linked older refund leaves its purchase nothing to '
        'refund, so the inbox copy is only held for review', () async {
      final p = await _withUnlinkedRefund(legacy: true, unlink: false);
      final at = _refundAt.add(const Duration(seconds: 3, milliseconds: 215));
      final (added, _, counted) = await p.addImported([
        _alert(
          type: TxType.income,
          amount: 1500,
          merchant: 'Quillon Store',
          date: at,
          ref: _refundRef,
          sender: _inbox,
          body: _refundFull,
          arrived: at,
        ),
      ]);
      expect(added, 1, reason: 'v2.5.2 dropped this copy');
      expect(counted, 0);
      final copy = p.pendingTransactions.single;
      expect(copy.refundOf, isNull);
      expect(p.reviewQueue(const {}).held.keys, [HoldReason.duplicate]);
    });

    test('SAFE: an older row with a user note, through a backup round trip, '
        'still drops next month: the check reads the alert text, not the '
        'note', () async {
      final p = await _withOlderInstalment();
      await p.updateTransaction(
        p.transactions.single.copyWith(note: 'house loan'),
      );
      final data =
          jsonDecode(jsonEncode(p.exportData())) as Map<String, dynamic>;
      await p.importData(data, replace: true);
      final row = p.transactions.single;
      expect(row.smsBody, isEmpty);
      expect(row.note, 'house loan');
      expect(row.smsText, 'house loan');
      final august = _july.add(const Duration(days: 30, milliseconds: 180));
      expect((await p.addImported([_instalment(august)])).$1, 0);
    });

    test("SAFE: the user's edits to an older row (note, amount, date, "
        'category) keep its rescan dropped and next month held', () async {
      final p = await _withOlderInstalment();
      final old = p.transactions.single;
      await p.updateTransaction(
        old.copyWith(
          note: 'house loan',
          amount: 2600,
          date: DateTime(2026, 7, 2, 10),
          categoryId: 'bills',
        ),
      );
      final edited = p.transactions.single;
      expect(edited.smsBody, old.smsBody);
      expect(edited.amount, 2600);

      expect((await p.addImported([_instalment(_july)])).$1, 0);
      final august = _july.add(const Duration(days: 31, milliseconds: 220));
      final (added, _, counted) = await p.addImported([_instalment(august)]);
      expect(added, 1);
      expect(counted, 0);
    });

    test('SAFE: a split older row keeps its text and reference on the '
        'anchor; its parts carry neither', () async {
      final p = await _withOlderInstalment();
      final old = p.transactions.single;
      await p.splitTransaction(old.id, const [
        (categoryId: 'bills', amount: 2000),
        (categoryId: 'shopping', amount: 615),
      ]);
      expect(p.transactions, hasLength(2));
      final anchor = p.transactions.firstWhere((t) => t.id == old.id);
      expect(anchor.smsBody, old.smsBody);
      expect(anchor.externalRef, _loanRef);
      final part = p.transactions.firstWhere((t) => t.id != old.id);
      expect(part.externalRef, isNull);
      expect(part.source, TxSource.manual);

      expect((await p.addImported([_instalment(_july)])).$1, 0);
      final august = _july.add(const Duration(days: 30, milliseconds: 180));
      final (added, _, counted) = await p.addImported([_instalment(august)]);
      expect(added, 1);
      expect(counted, 0);
    });

    // The drop here comes from the same-message check; the proof is the
    // trim assertion: stored and incoming text agree.
    test('SAFE: the parser trims surrounding blanks, so the stored text and '
        'the incoming text agree', () async {
      final p = await _withOlderInstalment();
      final body = p.transactions.single.smsBody;
      final padded = _parse(_inbox, '  $body\n', _july);
      expect(padded.rawBody, body);
      expect(await p.addImported([padded]), (0, 0, 0));
    });

    test('SAFE: a reloaded older row compares the same text (a stored '
        'ledger read back)', () async {
      await _withOlderInstalment();
      final rows = jsonDecode((await storedLedger())!) as List;
      // Re-dated by hand before the original date was kept.
      final row = rows.cast<Map<String, dynamic>>().single;
      row['date'] = DateTime(2026, 6, 28, 8).toIso8601String();
      row.remove('smsAt');
      await writeStoredLedger(jsonEncode(rows));
      final p = FinanceProvider();
      await p.load();
      expect(p.transactions.single.receivedAt, isNull);
      expect(await p.addImported([_instalment(_july)]), (0, 0, 0));
    });
  });
}
