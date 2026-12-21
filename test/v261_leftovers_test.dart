import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
// The failing store extends the plugin's in-memory store, which only the
// platform interface exports. shared_preferences brings it in.
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/providers/settings_provider.dart';
import 'package:expense_tracker/screens/cockpit_tabs.dart';
import 'package:expense_tracker/services/sms_parser.dart';
import 'package:expense_tracker/utils/app_theme.dart';
import 'package:expense_tracker/utils/figma_palette.dart';

import 'ledger_test_files.dart';

/// The in-memory store, except that writes to [failKey] report false, as
/// Android's commit() does when it cannot write.
class _OneKeyFailingStore extends InMemorySharedPreferencesStore {
  _OneKeyFailingStore(super.data) : super.withData();

  String? failKey;

  @override
  Future<bool> setValue(String valueType, String key, Object value) async =>
      key == failKey ? false : super.setValue(valueType, key, value);
}

/// v2.6.1 small fixes. Every sender, number, name, amount and merchant
/// below is invented.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    setCustomCategories(const []);
    setBuiltinOverrides(const {});
    FinanceProvider.useIsolateCodec = false;
  });

  Future<FinanceProvider> loaded() async {
    final p = FinanceProvider();
    await p.load();
    return p;
  }

  // One clock read; rows are dated at noon on earlier days.
  final now = DateTime.now();
  DateTime daysAgo(int n) => DateTime(now.year, now.month, now.day - n, 12);

  ParsedTxn alert({
    required TxType type,
    required double amount,
    required String body,
    required DateTime at,
    String key = 'ZQX:4417',
    String merchant = 'Corvale Mart',
  }) => ParsedTxn(
    type: type,
    amount: amount,
    merchant: merchant,
    date: at,
    ref: null,
    categoryId: type == TxType.expense ? 'other_expense' : 'other_income',
    sender: 'VM-ZQXBNK',
    rawBody: body,
    acctKey: key,
    arrivedAt: at,
  );

  group('a: the past refund pass flag follows its write', () {
    test('a review list that did not save leaves refunds_linked_v1 unset, '
        'and the next launch stores both', () async {
      final p = await loaded();
      await p.addImported([
        alert(
          type: TxType.expense,
          amount: 1500,
          at: daysAgo(6),
          body: 'Rs.1500.00 debited from a/c XX4417 at Corvale Mart.',
        ),
      ]);
      await p.confirmAllPending();
      // A part refund: a candidate, never sure, so it goes on the list.
      await p.addImported([
        alert(
          type: TxType.income,
          amount: 500,
          at: daysAgo(3),
          body:
              'Refund of Rs.500.00 from Corvale Mart credited to a/c XX4417.',
        ),
      ]);
      await p.confirmAllPending();
      final refund = p.transactions.singleWhere((t) => t.amount == 500);
      expect(refund.refundOf, isNull);

      // As on a phone that ran the pass before this release changed.
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove('refunds_linked_v1');
      await prefs.remove('refund_suggest_ids_v1');
      final store = _OneKeyFailingStore({
        for (final k in prefs.getKeys()) 'flutter.$k': prefs.get(k)!,
      })..failKey = 'flutter.refund_suggest_ids_v1';
      SharedPreferencesStorePlatform.instance = store;

      final first = await loaded();
      expect(first.refundReviewIds, {refund.id});
      var stored = await store.getAll();
      expect(stored['flutter.refund_suggest_ids_v1'], isNull);
      expect(
        stored['flutter.refunds_linked_v1'],
        isNull,
        reason: 'the list did not save, so the pass runs again',
      );

      // The next launch reads what reached the store.
      store.failKey = null;
      await prefs.reload();
      expect(prefs.getStringList('refund_suggest_ids_v1'), isNull);
      final second = await loaded();
      expect(second.refundReviewIds, {refund.id});
      stored = await store.getAll();
      expect(stored['flutter.refund_suggest_ids_v1'], [refund.id]);
      expect(stored['flutter.refunds_linked_v1'], isTrue);
    });
  });

  group('b: a wrongly typed accent flag', () {
    test('a stored string does not stop SettingsProvider.load', () async {
      SharedPreferences.setMockInitialValues({
        'accent_azure_migrated_v1': 'yes',
      });
      final s = SettingsProvider();
      await expectLater(s.load(), completes);
      expect(s.loaded, isTrue);
      // The one-time move ran and stored a real flag over the string.
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.get('accent_azure_migrated_v1'), isTrue);
    });
  });

  group('c: Delete all data reports whether it landed', () {
    test('true when every write landed', () async {
      final p = await loaded();
      await p.addTransaction(
        type: TxType.expense,
        categoryId: 'food',
        amount: 120,
        note: 'Lark Cafe',
        date: daysAgo(2),
      );
      expect(await p.clearAll(), isTrue);
      expect(p.persistFailed, isFalse);
    });

    test('false when the ledger write failed', () async {
      final p = await loaded();
      await p.addTransaction(
        type: TxType.expense,
        categoryId: 'food',
        amount: 120,
        note: 'Lark Cafe',
        date: daysAgo(2),
      );
      final files = await currentLedgerFiles();
      files.failSaves = true;
      expect(await p.clearAll(), isFalse);
      expect(p.persistFailed, isTrue);
      files.failSaves = false;
    });
  });

  group('d: a tag only rows in review carry', () {
    Future<FinanceProvider> withPendingTag() async {
      final p = await loaded();
      await p.addRule('wrenfield', 'food', tags: ['Ferry week']);
      // A new account: the row waits in review with the rule's tag.
      await p.addImported([
        alert(
          type: TxType.expense,
          amount: 340,
          at: daysAgo(1),
          key: 'ZQX:9031',
          merchant: 'Wrenfield Store',
          body: 'Rs.340.00 debited from a/c XX9031 at Wrenfield Store.',
        ),
      ]);
      final row = p.pendingTransactions.single;
      expect(row.tags, ['Ferry week']);
      return p;
    }

    test('it is listed with the saved tags, with no spend', () async {
      final p = await withPendingTag();
      expect(p.emptyTags, ['Ferry week']);
      // Spend figures and the confirmed-only lists stay as they were.
      expect(p.allTags, isEmpty);
      expect(p.tagSummaries, isEmpty);
      expect(p.totalExpense, 0);
      await p.confirmAllPending();
      expect(p.emptyTags, isEmpty);
      expect(p.allTags.single.tag, 'Ferry week');
    });

    testWidgets('the Tags tab shows it with its count waiting in review', (
      tester,
    ) async {
      late FinanceProvider p;
      await tester.runAsync(() async {
        p = await withPendingTag();
      });
      await tester.pumpWidget(
        ChangeNotifierProvider.value(
          value: p,
          child: MaterialApp(
            theme: buildAppTheme(
              brightness: Brightness.light,
              accent: FigmaPalette.defaultAccent,
            ),
            home: const Scaffold(body: TagsTab()),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Ferry week'), findsOneWidget);
      expect(find.text('1 waiting in review'), findsOneWidget);
      expect(find.text('No payments yet'), findsNothing);
    });
  });
}
