import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/providers/settings_provider.dart';
import 'package:expense_tracker/screens/home_screen.dart';
import 'package:expense_tracker/services/drive_backup_service.dart';
import 'package:expense_tracker/services/launch_actions.dart';
import 'package:expense_tracker/widgets/glossy.dart';
import 'package:expense_tracker/widgets/lock_gate.dart';
import 'package:expense_tracker/widgets/spending_heatmap.dart';

/// Reviewer proof for v2.5.1: the heatmap widget's landing with the
/// system's "Remove animations" on. motionDuration then gives
/// Duration.zero, and _landHeatmap passes it to ScrollPosition.animateTo,
/// whose DrivenScrollActivity asserts a duration above zero
/// (ensureVisible, used for every other section, jumps instead). Names and
/// amounts are invented.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    setCustomCategories(const []);
    setBuiltinOverrides(const {});
    FinanceProvider.useIsolateCodec = false;
    LaunchActions.instance.resetForTest();
    appLocked.value = false;
  });

  tearDown(() {
    LaunchActions.instance.resetForTest();
    appLocked.value = true;
  });

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  testWidgets('heatmap landing with animations removed: no exception, and '
      'the heatmap ends above the Add button', (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final day = DateTime.now();
    SharedPreferences.setMockInitialValues({
      'transactions_v1': jsonEncode([
        Tx(
          id: 'tea',
          type: TxType.expense,
          categoryId: 'food',
          amount: 120,
          note: 'Pebble Tea House',
          date: DateTime(day.year, day.month, day.day),
        ).toJson(),
        Tx(
          id: 'lamp',
          type: TxType.expense,
          categoryId: 'shopping',
          amount: 4200,
          note: 'Lantern Goods',
          date: DateTime(day.year, day.month, day.day),
        ).toJson(),
      ]),
    });
    final finance = FinanceProvider();
    final settings = SettingsProvider();
    await finance.load();
    await settings.load();
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: finance),
          ChangeNotifierProvider.value(value: settings),
          Provider<DriveBackupService>(create: (_) => DriveBackupService()),
        ],
        child: MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: true),
            child: child!,
          ),
          home: const HomeScreen(),
        ),
      ),
    );
    await settle(tester);
    LaunchActions.instance.pending.value = LaunchAction.openHeatmap;
    await settle(tester);
    await settle(tester);
    expect(tester.takeException(), isNull);
    expect(find.byType(SpendingHeatmap), findsOneWidget);
    final add = tester.getRect(find.byType(GlassButton));
    final heatmap = tester.getRect(find.byType(SpendingHeatmap));
    expect(heatmap.bottom, lessThanOrEqualTo(add.top));
  });
}
