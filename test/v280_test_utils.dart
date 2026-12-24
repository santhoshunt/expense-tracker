import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'package:expense_tracker/models/account.dart';
import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';

/// Shared by the v2.8.0 tests. Invented names, numbers and amounts only.

/// Today in these tests, through [FinanceProvider.figuresClock]: a fixed
/// noon, so no row moves to another day when they run near midnight.
final noon = DateTime(2026, 12, 20, 12);

/// [h]:[m] on [day] December 2026.
DateTime dec(int day, int h, [int m = 0]) => DateTime(2026, 12, day, h, m);

const quill = 'HDFC:7351';

/// A stored account no build here can read: load sets it aside.
const aside = {
  'id': 'acct_aside',
  'name': 42,
  'type': 'bank',
  'keys': ['SBI:2222'],
};

/// A bank alert that arrived at [at], stating [bal] after it.
Tx alert(
  String id,
  double amount,
  DateTime at, {
  double? bal,
  DateTime? date,
  String? key = quill,
  TxType type = TxType.expense,
  bool pending = false,
  String sender = 'VM-HDFCBK',
  bool arrival = true,
  String? body,
}) => Tx(
  id: id,
  type: type,
  categoryId: type == TxType.expense ? 'other_expense' : 'other_income',
  amount: amount,
  note: '',
  smsBody: body ?? 'Alert $id',
  date: date ?? at,
  source: TxSource.sms,
  sender: sender,
  acctKey: key,
  pending: pending,
  balanceAfter: bal,
  receivedAt: arrival ? at : null,
);

/// A row typed by hand, with its own `manual:` key ([bank]'s hand names the
/// account's); without [assigned] it is on no account.
Tx typed(
  String id,
  double amount,
  DateTime at, {
  TxType type = TxType.expense,
  bool assigned = true,
}) => Tx(
  id: id,
  type: type,
  categoryId: type == TxType.expense ? 'food' : 'other_income',
  amount: amount,
  note: '',
  date: at,
  acctKey: assigned ? 'manual:$id' : null,
);

Account bank({
  String id = 'b1',
  String name = 'Quill Bank',
  Set<String> keys = const {quill},
  List<String> hand = const [],
  AccountType type = AccountType.bank,
  String? drawsFrom,
  DateTime? closedAt,
  bool gapCheckOff = false,
  double? lowBalanceAt,
  double? balance,
  DateTime? balanceAt,
}) => Account(
  id: id,
  name: name,
  type: type,
  keys: {...keys, for (final h in hand) 'manual:$h'},
  linkedAccountId: drawsFrom,
  closedAt: closedAt,
  gapCheckOff: gapCheckOff,
  lowBalanceAt: lowBalanceAt,
  manualBalance: balance,
  manualBalanceAt: balance == null ? null : balanceAt ?? noon,
);

Future<FinanceProvider> ledger(
  List<Tx> txs, {
  List<Account>? accounts,
  Map<String, Object> prefs = const {},
}) async {
  setCustomCategories(const []);
  setBuiltinOverrides(const {});
  SharedPreferences.setMockInitialValues({
    'transactions_v1': jsonEncode([for (final t in txs) t.toJson()]),
    'accounts_v1': jsonEncode([
      for (final a in accounts ?? [bank()]) a.toJson(),
    ]),
    // The one-time pass that counts old waiting imports: a row a test holds
    // in review stays there.
    'imports_count_first_v1': true,
    ...prefs,
  });
  final p = FinanceProvider();
  await p.load();
  return p;
}

/// Two alerts a day apart, ₹340 short between them: 9,500 less the 100 that
/// alerted is 9,400, and the bank says 9,060.
List<Tx> shortBy340() => [
  alert('a', 500, dec(18, 10), bal: 9500),
  alert('b', 100, dec(19, 18), bal: 9060),
];
