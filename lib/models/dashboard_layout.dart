/// The dashboard's pages, as the tab bar shows them.
enum DashboardPage { overview, trends, ahead, breakdown }

/// The Ahead page's window in days, today included: the app bar's range and the 31-day projection both read it.
const int kAheadDays = 31;

/// Every section the dashboard can reorder, hide or fold. A label that a
/// card also shows as its own heading matches it word for word: inside a
/// fold the card then drops its copy (DashboardFoldScope).
/// The page's fixed
/// top (banners, balance, month selector, stat cards) is not listed: it
/// always shows, in place.
enum DashboardSection {
  // Overview
  // The This week row under the balance card. Hiding it leaves the ⋮ entry
  // and the Monday note as they are.
  week(DashboardPage.overview, 'This week', true),
  monthlyBudget(DashboardPage.overview, 'Monthly budget', true),
  recap(DashboardPage.overview, "Last month's recap", true),
  budgets(DashboardPage.overview, 'Budgets', true),
  owed(DashboardPage.overview, 'Who owes you', true),
  // Ahead
  // The 31-day expected balance: open, so the page leads with it.
  projection(DashboardPage.ahead, 'Expected balance', true),
  // One row that opens Cockpit's EMIs tab: it never opens in place.
  cardEmis(DashboardPage.ahead, 'Card EMIs', false),
  upcoming(DashboardPage.ahead, 'Next 7 days', false),
  bigBills(DashboardPage.ahead, 'Big bills ahead', false),
  subscriptions(DashboardPage.ahead, 'Subscriptions', false),
  // Trends
  pace(DashboardPage.trends, 'This month so far', true),
  usual(DashboardPage.trends, 'This month vs usual', false),
  categoryComparison(DashboardPage.trends, 'Categories vs usual', false),
  // Year view only, where the month comparisons above step aside: open,
  // so the page leads with it.
  yearVsLast(DashboardPage.trends, 'This year vs last year', true),
  sixMonths(DashboardPage.trends, 'Last 6 months', false),
  // Breakdown
  donut(DashboardPage.breakdown, 'Spending split', true),
  byCategory(DashboardPage.breakdown, 'By category', true),
  byTags(DashboardPage.breakdown, 'By tags', false),
  merchants(DashboardPage.breakdown, 'Top merchants', false),
  groups(DashboardPage.breakdown, 'By group', false),
  heatmap(DashboardPage.breakdown, 'Spending heatmap', false),
  transfers(DashboardPage.breakdown, 'Transfers', false);

  const DashboardSection(this.page, this.label, this.openByDefault);

  final DashboardPage page;
  final String label;

  /// Ahead opens its first section (Expected balance), Trends its first,
  /// Breakdown its first two, so each page
  /// fits about one screen until more are opened. Trends' year comparison is open
  /// too: it shows only in Year view, where the month sections above it
  /// step aside. Overview never folds.
  final bool openByDefault;

  /// A row that opens another page rather than folding open (Card EMIs):
  /// it has no starts open or folded setting.
  bool get isLink => this == cardEmis;

  /// [p]'s sections in their default order.
  static List<DashboardSection> of(DashboardPage p) => [
    for (final s in values)
      if (s.page == p) s,
  ];

  static DashboardSection? byName(Object? name) {
    for (final s in values) {
      if (s.name == name) return s;
    }
    return null;
  }
}

/// One page's section order and the sections hidden from it.
class DashboardPageLayout {
  final DashboardPage page;
  final List<DashboardSection> order;
  final Set<DashboardSection> hidden;

  const DashboardPageLayout({
    required this.page,
    required this.order,
    required this.hidden,
  });

  factory DashboardPageLayout.defaults(DashboardPage page) =>
      DashboardPageLayout(
        page: page,
        order: DashboardSection.of(page),
        hidden: const {},
      );

  Map<String, dynamic> toJson() => {
    'order': [for (final s in order) s.name],
    'hidden': [for (final s in hidden) s.name],
  };

  /// Tolerant: a wrongly-typed value reads as empty, unknown names and
  /// other pages' sections are dropped, a
  /// repeated name keeps its first place, and a section missing from the
  /// stored order (one a later release added) goes back in at its default
  /// place, after the default neighbour before it.
  factory DashboardPageLayout.fromJson(DashboardPage page, Object? json) {
    if (json is! Map) return DashboardPageLayout.defaults(page);
    final order = <DashboardSection>[];
    final storedOrder = json['order'];
    for (final name in storedOrder is List ? storedOrder : const []) {
      final s = DashboardSection.byName(name);
      if (s != null && s.page == page && !order.contains(s)) order.add(s);
    }
    final defaults = DashboardSection.of(page);
    for (var i = 0; i < defaults.length; i++) {
      final s = defaults[i];
      if (order.contains(s)) continue;
      // After the nearest earlier default section already placed.
      var at = 0;
      for (var j = i - 1; j >= 0; j--) {
        final k = order.indexOf(defaults[j]);
        if (k != -1) {
          at = k + 1;
          break;
        }
      }
      order.insert(at, s);
    }
    final storedHidden = json['hidden'];
    final hidden = <DashboardSection>{
      for (final name in storedHidden is List ? storedHidden : const [])
        if (DashboardSection.byName(name) case final s?)
          if (s.page == page) s,
    };
    return DashboardPageLayout(page: page, order: order, hidden: hidden);
  }
}
