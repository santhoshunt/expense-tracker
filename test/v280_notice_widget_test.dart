import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/providers/settings_provider.dart';
import 'package:expense_tracker/screens/accounts_screen.dart';
import 'package:expense_tracker/services/import_health.dart';
import 'package:expense_tracker/services/update_service.dart';
import 'package:expense_tracker/widgets/notice_stack.dart';

import 'v270_test_utils.dart' show pumpApp, save, textOf;
import 'v280_test_utils.dart';

/// v2.8.0 on screen: the missing payment notice beside the other two, its
/// See all sheet, Add it and Ignore, and the two rows on a bank's More.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => FinanceProvider.figuresClock = () => noon);
  tearDown(() {
    FinanceProvider.figuresClock = DateTime.now;
    availableUpdate.value = null;
  });

  /// Two gaps: ₹340 out, then ₹75 in.
  List<Tx> two() => [
    ...shortBy340(),
    alert('c', 10, dec(19, 21), bal: 9050),
    alert('d', 10, dec(20, 8), bal: 9115),
  ];

  void offerUpdate() => availableUpdate.value = UpdateList('2.7.0', [
    ReleaseOption(
      tag: 'v2.9.9',
      publishedAt: DateTime(2026, 12, 19),
      sizeBytes: 1,
      notes: '',
      downloadUrl: UpdateService.assetUrlFor('v2.9.9'),
    ),
  ]);

  Future<void> pumpStack(WidgetTester tester, FinanceProvider p) async {
    await pumpApp(tester, p, const SingleChildScrollView(child: NoticeStack()));
    await tester.pumpAndSettle();
  }

  IconButton arrow(WidgetTester tester, String tip) => tester.widget(
    find.widgetWithIcon(
      IconButton,
      tip == 'Next notice' ? Icons.chevron_right : Icons.chevron_left,
    ),
  );

  testWidgets('one gap: what, where and when; nothing without one', (
    tester,
  ) async {
    await pumpStack(tester, await ledger(shortBy340()));
    expect(find.text('₹340 not accounted for'), findsOneWidget);
    expect(
      find.text(
        'Quill Bank, between 18\u{00A0}Dec, 10:00\u{00A0}AM and '
        '19\u{00A0}Dec, 6:00\u{00A0}PM. The bank\'s balance is lower than '
        'the payments here add up to.',
      ),
      findsOneWidget,
    );
    expect(find.textContaining('See all'), findsNothing);
    expect(find.textContaining(' of '), findsNothing);
  });

  testWidgets('the tip says what shows here too, and what does not', (
    tester,
  ) async {
    await pumpStack(tester, await ledger(shortBy340()));
    await tester.tap(find.byIcon(Icons.info_outline));
    await tester.pumpAndSettle();
    expect(
      find.textContaining(
        'A payment you deleted, or whose amount you changed, shows here too. '
        'One you entered twice does not.',
      ),
      findsOneWidget,
    );
  });

  testWidgets('no gap, no notice', (tester) async {
    await pumpStack(
      tester,
      await ledger([alert('a', 500, dec(18, 10), bal: 9500)]),
    );
    expect(find.text('Add it'), findsNothing);
  });

  testWidgets('two alerts of one day name it once, of one minute too', (
    tester,
  ) async {
    Future<void> at(DateTime a, DateTime b, String when) async {
      await pumpStack(
        tester,
        await ledger([
          alert('a', 500, a, bal: 9500),
          alert(
            'b',
            100,
            b.add(const Duration(seconds: 5)),
            date: b,
            bal: 9060,
          ),
        ]),
      );
      expect(find.textContaining('Quill Bank, $when. '), findsOneWidget);
    }

    const ten = '18\u{00A0}Dec, 10:00\u{00A0}AM';
    await at(dec(18, 10), dec(18, 12), 'between $ten and 12:00\u{00A0}PM');
    await at(dec(18, 10), dec(18, 10), 'on $ten');
  });

  testWidgets('money in reads the other way', (tester) async {
    await pumpStack(
      tester,
      await ledger([
        alert('a', 500, dec(18, 10), bal: 9500),
        alert('b', 100, dec(19, 18), bal: 9650),
      ]),
    );
    expect(find.text('₹250 more than expected'), findsOneWidget);
    expect(find.textContaining('balance is higher than'), findsOneWidget);
    await tester.tap(find.text('Add it'));
    await tester.pumpAndSettle();
    expect(textOf(tester, 'Received from'), '');
  });

  testWidgets('Add it opens the form filled in, and saving closes the gap', (
    tester,
  ) async {
    final p = await ledger(shortBy340());
    await pumpStack(tester, p);
    final was = p.accountBalance(p.accounts.single);
    await tester.tap(find.text('Add it'));
    await tester.pumpAndSettle();
    expect(p.transactions, hasLength(2), reason: 'nothing is saved yet');
    await save(tester);
    final added = p.transactions.firstWhere((t) => t.amount == 340);
    expect(added.type, TxType.expense);
    expect(added.date, dec(19, 2));
    expect(p.accountForKey(added.acctKey)?.id, 'b1');
    expect(p.accountBalance(p.accounts.single), was);
    expect(find.text('₹340 not accounted for'), findsNothing);
    await tester.pumpAndSettle(const Duration(seconds: 6));
  });

  testWidgets('Ignore hides it, Undo brings it back', (tester) async {
    await pumpStack(tester, await ledger(shortBy340()));
    await tester.tap(find.text('Ignore'));
    await tester.pumpAndSettle();
    expect(find.text('₹340 not accounted for'), findsNothing);
    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    expect(find.text('₹340 not accounted for'), findsOneWidget);
    await tester.pumpAndSettle(const Duration(seconds: 6));
  });

  testWidgets('See all: a card each, answered on the sheet, which stays with '
      'its Undo', (tester) async {
    final p = await ledger(two());
    await pumpStack(tester, p);
    expect(find.text('₹75 more than expected'), findsOneWidget);
    expect(find.text('₹340 not accounted for'), findsNothing);
    await tester.tap(find.text('See all (2)'));
    await tester.pumpAndSettle();
    expect(find.text('Missing payments'), findsOneWidget);
    expect(find.text('₹340 not accounted for'), findsOneWidget);

    await tester.tap(find.text('Ignore').last);
    await tester.pumpAndSettle();
    expect(find.text('₹340 not accounted for'), findsNothing);
    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    expect(find.text('₹340 not accounted for'), findsOneWidget);

    // Added from the sheet: its Undo is on the sheet too, and works.
    await tester.ensureVisible(find.text('Add it').last);
    await tester.tap(find.text('Add it').last);
    await tester.pumpAndSettle();
    await save(tester);
    expect(find.text('₹340 not accounted for'), findsNothing);
    expect(find.text('Missing payments'), findsOneWidget);
    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    expect(p.transactions, hasLength(4));
    expect(find.text('₹340 not accounted for'), findsOneWidget);

    for (var i = 0; i < 2; i++) {
      await tester.pumpAndSettle(const Duration(seconds: 6));
      await tester.tap(find.text('Ignore').last);
      await tester.pumpAndSettle();
    }
    expect(find.text('Nothing left to check.'), findsOneWidget);
    await tester.pumpAndSettle(const Duration(seconds: 6));
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
    expect(find.text('Missing payments'), findsNothing);
  });

  testWidgets('three notices page one at a time, and the one shown stays '
      'when another goes', (tester) async {
    final now = DateTime.now();
    final p = await ledger(
      shortBy340(),
      prefs: {
        kImportHealthKey: jsonEncode({
          'SBI': {
            'unread': [
              now.subtract(const Duration(days: 3)).millisecondsSinceEpoch,
              now.subtract(const Duration(days: 1)).millisecondsSinceEpoch,
            ],
          },
        }),
      },
    );
    offerUpdate();
    await pumpStack(tester, p);
    expect(find.text('1 of 3'), findsOneWidget);
    expect(find.text('Update available: v2.9.9'), findsOneWidget);
    expect(find.text('₹340 not accounted for'), findsNothing);
    expect(arrow(tester, 'Previous notice').onPressed, isNull);
    for (final icon in [Icons.chevron_left, Icons.chevron_right]) {
      final size = tester.getSize(find.widgetWithIcon(IconButton, icon));
      expect(size.shortestSide, greaterThanOrEqualTo(48));
    }

    await tester.tap(find.byTooltip('Next notice'));
    await tester.pumpAndSettle();
    expect(find.text('2 of 3'), findsOneWidget);
    expect(find.text('See alerts'), findsOneWidget);
    await tester.tap(find.byTooltip('Next notice'));
    await tester.pumpAndSettle();
    expect(find.text('3 of 3'), findsOneWidget);
    expect(find.text('₹340 not accounted for'), findsOneWidget);
    expect(arrow(tester, 'Next notice').onPressed, isNull);

    availableUpdate.value = null;
    await tester.pumpAndSettle();
    expect(find.text('2 of 2'), findsOneWidget);
    expect(find.text('₹340 not accounted for'), findsOneWidget);
    await tester.tap(find.text('Ignore'));
    await tester.pumpAndSettle();
    expect(find.text('See alerts'), findsOneWidget);
    expect(find.textContaining(' of '), findsNothing);
    await tester.pumpAndSettle(const Duration(seconds: 6));
  });

  testWidgets('a gap turning 2 hours old shows on coming back to the app', (
    tester,
  ) async {
    FinanceProvider.figuresClock = () => dec(19, 19);
    await pumpStack(tester, await ledger(shortBy340()));
    expect(find.text('Add it'), findsNothing);
    FinanceProvider.figuresClock = () => dec(19, 20);
    for (final s in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(s);
    }
    await tester.pumpAndSettle();
    expect(find.text('₹340 not accounted for'), findsOneWidget);
  });

  group('a bank\'s More sheet', () {
    Future<void> more(WidgetTester tester, String row) async {
      await tester.tap(find.text('More'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(ValueKey('account-row-$row')));
      await tester.pumpAndSettle();
    }

    Future<String> value(WidgetTester tester, String row) async {
      await tester.tap(find.text('More'));
      await tester.pumpAndSettle();
      final label = tester
          .getSemantics(find.byKey(ValueKey('account-row-$row')))
          .label;
      await tester.tapAt(const Offset(200, 10));
      await tester.pumpAndSettle();
      return label;
    }

    Future<void> open(WidgetTester tester, FinanceProvider p) async {
      await pumpApp(tester, p, AccountsScreen(onViewAccount: (_) {}));
      final context = tester.element(find.byType(AccountsScreen));
      context.read<SettingsProvider>().setAccountExpanded('b1', true);
      await tester.pumpAndSettle();
    }

    testWidgets('Low balance alert: set, undone, cleared, checked', (
      tester,
    ) async {
      final p = await ledger(shortBy340());
      await open(tester, p);
      expect(await value(tester, 'low'), 'Low balance alert, Off');
      await more(tester, 'low');
      expect(find.text('Now ₹9,060.00'), findsOneWidget);

      Future<void> type(String text) async {
        await tester.enterText(find.byType(TextField).last, text);
        await tester.pumpAndSettle();
      }

      bool canSave() =>
          tester
              .widget<FilledButton>(find.widgetWithText(FilledButton, 'Save'))
              .onPressed !=
          null;
      for (final bad in ['0', 'abc', '9999999999999']) {
        await type(bad);
        expect(canSave(), isFalse, reason: bad);
      }
      await type('5,000');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(p.accounts.single.lowBalanceAt, 5000);
      expect(find.text('Low balance alert set below ₹5,000'), findsOneWidget);
      await tester.tap(find.text('Undo'));
      await tester.pumpAndSettle();
      expect(p.accounts.single.lowBalanceAt, isNull);

      await p.setLowBalanceAlert('b1', 5000);
      await tester.pumpAndSettle();
      expect(await value(tester, 'low'), 'Low balance alert, Below ₹5,000');
      await more(tester, 'low');
      await type('');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(p.accounts.single.lowBalanceAt, isNull);
      expect(find.text('Low balance alert off'), findsOneWidget);
      await tester.pumpAndSettle(const Duration(seconds: 6));
    });

    testWidgets('with no known balance the dialog says the alert waits', (
      tester,
    ) async {
      await open(tester, await ledger([alert('a', 5, dec(18, 10))]));
      await more(tester, 'low');
      expect(
        find.textContaining('has not stated a balance yet'),
        findsOneWidget,
      );
    });

    testWidgets('Missing payment check: off and on, with Undo', (tester) async {
      final p = await ledger(shortBy340());
      await open(tester, p);
      expect(await value(tester, 'gaps'), 'Missing payment check, On');
      await more(tester, 'gaps');
      expect(p.accounts.single.gapCheckOff, isTrue);
      expect(find.text('Missing payment check off'), findsOneWidget);
      await tester.tap(find.text('Undo'));
      await tester.pumpAndSettle();
      expect(p.accounts.single.gapCheckOff, isFalse);
      await more(tester, 'gaps');
      await tester.pumpAndSettle(const Duration(seconds: 6));
      expect(await value(tester, 'gaps'), 'Missing payment check, Off');
      await more(tester, 'gaps');
      expect(p.accounts.single.gapCheckOff, isFalse);
      await tester.pumpAndSettle(const Duration(seconds: 6));
    });
  });
}
