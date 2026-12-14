import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:expense_tracker/models/emi_plan.dart';
import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';

import 'ledger_test_files.dart';

/// v2.5.0: EMI charges rows v2.3.8 recorded in Bills & Utilities move to
/// Fees & Charges on every launch and restore. Names and amounts are
/// invented.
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
    bool userCategorized = false,
    double amount = 1200,
  }) => Tx(
    id: id,
    type: TxType.expense,
    categoryId: categoryId,
    amount: amount,
    note: '',
    date: DateTime(2026, 11, 3),
    emiPlanId: emiPlanId,
    userCategorized: userCategorized,
  );

  /// Old charges row, a hand-picked one, an ordinary bill, a new one.
  List<Tx> mixed() => [
    row('old1'),
    row('picked1', userCategorized: true, amount: 1300),
    row('power1', emiPlanId: null, amount: 1400),
    row('new1', categoryId: kFeesCategoryId, amount: 1500),
  ];

  Map<String, String> categories(FinanceProvider p) => {
    for (final t in p.transactions) t.id: t.categoryId,
  };

  const moved = {
    'old1': 'fees',
    'picked1': 'bills',
    'power1': 'bills',
    'new1': 'fees',
  };

  Future<FinanceProvider> launch() async {
    final p = FinanceProvider();
    await p.load();
    return p;
  }

  test('a launch moves only the old charges rows, and saves them', () async {
    SharedPreferences.setMockInitialValues({
      'transactions_v1': jsonEncode([for (final t in mixed()) t.toJson()]),
    });
    final p = await launch();
    expect(kEmiChargesCategoryId, kFeesCategoryId);
    expect(categories(p), moved);
    final stored = jsonDecode((await storedLedger())!) as List;
    expect({
      for (final e in stored)
        (e as Map)['id']: Tx.fromJson(Map<String, dynamic>.from(e)).categoryId,
    }, moved);
    // In place: still not hand-picked.
    expect(
      p.transactions.firstWhere((t) => t.id == 'old1').userCategorized,
      isFalse,
    );
  });

  test('a launch with nothing to move saves nothing; one with a row back '
      'saves once', () async {
    SharedPreferences.setMockInitialValues({
      'transactions_v1': jsonEncode([for (final t in mixed()) t.toJson()]),
    });
    await launch();
    final files = await currentLedgerFiles();
    final saves = files.ledgerSaves;
    final again = await launch();
    expect(files.ledgerSaves, saves);
    expect(categories(again), moved);

    // The row is back in Bills & Utilities, as an older copy would bring.
    await writeStoredLedger(
      jsonEncode([for (final t in mixed()) t.toJson()]),
    );
    final third = await launch();
    expect(files.ledgerSaves, saves + 1);
    expect(categories(third), moved);
  });

  Future<Map<String, dynamic>> olderBackup() async {
    final source = await launch();
    final data = Map<String, dynamic>.from(
      jsonDecode(jsonEncode(source.exportData())) as Map,
    );
    data['transactions'] = [for (final t in mixed()) t.toJson()];
    return data;
  }

  test('a replace restore of an older backup moves them at once', () async {
    final data = await olderBackup();
    SharedPreferences.setMockInitialValues({});
    final p = await launch();
    await p.importData(data, replace: true);
    expect(categories(p), moved);
    final stored = jsonDecode((await storedLedger())!) as List;
    expect(
      stored
          .map((e) => Tx.fromJson(Map<String, dynamic>.from(e as Map)))
          .firstWhere((t) => t.id == 'old1')
          .categoryId,
      kFeesCategoryId,
    );
  });

  test('a merge restore moves the rows it brings', () async {
    final data = await olderBackup();
    SharedPreferences.setMockInitialValues({});
    final p = await launch();
    await p.importData(data, replace: false);
    expect(categories(p), moved);
  });
}
