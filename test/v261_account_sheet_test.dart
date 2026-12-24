import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:expense_tracker/models/account.dart';
import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/screens/accounts_screen.dart';
import 'package:expense_tracker/utils/format.dart';
import 'package:expense_tracker/widgets/grouped_surface.dart';

import 'accounts_test_utils.dart';

/// v2.6.1: an account's More opens one sheet, the same layout for every
/// type, holding exactly the actions the old popup offered under the same
/// conditions.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    setCustomCategories(const []);
    setBuiltinOverrides(const {});
  });

  Future<FinanceProvider> loaded() async {
    final p = FinanceProvider();
    await p.load();
    return p;
  }

  void tall(WidgetTester tester) {
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
  }

  final sheet = find.byType(AccountActionsSheet);

  /// The More button on the card named [name].
  Finder moreOf(String name) => find.descendant(
    of: find
        .ancestor(
          of: find.text(name).first,
          matching: find.byType(GroupedSurface),
        )
        .first,
    matching: find.text('More'),
  );

  Future<void> openSheet(WidgetTester tester, String name) async {
    await tester.ensureVisible(moreOf(name));
    await tester.pumpAndSettle();
    await tester.tap(moreOf(name));
    await tester.pumpAndSettle();
    expect(sheet, findsOneWidget);
  }

  /// The ids of the sheet's rows and of its buttons.
  Set<String> idsWith(WidgetTester tester, String prefix) => {
    for (final w in tester.widgetList(
      find.descendant(
        of: sheet,
        matching: find.byWidgetPredicate(
          (w) =>
              w.key is ValueKey<String> &&
              (w.key! as ValueKey<String>).value.startsWith(prefix),
        ),
      ),
    ))
      (w.key! as ValueKey<String>).value.substring(prefix.length),
  };

  Set<String> rowIds(WidgetTester tester) => idsWith(tester, 'account-row-');
  Set<String> buttonIds(WidgetTester tester) =>
      idsWith(tester, 'account-button-');

  /// The visible labels of the sheet's rows, read from TalkBack's text.
  Set<String> rowLabels(WidgetTester tester) => {
    for (final id in rowIds(tester))
      tester
          .getSemantics(find.byKey(ValueKey('account-row-$id')))
          .label
          .split(', ')
          .first,
  };

  const live = {'merge', 'close', 'delete'};

  group('the rows each type gets', () {
    testWidgets('bank', (tester) async {
      tall(tester);
      final p = await loaded();
      await p.addAccount(name: 'Quill Bank', type: AccountType.bank);
      await tester.pumpWidget(accountsApp(p));
      await tester.pumpAndSettle();
      await openSheet(tester, 'Quill Bank');
      expect(rowIds(tester), {
        'rename',
        'numbers',
        'type',
        'balance',
        'low',
        'gaps',
      });
      expect(rowLabels(tester), {
        'Name',
        'Linked numbers',
        'Type',
        'Balance',
        'Low balance alert',
        'Missing payment check',
      });
      expect(buttonIds(tester), live);
    });

    testWidgets('savings', (tester) async {
      tall(tester);
      final p = await loaded();
      await p.addAccount(name: 'Quill RD', type: AccountType.savings);
      await tester.pumpWidget(accountsApp(p));
      await tester.pumpAndSettle();
      await openSheet(tester, 'Quill RD');
      expect(rowIds(tester), {
        'rename',
        'numbers',
        'type',
        'kind',
        'goal',
        'balance',
      });
      expect(rowLabels(tester), {
        'Name',
        'Linked numbers',
        'Type',
        'Kind & icon',
        'Savings goal',
        'Balance',
      });
      expect(
        find.descendant(of: sheet, matching: find.text('Savings')),
        findsWidgets,
      );
      expect(buttonIds(tester), live);
    });

    testWidgets('credit card', (tester) async {
      tall(tester);
      final p = await loaded();
      await p.addAccount(name: 'Quill Card', type: AccountType.creditCard);
      await tester.pumpWidget(accountsApp(p));
      await tester.pumpAndSettle();
      await openSheet(tester, 'Quill Card');
      expect(rowIds(tester), {
        'rename',
        'numbers',
        'type',
        'limit',
        'cycle',
        'rewards',
        'emi',
        'balance',
      });
      expect(rowLabels(tester), {
        'Name',
        'Linked numbers',
        'Type',
        'Credit limit',
        'Statement and due',
        'Rewards',
        'EMI plans',
        'Outstanding',
      });
      expect(buttonIds(tester), live);
    });

    testWidgets('linked debit card has no balance row', (tester) async {
      tall(tester);
      final p = await loaded();
      final bank = await p.addAccount(
        name: 'Quill Savings',
        type: AccountType.bank,
      );
      final card = await p.addAccount(
        name: 'Quill Debit',
        type: AccountType.debitCard,
      );
      await p.addAccountKey(card, 'HDFC:7351');
      await p.linkDebitCard(card, bank);
      await tester.pumpWidget(accountsApp(p));
      await tester.pumpAndSettle();
      await openSheet(tester, 'Quill Debit');
      expect(rowIds(tester), {'rename', 'numbers', 'type', 'draws'});
      expect(rowLabels(tester), {
        'Name',
        'Linked numbers',
        'Type',
        'Draws from',
      });
      expect(
        tester
            .getSemantics(find.byKey(const ValueKey('account-row-draws')))
            .label,
        'Draws from, Quill Savings',
      );
      expect(
        tester
            .getSemantics(find.byKey(const ValueKey('account-row-numbers')))
            .label,
        'Linked numbers, ••7351',
      );
      expect(buttonIds(tester), live);
    });

    testWidgets('unlinked debit card keeps its balance row', (tester) async {
      tall(tester);
      final p = await loaded();
      await p.addAccount(name: 'Quill Debit', type: AccountType.debitCard);
      await tester.pumpWidget(accountsApp(p));
      await tester.pumpAndSettle();
      await openSheet(tester, 'Quill Debit');
      expect(rowIds(tester), {'rename', 'numbers', 'type', 'draws', 'balance'});
      expect(
        tester
            .getSemantics(find.byKey(const ValueKey('account-row-draws')))
            .label,
        'Draws from, Not linked',
      );
      expect(buttonIds(tester), live);
    });

    testWidgets('wallet', (tester) async {
      tall(tester);
      final p = await loaded();
      await p.addAccount(
        name: 'Quill login',
        type: AccountType.wallet,
        service: 'Quillpay',
      );
      await tester.pumpWidget(accountsApp(p));
      await tester.pumpAndSettle();
      await openSheet(tester, 'Quill login');
      expect(rowIds(tester), {'rename', 'wallet', 'type', 'balance'});
      expect(rowLabels(tester), {'Name', 'Wallet details', 'Type', 'Balance'});
      expect(buttonIds(tester), live);
    });

    testWidgets('cash: the default has no ATM row, the other does', (
      tester,
    ) async {
      tall(tester);
      final p = await loaded();
      await p.addAccount(name: 'Home cash', type: AccountType.cash);
      await p.addAccount(name: 'Trip cash', type: AccountType.cash);
      final defaultName = p.defaultCashAccount!.name;
      final otherName = defaultName == 'Home cash' ? 'Trip cash' : 'Home cash';
      await tester.pumpWidget(accountsApp(p));
      await tester.pumpAndSettle();

      await openSheet(tester, defaultName);
      expect(rowIds(tester), {'rename', 'type', 'balance'});
      expect(buttonIds(tester), live);
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();
      expect(sheet, findsNothing);

      await openSheet(tester, otherName);
      expect(rowIds(tester), {'rename', 'type', 'atm', 'balance'});
      expect(rowLabels(tester), {
        'Name',
        'Type',
        'Use for ATM withdrawals',
        'Balance',
      });
      expect(buttonIds(tester), live);
    });

    testWidgets('closed account: only Reopen and Delete', (tester) async {
      tall(tester);
      final p = await loaded();
      final rd = await p.addAccount(
        name: 'Quill FD',
        type: AccountType.savings,
      );
      await p.closeAccount(rd);
      await tester.pumpWidget(accountsApp(p));
      await tester.pumpAndSettle();
      await openSheet(tester, 'Quill FD');
      expect(rowIds(tester), isEmpty);
      expect(buttonIds(tester), {'reopen', 'delete'});

      await tester.tap(find.byKey(const ValueKey('account-button-reopen')));
      await tester.pumpAndSettle();
      expect(sheet, findsNothing);
      expect(p.accountById(rd)!.isClosed, isFalse);
    });
  });

  group('header and values', () {
    testWidgets('a card that owes says so in the header and the row', (
      tester,
    ) async {
      tall(tester);
      final p = await loaded();
      final card = await p.addAccount(
        name: 'Quill Card',
        type: AccountType.creditCard,
      );
      await p.setManualBalance(card, 4321);
      await p.setCreditLimit(card, 90000);
      await tester.pumpWidget(accountsApp(p));
      await tester.pumpAndSettle();
      final owed = p.cardDue(p.accountById(card)!)!;
      await openSheet(tester, 'Quill Card');
      expect(
        find.descendant(
          of: sheet,
          matching: find.text('Credit card · owes ${fmtMoney(owed)}'),
        ),
        findsOneWidget,
      );
      expect(
        tester
            .getSemantics(find.byKey(const ValueKey('account-row-balance')))
            .label,
        'Outstanding, ${fmtMoney(owed)}',
      );
      expect(
        tester
            .getSemantics(find.byKey(const ValueKey('account-row-limit')))
            .label,
        'Credit limit, ${fmtMoneyTidy(90000)}',
      );
      expect(
        tester
            .getSemantics(find.byKey(const ValueKey('account-row-cycle')))
            .label,
        'Statement and due, Not set',
      );
      expect(
        tester
            .getSemantics(find.byKey(const ValueKey('account-row-emi')))
            .label,
        'EMI plans, None',
      );
    });

    testWidgets('a bank shows the balance its card shows', (tester) async {
      tall(tester);
      final p = await loaded();
      final bank = await p.addAccount(
        name: 'Quill Bank',
        type: AccountType.bank,
      );
      await p.setManualBalance(bank, 2750);
      await tester.pumpWidget(accountsApp(p));
      await tester.pumpAndSettle();
      final balance = fmtMoney(p.accountBalance(p.accountById(bank)!));
      await openSheet(tester, 'Quill Bank');
      expect(
        find.descendant(of: sheet, matching: find.text('Bank · $balance')),
        findsOneWidget,
      );
      expect(
        tester
            .getSemantics(find.byKey(const ValueKey('account-row-balance')))
            .label,
        'Balance, $balance',
      );
    });

    testWidgets('rows are at least 48dp tall and the sheet fits at 1.3x '
        'text on a narrow phone', (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      tester.platformDispatcher.textScaleFactorTestValue = 1.3;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final p = await loaded();
      final card = await p.addAccount(
        name: 'Quill Platinum Rewards Card',
        type: AccountType.creditCard,
      );
      await p.addAccountKey(card, 'HDFC:7351');
      await p.addAccountKey(card, 'HDFC:2468');
      await tester.pumpWidget(accountsApp(p));
      await tester.pumpAndSettle();
      await openSheet(tester, 'Quill Platinum Rewards Card');
      expect(tester.takeException(), isNull);
      for (final id in rowIds(tester)) {
        expect(
          tester.getSize(find.byKey(ValueKey('account-row-$id'))).height,
          greaterThanOrEqualTo(48),
        );
      }
      // The last buttons scroll into view and stay tappable.
      await tester.ensureVisible(
        find.byKey(const ValueKey('account-button-delete')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('account-button-delete')).hitTestable(),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('no dash characters on the sheet', (tester) async {
      tall(tester);
      final p = await loaded();
      await p.addAccount(name: 'Quill Card', type: AccountType.creditCard);
      await tester.pumpWidget(accountsApp(p));
      await tester.pumpAndSettle();
      await openSheet(tester, 'Quill Card');
      for (final t in tester.widgetList<Text>(
        find.descendant(of: sheet, matching: find.byType(Text)),
      )) {
        final s = t.data ?? t.textSpan?.toPlainText() ?? '';
        expect(s.contains('\u{2014}') || s.contains('\u{2013}'), isFalse);
      }
    });
  });

  group('long values, closed header, cycle and ATM icon', () {
    void narrow(WidgetTester tester, double scale) {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    }

    testWidgets('at 1.6x text a large Outstanding figure shows whole inside '
        'a FittedBox', (tester) async {
      narrow(tester, 1.6);
      final p = await loaded();
      final card = await p.addAccount(
        name: 'Quill Platinum Rewards Card',
        type: AccountType.creditCard,
      );
      await p.setManualBalance(card, 1234567.89);
      await p.setCreditLimit(card, 9000000);
      await tester.pumpWidget(accountsApp(p));
      await tester.pumpAndSettle();
      final owed = fmtMoney(p.cardDue(p.accountById(card)!)!);
      expect(owed, contains('₹'));
      await openSheet(tester, 'Quill Platinum Rewards Card');
      final row = find.byKey(const ValueKey('account-row-balance'));
      final fitted = find.descendant(of: row, matching: find.byType(FittedBox));
      expect(fitted, findsOneWidget);
      final text = tester.widget<Text>(
        find.descendant(of: fitted, matching: find.byType(Text)),
      );
      expect(text.data, owed);
      expect(text.overflow, isNot(TextOverflow.ellipsis));
      expect(text.maxLines, 1);
      expect(tester.takeException(), isNull);
    });

    testWidgets('the cycle value reads "12th, due 2nd"', (tester) async {
      narrow(tester, 1.6);
      final p = await loaded();
      final card = await p.addAccount(
        name: 'Quill Card',
        type: AccountType.creditCard,
      );
      await p.setCardCycle(card, statementDay: 12, dueDay: 2);
      await tester.pumpWidget(accountsApp(p));
      await tester.pumpAndSettle();
      await openSheet(tester, 'Quill Card');
      final row = find.byKey(const ValueKey('account-row-cycle'));
      expect(
        find.descendant(of: row, matching: find.text('12th, due 2nd')),
        findsOneWidget,
      );
      expect(
        tester.getSemantics(row).label,
        'Statement and due, 12th, due 2nd',
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('a closed account header says "closed"', (tester) async {
      narrow(tester, 1.6);
      final p = await loaded();
      final id = await p.addAccount(
        name: 'Quill FD',
        type: AccountType.savings,
      );
      await p.closeAccount(id);
      await tester.pumpWidget(accountsApp(p));
      await tester.pumpAndSettle();
      await openSheet(tester, 'Quill FD');
      expect(
        find.descendant(of: sheet, matching: find.textContaining('· closed')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('the ATM row uses the atm icon', (tester) async {
      tall(tester);
      final p = await loaded();
      await p.addAccount(name: 'Home cash', type: AccountType.cash);
      await p.addAccount(name: 'Trip cash', type: AccountType.cash);
      final other = p.accounts.firstWhere(
        (a) => a.isCash && a.id != p.defaultCashAccount!.id,
      );
      await tester.pumpWidget(accountsApp(p));
      await tester.pumpAndSettle();
      await openSheet(tester, other.name);
      final row = find.byKey(const ValueKey('account-row-atm'));
      expect(
        find.descendant(of: row, matching: find.byIcon(Icons.atm)),
        findsOneWidget,
      );
      expect(
        find.descendant(of: row, matching: find.byIcon(Icons.local_atm)),
        findsNothing,
      );
    });
  });

  group('rows reach their flows after the sheet closes', () {
    Future<(FinanceProvider, String)> bank(WidgetTester tester) async {
      tall(tester);
      final p = await loaded();
      final id = await p.addAccount(name: 'Quill Bank', type: AccountType.bank);
      await tester.pumpWidget(accountsApp(p));
      await tester.pumpAndSettle();
      await openSheet(tester, 'Quill Bank');
      return (p, id);
    }

    testWidgets('Name opens Rename account and saves with Undo', (
      tester,
    ) async {
      final (p, id) = await bank(tester);
      await tester.tap(find.byKey(const ValueKey('account-row-rename')));
      await tester.pumpAndSettle();
      expect(sheet, findsNothing);
      expect(find.text('Rename account'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'Quill Main');
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, 'Save'));
      await tester.pumpAndSettle();
      expect(p.accountById(id)!.name, 'Quill Main');
      expect(find.text('Renamed to "Quill Main"'), findsOneWidget);
      await tester.tap(find.text('Undo'));
      await tester.pumpAndSettle();
      expect(p.accountById(id)!.name, 'Quill Bank');
    });

    testWidgets('Balance opens Set balance', (tester) async {
      await bank(tester);
      await tester.tap(find.byKey(const ValueKey('account-row-balance')));
      await tester.pumpAndSettle();
      expect(sheet, findsNothing);
      expect(find.text('Set balance'), findsOneWidget);
      expect(find.text('Current balance'), findsOneWidget);
    });

    testWidgets('Close closes the account and its Undo shows', (tester) async {
      final (p, id) = await bank(tester);
      await tester.tap(find.byKey(const ValueKey('account-button-close')));
      await tester.pumpAndSettle();
      expect(sheet, findsNothing);
      expect(p.accountById(id)!.isClosed, isTrue);
      expect(find.text('Closed "Quill Bank"'), findsOneWidget);
      await tester.tap(find.text('Undo'));
      await tester.pumpAndSettle();
      expect(p.accountById(id)!.isClosed, isFalse);
    });

    testWidgets('Delete asks first, then deletes', (tester) async {
      final (p, id) = await bank(tester);
      await tester.tap(find.byKey(const ValueKey('account-button-delete')));
      await tester.pumpAndSettle();
      expect(sheet, findsNothing);
      expect(find.text('Delete "Quill Bank"?'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
      await tester.pumpAndSettle();
      expect(p.accountById(id), isNull);
    });

    testWidgets('Type opens the account type picker', (tester) async {
      await bank(tester);
      await tester.tap(find.byKey(const ValueKey('account-row-type')));
      await tester.pumpAndSettle();
      expect(sheet, findsNothing);
      expect(find.text('Account type'), findsOneWidget);
    });

    testWidgets('a credit card row opens its own dialog', (tester) async {
      tall(tester);
      final p = await loaded();
      await p.addAccount(name: 'Quill Card', type: AccountType.creditCard);
      await tester.pumpWidget(accountsApp(p));
      await tester.pumpAndSettle();
      await openSheet(tester, 'Quill Card');
      await tester.tap(find.byKey(const ValueKey('account-row-cycle')));
      await tester.pumpAndSettle();
      expect(sheet, findsNothing);
      expect(find.text('Statement and due dates'), findsOneWidget);
    });

    testWidgets('Use for ATM withdrawals moves the default', (tester) async {
      tall(tester);
      final p = await loaded();
      await p.addAccount(name: 'Home cash', type: AccountType.cash);
      await p.addAccount(name: 'Trip cash', type: AccountType.cash);
      final other = p.accounts.firstWhere(
        (a) => a.isCash && a.id != p.defaultCashAccount!.id,
      );
      await tester.pumpWidget(accountsApp(p));
      await tester.pumpAndSettle();
      await openSheet(tester, other.name);
      await tester.tap(find.byKey(const ValueKey('account-row-atm')));
      await tester.pumpAndSettle();
      expect(sheet, findsNothing);
      expect(p.defaultCashAccount!.id, other.id);
    });
  });
}
