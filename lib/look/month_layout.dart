import '../models/dashboard_layout.dart';

/// The lists of parts the new look lets the user order and hide.
enum MonthPartPage {
  tab('Under the map'),
  month('Month'),
  trends('Trends');

  const MonthPartPage(this.label);
  final String label;
}

/// A part under the map, of the new look's Month page or of Trends that can
/// be moved or hidden. What answers a warning (payments to review, bills due) is not
/// here: it always shows.
enum MonthPart {
  budgets(MonthPartPage.tab, 'Budgets', [DashboardSection.budgets]),
  week(MonthPartPage.tab, 'This week', [DashboardSection.week]),
  owed(MonthPartPage.tab, 'Who owes who', [DashboardSection.owed]),
  dayByDay(MonthPartPage.month, 'Day by day', [DashboardSection.heatmap]),
  byCategory(MonthPartPage.month, 'By category', [
    DashboardSection.donut,
    DashboardSection.byCategory,
  ]),
  topNames(MonthPartPage.month, 'Top names', [DashboardSection.merchants]),
  byTag(MonthPartPage.month, 'By tag', [DashboardSection.byTags]),
  byGroup(MonthPartPage.month, 'By group', [DashboardSection.groups]),
  moved(MonthPartPage.month, 'Money that only moved', [
    DashboardSection.transfers,
  ]),
  recap(MonthPartPage.month, "Last month's recap", [DashboardSection.recap]),
  usual(MonthPartPage.trends, 'This month vs usual', [DashboardSection.usual]),
  categories(MonthPartPage.trends, 'Categories vs usual', [
    DashboardSection.categoryComparison,
  ]),
  years(MonthPartPage.trends, 'This year vs last year', [
    DashboardSection.yearVsLast,
  ], note: 'On the Year page'),
  sixMonths(MonthPartPage.trends, 'Last 6 months', [
    DashboardSection.sixMonths,
  ]);

  const MonthPart(this.page, this.label, this.classic, {this.note = ''});

  final MonthPartPage page;
  final String label;

  /// Where it shows, when that is not its own page; its place in the order
  /// then means nothing, and it is not offered for moving.
  final String note;

  /// Classic's sections it stands for: until the first change here it is
  /// hidden when all of them are.
  final List<DashboardSection> classic;

  /// [p]'s parts in their default order.
  static List<MonthPart> of(MonthPartPage p) => [
    for (final m in values)
      if (m.page == p) m,
  ];
}

/// The new look's own order and hidden parts, every page's in one list.
class MonthLayout {
  final List<MonthPart> order;
  final Set<MonthPart> hidden;

  const MonthLayout({required this.order, required this.hidden});

  static const defaults = MonthLayout(order: MonthPart.values, hidden: {});

  Map<String, dynamic> toJson() => {
    'order': [for (final m in order) m.name],
    'hidden': [for (final m in hidden) m.name],
  };

  /// Tolerant: unknown names are dropped, a repeated one keeps its first
  /// place, and a part the stored order lacks goes in after the one before
  /// it by default. Null for anything that is no layout.
  static MonthLayout? fromJson(Object? json) {
    if (json is! Map) return null;
    List<MonthPart> read(Object? names) => [
      for (final name in names is List ? names : const [])
        ?MonthPart.values.asNameMap()[name],
    ];
    final order = read(json['order']).toSet().toList();
    for (final (i, m) in MonthPart.values.indexed) {
      if (order.contains(m)) continue;
      order.insert(i == 0 ? 0 : order.indexOf(MonthPart.values[i - 1]) + 1, m);
    }
    return MonthLayout(order: order, hidden: read(json['hidden']).toSet());
  }
}
