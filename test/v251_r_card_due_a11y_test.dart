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
import 'package:expense_tracker/services/card_bill.dart';
import 'package:expense_tracker/utils/app_theme.dart';
import 'package:expense_tracker/utils/contrast.dart';

/// Reviewer proofs for v2.5.1's closed card row line: the "Set due day"
/// control's semantics and tap target, and light-theme contrast of the
/// muted and accent text. Names and amounts are invented.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    setCustomCategories(const []);
    setBuiltinOverrides(const {});
  });

  DateTime from(int days) {
    final n = DateTime.now();
    return DateTime(n.year, n.month, n.day + days);
  }

  Account card(String id, {int? dueDay}) => Account(
    id: id,
    name: 'Test card $id',
    type: AccountType.creditCard,
    keys: const {},
    creditLimit: 200000,
    manualBalance: 20000,
    manualBalanceAt: from(-2),
    dueDay: dueDay,
  );

  Future<FinanceProvider> seeded(List<Account> accounts) async {
    SharedPreferences.setMockInitialValues({
      'accounts_v1': jsonEncode([for (final a in accounts) a.toJson()]),
    });
    final p = FinanceProvider();
    await p.load();
    return p;
  }

  Future<void> pump(
    WidgetTester tester,
    FinanceProvider p, {
    ThemeData? theme,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(393, 2000);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: p),
          ChangeNotifierProvider.value(value: SettingsProvider()),
        ],
        child: MaterialApp(
          theme: theme,
          home: Scaffold(body: AccountsScreen(onViewAccount: (_) {})),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('Set due day is announced as a button with a tap action', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    final p = await seeded([card('a')]);
    await pump(tester, p);
    expect(
      tester.getSemantics(find.text('Set due day')),
      isSemantics(
        label: 'Set due day',
        isButton: true,
        hasTapAction: true,
      ),
    );
    handle.dispose();
  });

  testWidgets('Set due day has a 48dp tall tap target', (tester) async {
    final p = await seeded([card('a')]);
    await pump(tester, p);
    final ink = find
        .ancestor(of: find.text('Set due day'), matching: find.byType(InkWell))
        .first;
    expect(tester.getSize(ink).height, greaterThanOrEqualTo(48));
  });

  for (final accent in const [
    Color(0xFF2F80ED),
    Color(0xFF34D399),
    Color(0xFFF59E0B),
  ]) {
    testWidgets('light theme: accent and muted lines reach 4.5:1 on the row '
        '(accent ${accent.toARGB32().toRadixString(16)})', (tester) async {
      final theme = buildAppTheme(
        brightness: Brightness.light,
        accent: accent,
      );
      final p = await seeded([
        card('a'),
        card('b', dueDay: from(12).day),
      ]);
      await pump(tester, p, theme: theme);
      final ctx = tester.element(find.text('Set due day'));
      final fill =
          AppColors.of(ctx).cardFill ?? Theme.of(ctx).colorScheme.surface;
      final link = tester.widget<Text>(find.text('Set due day'));
      expect(contrastRatio(link.style!.color!, fill), greaterThanOrEqualTo(4.5));
      final s = cardBillStatus(p.accountById('b')!, DateTime.now())!;
      final muted = tester.widget<Text>(
        find.text(cardBillSubtitle(s, withStatement: false)).hitTestable(),
      );
      expect(
        contrastRatio(muted.style!.color!, fill),
        greaterThanOrEqualTo(4.5),
      );
    });
  }
}
