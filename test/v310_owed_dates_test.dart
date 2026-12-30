import 'package:expense_tracker/models/reminder.dart';
import 'package:expense_tracker/models/subscription_cycle.dart';
import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/providers/settings_provider.dart';
import 'package:expense_tracker/screens/dashboard_screen.dart' show BillMarks;
import 'package:expense_tracker/services/big_bills.dart';
import 'package:expense_tracker/services/forward_series.dart';
import 'package:expense_tracker/services/home_widgets_service.dart';
import 'package:expense_tracker/services/recurring_detector.dart';
import 'package:expense_tracker/services/safe_to_spend.dart';
import 'package:expense_tracker/services/subscriptions.dart';
import 'package:expense_tracker/services/upcoming_items.dart';
import 'package:expense_tracker/services/upcoming_monitor.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'upcoming_monitor_test.dart' show FakeNotifications;

/// The date of a spotted payment still owed: after a Paid by hand, after a
/// Paid on the reminder that stands for it, and while it is overdue. Asked of
/// the functions every look, the budget, the widgets and the notes read.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FinanceProvider finance;
  late DateTime now;

  DateTime day(int y, int m, int d) => DateTime(y, m, d);
  String key(DateTime d) =>
      '${d.year}-${'${d.month}'.padLeft(2, '0')}-${'${d.day}'.padLeft(2, '0')}';

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    setCustomCategories(const []);
    setBuiltinOverrides(const {});
    finance = FinanceProvider();
    await finance.load();
  });
  tearDown(() => FinanceProvider.figuresClock = DateTime.now);

  void on(DateTime d) {
    now = DateTime(d.year, d.month, d.day, 11);
    FinanceProvider.figuresClock = () => now;
  }

  Future<void> pay(String shop, double amount, DateTime date) =>
      finance.addTransaction(
        type: TxType.expense,
        categoryId: 'entertainment',
        amount: amount,
        note: '',
        payee: shop,
        date: DateTime(date.year, date.month, date.day, 9),
      );

  /// Four payments 30 days apart, the last on [last].
  Future<void> regular(DateTime last, {double amount = 649}) async {
    for (var i = 3; i >= 0; i--) {
      await pay(
        'Reel House',
        amount,
        day(last.year, last.month, last.day - 30 * i),
      );
    }
  }

  const reel = 'expense|reel house';

  Reminder reminder(
    int dayOfMonth, {
    String? paid,
    String? onDate,
    SubscriptionCycle cycle = SubscriptionCycle.monthly,
    int anchor = 1,
  }) => Reminder(
    id: 'r',
    name: 'Films',
    dayOfMonth: dayOfMonth,
    expectedAmount: 649,
    categoryId: 'entertainment',
    lastPaidMonth: paid,
    onDate: onDate,
    cycle: cycle,
    anchorMonth: anchor,
  );

  List<RecurringHit> patterns() => detectRecurringPatterns(
    finance.countedTransactions,
    now: now,
    pinned: finance.subscriptionPins,
  );

  List<String> budget() => [
    for (final b in computeSafeToSpend(
      finance,
      cap: 1,
      patterns: patterns(),
      hidden: const {},
      now: now,
    )!.bills)
      key(b.due),
  ];

  List<String> ahead([int days = 31]) => [
    for (final d in buildForwardSeries(
      finance,
      patterns: patterns(),
      hidden: const {},
      now: now,
      to: day(now.year, now.month, now.day + days - 1),
    ).days)
      for (final i in d.items) key(i.bill.due),
  ];

  List<String> upcoming() => [
    for (final u in buildUpcomingItems(
      finance,
      hits: patterns(),
      hidden: const {},
      now: now,
    ))
      key(u.due),
  ];

  List<String> dots() => [
    for (final b in heatmapBillsDue(
      finance,
      patterns: patterns(),
      hidden: const {},
      now: now,
    ))
      key(b.due),
  ];

  group('marked paid by hand', () {
    test('its next date stays till its own grace days are over', () async {
      await regular(day(2026, 11, 20));
      await finance.markPatternPaid(reel, day(2026, 12, 20));
      for (var d = day(2026, 12, 20); d.isBefore(day(2027, 2, 10));) {
        on(d);
        final late = d.isAfter(day(2027, 1, 26));
        final inWindow = !d.isBefore(day(2026, 12, 20));
        expect(
          ahead(),
          // The February date comes into the 31 days on 19 January.
          late
              ? isEmpty
              : [
                  if (inWindow) '2027-01-19',
                  if (!d.isBefore(day(2027, 1, 19))) '2027-02-18',
                ],
          reason: key(d),
        );
        expect(
          budget(),
          d.year == 2027 && !late ? ['2027-01-19'] : isEmpty,
          reason: key(d),
        );
        expect(
          upcoming(),
          !d.isBefore(day(2027, 1, 5)) && !late ? ['2027-01-19'] : isEmpty,
          reason: key(d),
        );
        expect(
          dots(),
          d.year == 2027 && !d.isAfter(day(2027, 1, 19))
              ? ['2027-01-19']
              : isEmpty,
          reason: key(d),
        );
        d = day(d.year, d.month, d.day + 1);
      }
    });

    test('its alert coming late makes no second bill and skips none', () async {
      await regular(day(2026, 11, 20));
      await finance.markPatternPaid(reel, day(2026, 12, 20));
      await pay('Reel House', 649, day(2026, 12, 23));
      on(day(2027, 1, 2));
      expect(ahead(), ['2027-01-22']);
      expect(budget(), ['2027-01-22']);
    });

    test('two months marked in turn, then Mark unpaid and Undo', () async {
      await regular(day(2026, 11, 20));
      on(day(2026, 12, 21));
      await finance.markPatternPaid(reel, day(2026, 12, 20));
      on(day(2027, 1, 20));
      final marks = BillMarks(finance, now);
      final due = billsDue(
        finance,
        patterns: patterns(),
        hidden: const {},
        from: day(2027, 1, 13),
        to: day(2027, 1, 31),
        now: now,
      ).single;
      final undo = marks.markPaid(due)!;
      expect(ahead(), ['2027-02-18']);
      await undo.run();
      // The second of the two is still ahead of the 31 days' end.
      expect(ahead(), ['2027-01-19', '2027-02-18']);
      expect(finance.patternPaidThrough(reel), '2026-12-20');
    });

    test('a quarterly and a yearly one keep theirs', () async {
      for (final (cycle, next) in [
        (SubscriptionCycle.quarterly, day(2027, 3, 20)),
        (SubscriptionCycle.yearly, day(2027, 12, 20)),
      ]) {
        SharedPreferences.setMockInitialValues({});
        finance = FinanceProvider();
        await finance.load();
        await pay('Reel House', 649, day(2026, 12 - cycle.months, 20));
        await finance.setSubscriptionPins({reel: cycle});
        await finance.markPatternPaid(reel, day(2026, 12, 20));
        on(day(next.year, next.month, next.day - 5));
        expect(ahead(), [key(next)], reason: cycle.name);
        final plan = buildBigBillsPlan(
          finance,
          patterns: patterns(),
          hidden: const {},
          now: now,
        );
        expect(plan.bills.single.nextDue, next, reason: cycle.name);
        on(day(next.year, next.month, next.day + 8));
        expect(budget(), isEmpty, reason: '${cycle.name} ended');
      }
    });

    test('the widgets say what the app says', () async {
      await regular(day(2026, 11, 20));
      await finance.markPatternPaid(reel, day(2026, 12, 20));
      on(day(2027, 1, 14));
      final settings = SettingsProvider();
      await settings.load();
      final snapshot = buildHomeWidgetSnapshot(
        finance,
        settings,
        now,
        patterns(),
      );
      expect(snapshot['upcoming'] as List, hasLength(1));
      final subs = snapshot['subscriptions'] as Map;
      expect('$subs', contains('Reel House'));
    });
  });

  group('Paid on the reminder that stands for it', () {
    for (final (name, last, dayOfMonth) in [
      ('on the same day', day(2026, 12, 2), 1),
      ('three days before', day(2026, 12, 2), 4),
      ('three days after', day(2026, 12, 5), 1),
      ('over the year\'s end', day(2026, 12, 1), 3),
    ]) {
      test('settles it, $name', () async {
        await regular(last);
        await finance.restoreReminder(reminder(dayOfMonth, paid: '2026-12'));
        for (final d in [
          for (var i = 28; i <= 31; i++) day(2026, 12, i),
          for (var i = 1; i <= 12; i++) day(2027, 1, i),
        ]) {
          on(d);
          final jan = key(day(2027, 1, dayOfMonth));
          final feb = key(day(2027, 2, dayOfMonth));
          final gone = d.isAfter(day(2027, 1, dayOfMonth + 7));
          bool seen(String date) =>
              !DateTime.parse(date).isAfter(day(d.year, d.month, d.day + 30));
          // The reminder says no more of January after its grace days; the
          // payment's own date still does, to the end of its own.
          final own = day(last.year, last.month, last.day + 30);
          final still =
              gone && !d.isAfter(day(own.year, own.month, own.day + 7));
          expect(ahead(), [
            if (!gone) jan,
            if (still) key(own),
            if (seen(feb)) feb,
          ], reason: 'owed on ${key(d)}');

          await finance.markReminderPaid('r', day(2027, 1, dayOfMonth));
          final after = [if (seen(feb)) feb];
          expect(ahead(), after, reason: 'paid on ${key(d)}');
          expect(budget(), isEmpty, reason: 'paid on ${key(d)}');
          expect(upcoming(), isEmpty, reason: 'paid on ${key(d)}');
          await finance.undoReminderPaid(
            'r',
            marked: '2027-01',
            previous: '2026-12',
          );
        }
      });
    }

    test('one made for a single day settles that day alone', () async {
      await regular(day(2026, 12, 2));
      await finance.restoreReminder(
        reminder(1, onDate: '2027-01-01', cycle: SubscriptionCycle.yearly),
      );
      on(day(2027, 1, 1));
      expect(budget(), ['2027-01-01']);
      await finance.markReminderPaid('r', day(2027, 1, 1));
      // The payment itself goes on: its own next date, once.
      expect(ahead(), ['2027-01-31']);
      expect(budget(), ['2027-01-31']);
    });

    test('a reminder made later settles nothing by itself', () async {
      // Made in January: December's date is not its own, and is not paid.
      await regular(day(2026, 12, 1));
      await finance.restoreReminder(
        reminder(31).copyWith(createdOn: '2027-01-02'),
      );
      on(day(2027, 1, 2));
      expect(budget(), ['2026-12-31', '2027-01-31']);
    });
  });

  group('while it is overdue', () {
    test('its next date stays in every list, once', () async {
      await regular(day(2026, 11, 27));
      for (var i = 28; i <= 34; i++) {
        on(day(2026, 12, i));
        expect(ahead(), [
          '2026-12-27',
          if (i >= 28) '2027-01-26',
        ], reason: key(now));
        expect(budget(), [
          '2026-12-27',
          if (now.year == 2027) '2027-01-26',
        ], reason: key(now));
        expect(dots(), [if (now.year == 2027) '2027-01-26'], reason: key(now));
      }
      // Its grace days are over: it has ended, and nothing of it is left.
      on(day(2027, 1, 4));
      expect(ahead(), isEmpty);
      expect(budget(), isEmpty);
      expect(dots(), isEmpty);
    });

    test('the later date cannot be paid before the overdue one', () async {
      await regular(day(2026, 11, 27));
      on(day(2027, 1, 2));
      final bills = computeSafeToSpend(
        finance,
        cap: 1,
        patterns: patterns(),
        hidden: const {},
        now: now,
      )!.bills;
      final marks = BillMarks(finance, now);
      expect(marks.payFirstFor(bills.first), isNull);
      expect(marks.payFirstFor(bills.last), 'Mark 27 Dec 2026 paid first');
      marks.markPaid(bills.first);
      expect(marks.payFirstFor(bills.last), isNull);
      expect(marks.isPaid(bills.last), isFalse);
      expect(budget(), ['2027-01-26']);
    });

    test('one due this month has no second date in it', () async {
      // Predicted for the 1st, 30 days on is the 31st: one payment a month.
      await regular(day(2026, 12, 2));
      on(day(2027, 1, 2));
      expect(budget(), ['2027-01-01']);
    });
  });

  group('day by day over the year\'s end', () {
    List<String> everything(Set<String> hidden) {
      final hits = patterns();
      return [
        for (final b in computeSafeToSpend(
          finance,
          cap: 1,
          patterns: hits,
          hidden: hidden,
          now: now,
        )!.bills)
          'budget ${key(b.due)} ${b.amount}',
        for (final b in heatmapBillsDue(
          finance,
          patterns: hits,
          hidden: hidden,
          now: now,
        ))
          'heatmap ${key(b.due)} ${b.amount}',
        for (final u in buildUpcomingItems(
          finance,
          hits: hits,
          hidden: hidden,
          now: now,
        ))
          'upcoming ${key(u.due)} ${u.amount}',
        for (final d in buildForwardSeries(
          finance,
          patterns: hits,
          hidden: hidden,
          now: now,
          to: day(now.year, now.month, now.day + 30),
        ).days)
          for (final i in d.items) 'ahead ${key(i.bill.due)} ${i.bill.amount}',
      ];
    }

    test('Paid by hand reads as an alert of that day would', () async {
      for (final last in [
        day(2026, 11, 20),
        day(2026, 12, 1),
        day(2027, 1, 28),
      ]) {
        final due = day(last.year, last.month, last.day + 30);
        final read = <String, List<String>>{};
        for (final byHand in [true, false]) {
          SharedPreferences.setMockInitialValues({});
          finance = FinanceProvider();
          await finance.load();
          await regular(last);
          byHand
              ? await finance.markPatternPaid(reel, due)
              : await pay('Reel House', 649, due);
          for (var i = 0; i < 45; i++) {
            on(day(due.year, due.month, due.day + i));
            final said = everything(const {});
            if (byHand) {
              read[key(now)] = said;
            } else {
              expect(said, read[key(now)], reason: key(now));
            }
          }
        }
        expect(read.values.expand((l) => l), isNotEmpty);
      }
    });

    test(
      'a payment with a reminder of its own is the reminder alone',
      () async {
        // Where the reminder stands within 3 days, hiding the payment changes
        // nothing: owed, paid, and with the Paid undone.
        for (var off = -3; off <= 3; off++) {
          SharedPreferences.setMockInitialValues({});
          finance = FinanceProvider();
          await finance.load();
          await regular(day(2026, 12, 6));
          await finance.restoreReminder(reminder(5 + off, paid: '2026-12'));
          for (var i = 0; i < 40; i++) {
            on(day(2026, 12, 10 + i));
            void alone(String when) => expect(
              everything(const {}),
              everything({reel}),
              reason: '$off off, ${key(now)}, $when',
            );
            // Past the reminder's grace days the payment's own go on a little.
            if (!now.isAfter(day(2027, 1, 5 + off + 8))) alone('owed');
            await finance.markReminderPaid('r', day(2027, 1, 5 + off));
            alone('paid');
            await finance.undoReminderPaid(
              'r',
              marked: '2027-01',
              previous: '2026-12',
            );
            if (!now.isAfter(day(2027, 1, 5 + off + 8))) alone('undone');
          }
        }
      },
    );
  });

  test('an overdue reminder and the date after it are not doubled', () async {
    await regular(day(2027, 1, 1));
    // January's came at another amount or by cash: the reminder is unpaid.
    await finance.restoreReminder(reminder(1, paid: '2026-12'));
    on(day(2027, 1, 3));
    expect(ahead(), ['2027-01-01', '2027-02-01']);
    expect(budget(), ['2027-01-01']);
  });

  test('Mark unpaid takes back the latest mark, not every one', () async {
    await regular(day(2026, 11, 20));
    on(day(2027, 1, 20));
    await finance.markPatternPaid(reel, day(2026, 12, 20));
    expect(hitMarkedPaid(finance, patterns().single), isTrue);
    expect(hitMarkBefore(finance, patterns().single), isNull);
    await finance.markPatternPaid(reel, day(2027, 1, 19));
    final hit = owedHits(finance, patterns(), now).single;
    expect(hit.nextDue, day(2027, 2, 18));
    expect(hitMarkedPaid(finance, hit), isTrue);
    expect(hitMarkBefore(finance, hit), '2026-12-20');
  });

  test('savings marked paid by hand go on in the balance ahead', () async {
    await finance.addTransaction(
      type: TxType.expense,
      categoryId: kSavingsTransferCategoryId,
      amount: 5000,
      note: '',
      payee: 'Chit',
      date: DateTime(2026, 11, 20, 9),
    );
    await finance.setSubscriptionPins({
      'transfer|chit': SubscriptionCycle.monthly,
    });
    await finance.markPatternPaid('transfer|chit', day(2026, 12, 20));
    on(day(2027, 1, 5));
    final active = buildSubscriptions(
      finance.countedTransactions,
      now: now,
      pinned: finance.subscriptionPins,
      owed: (hits) => owedHits(finance, hits, now),
    ).active;
    expect(active.single.hit.nextDue, day(2027, 1, 20));
    final series = buildForwardSeries(
      finance,
      patterns: patterns(),
      savings: [for (final i in active) i.hit],
      hidden: const {},
      now: now,
      to: day(2027, 2, 4),
    );
    expect(series.savings, 5000);
    expect(series.last.balance, -5000);
  });

  test('the notes follow: none for a paid date, one for the next', () async {
    final settings = SettingsProvider();
    await settings.load();
    final notes = FakeNotifications();
    final monitor = UpcomingMonitor(notifications: notes);
    await regular(day(2026, 11, 20));
    on(day(2026, 12, 19));
    await monitor.check(finance, settings, now: now);
    expect(notes.shown.single.$3, contains('20 Dec 2026'));
    await finance.markPatternPaid(reel, day(2026, 12, 20));
    await monitor.check(finance, settings, now: now);
    on(day(2027, 1, 10));
    await monitor.check(finance, settings, now: now);
    expect(notes.shown, hasLength(1));
    on(day(2027, 1, 18));
    await monitor.check(finance, settings, now: now);
    expect(notes.shown, hasLength(2));
    expect(notes.shown.last.$3, contains('19 Jan 2027'));
  });

  /// Leaves an alert of the payment dated [date] in review.
  Future<void> alert(DateTime date) async {
    final mark = finance.patternPaidThrough(reel);
    final waiting = Tx(
      id: 'w',
      type: TxType.expense,
      categoryId: 'entertainment',
      amount: 649,
      note: '',
      payee: 'Reel House',
      date: DateTime(date.year, date.month, date.day, 9),
      pending: true,
      source: TxSource.manual,
    );
    final data = finance.exportData();
    (data['transactions'] as List).add(waiting.toJson());
    SharedPreferences.setMockInitialValues({});
    finance = FinanceProvider();
    await finance.load();
    await finance.importData(data, replace: true);
    expect(finance.patternPaidThrough(reel), mark);
    expect(finance.pendingTransactions, hasLength(1));
  }

  test('an alert waiting for review pays the date it is for', () async {
    await regular(day(2026, 11, 20));
    await finance.markPatternPaid(reel, day(2026, 12, 20));
    await alert(day(2026, 12, 22));
    on(day(2027, 1, 10));
    // December's, marked by hand, not January's too.
    expect(ahead(), ['2027-01-19']);
    expect(budget(), ['2027-01-19']);
  });

  test('one waiting since last month leaves this month\'s date', () async {
    await regular(day(2026, 11, 27));
    await alert(day(2026, 12, 28));
    on(day(2026, 12, 30));
    expect(ahead(), ['2027-01-26']);
    on(day(2027, 1, 2));
    expect(ahead(), ['2027-01-26']);
    expect(budget(), ['2027-01-26']);
    expect(dots(), ['2027-01-26']);
  });

  test('one of this month is this month\'s payment', () async {
    await regular(day(2026, 11, 27));
    await alert(day(2027, 1, 2));
    on(day(2027, 1, 2));
    expect(budget(), isEmpty);
  });

  group('two shops with one price', () {
    Future<void> four(String shop, DateTime last) async {
      for (var i = 3; i >= 0; i--) {
        await pay(shop, 649, day(last.year, last.month, last.day - 30 * i));
      }
    }

    Reminder also(int dayOfMonth, String paid) => Reminder(
      id: 'r2',
      name: 'Songs',
      dayOfMonth: dayOfMonth,
      expectedAmount: 649,
      categoryId: 'entertainment',
      lastPaidMonth: paid,
    );

    /// Every list, each asked twice over: hits already moved stay.
    void owes(List<String> dates, String when) {
      expect(ahead(9), dates, reason: 'ahead, $when');
      expect(budget(), dates, reason: 'budget, $when');
      expect(upcoming().where((d) => d.compareTo('2027-01-13') < 0), dates);
      final once = owedHits(finance, patterns(), now);
      final twice = owedHits(finance, once, now);
      expect(
        [for (final h in twice) (h.key, h.nextDue)],
        [for (final h in once) (h.key, h.nextDue)],
        reason: 'twice, $when',
      );
    }

    test('the alert of one pays the reminder, the other is still owed, and '
        'told', () async {
      await four('Reel House', day(2026, 12, 5));
      await four('Tunes', day(2026, 12, 6));
      await finance.restoreReminder(reminder(5, paid: '2026-12'));
      on(day(2027, 1, 4));
      await pay('Reel House', 649, day(2027, 1, 4));
      expect(finance.reminders.single.lastPaidMonth, '2027-01');
      final settings = SettingsProvider();
      await settings.load();
      final notes = FakeNotifications();
      final monitor = UpcomingMonitor(notifications: notes);
      for (var d = 4; d <= 12; d++) {
        on(day(2027, 1, d));
        owes(['2027-01-05'], '$d January');
        await monitor.check(finance, settings, now: now);
      }
      expect('${notes.shown}', contains('Tunes'));
    });

    test('Paid by hand on one reminder hides neither; on both, both', () async {
      await four('Reel House', day(2026, 12, 5));
      await four('Tunes', day(2026, 12, 6));
      await finance.restoreReminder(reminder(5, paid: '2027-01'));
      on(day(2027, 1, 4));
      owes(['2027-01-04', '2027-01-05'], 'one paid');
      await finance.restoreReminder(also(6, '2027-01'));
      owes([], 'both paid');
    });

    test('one far from the date does not keep it owed', () async {
      await four('Reel House', day(2026, 12, 5));
      await four('Tunes', day(2026, 12, 20));
      await finance.restoreReminder(reminder(5, paid: '2027-01'));
      on(day(2027, 1, 4));
      expect(ahead(9), isEmpty);
      expect(budget(), ['2027-01-19']);
    });
  });
}
