import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart' show Color;

/// One payment. The latest ones of a category are its planet's moons.
@immutable
class PlanetPayment {
  const PlanetPayment({
    required this.id,
    required this.name,
    required this.amount,
  });
  final String id, name;
  final double amount;

  @override
  bool operator ==(Object other) =>
      other is PlanetPayment &&
      other.id == id &&
      other.name == name &&
      other.amount == amount;
  @override
  int get hashCode => Object.hash(id, name, amount);
}

/// One spending category. The nine that spent most in the month are planets;
/// the others are the belt of small objects.
@immutable
class PlanetCategory {
  const PlanetCategory({
    required this.id,
    required this.name,
    required this.color,
    required this.amount,
    this.byDay,
    this.budget = 0,
    this.latest = const [],
    this.world,
  });
  final String id, name;
  final Color color;

  /// Spent in the whole month. Decides which categories are planets, so none
  /// changes place while the days are played.
  final double amount;

  /// Spent up to and including day 1, day 2 and so on, for the day slider.
  /// Without it the planet keeps its whole size on every day.
  final List<double>? byDay;

  /// The month's budget, drawn as a ring. 0 for none.
  final double budget;

  /// Newest first. Four are shown.
  final List<PlanetPayment> latest;

  /// Which of the nine worlds it is, 0 to 8, on whatever orbit it stands.
  /// Null: the orbit's own.
  final int? world;

  /// Spent as of [day], or in the whole month without one.
  double at(int? day) {
    final d = byDay;
    if (day == null || d == null || d.isEmpty) return amount;
    return day < 1 ? 0 : d[day > d.length ? d.length - 1 : day - 1];
  }

  @override
  bool operator ==(Object other) =>
      other is PlanetCategory &&
      other.id == id &&
      other.name == name &&
      other.color == color &&
      other.amount == amount &&
      other.budget == budget &&
      other.world == world &&
      listEquals(other.byDay, byDay) &&
      listEquals(other.latest, latest);
  @override
  int get hashCode => Object.hash(id, name, color, amount, budget);
}

/// A bill on its way: a comet that is nearer the sooner it is due.
@immutable
class PlanetBill {
  const PlanetBill({
    required this.id,
    required this.name,
    required this.daysLeft,
    this.amount,
  });
  final String id, name;

  /// Counted from today, whatever day is shown: 0 is today, below 0 it is
  /// overdue. The scene works out the shown day's own from
  /// [PlanetsMonth.today].
  final int daysLeft;
  final double? amount;

  @override
  bool operator ==(Object other) =>
      other is PlanetBill &&
      other.id == id &&
      other.name == name &&
      other.daysLeft == daysLeft &&
      other.amount == amount;
  @override
  int get hashCode => Object.hash(id, name, daysLeft, amount);
}

/// Everything the scene shows of one month.
@immutable
class PlanetsMonth {
  const PlanetsMonth({
    required this.key,
    required this.balance,
    this.categories = const [],
    this.bills = const [],
    this.day,
    this.today,
  });

  /// Which month this is. A different one is flown to.
  final String key;

  /// Banks and cash less cards. Below zero the star is a black hole.
  final double balance;

  /// In the app's own fixed order, so that a category keeps its orbit and its
  /// kind of world from month to month.
  final List<PlanetCategory> categories;

  /// Send none for a month that is over.
  final List<PlanetBill> bills;

  /// The day the slider stands at, or null for the whole month.
  final int? day;

  /// Today's day of the month. With it a bill is farther away, and its "in so
  /// many days" larger, on an earlier day of the slider.
  final int? today;

  /// Days until [bill] is due, seen from the day that is shown.
  int daysTo(PlanetBill bill) {
    final d = day, t = today;
    return bill.daysLeft + (d == null || t == null || d >= t ? 0 : t - d);
  }

  /// "Tomorrow", "4 days", "Overdue".
  String whenDue(PlanetBill bill) => switch (daysTo(bill)) {
    < 0 => 'Overdue',
    0 => 'Today',
    1 => 'Tomorrow',
    final n => '$n days',
  };

  @override
  bool operator ==(Object other) =>
      other is PlanetsMonth &&
      other.key == key &&
      other.balance == balance &&
      other.day == day &&
      other.today == today &&
      listEquals(other.categories, categories) &&
      listEquals(other.bills, bills);
  @override
  int get hashCode =>
      Object.hash(key, balance, day, categories.length, bills.length);
}

/// 1234567 as ₹12,34,567.
String planetRupees(double v) {
  final s = v.abs().round().toString(), sign = v.round() < 0 ? '−' : '';
  if (s.length <= 3) return '$sign₹$s';
  final head = s
      .substring(0, s.length - 3)
      .replaceAllMapped(RegExp(r'(\d)(?=(\d\d)+$)'), (m) => '${m[1]},');
  return '$sign₹$head,${s.substring(s.length - 3)}';
}
