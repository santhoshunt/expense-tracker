import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:expense_tracker/models/account.dart';
import 'package:expense_tracker/models/reminder.dart';
import 'package:expense_tracker/models/spend_budget.dart';
import 'package:expense_tracker/models/subscription_cycle.dart';
import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/services/review_queue.dart';
import 'package:expense_tracker/services/sms_parser.dart';
import 'package:expense_tracker/utils/dates.dart';

import 'ledger_test_files.dart';

// v2.6.1 logic review: scratch proofs. Every sender, number, name, amount
// and merchant below is invented.

const _sender = 'VM-ZQXBNK';
const _cardKey = 'ZQX:8812';
const _bankKey = 'ZQX:4417';
const _debitKey = 'ZQX:5603';

ParsedTxn _alert({
  required String key,
  required double amount,
  required String merchant,
  required DateTime date,
  required String body,
  TxType type = TxType.expense,
  String? ref,
  bool card = false,
  bool debit = false,
  String sender = _sender,
}) => ParsedTxn(
  type: type,
  amount: amount,
  merchant: merchant,
  date: date,
  ref: ref,
  categoryId: type == TxType.expense ? 'other_expense' : 'other_income',
  sender: sender,
  rawBody: body,
  acctKey: key,
  isCard: card,
  isDebitCard: debit,
  arrivedAt: date,
);

ParsedTxn _cardSpend(double amount, String merchant, DateTime at) => _alert(
  key: _cardKey,
  amount: amount,
  merchant: merchant,
  date: at,
  card: true,
  body: 'Rs.${amount.toStringAsFixed(2)} spent on Zqx Card XX8812 at $merchant.',
);

ParsedTxn _bankSpend(double amount, String merchant, DateTime at) => _alert(
  key: _bankKey,
  amount: amount,
  merchant: merchant,
  date: at,
  body: 'Rs.${amount.toStringAsFixed(2)} debited from a/c XX4417 at $merchant.',
);

ParsedTxn _debitSpend(double amount, String merchant, DateTime at) => _alert(
  key: _debitKey,
  amount: amount,
  merchant: merchant,
  date: at,
  debit: true,
  body:
      'Zqx Bank Debit Card XX5603 used for Rs.${amount.toStringAsFixed(2)} '
      'at $merchant.',
);

final _first = DateTime(2026, 7, 2, 10, 15, 4, 120);
final _later = DateTime(2026, 7, 9, 18, 40, 12, 260);

Future<FinanceProvider> _loaded() async {
  final p = FinanceProvider();
  await p.load();
  return p;
}

Future<(FinanceProvider, Account)> _closedCard() async {
  final p = await _loaded();
  await p.addImported([_cardSpend(300, 'Larkspur Books', _first)]);
  await p.confirmAllPending();
  await p.closeAccount(p.accountForKey(_cardKey)!.id);
  return (p, p.accountForKey(_cardKey)!);
}

HoldReason? _reasonOf(FinanceProvider p, String id) {
  for (final e in p.reviewQueue(const {}).held.entries) {
    if (e.value.any((t) => t.id == id)) return e.key;
  }
  return null;
}

