import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:expense_tracker/models/account.dart';
import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/providers/settings_provider.dart';
import 'package:expense_tracker/services/card_bill.dart';
import 'package:expense_tracker/services/home_widgets_service.dart';

/// Reviewer proofs for v2.5.1's Card cycle widget due line. The Kotlin rule
/// in HomeWidgets.kt card() (lines 2067-2080) is transcribed below as
/// [kotlinLine] so a snapshot made on one day can be drawn on a later day
/// and compared with what the app itself would show on that later day.
/// Fixed clocks, invented names and amounts.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    setCustomCategories(const []);
    setBuiltinOverrides(const {});
  });

  /// HomeWidgets.kt card(): `due` kept when billDay is absent or reached
  /// and no more than BILL_GRACE_DAYS (7) days past; "Due" on or before the
  /// due day, else "Overdue". Returns (word, epoch due day) or null.
  (String, int)? kotlinLine(Map<String, dynamic> c, int t) {
    final d = c['dueDay'] as int?;
    final bill = c['billDay'] as int?;
    if (d == null) return null;
    if (bill != null && t < bill) return null;
    if (d - t < -7) return null;
    return (d >= t ? 'Due' : 'Overdue', d);
  }

  /// What the app's row says on [day], reduced to the widget's words:
  /// Due or Overdue for a billed bill, nothing for not billed or paid.
  (String, int)? appLine(Account a, DateTime day) {
    final s = cardBillStatus(a, day);
    if (s == null || s.phase != CardBillPhase.billed) return null;
    return (s.daysUntil >= 0 ? 'Due' : 'Overdue', epochDay(s.due));
  }

  Account card({required int dueDay, int? statementDay, String? paid}) =>
      Account(
        id: 'c',
        name: 'Test card',
        type: AccountType.creditCard,
        keys: const {},
        creditLimit: 150000,
        manualBalance: 18000,
        manualBalanceAt: DateTime(2026, 11, 1),
        dueDay: dueDay,
        statementDay: statementDay,
        billPaidMonth: paid,
      );

  Future<Map<String, dynamic>> snapshotCard(
    FinanceProvider p,
    SettingsProvider s,
    DateTime now,
  ) async {
    final snap =
        jsonDecode(
              jsonEncode(
                buildHomeWidgetSnapshot(p, s, now, const [], patterns: const []),
              ),
            )
            as Map<String, dynamic>;
    return (snap['cards'] as List).cast<Map<String, dynamic>>().single;
  }

  final configs = <String, Account>{
    'due 13, no statement day': card(dueDay: 13),
    'statement 18, due 6': card(dueDay: 6, statementDay: 18),
    'statement 15, due 31': card(dueDay: 31, statementDay: 15),
    'statement 31, due 20': card(dueDay: 20, statementDay: 31),
    'statement 3, due 22, Dec paid': card(
      dueDay: 22,
      statementDay: 3,
      paid: '2026-12',
    ),
  };

  for (final MapEntry(key: name, value: account) in configs.entries) {
    test('$name: at sync the widget says what the app says, '
        'and between syncs it never says something the app does not', () async {
      SharedPreferences.setMockInitialValues({
        'accounts_v1': jsonEncode([account.toJson()]),
      });
      final p = FinanceProvider();
      await p.load();
      final s = SettingsProvider();
      await s.load();
      final blanks = <String>[];
      for (var i = 0; i < 75; i++) {
        final made = DateTime(2026, 11, 20 + i, 12);
        final c = await snapshotCard(p, s, made);
        final t0 = epochDay(made);
        expect(
          kotlinLine(c, t0),
          appLine(account, made),
          reason: 'synced on $made',
        );
        for (var k = 1; k <= 12; k++) {
          final later = DateTime(made.year, made.month, made.day + k, 12);
          final w = kotlinLine(c, t0 + k);
          final a = appLine(account, later);
          if (w != null) {
            expect(w, a, reason: 'snapshot $made drawn $k days later');
          } else if (a != null) {
            blanks.add('${made.month}/${made.day}+$k');
          }
        }
      }
      // ignore: avoid_print
      print('$name: blank while the app shows a bill: ${blanks.length} '
          '(first ${blanks.take(6).join(', ')})');
    });
  }

  test('day 7 past due is still shown in the app and the widget; day 8 '
      'moves the app to the next cycle', () async {
    final a = card(dueDay: 13);
    final day7 = cardBillStatus(a, DateTime(2026, 12, 20))!;
    expect(day7.daysUntil, -7);
    expect(day7.phase, CardBillPhase.billed);
    final day8 = cardBillStatus(a, DateTime(2026, 12, 21))!;
    expect(day8.due, DateTime(2027, 1, 13));
    expect(kCardOverdueDays, 7);
  });
}
