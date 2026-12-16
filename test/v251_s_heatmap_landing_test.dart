import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:expense_tracker/models/dashboard_layout.dart';
import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/providers/settings_provider.dart';
import 'package:expense_tracker/screens/app_nav.dart';
import 'package:expense_tracker/screens/home_screen.dart';
import 'package:expense_tracker/services/drive_backup_service.dart';
import 'package:expense_tracker/services/launch_actions.dart';
import 'package:expense_tracker/widgets/glossy.dart';
import 'package:expense_tracker/widgets/lock_gate.dart';
import 'package:expense_tracker/widgets/spending_heatmap.dart';

/// v2.5.1: where the Spending heatmap widget's tap lands on Breakdown. The
/// whole heatmap, down to the By weekday row for Sun, must sit above the
/// floating Add button, with its title still on screen. Every name and
/// amount is made up.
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

  Future<void> pumpHome(WidgetTester tester, Size size) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final day = DateTime.now();
    SharedPreferences.setMockInitialValues({
      'transactions_v1': jsonEncode([
        Tx(
          id: 'lunch',
          type: TxType.expense,
          categoryId: 'food',
          amount: 100,
          note: 'Wren Cafe',
          date: DateTime(day.year, day.month, day.day),
        ).toJson(),
        Tx(
          id: 'boots',
          type: TxType.expense,
          categoryId: 'shopping',
          amount: 5000,
          note: 'Ridge Outfitters',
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
        child: const MaterialApp(home: HomeScreen()),
      ),
    );
    await settle(tester);
  }

  Finder inHeatmap(String text) => find.descendant(
    of: find.byType(SpendingHeatmap),
    matching: find.text(text),
  );

  /// The list the Breakdown page scrolls: the vertical Scrollable holding
  /// the heatmap.
  Rect listRect(WidgetTester tester) => tester.getRect(
    find
        .ancestor(
          of: find.byType(SpendingHeatmap),
          matching: find.byWidgetPredicate(
            (w) =>
                w is Scrollable &&
                axisDirectionToAxis(w.axisDirection) == Axis.vertical,
          ),
        )
        .first,
  );

  // (size, whether the section's title fits above the heatmap as well).
  for (final (size, titleFits) in const [
    (Size(360, 800), false),
    (Size(400, 900), false),
    (Size(411, 960), true),
  ]) {
    testWidgets('a heatmap widget tap lands with the whole heatmap clear of '
        'the Add button (${size.width.toInt()}x${size.height.toInt()})', (
      tester,
    ) async {
      await pumpHome(tester, size);
      LaunchActions.instance.pending.value = LaunchAction.openHeatmap;
      await settle(tester);
      await settle(tester);
      expect(find.byType(SpendingHeatmap), findsOneWidget);
      final add = tester.getRect(find.byType(GlassButton));
      final heatmap = tester.getRect(find.byType(SpendingHeatmap));
      final sun = tester.getRect(inHeatmap('Sun'));
      final fold = tester.getRect(find.byKey(const ValueKey('fold-heatmap')));
      final list = listRect(tester);
      expect(
        sun.bottom,
        lessThanOrEqualTo(add.top),
        reason: 'the By weekday row for Sun ends at ${sun.bottom}, under the '
            'Add button\'s top at ${add.top}',
      );
      expect(heatmap.bottom, lessThanOrEqualTo(add.top));
      expect(
        heatmap.top,
        greaterThanOrEqualTo(list.top),
        reason: 'the heatmap\'s own top, its pill, stays on screen',
      );
      if (titleFits) {
        expect(
          fold.top,
          greaterThanOrEqualTo(list.top),
          reason: 'with room for it, the section\'s title stays on screen',
        );
      }
    });
  }

  testWidgets('another section still lands at a tenth of the list', (
    tester,
  ) async {
    await pumpHome(tester, const Size(400, 900));
    // The Spending split widget's section, on Breakdown as well.
    AppNav.instance.showDashboardSection(DashboardSection.donut);
    await settle(tester);
    await settle(tester);
    final fold = tester.getRect(find.byKey(const ValueKey('fold-donut')));
    final list = tester.getRect(
      find
          .ancestor(
            of: find.byKey(const ValueKey('fold-donut')),
            matching: find.byWidgetPredicate(
              (w) =>
                  w is Scrollable &&
                  axisDirectionToAxis(w.axisDirection) == Axis.vertical,
            ),
          )
          .first,
    );
    final scroll = tester
        .state<ScrollableState>(
          find
              .ancestor(
                of: find.byKey(const ValueKey('fold-donut')),
                matching: find.byWidgetPredicate(
                  (w) =>
                      w is Scrollable &&
                      axisDirectionToAxis(w.axisDirection) == Axis.vertical,
                ),
              )
              .first,
        )
        .position;
    // ensureVisible at alignment 0.1, unless the list could not scroll
    // that far (its top or its end).
    final atTenth = (fold.top - (list.top + list.height * 0.1)).abs() < 1;
    final clamped =
        scroll.pixels == scroll.minScrollExtent ||
        scroll.pixels == scroll.maxScrollExtent;
    expect(atTenth || clamped, isTrue, reason: 'fold top ${fold.top}');
  });
}