Tx _row(FinanceProvider p, String id) => [
  ...p.transactions,
  ...p.pendingTransactions,
].singleWhere((t) => t.id == id);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    setCustomCategories(const []);
    setBuiltinOverrides(const {});
    FinanceProvider.useIsolateCodec = false;
  });

  group('R1 review sheet Reopen then Undo', () {
    // The sheet's Reopen, as review_sheet.dart _reopen runs it. Null when the
    // early return fires (account missing or already open); else the Undo.
    Future<Future<void> Function()?> sheetReopen(
      FinanceProvider p,
      String id,
    ) async {
      final before = p.accountById(id);
      if (before == null || !before.isClosed) return null;
      final reopening = p.reopenAccount(id);
      final released = p.takeReleased();
      await reopening;
      return () async {
        await p.restoreAccount(before);
        await p.restoreEditedTransactions(released);
      };
    }

    test('R1a Undo keeps the date the account was closed on', () async {
      final (p, card) = await _closedCard();
      // Closed a while ago.
      final closedOn = DateTime(2026, 7, 5, 9);
      await p.restoreAccount(card.copyWith(closedAt: closedOn));
      await p.addImported([_cardSpend(640, 'Ostrava Tea House', _later)]);
      final undo = await sheetReopen(p, card.id);
      expect(undo, isNotNull);
      await undo!();
      final after = p.accountById(card.id)!;
      expect(after.isClosed, isTrue);
      expect(after.closedAt, closedOn);
    });

    test('R1d Undo puts back the bill month a counted card payment '
        'advanced', () async {
      final now = DateTime.now();
      final today = DateTime(now.year, now.month, now.day);
      final due = today.subtract(const Duration(days: 2));
      final p = await _loaded();
      await p.addImported([
        _cardSpend(
          3200,
          'zzqq',
          today.subtract(const Duration(days: 20, milliseconds: -150)),
        ),
      ]);
      await p.confirmAllPending();
      final card = p.accountForKey(_cardKey)!;
      await p.setCardCycle(card.id, dueDay: due.day);
      // A confirmed payment no pass has marked yet: the reopen's card
      // payment sweep (_markCardCyclesPaid) picks it up.
      final pay = await p.addTransaction(
        type: TxType.income,
        categoryId: kCardPaymentCategoryId,
        amount: 3200,
        note: 'card bill',
        date: due.subtract(const Duration(days: 3)),
      );
      await p.assignAccount(pay, card.id);
      expect(p.accountById(card.id)!.billPaidMonth, isNull);
      await p.closeAccount(card.id);
      await p.addImported([
        _cardSpend(
          640,
          'Ostrava Tea House',
          today.subtract(const Duration(days: 1, milliseconds: -150)),
        ),
      ]);
      final held = p.pendingTransactions.single;
      expect(_reasonOf(p, held.id), HoldReason.closedAccount);
      final undo = await sheetReopen(p, card.id);
      expect(_row(p, held.id).pending, isFalse);
      expect(p.accountById(card.id)!.billPaidMonth, monthKey(due));
      await undo!();
      expect(p.accountById(card.id)!.billPaidMonth, isNull);
      expect(p.accountById(card.id)!.isClosed, isTrue);
      expect(_row(p, held.id).pending, isTrue);
    });

    test('R1b Undo takes back the reminder payment the reopen made '
        '(expected clean)', () async {
      final (p, card) = await _closedCard();
      await p.restoreReminder(
        Reminder(
          id: 'rem_tea',
          name: 'Tea club',
          dayOfMonth: 9,
          categoryId: 'other_expense',
          expectedAmount: 640,
          cycle: SubscriptionCycle.monthly,
          anchorMonth: 1,
        ),
      );
      await p.addImported([_cardSpend(640, 'Ostrava Tea House', _later)]);
      expect(p.reminders.single.lastPaidMonth, isNull);
      final undo = await sheetReopen(p, card.id);
      expect(p.reminders.single.lastPaidMonth, '2026-07');
      await undo!();
      expect(p.pendingTransactions.single.amount, 640);
      expect(p.reminders.single.lastPaidMonth, isNull);
    });

    test('R1c a second Reopen tap before the rebuild does nothing and '
        'offers no Undo', () async {
      final (p, card) = await _closedCard();
      await p.addImported([_cardSpend(640, 'Ostrava Tea House', _later)]);
      final held = p.pendingTransactions.single;
      // Tap 1.
      final undo1 = await sheetReopen(p, card.id);
      expect(undo1, isNotNull);
      expect(_row(p, held.id).pending, isFalse);
      // Tap 2 on the same frame: the early return, no toast to replace tap 1's.
      final undo2 = await sheetReopen(p, card.id);
      expect(undo2, isNull);
      expect(p.accountById(card.id)!.isClosed, isFalse);
      expect(
        _row(p, held.id).pending,
        isFalse,
        reason: 'the row stays as tap 1 left it',
      );
      // Tap 1's Undo still closes the account and sends the row back.
      await undo1!();
      expect(p.accountById(card.id)!.isClosed, isTrue);
      expect(_row(p, held.id).pending, isTrue);
    });
  });

  group('R2 Reopen re-tests rows nothing held for the close', () {
    Future<(FinanceProvider, String, String)> parked() async {
      final p = await _loaded();
      await p.addImported([_bankSpend(450, 'Quillon Cafe', _first)]);
      await p.confirmAllPending();
      await p.addImported([_bankSpend(990, 'Tamsin Optics', _later)]);
      final row = p.transactions.singleWhere((t) => t.amount == 990);
      // Sent back to review by an Undo: "To review".
      await p.restoreEditedTransactions([row.copyWith(pending: true)]);
      expect(_reasonOf(p, row.id), HoldReason.other);
      return (p, p.accountForKey(_bankKey)!.id, row.id);
    }

    test('R2a Close then the Close toast Undo counts a row parked in review',
        () async {
      final (p, bank, id) = await parked();
      // closeAccountFlow, then its Undo (accounts_screen.dart:3470).
      await p.closeAccount(bank);
      await p.reopenAccount(bank, retest: false);
      expect(p.accountById(bank)!.isClosed, isFalse);
      expect(
        _row(p, id).pending,
        isTrue,
        reason: 'Close plus Undo changes nothing',
      );
      expect(_reasonOf(p, id), HoldReason.other);
    });

    test('R2b an unrelated confirm already counts it (existing design)',
        () async {
      final (p, _, id) = await parked();
      await p.addImported([
        _alert(
          key: 'ZQX:7710',
          amount: 75,
          merchant: 'Gorse Kiosk',
          date: _later,
          body: 'Rs.75.00 debited from a/c XX7710 at Gorse Kiosk.',
        ),
      ]);
      final other = p.pendingTransactions.singleWhere((t) => t.amount == 75);
      await p.confirmTransaction(other.id);
      expect(_row(p, id).pending, isFalse);
    });
  });

  group('R3 a debit card reopened alone while its bank stays closed', () {
    test('its held alert counts and it stands as an unlinked card in Net '
        'balance (demonstration, passes)', () async {
      final p = await _loaded();
      await p.addImported([_bankSpend(450, 'Quillon Cafe', _first)]);
      await p.confirmAllPending();
      await p.addImported([
        _debitSpend(210, 'Marlow Deli', _first.add(const Duration(hours: 3))),
      ]);
      await p.confirmAllPending();
      final bank = p.accountForKey(_bankKey)!;
      final card = p.accountForKey(_debitKey)!;
      expect(p.linkedAccountOf(card)?.id, bank.id);
      await p.closeAccount(bank.id);
      await p.closeAccount(card.id);
      await p.addImported([_debitSpend(390, 'Pellwood Pharmacy', _later)]);
      final held = p.pendingTransactions.single;
      expect(_reasonOf(p, held.id), HoldReason.closedAccount);
      final netBefore = p.netWorth;
      // The review sheet offers "Reopen <card>" for this row.
      await p.reopenAccount(card.id);
      expect(_row(p, held.id).pending, isFalse);
      expect(p.accountById(bank.id)!.isClosed, isTrue);
      expect(p.linkedAccountOf(p.accountById(card.id)!), isNull);
      // ignore: avoid_print
      print('R3 net before ${p.netWorth} vs $netBefore');
      expect(p.netWorth, isNot(closeTo(netBefore, 0.01)));
      // A later alert counts at once on the card of a closed bank.
      final (_, _, counted) = await p.addImported([
        _debitSpend(
          115,
          'Hollin Bakery',
          _later.add(const Duration(days: 1, milliseconds: 170)),
        ),
      ]);
      expect(counted, 1);
    });
  });

  group('R4 import pair loop', () {
    test('a new alert on an open bank pulls a counted row on a closed bank '
        'back into review', () async {
      final p = await _loaded();
      await p.addImported([_bankSpend(450, 'Quillon Cafe', _first)]);
      await p.confirmAllPending();
      // Counts at once, still marked new.
      final (_, _, counted) = await p.addImported([
        _bankSpend(5000, 'Harlow Traders', _later),
      ]);
      expect(counted, 1);
      final out = p.transactions.singleWhere((t) => t.amount == 5000);
      expect(out.unseen, isTrue);
      await p.closeAccount(p.accountForKey(_bankKey)!.id);
      // Money in on another, open bank an hour later.
      await p.addImported([
        _alert(
          key: 'ZQY:6620',
          sender: 'VM-ZQYBNK',
          type: TxType.income,
          amount: 5000,
          merchant: 'Harlow Traders',
          date: _later.add(const Duration(hours: 1, milliseconds: 210)),
          body: 'Rs.5000.00 credited to a/c XX6620 from Harlow Traders.',
        ),
      ]);
      expect(_row(p, out.id).pending, isFalse);
      expect(_row(p, out.id).unseen, isTrue);
      expect(p.pendingTransactions.map((t) => t.id), isNot(contains(out.id)));
    });
  });

  group('R5 one spend, two copies: closed debit card, open bank', () {
    test('the bank copy is dropped as the held card copy\'s twin '
        '(demonstration)', () async {
      final p = await _loaded();
      await p.addImported([_bankSpend(450, 'Quillon Cafe', _first)]);
      await p.confirmAllPending();
      await p.addImported([
        _debitSpend(210, 'Marlow Deli', _first.add(const Duration(hours: 3))),
      ]);
      await p.confirmAllPending();
      final card = p.accountForKey(_debitKey)!;
      expect(p.linkedAccountOf(card), isNotNull);
      await p.closeAccount(card.id);
      final spent = p.totalExpense;
      await p.addImported([_debitSpend(260, 'Fenwick Books', _later)]);
      final (added, _, counted) = await p.addImported([
        _alert(
          key: _bankKey,
          amount: 260,
          merchant: 'Fenwick Books',
          date: _later.add(const Duration(minutes: 1, milliseconds: 130)),
          ref: '612203348817',
          body:
              'Rs.260.00 debited from a/c XX4417 by UPI to Fenwick Books. '
              'Ref 612203348817.',
        ),
      ]);
      // ignore: avoid_print
      print(
        'R5 bank copy added=$added counted=$counted '
        'pending=${p.pendingTransactions.map((t) => '${t.amount}@${t.acctKey}').toList()} '
        'spent delta=${p.totalExpense - spent}',
      );
      expect(p.totalExpense, closeTo(spent, 0.01));
    });
  });

  group('R6 Add it for me months held by a closed account', () {
    Reminder rent(String accountId) => Reminder(
      id: 'rem_rent',
      name: 'Rent',
      dayOfMonth: 5,
      categoryId: 'other_expense',
      expectedAmount: 18000,
      autoAdd: true,
      accountId: accountId,
      autoSince: '2026-09-01',
      cycle: SubscriptionCycle.monthly,
      anchorMonth: 1,
    );

    test('deleting the closed account posts every held month at once, on '
        'no account (demonstration, passes)', () async {
      final p = await _loaded();
      final bank = await p.addAccount(name: 'Zqx Savings', type: AccountType.bank);
      await p.restoreReminder(rent(bank));
      await p.closeAccount(bank);
      for (final m in [9, 10, 11]) {
        expect(await p.postDueReminders(DateTime(2026, m, 5, 9)), isEmpty);
      }
      await p.deleteAccount(bank);
      final ids = await p.postDueReminders(DateTime(2026, 11, 6, 9));
      expect(ids, hasLength(3));
      final rows = p.transactions.where((t) => t.note == 'Rent').toList();
      expect(rows.map((t) => t.date.month).toSet(), {9, 10, 11});
      expect(rows.every((t) => p.accountForKey(t.acctKey) == null), isTrue);
    });

    test('reopen catch-up posts each month once, never before autoSince '
        '(expected clean)', () async {
      final p = await _loaded();
      final bank = await p.addAccount(name: 'Zqx Savings', type: AccountType.bank);
      await p.restoreReminder(rent(bank));
      await p.closeAccount(bank);
      expect(await p.postDueReminders(DateTime(2026, 10, 7, 9)), isEmpty);
      await p.reopenAccount(bank);
      expect(await p.postDueReminders(DateTime(2026, 10, 7, 9)), hasLength(2));
      expect(await p.postDueReminders(DateTime(2026, 10, 7, 10)), isEmpty);
      await p.closeAccount(bank);
      expect(await p.postDueReminders(DateTime(2026, 11, 7, 9)), isEmpty);
      final rows = p.transactions.where((t) => t.note == 'Rent').toList();
      expect(rows.map((t) => t.date).toList()..sort(), [
        DateTime(2026, 9, 5),
        DateTime(2026, 10, 5),
      ]);
    });
  });

  group('R8 re-tests that ignore the hold (expected clean)', () {
    test('R8a the one-time load pass leaves a closed-account row waiting',
        () async {
      final (p, _) = await _closedCard();
      await p.addImported([_cardSpend(640, 'Ostrava Tea House', _later)]);
      final held = p.pendingTransactions.single;
      final prefs = await SharedPreferences.getInstance();
      // As on a phone that never ran _countSurePendingImports.
      await prefs.remove('imports_count_first_v1');
      final again = await _loaded();
      expect(prefs.getBool('imports_count_first_v1'), isTrue, reason: 'ran');
      expect(_row(again, held.id).pending, isTrue);
    });

    test('R8b a confirm on another account leaves it waiting', () async {
      final (p, _) = await _closedCard();
      await p.addImported([_cardSpend(640, 'Ostrava Tea House', _later)]);
      final held = p.pendingTransactions.single;
      await p.addImported([
        _alert(
          key: 'ZQX:7710',
          amount: 75,
          merchant: 'Gorse Kiosk',
          date: _later,
          body: 'Rs.75.00 debited from a/c XX7710 at Gorse Kiosk.',
        ),
      ]);
      final other = p.pendingTransactions.singleWhere((t) => t.amount == 75);
      await p.confirmTransaction(other.id);
      expect(_row(p, held.id).pending, isTrue);
      expect(p.takeReleased(), isEmpty);
    });
  });

  group('R7 leftovers', () {
    test('R7a a failed ledger save leaves refunds_linked_v1 owed, stored '
        'by the next ledger write that lands (expected clean)', () async {
      final now = DateTime.now();
      DateTime daysAgo(int n) =>
          DateTime(now.year, now.month, now.day - n, 12, 0, 0, 150);
      Tx sms(String id, TxType type, int ago, String body) => Tx(
        id: id,
        type: type,
        categoryId: type == TxType.expense ? 'shopping' : 'other_income',
        amount: 1500,
        note: '',
        smsBody: body,
        date: daysAgo(ago),
        source: TxSource.sms,
        sender: 'VM-ZQXBNK',
      );
      final p = await _loaded();
      await p.restoreTransactions([
        sms(
          'p1',
          TxType.expense,
          6,
          'Rs.1500.00 debited from a/c XX4417 at Corvale Mart.',
        ),
        sms(
          'r1',
          TxType.income,
          3,
          'Refund of Rs.1500.00 from Corvale Mart. Credited to a/c XX4417.',
        ),
      ]);
      final refund = _row(p, 'r1');
      expect(refund.refundOf, isNull);
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove('refunds_linked_v1');
      final files = await currentLedgerFiles();
      files.failSaves = true;
      final first = await _loaded();
      expect(_row(first, refund.id).refundOf, isNotNull, reason: 'linked');
      expect(prefs.getBool('refunds_linked_v1'), isNull);
      files.failSaves = false;
      await first.addTransaction(
        type: TxType.expense,
        categoryId: 'food',
        amount: 90,
        note: 'Lark Cafe',
        date: daysAgo(1),
      );
      expect(prefs.getBool('refunds_linked_v1'), isTrue);
      final second = await _loaded();
      expect(_row(second, refund.id).refundOf, isNotNull);
    });

    test('R7b a tag budget leaves out a pending row carrying its tag '
        '(expected clean)', () async {
      final p = await _loaded();
      await p.addRule('wrenfield', 'food', tags: ['Ferry week']);
      await p.addBudget(
        name: 'Ferry',
        limit: 5000,
        mode: BudgetMode.exclude,
        categoryIds: const {},
        tag: 'Ferry week',
      );
      await p.addImported([
        _alert(
          key: 'ZQX:9031',
          amount: 340,
          merchant: 'Wrenfield Store',
          date: _later,
          body: 'Rs.340.00 debited from a/c XX9031 at Wrenfield Store.',
        ),
      ]);
      expect(p.pendingTransactions.single.tags, ['Ferry week']);
      expect(p.pendingTagCounts, {'Ferry week': 1});
      expect(p.budgetSpentFor(p.budgets.single, _later), 0);
      expect(p.tagSummaries, isEmpty);
    });
  });
}
