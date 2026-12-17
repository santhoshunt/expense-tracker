import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:expense_tracker/models/account.dart';
import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/services/backup_crypto.dart';
import 'package:expense_tracker/services/review_queue.dart';
import 'package:expense_tracker/services/sms_parser.dart';
import 'package:expense_tracker/services/stable_hash.dart';
import 'package:expense_tracker/widgets/picker_sheet.dart';

import 'ledger_test_files.dart';

// v2.5.2: hand-assignment keys on a split change and a spam drop, the
// reference rule for a monthly repeat, the end-of-day wording in Test a
// message, a damaged protected backup's wording, and the picker opening at
// the top. Every name, number, amount and merchant below is invented.

const _inbox = 'VM-HDFCBK';
const _notif = 'HDFC Bank';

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

/// The loan instalment alert: one reference every month.
const _loanRef = '552019384417';

ParsedTxn _instalment(DateTime at, {String sender = _inbox}) => _parse(
  sender,
  'Rs.4,250.00 debited from a/c XX4412 on ${_dmy(at)} to HOLLYBANK '
  'FINANCE. Ref $_loanRef.',
  at,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    setCustomCategories(const []);
    setBuiltinOverrides(const {});
  });

  group('hand-assignment keys', () {
    Future<(FinanceProvider, String)> withPocket() async {
      final p = FinanceProvider();
      await p.load();
      final cash = await p.addAccount(name: 'Pocket', type: AccountType.cash);
      return (p, cash);
    }

    Future<Set<String>> keysAfterReload(String accountId) async {
      final again = FinanceProvider();
      await again.load();
      return again.accountById(accountId)!.keys;
    }

    test('a spam rule that drops a hand-assigned import takes its key, and '
        'the Undo puts it back', () async {
      final (p, cash) = await withPocket();
      await p.addImported([
        _parse(
          _inbox,
          'Rs.212.00 debited from a/c XX6630 to LANTERNWICK PROMO',
          DateTime(2026, 8, 4, 18, 22, 41, 305),
        ),
      ]);
      final row = p.pendingTransactions.single;
      await p.assignAccount(row.id, cash);
      expect(p.accountById(cash)!.keys, {'manual:${row.id}'});

      final applied = await p.addRule('LANTERNWICK', kSpamCategoryId);
      expect([for (final t in applied.dropped) t.id], [row.id]);
      expect(p.accountById(cash)!.keys, isEmpty);
      expect(await keysAfterReload(cash), isEmpty);

      await p.restoreEditedTransactions(applied.dropped, reAddMissing: true);
      expect(p.accountForKey('manual:${row.id}')?.id, cash);
      expect(await keysAfterReload(cash), {'manual:${row.id}'});
    });

    test("the add sheet's delete Undo puts the key back", () async {
      final (p, cash) = await withPocket();
      final id = await p.addTransaction(
        type: TxType.expense,
        categoryId: 'food',
        amount: 96,
        note: 'Tea at Birchmoor',
        date: DateTime(2026, 8, 5, 16, 10),
      );
      await p.assignAccount(id, cash);
      final row = p.transactions.firstWhere((t) => t.id == id);
      await p.deleteTransaction(id);
      expect(p.accountById(cash)!.keys, isEmpty);
      // As the sheet's Undo calls it.
      await p.restoreEditedTransactions([row], reAddMissing: true);
      expect(p.accountForKey('manual:$id')?.id, cash);
      expect(await keysAfterReload(cash), {'manual:$id'});
    });

    Future<(FinanceProvider, String, String, String)> splitOnPocket() async {
      final (p, cash) = await withPocket();
      final id = await p.addTransaction(
        type: TxType.expense,
        categoryId: 'shopping',
        amount: 900,
        note: 'Saltmarsh Stores',
        date: DateTime(2026, 8, 6, 11, 30),
      );
      await p.splitTransaction(id, [
        (categoryId: 'shopping', amount: 600),
        (categoryId: 'food', amount: 300),
      ]);
      // Moving one part moves the whole payment, each part on its own key.
      await p.assignAccount(id, cash);
      final parts = p.splitPartsOf(
        p.transactions.firstWhere((t) => t.id == id),
      );
      expect(parts, hasLength(2));
      final part = parts.last.id;
      expect(p.accountById(cash)!.keys, {'manual:$id', 'manual:$part'});
      return (p, cash, id, part);
    }

    test('merging a split takes the dropped part\'s key, and its Undo puts '
        'it back', () async {
      final (p, cash, id, part) = await splitOnPocket();
      final sid = p.transactions.firstWhere((t) => t.id == id).splitId!;
      final change = await p.mergeSplit(sid);
      expect(p.accountById(cash)!.keys, {'manual:$id'});
      expect(await keysAfterReload(cash), {'manual:$id'});

      await p.undoSplitChange(change);
      expect(p.accountById(cash)!.keys, {'manual:$id', 'manual:$part'});
      expect(p.accountForKey('manual:$part')?.id, cash);
      expect(await keysAfterReload(cash), {'manual:$id', 'manual:$part'});
    });

    test('a re-split into fewer parts takes the dropped part\'s key, and its '
        'Undo puts it back', () async {
      final (p, cash) = await withPocket();
      final id = await p.addTransaction(
        type: TxType.expense,
        categoryId: 'shopping',
        amount: 900,
        note: 'Saltmarsh Stores',
        date: DateTime(2026, 8, 6, 11, 30),
      );
      await p.splitTransaction(id, [
        (categoryId: 'shopping', amount: 500),
        (categoryId: 'food', amount: 300),
        (categoryId: 'bills', amount: 100),
      ]);
      // Moved by hand after the split: each part on a key of its own.
      await p.assignAccount(id, cash);
      final parts = p.splitPartsOf(
        p.transactions.firstWhere((t) => t.id == id),
      );
      final part = parts[1].id;
      final third = parts[2].id;
      expect(p.accountById(cash)!.keys, {
        'manual:$id',
        'manual:$part',
        'manual:$third',
      });

      final change = await p.splitTransaction(id, [
        (categoryId: 'shopping', amount: 600),
        (categoryId: 'food', amount: 300),
      ]);
      expect(p.accountById(cash)!.keys, {'manual:$id', 'manual:$part'});
      expect(await keysAfterReload(cash), {'manual:$id', 'manual:$part'});
      await p.undoSplitChange(change);
      expect(p.accountById(cash)!.keys, {
        'manual:$id',
        'manual:$part',
        'manual:$third',
      });
    });

    test('undoing a split after its payment was moved by hand leaves no key '
        'behind', () async {
      final (p, cash) = await withPocket();
      final id = await p.addTransaction(
        type: TxType.expense,
        categoryId: 'shopping',
        amount: 450,
        note: 'Quarry Lane Books',
        date: DateTime(2026, 8, 7, 12, 5),
      );
      final change = await p.splitTransaction(id, [
        (categoryId: 'shopping', amount: 300),
        (categoryId: 'food', amount: 150),
      ]);
      await p.assignAccount(id, cash);
      expect(p.accountById(cash)!.keys, hasLength(2));

      await p.undoSplitChange(change);
      final back = p.transactions.firstWhere((t) => t.id == id);
      expect(back.splitId, isNull);
      expect(back.acctKey, isNull);
      expect(p.accountById(cash)!.keys, isEmpty);
      expect(await keysAfterReload(cash), isEmpty);
    });
  });

  group('a bank reference used again', () {
    /// A ledger whose loan account has a confirmed row: the first
    /// instalment, arriving at [first], confirmed by hand.
    Future<FinanceProvider> afterFirst(DateTime first) async {
      final p = FinanceProvider();
      await p.load();
      await p.addImported([_instalment(first)]);
      final row = p.pendingTransactions.single;
      expect(row.receivedAt, isNotNull);
      await p.confirmTransaction(row.id);
      expect(p.pendingTransactions, isEmpty);
      return p;
    }

    /// What happened to the alert arriving at [at]: dropped, held for
    /// review, or counted at once.
    Future<String> outcome(FinanceProvider p, DateTime at) async {
      final (added, _, counted) = await p.addImported([_instalment(at)]);
      if (added == 0) return 'dropped';
      return counted == 1 ? 'counted' : 'held';
    }

    test('a monthly repeat counts at once', () async {
      final p = await afterFirst(DateTime(2026, 7, 5, 9, 12, 33, 410));
      expect(await outcome(p, DateTime(2026, 8, 5, 9, 14, 2, 120)), 'counted');
      expect(await outcome(p, DateTime(2026, 9, 5, 9, 11, 47, 655)), 'counted');
      expect(p.pendingTransactions, isEmpty);
      expect(p.transactions, hasLength(3));
    });

    test('25 calendar days apart counts and 24 waits, whatever the clock '
        'times', () async {
      // 24 days and 20 minutes, over 25 calendar days.
      final late = await afterFirst(DateTime(2026, 7, 1, 23, 50, 11, 250));
      expect(
        await outcome(late, DateTime(2026, 7, 26, 0, 10, 7, 125)),
        'counted',
      );

      SharedPreferences.setMockInitialValues({});
      // 24 days and 23 hours 40 minutes, over 24 calendar days.
      final early = await afterFirst(DateTime(2026, 7, 1, 0, 10, 11, 250));
      expect(
        await outcome(early, DateTime(2026, 7, 25, 23, 50, 7, 125)),
        'held',
      );
    });

    test('a copy of one alert is dropped within 3 days and held for review '
        'from 4 to 24 days', () async {
      final first = DateTime(2026, 7, 5, 9, 12, 33, 410);
      final copies = <(Duration, String)>[
        (const Duration(minutes: 2), 'dropped'),
        (const Duration(days: 2), 'dropped'),
        (const Duration(days: 4), 'held'),
        (const Duration(days: 7), 'held'),
        (const Duration(days: 24), 'held'),
      ];
      for (final (gap, expected) in copies) {
        SharedPreferences.setMockInitialValues({});
        final p = await afterFirst(first);
        expect(await outcome(p, first.add(gap)), expected, reason: '$gap');
      }
    });

    test("the notification's copy of the alert is dropped", () async {
      final first = DateTime(2026, 7, 5, 9, 12, 33, 410);
      final p = await afterFirst(first);
      final (added, _, _) = await p.addImported([
        _instalment(
          first.add(const Duration(seconds: 40)),
          sender: _notif,
        ),
      ]);
      expect(added, 0);
    });

    test('a weekly repeat keeps waiting for review', () async {
      final p = await afterFirst(DateTime(2026, 7, 5, 9, 12, 33, 410));
      expect(await outcome(p, DateTime(2026, 7, 12, 9, 13, 5, 220)), 'held');
      expect(await outcome(p, DateTime(2026, 7, 19, 9, 10, 51, 730)), 'held');
    });

    test('two months read in one scan both count', () async {
      final p = FinanceProvider();
      await p.load();
      // A confirmed row on the account first, with no reference.
      await p.addImported([
        _parse(
          _inbox,
          'Rs.180.00 debited from a/c XX4412 to MOSSGATE PHARMACY',
          DateTime(2026, 6, 20, 17, 2, 9, 515),
        ),
      ]);
      await p.confirmTransaction(p.pendingTransactions.single.id);
      final (added, _, counted) = await p.addImported([
        _instalment(DateTime(2026, 7, 5, 9, 12, 33, 410)),
        _instalment(DateTime(2026, 8, 5, 9, 14, 2, 120)),
      ]);
      expect(added, 2);
      expect(counted, 2);
    });

    // v2.5.3: the older row drops only an alert with its very text (a
    // rescan, test/v253_legacy_ref_test.dart); another month's text imports
    // and waits for review.
    test('a row stored before arrival times were kept holds a later alert '
        'with its reference for review', () async {
      final p = FinanceProvider();
      await p.load();
      await p.addImported([
        _withoutArrival(_instalment(DateTime(2026, 7, 5, 9, 12, 33, 410))),
      ]);
      final old = p.pendingTransactions.single;
      expect(old.receivedAt, isNull);
      await p.confirmTransaction(old.id);
      final (added, _, counted) = await p.addImported([
        _instalment(DateTime(2026, 8, 14, 9, 14, 2, 120)),
      ]);
      expect(added, 1);
      expect(counted, 0);
      expect(p.reviewQueue(const {}).held.keys, [HoldReason.duplicate]);
    });

    test('rows with no arrival time are held for review even a month '
        'apart', () async {
      final p = FinanceProvider();
      await p.load();
      await p.addImported([
        _parse(
          _inbox,
          'Rs.180.00 debited from a/c XX4412 to MOSSGATE PHARMACY',
          DateTime(2026, 6, 20, 17, 2, 9, 515),
        ),
      ]);
      await p.confirmTransaction(p.pendingTransactions.single.id);
      final (added, _, counted) = await p.addImported([
        _withoutArrival(_instalment(DateTime(2026, 7, 5, 9, 12, 33, 410))),
        _withoutArrival(_instalment(DateTime(2026, 8, 5, 9, 14, 2, 120))),
      ]);
      expect(added, 2);
      expect(counted, 0);
      expect(
        p.pendingTransactions.where((t) => t.externalRef == _loanRef),
        hasLength(2),
      );
    });
  });

  group('deleted alerts across a time-zone change', () {
    /// Alerts with no usable date in the text: the old rule dated them by
    /// their arrival alone, milliseconds and all.
    List<ParsedTxn> undated() => [
      _parse(
        _inbox,
        'Rs.1,315.00 spent on Card XX5283 at TIDEWELL BOOKS. Avl Lmt '
            'Rs.38,685.00',
        DateTime(2026, 3, 15, 11, 3, 9, 877),
      ),
      _parse(
        _notif,
        'Rs.274.00 debited from a/c XX7719 to GORSEDALE MEDS',
        DateTime(2026, 3, 16, 8, 15, 33, 618),
      ),
      _parse(
        _inbox,
        'Rs.2,050.00 debited from a/c XX7719 to ASHCOMBE GAS. Ref '
            '771209345518',
        DateTime(2026, 3, 16, 19, 40, 2, 41),
      ),
    ];

    /// The stored ledger as a phone in another time zone reads it back: the
    /// local wall-time fields moved by [shift], the epoch field as it was.
    String readInAnotherZone(String raw, Duration shift) {
      final rows = jsonDecode(raw) as List;
      for (final r in rows.cast<Map<String, dynamic>>()) {
        for (final k in ['date', 'smsAt']) {
          final v = r[k];
          if (v is String) {
            r[k] = DateTime.parse(v).add(shift).toIso8601String();
          }
        }
      }
      return jsonEncode(rows);
    }

    Future<String> storedLedgerText() async => (await storedLedger())!;

    for (final legacy in [true, false]) {
      final kind = legacy ? 'An older row' : 'A row imported since v2.3.4';
      for (final shift in const [
        Duration(hours: -3, minutes: -45),
        Duration(hours: 9, minutes: 30),
      ]) {
        test('$kind dated by its arrival, deleted after a change of $shift, '
            'stays deleted', () async {
          final alerts = undated();
          for (final p in alerts) {
            expect(p.legacyDate!.isAtSameMomentAs(p.arrivedAt!), isTrue);
          }
          final first = FinanceProvider();
          await first.load();
          await first.addImported([
            for (final p in alerts) legacy ? _withoutArrival(p) : p,
          ]);
          expect(first.pendingTransactions, hasLength(3));
          final raw = await storedLedgerText();
          SharedPreferences.setMockInitialValues({
            'transactions_v1': readInAnotherZone(raw, shift),
          });
          final p = FinanceProvider();
          await p.load();
          expect(p.pendingTransactions, hasLength(3));
          for (final t in [...p.pendingTransactions]) {
            await p.deleteTransaction(t.id);
          }
          expect(await p.addImported(undated()), (0, 0, 0));
          // And on the next launch, from what was saved.
          final again = FinanceProvider();
          await again.load();
          expect(await again.addImported(undated()), (0, 0, 0));
        });
      }
    }

    test('the hash taken in parts is the stored one', () {
      // FNV-1a 64-bit test vectors.
      expect(stableHash(''), 'cbf29ce484222325');
      expect(stableHash('a'), 'af63dc4c8601ec8c');
      for (final (head, tail) in [
        ('m|VM-HDFCBK|', '1773552789877|Rs.1,315.00 spent ₹'),
        ('a|HDFC Bank|', '1773629133618|expense|27400'),
        ('', ''),
      ]) {
        final whole = stableHash('$head$tail');
        expect(
          stableHashMore(stableHashStart(head), utf8.encode(tail)),
          stableHashValue(whole),
        );
      }
      expect(stableHashValue('not a hash'), isNull);
      expect(stableHashValue('zzzzzzzzzzzzzzzz'), isNull);
    });

    test('another payment with the same text a few minutes after a deleted '
        'older row still imports', () async {
      final alert = undated().first;
      final old = FinanceProvider();
      await old.load();
      await old.addImported([_withoutArrival(alert)]);
      final raw = await storedLedgerText();
      SharedPreferences.setMockInitialValues({
        'transactions_v1': readInAnotherZone(
          raw,
          const Duration(hours: 5, minutes: 30),
        ),
      });
      final p = FinanceProvider();
      await p.load();
      await p.deleteTransaction(p.pendingTransactions.single.id);
      final later = _parse(
        _inbox,
        alert.rawBody,
        alert.arrivedAt!.add(const Duration(minutes: 47, milliseconds: 311)),
      );
      final (added, _, _) = await p.addImported([later]);
      expect(added, 1);
    });
  });

  group('Test a message', () {
    const body =
        'Rs.640.00 debited from a/c XX3361 on 05-07-26 to NIGHTOWL DINER.';

    test('an end-of-day stamp says the bank gave no time', () {
      final text = SmsTxnParser.explain(
        _inbox,
        body,
        DateTime(2026, 7, 6, 0, 5, 12),
      );
      expect(
        text,
        contains(
          '(date from the message; the bank gave no time, so the end of '
          'that day)',
        ),
      );
      expect(text, isNot(contains('time of arrival')));
      expect(text, isNot(contains('—')));
      expect(text, isNot(contains('–')));
    });

    test('a later arrival keeps the arrival time wording', () {
      expect(
        SmsTxnParser.explain(_inbox, body, DateTime(2026, 7, 6, 8, 30)),
        contains('(date from the message, time of arrival)'),
      );
      expect(
        SmsTxnParser.explain(
          _inbox,
          'Rs.199.00 debited from a/c XX3361 to FERNHILL MEDS',
          DateTime(2026, 7, 6, 8, 30),
        ),
        contains('(time of arrival)'),
      );
    });
  });

  group('a damaged protected backup', () {
    setUp(() => BackupPassphrase.iterations = 1000);
    tearDown(() => BackupPassphrase.iterations = kBackupKdfIterations);

    Future<Map<String, dynamic>> sealed() async {
      final p = FinanceProvider();
      await p.load();
      await p.addTransaction(
        type: TxType.expense,
        categoryId: 'food',
        amount: 211.5,
        note: 'Wrenfield Deli',
        date: DateTime(2026, 9, 3, 13),
      );
      await BackupPassphrase.turnOn('amber trellis 4471');
      final envelope = await BackupPassphrase.sealIfOn(p.exportData());
      await BackupPassphrase.turnOff();
      return envelope;
    }

    Future<PassphraseNeededException> locked(Map<String, dynamic> e) async {
      try {
        await BackupPassphrase.open(e);
      } on PassphraseNeededException catch (x) {
        return x;
      }
      throw StateError('not locked');
    }

    test('a failed check names both a wrong passphrase and a damaged '
        'file', () async {
      final envelope = await sealed();
      final bytes = base64Decode(envelope['data'] as String);
      bytes[bytes.length ~/ 2] ^= 0x01;
      final changed = {...envelope, 'data': base64Encode(bytes)};
      await expectLater(
        () async => (await locked(changed)).open('amber trellis 4471'),
        throwsA(
          isA<WrongPassphraseException>().having(
            (e) => e.toString(),
            'message',
            'That passphrase does not open this backup, or the file is '
                'damaged.',
          ),
        ),
      );
    });

    test('an unreadable envelope says the file is damaged', () async {
      final envelope = await sealed();
      for (final broken in [
        {...envelope, 'data': 'not base64 at all!'},
        {...envelope, 'nonce': base64Encode([1, 2, 3])},
        {...envelope}..remove('salt'),
      ]) {
        await expectLater(
          BackupPassphrase.open(broken),
          throwsA(
            isA<FormatException>().having(
              (e) => e.message,
              'message',
              'This protected backup is damaged.',
            ),
          ),
        );
      }
    });
  });

  group('picker opening', () {
    final many = [
      for (var i = 0; i < 40; i++)
        PickerItem(value: 'v$i', label: 'Option number $i'),
    ];

    Future<void> open(WidgetTester tester, String selected) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showPickerSheet<String>(
                  context: context,
                  title: 'Show on the heatmap',
                  items: many,
                  selected: selected,
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
    }

    Finder list() => find.descendant(
      of: find.byType(BottomSheet),
      matching: find.byType(ListView),
    );

    double offset(WidgetTester tester) => tester
        .state<ScrollableState>(
          find.descendant(of: list(), matching: find.byType(Scrollable)).first,
        )
        .position
        .pixels;

    testWidgets('a pick that shows at the top leaves the list at the top', (
      tester,
    ) async {
      await open(tester, 'v3');
      expect(find.text('Option number 3'), findsOneWidget);
      final view = tester.getRect(list());
      final row = tester.getRect(find.text('Option number 3'));
      expect(row.bottom, lessThanOrEqualTo(view.bottom));
      expect(offset(tester), 0);
    });

    testWidgets('a pick further down scrolls only until it shows at the '
        'bottom', (tester) async {
      await open(tester, 'v35');
      final view = tester.getRect(list());
      final row = tester.getRect(find.text('Option number 35'));
      expect(row.top, greaterThanOrEqualTo(view.top));
      expect(row.bottom, lessThanOrEqualTo(view.bottom));
      // The row's own padding below the label, and no more.
      expect(view.bottom - row.bottom, lessThan(30));
    });

    testWidgets('drawn edge to edge, a far pick opens above the system bar, '
        'a near one at the top, and the last row scrolls clear of it', (
      tester,
    ) async {
      // A 24 logical pixel bar at the bottom.
      final bar = 24 * tester.view.devicePixelRatio;
      tester.view.viewPadding = FakeViewPadding(bottom: bar);
      tester.view.padding = FakeViewPadding(bottom: bar);
      addTearDown(tester.view.reset);
      final line = tester.view.physicalSize.height / tester.view.devicePixelRatio
          - 24;

      await open(tester, 'v35');
      final label = tester.getRect(find.text('Option number 35'));
      final tick = tester.getRect(find.byIcon(Icons.check_circle));
      expect(label.bottom, lessThanOrEqualTo(line));
      expect(tick.bottom, lessThanOrEqualTo(line));
      expect(line - label.bottom, lessThan(30));

      // The last row, scrolled as far as it goes, sits above the bar.
      await tester.drag(list(), const Offset(0, -5000));
      await tester.pumpAndSettle();
      expect(
        tester.getRect(find.text('Option number 39')).bottom,
        lessThanOrEqualTo(line),
      );

      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();
      await open(tester, 'v3');
      expect(offset(tester), 0);
    });
  });
}
