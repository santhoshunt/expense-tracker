import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:expense_tracker/models/account.dart';
import 'package:expense_tracker/models/reminder.dart';
import 'package:expense_tracker/models/subscription_cycle.dart';
import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/providers/settings_provider.dart';
import 'package:expense_tracker/services/import_checks.dart';
import 'package:expense_tracker/services/review_queue.dart';
import 'package:expense_tracker/services/sms_parser.dart';
import 'package:expense_tracker/widgets/review_sheet.dart';

// v2.6.1: an alert for an account the user closed waits in review under
// "Closed accounts" and no automatic path counts it: not the sure import,
// the refund link, the ATM move to Cash or a notification's Keep. Reopen
// lets it count. Every sender, number, name, amount and merchant below is
// invented.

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
}) => ParsedTxn(
  type: type,
  amount: amount,
  merchant: merchant,
  date: date,
  ref: ref,
  categoryId: type == TxType.expense ? 'other_expense' : 'other_income',
  sender: _sender,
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
  body:
      'Rs.${amount.toStringAsFixed(2)} spent on Zqx Card XX8812 on '
      '${_dmy(at)} at $merchant.',
);

String _dmy(DateTime d) =>
    '${d.day.toString().padLeft(2, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-'
    '${(d.year % 100).toString().padLeft(2, '0')}';

ParsedTxn _bankSpend(double amount, String merchant, DateTime at) => _alert(
  key: _bankKey,
  amount: amount,
  merchant: merchant,
  date: at,
  body:
      'Rs.${amount.toStringAsFixed(2)} debited from a/c XX4417 on '
      '${_dmy(at)} at $merchant.',
);

final _first = DateTime(2026, 7, 2, 10, 15, 4, 120);
final _later = DateTime(2026, 7, 9, 18, 40, 12, 260);

Future<FinanceProvider> _loaded() async {
  final p = FinanceProvider();
  await p.load();
  return p;
}

/// A credit card with one confirmed row, then closed.
Future<(FinanceProvider, Account)> _closedCard() async {
  final p = await _loaded();
  await p.addImported([_cardSpend(300, 'Larkspur Books', _first)]);
  await p.confirmAllPending();
  final card = p.accountForKey(_cardKey)!;
  expect(card.isCard, isTrue);
  await p.closeAccount(card.id);
  return (p, p.accountForKey(_cardKey)!);
}

/// A bank account with one confirmed row, then closed.
Future<(FinanceProvider, Account)> _closedBank() async {
  final p = await _loaded();
  await p.addImported([_bankSpend(450, 'Quillon Cafe', _first)]);
  await p.confirmAllPending();
  final bank = p.accountForKey(_bankKey)!;
  expect(bank.type, AccountType.bank);
  await p.closeAccount(bank.id);
  return (p, p.accountForKey(_bankKey)!);
}

