import 'package:expense_tracker/look/every_bill.dart';
import 'package:expense_tracker/look/look_colors.dart';
import 'package:expense_tracker/look/map_month.dart';
import 'package:expense_tracker/look/planets_month.dart';
import 'package:expense_tracker/models/account.dart';
import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/planets/planets_art.dart' show WorldLook;
import 'package:expense_tracker/planets/planets_scene.dart';
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/services/safe_to_spend.dart';
import 'package:expense_tracker/utils/dates.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'v280_test_utils.dart' as util;

/// What the planets are told of a month, against the figures the map draws.
/// Today is the 20th of the real month throughout.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final real = DateTime.now();
  final month = DateTime(real.year, real.month);
  final before = DateTime(real.year, real.month - 1);
  final now = DateTime(real.year, real.month, 20, 10);
  DateTime on(int day, [DateTime? m]) =>
      DateTime((m ?? month).year, (m ?? month).month, day, 10);
  late FinanceProvider finance;
  late PlanetsLedger ledger;

  setUp(() async {
    setCustomCategories(const []);
    setBuiltinOverrides(const {});
    FinanceProvider.figuresClock = () => now;
    SharedPreferences.setMockInitialValues({});
    finance = FinanceProvider();
    await finance.load();
    ledger = PlanetsLedger();
  });
  tearDown(() => FinanceProvider.figuresClock = DateTime.now);

  Future<String> spend(
    String category,
    double amount,
    DateTime date, {
    String note = 'Test shop',
  }) => finance.addTransaction(
    type: TxType.expense,
    categoryId: category,
    amount: amount,
    note: note,
    date: date,
  );

  Future<void> usual() async {
    await spend('food', 3000, on(2), note: 'Maple Kitchen');
    await spend('food', 4000, on(12), note: 'Noodle Bar');
    await spend('food', 250.40, on(13), note: 'Tea Stall');
    await spend('food', 90, on(14), note: 'Tea Stall');
    await spend('food', 60, on(15), note: 'Corner Bakery');
    await spend('transport', 2500, on(5));
    // Dated ahead of today: in the whole month, on no day yet shown.
    await spend('entertainment', 900, on(25));
    await spend(kCardBillCategoryId, 5000, on(6));
    await spend('food', 1100, on(9, before));
    await finance.addTransaction(
      type: TxType.income,
      categoryId: 'salary',
      amount: 88123,
      note: 'Pay',
      date: on(1),
    );
  }

  test(
    'every amount is the map\'s own, the whole month and each day',
    () async {
      await usual();
      for (final m in [month, before]) {
        final last = MonthPlayer.lastDay(m, now);
        for (final day in [null, for (var d = 1; d < last; d++) d]) {
          final shown = ledger.read(finance, m, now: now, day: day);
          final map = {
            for (final e
                in day == null
                    ? finance.expenseByCategory(m)
                    : finance.expenseByCategoryThrough(m, day))
              e.key.id: e.value,
          };
          for (final c in shown.categories) {
            expect(c.at(day), map[c.id] ?? 0, reason: '$m day $day ${c.id}');
          }
          expect(shown.categories.map((c) => c.id), containsAll(map.keys));
          expect(
            shown.categories.fold(0.0, (s, c) => s + c.at(day)),
            closeTo(
              day == null
                  ? finance.budgetSpentInMonth(m)
                  : finance.expenseInMonthThrough(m, day),
              0.001,
            ),
          );
        }
      }
    },
  );

  test('the day is read from the player as the map reads it', () {
    final player = MonthPlayer();
    addTearDown(player.dispose);
    expect(dayShown(null, month, now), isNull);
    expect(dayShown(player, month, now), isNull);
    player.pick(month, 9, 20);
    expect(dayShown(player, month, now), 9);
    expect(dayShown(player, before, now), isNull);
    // Today is the whole month.
    player.pick(month, 20, 31);
    expect(dayShown(player, month, now), isNull);
  });

  test('no money in and no transfer is among them', () async {
    await usual();
    final shown = ledger.read(finance, month, now: now);
    final ids = [for (final c in shown.categories) c.id];
    expect(ids, isNot(contains('salary')));
    expect(ids, isNot(contains(kCardBillCategoryId)));
    for (final c in shown.categories) {
      expect(c.amount, isNot(88123));
      expect(c.latest.map((p) => p.amount), isNot(contains(88123)));
    }
  });

  test('the balance follows the rule of the map\'s title', () async {
    await usual();
    expect(finance.hasNetAccounts, isFalse);
    expect(ledger.read(finance, month, now: now).balance, finance.balance);
    final id = await finance.addAccount(
      name: 'Plover Bank',
      type: AccountType.bank,
    );
    await finance.setManualBalance(id, 41250);
    expect(finance.hasNetAccounts, isTrue);
    expect(ledger.read(finance, month, now: now).balance, finance.netWorth);
    expect(finance.netWorth, isNot(finance.balance));
    // The same in another month: it is today's.
    expect(ledger.read(finance, before, now: now).balance, finance.netWorth);
  });

  test('the latest payments, newest first, up to the day shown', () async {
    await usual();
    List<(String, double)> of(int? day) => [
      for (final p
          in ledger
              .read(finance, month, now: now, day: day)
              .categories
              .firstWhere((c) => c.id == 'food')
              .latest)
        (p.name, p.amount),
    ];
    expect(of(null), [
      ('Corner Bakery', 60),
      ('Tea Stall', 90),
      ('Tea Stall', 250.40),
      ('Noodle Bar', 4000),
    ]);
    expect(of(5), [('Maple Kitchen', 3000)]);
    expect(of(1), isEmpty);
  });

  test(
    'a refund comes off its payment, one paid back in full is none',
    () async {
      final linen = await spend('shopping', 1000, on(3), note: 'Linen House');
      final lamp = await spend('shopping', 400, on(4), note: 'Lamp Corner');
      for (final (amount, buy) in [(300.0, linen), (400.0, lamp)]) {
        final back = await finance.addTransaction(
          type: TxType.income,
          categoryId: 'other_income',
          amount: amount,
          note: 'Refund',
          date: on(8),
        );
        expect(await finance.linkRefund(back, buy), isTrue);
      }
      final c = ledger
          .read(finance, month, now: now)
          .categories
          .firstWhere((c) => c.id == 'shopping');
      expect(c.amount, 700);
      expect(
        [for (final p in c.latest) (p.name, p.amount)],
        [('Linen House', 700)],
      );
    },
  );

  test('a category keeps its orbit, world and colour for six months', () async {
    const ids = [
      'food', 'transport', 'shopping', 'bills', 'health', 'education', //
    ];
    for (var back = 0; back < 6; back++) {
      final m = DateTime(month.year, month.month - back);
      for (final (i, id) in ids.indexed) {
        // Another one leads each month, and one is missing.
        if (i == back) continue;
        await spend(id, 100.0 + ((i + back) % 6) * 900, on(3, m));
      }
    }
    PlanetsScene? scene;
    final slots = <String, int>{}, looks = <String, WorldLook>{};
    for (var back = 0; back < 6; back++) {
      final shown = ledger.read(
        finance,
        DateTime(month.year, month.month - back),
        now: now,
      );
      // Opened on that month, and flown to from the one before.
      if (scene == null) {
        scene = PlanetsScene(shown, still: true);
      } else {
        scene.show(shown);
      }
      for (final s in [PlanetsScene(shown), scene]) {
        expect(s.planets, hasLength(5));
        for (final p in s.planets) {
          final why = '${p.cat.id} $back months ago';
          expect(
            slots.putIfAbsent(p.cat.id, () => p.slot),
            p.slot,
            reason: why,
          );
          expect(looks.putIfAbsent(p.cat.id, () => p.look), p.look);
        }
      }
    }
    expect(slots, hasLength(6));
  });

  test('the worlds of the pictures that were accepted', () {
    expect(
      [
        for (final id in [
          'shopping', 'food', 'bills', 'transport', //
          'health', 'education', 'entertainment', kFeesCategoryId,
        ])
          worldOf(id),
      ],
      [0, 1, 2, 3, 4, 5, 6, 7],
    );
    // Written down, so that a change of the rule is seen here first.
    expect(worldOf('other_expense'), 5);
    expect(worldOf('pets'), 4);
  });

  test('a category only rows still name stays, after the others', () async {
    final id = await finance.addCategory(
      label: 'Pets',
      type: TxType.expense,
      icon: Icons.pets,
      color: const Color(0xFF336699),
    );
    await spend(id, 700, on(4));
    final kept = ledger
        .read(finance, month, now: now)
        .categories
        .firstWhere((c) => c.id == id);
    expect(kept.name, 'Pets');
    expect(kept.color, blockColor(const Color(0xFF336699)));
    setCustomCategories(const []);
    finance.notifyListeners();
    final gone = ledger.read(finance, month, now: now).categories.last;
    expect((gone.id, gone.amount), (id, 700));
  });

  test('the bills are the map\'s, each with a name of its own', () async {
    for (final (name, day, amount) in [
      ('Rent', 24, 9000.0),
      ('Rent', 24, 9000.0),
      ('Water', 18, null),
    ]) {
      await finance.addReminder(
        name: name,
        dayOfMonth: day,
        categoryId: 'bills',
        expectedAmount: amount,
      );
    }
    final safe = computeSafeToSpend(
      finance,
      cap: 1,
      patterns: regularPayments(finance, now),
      hidden: const {},
      now: now,
    )!;
    final bills = everyBillThisMonth(finance, safe.bills, now);
    expect(bills, hasLength(greaterThanOrEqualTo(2)));
    // The same one twice in the list still gets two names.
    final shown = ledger.read(
      finance,
      month,
      now: now,
      bills: [...bills, bills.first],
    );
    expect(shown.bills.map((b) => b.id).toSet(), hasLength(bills.length + 1));
    for (final (i, b) in bills.indexed) {
      final p = shown.bills[i];
      expect(p.name, b.label);
      expect(p.daysLeft, calendarDaysBetween(now, b.due));
      expect(p.amount, b.amount > 0 ? b.amount : null);
      expect(ledger.billsById[p.id], same(b));
    }
    expect((shown.today, shown.day), (20, null));
    // A month that is over has none.
    final past = ledger.read(finance, before, now: now, bills: bills);
    expect(past.bills, isEmpty);
    expect(past.today, isNull);
    expect(ledger.billsById, isEmpty);
  });

  test('a category\'s own budget is its ring', () async {
    await usual();
    final shown = ledger.read(
      finance,
      month,
      now: now,
      budgetOf: (id) => id == 'food' ? 8000 : null,
    );
    expect(
      {
        for (final c in shown.categories)
          if (c.budget != 0) c.id: c.budget,
      },
      {'food': 8000},
    );
  });

  test('worked out again only when the ledger changed', () async {
    await usual();
    final a = ledger.read(finance, month, now: now);
    final b = ledger.read(finance, month, now: now, day: 9);
    expect(a.categories.first.byDay, same(b.categories.first.byDay));
    expect(ledger.read(finance, month, now: now), a);
    await spend('food', 10, on(19));
    expect(ledger.read(finance, month, now: now), isNot(a));
  });

  test('a new day is worked out too, with nothing new in the ledger', () async {
    await spend('food', 300, on(5));
    await spend('food', 700, on(21)); // dated ahead
    ledger.read(finance, month, now: now);
    // The app stayed open for two days.
    final later = ledger.read(finance, month, now: on(22), day: 21);
    expect(
      later.categories.firstWhere((c) => c.id == 'food').at(21),
      finance.expenseInMonthThrough(month, 21),
    );
    expect(later.today, 22);
  });

  test('an alert waiting for review adds nothing', () async {
    finance = await util.ledger([
      util.typed('t1', 300, on(4)),
      util.alert('a1', 450, on(5), pending: true),
    ]);
    final shown = ledger.read(finance, month, now: now);
    expect(shown.categories.fold(0.0, (s, c) => s + c.amount), 300);
    expect([for (final c in shown.categories) ...c.latest].map((p) => p.id), [
      't1',
    ]);
  });
}
