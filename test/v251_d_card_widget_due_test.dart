import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:expense_tracker/models/account.dart';
import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/providers/settings_provider.dart';
import 'package:expense_tracker/services/card_bill.dart';
import 'package:expense_tracker/services/home_widgets_service.dart';

/// v2.5.1: the Card cycle widget's due date follows the Accounts card row:
/// a due date only while the card owes something and its bill is unpaid,
/// with the day a bill not generated yet generates, so Kotlin can turn
/// "Due" into "Overdue" and drop it by its own clock. Names and amounts are
/// invented; the clock is fixed at 16 Dec 2026.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final now = DateTime(2026, 12, 16, 12);

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    setCustomCategories(const []);
    setBuiltinOverrides(const {});
  });

  Account card(
    String id, {
    double? owes = 20000,
    int? dueDay,
    int? statementDay,
    String? billPaidMonth,
  }) => Account(
    id: id,
    name: 'Test card $id',
    type: AccountType.creditCard,
    keys: const {},
    creditLimit: 200000,
    manualBalance: owes,
    manualBalanceAt: owes == null ? null : DateTime(2026, 12, 14),
    dueDay: dueDay,
    statementDay: statementDay,
    billPaidMonth: billPaidMonth,
  );

  Future<Map<String, Map<String, dynamic>>> cardsOf(
    List<Account> accounts,
  ) async {
    SharedPreferences.setMockInitialValues({
      'accounts_v1': jsonEncode([for (final a in accounts) a.toJson()]),
    });
    final p = FinanceProvider();
    await p.load();
    final s = SettingsProvider();
    await s.load();
    final snap =
        jsonDecode(
              jsonEncode(
                buildHomeWidgetSnapshot(
                  p,
                  s,
                  now,
                  const [],
                  patterns: const [],
                ),
              ),
            )
            as Map<String, dynamic>;
    return {
      for (final c in (snap['cards'] as List).cast<Map<String, dynamic>>())
        c['id'] as String: c,
    };
  }

  test('billed and due: the due day, no bill day', () async {
    final cards = await cardsOf([
      card('six', dueDay: 22),
      card('two', dueDay: 18),
    ]);
    expect(cards['six']!['dueDay'], epochDay(DateTime(2026, 12, 22)));
    expect(cards['six']!.containsKey('billDay'), isFalse);
    expect(cards['two']!['dueDay'], epochDay(DateTime(2026, 12, 18)));
    expect(cards['two']!.containsKey('billDay'), isFalse);
  });

  test('overdue: the past due day, which Kotlin draws as Overdue', () async {
    final cards = await cardsOf([card('late', dueDay: 13)]);
    expect(cards['late']!['dueDay'], epochDay(DateTime(2026, 12, 13)));
    expect(cards['late']!.containsKey('billDay'), isFalse);
  });

  test('billed with a statement day: due day only, the bill is out', () async {
    // Statement 1 Dec, due 22 Dec: billed today.
    final cards = await cardsOf([card('stmt', dueDay: 22, statementDay: 1)]);
    expect(cards['stmt']!['dueDay'], epochDay(DateTime(2026, 12, 22)));
    expect(cards['stmt']!.containsKey('billDay'), isFalse);
  });

  test(
    'not billed yet: the next due day and the day its bill generates',
    () async {
      final cards = await cardsOf([card('next', dueDay: 6, statementDay: 18)]);
      expect(cards['next']!['dueDay'], epochDay(DateTime(2027, 1, 6)));
      expect(cards['next']!['billDay'], epochDay(DateTime(2026, 12, 18)));
    },
  );

  test('paid but still owing: the next bill, from the day the app calls it '
      'billed', () async {
    final cards = await cardsOf([
      card('paid', dueDay: 22, statementDay: 3, billPaidMonth: '2026-12'),
      // No statement day: billed the day after the paid cycle's due day.
      card('nostmt', dueDay: 22, billPaidMonth: '2026-12'),
      // Statement on the due day: its 22 Dec statement is the paid cycle's
      // due day, still paid; billed from the day after.
      card('same', dueDay: 22, statementDay: 22, billPaidMonth: '2026-12'),
    ]);
    expect(cards['paid']!['dueDay'], epochDay(DateTime(2027, 1, 22)));
    expect(cards['paid']!['billDay'], epochDay(DateTime(2027, 1, 3)));
    expect(cards['nostmt']!['dueDay'], epochDay(DateTime(2027, 1, 22)));
    expect(cards['nostmt']!['billDay'], epochDay(DateTime(2026, 12, 23)));
    expect(cards['same']!['dueDay'], epochDay(DateTime(2027, 1, 22)));
    expect(cards['same']!['billDay'], epochDay(DateTime(2026, 12, 23)));
  });

  test('paid but owing: the bill day is the first day the app shows it '
      'billed, for every day of two months', () async {
    for (final stmt in [null, 3, 15, 22, 28]) {
      final acc = card(
        'p',
        dueDay: 22,
        statementDay: stmt,
        billPaidMonth: '2026-12',
      );
      final row = (await cardsOf([acc]))['p']!;
      for (var k = 0; k < 60; k++) {
        final day = DateTime(now.year, now.month, now.day + k, 12);
        final st = cardBillStatus(acc, day)!;
        final billed =
            st.phase == CardBillPhase.billed &&
            epochDay(st.due) == row['dueDay'];
        final shown = epochDay(day) >= (row['billDay'] as int);
        if (epochDay(day) <= (row['dueDay'] as int)) {
          expect(shown, billed, reason: 'statement $stmt, $day');
        }
      }
    }
  });

  test('owes nothing, in credit, unknown or no due day: no due date', () async {
    final cards = await cardsOf([
      card('zero', owes: 0, dueDay: 22),
      card('credit', owes: -1500, dueDay: 22),
      card('unknown', owes: null, dueDay: 22),
      card('noday'),
    ]);
    for (final id in ['zero', 'credit', 'unknown', 'noday']) {
      expect(cards[id]!['dueDay'], isNull, reason: id);
      expect(cards[id]!.containsKey('billDay'), isFalse, reason: id);
    }
  });
}
