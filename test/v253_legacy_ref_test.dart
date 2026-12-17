import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/services/review_queue.dart';
import 'package:expense_tracker/services/sms_parser.dart';

import 'ledger_test_files.dart';

// v2.5.3: a row stored before arrival times were kept (no [Tx.receivedAt])
// drops a later alert with its bank reference only when it holds that
// alert's very text, or no text at all. Any other text imports and waits in
// review as a possible duplicate. Every name, number, amount and merchant
// below is invented.

const _inbox = 'VM-HDFCBK';
const _notif = 'HDFC Bank';
const _loanRef = '418827305561';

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

/// The loan instalment alert: one reference every month, the day in the
/// text.
ParsedTxn _instalment(DateTime at, {String sender = _inbox}) => _parse(
  sender,
  'Rs.3,875.00 debited from a/c XX6205 on ${_dmy(at)} to WRENFIELD '
  'LOANS. Ref $_loanRef.',
  at,
);

final _july = DateTime(2026, 7, 5, 9, 12, 33, 410);

/// A ledger holding the July instalment as v2.3.3 stored it, confirmed,
/// imported from [sender].
Future<FinanceProvider> _withOlderRow({String sender = _inbox}) async {
  final p = FinanceProvider();
  await p.load();
  await p.addImported([_withoutArrival(_instalment(_july, sender: sender))]);
  final old = p.pendingTransactions.single;
  expect(old.receivedAt, isNull);
  expect(old.externalRef, _loanRef);
  await p.confirmTransaction(old.id);
  expect(p.pendingTransactions, isEmpty);
  return p;
}

/// Rewrites the stored older row with [edit], then loads the ledger again.
Future<FinanceProvider> _reloadEdited(
  void Function(Map<String, dynamic> row) edit,
) async {
  final rows = jsonDecode((await storedLedger())!) as List;
  final row = rows.cast<Map<String, dynamic>>().single;
  edit(row);
  await writeStoredLedger(jsonEncode(rows));
  final p = FinanceProvider();
  await p.load();
  expect(p.transactions.single.receivedAt, isNull);
  return p;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    setCustomCategories(const []);
    setBuiltinOverrides(const {});
  });

  group('a rescan of the alert an older row holds', () {
    test('drops it after the user moved the row to another date', () async {
      await _withOlderRow();
      // Moved by hand before the app kept the original date ([Tx.smsAt]),
      // so the same-message check no longer finds it by date.
      final p = await _reloadEdited((row) {
        row['date'] = DateTime(2026, 7, 20, 9, 12, 33).toIso8601String();
        row.remove('smsAt');
      });
      final before = jsonEncode(p.exportData()['transactions']);

      expect(await p.addImported([_instalment(_july)]), (0, 0, 0));
      expect(jsonEncode(p.exportData()['transactions']), before);
      expect(p.pendingTransactions, isEmpty);
    });

    test("drops the inbox's copy of a row imported from a notification",
        () async {
      final p = await _withOlderRow(sender: _notif);
      final (added, _, _) = await p.addImported([
        _instalment(_july.add(const Duration(seconds: 3, milliseconds: 215))),
      ]);
      expect(added, 0);
      expect(p.pendingTransactions, isEmpty);
    });
  });

  test('next month\'s instalment with the same reference imports and waits '
      'in review as a possible duplicate', () async {
    final p = await _withOlderRow();
    final august = _july.add(const Duration(days: 30, milliseconds: 180));
    final (added, _, counted) = await p.addImported([_instalment(august)]);
    expect(added, 1);
    expect(counted, 0);

    final row = p.pendingTransactions.single;
    expect(row.externalRef, _loanRef);
    expect(row.receivedAt, august);
    expect(row.smsBody, contains(_dmy(august)));
    final held = p.reviewQueue(const {}).held;
    expect(held.keys, [HoldReason.duplicate]);
    expect([for (final t in held[HoldReason.duplicate]!) t.id], [row.id]);
  });

  test('an older row with no stored text still drops an alert with its '
      'reference', () async {
    await _withOlderRow();
    // As a backup restores it: the alert text left out.
    final p = await _reloadEdited((row) {
      row.remove('smsBody');
      row['note'] = '';
    });
    expect(p.transactions.single.smsBody, isEmpty);

    final (added, _, _) = await p.addImported([
      _instalment(_july.add(const Duration(days: 30, milliseconds: 180))),
    ]);
    expect(added, 0);
    expect(p.pendingTransactions, isEmpty);
  });

  test('two copies of the new alert in one scan import as one row', () async {
    final august = _july.add(const Duration(days: 30, milliseconds: 180));
    for (final copies in [
      // The same message read twice.
      [_instalment(august), _instalment(august)],
      // The inbox's and the notification's copies, seconds apart.
      [
        _instalment(august),
        _instalment(
          august.add(const Duration(seconds: 41, milliseconds: 260)),
          sender: _notif,
        ),
      ],
    ]) {
      SharedPreferences.setMockInitialValues({});
      final p = await _withOlderRow();
      final (added, _, counted) = await p.addImported(copies);
      expect(added, 1, reason: copies.map((c) => c.sender).join(', '));
      expect(counted, 0);
      expect(p.pendingTransactions.single.receivedAt, august);
    }
  });

  test('a row imported since v2.3.4 still drops an alert with its reference '
      'within 3 days', () async {
    final p = FinanceProvider();
    await p.load();
    await p.addImported([_instalment(_july)]);
    final first = p.pendingTransactions.single;
    expect(first.receivedAt, isNotNull);
    await p.confirmTransaction(first.id);

    // Another text (the next day's date in it), the same reference.
    final (added, _, _) = await p.addImported([
      _instalment(_july.add(const Duration(days: 2, milliseconds: 240))),
    ]);
    expect(added, 0);
    expect(p.pendingTransactions, isEmpty);
  });
}
