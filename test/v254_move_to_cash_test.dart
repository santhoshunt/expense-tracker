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
import 'package:expense_tracker/utils/format.dart';

/// v2.5.4 Move to Cash in the edit sheet: a saved ATM withdrawal past
/// review can be moved by hand, one row only. Invented banks, accounts,
/// amounts and alerts only.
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

  ParsedTxn alert(
    DateTime when, {
    String ref = '702215948831',
    double amount = 2500,
    bool atm = true,
  }) => ParsedTxn(
    type: TxType.expense,
    amount: amount,
    merchant: atm ? 'ATM' : 'Larkspur Books',
    date: when,
    ref: ref,
    categoryId: 'other_expense',
    sender: inbox,
    rawBody: atm
        ? 'Rs.${amount.toStringAsFixed(2)} withdrawn at ATM from a/c XX7314 '
              'on ${dmy(when)}. RRN $ref. -Plum Bank'
        : 'Rs.${amount.toStringAsFixed(2)} debited from a/c XX7314 at '
              'Larkspur Books on ${dmy(when)}. Ref $ref. -Plum Bank',
    acctKey: key,
    arrivedAt: when,
  );

  /// One imported row, confirmed (kept as spending) when [confirm] is on.
  Future<({FinanceProvider p, Tx row})> imported({
    bool confirm = true,
    bool atm = true,
  }) async {
    final p = FinanceProvider();
    await p.load();
    await p.addImported([alert(at, atm: atm)]);
    if (confirm) await p.confirmAllPending();
    final row = [...p.transactions, ...p.pendingTransactions].single;
    return (p: p, row: row);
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
                onPressed: () => showAddTransactionSheet(
                  context,
                  existing: [
                    ...p.transactions,
                    ...p.pendingTransactions,
                  ].firstWhere((t) => t.id == id),
                ),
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

  testWidgets('a confirmed ATM withdrawal moves to Cash from the edit sheet, '
      'the sheet closes, and automatic moves stay off', (tester) async {
    final l = await imported();
    expect(l.p.isAtmCandidate(l.row), isTrue);
    expect(l.p.atmAutoMove, isFalse);
    await pump(tester, l.p, l.row.id);

    expect(move, findsOneWidget);
    await tester.tap(move);
    await tester.pumpAndSettle();

    expect(find.text('Edit transaction'), findsNothing);
    expect(find.text('Moved ${fmtMoneyTidy(2500)} to Cash'), findsOneWidget);
    final bank = l.p.transactions.singleWhere((t) => t.id == l.row.id);
    expect(bank.pairId, isNotNull);
    final leg = l.p.pairPartnerOf(bank)!;
    expect(leg.type, TxType.income);
    expect(leg.amount, 2500);
    expect(l.p.accountForKey(leg.acctKey)?.type, AccountType.cash);
    // A transfer now, so not spending.
    expect(isTransferCategory(bank.categoryId), isTrue);
    expect(l.p.atmAutoMove, isFalse);
  });

  testWidgets('Undo puts the row back as spending and removes the Cash '
      'account the move made', (tester) async {
    final l = await imported();
    await pump(tester, l.p, l.row.id);
    await tester.tap(move);
    await tester.pumpAndSettle();
    expect(l.p.accounts.where((a) => a.type == AccountType.cash), hasLength(1));

    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();

    final bank = l.p.transactions.single;
    expect(bank.id, l.row.id);
    expect(bank.pairId, isNull);
    expect(bank.categoryId, l.row.categoryId);
    expect(isTransferCategory(bank.categoryId), isFalse);
    expect(l.p.accounts.where((a) => a.type == AccountType.cash), isEmpty);
    expect(l.p.atmAutoMove, isFalse);
  });

  testWidgets('automatic moves already on stay on through the move and its '
      'Undo', (tester) async {
    final l = await imported();
    await l.p.setAtmAutoMove(true);
    await pump(tester, l.p, l.row.id);
    await tester.tap(move);
    await tester.pumpAndSettle();
    expect(l.p.atmAutoMove, isTrue);
    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    expect(l.p.atmAutoMove, isTrue);
  });

  testWidgets('a moved row reopened shows its paired transfer, not Move to '
      'Cash', (tester) async {
    final l = await imported();
    expect(await l.p.moveToCash(l.row.id), isNotNull);
    await pump(tester, l.p, l.row.id);
    expect(move, findsNothing);
    expect(find.text('Paired transfer'), findsOneWidget);
  });

  testWidgets('a withdrawal still in review has no Move to Cash in the edit '
      'sheet: its review card has Move', (tester) async {
    final l = await imported(confirm: false);
    expect(l.row.pending, isTrue);
    expect(l.p.isAtmCandidate(l.row), isTrue);
    await pump(tester, l.p, l.row.id);
    expect(find.text('Edit transaction'), findsOneWidget);
    expect(move, findsNothing);
  });

  testWidgets('a copy held by its bank reference has no Move to Cash; once '
      'confirmed it does', (tester) async {
    final l = await imported();
    await l.p.addImported([
      alert(at.add(const Duration(days: 6, milliseconds: 190))),
    ]);
    final copy = l.p.pendingTransactions.single;
    expect(l.p.refHeldPending[copy.id]?.id, l.row.id);
    await pump(tester, l.p, copy.id);
    expect(move, findsNothing);

    await l.p.confirmTransaction(copy.id);
    await tester.pumpAndSettle();
    expect(move, findsOneWidget);
  });

  testWidgets('a card or shop payment has no Move to Cash', (tester) async {
    final l = await imported(atm: false);
    expect(l.p.isAtmCandidate(l.row), isFalse);
    await pump(tester, l.p, l.row.id);
    expect(find.text('Edit transaction'), findsOneWidget);
    expect(move, findsNothing);
  });
}
