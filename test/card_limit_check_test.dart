import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:expense_tracker/models/account.dart';
import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/providers/settings_provider.dart';
import 'package:expense_tracker/screens/accounts_screen.dart';
import 'package:expense_tracker/screens/home_screen.dart';
import 'package:expense_tracker/look/look_parts.dart';
import 'package:expense_tracker/services/drive_backup_service.dart';
import 'package:expense_tracker/widgets/card_limit_card.dart';
import 'package:expense_tracker/widgets/lock_gate.dart';

/// A card's owed amount is its limit less what the bank says is available, so
/// a limit entered too low hides part of what is owed. Every name, number and
/// amount here is invented.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final now = DateTime.now();
  DateTime daysAgo(int d) => now.subtract(Duration(days: d, minutes: 5));

  Tx row(
    String id,
    double amount,
    DateTime date, {
    double? left,
    TxType type = TxType.expense,
  }) => Tx(
    id: id,
    type: type,
    categoryId: type == TxType.expense ? 'other_expense' : 'other_income',
    amount: amount,
    note: '',
    smsBody: 'Rs.$amount',
    date: date,
    source: TxSource.sms,
    sender: 'VM-DEMOBK',
    acctKey: 'DEMO:4523',
    balanceAfter: left,
  );

  Future<FinanceProvider> load(
    List<Tx> txs, {
    double? limit,
    bool closed = false,
    double? manual,
  }) async {
    SharedPreferences.setMockInitialValues({
      'transactions_v1': jsonEncode([for (final t in txs) t.toJson()]),
      'accounts_v1': jsonEncode([
        Account(
          id: 'c1',
          name: 'Demo Card',
          type: AccountType.creditCard,
          keys: const {'DEMO:4523'},
          creditLimit: limit,
          closedAt: closed ? now : null,
          manualBalance: manual,
          manualBalanceAt: manual == null ? null : now,
        ).toJson(),
      ]),
    });
    final p = FinanceProvider();
    await p.load();
    return p;
  }

  /// A limit of 3,00,000 with 15,000 owed, then two large purchases.
  List<Tx> big() => [
    row('a', 1000, daysAgo(9), left: 285000),
    row('b', 125000, daysAgo(1), left: 160000),
    row('c', 45000, daysAgo(1).add(const Duration(minutes: 1)), left: 115000),
  ];
  Account of(FinanceProvider p) => p.accountById('c1')!;

  test(
    'a limit lower than the alerts allow is named, with the proof',
    () async {
      final p = await load(big(), limit: 130000);
      // What the wrong limit makes of 1,85,000 owed.
      expect(p.accountOutstanding(of(p)), 15000);
      // The first alert had 285000 after its own 1000.
      expect(p.cardLimitAtLeast(of(p))!.amount, 286000);
      expect(p.cardLimitsTooLow().single.id, 'c1');
      expect(p.cardOwedWithLimit(of(p), 300000), 185000);
      await p.setCreditLimit('c1', 300000);
      expect(p.accountOutstanding(of(p)), 185000);
      expect(p.cardLimitsTooLow(), isEmpty);
    },
  );

  test('one purchase is proof enough', () async {
    final p = await load([
      row('b', 125000, daysAgo(1), left: 160000),
    ], limit: 175000);
    expect(p.accountOutstanding(of(p)), 15000);
    expect(p.cardLimitAtLeast(of(p))!.amount, 285000);
    expect(p.cardLimitsTooLow(), hasLength(1));
  });

  test("It's right is kept for that limit only", () async {
    final p = await load(big(), limit: 130000);
    final said = {FinanceProvider.cardLimitKey(of(p))};
    expect(p.cardLimitsTooLow(ignored: said), isEmpty);
    await p.setCreditLimit('c1', 150000);
    expect(p.cardLimitsTooLow(ignored: said), hasLength(1));
  });

  test('asks nothing of a right limit, a guessed one, a set amount, a small '
      'credit, an old alert or a closed card', () async {
    expect((await load(big(), limit: 300000)).cardLimitsTooLow(), isEmpty);
    expect((await load(big())).cardLimitsTooLow(), isEmpty);
    expect(
      (await load(big(), limit: 130000, manual: 185000)).cardLimitsTooLow(),
      isEmpty,
    );
    expect(
      (await load(big(), limit: 130000, closed: true)).cardLimitsTooLow(),
      isEmpty,
    );
    // Paid in full, then a refund of 400.
    expect(
      (await load([
        row('r', 400, daysAgo(2), left: 100400, type: TxType.income),
      ], limit: 100000)).cardLimitsTooLow(),
      isEmpty,
    );
    // The bank lowered the limit months ago.
    expect(
      (await load([
        row('old', 500, daysAgo(80), left: 290000),
        row('new', 500, daysAgo(2), left: 90000),
      ], limit: 100000)).cardLimitsTooLow(),
      isEmpty,
    );
  });

  test(
    'a small refund on a paid card does not make its limit look too low',
    () async {
      // The bank then owes 400, 1,500 is more than a refund explains.
      for (final (refund, line) in [
        (400.0, 'The bank then owes you ₹400.'),
        (1000.0, 'The bank then owes you ₹1,000.'),
        (1500.0, null),
      ]) {
        final p = await load([
          row(
            'r',
            refund,
            daysAgo(2),
            left: 100000 + refund,
            type: TxType.income,
          ),
        ], limit: 100000);
        final said = cardLimitLine(p, of(p), 100000);
        line == null
            ? expect(said, startsWith('Looks too low: on '))
            : expect(said, line);
        // The words while typing and the warning agree.
        expect(p.cardLimitsTooLow().isEmpty, line != null);
      }
    },
  );
  testWidgets('the limit being typed says what is then owed, or that it is '
      'too low', (tester) async {
    late FinanceProvider p;
    await tester.runAsync(() async => p = await load(big(), limit: 130000));
    final settings = SettingsProvider();
    await tester.runAsync(settings.load);
    late BuildContext page;
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: p),
          ChangeNotifierProvider.value(value: settings),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) {
                page = context;
                return const SizedBox();
              },
            ),
          ),
        ),
      ),
    );
    showCreditLimitDialog(page, of(p));
    await tester.pumpAndSettle();
    expect(find.textContaining('Looks too low: on '), findsOneWidget);
    expect(find.textContaining('₹2,86,000 available'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '300000');
    await tester.pump();
    expect(find.text('You then owe ₹1,85,000.'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '');
    await tester.pump();
    expect(find.textContaining('You then owe'), findsNothing);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
  });

  for (final look in AppLook.values) {
    testWidgets('${look.name}: the warning shows, It is right keeps the '
        'limit and Undo asks again, and Set the limit ends it', (tester) async {
      appLocked.value = false;
      addTearDown(() => appLocked.value = true);
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      late FinanceProvider p;
      await tester.runAsync(() async => p = await load(big(), limit: 130000));
      final settings = SettingsProvider();
      await tester.runAsync(() async {
        await settings.load();
        await settings.setLook(look);
      });
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider.value(value: p),
            ChangeNotifierProvider.value(value: settings),
            Provider<DriveBackupService>(create: (_) => DriveBackupService()),
          ],
          child: const MaterialApp(home: HomeScreen()),
        ),
      );
      Future<void> settle() async {
        for (var i = 0; i < 12; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
      }

      await settle();
      if (look != AppLook.classic) {
        await tester.ensureVisible(find.text('Check a card'));
        await tester.tap(find.text('Check a card'));
        await settle();
      }
      final notice = find.text('Check the limit of Demo Card').hitTestable();
      expect(notice, findsOneWidget);
      expect(
        find.textContaining(
          'If the limit is too low, the app shows ₹1,56,000 or more too '
          'little owed',
        ),
        findsOneWidget,
      );
      await tester.tap(find.text("It's right").hitTestable());
      await settle();
      expect(notice, findsNothing);
      expect(of(p).creditLimit, 130000);
      await tester.tap(find.text('Undo'));
      await settle();
      expect(notice, findsOneWidget);
      await tester.tap(find.text('Set the limit').hitTestable());
      await settle();
      await tester.enterText(find.byType(TextField), '300000');
      await tester.pump();
      await tester.tap(find.text('Save'));
      await settle();
      expect(of(p).creditLimit, 300000);
      expect(notice, findsNothing);
      expect(find.byType(CardLimitNotice).hitTestable(), findsNothing);
      if (look != AppLook.classic) {
        expect(find.byType(LookPage), findsOneWidget);
      }
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 8));
    });
  }
}
