import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';

/// Every figure of a ledger written before v2.9.0, pinned to what v2.8.0
/// gave for it (`v290_pinned_figures_*.json`, written by this file run
/// against that commit): splits, repayments in part, in full and beyond,
/// shares settled by hand, tags, a trip, an include budget, groups, Paid
/// for Others rows with no person, savings and transfers. Borrow, lend and
/// pay back must not move one of them. The savings account alone (`rd`) is
/// v2.10.1's figure: money between people stopped counting backwards there.

Map<String, dynamic> _row(
  String id,
  String date,
  String category,
  double amount, {
  String type = 'expense',
  Map<String, dynamic> more = const {},
}) => {
  'id': id,
  'type': type,
  'categoryId': category,
  'amount': amount,
  'note': '',
  'date': '2026-${date}T10:00:00.000',
  'source': 'manual',
  ...more,
};

Map<String, dynamic> _share(
  String name,
  double amount, {
  bool settled = false,
  double paid = 0,
}) => {
  'name': name,
  'amount': amount,
  if (settled) 'settled': true,
  if (paid > 0) 'paid': paid,
};

final _rows = [
  _row(
    'salary',
    '08-01',
    'salary',
    90000,
    type: 'income',
    more: {'acctKey': 'KVB:1111'},
  ),
  // Arun: two bills, one part repayment that pays the first and some of the
  // second.
  _row(
    'dinner',
    '08-03',
    'food',
    3000,
    more: {
      'acctKey': 'KVB:1111',
      'myShare': 1000.0,
      'tags': ['Hills trip'],
      'people': [_share('Arun', 1000), _share('Priya', 1000)],
    },
  ),
  _row(
    'cab',
    '08-04',
    'transport',
    900.5,
    more: {
      'acctKey': 'KVB:1111',
      'myShare': 300.17,
      'tags': ['Hills trip'],
      'people': [_share('arun', 300.17), _share('Meena', 300.16)],
    },
  ),
  _row(
    'arun-part',
    '08-20',
    'repaid_to_me',
    1150,
    type: 'income',
    more: {
      'repaidBy': 'Arun',
      'acctKey': 'KVB:1111',
      'tags': ['Hills trip'],
    },
  ),
  // Priya: paid in full, then beyond.
  _row(
    'priya-over',
    '09-02',
    'repaid_to_me',
    1250,
    type: 'income',
    more: {'repaidBy': 'Priya', 'acctKey': 'RDX:7'},
  ),
  // Meena: exactly paid.
  _row(
    'meena-full',
    '09-02',
    'repaid_to_me',
    300.16,
    type: 'income',
    more: {'repaidBy': 'Meena'},
  ),
  // Kabir: a part-paid share settled by hand, then a new bill.
  _row(
    'hotel',
    '09-05',
    'shopping',
    8000,
    more: {
      'acctKey': 'ZED:9',
      'myShare': 5000.0,
      'people': [_share('Kabir', 3000, settled: true, paid: 1200)],
    },
  ),
  _row(
    'kabir-part',
    '09-06',
    'repaid_to_me',
    1500,
    type: 'income',
    more: {'repaidBy': 'Kabir'},
  ),
  _row(
    'movie',
    '09-09',
    'entertainment',
    1200,
    more: {
      'myShare': 400.0,
      'people': [_share('Kabir', 800)],
    },
  ),
  // One person owes a whole bill.
  _row(
    'gift-for',
    '09-10',
    'shopping',
    700,
    more: {
      'myShare': 0.0,
      'people': [_share('Zoya', 700)],
    },
  ),
  // Settled by hand with nothing paid, and a split with no names.
  _row(
    'lunch',
    '09-11',
    'food',
    600,
    more: {
      'myShare': 200.0,
      'people': [_share('Ishaan', 400, settled: true)],
    },
  ),
  _row('group', '09-12', 'food', 1000, more: {'myShare': 250.0}),
  // Paid for Others with no person: grouped, tagged, in the trip and in an
  // include budget, on a bank and on a savings account.
  _row(
    'for-others',
    '08-05',
    'paid_for_others',
    450,
    more: {
      'acctKey': 'KVB:1111',
      'tags': ['Hills trip'],
    },
  ),
  _row(
    'for-others-2',
    '09-14',
    'paid_for_others',
    325.25,
    more: {
      'tags': ['Office'],
    },
  ),
  _row(
    'for-others-savings',
    '09-15',
    'paid_for_others',
    110,
    more: {'acctKey': 'RDX:7'},
  ),
  // Transfers and savings.
  _row(
    'to-rd',
    '09-16',
    'savings_out',
    5000,
    more: {
      'acctKey': 'RDX:7',
      'tags': ['Office'],
    },
  ),
  _row(
    'move-out',
    '09-17',
    'transfer_out',
    2000,
    more: {'acctKey': 'KVB:1111', 'pairId': 'pair-1'},
  ),
  _row(
    'move-in',
    '09-17',
    'transfer_in',
    2000,
    type: 'income',
    more: {'acctKey': 'QNB:22', 'pairId': 'pair-1'},
  ),
  // A purchase and its refund.
  _row(
    'shoes',
    '10-02',
    'shopping',
    2500,
    more: {
      'acctKey': 'KVB:1111',
      'tags': ['Office'],
    },
  ),
  _row(
    'shoes-back',
    '10-04',
    'other_income',
    500,
    type: 'income',
    more: {'acctKey': 'KVB:1111', 'refundOf': 'shoes'},
  ),
  // A repayment whose payer was never named, and a bill counted in later.
  _row('nameless', '10-05', 'repaid_to_me', 75, type: 'income'),
  _row(
    'late',
    '09-30',
    'bills',
    1800,
    more: {
      'countIn': '2026-10-01T00:00:00.000',
      'myShare': 900.0,
      'people': [_share('Arun', 900)],
    },
  ),
  // Waiting in review: counts toward nobody.
  _row(
    'waiting',
    '10-06',
    'food',
    400,
    more: {
      'pending': true,
      'myShare': 200.0,
      'people': [_share('Zoya', 200)],
    },
  ),
];

