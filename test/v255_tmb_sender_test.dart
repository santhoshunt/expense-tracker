import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/services/sms_parser.dart';
import 'package:flutter_test/flutter_test.dart';

// Invented alerts in Tamilnad Mercantile Bank's (TMB's) credit format: every
// name, number and amount is made up.
const _upiIn =
    'Your A/c No.XXXX4417 is credited with Rs.318.40 on 20-12-2026 09:28 PM '
    'and HDFC A/c linked to ravi.k-1@okhdfcbank is debited (UPI Ref '
    'No.500011122233).Current AVBL bal is Rs.2210.15 - TMB';
const _upiIn2 =
    'Your A/c No.XXXX4417 is credited with Rs.64.50 on 20-12-2026 10:11 PM '
    'and KKBK A/c linked to meena55-2@okicici is debited (UPI Ref '
    'No.500044455566).Current AVBL bal is Rs.2274.65 - TMB';

final _at = DateTime(2026, 12, 20, 21, 29);

void main() {
  group('Tamilnad Mercantile Bank inbox sender', () {
    test('the DLT sender passes the inbox (strict) sender check', () {
      expect(SmsTxnParser.senderLooksFinancial('AD-TMBANK-S'), isTrue);
      expect(SmsTxnParser.senderLooksFinancial('JD-TMBANK'), isTrue);
      expect(SmsTxnParser.bankCodeOf('AD-TMBANK-S'), 'TMBANK');
    });

    test('a UPI credit imports as income on the TMB account', () {
      final t = SmsTxnParser.parse('AD-TMBANK-S', _upiIn, _at);
      expect(t, isNotNull);
      expect(t!.type, TxType.income);
      expect(t.amount, 318.40);
      expect(t.acctKey, 'TMBANK:4417');
      expect(t.balanceAfter, 2210.15);
      expect(t.ref, isNotNull);
    });

    test('the second format (other bank named before "A/c") also imports',
        () {
      final t = SmsTxnParser.parse('VM-TMBANK-S', _upiIn2, _at);
      expect(t, isNotNull);
      expect(t!.type, TxType.income);
      expect(t.amount, 64.50);
      expect(t.acctKey, 'TMBANK:4417');
    });

    test('the manual account picker offers TMBANK', () {
      expect(SmsTxnParser.knownBankCodes, contains('TMBANK'));
    });

    test('a notification titled with the full bank name keys the same way',
        () {
      expect(SmsTxnParser.bankCodeOf('Tamilnad Mercantile Bank'), 'TMBANK');
    });
  });

  group('Test a message agrees with the inbox import', () {
    // "BANK" inside the code made Test say "Imports as" through the
    // notification brand check, while the inbox scan dropped the message.
    test('an unknown DLT sender is reported as not imported', () {
      final verdict = SmsTxnParser.explain('AD-ZQXBANK-S', _upiIn, _at);
      expect(verdict, startsWith('Not imported'));
      expect(verdict, contains('ZQXBANK'));
      expect(SmsTxnParser.parse('AD-ZQXBANK-S', _upiIn, _at), isNull);
    });

    test('a known DLT sender still imports', () {
      expect(
        SmsTxnParser.explain('AD-TMBANK-S', _upiIn, _at),
        startsWith('Imports as'),
      );
    });

    test('a brand-name sender (a notification capture) still imports', () {
      expect(
        SmsTxnParser.explain('Tamilnad Mercantile Bank', _upiIn, _at),
        startsWith('Imports as'),
      );
    });
  });
}
