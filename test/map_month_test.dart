import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:expense_tracker/look/map_month.dart';
import 'package:expense_tracker/models/account.dart';
import 'package:expense_tracker/models/dashboard_layout.dart';
import 'package:expense_tracker/models/reminder.dart';
import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/providers/settings_provider.dart';
import 'package:expense_tracker/screens/dashboard_screen.dart'
    show billsDueClock;
import 'package:expense_tracker/services/import_health.dart';
import 'package:expense_tracker/utils/dates.dart' show monthKey;
import 'package:expense_tracker/utils/format.dart';

import 'v280_test_utils.dart' show alert, bank;

/// The month as a map. Today is the 20th of the real month throughout, so
/// the figures do not depend on the day the tests run.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final real = DateTime.now();
  final month = DateTime(real.year, real.month);
  final before = DateTime(real.year, real.month - 1);
  DateTime on(int day) => DateTime(month.year, month.month, day, 10);
  final name = monthFormat.format(month);

  setUp(() {
    setCustomCategories(const []);
    setBuiltinOverrides(const {});
    FinanceProvider.figuresClock = () => on(20);
  });
  tearDown(() => FinanceProvider.figuresClock = DateTime.now);

  late FinanceProvider finance;
  late SettingsProvider settings;
  final details = <DashboardSection?>[];
  final viewed = <(String, DateTime)>[];

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Widget host(DateTime shown, {bool still = false, bool onScreen = true}) =>
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: finance),
          ChangeNotifierProvider.value(value: settings),
        ],
        child: MaterialApp(
          home: Builder(
            builder: (context) => MediaQuery(
              data: MediaQuery.of(context).copyWith(disableAnimations: still),
              child: Scaffold(
                appBar: AppBar(
                  title: MapTitle(
                    month: shown,
                    onMonth: (_) {},
                    onOpenDetails: () {},
                  ),
                ),
                body: TickerMode(
                  enabled: onScreen,
                  child: MapMonth(
                    month: shown,
                    onOpenDetails: ({section}) => details.add(section),
                    onViewCategory: (id, m) => viewed.add((id, m)),
                  ),
                ),
              ),
            ),
          ),
        ),
      );

  Future<void> pump(
    WidgetTester tester, {
    double budget = 60000,
    DateTime? shown,
    double text = 1,
    bool still = false,
    Map<String, Object> prefs = const {},
    Future<void> Function(FinanceProvider)? seed,
  }) async {
    tester.view.physicalSize = const Size(390, 756);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = text;
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    details.clear();
    viewed.clear();
    SharedPreferences.setMockInitialValues({
      'monthly_budget_v1': budget,
      ...prefs,
    });
    finance = FinanceProvider();
    await finance.load();
    settings = SettingsProvider();
    await settings.load();
    await seed?.call(finance);
    await tester.pumpWidget(host(shown ?? month, still: still));
    await settle(tester);
  }

  Future<void> spend(
    FinanceProvider p,
    String category,
    double amount,
    DateTime date,
  ) => p.addTransaction(
    type: TxType.expense,
    categoryId: category,
    amount: amount,
    note: 'Test shop',
    date: date,
  );

  /// Food on the 2nd and 12th, transport on the 5th, a cinema on the 25th
  /// (dated ahead of today), and food last month.
  Future<void> usual(FinanceProvider p) async {
    await spend(p, 'food', 3000, on(2));
    await spend(p, 'food', 4000, on(12));
    await spend(p, 'transport', 2500, on(5));
    await spend(p, 'entertainment', 900, on(25));
    await spend(p, 'food', 1100, DateTime(before.year, before.month, 9));
  }

  Finder block(String label, double amount) =>
      find.bySemanticsLabel('$label, ${fmtMoneyWhole(amount)}');

  testWidgets('each block says its category and the amount Breakdown gives', (
    tester,
  ) async {
    await pump(tester, seed: usual);
    final by = finance.expenseByCategory(month);
    expect(by, hasLength(3));
    for (final e in by) {
      expect(block(e.key.label, e.value), findsOneWidget);
    }
    // The row dated ahead counts, as it does on Breakdown.
    expect(block('Entertainment', 900), findsOneWidget);
    expect(find.text(fmtMoneyWhole(60000 - 10400)), findsOneWidget);
    expect(find.text('left of ₹60,000 this month'), findsOneWidget);
    expect(find.text('Today'), findsOneWidget);
  });

  testWidgets('a tap on a block asks for that category in that month', (
    tester,
  ) async {
    await pump(tester, seed: usual, shown: before);
    await tester.tap(block('Food & Dining', 1100));
    expect(viewed, [('food', before)]);
  });

  testWidgets('play runs the days and ends on the whole month', (tester) async {
    await pump(tester, seed: usual);
    await tester.tap(find.byTooltip('Play the month'));
    await tester.pump();
    expect(find.text(dayMonthFormat.format(on(1))), findsOneWidget);
    expect(find.text('left on 1 $name'), findsOneWidget);
    expect(find.byTooltip('Stop'), findsOneWidget);

    // Day 3: only the first food payment, and the blocks keep their order.
    await tester.pump(kMapDay);
    await tester.pump(kMapDay);
    expect(block('Food & Dining', 3000), findsOneWidget);
    expect(block('Transport', 0), findsOneWidget);
    expect(find.text(fmtMoneyWhole(57000)), findsOneWidget);

    for (var i = 0; i < 20; i++) {
      await tester.pump(kMapDay);
    }
    await settle(tester);
    expect(find.text('Today'), findsOneWidget);
    expect(find.byTooltip('Play the month'), findsOneWidget);
    expect(block('Food & Dining', 7000), findsOneWidget);
    expect(block('Entertainment', 900), findsOneWidget);
  });

  testWidgets('blocks grow while it plays and never change places', (
    tester,
  ) async {
    await pump(
      tester,
      seed: (p) async {
        await spend(p, 'food', 5000, on(15));
        await spend(p, 'transport', 3000, on(2));
        await spend(p, 'shopping', 2000, on(3));
      },
    );
    final food = find.bySemanticsLabel(RegExp('^Food & Dining, '));
    final ride = find.bySemanticsLabel(RegExp('^Transport, '));
    final full = tester.getSize(food);
    await tester.tap(find.byTooltip('Play the month'));
    await tester.pump();
    for (var i = 0; i < 6; i++) {
      await tester.pump(kMapDay);
    }
    // Transport has all its spending and food none, but food keeps its
    // place on the left.
    expect(tester.getSize(food).width, lessThan(tester.getSize(ride).width));
    expect(tester.getTopLeft(food).dx, lessThan(tester.getTopLeft(ride).dx));
    expect(tester.getSize(food).height, lessThan(full.height));
    for (var i = 0; i < 16; i++) {
      await tester.pump(kMapDay);
    }
    await settle(tester);
    expect(tester.getSize(food), full);
  });

  testWidgets('a drag on the days stops the play', (tester) async {
    await pump(tester, seed: usual);
    await tester.tap(find.byTooltip('Play the month'));
    await tester.pump();
    await tester.pump(kMapDay);
    // Day 11 of 20 sits a hair past the slider's middle.
    await tester.tapAt(
      tester.getCenter(find.byType(Slider)) + const Offset(8, 0),
    );
    await tester.pump();
    expect(find.byTooltip('Play the month'), findsOneWidget);
    expect(find.text(dayMonthFormat.format(on(11))), findsOneWidget);
    await settle(tester);
    await settle(tester);
    expect(find.text(dayMonthFormat.format(on(11))), findsOneWidget);
    expect(block('Food & Dining', 3000), findsOneWidget);
  });

  testWidgets('another month or a hidden tab stops it on the whole month', (
    tester,
  ) async {
    await pump(tester, seed: usual);
    await tester.tap(find.byTooltip('Play the month'));
    await tester.pump(kMapDay);
    await tester.pumpWidget(host(before));
    await settle(tester);
    expect(find.byTooltip('Play the month'), findsOneWidget);
    expect(block('Food & Dining', 1100), findsOneWidget);
    // A past month plays to its own last day.
    final last = DateTime(month.year, month.month, 0);
    expect(find.text(dayMonthFormat.format(last)), findsOneWidget);
    expect(find.text('was left of ₹60,000'), findsOneWidget);

    await tester.pumpWidget(host(month));
    await settle(tester);
    await tester.tap(find.byTooltip('Play the month'));
    await tester.pump(kMapDay);
    await tester.pumpWidget(host(month, onScreen: false));
    await tester.pump();
    await tester.pumpWidget(host(month));
    await settle(tester);
    expect(find.text('Today'), findsOneWidget);
    expect(find.byTooltip('Play the month'), findsOneWidget);
  });

  testWidgets('with Remove animations on, play goes to the last day', (
    tester,
  ) async {
    await pump(tester, seed: usual, still: true);
    await tester.tapAt(tester.getCenter(find.byType(Slider)));
    await tester.pump();
    expect(find.text('Today'), findsNothing);
    await tester.tap(find.byTooltip('Play the month'));
    await tester.pump();
    expect(find.text('Today'), findsOneWidget);
    expect(find.byTooltip('Play the month'), findsOneWidget);
    expect(block('Food & Dining', 7000), findsOneWidget);
  });

  testWidgets('with no budget the striped block is what the month spent', (
    tester,
  ) async {
    await pump(tester, budget: 0, seed: usual);
    expect(find.text('₹10,400'), findsOneWidget);
    expect(find.text('spent this month. Tap to set a budget.'), findsOneWidget);
    expect(find.textContaining('left'), findsNothing);
  });

  testWidgets('another month is named, and a month ahead is not past', (
    tester,
  ) async {
    await pump(tester, budget: 0, shown: before);
    expect(
      find.text('spent in ${monthFormat.format(before)}. Tap to set a budget.'),
      findsOneWidget,
    );

    // A salary or rent dated into next month makes it reachable.
    final next = DateTime(month.year, month.month + 1);
    await pump(
      tester,
      shown: next,
      seed: (p) => spend(p, 'food', 500, DateTime(next.year, next.month, 3)),
    );
    expect(
      find.text('left of ₹60,000 in ${monthFormat.format(next)}'),
      findsOneWidget,
    );
    expect(find.textContaining('was left'), findsNothing);
  });

  testWidgets('a little larger text keeps both tiles on screen', (
    tester,
  ) async {
    await pump(tester, text: 1.3, seed: usual);
    final review = tester.getRect(find.text('All reviewed'));
    final due = tester.getRect(find.text('No bills due'));
    expect(due.top, closeTo(review.top, 0.5));
    expect(due.bottom, lessThan(756));
    expect(tester.takeException(), isNull);
  });

  testWidgets('over the budget it says by how much, and opens the budget', (
    tester,
  ) async {
    await pump(tester, budget: 10000, seed: usual);
    expect(find.text('₹400'), findsOneWidget);
    expect(find.text('over the ₹10,000 budget'), findsOneWidget);
    await tester.tap(find.text('over the ₹10,000 budget'));
    expect(details, [DashboardSection.monthlyBudget]);
  });

  testWidgets('an empty month is one striped block with nothing to play', (
    tester,
  ) async {
    await pump(tester);
    expect(find.text('₹60,000'), findsOneWidget);
    expect(find.text('to spend this month. Nothing used yet.'), findsOneWidget);
    expect(find.byType(Slider), findsNothing);
    // Nothing recorded at all: a way to start.
    expect(find.text('Add a bill'), findsOneWidget);
  });

  testWidgets('a purchase refunded in full has no block', (tester) async {
    await pump(
      tester,
      seed: (p) async {
        await usual(p);
        final buy = await p.addTransaction(
          type: TxType.expense,
          categoryId: 'shopping',
          amount: 2000,
          note: 'Test shop',
          date: on(3),
        );
        final back = await p.addTransaction(
          type: TxType.income,
          categoryId: 'other_income',
          amount: 2000,
          note: 'Test shop refund',
          date: on(6),
        );
        await p.linkRefund(back, buy);
      },
    );
    expect(find.bySemanticsLabel(RegExp('^Shopping')), findsNothing);
    expect(find.text(fmtMoneyWhole(60000 - 10400)), findsOneWidget);
  });

  testWidgets('past nine categories the rest share a line to Breakdown', (
    tester,
  ) async {
    await pump(
      tester,
      seed: (p) async {
        for (var i = 0; i < 12; i++) {
          final id = await p.addCategory(
            // Short: the test font's letters are wide, and a name with no
            // room joins the smaller ones.
            label: 'S$i',
            type: TxType.expense,
            icon: Icons.star,
            color: Colors.indigo,
          );
          await spend(p, id, 1200.0 - i * 100, on(4));
        }
      },
    );
    expect(find.bySemanticsLabel(RegExp(r'^S\d')), findsNWidgets(9));
    // 300 + 200 + 100.
    expect(find.bySemanticsLabel('3 smaller categories, ₹600'), findsOneWidget);
    await tester.tap(find.text('3 smaller'));
    expect(details, [DashboardSection.donut]);
  });

  testWidgets('the balance is the Overview\'s, on every month and day', (
    tester,
  ) async {
    await pump(
      tester,
      prefs: {'hide_income_v1': true},
      seed: (p) async {
        await usual(p);
        final bank = await p.addAccount(
          name: 'Test bank',
          type: AccountType.bank,
        );
        await p.setManualBalance(bank, 41250);
      },
    );
    // Hide income masks income totals, never the balance.
    expect(find.text(fmtMoneyWhole(finance.netWorth)), findsOneWidget);
    await tester.tap(find.byTooltip('Play the month'));
    await tester.pump(kMapDay);
    expect(find.text(fmtMoneyWhole(finance.netWorth)), findsOneWidget);
    await tester.pumpWidget(host(before));
    await settle(tester);
    expect(find.text(fmtMoneyWhole(finance.netWorth)), findsOneWidget);
  });

  testWidgets('the tiles count the reviews and the bills due', (tester) async {
    Tx waiting(String id) => Tx(
      id: id,
      type: TxType.expense,
      categoryId: 'food',
      amount: 100,
      note: 'Test alert $id',
      date: on(19),
      pending: true,
    );
    await pump(
      tester,
      budget: 0,
      prefs: {
        'transactions_v1': jsonEncode([
          waiting('a').toJson(),
          waiting('b').toJson(),
        ]),
      },
      seed: (p) async {
        await usual(p);
        await p.addReminder(
          name: 'Test broadband',
          dayOfMonth: 24,
          expectedAmount: 700,
          categoryId: 'bills',
        );
      },
    );
    expect(find.text('2 to review'), findsOneWidget);
    // Listed with no budget set too.
    expect(find.text('1 bill due'), findsOneWidget);
    expect(
      find.text('Next: Test broadband, ${fmtDayHeading(on(24), now: on(20))}'),
      findsOneWidget,
    );
    await tester.tap(find.text('1 bill due'));
    await settle(tester);
    expect(find.text('Due this month'), findsOneWidget);
    expect(find.text('Test broadband'), findsOneWidget);
  });

  testWidgets('with nothing waiting the tiles say so', (tester) async {
    await pump(tester, seed: usual);
    expect(find.text('All reviewed'), findsOneWidget);
    expect(find.text('No bills due'), findsOneWidget);
    expect(find.text('Nothing due in $name'), findsOneWidget);
  });

  group('the bills tile', () {
    /// A card owing ₹12,000 whose bill, made on the 8th, is due on the 28th.
    Future<String> card(
      FinanceProvider p, {
      String name = 'Test card',
      int statement = 8,
      int due = 28,
    }) async {
      final id = await p.addAccount(name: name, type: AccountType.creditCard);
      await p.setManualBalance(id, 12000);
      await p.setCardCycle(id, statementDay: statement, dueDay: due);
      return id;
    }

    Future<void> remind(
      FinanceProvider p,
      String name,
      int day, {
      double? amount,
      String category = 'bills',
    }) => p.addReminder(
      name: name,
      dayOfMonth: day,
      expectedAmount: amount,
      categoryId: category,
    );

    setUp(() => billsDueClock = () => on(20));
    tearDown(() => billsDueClock = DateTime.now);

    testWidgets('counts a card bill, and its sheet lists and pays it', (
      tester,
    ) async {
      late final String id;
      await pump(
        tester,
        seed: (p) async {
          await usual(p);
          id = await card(p);
        },
      );
      expect(find.text('1 bill due'), findsOneWidget);
      expect(
        find.text(
          'Next: Test card bill, ${fmtDayHeading(on(28), now: on(20))}',
        ),
        findsOneWidget,
      );
      await tester.tap(find.text('1 bill due'));
      await settle(tester);
      expect(find.text('Test card bill'), findsOneWidget);
      expect(find.text('₹12,000'), findsNWidgets(2));
      expect(find.textContaining('card bill'), findsWidgets);

      await tester.tap(find.text('Paid'));
      await settle(tester);
      expect(finance.accountById(id)!.billPaidMonth, monthKey(on(28)));
      // The tile behind the sheet follows at once.
      expect(find.text('No bills due'), findsOneWidget);
      await tester.tap(find.text('Undo'));
      await settle(tester);
      expect(finance.accountById(id)!.billPaidMonth, isNull);
      expect(find.text('1 bill due'), findsOneWidget);
    });

    testWidgets('counts reminders with no amount and transfer ones', (
      tester,
    ) async {
      await pump(
        tester,
        seed: (p) async {
          await usual(p);
          await remind(p, 'Test electricity', 27);
          await remind(
            p,
            'Test chit',
            28,
            amount: 5000,
            category: kSavingsTransferCategoryId,
          );
          // Money coming in is no bill.
          await remind(p, 'Test salary', 28, amount: 90000, category: 'salary');
        },
      );
      expect(find.text('2 bills due'), findsOneWidget);
      await tester.tap(find.text('2 bills due'));
      await settle(tester);
      expect(find.text('Test electricity'), findsOneWidget);
      expect(find.text('Test chit'), findsOneWidget);
      // No amount is not nothing to pay.
      expect(find.text('₹0'), findsNothing);
    });

    testWidgets('a card and its own reminder count once', (tester) async {
      await pump(
        tester,
        seed: (p) async {
          await usual(p);
          await card(p);
          await remind(
            p,
            // General words only: it can be about any card.
            'Pay card bill',
            27,
            amount: 12000,
            category: kCardBillCategoryId,
          );
          await card(p, name: 'Quill card', due: 26);
          await remind(p, 'Quill card due', 26);
          // Another payment of those days stays.
          await remind(p, 'Test rent', 28, amount: 15000);
        },
      );
      expect(find.text('3 bills due'), findsOneWidget);
      await tester.tap(find.text('3 bills due'));
      await settle(tester);
      expect(find.text('Test card bill'), findsOneWidget);
      expect(find.text('Quill card bill'), findsOneWidget);
      expect(find.text('Test rent'), findsOneWidget);
    });

    // Quill card's bill is due the same day. [other] is a card in the app
    // with no due day set.
    for (final (what, paid, other, reminder, title) in [
      ('a card not in the app, ours paid', true, null, 'Kestrel', '1 bill due'),
      ('a card not in the app', false, null, 'Kestrel', '2 bills due'),
      ('a card with no due day', false, 'Kestrel', 'Kestrel', '2 bills due'),
      ('a longer name', false, 'Quill card 2', 'Quill card 2', '2 bills due'),
    ]) {
      testWidgets('a reminder for $what stays', (tester) async {
        await pump(
          tester,
          seed: (p) async {
            await usual(p);
            final id = await card(p, name: 'Quill card');
            if (paid) await p.markCardBillPaid(id, on(28));
            if (other != null) {
              await p.addAccount(name: other, type: AccountType.creditCard);
            }
            await remind(
              p,
              '$reminder card bill',
              28,
              amount: 9000,
              category: kCardBillCategoryId,
            );
          },
        );
        expect(find.text(title), findsOneWidget);
        await tester.tap(find.text(title));
        await settle(tester);
        expect(find.text('$reminder card bill'), findsOneWidget);
      });
    }

    testWidgets('a card called just Credit card names no other', (
      tester,
    ) async {
      for (final (reminder, title) in [
        ('Kestrel credit card bill', '2 bills due'),
        ('Credit card', '1 bill due'),
      ]) {
        await tester.pumpWidget(const SizedBox());
        await pump(
          tester,
          seed: (p) async {
            await usual(p);
            await card(p, name: 'Credit card');
            // Under Bills, not Card bill.
            await remind(p, reminder, 28, amount: 9000);
          },
        );
        expect(find.text(title), findsOneWidget, reason: reminder);
      }
    });

    testWidgets('a card\'s overdue bill stands for its reminder\'s next date', (
      tester,
    ) async {
      FinanceProvider.figuresClock = () => on(2);
      billsDueClock = () => on(2);
      // With an amount it comes from the budget's bills, without from the
      // map's own list.
      for (final (amount, category) in [
        (null, kCardBillCategoryId),
        (12000.0, 'bills'),
      ]) {
        await tester.pumpWidget(const SizedBox());
        await pump(
          tester,
          prefs: {
            // Stored, not added: one made today owes nothing last month.
            'reminders_v1': jsonEncode([
              Reminder(
                id: 'r1',
                name: 'Quill card',
                dayOfMonth: 28,
                expectedAmount: amount,
                categoryId: category,
                createdOn: '2020-01-01',
                lastPaidMonth: monthKey(DateTime(month.year, month.month - 2)),
              ).toJson(),
            ]),
          },
          seed: (p) async {
            await usual(p);
            await card(p, name: 'Quill card');
          },
        );
        expect(find.text('1 bill due'), findsOneWidget, reason: category);
        expect(find.textContaining('Overdue: Quill card bill'), findsOneWidget);
      }
    });

    testWidgets('another payment to the card\'s bank is no copy of its bill', (
      tester,
    ) async {
      await pump(
        tester,
        seed: (p) async {
          await usual(p);
          await card(p, name: 'Quill');
          await remind(p, 'Quill home loan', 28, amount: 21000);
        },
      );
      expect(find.text('2 bills due'), findsOneWidget);
    });

    testWidgets(
      'leaves out what is paid, closed, not billed or next month\'s',
      (tester) async {
        await pump(
          tester,
          seed: (p) async {
            await usual(p);
            // Paid, with its reminder not ticked off.
            await p.markCardBillPaid(await card(p), on(28));
            await remind(p, 'Test card', 28, category: kCardBillCategoryId);
            await p.closeAccount(await card(p, name: 'Shut card'));
            await card(p, name: 'Later card', statement: 25);
            await card(p, name: 'Next card', statement: 15, due: 5);
            await remind(p, 'Test water', 26);
            await p.markReminderPaid(p.reminders.last.id, on(26));
          },
        );
        expect(find.text('No bills due'), findsOneWidget);
      },
    );

    testWidgets('leads with an overdue one', (tester) async {
      await pump(
        tester,
        seed: (p) async {
          await usual(p);
          await remind(p, 'Test broadband', 24, amount: 700);
          await remind(p, 'Test rent', 17, amount: 18000);
          await remind(p, 'Test water', 16);
        },
      );
      expect(find.text('3 bills due'), findsOneWidget);
      expect(
        find.text('Overdue: Test water, ${fmtDayHeading(on(16), now: on(20))}'),
        findsOneWidget,
      );
      await tester.tap(find.text('3 bills due'));
      await settle(tester);
      for (final n in ['Test water', 'Test rent', 'Test broadband']) {
        expect(find.text(n), findsOneWidget);
      }
    });
  });

  group('the budget card\'s verdict', () {
    Tx waiting(double amount) => Tx(
      id: 'w',
      type: TxType.expense,
      categoryId: 'food',
      amount: amount,
      note: 'Test alert',
      date: on(19),
      pending: true,
    );
    Future<void> rent(FinanceProvider p) => p.addReminder(
      name: 'Test rent',
      dayOfMonth: 28,
      expectedAmount: 18000,
      categoryId: 'bills',
    );

    testWidgets('payments to review are not "Nothing used yet"', (
      tester,
    ) async {
      await pump(
        tester,
        prefs: {
          'transactions_v1': jsonEncode([waiting(8000).toJson()]),
          'imports_count_first_v1': true,
        },
      );
      expect(find.textContaining('Nothing used yet'), findsNothing);
      expect(find.text('left of ₹60,000 this month'), findsOneWidget);
      expect(
        find.text('₹52,000 left, counting payments to review'),
        findsOneWidget,
      );
    });

    testWidgets('shows once a bill is due, on the whole month only', (
      tester,
    ) async {
      await pump(
        tester,
        seed: (p) async {
          await usual(p);
          await rent(p);
        },
      );
      const line = '₹31,600 left once budget bills are paid';
      expect(find.text(line), findsOneWidget);
      expect(
        find.bySemanticsLabel('₹49,600 left of ₹60,000 this month. $line'),
        findsOneWidget,
      );
      // Not on a day of it, nor on another month.
      await tester.tapAt(tester.getCenter(find.byType(Slider)));
      await settle(tester);
      expect(find.text('Today'), findsNothing);
      expect(find.textContaining('budget bills'), findsNothing);
      await tester.pumpWidget(host(before));
      await settle(tester);
      expect(find.textContaining('budget bills'), findsNothing);
    });

    testWidgets('says over when the bills take it over', (tester) async {
      await pump(
        tester,
        budget: 20000,
        prefs: {
          'transactions_v1': jsonEncode([waiting(400).toJson()]),
          'imports_count_first_v1': true,
        },
        seed: (p) async {
          await usual(p);
          await rent(p);
        },
      );
      expect(find.text('left of ₹20,000 this month'), findsOneWidget);
      expect(
        find.text('₹8,800 over once budget bills are paid'),
        findsOneWidget,
      );
    });

    testWidgets('is silent with nothing waiting, or no budget', (tester) async {
      await pump(tester, seed: usual);
      expect(find.text('₹49,600 left'), findsNothing);
      await pump(
        tester,
        budget: 0,
        seed: (p) async {
          await usual(p);
          await rent(p);
        },
      );
      expect(find.text('1 bill due'), findsOneWidget);
      expect(find.textContaining('budget bills'), findsNothing);
    });
  });

  group('the review tile', () {
    /// Two unread Test bank alerts, and a payment missing between two read
    /// ones.
    final unread = {
      'import_health_v1': jsonEncode({
        'HDFC': {
          'unread': [
            for (final d in [17, 18])
              [on(d).millisecondsSinceEpoch, on(d).millisecondsSinceEpoch],
          ],
          'samples': <Object>[],
        },
      }),
    };
    final missing = {
      'transactions_v1': jsonEncode([
        alert('a', 500, on(18), bal: 9500).toJson(),
        alert('b', 100, on(19), bal: 9060).toJson(),
      ]),
      'accounts_v1': jsonEncode([bank().toJson()]),
      'imports_count_first_v1': true,
    };

    testWidgets('says a bank stopped importing, and opens the Overview', (
      tester,
    ) async {
      await pump(tester, prefs: {...unread, ...missing});
      expect(find.text('All reviewed'), findsNothing);
      expect(
        find.text('2 HDFC alerts in 14 days could not be read'),
        findsOneWidget,
      );
      await tester.tap(find.text('Not importing'));
      expect(details.single!.page, DashboardPage.overview);
    });

    testWidgets('then a missing payment, and opens its sheet', (tester) async {
      await pump(tester, prefs: missing);
      expect(find.text('₹340 not accounted for'), findsOneWidget);
      await tester.tap(find.text('Missing payment'));
      await settle(tester);
      expect(find.text('Missing payments'), findsOneWidget);
      await tester.tap(find.text('Ignore'));
      await settle(tester);
      expect(find.text('All reviewed'), findsOneWidget);
    });

    testWidgets('payments to review come before both', (tester) async {
      await pump(
        tester,
        prefs: {
          ...unread,
          ...missing,
          'transactions_v1': jsonEncode([
            alert('a', 500, on(18), bal: 9500).toJson(),
            alert('b', 100, on(19), bal: 9060).toJson(),
            alert('c', 50, on(19), pending: true).toJson(),
          ]),
        },
      );
      expect(find.text('1 to review'), findsOneWidget);
      expect(find.text('Not importing'), findsNothing);
    });

    testWidgets('Delete all data takes the warning with it', (tester) async {
      await pump(
        tester,
        prefs: {
          ...unread,
          'transactions_v1': jsonEncode([
            alert('c', 50, on(19), pending: true).toJson(),
          ]),
          'imports_count_first_v1': true,
        },
      );
      expect(find.text('1 to review'), findsOneWidget);
      await finance.clearAll();
      await settle(tester);
      expect(find.text('1 to review'), findsNothing);
      expect(find.text('Not importing'), findsNothing);
    });

    testWidgets('hears of a stopped import while it is open', (tester) async {
      await pump(tester, seed: usual);
      expect(find.text('All reviewed'), findsOneWidget);
      await ImportHealth.recordUnreadable([
        for (final d in [17, 18])
          (
            sender: 'VM-HDFCBK',
            body: 'Test alert',
            date: on(d),
            droppedButDone: false,
            unknownSender: false,
          ),
      ], now: on(18));
      await settle(tester);
      expect(find.text('Not importing'), findsOneWidget);
    });
  });

  testWidgets('a sheet over the map or leaving the app stops the play', (
    tester,
  ) async {
    await pump(tester, seed: usual);
    Future<void> play() async {
      await tester.tap(find.byTooltip('Play the month'));
      await tester.pump(kMapDay);
      expect(find.byTooltip('Stop'), findsOneWidget);
    }

    await play();
    showModalBottomSheet<void>(
      context: tester.element(find.byType(MapMonth)),
      builder: (_) => const SizedBox(height: 100),
    );
    await tester.pump();
    expect(find.byTooltip('Play the month'), findsOneWidget);
    expect(find.text('Today'), findsOneWidget);
    Navigator.pop(tester.element(find.byType(MapMonth)));
    await settle(tester);

    await play();
    const away = [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
    ];
    away.forEach(tester.binding.handleAppLifecycleStateChanged);
    for (final s in [...away.reversed.skip(1), AppLifecycleState.resumed]) {
      tester.binding.handleAppLifecycleStateChanged(s);
    }
    await tester.pump();
    expect(find.byTooltip('Play the month'), findsOneWidget);
    expect(find.text('Today'), findsOneWidget);

    // A day picked by hand stays under a sheet.
    await tester.tapAt(tester.getCenter(find.byType(Slider)));
    await tester.pump();
    showModalBottomSheet<void>(
      context: tester.element(find.byType(MapMonth)),
      builder: (_) => const SizedBox(height: 100),
    );
    await settle(tester);
    expect(find.text('Today'), findsNothing);
  });

  testWidgets('at twice the text size the page scrolls and nothing clips', (
    tester,
  ) async {
    await pump(tester, text: 2, seed: usual);
    expect(tester.takeException(), isNull);
    for (final e in finance.expenseByCategory(month)) {
      expect(find.text(fmtMoneyWhole(e.value)), findsOneWidget);
    }
    await tester.scrollUntilVisible(
      find.text('No bills due'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(tester.takeException(), isNull);
    await tester.tap(find.byTooltip('Play the month'));
    for (var i = 0; i < 24; i++) {
      await tester.pump(kMapDay);
      expect(tester.takeException(), isNull);
    }
    await settle(tester);
  });

  testWidgets('a screen reader hears the date on the slider', (tester) async {
    final handle = tester.ensureSemantics();
    await pump(tester, seed: usual);
    final slider = find.semantics.byValue('20 $name');
    expect(slider, findsOne);
    expect(slider.evaluate().single.decreasedValue, '19 $name');
    handle.dispose();
  });
}
