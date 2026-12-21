import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:expense_tracker/models/import_rule.dart';
import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/services/import_health.dart';
import 'package:expense_tracker/services/sms_parser.dart';

/// v2.6.0 bank senders: a readable alert from a DLT sender code the app
/// does not know is noted for the Overview, and the user can import from
/// the code or mark it not a bank. Invented senders, numbers and amounts.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const credit =
      'Your A/c No.XXXX4417 is credited with Rs.318.40 on 20-12-2026 09:28 PM '
      'and HDFC A/c linked to ravi.k-1@okhdfcbank is debited (UPI Ref '
      'No.500011122233).Current AVBL bal is Rs.2210.15 - ZQX';
  const debit =
      'Rs.1,250.00 debited from A/c XX4417 on 18-12-2026 to VPA '
      'shop.plum@okaxis. UPI Ref 500099988877. Avl Bal Rs.900.00 - ZQX';
  // A merchant's receipt names no account number.
  const receipt = 'Payment of Rs.250.00 debited for your order 88123. Thanks!';
  final at = DateTime(2026, 12, 20, 21, 29);

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    SmsTxnParser.setUserSenders(banks: const [], notBanks: const []);
  });
  tearDown(
    () => SmsTxnParser.setUserSenders(banks: const [], notBanks: const []),
  );

  group('unknownSenderAlert', () {
    test('reads a bank alert from an unknown DLT code', () {
      final t = SmsTxnParser.unknownSenderAlert('AD-ZQXBNK-S', credit, at);
      expect(t, isNotNull);
      expect(t!.type, TxType.income);
      expect(t.amount, 318.40);
      expect(t.acctKey!.split(':').last, '4417');
      final d = SmsTxnParser.unknownSenderAlert('VM-ZQXBNK', debit, at);
      expect(d!.type, TxType.expense);
      expect(d.amount, 1250);
    });

    test('ignores known senders, display names, receipts and promotions', () {
      expect(SmsTxnParser.unknownSenderAlert('VM-HDFCBK', credit, at), isNull);
      expect(SmsTxnParser.unknownSenderAlert('Zqx Bank', credit, at), isNull);
      expect(SmsTxnParser.unknownSenderAlert('AD-SHOPIN', receipt, at), isNull);
      expect(
        SmsTxnParser.unknownSenderAlert(
          'AD-ZQXBNK-S',
          '$credit Get a pre-approved loan, apply now',
          at,
        ),
        isNull,
      );
    });

    test('a code marked not a bank is never noted', () {
      SmsTxnParser.setUserSenders(banks: const [], notBanks: const ['zqxbnk']);
      expect(SmsTxnParser.unknownSenderAlert('AD-ZQXBNK-S', credit, at), isNull);
    });
  });

  group('an allowed code', () {
    test('imports, keyed by the code whatever the prefix', () {
      SmsTxnParser.setUserSenders(banks: const ['ZQXBNK'], notBanks: const []);
      final a = SmsTxnParser.parse('AD-ZQXBNK-S', credit, at);
      final b = SmsTxnParser.parse('VM-ZQXBNK', debit, at);
      expect(a!.acctKey, 'ZQXBNK:4417');
      expect(b!.acctKey, 'ZQXBNK:4417');
      expect(SmsTxnParser.knownBankCodes, contains('ZQXBNK'));
      expect(SmsTxnParser.unknownSenderAlert('AD-ZQXBNK-S', credit, at), isNull);
      expect(
        SmsTxnParser.explain('AD-ZQXBNK-S', credit, at),
        startsWith('Imports as'),
      );
    });

    test('a notification titled with the bank name keys the same account',
        () {
      SmsTxnParser.setUserSenders(banks: const ['ZQXBNK'], notBanks: const []);
      expect(SmsTxnParser.bankCodeOf('Zqx National Bank'), 'ZQXBNK');
      expect(SmsTxnParser.dedupBankOf('Zqx National Bank'), 'ZQXBNK');
      // Not without "bank" in the name, nor for letters out of order.
      expect(SmsTxnParser.bankCodeOf('Zqx Stores'), isNot('ZQXBNK'));
      expect(SmsTxnParser.bankCodeOf('Bank Kqz Nx'), isNot('ZQXBNK'));
    });

    test('matches whole, never by part', () {
      SmsTxnParser.setUserSenders(banks: const ['ZQXBNK'], notBanks: const []);
      expect(SmsTxnParser.senderLooksFinancial('AD-QXBN-S'), isFalse);
      expect(SmsTxnParser.senderLooksFinancial('AD-ZQXBNKX'), isFalse);
      expect(SmsTxnParser.parse('AD-ZQXBNKX', credit, at), isNull);
    });
  });

  group('FinanceProvider sender choices', () {
    Future<FinanceProvider> loaded() async {
      final p = FinanceProvider();
      await p.load();
      return p;
    }

    test('chooseSender feeds the parser at once and survives a reload',
        () async {
      final p = await loaded();
      final saving = p.chooseSender('zqxbnk', bank: true);
      // Before the save lands: the scan that follows reads the list now.
      expect(SmsTxnParser.senderLooksFinancial('AD-ZQXBNK-S'), isTrue);
      await saving;
      expect(
        p.importRules.where((r) => r.kind == ImportRuleKind.bankSender).single
            .pattern,
        'ZQXBNK',
      );
      SmsTxnParser.setUserSenders(banks: const [], notBanks: const []);
      await loaded();
      expect(SmsTxnParser.senderLooksFinancial('AD-ZQXBNK-S'), isTrue);
    });

    test('a later choice replaces the earlier one; clear forgets it',
        () async {
      final p = await loaded();
      await p.chooseSender('ZQXBNK', bank: true);
      await p.chooseSender('ZQXBNK', bank: false);
      final mine = p.importRules
          .where(
            (r) =>
                r.kind == ImportRuleKind.bankSender ||
                r.kind == ImportRuleKind.notBankSender,
          )
          .toList();
      expect(mine.single.kind, ImportRuleKind.notBankSender);
      expect(SmsTxnParser.senderLooksFinancial('AD-ZQXBNK-S'), isFalse);
      expect(SmsTxnParser.isChosenSender('zqxbnk'), isTrue);
      await p.clearSenderChoice('zqxbnk');
      expect(SmsTxnParser.isChosenSender('ZQXBNK'), isFalse);
    });

    test('choices travel in a backup and come back on restore', () async {
      final p = await loaded();
      await p.chooseSender('ZQXBNK', bank: true);
      final data = p.exportData();
      SharedPreferences.setMockInitialValues({});
      SmsTxnParser.setUserSenders(banks: const [], notBanks: const []);
      final fresh = await loaded();
      expect(SmsTxnParser.senderLooksFinancial('AD-ZQXBNK-S'), isFalse);
      await fresh.importData(data, replace: true);
      expect(SmsTxnParser.senderLooksFinancial('AD-ZQXBNK-S'), isTrue);
    });
  });

  group('Import health', () {
    ImportMiss miss(String sender, DateTime date) => (
      sender: sender,
      body: credit,
      date: date,
      droppedButDone: false,
      unknownSender: true,
    );

    test('keys an unknown sender by its code and warns from one', () async {
      await ImportHealth.recordUnreadable([
        miss('AD-ZQXBNK-S', at),
        // The same sender through another operator's prefix.
        miss('VM-ZQXBNK', at.add(const Duration(hours: 1))),
      ], now: at);
      final state = await ImportHealth.load(now: at);
      final h = state.banks['ZQXBNK']!;
      expect(h.unknownSender, isTrue);
      expect(h.unread, hasLength(2));
      final warnings = buildImportWarnings(state, const [], at);
      expect(warnings.first.kind, ImportWarningKind.unknownSender);
      expect(warnings.first.bank, 'ZQXBNK');
      expect(warnings.first.count, 2);
    });

    test('not a bank hides the card; an allowed sender keeps it till a scan '
        'over its alerts', () async {
      await ImportHealth.recordUnreadable([miss('AD-ZQXBNK-S', at)], now: at);
      var state = await ImportHealth.load(now: at);
      SmsTxnParser.setUserSenders(banks: const [], notBanks: const ['ZQXBNK']);
      expect(buildImportWarnings(state, const [], at), isEmpty);
      // Not a bank: a scan never drops its entry (Undo brings the card back).
      await ImportHealth.forgetImported(at);
      expect((await ImportHealth.load(now: at)).banks, contains('ZQXBNK'));

      SmsTxnParser.setUserSenders(banks: const ['ZQXBNK'], notBanks: const []);
      expect(buildImportWarnings(state, const [], at), hasLength(1));
      // A scan that started after the alert leaves it on the card.
      await ImportHealth.forgetImported(at.add(const Duration(days: 1)));
      expect((await ImportHealth.load(now: at)).banks, contains('ZQXBNK'));
      await ImportHealth.forgetImported(at);
      state = await ImportHealth.load(now: at);
      expect(state.banks, isEmpty);
    });

    test('an unreadable alert from a once-unknown sender starts afresh',
        () async {
      await ImportHealth.recordUnreadable([miss('AD-ZQXBNK-S', at)], now: at);
      SmsTxnParser.setUserSenders(banks: const ['ZQXBNK'], notBanks: const []);
      await ImportHealth.recordUnreadable([
        (
          sender: 'AD-ZQXBNK-S',
          body: 'Rs.500 debited from A/c XX4417 in a new format',
          date: at.add(const Duration(days: 1)),
          droppedButDone: false,
          unknownSender: false,
        ),
      ], now: at.add(const Duration(days: 1)));
      final h = (await ImportHealth.load(now: at)).banks['ZQXBNK']!;
      expect(h.unknownSender, isFalse);
      expect(h.unread, hasLength(1));
    });

    test('the unknown flag survives a save and load', () async {
      await ImportHealth.recordUnreadable([miss('AD-ZQXBNK-S', at)], now: at);
      final h = (await ImportHealth.load(now: at)).banks['ZQXBNK']!;
      final back = BankHealth.fromJson('ZQXBNK', h.toJson());
      expect(back.unknownSender, isTrue);
    });
  });
}
