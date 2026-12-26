import 'dart:convert';

import 'package:expense_tracker/look/every_bill.dart';
import 'package:expense_tracker/look/map_month.dart';
import 'package:expense_tracker/look/month_facts.dart';
import 'package:expense_tracker/look/planets_month.dart';
import 'package:expense_tracker/look/planets_page.dart';
import 'package:expense_tracker/models/account.dart';
import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/planets/planets_view.dart';
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/providers/settings_provider.dart';
import 'package:expense_tracker/services/monthly_recap.dart' show recapClock;
import 'package:expense_tracker/services/safe_to_spend.dart';
import 'package:expense_tracker/services/weekly_digest.dart' show weekClock;
import 'package:expense_tracker/utils/format.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'harness.dart' show kPlanetPictures;

/// The planets page on a ledger of its own, with everything it was asked to
/// open written down in [heard]. Invented names and amounts only. Today is
/// the 20th of the real month.
class PageHost {
  PageHost(this.tester);
  final WidgetTester tester;

  static final real = DateTime.now();
  static final month = DateTime(real.year, real.month);
  static final before = DateTime(real.year, real.month - 1);
  static DateTime on(int day, [DateTime? m]) =>
      DateTime((m ?? month).year, (m ?? month).month, day, 10);

  final heard = <String>[];
  final player = MonthPlayer();
  final hand = PlanetsPageController();
  final ledger = PlanetsLedger();
  late FinanceProvider finance;
  late SettingsProvider settings;

  // What a test may change before [show].
  Size size = const Size(390, 700);
  double text = 1, dpr = 1;
  double top = 56;
  double budget = 60000;
  double? foodLimit = 12000;
  bool still = false,
      burst = false,
      rests = true,
      onScreen = true,
      light = false;
  ({String words, VoidCallback onTap})? more;
  DateTime shown = month;
  final navigator = GlobalKey<NavigatorState>();

  /// Goes round the whole app, for a picture of it.
  Widget Function(Widget app) frame = (app) => app;

  /// Rows in the ledger from the start.
  List<Tx> rows = const [];

  Future<void> seed([
    Future<void> Function(FinanceProvider p)? fill,
    Map<String, Object> prefs = const {},
  ]) async {
    setCustomCategories(const []);
    setBuiltinOverrides(const {});
    // The recap's too: in the real first week last month's recap would have a
    // line, and in the menu the place of "This month so far".
    FinanceProvider.figuresClock = recapClock = weekClock = () => on(20);
    SharedPreferences.setMockInitialValues({
      'monthly_budget_v1': budget,
      if (rows.isNotEmpty)
        'transactions_v1': jsonEncode([for (final t in rows) t.toJson()]),
      ...prefs,
    });
    finance = FinanceProvider();
    await finance.load();
    settings = SettingsProvider();
    await settings.load();
    await (fill ?? usual)(finance);
  }

  static Future<String> spend(
    FinanceProvider p,
    String category,
    double amount,
    int day, {
    String note = 'Test shop',
    DateTime? of,
  }) => p.addTransaction(
    type: TxType.expense,
    categoryId: category,
    amount: amount,
    note: note,
    date: on(day, of),
  );

  static Future<void> bank(FinanceProvider p, double balance) async {
    final id = await p.addAccount(name: 'Plover Bank', type: AccountType.bank);
    await p.setManualBalance(id, balance);
  }

  /// Fourteen categories of which nine are planets, two bills, a bank, and
  /// two payments last month.
  static Future<void> usual(FinanceProvider p, {double balance = 72450}) async {
    await bank(p, balance);
    await spend(p, 'food', 3000, 2, note: 'Maple Kitchen');
    await spend(p, 'food', 4000, 12, note: 'Noodle Bar');
    await spend(p, 'food', 450, 15, note: 'Corner Bakery');
    await spend(p, 'shopping', 8200, 5, note: 'Linen House');
    await spend(p, 'bills', 6300, 4, note: 'Power Company');
    await spend(p, 'transport', 4150, 6, note: 'Metro Card');
    await spend(p, 'health', 2600, 8, note: 'City Clinic');
    await spend(p, 'education', 2100, 9, note: 'Book Corner');
    await spend(p, 'entertainment', 1700, 14, note: 'Cinema Hall');
    for (final (i, (name, amount)) in const [
      ('Gifts', 1150.0),
      ('Personal care', 850.0),
      ('Coffee', 340.0),
      ('Laundry', 260.0),
      ('Parking', 210.0),
      ('Donations', 180.0),
      ('Stationery', 110.0),
    ].indexed) {
      final id = await p.addCategory(
        label: name,
        type: TxType.expense,
        icon: Icons.star,
        color: const [
          Color(0xFFE08BE8), Color(0xFFB8D86B), Color(0xFFC9A58A), //
          Color(0xFFA9C4CF), Color(0xFFB3B3C4), Color(0xFFD8B4A0),
          Color(0xFF9FB5A0),
        ][i],
      );
      await spend(p, id, amount, 3 + i, note: '$name shop');
    }
    await spend(p, 'food', 5100, 9, note: 'Maple Kitchen', of: before);
    await spend(p, 'health', 900, 11, note: 'City Clinic', of: before);
    await p.addReminder(
      name: 'Broadband',
      dayOfMonth: 22,
      expectedAmount: 899,
      categoryId: 'bills',
    );
    await p.addReminder(
      name: 'Insurance',
      dayOfMonth: 26,
      categoryId: 'health',
    );
  }

