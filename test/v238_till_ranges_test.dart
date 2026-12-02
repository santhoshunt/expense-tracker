// v2.3.8: every date range the app shows reads "till", not "to".
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:expense_tracker/services/spend_comparison.dart';
import 'package:expense_tracker/services/weekly_digest.dart';
import 'package:expense_tracker/utils/format.dart';
import 'package:expense_tracker/widgets/monthly_recap_card.dart';

void main() {
  group('fmtDayRange', () {
    // A fixed clock, so the year rule does not move with the real date.
    final now = DateTime(2026, 12, 1);
    String range(DateTime a, DateTime b) =>
        fmtDayRange(DateTimeRange(start: a, end: b), now);

    void expectTill(String got, String want) {
      expect(got, want);
      expect(got, contains(' till '));
      expect(got, isNot(contains(' to ')));
    }

    test('inside one month', () {
      expectTill(
        range(DateTime(2026, 12, 12), DateTime(2026, 12, 18)),
        '12 till 18 Dec',
      );
    });

    test('across a month end', () {
      expectTill(
        range(DateTime(2026, 11, 28), DateTime(2026, 12, 3)),
        '28 Nov till 3 Dec',
      );
    });

    test('across a year end', () {
      expectTill(
        range(DateTime(2026, 12, 28), DateTime(2027, 1, 3)),
        '28 Dec 2026 till 3 Jan 2027',
      );
    });

    test('a single day names one date', () {
      final got = range(DateTime(2026, 12, 5), DateTime(2026, 12, 5));
      expect(got, '5 Dec');
      expect(got, isNot(contains(' to ')));
      expect(got, isNot(contains(' till ')));
    });

    test('an end in another year adds the year', () {
      expectTill(
        range(DateTime(2027, 2, 10), DateTime(2027, 2, 14)),
        '10 till 14 Feb 2027',
      );
      expectTill(
        range(DateTime(2027, 1, 30), DateTime(2027, 2, 2)),
        '30 Jan till 2 Feb 2027',
      );
    });
  });

  test('weekRangeLabel reads till, with and without weekdays', () {
    final labels = {
      weekRangeLabel(DateTime(2026, 10, 12)): '12 till 18 Oct',
      weekRangeLabel(DateTime(2026, 9, 28)): '28 Sep till 4 Oct',
      weekRangeLabel(DateTime(2026, 10, 12), withWeekday: true):
          'Mon 12 till Sun 18 Oct',
      weekRangeLabel(DateTime(2026, 9, 28), withWeekday: true):
          'Mon 28 Sep till Sun 4 Oct',
    };
    labels.forEach((got, want) {
      expect(got, want);
      expect(got, isNot(contains(' to ')));
    });
  });

  testWidgets("the pace card's range line reads till", (tester) async {
    SpendCompare compare(double actual, double reference) => SpendCompare(
      actual: actual,
      reference: reference,
      referenceFull: reference,
      state: CompareState.ok,
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: MonthPaceCard(
              comparison: MonthComparison(
                month: DateTime(2026, 9),
                previousMonth: DateTime(2026, 8),
                throughDay: 17,
                partial: true,
                usualMonths: 6,
                vsPrevious: compare(1400, 1000),
                vsUsual: compare(1400, 1000),
                categories: const [],
              ),
            ),
          ),
        ),
      ),
    );
    final line = find.text('1 till 17 Sep against 1 till 17 Aug');
    expect(line, findsOneWidget);
    final text = tester.widget<Text>(line).data!;
    expect(text, isNot(contains(' to ')));
    expect(kPaceTipMessage, contains('from the 1st till today'));
    expect(kPaceTipMessage, isNot(contains('1st to today')));
  });
}