Map<String, dynamic> _backup({Map<String, dynamic>? paidForOthers}) => {
  'app': 'expense_tracker',
  'version': 40,
  'transactions': _rows,
  'accounts': [
    {
      'id': 'bank',
      'name': 'Karur',
      'type': 'bank',
      'keys': ['KVB:1111'],
      'manualBalance': 40000.0,
      'manualBalanceAt': '2026-08-02T00:00:00.000',
    },
    {
      'id': 'bank2',
      'name': 'Quiet Bank',
      'type': 'bank',
      'keys': ['QNB:22'],
    },
    {
      'id': 'rd',
      'name': 'Recurring',
      'type': 'savings',
      'keys': ['RDX:7'],
    },
    {
      'id': 'card',
      'name': 'Zed Card',
      'type': 'creditCard',
      'keys': ['ZED:9'],
      'creditLimit': 100000.0,
    },
  ],
  'groups': [
    {'id': 'g1', 'label': 'Shared', 'color': 0xFF112233},
    {'id': 'g2', 'label': 'Fun', 'color': 0xFF332211},
  ],
  'groupAssignments': {
    'paid_for_others': 'g1',
    'repaid_to_me': 'g1',
    'food': 'g1',
    'savings_out': 'g2',
    'entertainment': 'g2',
  },
  'budgets': [
    {
      'id': 'include',
      'name': 'Shared money',
      'limit': 5000.0,
      'mode': 'include',
      'categoryIds': ['paid_for_others', 'repaid_to_me', 'food'],
    },
    {
      'id': 'exclude',
      'name': 'All but food',
      'limit': 9000.0,
      'mode': 'exclude',
      'categoryIds': ['food'],
    },
    {
      'id': 'trip',
      'name': 'Hills trip',
      'limit': 9000.0,
      'mode': 'exclude',
      'categoryIds': <String>[],
      'tag': 'Hills trip',
      'from': '2026-08-02',
      'to': '2026-08-25',
    },
  ],
  if (paidForOthers != null) 'builtinOverrides': [paidForOthers],
};

double _r(double v) => (v * 100).round() / 100;

Map<String, double> _sums(Iterable<MapEntry<TxCategory, double>> list) => {
  for (final e in list) e.key.id: _r(e.value),
};