/// The group [p]'s review sheet lists the row [id] under; null when it is
/// on a suggestion card or not waiting.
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

  group('held, not counted', () {
    test('an alert for a closed credit card waits under Closed accounts',
        () async {
      final (p, card) = await _closedCard();
      final spent = p.totalExpense;
      final (added, _, counted) = await p.addImported([
        _cardSpend(640, 'Ostrava Tea House', _later),
      ]);
      expect(added, 1);
      expect(counted, 0);
      final row = p.pendingTransactions.single;
      expect(row.amount, 640);
      expect(p.totalExpense, closeTo(spent, 0.01));
      expect(_reasonOf(p, row.id), HoldReason.closedAccount);
      expect(p.accountForKey(_cardKey)!.id, card.id);
      // Nothing at the next launch counts it either.
      final again = await _loaded();
      expect(_row(again, row.id).pending, isTrue);
      expect(_reasonOf(again, row.id), HoldReason.closedAccount);
    });

    test('an alert for a closed bank account waits under Closed accounts',
        () async {
      final (p, _) = await _closedBank();
      final spent = p.totalExpense;
      final (added, _, counted) = await p.addImported([
        _bankSpend(820, 'Brindle Hardware', _later),
      ]);
      expect((added, counted), (1, 0));
      final row = p.pendingTransactions.single;
      expect(p.totalExpense, closeTo(spent, 0.01));
      expect(_reasonOf(p, row.id), HoldReason.closedAccount);
    });

    test('a debit card closed with its bank holds its alert', () async {
      final p = await _loaded();
      await p.addImported([_bankSpend(450, 'Quillon Cafe', _first)]);
      await p.confirmAllPending();
      await p.addImported([
        _alert(
          key: _debitKey,
          amount: 210,
          merchant: 'Marlow Deli',
          date: _first.add(const Duration(hours: 3)),
          debit: true,
          body: 'Zqx Bank Debit Card XX5603 used for Rs.210.00 at Marlow Deli.',
        ),
      ]);
      await p.confirmAllPending();
      final bank = p.accountForKey(_bankKey)!;
      final card = p.accountForKey(_debitKey)!;
      expect(card.isDebitCard, isTrue);
      expect(p.linkedAccountOf(card)?.id, bank.id);
      // closeAccountFlow closes a bank and its open debit cards.
      await p.closeAccount(bank.id);
      await p.closeAccount(card.id);
      final spent = p.totalExpense;
      final (added, _, counted) = await p.addImported([
        _alert(
          key: _debitKey,
          amount: 390,
          merchant: 'Pellwood Pharmacy',
          date: _later,
          debit: true,
          body:
              'Zqx Bank Debit Card XX5603 used for Rs.390.00 at Pellwood '
              'Pharmacy.',
        ),
      ]);
      expect((added, counted), (1, 0));
      final row = p.pendingTransactions.single;
      expect(p.totalExpense, closeTo(spent, 0.01));
      expect(_reasonOf(p, row.id), HoldReason.closedAccount);
    });

    test('a closed-account copy of a duplicate shows as a duplicate',
        () async {
      final p = await _loaded();
      await p.addImported([
        _cardSpend(300, 'Larkspur Books', _first),
        _cardSpend(250, 'Lindenleaf Cafe', _later),
      ]);
      await p.confirmAllPending();
      // Counted on the card before it closed: it stays counted.
      await p.closeAccount(p.accountForKey(_cardKey)!.id);
      // The same amount on the same card two hours later, other wording.
      await p.addImported([
        _alert(
          key: _cardKey,
          amount: 250,
          merchant: 'Lindenleaf Cafe',
          date: _later.add(const Duration(hours: 2, milliseconds: 140)),
          card: true,
          body: 'Zqx Card XX8812: Rs.250.00 charged at Lindenleaf Cafe.',
        ),
      ]);
      final copy = p.pendingTransactions.single;
      expect(_reasonOf(p, copy.id), HoldReason.duplicate);
      expect(p.transactions.where((t) => t.amount == 250), hasLength(1));
    });
  });

  group('automatic paths refuse a closed-account row', () {
    test('a refund on a closed card is not linked to its purchase', () async {
      final p = await _loaded();
      await p.addImported([_cardSpend(300, 'Larkspur Books', _first)]);
      await p.addImported([
        _cardSpend(1500, 'Corvale Mart', _first.add(const Duration(days: 1))),
      ]);
      await p.confirmAllPending();
      await p.closeAccount(p.accountForKey(_cardKey)!.id);
      final income = p.totalIncome;
      final (added, _, counted) = await p.addImported([
        _alert(
          type: TxType.income,
          key: _cardKey,
          amount: 1500,
          merchant: 'Corvale Mart',
          date: _later,
          card: true,
          ref: '7730158246',
          body:
              'Refund of Rs.1500.00 from Corvale Mart on 09-07-26. Credited '
              'to Zqx Card XX8812. Ref 7730158246.',
        ),
      ]);
      expect((added, counted), (1, 0));
      final refund = p.pendingTransactions.single;
      expect(refund.refundOf, isNull);
      expect(p.totalIncome, closeTo(income, 0.01));
      final q = p.reviewQueue(const {});
      expect(q.refunds, isEmpty, reason: 'no Link card for it either');
      expect(_reasonOf(p, refund.id), HoldReason.closedAccount);
    });

    test('an ATM withdrawal on a closed bank is not moved to Cash', () async {
      final (p, _) = await _closedBank();
      await p.setAtmAutoMove(true);
      final (added, _, counted) = await p.addImported([
        _alert(
          key: _bankKey,
          amount: 2000,
          merchant: 'ATM',
          date: _later,
          ref: '508813720946',
          body:
              'Rs.2000.00 withdrawn at ATM from a/c XX4417 on 09-07-26. RRN '
              '508813720946. -Zqx Bank',
        ),
      ]);
      expect((added, counted), (1, 0));
      expect(p.takeAtmMoves(), isEmpty);
      final row = p.pendingTransactions.single;
      expect(row.pairId, isNull);
      expect(p.accounts.where((a) => a.isCash), isEmpty);
      final q = p.reviewQueue(const {});
      expect(q.atm, isEmpty, reason: 'no Move card for it either');
      expect(_reasonOf(p, row.id), HoldReason.closedAccount);
    });

    test('Keep from a notification does not count it', () async {
      final (p, _) = await _closedCard();
      // A past payment teaches the guess for this merchant.
      await p.addTransaction(
        type: TxType.expense,
        categoryId: 'food',
        amount: 180,
        note: 'Quorvin Halt',
        date: _first.add(const Duration(days: 1)),
      );
      final before = ImportChecks.checkIds(p);
      final spent = p.totalExpense;
      await p.addImported([_cardSpend(260, 'Quorvin Halt', _later)]);
      final row = [
        ...p.transactions,
        ...p.pendingTransactions,
      ].singleWhere((t) => t.amount == 260);
      expect(row.categoryGuessed, isTrue);
      expect(row.pending, isTrue);
      // No payment-to-check note for it, and a Keep that arrives anyway
      // keeps it waiting.
      expect(ImportChecks.checkIds(p).difference(before), isEmpty);
      await p.confirmGuesses([(txId: row.id, categoryId: row.categoryId)]);
      expect(_row(p, row.id).pending, isTrue);
      expect(p.totalExpense, closeTo(spent, 0.01));
    });

    test('the group Confirm N of another group never takes it', () async {
      final (p, _) = await _closedCard();
      await p.addImported([_cardSpend(640, 'Ostrava Tea House', _later)]);
      final row = p.pendingTransactions.single;
      final q = p.reviewQueue(const {});
      for (final r in [
        HoldReason.newAccount,
        HoldReason.noAccount,
        HoldReason.transfer,
      ]) {
        expect(q.held[r]?.map((t) => t.id), isNot(contains(row.id)));
      }
    });
  });

  group('reopen', () {
    test('after Reopen the held row counts, marked new', () async {
      final (p, card) = await _closedCard();
      final spent = p.totalExpense;
      await p.addImported([_cardSpend(640, 'Ostrava Tea House', _later)]);
      final row = p.pendingTransactions.single;
      expect(row.pending, isTrue);
      await p.reopenAccount(card.id);
      final after = _row(p, row.id);
      expect(after.pending, isFalse);
      expect(after.unseen, isTrue);
      expect(p.totalExpense, closeTo(spent + 640, 0.01));
      expect(p.pendingTransactions, isEmpty);
      // Survives a reload.
      final again = await _loaded();
      expect(_row(again, row.id).pending, isFalse);
    });

    test('after Reopen a held refund goes to Possible refund, not counted',
        () async {
      final p = await _loaded();
      await p.addImported([_cardSpend(300, 'Larkspur Books', _first)]);
      await p.addImported([
        _cardSpend(1500, 'Corvale Mart', _first.add(const Duration(days: 1))),
      ]);
      await p.confirmAllPending();
      final card = p.accountForKey(_cardKey)!;
      await p.closeAccount(card.id);
      await p.addImported([
        _alert(
          type: TxType.income,
          key: _cardKey,
          amount: 1500,
          merchant: 'Corvale Mart',
          date: _later,
          card: true,
          ref: '7730158246',
          body:
              'Refund of Rs.1500.00 from Corvale Mart on 09-07-26. Credited '
              'to Zqx Card XX8812. Ref 7730158246.',
        ),
      ]);
      final refund = p.pendingTransactions.single;
      await p.reopenAccount(card.id);
      expect(_row(p, refund.id).pending, isTrue);
      final q = p.reviewQueue(const {});
      expect(q.refunds.map((s) => s.refund.id), [refund.id]);
      expect(_reasonOf(p, refund.id), isNull, reason: 'on its card instead');
    });

    test('Reopen of another account leaves an unrelated row in review',
        () async {
      final (p, card) = await _closedCard();
      await p.addImported([_bankSpend(450, 'Quillon Cafe', _first)]);
      await p.confirmAllPending();
      // A bank row sent back to review by an Undo: nothing holds it.
      await p.addImported([_bankSpend(990, 'Tamsin Optics', _later)]);
      final waiting = p.transactions.singleWhere((t) => t.amount == 990);
      await p.restoreEditedTransactions([waiting.copyWith(pending: true)]);
      expect(_reasonOf(p, waiting.id), HoldReason.other);
      // Reopening the card re-tests the card's rows only.
      await p.reopenAccount(card.id);
      expect(_row(p, waiting.id).pending, isTrue);
    });
  });

  group('Add it for me', () {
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

    test('posts nothing onto a closed account, then posts after reopen',
        () async {
      final p = await _loaded();
      final bank = await p.addAccount(
        name: 'Zqx Savings',
        type: AccountType.bank,
      );
      await p.restoreReminder(rent(bank));
      await p.closeAccount(bank);
      expect(await p.postDueReminders(DateTime(2026, 9, 5, 9)), isEmpty);
      expect(p.transactions.where((t) => t.note == 'Rent'), isEmpty);
      expect(p.reminders.single.lastPaidMonth, isNull);
      expect(p.reminders.single.accountId, bank);

      await p.reopenAccount(bank);
      final ids = await p.postDueReminders(DateTime(2026, 9, 6, 9));
      expect(ids, hasLength(1));
      final row = p.transactions.singleWhere((t) => t.note == 'Rent');
      expect(row.date, DateTime(2026, 9, 5));
      expect(p.transactionsForAccount(bank).map((t) => t.id), [row.id]);
      expect(p.reminders.single.lastPaidMonth, '2026-09');
    });

    test('the default Cash account ignores a closed Cash account', () async {
      final p = await _loaded();
      final cash = await p.addAccount(name: 'Pocket', type: AccountType.cash);
      expect(p.defaultCashAccount?.id, cash);
      await p.closeAccount(cash);
      expect(p.defaultCashAccount, isNull);
    });
  });

  group('review sheet', () {
    Widget screen(FinanceProvider p, SettingsProvider s) => MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: p),
        ChangeNotifierProvider.value(value: s),
      ],
      child: MaterialApp(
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

    Future<void> open(WidgetTester tester, FinanceProvider p) async {
      tester.view.physicalSize = const Size(720, 3200);
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.reset);
      final s = SettingsProvider();
      await s.load();
      await tester.pumpWidget(screen(p, s));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
    }

    /// A closed card with one held row and a closed bank with one, plus a
    /// row on a new account.
    Future<({FinanceProvider p, Account card, Account bank})> ledger(
      WidgetTester tester,
    ) async {
      late FinanceProvider p;
      late Account card;
      late Account bank;
      await tester.runAsync(() async {
        final (fp, c) = await _closedCard();
        p = fp;
        card = c;
        await p.addImported([_bankSpend(450, 'Quillon Cafe', _first)]);
        await p.confirmAllPending();
        await p.closeAccount(p.accountForKey(_bankKey)!.id);
        bank = p.accountForKey(_bankKey)!;
        await p.addImported([
          _cardSpend(640, 'Ostrava Tea House', _later),
          _bankSpend(820, 'Brindle Hardware', _later),
          _alert(
            key: 'ZQX:7710',
            amount: 75,
            merchant: 'Gorse Kiosk',
            date: _later,
            body: 'Rs.75.00 debited from a/c XX7710 at Gorse Kiosk.',
          ),
        ]);
      });
      return (p: p, card: card, bank: bank);
    }

    testWidgets('the Closed accounts group lists the rows with a Reopen '
        'button per account and Confirm N', (tester) async {
      final l = await ledger(tester);
      await open(tester, l.p);
      expect(tester.takeException(), isNull);
      expect(find.text('Closed accounts · 2'), findsOneWidget);
      expect(
        find.text(
          "These arrived for accounts you closed. They don't count until "
          'you choose.',
        ),
        findsOneWidget,
      );
      expect(find.text('Reopen ${l.card.displayName}'), findsOneWidget);
      expect(find.text('Reopen ${l.bank.displayName}'), findsOneWidget);
      expect(find.text('Ostrava Tea House'), findsOneWidget);
      expect(find.text('Brindle Hardware'), findsOneWidget);
      // After Possible duplicates and before New account.
      expect(find.text('New account · 1'), findsOneWidget);
      expect(
        tester.getTopLeft(find.text('Closed accounts · 2')).dy,
        lessThan(tester.getTopLeft(find.text('New account · 1')).dy),
      );
    });

    testWidgets('Reopen counts that account\'s row and Undo puts it back',
        (tester) async {
      final l = await ledger(tester);
      await open(tester, l.p);
      final held = l.p.pendingTransactions.singleWhere((t) => t.amount == 640);
      await tester.tap(find.text('Reopen ${l.card.displayName}'));
      await tester.pumpAndSettle();
      expect(l.p.accountById(l.card.id)!.isClosed, isFalse);
      expect(_row(l.p, held.id).pending, isFalse);
      expect(find.text('Closed accounts · 1'), findsOneWidget);
      expect(find.text('Reopen ${l.card.displayName}'), findsNothing);

      await tester.tap(find.text('Undo'));
      await tester.pumpAndSettle();
      expect(l.p.accountById(l.card.id)!.isClosed, isTrue);
      expect(_row(l.p, held.id).pending, isTrue);
      expect(find.text('Closed accounts · 2'), findsOneWidget);
    });

    testWidgets('Confirm N counts them on the closed accounts', (tester) async {
      final l = await ledger(tester);
      await open(tester, l.p);
      final spent = l.p.totalExpense;
      await tester.tap(find.bySemanticsLabel('Confirm 2 in Closed accounts'));
      await tester.pumpAndSettle();
      expect(l.p.totalExpense, closeTo(spent + 640 + 820, 0.01));
      expect(l.p.accountById(l.card.id)!.isClosed, isTrue);
      expect(find.textContaining('Closed accounts'), findsNothing);
    });
  });
}
