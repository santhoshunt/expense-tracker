import 'dart:math' as math;

import '../utils/dates.dart';
import '../utils/format.dart';
import 'transaction.dart' show kFeesCategoryId, normalizePayee;

/// A purchase on a credit card repaid in monthly bills (an EMI) on the
/// bank's terms: a yearly interest rate, a processing fee on the first bill
/// and GST on the interest and the fee. The bank blocks the whole
/// [principal] against the card's limit on day one, so the card's
/// outstanding holds all of it; only what is billed so far is due. Stored
/// on its card ([Account.emiPlans]). Every figure comes from [bills].
class EmiPlan {
  final String id;

  /// What was bought, as the user names it.
  final String label;

  /// The purchase amount.
  final double principal;

  /// How many bills, [minMonths] to [maxMonths].
  final int months;

  /// Interest a year, in percent, 0 to [maxRatePct]; 0 is a no-cost EMI.
  final double ratePct;

  /// The processing fee in rupees, billed with the first bill.
  final double fee;

  /// GST on the interest and the fee, in percent, 0 to [maxGstPct].
  final double gstPct;

  /// The day the first bill is billed (midnight).
  final DateTime firstBill;

  /// The purchase row the plan was made from, if any.
  final String? sourceTxId;

  /// The date of the last bill a charges run dealt with: recorded as a
  /// row, or passed over (no charges, a closed card, a row already there).
  /// Null until the first. A schedule bills once a calendar month, so no
  /// bill in this date's month or before it is dealt with again, whatever
  /// an edit does to the dates. The editor never writes it, and it never
  /// moves back ([FinanceProvider.postDueEmiCharges]).
  final DateTime? chargedThrough;

  /// The day the plan was set up (midnight). Bills dated before it are
  /// never recorded as spending.
  final DateTime setupDay;

  static const int minMonths = 2;
  static const int maxMonths = 60;
  static const double maxRatePct = 60;
  static const double maxGstPct = 40;
  static const double defaultGstPct = 18;

  /// The largest amount a plan holds, the alert parser's ceiling.
  static const double maxAmount = 1e12;

  EmiPlan({
    required this.id,
    required this.label,
    required this.principal,
    required this.months,
    this.ratePct = 0,
    this.fee = 0,
    this.gstPct = defaultGstPct,
    required DateTime firstBill,
    this.sourceTxId,
    DateTime? chargedThrough,
    required DateTime setupDay,
  }) : firstBill = DateTime(firstBill.year, firstBill.month, firstBill.day),
       setupDay = DateTime(setupDay.year, setupDay.month, setupDay.day),
       chargedThrough = chargedThrough == null
           ? null
           : DateTime(
               chargedThrough.year,
               chargedThrough.month,
               chargedThrough.day,
             );

  /// The bills a charges run deals with on [now]: from the schedule as it
  /// stands, dated [now]'s day or earlier, on or after [setupDay], in a
  /// calendar month after [chargedThrough]'s and more than 15 days after
  /// it. Oldest first.
  List<EmiBill> billsToCharge(DateTime now) {
    final today = DateTime(now.year, now.month, now.day);
    final through = chargedThrough;
    int monthOf(DateTime d) => d.year * 12 + d.month;
    // A bill within 15 days of the last one dealt with is that one moved
    // (30 Dec to 1 Jan), not the next.
    final near = through == null
        ? null
        : DateTime(through.year, through.month, through.day + 15);
    return [
      for (final b in bills)
        if (!b.date.isAfter(today) &&
            !b.date.isBefore(setupDay) &&
            (through == null ||
                (monthOf(b.date) > monthOf(through) && b.date.isAfter(near!))))
          b,
    ];
  }

  /// Every bill, first to last ([emiSchedule]).
  late final List<EmiBill> bills = emiSchedule(this);

  /// The monthly instalment before GST (principal and interest).
  double get emi => bills.first.emi;

  /// Bill [number]'s date (1 is [firstBill]): the same day that many
  /// months on, a day past the month's end falling on its last day. Always
  /// from [firstBill]'s own day, so a 31st comes back after a short month.
  DateTime billDate(int number) {
    final y = firstBill.year;
    final m = firstBill.month + number - 1;
    return DateTime(y, m, firstBill.day.clamp(1, daysInMonth(y, m)));
  }

  /// The last bill's date.
  DateTime get lastBill => billDate(months);

  /// How many bills are dated on or before [now]'s calendar day.
  int billed(DateTime now) {
    final today = DateTime(now.year, now.month, now.day);
    var n = 0;
    while (n < months && !billDate(n + 1).isAfter(today)) {
      n++;
    }
    return n;
  }

  /// Bills still to come after [now]'s day.
  int monthsLeft(DateTime now) => months - billed(now);

  /// Whether a bill is still to come.
  bool isActive(DateTime now) => billed(now) < months;

  /// The purchase amount not billed yet: the schedule's balance after the
  /// bills billed by [now].
  double unbilled(DateTime now) {
    final n = billed(now);
    return n == 0 ? principal : bills[n - 1].balanceAfter;
  }

  EmiPlan copyWith({DateTime? chargedThrough}) => EmiPlan(
    id: id,
    label: label,
    principal: principal,
    months: months,
    ratePct: ratePct,
    fee: fee,
    gstPct: gstPct,
    firstBill: firstBill,
    sourceTxId: sourceTxId,
    chargedThrough: chargedThrough ?? this.chargedThrough,
    setupDay: setupDay,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'label': label,
    'principal': principal,
    'months': months,
    'ratePct': ratePct,
    'fee': fee,
    'gstPct': gstPct,
    'firstBill': _ymd(firstBill),
    if (sourceTxId != null) 'sourceTxId': sourceTxId,
    if (chargedThrough != null) 'chargedThrough': _ymd(chargedThrough!),
    'setupDay': _ymd(setupDay),
  };

