import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/providers/settings_provider.dart';
import 'package:expense_tracker/screens/add_transaction_sheet.dart';
import 'package:expense_tracker/utils/app_theme.dart';

/// Shared by the v2.7.0 tests. Invented names, merchants and amounts only.
void resetStore() {
  SharedPreferences.setMockInitialValues({});
  setCustomCategories(const []);
  setBuiltinOverrides(const {});
}

Future<FinanceProvider> loaded() async {
  final p = FinanceProvider();
  await p.load();
  return p;
}

Tx rowOf(FinanceProvider p, String id) =>
    [...p.transactions, ...p.pendingTransactions].firstWhere((t) => t.id == id);

/// [child] in the app's theme over [p], on a phone of [size] at [scale].
Future<void> pumpApp(
  WidgetTester tester,
  FinanceProvider p,
  Widget child, {
  Size size = const Size(400, 900),
  double scale = 1,
  double keyboard = 0,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  tester.view.viewInsets = FakeViewPadding(bottom: keyboard);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: p),
        ChangeNotifierProvider(create: (_) => SettingsProvider()..load()),
      ],
      child: MaterialApp(
        theme: buildAppTheme(
          brightness: Brightness.light,
          accent: const Color(0xFF3B82F6),
        ),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: Scaffold(body: child),
      ),
    ),
  );
  await tester.pump(const Duration(milliseconds: 700));
}

/// The add sheet, or the edit sheet for [existing].
Future<void> openSheet(
  WidgetTester tester,
  FinanceProvider p, {
  Tx? existing,
  TxPrefill? prefill,
  UndoableHost? onUndoable,
  Size size = const Size(400, 900),
  double scale = 1,
  double keyboard = 0,
}) async {
  await pumpApp(
    tester,
    p,
    Builder(
      builder: (context) => TextButton(
        onPressed: () => showAddTransactionSheet(
          context,
          existing: existing,
          prefill: prefill,
          onUndoable: onUndoable,
        ),
        child: const Text('open'),
      ),
    ),
    size: size,
    scale: scale,
    keyboard: keyboard,
  );
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
}

Finder field(String label) => find.widgetWithText(TextFormField, label);

String textOf(WidgetTester tester, String label) =>
    tester.widget<TextFormField>(field(label)).controller!.text;

Future<void> tapShown(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

/// Picks [item] from the edit sheet's ⋮ menu.
Future<void> pickMenu(WidgetTester tester, String item) async {
  await tester.tap(find.byTooltip('Transaction actions'));
  await tester.pumpAndSettle();
  await tester.tap(find.text(item));
  await tester.pumpAndSettle();
}

Future<void> save(WidgetTester tester) async {
  await tester.tap(find.byKey(const ValueKey('editor-save')).last);
  await tester.pumpAndSettle();
}