  static void resetClocks() =>
      FinanceProvider.figuresClock = recapClock = weekClock = DateTime.now;

  Object? _billsRev;
  List<DueBill> _bills = const [];

  /// Worked out once for each state of the ledger, as the map does.
  List<DueBill> get bills {
    if (!identical(_billsRev, finance.revision)) {
      _billsRev = finance.revision;
      _bills = _workOutBills();
    }
    return _bills;
  }

  List<DueBill> _workOutBills() {
    final now = finance.figuresNow;
    final safe = computeSafeToSpend(
      finance,
      cap: budget > 0 ? budget : 1,
      patterns: regularPayments(finance, now),
      hidden: const {},
      now: now,
    )!;
    return everyBillThisMonth(finance, safe.bills, now);
  }

  /// The map's words for the plainest states; the others are its own to say.
  MonthLeft left(BuildContext context) {
    final now = finance.figuresNow, day = dayShown(player, shown, now);
    final spent = day == null
        ? finance.budgetSpentInMonth(shown)
        : finance.expenseInMonthThrough(shown, day);
    final rest = budget - spent, name = monthFormat.format(shown);
    final past = shown.isBefore(month);
    return (
      amount: fmtMoneyWhole(budget > 0 ? rest.abs() : spent),
      words: budget <= 0
          ? 'spent this month. Tap to set a budget.'
          : rest < 0
          ? 'over the ${fmtMoneyWhole(budget)} budget'
          : day != null
          ? 'left on $day $name'
          : past
          ? 'was left of ${fmtMoneyWhole(budget)}'
          : 'left of ${fmtMoneyWhole(budget)} this month',
      verdict: day == null && !past && budget > 0
          ? '${fmtMoneyWhole(rest - 899)} left once budget bills are paid'
          : null,
      over: budget > 0 && rest < 0,
      verdictOver: false,
      hasBudget: budget > 0,
      onTap: () => heard.add('budget'),
    );
  }

  Widget page() => Builder(
    builder: (context) {
      final finance = context.watch<FinanceProvider>();
      final n = bills.length;
      return ListenableBuilder(
        listenable: player,
        builder: (context, _) => PlanetsPage(
          month: shown,
          player: player,
          controller: hand,
          left: left(context),
          review: (
            title: '2 to review',
            words: 'Check what was imported',
            quiet: false,
            onTap: () => heard.add('review'),
          ),
          due: (
            title: n == 0 ? 'No bills due' : '$n bills due',
            words: n == 0 ? 'Nothing due' : 'Next: ${bills.first.label}',
            quiet: n == 0,
            onTap: () => heard.add('due'),
          ),
          more: more,
          bills: bills,
          budgetOf: (id) => id == 'food' ? foodLimit : null,
          top: top,
          playBurst: burst,
          onBurst: () => heard.add('burst'),
          rests: rests,
          onViewCategory: (id, m) =>
              heard.add('category ${categoryById(id).label} ${m.month}'),
          onOpenPayment: (id) => heard.add(
            'payment ${finance.transactions.firstWhere((t) => t.id == id).note}',
          ),
          onOpenBalance: () => heard.add('balance'),
          onOpenBills: () => heard.add('bills'),
          onOpenSmaller: (ids, m) => heard.add(
            'smaller ${[for (final id in ids) categoryById(id).label].join(', ')}',
          ),
          onFailed: () => heard.add('failed'),
        ),
      );
    },
  );

  Widget app(Widget body) => MultiProvider(
    providers: [
      ChangeNotifierProvider.value(value: finance),
      ChangeNotifierProvider.value(value: settings),
    ],
    child: frame(
      MaterialApp(
        navigatorKey: navigator,
        debugShowCheckedModeBanner: false,
        theme: light ? ThemeData.light() : ThemeData.dark(),
        home: Builder(
          builder: (context) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              disableAnimations: still,
              textScaler: TextScaler.linear(text),
            ),
            child: Scaffold(
              body: TickerMode(enabled: onScreen, child: body),
            ),
          ),
        ),
      ),
    ),
  );

  Future<void> show() async {
    tester.view.physicalSize = size * dpr;
    tester.view.devicePixelRatio = dpr;
    addTearDown(tester.view.reset);
    if (PlanetsKeeper.instance.art == null) {
      await tester.runAsync(() async {
        await tester.pumpWidget(app(page()));
        final tries = kPlanetPictures.isEmpty ? 400 : 60000;
        for (var i = 0; i < tries && PlanetsKeeper.instance.art == null; i++) {
          await tester.pump(const Duration(milliseconds: 16));
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
      });
    } else {
      await tester.pumpWidget(app(page()));
      await tester.pump();
    }
    // Worlds this ledger has and an earlier one had not.
    await tester.runAsync(() async {
      for (var i = 0; i < 12 || (!hasWorlds && i < 60000); i++) {
        await tester.pump(const Duration(milliseconds: 16));
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    });
  }

  /// Whether every planet of the month has its picture.
  bool get hasWorlds {
    final view = tester.widget<PlanetsView>(find.byType(PlanetsView));
    final s = view.controller!.debugScene;
    return s != null &&
        PlanetsKeeper.instance.art!.has([for (final p in s.planets) p.look]);
  }

  /// The same page in another [size].
  Future<void> resize() async {
    tester.view.physicalSize = size * dpr;
    await tester.pump();
    await tester.pump();
  }

  Future<void> pass(double seconds) async {
    for (var i = 0; i < seconds * 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> gone() async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
    player.dispose();
    resetClocks();
  }
}