  /// Null for anything unreadable, so one bad entry never fails its card.
  /// The rate, fee and GST fall back to their defaults when absent; the
  /// setup day is required, and [chargedThrough] is absent until a run.
  static EmiPlan? tryFromJson(Object? json) {
    if (json is! Map) return null;
    final id = json['id'];
    final principal = json['principal'];
    final months = json['months'];
    final first = json['firstBill'];
    double? within(Object? v, double min, double max, double fallback) {
      if (v == null) return fallback;
      return v is num && v.isFinite && v >= min && v <= max
          ? v.toDouble()
          : null;
    }

    bool whole(Object? v) => v is num && v == v.roundToDouble();
    if (id is! String || id.isEmpty) return null;
    if (principal is! num ||
        !principal.isFinite ||
        principal <= 0 ||
        principal > maxAmount) {
      return null;
    }
    if (!whole(months)) return null;
    final n = (months as num).toInt();
    if (n < minMonths || n > maxMonths) return null;
    final rate = within(json['ratePct'], 0, maxRatePct, 0);
    final fee = within(json['fee'], 0, maxAmount, 0);
    final gst = within(json['gstPct'], 0, maxGstPct, defaultGstPct);
    if (rate == null || fee == null || gst == null) return null;
    DateTime? date(Object? v) => v is String ? DateTime.tryParse(v) : null;
    final firstBill = date(first);
    final setupDay = date(json['setupDay']);
    if (firstBill == null || setupDay == null) return null;
    final charged = json['chargedThrough'];
    final chargedThrough = date(charged);
    if (charged != null && chargedThrough == null) return null;
    final source = json['sourceTxId'];
    final label = json['label'];
    return EmiPlan(
      id: id,
      label: label is String ? label : '',
      principal: principal.toDouble(),
      months: n,
      ratePct: rate,
      fee: fee,
      gstPct: gst,
      firstBill: firstBill,
      sourceTxId: source is String ? source : null,
      chargedThrough: chargedThrough,
      setupDay: setupDay,
    );
  }
}

/// One bill of an [EmiPlan], unrounded: the app's formatters round on
/// screen.
class EmiBill {
  /// 1 for the first bill.
  final int number;
  final DateTime date;

  /// The instalment: [principalPart] plus [interest] (the last one closes
  /// the balance, so it can differ by a little).
  double get emi => principalPart + interest;

  final double principalPart;
  final double interest;

  /// The processing fee, on the first bill only.
  final double fee;

  /// GST on [interest], and on [fee].
  final double interestGst;
  final double feeGst;

  /// The purchase amount still to be billed after this bill.
  final double balanceAfter;

  const EmiBill({
    required this.number,
    required this.date,
    required this.principalPart,
    required this.interest,
    required this.fee,
    required this.interestGst,
    required this.feeGst,
    required this.balanceAfter,
  });

  double get gst => interestGst + feeGst;

  /// What the bill costs beyond the purchase: interest, fee and GST. The
  /// app records it as spending on [date].
  double get charges => interest + fee + gst;

  /// The whole bill.
  double get total => principalPart + charges;
}

/// [plan]'s bills, first to last, on a reducing balance: the instalment
/// `P·r·(1+r)^n / ((1+r)^n − 1)` at the monthly rate r (P / n with no
/// interest), each bill's interest on the balance before it, the last bill
/// closing the balance at exactly 0, and GST on the interest and, on the
/// first bill, the fee.
List<EmiBill> emiSchedule(EmiPlan plan) {
  final r = plan.ratePct / 1200;
  final n = plan.months;
  final growth = math.pow(1 + r, n);
  final emi = r == 0
      ? plan.principal / n
      : plan.principal * r * growth / (growth - 1);
  final gst = plan.gstPct / 100;
  var balance = plan.principal;
  final bills = <EmiBill>[];
  for (var i = 1; i <= n; i++) {
    final interest = balance * r;
    final principalPart = i == n ? balance : emi - interest;
    final fee = i == 1 ? plan.fee : 0.0;
    balance = i == n ? 0.0 : balance - principalPart;
    bills.add(
      EmiBill(
        number: i,
        date: plan.billDate(i),
        principalPart: principalPart,
        interest: interest,
        fee: fee,
        interestGst: interest * gst,
        feeGst: fee * gst,
        balanceAfter: balance,
      ),
    );
  }
  return List.unmodifiable(bills);
}

/// The category of the row recording a bill's charges: Fees & Charges.
/// Rows recorded in Bills & Utilities before v2.3.9 move here on each
/// launch and restore (v2.5.0), unless the user picked their category.
const String kEmiChargesCategoryId = kFeesCategoryId;

/// The Paid to of the row recording a bill's charges: "Test phone EMI
/// charges".
String emiChargesPayee(EmiPlan plan) {
  final label = plan.label.trim();
  return normalizePayee(label.isEmpty ? 'EMI charges' : '$label EMI charges');
}

/// The note of that row: "Interest ₹1,125.00 · GST ₹238.32 · fee
/// ₹199.00", the fee only on the first bill.
String emiChargesNote(EmiBill bill) => [
  'Interest ${fmtMoney(bill.interest)}',
  'GST ${fmtMoney(bill.gst)}',
  if (bill.fee > 0) 'fee ${fmtMoney(bill.fee)}',
].join(' · ');

/// `yyyy-MM-dd`.
String _ymd(DateTime d) => '${monthKey(d)}-${d.day.toString().padLeft(2, '0')}';
