import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:expense_tracker/models/account.dart';
import 'package:expense_tracker/models/import_rule.dart';
import 'package:expense_tracker/providers/settings_provider.dart';
import 'package:expense_tracker/screens/classifiers_screen.dart';
import 'package:expense_tracker/utils/app_theme.dart';
import 'package:expense_tracker/models/emi_plan.dart';
import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/services/import_health.dart';
import 'package:expense_tracker/services/sms_parser.dart';

/// v2.6.0 first-round review proofs. Every sender, number, name and amount
/// here is invented.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    setCustomCategories(const []);
    setBuiltinOverrides(const {});
    FinanceProvider.useIsolateCodec = false;
    SmsTxnParser.setUserSenders(banks: const [], notBanks: const []);
  });
  tearDown(() {
    SmsTxnParser.setUserSenders(banks: const [], notBanks: const []);
    FinanceProvider.figuresClock = DateTime.now;
  });

  Future<FinanceProvider> loaded() async {
    final p = FinanceProvider();
    await p.load();
    return p;
  }

  final at = DateTime(2026, 12, 18, 10, 15);

  // --- Add bank sender dialog: a bare code loses its first two letters ----

  Future<FinanceProvider> typeIntoDialog(WidgetTester tester, String typed)
      async {
    final p = await loaded();
    final s = SettingsProvider();
    await s.load();
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: p),
          ChangeNotifierProvider.value(value: s),
        ],
        child: MaterialApp(
          theme: buildAppTheme(brightness: Brightness.light, accent: s.accent),
          home: const ClassifiersScreen(initialTab: kCockpitTabImport),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    final vertical = find.byWidgetPredicate(
      (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
    );
    await tester.scrollUntilVisible(
      find.text('Add bank sender'),
      200,
      scrollable: vertical.first,
    );
    await tester.tap(find.text('Add bank sender'));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.enterText(find.byType(TextField), typed);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.widgetWithText(FilledButton, 'Add'));
    await tester.pump(const Duration(milliseconds: 300));
    return p;
  }

  List<String> bankSenderCodes(FinanceProvider p) => [
    for (final r in p.importRules)
      if (r.kind == ImportRuleKind.bankSender) r.pattern,
  ];

  testWidgets('R1 a bare sender code typed in the dialog is saved whole',
      (tester) async {
    final p = await typeIntoDialog(tester, 'zqxbnk');
    expect(bankSenderCodes(p), ['ZQXBNK']);
  });

  testWidgets('R1b a whole sender id typed in the dialog saves its code',
      (tester) async {
    final p = await typeIntoDialog(tester, 'AD-ZQXBNK-S');
    expect(bankSenderCodes(p), ['ZQXBNK']);
  });

  // --- Inbox copy and notification copy of one alert, user code ---------

  const debit =
      'Rs.1,250.00 debited from A/c XX4417 on 18-12-2026 to VPA '
      'shop.plum@okaxis. Avl Bal Rs.900.00';

  test('R2 a chosen code and its notification copy import once', () async {
    final p = await loaded();
    await p.chooseSender('ZQXBNK', bank: true);
    final inbox = SmsTxnParser.parse('AD-ZQXBNK-S', debit, at)!;
    final notif = SmsTxnParser.parse(
      'Zqx Bank',
      debit,
      at.add(const Duration(seconds: 40)),
      relaxedSender: true,
    )!;
    expect(inbox.acctKey, 'ZQXBNK:4417');
    // The notification copy keys the same account and bank.
    expect(notif.acctKey, inbox.acctKey);
    expect(
      SmsTxnParser.dedupBankOf(notif.sender),
      SmsTxnParser.dedupBankOf(inbox.sender),
    );
    // Notification captured first, then the range scan reads the inbox copy.
    final (a, _, _) = await p.addImported([notif]);
    final (b, _, _) = await p.addImported([inbox]);
    expect(a + b, 1, reason: 'one payment, one row');
    await p.confirmAllPending();
    expect(p.accountForKey('ZQXBNK:4417'), isNotNull);
    expect(p.accounts.where((x) => x.keys.any((k) => k.endsWith(':4417'))),
        hasLength(1));
  });

  test('R2c an unrelated bank brand name is not keyed to a chosen code', () {
    SmsTxnParser.setUserSenders(banks: const ['ZQXBNK'], notBanks: const []);
    expect(SmsTxnParser.bankCodeOf('Zeta Bank'), 'ZETABANK');
    expect(SmsTxnParser.bankCodeOf('State Bank of India'), 'SBI');
  });

  test('R2b control: a built-in bank and its notification copy import once',
      () async {
    final p = await loaded();
    final inbox = SmsTxnParser.parse('AD-TMBANK-S', debit, at)!;
    final notif = SmsTxnParser.parse(
      'Tamilnad Mercantile Bank',
      debit,
      at.add(const Duration(seconds: 40)),
      relaxedSender: true,
    )!;
    final (a, _, _) = await p.addImported([notif]);
    final (b, _, _) = await p.addImported([inbox]);
    expect(a + b, 1);
  });

  // --- unknownSenderAlert on things that are not bank alerts ------------

  test('R3 non-bank senders that name an account number are suggested', () {
    String? fires(String sender, String body) =>
        SmsTxnParser.unknownSenderAlert(sender, body, at)?.acctKey;
    // A payroll service echoing the salary credit.
    expect(
      fires(
        'AD-PAYRLX',
        'Salary of Rs.52,000.00 credited to your A/c XX4417 on 01-12-2026.',
      ),
      isNotNull,
    );
    // An insurer confirming an auto-debit.
    expect(
      fires(
        'VM-LIFINZ',
        'Premium of Rs.2,400.00 debited from A/c XX4417 towards policy '
            '55667788 on 05-12-2026.',
      ),
      isNotNull,
    );
    // An OTP for a card spend is not.
    expect(
      fires(
        'AD-PAYGTW',
        '482913 is your OTP for a txn of Rs.500.00 at Plum Store on card '
            'XX5521. Do not share it with anyone.',
      ),
      isNull,
    );
  });

  // --- Import health: a chosen code's later unreadable alerts -----------

  test('R4 after Add bank sender, an unreadable alert from it warns',
      () async {
    ImportMiss miss(DateTime d, {required bool unknown}) => (
      sender: 'AD-ZQXBNK-S',
      body: 'Txn of INR 75.00 done via ZQX card 4417 ref 1234',
      date: d,
      droppedButDone: !unknown,
      unknownSender: unknown,
    );
    await ImportHealth.recordUnreadable([miss(at, unknown: true)], now: at);
    // The Import tab's Add bank sender dialog: no ImportHealth.forget.
    final p = await loaded();
    await p.chooseSender('ZQXBNK', bank: true);
    expect(SmsTxnParser.dedupBankOf('AD-ZQXBNK-S'), 'ZQXBNK');
    // Later the bank sends a template the parser cannot read. One
    // droppedButDone hit is enough to warn for a known bank.
    final later = at.add(const Duration(days: 2));
    await ImportHealth.recordUnreadable([
      miss(later, unknown: false),
    ], now: later);
    final state = await ImportHealth.load(now: later);
    // A fresh entry, not merged into the unknown-sender one.
    expect(state.banks['ZQXBNK']!.unknownSender, isFalse);
    expect(state.banks['ZQXBNK']!.unread, hasLength(1));
    final w = buildImportWarnings(state, const [], later);
    expect(w, hasLength(1));
    expect(w.single.kind, ImportWarningKind.unreadable);
    expect(w.single.bank, 'ZQXBNK');
  });

  // The card's Import now scans from now minus kSilenceGiveUpDays once
  // count >= kMaxUnreadTimes (import_health_banner.dart), so the UI
  // compensates; this documents the service-level fact it compensates for.
  test('R5 more than 30 skipped alerts: since is the 31st newest', () async {
    final now = DateTime(2026, 12, 20, 12);
    final first = now.subtract(const Duration(days: 40));
    await ImportHealth.recordUnreadable([
      for (var i = 0; i < 35; i++)
        (
          sender: 'AD-ZQXBNK-S',
          body: debit,
          date: first.add(Duration(days: i)),
          droppedButDone: false,
          unknownSender: true,
        ),
    ], now: now);
    final w = buildImportWarnings(await ImportHealth.load(now: now), const [],
        now);
    expect(w.single.count, kMaxUnreadTimes);
    // Import from ZQXBNK scans from this day: the first 5 are not read.
    expect(w.single.since, first.add(const Duration(days: 5)));
  });

  // --- Delete all data --------------------------------------------------

  test('R6 Delete all data keeps sender choices; factory reset drops them',
      () async {
    final p = await loaded();
    await p.chooseSender('ZQXBNK', bank: true);
    await p.chooseSender('QQSHOP', bank: false);
    await p.clearAll();
    expect(SmsTxnParser.senderLooksFinancial('AD-ZQXBNK-S'), isTrue);
    expect(SmsTxnParser.isChosenSender('QQSHOP'), isTrue);
    await p.clearAll(includeConfig: true);
    expect(SmsTxnParser.senderLooksFinancial('AD-ZQXBNK-S'), isFalse);
    expect(SmsTxnParser.isChosenSender('QQSHOP'), isFalse);
    // A fresh isolate reading the stored rules agrees.
    SmsTxnParser.setUserSenders(banks: const ['X'], notBanks: const ['Y']);
    await loaded();
    expect(SmsTxnParser.isChosenSender('X'), isFalse);
  });

  test('R6b a failed import-rules decode leaves no stale codes', () async {
    SmsTxnParser.setUserSenders(banks: const ['ZQXBNK'], notBanks: const []);
    SharedPreferences.setMockInitialValues({'import_rules_v1': '{broken'});
    final p = await loaded();
    expect(p.loadWarnings, contains('import rules'));
    expect(SmsTxnParser.senderLooksFinancial('AD-ZQXBNK-S'), isFalse);
  });

  // --- Close account ----------------------------------------------------

  test('R7 bank closed with its card, card reopened alone: net balance is '
      'the card spends', () async {
    const sender = 'VM-ZETABK';
    const cardBody =
        'Your Zeta Bank Debit Card XX5678 was used for Rs.640.00 at '
        'Zeta Mart on 06-09-26.';
    const bankBody =
        'Rs.500.00 debited from a/c XX1234 on 05-09-26 at Zeta Mart.';
    final cardKey = SmsTxnParser.accountKeyOf(sender, cardBody).$1!;
    final bankKey = SmsTxnParser.accountKeyOf(sender, bankBody).$1!;
    ParsedTxn alert(DateTime d, double amt, String key, String body,
            {double? bal, bool debitCard = false}) =>
        ParsedTxn(
          type: TxType.expense,
          amount: amt,
          merchant: 'Zeta Mart',
          date: d,
          ref: null,
          categoryId: 'other_expense',
          sender: sender,
          rawBody: '$body ${d.toIso8601String()}',
          acctKey: key,
          balanceAfter: bal,
          isDebitCard: debitCard,
        );
    final p = await loaded();
    await p.addImported([
      alert(DateTime(2026, 9, 5, 10), 500, bankKey, bankBody, bal: 50000),
      alert(DateTime(2026, 9, 6, 10), 640, cardKey, cardBody,
          debitCard: true),
    ]);
    await p.confirmAllPending();
    final bank = p.accountForKey(bankKey)!;
    final card = p.accountForKey(cardKey)!;
    expect(p.linkedAccountOf(card)?.id, bank.id);
    expect(p.netWorth, closeTo(49360, 0.01));
    // closeAccountFlow closes the bank and its open debit cards.
    await p.closeAccount(bank.id);
    await p.closeAccount(card.id);
    expect(p.netWorth, closeTo(0, 0.01));
    // Reopened from Closed accounts on its own.
    await p.reopenAccount(card.id);
    expect(p.netWorth, closeTo(-640, 0.01));
    // The common path: the bank reopened alone, its card still closed. The
    // card's rows return to the bank balance (linkedAccountOf ignores the
    // card's own closed flag).
    await p.closeAccount(card.id);
    await p.reopenAccount(bank.id);
    expect(p.netWorth, closeTo(49360, 0.01));
  });

  test('R7b a closed credit card still takes new SMS rows, out of net '
      'balance', () async {
    const sender = 'VM-HDFCBK';
    const body = 'Rs.900.00 spent on Card XX8812 at Plum Store.';
    final key = SmsTxnParser.accountKeyOf(sender, body).$1!;
    ParsedTxn spend(double amt, Duration ago) => ParsedTxn(
      type: TxType.expense,
      amount: amt,
      merchant: 'Plum Store',
      date: DateTime.now().subtract(ago),
      ref: null,
      categoryId: 'other_expense',
      sender: sender,
      rawBody: '$body $amt',
      acctKey: key,
      isCard: true,
    );
    final p = await loaded();
    await p.addImported([spend(300, const Duration(days: 2))]);
    await p.confirmAllPending();
    final id = p.accountForKey(key)!.id;
    expect(p.accountById(id)!.isCard, isTrue);
    await p.setManualBalance(id, 1000);
    final open = p.netWorth;
    await p.closeAccount(id);
    final before = p.netWorth;
    expect(before, isNot(open));
    final accounts = p.accounts.length;
    final spent = p.totalExpense;
    await p.addImported([spend(900, const Duration(minutes: 5))]);
    await p.confirmAllPending();
    expect(p.accounts.length, accounts, reason: 'no second account');
    expect(p.accountForKey(key)!.id, id);
    expect(p.accountForKey(key)!.isClosed, isTrue);
    expect(p.netWorth, before, reason: 'the new debt is not in net balance');
    expect(p.totalExpense, closeTo(spent + 900, 0.01));
  });

  // --- Import from CODE when Home is busy or the scan fails --------------

  test('R9 the unknown-sender card survives the choice until a scan ran',
      () async {
    final now = DateTime(2026, 12, 20, 12);
    final alert = DateTime(2026, 12, 18, 10, 15);
    await ImportHealth.recordUnreadable([
      (
        sender: 'AD-ZQXBNK-S',
        body: debit,
        date: alert,
        droppedButDone: false,
        unknownSender: true,
      ),
    ], now: now);
    Future<List<ImportWarning>> shown() async => buildImportWarnings(
      await ImportHealth.load(now: now),
      const [],
      now,
    );
    expect(await shown(), hasLength(1));
    final p = await loaded();
    await p.chooseSender('ZQXBNK', bank: true);
    // The choice alone does not drop the record.
    expect(await shown(), hasLength(1));
    // A scan that began after the alert did not read it: the card stays.
    await ImportHealth.forgetImported(DateTime(2026, 12, 19, 8));
    expect(await shown(), hasLength(1));
    // A scan from the alert's day or earlier read it: the card goes.
    await ImportHealth.forgetImported(DateTime(2026, 12, 18, 20));
    expect(await shown(), isEmpty);
  });

  test('R9b a code marked not a bank is hidden and never forgotten',
      () async {
    final now = DateTime(2026, 12, 20, 12);
    await ImportHealth.recordUnreadable([
      (
        sender: 'AD-QQSHOP-S',
        body: debit,
        date: DateTime(2026, 12, 18, 10, 15),
        droppedButDone: false,
        unknownSender: true,
      ),
    ], now: now);
    final p = await loaded();
    await p.chooseSender('QQSHOP', bank: false);
    final state = await ImportHealth.load(now: now);
    expect(buildImportWarnings(state, const [], now), isEmpty);
    await ImportHealth.forgetImported(DateTime(2026, 12, 1));
    final after = await ImportHealth.load(now: now);
    expect(after.banks.containsKey('QQSHOP'), isTrue);
  });

  test('explain tells a code marked not a bank from an unknown one', () async {
    final p = await loaded();
    await p.chooseSender('QQSHOP', bank: false);
    final msg = SmsTxnParser.explain('AD-QQSHOP-S', debit, at);
    expect(msg, contains('You marked sender code "QQSHOP" as not a bank'));
    final other = SmsTxnParser.explain('AD-ZQXBNK-S', debit, at);
    expect(other, contains('is not in the app\'s list of banks'));
  });

  // --- Merge restore of a conflicting choice ----------------------------

  test('R10 merge keeps this phone\'s choice for a code, not the file\'s',
      () async {
    final p = await loaded();
    await p.chooseSender('ZQXBNK', bank: true);
    final data = p.exportData();
    SharedPreferences.setMockInitialValues({});
    SmsTxnParser.setUserSenders(banks: const [], notBanks: const []);
    final device = await loaded();
    await device.chooseSender('ZQXBNK', bank: false);
    await device.importData(data, replace: false);
    final mine = [
      for (final r in device.importRules)
        if (r.pattern == 'ZQXBNK') r.kind,
    ];
    expect(mine, [ImportRuleKind.notBankSender]);
    // The device said Not a bank, and still does.
    expect(SmsTxnParser.senderLooksFinancial('AD-ZQXBNK-S'), isFalse);
  });

  test('R8 a closed card waits on its EMI bills; reopened, they are added '
      'dated on their bills', () async {
    final clock = DateTime(2026, 12, 10, 12);
    FinanceProvider.figuresClock = () => clock;
    SharedPreferences.setMockInitialValues({
      'accounts_v1': jsonEncode([
        Account(
          id: 'card1',
          name: 'Test card',
          type: AccountType.creditCard,
          keys: const {},
          creditLimit: 200000,
          manualBalance: 90000,
          manualBalanceAt: DateTime(2026, 11, 30),
          emiPlans: [
            EmiPlan(
              id: 'p1',
              label: 'Test phone',
              principal: 90000,
              months: 12,
              ratePct: 15,
              fee: 199,
              firstBill: DateTime(2026, 12, 3),
              setupDay: DateTime(2026, 11, 20),
            ),
          ],
        ).toJson(),
      ]),
    });
    final p = await loaded();
    await p.closeAccount('card1');
    expect(await p.postDueEmiCharges(clock), isEmpty);
    expect(p.emiPlanById('p1')!.plan.chargedThrough, isNull);
    await p.reopenAccount('card1');
    final added = await p.postDueEmiCharges(clock);
    expect(added, hasLength(1));
    final row = p.transactions.firstWhere((t) => t.id == added.single);
    expect(row.date, DateTime(2026, 12, 3));
    expect(row.emiPlanId, 'p1');
    expect(p.emiPlanById('p1')!.plan.chargedThrough, DateTime(2026, 12, 3));
    expect(await p.postDueEmiCharges(clock), isEmpty);
  });
}
