import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:expense_tracker/models/account.dart';
import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/providers/settings_provider.dart';
import 'package:expense_tracker/screens/add_transaction_sheet.dart';
import 'package:expense_tracker/services/sms_parser.dart';

/// Review proofs for v2.5.4 Move to Cash in the edit sheet. Each test is
/// labelled SAFE (passes now), BUG (written for the correct behaviour,
/// fails now) or NOTE (pins current behaviour worth knowing). Invented
/// banks, accounts, amounts and alerts only.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    setCustomCategories(const []);
    setBuiltinOverrides(const {});
  });

  const inbox = 'VM-PLUMBK';
  const key = 'PLUM:7314';
  final at = DateTime(2026, 9, 14, 11, 22, 5, 410);

  String dmy(DateTime d) =>
      '${d.day.toString().padLeft(2, '0')}-'
      '${d.month.toString().padLeft(2, '0')}-'
      '${(d.year % 100).toString().padLeft(2, '0')}';

  ParsedTxn alert(DateTime when, {String ref = '702215948831'}) => ParsedTxn(
    type: TxType.expense,
    amount: 2500,
    merchant: 'ATM',
    date: when,
    ref: ref,
    categoryId: 'other_expense',
    sender: inbox,
    rawBody:
        'Rs.2500.00 withdrawn at ATM from a/c XX7314 on ${dmy(when)}. '
        'RRN $ref. -Plum Bank',
    acctKey: key,
    arrivedAt: when,
  );

  Future<({FinanceProvider p, Tx row})> imported({bool confirm = true}) async {
    final p = FinanceProvider();
    await p.load();
    await p.addImported([alert(at)]);
    if (confirm) await p.confirmAllPending();
    final row = [...p.transactions, ...p.pendingTransactions].single;
    return (p: p, row: row);
  }

  Tx live(FinanceProvider p, String id) => [
    ...p.transactions,
    ...p.pendingTransactions,
  ].firstWhere((t) => t.id == id);

  /// A reversal credit on the same bank account, linked as the
  /// withdrawal's refund.
  Future<String> linkedReversal(FinanceProvider p, Tx atm) async {
    final id = await p.addTransaction(
      type: TxType.income,
      categoryId: 'other_income',
      amount: 2500,
      note: 'ATM reversal',
      date: atm.date.add(const Duration(hours: 3)),
    );
    await p.assignAccount(id, p.accountForKey(key)!.id);
    expect(await p.linkRefund(id, atm.id), isTrue);
    return id;
  }

  Future<void> pump(WidgetTester tester, FinanceProvider p, String id) async {
    tester.view.physicalSize = const Size(800, 1800);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: p),
          ChangeNotifierProvider(create: (_) => SettingsProvider()..load()),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () =>
                    showAddTransactionSheet(context, existing: live(p, id)),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  final move = find.widgetWithText(TextButton, 'Move to Cash');

  // --- 1. Linked refund --------------------------------------------------

  testWidgets('FIXED: a withdrawal with a linked reversal offers no Move to '
      'Cash (the move would break the link and add cash never received)', (
    tester,
  ) async {
    final l = await imported();
    final refundId = await linkedReversal(l.p, l.row);
    expect(l.p.isLinkedRefund(live(l.p, refundId)), isTrue);
    await pump(tester, l.p, l.row.id);
    // The sheet shows the "Refunded" box for this row.
    expect(find.textContaining('Refunded'), findsOneWidget);
    expect(move, findsNothing);
  });

  test('FIXED: moveToCash refuses a withdrawal whose reversal is linked; the '
      'link, income and Cash stay as they were', () async {
    final l = await imported();
    final refundId = await linkedReversal(l.p, l.row);
    final incomeBefore = l.p.totalIncome;
    final expenseBefore = l.p.totalExpense;
    final cashBefore = l.p.cashBalanceTotal;
    final m = await l.p.moveToCash(l.row.id);
    // ignore: avoid_print
    print(
      'REFUND-CASE moved=${m != null} '
      'linked=${l.p.isLinkedRefund(live(l.p, refundId))} '
      'broken=${l.p.refundLinkBroken(live(l.p, refundId))} '
      'income ${incomeBefore.toStringAsFixed(0)}->'
      '${l.p.totalIncome.toStringAsFixed(0)} '
      'expense ${expenseBefore.toStringAsFixed(0)}->'
      '${l.p.totalExpense.toStringAsFixed(0)} '
      'cash ${cashBefore.toStringAsFixed(0)}->'
      '${l.p.cashBalanceTotal.toStringAsFixed(0)}',
    );
    expect(m, isNull);
    expect(l.p.isLinkedRefund(live(l.p, refundId)), isTrue);
    expect(l.p.totalIncome, incomeBefore);
    expect(l.p.cashBalanceTotal, cashBefore);
  });

  // --- 2. Where the button shows -----------------------------------------

  testWidgets('SAFE: a row kept as spending from review (confirmTransaction) '
      'shows Move to Cash', (tester) async {
    final l = await imported(confirm: false);
    await l.p.confirmTransaction(l.row.id);
    expect(live(l.p, l.row.id).pending, isFalse);
    await pump(tester, l.p, l.row.id);
    expect(move, findsOneWidget);
  });

  test('SAFE: isAtmCandidate refuses spam, transfer, split-share, paired '
      'and non-ATM copies of the row', () async {
    final l = await imported();
    final r = l.row;
    expect(l.p.isAtmCandidate(r), isTrue);
    Tx withJson(Map<String, dynamic> extra) =>
        Tx.fromJson({...r.toJson(), ...extra});
    expect(l.p.isAtmCandidate(withJson({'suspectedSpam': true})), isFalse);
    expect(l.p.isAtmCandidate(r.copyWith(categoryId: 'transfer_out')), isFalse);
    expect(l.p.isAtmCandidate(r.copyWith(myShare: 1000)), isFalse);
    expect(l.p.isAtmCandidate(r.copyWith(pairId: 'pair_x')), isFalse);
    expect(
      l.p.isAtmCandidate(
        withJson({
          'smsBody': 'Rs.2500.00 debited at Larkspur Books. -Plum Bank',
        }),
      ),
      isFalse,
    );
  });

  test('SAFE: the row moved onto a wallet or a credit card is no candidate',
      () async {
    final l = await imported();
    final wallet = await l.p.addAccount(
      name: 'Tansy Wallet',
      type: AccountType.wallet,
    );
    await l.p.assignAccount(l.row.id, wallet);
    expect(l.p.isAtmCandidate(live(l.p, l.row.id)), isFalse);
    final card = await l.p.addAccount(
      name: 'Fernleaf Card',
      type: AccountType.creditCard,
    );
    await l.p.assignAccount(l.row.id, card);
    expect(l.p.accountForKey(live(l.p, l.row.id).acctKey)?.id, card);
    expect(l.p.isAtmCandidate(live(l.p, l.row.id)), isFalse);
  });

  // --- 3. Sheet state ----------------------------------------------------

  testWidgets('SAFE: a double tap moves once and leaves the page beneath', (
    tester,
  ) async {
    final l = await imported();
    await pump(tester, l.p, l.row.id);
    await tester.tap(move);
    await tester.tap(move, warnIfMissed: false);
    await tester.pumpAndSettle();
    final legs = l.p.transactions.where(
      (t) => l.p.accountForKey(t.acctKey)?.type == AccountType.cash,
    );
    expect(legs, hasLength(1));
    expect(find.text('open'), findsOneWidget);
  });

  testWidgets('FIXED: an unsaved note typed before Move is kept, and the row '
      'does not move until it is saved', (tester) async {
    final l = await imported();
    await pump(tester, l.p, l.row.id);
    await tester.enterText(
      find.widgetWithText(TextField, 'Note (optional)'),
      'Rent cash for Hollis',
    );
    await tester.pump();
    await tester.ensureVisible(move);
    await tester.tap(move);
    await tester.pumpAndSettle();
    expect(find.text('Save your changes first'), findsOneWidget);
    expect(find.text('Edit transaction'), findsOneWidget);
    expect(find.text('Rent cash for Hollis'), findsOneWidget);
    expect(live(l.p, l.row.id).pairId, isNull);
  });

  // --- 4. Undo -----------------------------------------------------------

  test('SAFE: Undo puts the bank row back field for field', () async {
    final l = await imported();
    final before = live(l.p, l.row.id);
    final m = (await l.p.moveToCash(l.row.id))!;
    await l.p.undoCashMoves([m]);
    expect(live(l.p, l.row.id).toJson(), before.toJson());
    expect(l.p.transactions, hasLength(1));
  });

  test('SAFE: Undo keeps a Cash account the move made once a hand cash row '
      'is on it, and still restores the bank row', () async {
    final l = await imported();
    final m = (await l.p.moveToCash(l.row.id))!;
    expect(m.createdAccountId, isNotNull);
    final snack = await l.p.addTransaction(
      type: TxType.expense,
      categoryId: 'food',
      amount: 140,
      note: 'Tea stall',
      date: at.add(const Duration(days: 1)),
    );
    await l.p.assignAccount(snack, m.createdAccountId!);
    await l.p.undoCashMoves([m]);
    expect(l.p.accountById(m.createdAccountId!), isNotNull);
    expect(live(l.p, l.row.id).pairId, isNull);
    expect(isTransferCategory(live(l.p, l.row.id).categoryId), isFalse);
  });

  test('SAFE: Undo after the Cash leg was deleted by hand still restores '
      'the bank row as spending', () async {
    final l = await imported();
    final m = (await l.p.moveToCash(l.row.id))!;
    await l.p.deleteTransaction(m.txId);
    await l.p.undoCashMoves([m]);
    expect(live(l.p, l.row.id).categoryId, l.row.categoryId);
    expect(live(l.p, l.row.id).pairId, isNull);
  });

  test('NOTE: a note and tags put on the bank row after the move are lost '
      'by its Undo (the whole pre-move copy is written back)', () async {
    final l = await imported();
    final m = (await l.p.moveToCash(l.row.id))!;
    await l.p.updateTransaction(
      live(l.p, l.row.id).copyWith(note: 'Goa trip float', tags: ['trip']),
    );
    expect(live(l.p, l.row.id).note, 'Goa trip float');
    await l.p.undoCashMoves([m]);
    expect(live(l.p, l.row.id).note, l.row.note);
    expect(live(l.p, l.row.id).tags, l.row.tags);
  });

  // --- 5. Totals ---------------------------------------------------------

  test('NOTE: a move with no Cash balance set takes the amount out of '
      'spending and adds it to Cash and net balance in full', () async {
    final l = await imported();
    final expense = l.p.totalExpense;
    final cash = l.p.cashBalanceTotal;
    final net = l.p.netWorth;
    await l.p.moveToCash(l.row.id);
    // ignore: avoid_print
    print(
      'TOTALS-FREE expense ${expense.toStringAsFixed(0)}->'
      '${l.p.totalExpense.toStringAsFixed(0)} cash '
      '${cash.toStringAsFixed(0)}->${l.p.cashBalanceTotal.toStringAsFixed(0)}'
      ' net ${net.toStringAsFixed(0)}->${l.p.netWorth.toStringAsFixed(0)}',
    );
    expect(l.p.totalExpense, closeTo(expense - 2500, 0.01));
    expect(l.p.cashBalanceTotal, closeTo(cash + 2500, 0.01));
    expect(l.p.netWorth, closeTo(net + 2500, 0.01));
  });

  test('NOTE: on a Cash account whose balance was set after the withdrawal '
      'the move changes no balance, only spending', () async {
    final l = await imported();
    final cashId = await l.p.addAccount(name: 'Cash', type: AccountType.cash);
    await l.p.setManualBalance(cashId, 600);
    final expense = l.p.totalExpense;
    final cash = l.p.cashBalanceTotal;
    final net = l.p.netWorth;
    final m = (await l.p.moveToCash(l.row.id))!;
    expect(m.cashAccountId, cashId);
    // ignore: avoid_print
    print(
      'TOTALS-ANCHORED expense ${expense.toStringAsFixed(0)}->'
      '${l.p.totalExpense.toStringAsFixed(0)} cash '
      '${cash.toStringAsFixed(0)}->${l.p.cashBalanceTotal.toStringAsFixed(0)}'
      ' net ${net.toStringAsFixed(0)}->${l.p.netWorth.toStringAsFixed(0)}',
    );
    expect(l.p.totalExpense, closeTo(expense - 2500, 0.01));
    expect(l.p.cashBalanceTotal, closeTo(cash, 0.01));
    expect(l.p.netWorth, closeTo(net, 0.01));
  });
}