/// Every figure the app shows for [p], as JSON.
Map<String, dynamic> _figures(FinanceProvider p) {
  final months = [for (var m = 8; m <= 10; m++) DateTime(2026, m)];
  final rows = [...p.transactions]..sort((a, b) => a.id.compareTo(b.id));
  return {
    'balance': _r(p.balance),
    'netWorth': _r(p.netWorth),
    'totalOwed': p.totalOwed,
    'accounts': {
      for (final a in p.accounts) a.id: _r(p.accountBalance(a)),
      for (final a in p.accounts)
        if (p.accountOutstanding(a) case final o?) '${a.id} owed': _r(o),
    },
    'months': {
      for (final m in months)
        '${m.month}': {
          'in': _r(p.incomeInMonth(m)),
          'out': _r(p.expenseInMonth(m)),
          'saved': _r(p.savingsTransfersInMonth(m)),
          'transferIn': _r(p.transferInInMonth(m)),
          'transferOut': _r(p.transferOutInMonth(m)),
          'categories': _sums(p.expenseByCategory(m)),
          'transfers': _sums(p.transfersByCategoryInMonth(m)),
          'groups': {
            for (final (g, v) in p.groupSpendInMonth(m)) g?.id ?? '-': _r(v),
          },
          'tags': {
            for (final t in p.expenseByTagInMonth(m)) t.tag: _r(t.spent),
          },
          'days': {
            for (final e in p.expenseByDayInMonth(m).entries)
              '${e.key}': _r(e.value),
          },
          'budgets': {
            for (final b in p.budgets) b.id: _sums(p.budgetBreakdownFor(b, m)),
          },
        },
    },
    'budgetDays': {
      for (final b in p.budgets)
        if (b.range != null) b.id: p.budgetSpendByDay(b),
    },
    'budgetRows': {
      for (final b in p.budgets)
        b.id: [
          for (final t in rows)
            if (p.countsTowardBudget(t, b)) t.id,
        ],
    },
    'tags': {
      for (final t in p.tagSummaries) t.tag: '${_r(t.spent)}/${t.count}',
    },
    'people': {
      for (final b in p.peopleBalances)
        b.name: {
          'owed': b.owed,
          'credit': b.credit,
          'open': [for (final s in b.open) '${s.bill.id} ${s.left}/${s.share}'],
          'settled': [for (final s in b.settled) '${s.bill.id} ${s.share}'],
          'repayments': [for (final t in b.repayments) t.id],
        },
    },
    'billOwed': {
      for (final t in rows)
        if (p.billOwed(t.id) > 0) t.id: p.billOwed(t.id),
    },
  };
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    setCustomCategories(const []);
    setBuiltinOverrides(const {});
  });

  void check(String name, FinanceProvider p) {
    final figures = jsonDecode(jsonEncode(_figures(p)));
    final file = File('test/v290_pinned_figures_$name.json');
    if (!file.existsSync()) {
      file.writeAsStringSync(
        '${const JsonEncoder.withIndent(' ').convert(figures)}\n',
      );
      fail('Wrote ${file.path}: check it, then run again');
    }
    final pinned = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
    // One at a time, so a failure names the figure that moved.
    for (final key in pinned.keys) {
      expect(figures[key], pinned[key], reason: '$name: $key');
    }
  }

  // Paid for Others as built, and as phones could change it before v2.9.0.
  final variants = <String, Map<String, dynamic>?>{
    'plain': null,
    'spending': {
      'id': 'paid_for_others',
      'label': 'Treats',
      'type': 'expense',
      'icon': 'group',
      'color': 0xFF123456,
    },
    'incoming': {
      'id': 'paid_for_others',
      'label': 'From others',
      'type': 'income',
      'transfer': true,
      'icon': 'group',
      'color': 0xFF123456,
    },
  };

  for (final MapEntry(key: name, value: edit) in variants.entries) {
    test('$name: a restored backup and a launch keep every figure', () async {
      final p = FinanceProvider();
      await p.load();
      await p.importData(_backup(paidForOthers: edit), replace: true);
      check(name, p);

      // The same data as the phone holds it at the next launch, with the
      // rows as the older build wrote them.
      final prefs = await SharedPreferences.getInstance();
      final stored = {
        for (final k in prefs.getKeys())
          if (!k.startsWith('ledger')) k: prefs.get(k)!,
      };
      stored['transactions_v1'] = jsonEncode([
        for (final r in _rows)
          {
            ...r,
            if (edit != null && r['categoryId'] == edit['id'])
              'type': edit['type'],
          },
      ]);
      SharedPreferences.setMockInitialValues(stored);
      setCustomCategories(const []);
      setBuiltinOverrides(const {});
      final again = FinanceProvider();
      await again.load();
      expect(again.loadWarnings, isEmpty);
      expect(again.transactions, hasLength(p.transactions.length));
      check(name, again);
    });
  }
}
