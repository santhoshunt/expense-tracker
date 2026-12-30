import 'dart:convert';
import 'dart:math';

import 'package:expense_tracker/look/every_bill.dart';
import 'package:expense_tracker/models/account.dart';
import 'package:expense_tracker/models/emi_plan.dart';
import 'package:expense_tracker/models/reminder.dart';
import 'package:expense_tracker/models/subscription_cycle.dart';
import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/screens/dashboard_screen.dart' show BillMarks;
import 'package:expense_tracker/services/safe_to_spend.dart';
import 'package:expense_tracker/services/upcoming_items.dart';
import 'package:expense_tracker/utils/dates.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The bills due of v3.1.0: up to the month's end or a week ahead, whichever
/// is later, each bill once. Checked by hand on the days that are hard, and
/// against a plain day-by-day model over many made-up ledgers.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDown(() => FinanceProvider.figuresClock = DateTime.now);

  late FinanceProvider finance;
  late DateTime now;

  DateTime day(int y, int m, int d) => DateTime(y, m, d);
  String key(DateTime d) =>
      '${d.year}-${'${d.month}'.padLeft(2, '0')}-${'${d.day}'.padLeft(2, '0')}';
  String month(DateTime d) => key(d).substring(0, 7);

  Future<void> start(DateTime at, {List<Tx> rows = const []}) async {
    now = DateTime(at.year, at.month, at.day, 11, 20);
    FinanceProvider.figuresClock = () => now;
    SharedPreferences.setMockInitialValues({
      if (rows.isNotEmpty)
        'transactions_v1': jsonEncode([for (final t in rows) t.toJson()]),
    });
    finance = FinanceProvider();
    await finance.load();
  }

  List<DueBill> due({DateTime? till, Set<String> hidden = const {}}) =>
      everyBillDue(
        finance,
        patterns: regularPayments(finance, now),
        hidden: hidden,
        now: now,
        till: till,
      );

  /// "2027-01-02 Kestrel bill 4000", in a fixed order.
  List<String> said(Iterable<DueBill> bills) => [
    for (final b in bills)
      '${key(b.due)} ${b.label} ${b.amount.toStringAsFixed(2)}',
  ]..sort();

  Future<String> card(
    String name,
    double owes, {
    int? dueDay,
    int? statementDay,
    String? paidMonth,
  }) async {
    final id = await finance.addAccount(
      name: name,
      type: AccountType.creditCard,
      creditLimit: 500000,
    );
    await finance.setManualBalance(id, owes);
    await finance.setCardCycle(id, statementDay: statementDay, dueDay: dueDay);
    if (paidMonth != null) await finance.setCardBillPaidMonth(id, paidMonth);
    return id;
  }

  Future<Reminder> remind(
    String name, {
    required int dayOfMonth,
    double? amount = 700,
    String category = 'bills',
    SubscriptionCycle cycle = SubscriptionCycle.monthly,
    int anchor = 1,
    String? paidMonth,
    bool autoAdd = false,
    String? onDate,
  }) async {
    final r = Reminder(
      id: 'rem-$name',
      name: name,
      dayOfMonth: dayOfMonth,
      expectedAmount: amount,
      categoryId: category,
      cycle: cycle,
      anchorMonth: anchor,
      lastPaidMonth: paidMonth,
      autoAdd: autoAdd,
      autoSince: autoAdd ? '2020-01-01' : null,
      onDate: onDate,
    );
    await finance.restoreReminder(r);
    return r;
  }

  /// Four payments [gap] days apart, the last on [last]: the app expects the
  /// next one [gap] days later.
  Future<void> regular(
    String shop,
    double amount,
    DateTime last, {
    int gap = 30,
  }) async {
    for (var i = 3; i >= 0; i--) {
      await finance.addTransaction(
        type: TxType.expense,
        categoryId: 'entertainment',
        amount: amount,
        note: '',
        payee: shop,
        date: DateTime(last.year, last.month, last.day - gap * i, 9),
      );
    }
  }

  EmiPlan plan(
    String label,
    DateTime first, {
    double principal = 12000,
    int months = 12,
    double rate = 0,
    double fee = 0,
  }) => EmiPlan(
    id: 'emi-$label',
    label: label,
    principal: principal,
    months: months,
    ratePct: rate,
    fee: fee,
    firstBill: first,
    setupDay: day(2020, 1, 1),
    chargedThrough: DateTime(now.year, now.month, now.day),
  );

  test('it looks to the month\'s end, or a week ahead when that is later', () {
    for (final (at, end) in [
      (day(2026, 12, 1), day(2026, 12, 31)),
      (day(2026, 12, 24), day(2026, 12, 31)),
      (day(2026, 12, 25), day(2027, 1, 1)),
      (day(2026, 12, 31), day(2027, 1, 7)),
      (day(2028, 2, 22), day(2028, 2, 29)),
      (day(2028, 2, 23), day(2028, 3, 1)),
      (day(2027, 2, 28), day(2027, 3, 7)),
    ]) {
      expect(billsDueEnd(at.add(const Duration(hours: 23))), end);
    }
  });

  test('on 30 December the cards due on 2 and 5 January are due', () async {
    await start(day(2026, 12, 30));
    await card('Kestrel', 13854, dueDay: 2, statementDay: 24);
    await card('Merlin', 31250, dueDay: 5, statementDay: 20);
    await card('Osprey', 7800, dueDay: 21, statementDay: 3);
    await remind('Loan', dayOfMonth: 5, amount: 14250, paidMonth: '2026-12');
    await remind('Later', dayOfMonth: 7, amount: 90, paidMonth: '2026-12');
    expect(said(due()), [
      '2027-01-02 Kestrel bill 13854.00',
      '2027-01-05 Loan 14250.00',
      '2027-01-05 Merlin bill 31250.00',
    ]);
  });

  test('Paid on a bill of next month takes that one away, and its Undo '
      'brings it back', () async {
    await start(day(2026, 12, 30));
    await card('Kestrel', 13854, dueDay: 2, statementDay: 24);
    await remind('Loan', dayOfMonth: 5, amount: 14250, paidMonth: '2026-12');
    await regular('Reel House', 649, day(2026, 12, 4));
    final before = said(due());
    expect(before, hasLength(3));
    for (final b in due()) {
      final undo = BillMarks(finance, now).markPaid(b)!;
      expect(undo.current(), isTrue);
      expect(said(due()), [
        for (final line in before)
          if (!line.contains(b.label)) line,
      ]);
      await undo.run();
      expect(said(due()), before);
    }
    expect(finance.accounts.first.billPaidMonth, isNull);
    expect(finance.reminders.single.lastPaidMonth, '2026-12');
  });

  test(
    'a reminder about a card due in the week is that card\'s bill',
    () async {
      await start(day(2026, 12, 30));
      await card('Kestrel', 4000, dueDay: 2, statementDay: 20);
      await remind(
        'Kestrel card payment',
        dayOfMonth: 1,
        amount: 4000,
        paidMonth: '2026-12',
      );
      expect(said(due()), ['2027-01-02 Kestrel bill 4000.00']);
    },
  );

  test(
    'a reminder in the week stays, though its card is due just after',
    () async {
      await start(day(2026, 12, 30));
      await card('Kestrel', 4000, dueDay: 8, statementDay: 20);
      await remind(
        'Kestrel card payment',
        dayOfMonth: 6,
        amount: 4000,
        paidMonth: '2026-12',
      );
      expect(said(due()), ['2027-01-06 Kestrel card payment 4000.00']);
      // And over the whole 31 days it is the card's bill, once.
      final heard = <String>[];
      final all = everyBillDue(
        finance,
        patterns: const [],
        hidden: const {},
        now: now,
        till: day(2027, 1, 29),
        onCardsOwn: (b, card) => heard.add('${key(b.due)} ${b.label}'),
      );
      expect(said(all), ['2027-01-08 Kestrel bill 4000.00']);
      expect(heard, ['2027-01-06 Kestrel card payment']);
    },
  );

  test('an EMI is due whole on its day, and its card\'s bill leaves it out '
      'until then', () async {
    await start(day(2026, 12, 20));
    final id = await card('Kestrel', 16000, dueDay: 27);
    await finance.saveEmiPlan(
      id,
      plan('Phone', day(2026, 12, 24), months: 12, principal: 12000),
    );
    expect(said(due()), [
      '2026-12-24 Phone EMI · Kestrel 1000.00',
      '2026-12-27 Kestrel bill 4000.00',
    ]);
    // On its day the card owes it, and it is no line of its own.
    now = DateTime(2026, 12, 24, 11);
    expect(said(due()), ['2026-12-27 Kestrel bill 5000.00']);
  });

  test('an EMI of next month\'s first week is due over the new year', () async {
    await start(day(2026, 12, 28));
    final id = await card('Kestrel', 12000, dueDay: 20, statementDay: 2);
    await finance.saveEmiPlan(id, plan('Phone', day(2027, 1, 2)));
    expect(said(due()), ['2027-01-02 Phone EMI · Kestrel 1000.00']);
  });

  test(
    'an EMI on a card whose outstanding is not known is still due',
    () async {
      await start(day(2026, 12, 20));
      final id = await finance.addAccount(
        name: 'Kestrel',
        type: AccountType.creditCard,
      );
      await finance.saveEmiPlan(id, plan('Phone', day(2026, 12, 24)));
      expect(said(due()), ['2026-12-24 Phone EMI · Kestrel 1000.00']);
    },
  );

  test('charges the app has still to record stand until they are', () async {
    await start(day(2026, 12, 24));
    final id = await card('Kestrel', 12000);
    await finance.saveEmiPlan(
      id,
      EmiPlan(
        id: 'emi-1',
        label: 'Phone',
        principal: 12000,
        months: 12,
        ratePct: 12,
        firstBill: day(2026, 12, 23),
        setupDay: day(2026, 12, 1),
      ),
    );
    final only = due().single;
    expect(only.due, day(2026, 12, 23));
    // Interest 120 and its GST: the instalment itself is on the card already.
    expect(only.amount, 141.6);
  });

  test('the monthly budget still counts this month\'s bills alone', () async {
    await start(day(2026, 12, 30));
    await remind('Loan', dayOfMonth: 5, amount: 14250, paidMonth: '2026-12');
    await remind('Help', dayOfMonth: 31, amount: 4500);
    final safe = computeSafeToSpend(
      finance,
      cap: 90000,
      patterns: const [],
      hidden: const {},
      now: now,
    )!;
    expect(safe.billsDue, 4500);
    expect(said(due()), [
      '2026-12-31 Help 4500.00',
      '2027-01-05 Loan 14250.00',
    ]);
  });

  test(
    'a reminder about a payment the app spots is one bill with it',
    () async {
      await start(day(2026, 12, 30));
      await regular('Reel House', 649, day(2026, 12, 3));
      expect(said(due()), ['2027-01-02 Reel House 649.00']);
      await remind(
        'Films',
        dayOfMonth: 1,
        amount: 649,
        category: 'entertainment',
        paidMonth: '2026-12',
      );
      expect(said(due()), ['2027-01-01 Films 649.00']);
    },
  );

  test('one payment waiting for review pays one bill, never two', () async {
    // It can be January's of the first or December's of the second.
    final waiting = Tx(
      id: 'p1',
      type: TxType.expense,
      categoryId: 'bills',
      amount: 500,
      note: '',
      date: day(2026, 12, 29),
      pending: true,
      source: TxSource.sms,
    );
    for (final rows in [
      <Tx>[],
      [waiting],
    ]) {
      await start(day(2026, 12, 30), rows: rows);
      expect(finance.pendingTransactions, hasLength(rows.length));
      await remind('One', dayOfMonth: 2, amount: 500, paidMonth: '2026-12');
      await remind('Two', dayOfMonth: 28, amount: 500);
      expect(due(), hasLength(2 - rows.length));
    }
  });

  /// Puts alerts of [rows] in review, as an import leaves them.
  Future<void> putInReview(
    List<({String shop, double amount, DateTime date})> rows,
  ) async {
    final data = finance.exportData();
    (data['transactions'] as List).addAll(<Map<String, dynamic>>[
      for (final (i, r) in rows.indexed)
        Tx(
          id: 'waiting$i',
          type: TxType.expense,
          categoryId: 'entertainment',
          amount: r.amount,
          note: '',
          payee: r.shop,
          date: DateTime(r.date.year, r.date.month, r.date.day, 9),
          pending: true,
          source: TxSource.manual,
        ).toJson(),
    ]);
    SharedPreferences.setMockInitialValues({});
    finance = FinanceProvider();
    await finance.load();
    await finance.importData(data, replace: true);
    expect(finance.pendingTransactions, hasLength(rows.length));
  }

  // ---- The model ----

  test(
    'over many ledgers and days it says what a plain calendar says',
    () async {
      final random = Random(
        const int.fromEnvironment('seed', defaultValue: 1230),
      );
      int pick(int n) => random.nextInt(n);
      bool often(int percent) => pick(100) < percent;
      var bills = 0, crossed = 0, paidNext = 0, cards = 0, emis = 0;
      var twins = 0, alerts = 0;

      for (
        var round = 0;
        round < const int.fromEnvironment('rounds', defaultValue: 600);
        round++
      ) {
        // Half of the days in the last week of a month, a third of all in
        // December or February.
        final year = 2026 + pick(3);
        final m = often(35) ? (often(50) ? 12 : 2) : 1 + pick(12);
        final days = DateTime(year, m + 1, 0).day;
        final d = often(50) ? days - pick(8) : 1 + pick(days);
        await start(day(year, m, d));
        final today = day(year, m, d);
        final week = day(year, m, d + 7);
        final end = week.isAfter(day(year, m, days))
            ? week
            : day(year, m, days);
        final window = [
          for (var i = -7; !day(year, m, d + i).isAfter(end); i++)
            day(year, m, d + i),
        ];
        int last(DateTime x) => DateTime(x.year, x.month + 1, 0).day;
        bool falls(DateTime x, int dayOfMonth) =>
            x.day == min(dayOfMonth, last(x));
        String? paid() => switch (pick(4)) {
          0 => month(today),
          1 => month(DateTime(year, m - 1)),
          2 => month(DateTime(year, m + 1)),
          _ => null,
        };
        final reasons = <String>[];
        final waiting = <({String shop, double amount, DateTime date})>[];

        /// The bills as a person with a calendar would list them.
        final model = <String, List<String> Function()>{};

        // Cards: the amount owed is what is not EMI.
        final cardDue = <String, DateTime? Function()>{};
        for (var c = 0, n = pick(4); c < n; c++) {
          final name = 'Card$c';
          final owes = often(15) ? 0.0 : 1000.0 * (c + 1) + round;
          final dueDay = often(90) ? 1 + pick(31) : null;
          final statement = dueDay != null && often(75) ? 1 + pick(31) : null;
          final plans = [
            for (var p = 0, n = pick(3); p < n; p++)
              plan(
                'Plan$c$p',
                day(year, m - pick(6), 1 + pick(28)),
                principal: 6000.0 + 1200 * p + 60 * round,
                months: 6 + pick(12),
                rate: often(50) ? 0 : 12,
                fee: often(50) ? 0 : 199,
              ),
          ];
          final held = plans.fold(
            0.0,
            (s, p) => s + (p.isActive(now) ? p.unbilled(now) : 0),
          );
          final id = await card(
            name,
            owes + held,
            dueDay: dueDay,
            statementDay: statement,
            paidMonth: paid(),
          );
          for (final p in plans) {
            await finance.saveEmiPlan(id, p);
            // Its bills by hand: every month on the first one's day.
            final r = p.ratePct / 1200;
            final emi = r == 0
                ? p.principal / p.months
                : p.principal *
                      r *
                      pow(1 + r, p.months) /
                      (pow(1 + r, p.months) - 1);
            model['${p.id} emi'] = () {
              final out = <String>[];
              var left = p.principal;
              for (var k = 0; k < p.months; k++) {
                final on = DateTime(p.firstBill.year, p.firstBill.month + k);
                final date = day(
                  on.year,
                  on.month,
                  min(p.firstBill.day, last(on)),
                );
                final interest = left * r;
                final part = k == p.months - 1 ? left : emi - interest;
                final whole = part + (interest + (k == 0 ? p.fee : 0)) * 1.18;
                left -= part;
                if (date.isAfter(today) && !date.isAfter(end)) {
                  out.add(
                    '${key(date)} ${p.label} EMI · $name '
                    '${whole.toStringAsFixed(2)}',
                  );
                }
              }
              return out;
            };
          }
          // The first due date from a week ago on that is not paid; listed
          // once its statement is out.
          cardDue[name] = () {
            if (dueDay == null || owes == 0) return null;
            final through = finance.accountById(id)!.billPaidMonth ?? '';
            for (final x in window) {
              if (!falls(x, dueDay) || through.compareTo(month(x)) >= 0) {
                continue;
              }
              if (statement == null) return x;
              var out = day(x.year, x.month, x.day - 1);
              while (!falls(out, statement)) {
                out = day(out.year, out.month, out.day - 1);
              }
              return out.isAfter(today) ? null : x;
            }
            return null;
          };
          model['$name bill'] = () => [
            if (cardDue[name]!() case final x?)
              '${key(x)} $name bill ${owes.toStringAsFixed(2)}',
          ];
          // A reminder of the user's own about that card's bill.
          if (dueDay != null && dueDay < 25 && often(50)) {
            final off = pick(4);
            final about = await remind(
              '$name card payment',
              dayOfMonth: dueDay + off,
              amount: often(70) ? 77.0 + c : null,
              category: often(50) ? 'bills' : kCardBillCategoryId,
              paidMonth: paid(),
            );
            model['$name reminder'] = () {
              final r = finance.reminders.firstWhere((x) => x.id == about.id);
              final through = finance.accountById(id)!.billPaidMonth ?? '';
              final listed = cardDue[name]!();
              return [
                for (final x in window)
                  if (falls(x, dueDay + off) &&
                      (r.lastPaidMonth ?? '').compareTo(month(x)) < 0)
                    if (day(x.year, x.month, dueDay) case final own
                        when own != listed &&
                            through.compareTo(month(own)) < 0 &&
                            !(listed != null &&
                                listed.isBefore(today) &&
                                x.isAfter(listed)))
                      '${key(x)} $name card payment '
                          '${(r.expectedAmount ?? 0).toStringAsFixed(2)}',
              ];
            };
          }
        }

        // Reminders of every rhythm; some with no amount, some to move money,
        // some income, which is no bill.
        for (var i = 0, n = pick(8); i < n; i++) {
          final cycle = SubscriptionCycle.values[pick(4)];
          final on = 1 + pick(31), anchor = 1 + pick(12);
          final once = often(20) ? day(year, m, d - 9 + pick(30)) : null;
          final amount = often(20)
              ? null
              : 100.0 * (i + 1) + 0.25 * (round % 4);
          final category = [
            'bills',
            'health',
            kSavingsTransferCategoryId,
            'salary',
            kCardBillCategoryId,
          ][pick(5)];
          final own = await remind(
            'Reminder$i',
            dayOfMonth: once?.day ?? on,
            amount: amount,
            category: category,
            cycle: once == null ? cycle : SubscriptionCycle.yearly,
            anchor: once?.month ?? anchor,
            paidMonth: paid(),
            autoAdd: amount != null && often(15),
            onDate: once == null ? null : key(once),
          );
          if (category == 'salary') continue;
          model[own.id] = () {
            final r = finance.reminders.firstWhere((x) => x.id == own.id);
            return [
              for (final x in window)
                if (once != null
                    ? x == once
                    : falls(x, on) && (x.month - anchor) % cycle.months == 0)
                  if ((r.lastPaidMonth ?? '').compareTo(month(x)) < 0)
                    '${key(x)} ${r.name} ${(amount ?? 0).toStringAsFixed(2)}',
            ];
          };
        }

        // An alert the app has not been told about yet, one a ledger at most.
        final alert = often(30) ? pick(5) : 9;

        // Payments the app spots: the next one 30 days after the last.
        for (var i = 0, n = pick(4); i < n; i++) {
          final next = day(year, m, d - 7 + pick(42));
          final shop = 'Shop ${'abcd'[i]}';
          final amount = 11.0 * (i + 3);
          final latest = day(next.year, next.month, next.day - 30);
          // Not seen yet.
          if (latest.isAfter(today)) continue;
          await regular(shop, amount, latest);
          final id = 'expense|${shop.toLowerCase()}';
          if (often(25)) await finance.markPatternPaid(id, next);
          // An alert of it waiting for review, since its last payment.
          final since = calendarDaysBetween(latest, today);
          final waits = i == alert && since > 0;
          final came = day(
            latest.year,
            latest.month,
            latest.day + 1 + pick(max(1, since)),
          );
          if (waits) waiting.add((shop: shop, amount: amount, date: came));
          // A reminder of the user's own for it, on its day or some days off.
          final off = pick(13) - 6;
          final nearby = day(next.year, next.month, next.day + off);
          final twin = nearby.day <= 28 && often(45)
              ? await remind(
                  'Own $shop',
                  dayOfMonth: nearby.day,
                  amount: amount,
                  category: 'entertainment',
                  paidMonth: paid(),
                )
              : null;
          if (twin != null) twins++;
          String? through() => finance.patternPaidThrough(id);
          String? told() => twin == null
              ? null
              : finance.reminders
                    .firstWhere((x) => x.id == twin.id)
                    .lastPaidMonth;
          DateTime month30(DateTime x) => day(x.year, x.month, x.day + 30);
          // The reminder's date for a payment due on [x], when it has one.
          DateTime? standing(DateTime x) {
            if (twin == null) return null;
            for (var k = -3; k <= 3; k++) {
              final o = day(x.year, x.month, x.day + k);
              if (falls(o, twin.dayOfMonth)) return o;
            }
            return null;
          }

          bool owed(DateTime o) =>
              (told() ?? '').compareTo(month(o)) < 0 &&
              !o.isBefore(window.first);
          if (twin != null) {
            model['${twin.id} own'] = () {
              // The alert pays the first of its dates that it can.
              var spent = !waits;
              return [
                for (final x in window)
                  if (falls(x, twin.dayOfMonth) && owed(x))
                    if (!spent &&
                        !x.isBefore(day(came.year, came.month, came.day - 7)) &&
                        !x.isAfter(day(came.year, came.month, came.day + 15)))
                      ...() {
                        spent = true;
                        return const <String>[];
                      }()
                    else
                      '${key(x)} Own $shop ${amount.toStringAsFixed(2)}',
              ];
            };
          }
          model[id] = () {
            // Its first date nobody has paid.
            var first = next;
            for (;;) {
              final o = standing(first);
              if (o != null && (told() ?? '').compareTo(month(o)) >= 0) {
                // The reminder is the bill from here on, on its own dates.
                return const [];
              }
              if (o != null && owed(o)) return const [];
              if ((through() ?? '').compareTo(key(first)) < 0) break;
              first = month30(first);
            }
            if (first.isBefore(window.first)) return const [];
            final paidByAlert =
                waits &&
                (first == next ||
                    !first.isAfter(day(came.year, came.month, came.day + 15)));
            // One payment a month: this one, or the alert that paid it.
            final inMonth =
                month(first) == month(today) ||
                paidByAlert && month(came) == month(today);
            final out = <String>[];
            for (var x = first; !x.isAfter(end); x = month30(x)) {
              if (x != first && standing(x) != null) break;
              final again = x != first && month(x) == month(today);
              if (!(x == first && paidByAlert) && !(again && inMonth)) {
                out.add('${key(x)} $shop ${amount.toStringAsFixed(2)}');
              }
              if (standing(x) != null) break;
            }
            return out;
          };
        }
        if (waiting.isNotEmpty) {
          await putInReview(waiting);
          alerts++;
        }

        List<String> expected() =>
            [for (final f in model.values) ...f()]..sort();
        void same(String when) {
          reasons
            ..clear()
            ..add('round $round, ${key(today)}, $when');
          expect(said(due()), expected(), reason: reasons.join());

          // The others that list spotted payments, each over its own days.
          final hits = regularPayments(finance, now);
          final spotted = {
            for (final MapEntry(key: id, value: lines) in model.entries)
              if (id.startsWith('expense|')) id: lines(),
          };
          DateTime dated(String line) => DateTime.parse(line.substring(0, 10));
          List<String> between(DateTime from, DateTime to) => [
            for (final line in spotted.values.expand((l) => l))
              if (!dated(line).isBefore(from) && !dated(line).isAfter(to)) line,
          ]..sort();
          List<String> own(Iterable<DueBill> all) =>
              said(all.where((b) => b.patternKey != null));
          final monthEnd = day(year, m, days);
          expect(
            own(
              computeSafeToSpend(
                finance,
                cap: 1,
                patterns: hits,
                hidden: const {},
                now: now,
              )!.bills,
            ),
            between(window.first, monthEnd),
            reason: 'budget, ${reasons.join()}',
          );
          expect(
            own(
              heatmapBillsDue(
                finance,
                patterns: hits,
                hidden: const {},
                now: now,
              ),
            ),
            between(today, monthEnd),
            reason: 'heatmap, ${reasons.join()}',
          );
          // Upcoming has a payment's first date alone, 14 days ahead. One
          // with an alert waiting it lists all the same.
          bool alerted(String? id) =>
              waiting.any((w) => id == 'expense|${w.shop.toLowerCase()}');
          expect(
            [
              for (final u in buildUpcomingItems(
                finance,
                hits: hits,
                hidden: const {},
                now: now,
              ))
                if (u.hideKey != null &&
                    !alerted(u.hideKey) &&
                    !u.due.isAfter(end))
                  '${key(u.due)} ${u.label} ${u.amount!.toStringAsFixed(2)}',
            ]..sort(),
            [
              for (final MapEntry(key: id, value: lines) in spotted.entries)
                if (!alerted(id) &&
                    lines.isNotEmpty &&
                    !dated(lines.first).isAfter(day(year, m, d + 14)))
                  lines.first,
            ]..sort(),
            reason: 'upcoming, ${reasons.join()}',
          );
        }

        same('as it is');
        final all = due();
        bills += all.length;
        cards += all.where((b) => b.cardId != null).length;
        emis += all.where((b) => b.emiPlanId != null).length;
        crossed += all.where((b) => b.due.month != today.month).length;
        // Soonest first, and every one named apart.
        for (var i = 1; i < all.length; i++) {
          expect(all[i].due.isBefore(all[i - 1].due), isFalse);
        }
        expect({
          for (final b in all) '${b.label} ${b.due}',
        }, hasLength(all.length));

        // Paid on any of them, and Undo.
        final marks = BillMarks(finance, now);
        for (final b in all) {
          if (b.emiPlanId != null ||
              (marks.reminderOf(b)?.autoAdd ?? false) ||
              marks.payFirstFor(b) != null) {
            continue;
          }
          final before = said(due());
          final undo = marks.markPaid(b)!;
          same('${b.label} of ${key(b.due)} paid');
          expect(marks.isPaid(b), isTrue);
          expect(
            said(due()),
            isNot(contains(said([b]).single)),
            reason: reasons.join(),
          );
          if (b.due.isAfter(today) && b.due.month != today.month) paidNext++;
          await undo.run();
          same('${b.label} undone');
          expect(said(due()), before);
        }
      }
      // The run did meet what it is for.
      printOnFailure('$bills $crossed $paidNext $cards $emis');
      expect(bills, greaterThan(1000));
      expect(crossed, greaterThan(200));
      expect(paidNext, greaterThan(100));
      expect(cards, greaterThan(150));
      expect(emis, greaterThan(200));
      expect(twins, greaterThan(100));
      expect(alerts, greaterThan(50));
    },
    timeout: const Timeout(Duration(minutes: 5)),
  );
}
