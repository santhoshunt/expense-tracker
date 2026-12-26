import 'dart:math' as math;
import 'dart:ui';

import 'package:expense_tracker/planets/planets_data.dart';

// Made-up spending, the same as the mockup's.
const _names = [
  ('Shopping', 8200.0, 0xFFA7A5FF, 12000.0),
  ('Food & Dining', 7450.0, 0xFFF28D7B, 10000.0),
  ('Bills & Utilities', 6300.0, 0xFFFFB572, 0.0), //
  ('Transport', 4150.0, 0xFF7FC0FA, 4000.0),
  ('Health', 2600.0, 0xFFFF9DBA, 0.0),
  ('Education', 2100.0, 0xFFF3D36B, 0.0),
  ('Entertainment', 1700.0, 0xFF6ADBB8, 2500.0),
  ('Gifts', 1150.0, 0xFFE08BE8, 0.0),
  ('Personal care', 850.0, 0xFFB8D86B, 0.0),
  ('Coffee', 340.0, 0xFFC9A58A, 0.0),
  ('Laundry', 260.0, 0xFFA9C4CF, 0.0),
  ('Parking', 210.0, 0xFFB3B3C4, 0.0),
  ('Donations', 180.0, 0xFFD8B4A0, 0.0), ('Stationery', 110.0, 0xFF9FB5A0, 0.0),
];
const _latest = <String, List<(String, double)>>{
  'Shopping': [
    ('Sunbeam Store', 890),
    ('Linen House', 2450),
    ('Corner Books', 620),
  ],
  'Food & Dining': [
    ('Wren Cafe', 310),
    ('Noodle Bar', 560),
    ('Green Basket', 300),
  ],
  'Bills & Utilities': [
    ('City Power', 2140),
    ('Water Board', 480),
    ('Gas', 1130),
  ],
  'Transport': [('City Metro', 60), ('City Cabs', 340), ('Fuel', 1800)],
  'Health': [('Neem Pharmacy', 450), ('Dental visit', 1500)],
  'Education': [('Course fee', 1800), ('Workbook', 300)],
  'Entertainment': [('Lumen Cinema', 499), ('Bowling', 700)],
  'Gifts': [('Birthday gift', 1150)],
  'Personal care': [('Haircut', 350), ('Skin care', 500)],
  'Coffee': [('Bean Corner', 90), ('Bean Corner', 120), ('Station Kiosk', 130)],
  'Laundry': [('Quick Wash', 140), ('Quick Wash', 120)],
  'Parking': [('Mall parking', 60), ('Station parking', 150)],
  'Donations': [('Food drive', 180)],
  'Stationery': [('Paper Nook', 110)],
};
const _november = [
  9640.0,
  8120.0,
  7750.0,
  3900.0,
  1450.0,
  2600.0,
  2350.0,
  1900.0,
  620.0,
  410.0,
  300.0,
  240.0,
  350.0,
  170.0,
];
const _perDay = [
  0,
  1200,
  2480,
  1400,
  900,
  3150,
  840,
  640,
  1530,
  2220,
  1980,
  110,
  2450,
  1940,
  2140,
  820,
  2600,
  1410,
  450,
  3190,
  911,
  280,
  839,
  1750,
  370,
];
const lastDay = 24;

double _r(int i) {
  final x = math.sin(i * 127.1 + 11.7) * 43758.5453;
  return x - x.floorToDouble();
}

List<PlanetCategory> _month(List<double> amounts) {
  final total = amounts.fold(0.0, (a, b) => a + b),
      byDay = [for (final _ in amounts) <double>[]];
  var gone = 0.0;
  for (var d = 1; d <= lastDay; d++) {
    gone += _perDay[d];
    final c = math.min(1.0, gone / 35600),
        f = [
          for (var i = 0; i < amounts.length; i++)
            math.pow(c, .7 + _r(i + 60) * .7).toDouble(),
        ];
    var s = 0.0;
    for (var i = 0; i < f.length; i++) {
      s += amounts[i] * f[i];
    }
    for (var i = 0; i < f.length; i++) {
      byDay[i].add(
        d == lastDay ? amounts[i] : amounts[i] * f[i] * c * total / s,
      );
    }
  }
  return [
    for (final (i, (name, _, color, budget)) in _names.indexed)
      PlanetCategory(
        id: name,
        name: name,
        color: Color(color),
        amount: amounts[i],
        byDay: byDay[i],
        budget: budget,
        latest: [
          for (final (k, (n, a))
              in (_latest[name] ?? const <(String, double)>[]).indexed)
            PlanetPayment(id: '$name/$k', name: n, amount: a),
        ],
      ),
  ];
}

final december = _month([for (final n in _names) n.$2]),
    november = _month(_november);

const sampleBills = [
  PlanetBill(id: 'broadband', name: 'Broadband', daysLeft: 2, amount: 1299),
  PlanetBill(id: 'card', name: 'Card bill', daysLeft: 4, amount: 12400),
  PlanetBill(id: 'insurance', name: 'Insurance', daysLeft: 6, amount: 4800),
];

/// Today is the 24th of December. A month that is over has no bills to come.
PlanetsMonth sampleMonth({
  int month = 12,
  int? day,
  bool low = false,
  List<PlanetBill> bills = sampleBills,
}) => PlanetsMonth(
  key: '2026-$month',
  balance: low ? -8250 : (month == 12 ? 72450 : 61180),
  categories: month == 12 ? december : november,
  bills: month == 12 ? bills : const [],
  day: day,
  today: month == 12 ? lastDay : null,
);
