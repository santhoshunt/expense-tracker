import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:expense_tracker/models/account.dart';
import 'package:expense_tracker/models/emi_plan.dart';
import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';

/// v2.3.9: a built-in Fees & Charges spending category, where new card EMI
/// charges rows go. Names and amounts are invented.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final clock = DateTime(2026, 12, 10, 12);

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    setCustomCategories(const []);
    setBuiltinOverrides(const {});
    FinanceProvider.figuresClock = () => clock;
  });
  tearDown(() => FinanceProvider.figuresClock = DateTime.now);

  test('is a built-in spending category, named as the others are', () {
    final c = categoryById(kFeesCategoryId);
    expect(c.id, 'fees');
    expect(c.label, 'Fees & Charges');
    expect(c.type, TxType.expense);
    expect(c.isTransfer, isFalse);
    expect(isTransferCategory(kFeesCategoryId), isFalse);
    expect(c.icon, Icons.percent);
    expect(c.iconKey, 'percent');
    expect(allCategories.where((x) => x.id == 'fees'), hasLength(1));
    // Other income stays last: unknown ids fall back to it.
    expect(kCategories.last.id, 'other_income');
    // Right after Education, before the transfer categories.
    final ids = [for (final c in kCategories) c.id];
    expect(ids.indexOf('fees'), ids.indexOf('education') + 1);
  });

  test('its look survives an override round trip', () {
    final edited = TxCategory.fromJson(categoryById('fees').toJson());
    expect(edited.icon, Icons.percent);
    expect(edited.color, categoryById('fees').color);
  });

  Account card(List<EmiPlan> plans) => Account(
    id: 'card1',
    name: 'Test card',
    type: AccountType.creditCard,
    keys: const {},
    creditLimit: 200000,
    manualBalance: 90000,
    manualBalanceAt: DateTime(2026, 11, 30),
    emiPlans: plans,
  );

  final plan = EmiPlan(
    id: 'p1',
    label: 'Test phone',
    principal: 90000,
    months: 12,
    ratePct: 15,
    fee: 199,
    firstBill: DateTime(2026, 12, 3),
    setupDay: DateTime(2026, 11, 20),
  );

  test('a new charges row goes to Fees & Charges; one already recorded in '
      'Bills & Utilities moves there too', () async {
    final old = Tx(
      id: 'old1',
      type: TxType.expense,
      categoryId: 'bills',
      amount: 1200,
      note: '',
      date: DateTime(2026, 11, 3),
      emiPlanId: 'p0',
    );
    SharedPreferences.setMockInitialValues({
      'accounts_v1': jsonEncode([
        card([plan]).toJson(),
      ]),
      'transactions_v1': jsonEncode([old.toJson()]),
    });
    final p = FinanceProvider();
    await p.load();
    final id = (await p.postDueEmiCharges(clock)).single;
    final row = p.transactions.firstWhere((t) => t.id == id);
    expect(kEmiChargesCategoryId, 'fees');
    expect(row.categoryId, 'fees');
    expect(row.category.label, 'Fees & Charges');
    expect(
      p.transactions.firstWhere((t) => t.id == 'old1').categoryId,
      'fees',
    );
    // It counts as spending in its month.
    expect(p.expenseInMonth(DateTime(2026, 12)), closeTo(row.amount, 0.001));
  });

  test('backups carry the version, and a restore keeps fees rows', () async {
    final p = FinanceProvider();
    await p.load();
    await p.addTransaction(
      type: TxType.expense,
      categoryId: kFeesCategoryId,
      amount: 250,
      note: 'Test annual fee',
      date: DateTime(2026, 12, 5, 10),
    );
    final data = jsonDecode(jsonEncode(p.exportData())) as Map<String, dynamic>;
    expect(data['version'], FinanceProvider.backupVersion);
    final q = FinanceProvider();
    await q.load();
    await q.importData(data, replace: true);
    expect(q.transactions.single.categoryId, kFeesCategoryId);
  });
}
