import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';

import 'ledger_test_files.dart';

/// Review of v2.5.0's move of old card EMI charges rows from Bills &
/// Utilities to Fees & Charges: the month totals, a failed replace, a
/// hand pick and a split that must stay, and the CSV restore path. Names
/// and amounts are invented.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    setCustomCategories(const []);
    setBuiltinOverrides(const {});
  });

  Tx row(
    String id, {
    String categoryId = 'bills',
    String? emiPlanId = 'p1',
    double amount = 1200,
  }) => Tx(
    id: id,
    type: TxType.expense,
    categoryId: categoryId,
    amount: amount,
    note: '',
    date: DateTime(2026, 11, 3, 10),
    emiPlanId: emiPlanId,
  );

  Future<FinanceProvider> launch() async {
    final p = FinanceProvider();
    await p.load();
    return p;
  }

  String cat(FinanceProvider p, String id) =>
      p.transactions.firstWhere((t) => t.id == id).categoryId;

  Map<String, double> nov(FinanceProvider p) => {
    for (final e in p.expenseByCategory(DateTime(2026, 11)))
      e.key.id: e.value,
  };

  test('the month totals read the new category at once', () async {
    // 1,200 of old charges and a 1,400 power bill, both in Bills &
    // Utilities before: after the launch Fees 1,200, Bills 1,400.
    SharedPreferences.setMockInitialValues({
      'transactions_v1': jsonEncode([
        row('old1').toJson(),
        row('power1', emiPlanId: null, amount: 1400).toJson(),
      ]),
    });
    final p = await launch();
    expect(nov(p), {'fees': 1200, 'bills': 1400});
    expect(p.expenseInMonth(DateTime(2026, 11)), 2600);
  });

  test('a row moved back to Bills & Utilities by hand stays there on the '
      'next launch', () async {
    SharedPreferences.setMockInitialValues({
      'transactions_v1': jsonEncode([row('old1').toJson()]),
    });
    final p = await launch();
    expect(cat(p, 'old1'), 'fees');
    final t = p.transactions.single;
    await p.updateTransaction(t.copyWith(categoryId: 'bills'));
    final files = await currentLedgerFiles();
    final saves = files.ledgerSaves;
    final again = await launch();
    expect(cat(again, 'old1'), 'bills');
    expect(files.ledgerSaves, saves);
  });

  test('a split charges row keeps the categories its parts were given', () async {
    SharedPreferences.setMockInitialValues({
      'transactions_v1': jsonEncode([row('old1').toJson()]),
    });
    final p = await launch();
    await p.splitTransaction('old1', const [
      (categoryId: 'bills', amount: 700),
      (categoryId: 'fees', amount: 500),
    ]);
    final parts = {for (final t in p.transactions) t.categoryId: t.amount};
    expect(parts, {'bills': 700, 'fees': 500});
    final again = await launch();
    expect({
      for (final t in again.transactions) t.categoryId: t.amount,
    }, {'bills': 700, 'fees': 500});
  });

  test('a replace restore whose save fails keeps the device rows, in memory '
      'and stored', () async {
    // The backup: an old charges row. The device: one ordinary row.
    SharedPreferences.setMockInitialValues({});
    final source = await launch();
    final data = Map<String, dynamic>.from(
      jsonDecode(jsonEncode(source.exportData())) as Map,
    );
    data['transactions'] = [row('old1').toJson()];

    SharedPreferences.setMockInitialValues({
      'transactions_v1': jsonEncode([
        row('dev1', emiPlanId: null, categoryId: 'food', amount: 300).toJson(),
      ]),
    });
    final p = await launch();
    final before = await storedLedger();
    (await currentLedgerFiles()).failNextSaves = 1;
    await expectLater(
      p.importData(data, replace: true),
      throwsA(isA<FormatException>()),
    );
    expect(p.transactions.map((t) => t.id), ['dev1']);
    expect(nov(p), {'food': 300});
    expect(await storedLedger(), before);
  });

  test('a CSV restore (importTransactions) of an old charges row moves it '
      'too', () async {
    final p = await launch();
    await p.importTransactions([row('old1')], replace: true);
    expect(cat(p, 'old1'), 'fees');
  });
}
