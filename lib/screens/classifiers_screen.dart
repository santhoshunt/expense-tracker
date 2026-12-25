import 'dart:async';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollDirection;
import 'package:flutter/services.dart' show Clipboard;
import 'package:provider/provider.dart';

import '../look/layout_page.dart';
import '../look/look_colors.dart';
import '../look/look_parts.dart';
import '../look/look_sheets.dart';
import '../look/look_theme.dart' show kLookRadius;
import '../models/import_rule.dart';
import '../models/spend_budget.dart';
import '../models/transaction.dart';
import '../models/dashboard_layout.dart';
import '../providers/finance_provider.dart';
import '../providers/settings_provider.dart';
import '../services/sms_parser.dart';
import '../services/subscriptions.dart';
import '../utils/app_theme.dart';
import '../utils/contrast.dart';
import '../utils/format.dart';
import '../utils/money_colors.dart';
import '../utils/search_text.dart';
import '../utils/text_scale.dart';
import '../widgets/animated_fold.dart';
import '../widgets/picker_sheet.dart';
import '../widgets/dialog_expander.dart';
import '../widgets/dispose_scope.dart';
import '../widgets/editor_sheet.dart';
import '../widgets/empty_state.dart';
import '../widgets/facts_text.dart';
import '../widgets/glossy.dart';
import '../widgets/grouped_surface.dart';
import '../widgets/info_tip.dart';
import '../widgets/motion.dart';
import '../widgets/row_chevron.dart';
import '../widgets/section_header.dart';
import '../widgets/tag_input.dart';
import '../widgets/budget_dialog.dart';
import '../widgets/reminder_editor_dialog.dart';
import '../widgets/undo_snackbar.dart';
import 'add_transaction_sheet.dart'
    show kRefundStopsPaidBack, orderedCategories;
import 'app_nav.dart';
import 'dashboard_layout_tab.dart';
import 'category_management.dart';
import 'cockpit_tabs.dart';
import 'settings_screen.dart';

part '../look/rules_page.dart';

/// Cockpit tab ids, for callers that deep-link into a tab. Ids, not tab bar
/// indices: each [CockpitGroup] page numbers its own tabs from 0.
const int kCockpitTabRules = 0;
const int kCockpitTabImport = 1;
const int kCockpitTabTransactions = 2;
const int kCockpitTabCategories = 3;
const int kCockpitTabBudgets = 4;
const int kCockpitTabReminders = 5;
const int kCockpitTabSubscriptions = 6;
const int kCockpitTabTags = 7;
const int kCockpitTabDashOverview = 8;
const int kCockpitTabDashTrends = 9;
const int kCockpitTabDashBreakdown = 10;
const int kCockpitTabGroups = 11;
const int kCockpitTabDashAhead = 12;
const int kCockpitTabEmis = 13;

/// The Cockpit's groups, each one page holding the tabs in [tabs]
/// (kCockpitTab* ids, in tab order). Six tabs on one bar were too many to
/// scan, so the hub splits them by what they steer, as Settings does. The
/// value names are short ids and differ from the titles.
enum CockpitGroup {
  classify('Categories and rules', Icons.rule, [
    kCockpitTabRules,
    kCockpitTabCategories,
    kCockpitTabImport,
    kCockpitTabTransactions,
  ]),
  organise('Groups and tags', Icons.workspaces_outlined, [
    kCockpitTabGroups,
    kCockpitTabTags,
  ]),
  plan('Budgets and bills', Icons.track_changes, [
    kCockpitTabBudgets,
    kCockpitTabReminders,
    kCockpitTabSubscriptions,
    kCockpitTabEmis,
  ]),
  dashboard('Dashboard layout', Icons.dashboard_customize_outlined, [
    kCockpitTabDashOverview,
    kCockpitTabDashTrends,
    kCockpitTabDashAhead,
    kCockpitTabDashBreakdown,
  ]);

  const CockpitGroup(this.title, this.icon, this.tabs);

  final String title;
  final IconData icon;
  final List<int> tabs;

  /// The group whose page holds kCockpitTab* [tab].
  static CockpitGroup of(int tab) =>
      values.firstWhere((g) => g.tabs.contains(tab));
}

/// Tab bar labels by kCockpitTab* id. The Transactions tab reads "Results"
/// here: it sits beside Rules as the place to check what they did, and the
/// home screen already has a Transactions tab.
const Map<int, String> _kCockpitTabLabels = {
  kCockpitTabRules: 'Rules',
  kCockpitTabImport: 'Import',
  kCockpitTabTransactions: 'Results',
  kCockpitTabCategories: 'Categories',
  kCockpitTabGroups: 'Groups',
  kCockpitTabBudgets: 'Budgets',
  kCockpitTabReminders: 'Reminders',
  kCockpitTabSubscriptions: 'Subscriptions',
  kCockpitTabEmis: 'EMIs',
  kCockpitTabTags: 'Tags',
  kCockpitTabDashOverview: 'Overview',
  kCockpitTabDashAhead: 'Ahead',
  kCockpitTabDashTrends: 'Trends',
  kCockpitTabDashBreakdown: 'Breakdown',
};

/// The Cockpit: everything that steers the app — rules, import checks, the
/// ledger as a classification tool, categories, budgets and reminders.
/// (File and class keep the historical Classifiers name; only the
/// user-visible copy changed.)
///
/// Without [initialTab] it shows the hub of [CockpitGroup]s; with one it
/// opens straight on that tab's group page, the tab selected (deep links).
///
/// The new look has no Cockpit: its Settings lists everything the hub does,
/// and each tab is a page.
class ClassifiersScreen extends StatelessWidget {
  /// Which tab to open on — see the kCockpitTab* constants. Null: the hub.
  final int? initialTab;
  const ClassifiersScreen({super.key, this.initialTab});

  @override
  Widget build(BuildContext context) {
    final tab = initialTab;
    if (tab == null) {
      return watchNewLook(context)
          ? const SettingsScreen()
          : const _CockpitHub();
    }
    return CockpitGroupPage(group: CockpitGroup.of(tab), initialTab: tab);
  }
}

/// Direction pairs (same pattern, opposite-direction categories) render as
/// ONE tile owned by the earlier rule: that rule's id maps to its twin,
/// which the Rules tab then skips.
Map<String, ClassifierRule> _pairSiblings(List<ClassifierRule> rules) {
  final siblingOf = <String, ClassifierRule>{};
  final absorbed = <String>{};
  for (final r in rules) {
    if (absorbed.contains(r.id) || siblingOf.containsKey(r.id)) continue;
    final s = directionSiblingOf(r, rules);
    if (s == null || absorbed.contains(s.id) || siblingOf.containsKey(s.id)) {
      continue;
    }
    siblingOf[r.id] = s;
    absorbed.add(s.id);
  }
  return siblingOf;
}

/// How much of each thing there is, for the Cockpit's cards and the new
/// look's Settings lines.
typedef CockpitCounts = ({
  int over,
  bool capSet,
  int budgets,
  int reminders,
  int subscriptions,
  int ownRules,
  int groups,
  int tags,
});

CockpitCounts watchCockpitCounts(BuildContext context) {
  final finance = context.watch<FinanceProvider>();
  final cap = context.select<SettingsProvider, double>((s) => s.monthlyBudget);
  final now = DateTime.now();
  final month = DateTime(now.year, now.month);
  // Your own rules as the Rules tab lists them: a direction pair is one
  // row, and the built-in rules are left out.
  final pairTwins = {for (final s in _pairSiblings(finance.rules).values) s.id};
  // What the Subscriptions tab lists as still charging. Selected by
  // content: the getter returns a fresh set on every call.
  context.select<SettingsProvider, String>(
    (s) => hiddenListKey(s.hiddenUpcoming),
  );
  return (
    // Limits this month's counted spending has passed: the custom budgets
    // and the monthly cap, which heads the Budgets tab. A trip counts only
    // while its dates run.
    over:
        finance.budgets
            .where(
              (b) =>
                  b.limit > 0 &&
                  (b.range == null || b.stageOn(now) == TripStage.running) &&
                  finance.budgetSpentFor(b, month) > b.limit,
            )
            .length +
        (cap > 0 && finance.budgetSpentInMonth(month) > cap ? 1 : 0),
    capSet: cap > 0,
    budgets: finance.budgets.length,
    reminders: finance.reminders.length,
    subscriptions: cachedSubscriptions(
      finance,
      context.read<SettingsProvider>().hiddenUpcoming,
    ).active.length,
    ownRules: finance.rules
        .where((r) => !r.isBuiltIn && !pairTwins.contains(r.id))
        .length,
    groups: finance.groups.length,
    tags: finance.allTags.length + finance.emptyTags.length,
  );
}

/// The Cockpit root: one card per [CockpitGroup], each with a live count so
/// the hub says what is inside before it is opened.
class _CockpitHub extends StatelessWidget {
  const _CockpitHub();

  /// "3 rules" with a non-breaking space (U+00A0) between the number and its
  /// noun, so a wrapped line never leaves a number at one line's end and its
  /// noun on the next.
  static String _count(int n, String one, String many) =>
      '$n\u{a0}${n == 1 ? one : many}';

  @override
  Widget build(BuildContext context) {
    final finance = context.watch<FinanceProvider>();
    final counts = watchCockpitCounts(context);
    final over = counts.over;
    final hiddenSections = context.select<SettingsProvider, int>(
      (s) => s.hiddenSectionCount,
    );
    final lines = {
      // In the order of the group's name. Categories counts what the
      // Categories tab lists: your categories plus the built-ins.
      CockpitGroup.classify: [
        _count(
          customCategories.length + kCategories.length,
          'category',
          'categories',
        ),
        _count(counts.ownRules, 'rule', 'rules'),
        _count(finance.importRules.length, 'import rule', 'import rules'),
      ],
      CockpitGroup.organise: [
        _count(counts.groups, 'group', 'groups'),
        _count(counts.tags, 'tag', 'tags'),
      ],
      // A limit passed leads: it is the one thing here that needs acting on.
      CockpitGroup.plan: [
        // "1 budget over", the line's one warning, drawn in the error
        // colour below. Only the number and its noun are held together;
        // "over" may wrap.
        if (over > 0) '${_count(over, 'budget', 'budgets')} over',
        if (counts.capSet) 'Monthly cap set',
        _count(counts.budgets, 'budget', 'budgets'),
        _count(counts.reminders, 'reminder', 'reminders'),
        _count(counts.subscriptions, 'subscription', 'subscriptions'),
      ],
      CockpitGroup.dashboard: [
        hiddenSections > 0
            ? '$hiddenSections\u{a0}hidden'
            : 'All sections shown',
      ],
    };
    final scheme = Theme.of(context).colorScheme;
    final large = isLargeTextScale(context);

    return AmbientBackground(
      child: Scaffold(
        backgroundColor: Colors.transparent,
        appBar: AppBar(title: const Text('Cockpit')),
        body: ListView(
          padding: EdgeInsets.fromLTRB(
            16,
            16,
            16,
            16 + MediaQuery.viewPaddingOf(context).bottom,
          ),
          // One grouped card: the rows touch, a hairline between them.
          children: [
            for (final (i, g) in CockpitGroup.values.indexed)
              GroupedSurface(
                first: i == 0,
                last: i == CockpitGroup.values.length - 1,
                child: ListTile(
                  // The counts wrap at large text; the icons stay level
                  // with the middle of each row.
                  titleAlignment: ListTileTitleAlignment.center,
                  // At large text the icon and chevron go, so the words get
                  // the row's width instead of breaking mid-word.
                  leading: large ? null : Icon(g.icon),
                  title: Text(g.title),
                  // The live counts say what is inside; the group's own
                  // gist repeated them in words. Muted like the Settings
                  // root's lines; only a passed limit takes a colour.
                  subtitle: Text.rich(
                    TextSpan(
                      children: [
                        for (final (j, part) in lines[g]!.indexed) ...[
                          // A no-break space before the dot: a line
                          // breaks after it, never starts with it.
                          if (j > 0) const TextSpan(text: ' · '),
                          TextSpan(
                            // Each fact whole, so "Monthly cap set" never
                            // leaves "set" alone on a line; the warning
                            // keeps its own rule ("over" may wrap).
                            text: g == CockpitGroup.plan && over > 0 && j == 0
                                ? part
                                : part.replaceAll(' ', ' '),
                            style: g == CockpitGroup.plan && over > 0 && j == 0
                                ? TextStyle(
                                    color: scheme.error,
                                    fontWeight: FontWeight.w500,
                                  )
                                : null,
                          ),
                        ],
                      ],
                    ),
                  ),
                  trailing: large ? null : const Icon(Icons.chevron_right),
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => CockpitGroupPage(group: g),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// One Cockpit group on its own page: a tab bar over [group]'s tabs (none
/// for a single-tab group) and the add button of the tab showing.
class CockpitGroupPage extends StatefulWidget {
  final CockpitGroup group;

  /// The kCockpitTab* id to open on; null, or one outside [group], opens
  /// the first tab.
  final int? initialTab;

  const CockpitGroupPage({super.key, required this.group, this.initialTab});

  @override
  State<CockpitGroupPage> createState() => _CockpitGroupPageState();
}

class _CockpitGroupPageState extends State<CockpitGroupPage>
    with SingleTickerProviderStateMixin {
  /// Null on a single-tab group, which shows no tab bar.
  TabController? _tab;

  /// Whether the add button shows. Scrolling down slides it away so it
  /// covers none of the list; scrolling up or a tab change brings it back.
  /// Only a user scroll hides it, so a short list that cannot scroll always
  /// shows it.
  bool _fabShown = true;

  List<int> get _tabs => widget.group.tabs;

  /// The kCockpitTab* id showing.
  int get _current => _tabs[_tab?.index ?? 0];

  @override
  void initState() {
    super.initState();
    if (_tabs.length > 1) {
      final start = _tabs.indexOf(widget.initialTab ?? _tabs.first);
      _tab = TabController(
        length: _tabs.length,
        vsync: this,
        initialIndex: start < 0 ? 0 : start,
      )..addListener(() => setState(() => _fabShown = true));
    }
  }

  bool _onUserScroll(UserScrollNotification n) {
    // The TabBarView's own page swipes arrive here too, as horizontal
    // scrolls; only a list moving up or down steers the FAB.
    if (n.metrics.axis != Axis.vertical) return false;
    final show = switch (n.direction) {
      ScrollDirection.reverse => false,
      ScrollDirection.forward => true,
      ScrollDirection.idle => _fabShown,
    };
    if (show != _fabShown) setState(() => _fabShown = show);
    return false;
  }

  @override
  void dispose() {
    _tab?.dispose();
    super.dispose();
  }

  /// Whether every tab label fits its equal share of the bar ([fit]): four
  /// tabs with "Subscriptions" among them do not at 412dp, so that bar
  /// scrolls. And whether the labels at their own widths fit the bar
  /// whole ([whole]), when the scrolling bar centres them.
  ({bool fit, bool whole}) _labelsFit(BuildContext context) {
    final theme = Theme.of(context);
    final style = theme.tabBarTheme.labelStyle ?? theme.textTheme.titleSmall;
    final width = MediaQuery.sizeOf(context).width;
    // The bar's 8dp padding on each side of a label.
    final share = width / _tabs.length - 16;
    var fit = true;
    var total = 0.0;
    for (final t in _tabs) {
      final painter = TextPainter(
        text: TextSpan(text: _kCockpitTabLabels[t], style: style),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
        maxLines: 1,
      )..layout();
      final w = painter.width;
      painter.dispose();
      if (w > share) fit = false;
      total += w + 16;
    }
    return (fit: fit, whole: total <= width);
  }

  Widget _tabBody(int tab) => switch (tab) {
    kCockpitTabRules => const _RulesTab(),
    kCockpitTabImport => _ImportTab(),
    kCockpitTabTransactions => _TransactionsTab(),
    kCockpitTabCategories => const CategoriesTab(),
    kCockpitTabGroups => const GroupsTab(),
    kCockpitTabBudgets => const BudgetsTab(),
    kCockpitTabSubscriptions => const SubscriptionsTab(),
    kCockpitTabEmis => const EmisTab(),
    kCockpitTabTags => const TagsTab(),
    kCockpitTabDashOverview => const DashboardLayoutTab(
      page: DashboardPage.overview,
    ),
    kCockpitTabDashAhead => const DashboardLayoutTab(page: DashboardPage.ahead),
    kCockpitTabDashTrends => const DashboardLayoutTab(
      page: DashboardPage.trends,
    ),
    kCockpitTabDashBreakdown => const DashboardLayoutTab(
      page: DashboardPage.breakdown,
    ),
    _ => const RemindersTab(),
  };

  /// The new look's page in place of tab [_current].
  Widget _lookPage() => switch (_current) {
    kCockpitTabRules => const _RulesTab(),
    kCockpitTabImport => _ImportTab(),
    kCockpitTabCategories => const CategoriesPage(),
    kCockpitTabGroups => const CategoriesPage(show: CategoriesPart.groups),
    kCockpitTabTags => const CategoriesPage(show: CategoriesPart.tags),
    kCockpitTabDashOverview ||
    kCockpitTabDashAhead ||
    kCockpitTabDashTrends ||
    kCockpitTabDashBreakdown => const MonthLayoutPage(),
    // [AppNav.openCockpit] sends the rest to pages of their own.
    _ => const SettingsScreen(),
  };

  @override
  Widget build(BuildContext context) {
    if (watchNewLook(context)) return _lookPage();
    final tab = _tab;
    // One add button per tab with an add flow, always with its label.
    final Widget? fab = switch (_current) {
      kCockpitTabRules => GlassButton(
        icon: Icons.add,
        label: 'New rule',
        onPressed: () => showRuleDialog(context),
      ),
      kCockpitTabImport => GlassButton(
        icon: Icons.add,
        label: 'New import rule',
        onPressed: () => _showImportRuleDialog(context),
      ),
      kCockpitTabCategories => GlassButton(
        icon: Icons.add,
        label: 'New category',
        onPressed: () => showCategoryDialog(context),
      ),
      kCockpitTabGroups => GlassButton(
        icon: Icons.add,
        label: 'New group',
        onPressed: () => showGroupDialog(context),
      ),
      kCockpitTabBudgets => GlassButton(
        icon: Icons.add,
        label: 'New budget',
        onPressed: () => showBudgetDialog(context),
      ),
      kCockpitTabReminders => GlassButton(
        icon: Icons.add,
        label: 'New reminder',
        onPressed: () => showReminderEditor(context),
      ),
      _ => null,
    };
    final fabMotion = motionDuration(
      context,
      const Duration(milliseconds: 200),
    );
    final scaled = MediaQuery.textScalerOf(context).scale(1) > 1;
    final labels = _labelsFit(context);
    final scrollTabs = scaled || !labels.fit;
    // Scrolling only for an uneven share while the labels fit the width
    // whole: centred, as the fixed bar would sit.
    final centred = !scaled && !labels.fit && labels.whole;
    return CockpitScope(
      controller: tab,
      tabs: _tabs,
      child: AmbientBackground(
        child: Scaffold(
          backgroundColor: Colors.transparent,
          appBar: AppBar(
            title: Text(widget.group.title),
            // At the default text size up to four short labels fit the
            // width, so the bar is fixed rather than scrolling.
            bottom: tab == null
                ? null
                : TabBar(
                    controller: tab,
                    // Half the default inset on every group page, so four
                    // tabs at 360dp keep "Categories" whole.
                    labelPadding: const EdgeInsets.symmetric(horizontal: 8),
                    // Any text larger than the default: the labels scroll
                    // whole. Four tabs at 360dp leave "Categories" no room
                    // to grow, so even Android's 1.15 step cuts it short
                    // in fixed quarters.
                    isScrollable: scrollTabs,
                    tabAlignment: centred
                        ? TabAlignment.center
                        : scrollTabs
                        ? TabAlignment.start
                        : null,
                    tabs: [
                      for (final t in _tabs) Tab(text: _kCockpitTabLabels[t]),
                    ],
                  ),
          ),
          // Slides down and fades while hidden; hidden, it takes no taps
          // and leaves the semantics tree.
          floatingActionButton: fab == null
              ? null
              : AnimatedSlide(
                  offset: _fabShown ? Offset.zero : const Offset(0, 2),
                  duration: fabMotion,
                  curve: Curves.easeOutCubic,
                  child: AnimatedOpacity(
                    opacity: _fabShown ? 1 : 0,
                    duration: fabMotion,
                    child: IgnorePointer(
                      ignoring: !_fabShown,
                      child: ExcludeSemantics(
                        excluding: !_fabShown,
                        child: fab,
                      ),
                    ),
                  ),
                ),
          body: NotificationListener<UserScrollNotification>(
            onNotification: _onUserScroll,
            child: tab == null
                ? _tabBody(_tabs.single)
                : TabBarView(
                    controller: tab,
                    children: [for (final t in _tabs) _tabBody(t)],
                  ),
          ),
        ),
      ),
    );
  }
}

// ── Rules tab ────────────────────────────────────────────────────────────────

/// Whether [rule] should show for a search [query] (already lowercased and
/// trimmed; empty matches everything). Matches every OR-condition — not just
/// the one the tile headline shows — and the target category's label ('Spam'
/// for spam rules, which have no category to look up).
bool ruleMatchesQuery(ClassifierRule rule, String query) {
  if (query.isEmpty) return true;
  if (rule.patterns.any((p) => p.toLowerCase().contains(query))) return true;
  // What the rule also sets: its Paid to and its tags.
  if (rule.payee.toLowerCase().contains(query)) return true;
  if (rule.tags.any((t) => t.toLowerCase().contains(query))) return true;
  final label = rule.isSpamRule ? 'Spam' : categoryById(rule.categoryId).label;
  return label.toLowerCase().contains(query);
}

/// What a rule sets besides its category, in words: `Nothing`, `Paid to`,
/// `1 tag`, `2 tags` or `Paid to, 1 tag`. The rule editor's Also set line
/// reads it when closed, and a rule's row after "sets". [payeeWord] is
/// what the Paid to goes by on that rule ([_rulePayeeWord]).
String ruleExtrasLabel(
  String payee,
  List<String> tags, {
  String payeeWord = 'Paid to',
}) {
  final parts = [
    if (payee.isNotEmpty) payeeWord,
    if (tags.isNotEmpty) tags.length == 1 ? '1 tag' : '${tags.length} tags',
  ];
  return parts.isEmpty ? 'Nothing' : parts.join(', ');
}

/// What a rule's Paid to goes by: Received from, as the Add sheet words it
/// on income, for one rule in an income category [categoryId]. A pair
/// ([otherCategoryId] set) fills both directions, so it stays Paid to.
String _rulePayeeWord(String? categoryId, String? otherCategoryId) =>
    otherCategoryId == null &&
        categoryId != null &&
        categoryId != kSpamCategoryId &&
        categoryById(categoryId).type == TxType.income
    ? 'Received from'
    : 'Paid to';

/// The Paid to a rule's sheet opens with: the rule's own, or its twin
/// [sibling]'s where it has none. A pair saved from the sheet carries one
/// Paid to and one set of tags, but a pair can also be two rules made
/// apart, and its rule in a transfer category never has a Paid to. Read
/// this way, a sheet saved untouched wipes neither rule's.
String _pairPayee(ClassifierRule rule, ClassifierRule? sibling) =>
    rule.payee.isNotEmpty ? rule.payee : sibling?.payee ?? '';

/// The Paid to a rule's row says it sets, picked as [_pairPayee] is, with
/// one stored on a rule in a transfer category left out: a transfer
/// carries no Paid to, so that rule fills none. A category turned into a
/// transfer after the rule was saved leaves the text stored on the rule.
String _pairPayeeSet(ClassifierRule rule, ClassifierRule? sibling) {
  String set(ClassifierRule? r) =>
      r == null || isTransferCategory(r.categoryId) ? '' : r.payee;
  final own = set(rule);
  return own.isNotEmpty ? own : set(sibling);
}

/// The tags a rule's row and sheet show, picked as [_pairPayee] is.
List<String> _pairTags(ClassifierRule rule, ClassifierRule? sibling) =>
    rule.tags.isNotEmpty ? rule.tags : sibling?.tags ?? const [];

/// What a rule save did to past rows, for its toast: rows moved to another
/// category, rows changed only in Paid to or tags (in the changed rows,
/// not in the reclassified count), and recent imports a spam rule dropped
/// (rows waiting for review and rows still marked new, which already
/// count).
List<String> _ruleSaveOutcome(
  ({
    int reclassified,
    int droppedPending,
    List<Tx> dropped,
    List<Tx> reclassifiedRows,
  })
  applied,
  String Function(String) say,
) {
  final updated = applied.reclassifiedRows.length - applied.reclassified;
  String rows(int n) => say('$n transaction${n == 1 ? '' : 's'}');

  return [
    if (applied.reclassified > 0) '${rows(applied.reclassified)} reclassified',
    if (updated > 0) '${rows(updated)} updated',
    if (applied.droppedPending > 0)
      '${applied.droppedPending} recent import'
          '${applied.droppedPending == 1 ? '' : 's'} dropped as spam',
  ];
}

/// A rule whose latest match is more than this many days old reads as
/// quiet: the "6 months" of a rule's row and of the Built-in rules card.
const int kRuleQuietDays = 183;

/// Whether [last], the day of a rule's latest match, is more than
/// [kRuleQuietDays] calendar days before [now].
bool _ruleQuiet(DateTime last, DateTime now) => DateTime(
  last.year,
  last.month,
  last.day,
).isBefore(DateTime(now.year, now.month, now.day - kRuleQuietDays));

/// What [rule]'s row reports from [FinanceProvider.ruleUses]: the rule's
/// own use, or for a rule pair both rules' as one, counts added and the
/// later match. No match at all is a count of 0.
RuleUse _ruleUseOf(
  Map<String, RuleUse> uses,
  ClassifierRule rule,
  ClassifierRule? sibling,
) {
  final a = uses[rule.id];
  final b = sibling == null ? null : uses[sibling.id];
  if (a == null || b == null) return a ?? b ?? (count: 0, last: null);
  return (
    count: a.count + b.count,
    last: a.last!.isAfter(b.last!) ? a.last : b.last,
  );
}

class _RulesTab extends StatefulWidget {
  /// The new look's page of the built-in rules alone.
  final bool builtin;

  const _RulesTab({this.builtin = false});

  @override
  State<_RulesTab> createState() => _RulesTabState();
}

class _RulesTabState extends State<_RulesTab> {
  final _searchCtrl = TextEditingController();
  // No debounce: unlike the ledger searches, this filters a few dozen rules.
  String _search = '';

  /// Ids of rules picked in multi-select mode; non-empty = selecting.
  /// (Transactions-screen idiom.)
  final Set<String> _selected = {};
  bool get _selecting => _selected.isNotEmpty;

  /// Whether the built-in rules show under their fold row. Folded on each
  /// visit and never stored; a search shows matching built-ins anyway.
  bool _builtinOpen = false;

  void _toggleBuiltins() => setState(() => _builtinOpen = !_builtinOpen);

  /// In the new look: Select was tapped, and only the rules that need a
  /// look show.
  bool _picking = false;
  bool _quietOnly = false;

  void _set(VoidCallback change) => setState(change);

  /// Picks or drops [r]. A pair selects as one unit (both ids), so the
  /// count stays honest and a merge can never split a pair.
  void _toggle(ClassifierRule r, ClassifierRule? sibling) => setState(() {
    final ids = {r.id, ?sibling?.id};
    if (_selected.contains(r.id)) {
      _selected.removeAll(ids);
    } else {
      _selected.addAll(ids);
    }
  });

  /// Puts every built-in rule back as it first was, with Undo. Past rows
  /// are not re-sorted here: the next rule add, edit or merge does that,
  /// and an Undo could not take a re-sort back.
  Future<void> _confirmRestoreBuiltins() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Restore built-in rules?'),
        content: Text(
          payWords(ctx)(
            'Deleted or edited built-in rules come back as they first were. '
            'Rules you created yourself are kept. Past transactions are sorted '
            'again the next time you add, edit or merge a rule.',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Restore'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final finance = context.read<FinanceProvider>();
    final messenger = ScaffoldMessenger.of(context);
    // The whole list, not only the built-ins: restoreRules puts back the
    // exact order, priorities included, and leaves past rows as they are.
    final before = List.of(finance.rules);
    final n = await finance.restoreDefaultRules();
    if (n > 0) {
      showUndoSnackBarOn(
        messenger,
        'Restored $n built-in rule${n == 1 ? '' : 's'}',
        () => finance.restoreRules(before, reapply: false),
        icon: Icons.settings_backup_restore,
      );
    } else {
      showAppToastOn(
        messenger,
        'Built-in rules are as they first were',
        tone: AppToastTone.info,
        icon: Icons.settings_backup_restore,
      );
    }
  }

  /// Ends the list, even with no built-in rule left, and sits under the
  /// empty state when every rule is gone.
  Widget _restoreBuiltinsButton({bool centered = false}) => Padding(
    // The list's 16dp gutter and a flush button: the icon starts on the
    // rows' icon column.
    padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
    child: Align(
      alignment: centered ? Alignment.center : Alignment.centerLeft,
      child: TextButton.icon(
        style: flushTextButtonStyle,
        icon: const Icon(Icons.settings_backup_restore),
        label: const Text('Restore built-in rules'),
        onPressed: _confirmRestoreBuiltins,
      ),
    ),
  );

  /// Merge is only meaningful within one category: the matcher's type gate
  /// skips mismatched rules anyway, so a cross-category merge would change
  /// what the absorbed rules do.
  bool _canMerge(List<ClassifierRule> rules) {
    if (_selected.length < 2) return false;
    final cats = {
      for (final r in rules)
        if (_selected.contains(r.id)) r.categoryId,
    };
    return cats.length == 1;
  }

  Future<void> _mergeSelected(FinanceProvider finance) async {
    // Snapshot BEFORE the merge — undo puts back the exact list, priorities
    // included (per-rule restore would be order-dependent).
    final before = List.of(finance.rules);
    final n = _selected.length;
    final messenger = ScaffoldMessenger.of(context);
    final applied = await finance.mergeRules(Set.of(_selected));
    if (!mounted) return;
    setState(() {
      _selected.clear();
      _picking = false;
    });
    showAppToastOn(
      messenger,
      [
        'Merged $n rules',
        ..._ruleSaveOutcome(applied, payWords(context)),
      ].join(' · '),
      tone: AppToastTone.change,
      icon: Icons.call_merge,
      duration: const Duration(seconds: 5),
      actionLabel: 'Undo',
      onAction: () {
        // As the Make rule merge's Undo: no re-sort, the moved rows back.
        finance.restoreRules(before, reapply: false);
        finance.restoreEditedTransactions(applied.reclassifiedRows);
        if (applied.dropped.isNotEmpty) {
          finance.restoreEditedTransactions(
            applied.dropped,
            reAddMissing: true,
          );
        }
      },
    );
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final finance = context.watch<FinanceProvider>();
    final rules = finance.rules;
    final newLook = watchNewLook(context);
    if (rules.isEmpty && !newLook) {
      // Scrollable so the three paragraphs and the button survive a short
      // viewport or a large font scale.
      return Center(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              EmptyState(
                icon: Icons.rule,
                message:
                    'No rules yet.\n\nRules categorise SMS imports '
                    'automatically, e.g. if the message contains "Starbucks" '
                    '→ Food & Dining.\n\n'
                    'A rule with the Spam category drops matching messages '
                    'entirely. They are never imported.',
                // Same words as the floating button on this tab.
                actionLabel: 'New rule',
                onAction: () => showRuleDialog(context),
              ),
              _restoreBuiltinsButton(centered: true),
            ],
          ),
        ),
      );
    }

    final q = _search.trim().toLowerCase();
    // Resolved over the full list so a search hit on either member keeps
    // the pair.
    final siblingOf = _pairSiblings(rules);
    final absorbed = {for (final s in siblingOf.values) s.id};
    bool shows(ClassifierRule r) =>
        ruleMatchesQuery(r, q) ||
        (siblingOf[r.id] != null && ruleMatchesQuery(siblingOf[r.id]!, q));
    // Read once per build and handed to each row: the map costs one rule
    // match per SMS row. One clock too, for the rows and the card's count.
    final uses = finance.ruleUses;
    final now = DateTime.now();
    // Whether a row reads "No payments yet" or "No match in 6 months". A
    // twin under another rule's row is part of that row. Never while no
    // rule has any match: with no alert history, or after a restore
    // (restored rows carry no alert text), every rule would count and the
    // number says nothing.
    bool quiet(ClassifierRule r) {
      if (uses.isEmpty || r.isSpamRule || absorbed.contains(r.id)) return false;
      final last = _ruleUseOf(uses, r, siblingOf[r.id]).last;
      return last == null || _ruleQuiet(last, now);
    }

    // The new look's chip: over the rules this page lists, so it goes away
    // with the last of them.
    final quietHere = !newLook
        ? 0
        : rules.where((r) => r.isBuiltIn == widget.builtin && quiet(r)).length;
    final quietOnly = _quietOnly && quietHere > 0;
    final visible = rules
        .where(
          (r) =>
              !absorbed.contains(r.id) && shows(r) && (!quietOnly || quiet(r)),
        )
        .toList();
    final userRules = widget.builtin
        ? const <ClassifierRule>[]
        : visible.where((r) => !r.isBuiltIn).toList();
    final builtinRules = visible.where((r) => r.isBuiltIn).toList();
    // A search shows the matching built-ins whatever the fold.
    final builtinsShown = widget.builtin || _builtinOpen || q.isNotEmpty;
    // Over the whole list. Not counted during a search, when the card's
    // title counts only the rules found.
    final quietBuiltins = q.isNotEmpty
        ? 0
        : rules.where((r) => r.isBuiltIn && quiet(r)).length;

    // Drop selections that no longer exist, were re-filtered away or sit
    // in the closed fold, so the bar count never lies (transactions-screen
    // idiom). Only rendered tiles count; a twin under a tile of your own
    // stays selected with its owner, so a merge never splits a pair.
    if (_selected.isNotEmpty) {
      final visibleIds = {
        for (final r in userRules) ...[r.id, ?siblingOf[r.id]?.id],
        if (builtinsShown)
          for (final r in builtinRules) ...[r.id, ?siblingOf[r.id]?.id],
      };
      _selected.removeWhere((id) => !visibleIds.contains(id));
    }
    if (newLook) {
      return _look(
        context,
        own: userRules,
        builtins: builtinsShown ? builtinRules : const [],
        siblingOf: siblingOf,
        uses: uses,
        now: now,
        quietHere: quietHere,
        quietOnly: quietOnly,
        builtinCount: rules
            .where((r) => r.isBuiltIn && !absorbed.contains(r.id))
            .length,
        quietBuiltins: quietBuiltins,
        canMerge: _canMerge(visible),
      );
    }

    // The ordering tip rides on the Your rules header, which shows even
    // with no rules of your own unless a search filtered them away.
    Widget orderHeader(String label) => _TipHeader(
      label: label,
      tip: InfoTip(
        title: label,
        message:
            'Rules are checked top to bottom, and the first match wins. '
            'Your rules always come before built-in ones, and a new rule '
            'goes to the top. Long-press rules to select them; rules with '
            'the same category can be merged.',
        link: const InfoLink(
          prompt: 'Want to check the results?',
          label: 'See classified transactions',
          onTap: goCockpitTransactions,
        ),
      ),
    );

    Widget tile(ClassifierRule r) {
      final sibling = siblingOf[r.id];
      return _RuleTile(
        // Keyed by rule: a search hands this slot another rule, whose tint
        // must not ease over from the previous one's.
        key: ValueKey(r.id),
        rule: r,
        sibling: sibling,
        use: uses.isEmpty ? null : _ruleUseOf(uses, r, sibling),
        now: now,
        selectionMode: _selecting,
        selected: _selected.contains(r.id),
        onToggleSelect: () => _toggle(r, sibling),
      );
    }

    final scheme = Theme.of(context).colorScheme;
    // Flat item list keeps the whole thing lazily built. Filtering happens
    // before the section split, so a search that empties a section drops
    // its header.
    final items = <Widget>[
      if (userRules.isNotEmpty || q.isEmpty) orderHeader('Your rules'),
      ...userRules.map(tile),
      if (userRules.isEmpty && q.isEmpty)
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
          child: Text(
            'No rules of your own yet.',
            style: TextStyle(color: scheme.onSurfaceVariant),
          ),
        ),
      if (builtinRules.isNotEmpty)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
          child: FrostedPanel(
            radius: BorderRadius.circular(AppRadius.card),
            // TalkBack says whether the fold is open. Merged, so the state
            // sits on the tile's own node rather than one above it.
            child: MergeSemantics(
              child: Semantics(
                button: true,
                expanded: builtinsShown,
                child: ListTile(
                  leading: const CircleAvatar(
                    child: Icon(Icons.format_list_bulleted, size: 20),
                  ),
                  title: Text('Built-in rules · ${builtinRules.length}'),
                  subtitle: Text(
                    [
                      'Common words such as restaurant, petrol and pharmacy. '
                          'Checked after yours.',
                      if (quietBuiltins > 0)
                        '$quietBuiltins matched nothing in 6 months.',
                    ].join(' '),
                  ),
                  trailing: AnimatedRotation(
                    turns: builtinsShown ? 0 : 0.5,
                    duration: motionDuration(
                      context,
                      const Duration(milliseconds: 200),
                    ),
                    child: const Icon(Icons.expand_less),
                  ),
                  onTap: _toggleBuiltins,
                ),
              ),
            ),
          ),
        ),
      if (builtinsShown) ...builtinRules.map(tile),
      _restoreBuiltinsButton(),
    ];
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
          // Rebuild on every controller change so the ✕ appears with the
          // first keystroke, not a rebuild late (same fix as the ledger
          // search).
          child: ValueListenableBuilder<TextEditingValue>(
            valueListenable: _searchCtrl,
            builder: (context, value, _) => TextField(
              controller: _searchCtrl,
              onChanged: (v) => setState(() => _search = v),
              decoration: InputDecoration(
                hintText: 'Search patterns and categories',
                prefixIcon: const Icon(Icons.search),
                isDense: true,
                suffixIcon: value.text.isEmpty
                    ? null
                    : IconButton(
                        tooltip: 'Clear search',
                        icon: const Icon(Icons.clear),
                        onPressed: () {
                          _searchCtrl.clear();
                          setState(() => _search = '');
                        },
                      ),
              ),
            ),
          ),
        ),
        if (_selecting)
          _RuleSelectionBar(
            count: _selected.length,
            canMerge: _canMerge(visible),
            onMerge: () => _mergeSelected(context.read<FinanceProvider>()),
            onClose: () => setState(_selected.clear),
          ),
        Expanded(
          // The list always holds the Restore button, so an empty search
          // is told by its two sections.
          child: q.isNotEmpty && userRules.isEmpty && builtinRules.isEmpty
              ? const Center(
                  child: Padding(
                    padding: EdgeInsets.all(32),
                    child: Text(
                      'Nothing matches your search.',
                      textAlign: TextAlign.center,
                    ),
                  ),
                )
              : ListView.builder(
                  padding: const EdgeInsets.only(bottom: 120),
                  itemCount: items.length,
                  itemBuilder: (context, i) => items[i],
                ),
        ),
      ],
    );
  }
}

/// Contextual bar shown while rules are multi-selected: count + one action,
/// merge. Merge stays disabled until the selection is 2+ rules of one
/// category (a cross-category merge would change what the rules do).
class _RuleSelectionBar extends StatelessWidget {
  final int count;
  final bool canMerge;
  final VoidCallback onMerge;
  final VoidCallback onClose;

  const _RuleSelectionBar({
    required this.count,
    required this.canMerge,
    required this.onMerge,
    required this.onClose,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
      child: FrostedPanel(
        radius: BorderRadius.circular(16),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
          child: Row(
            children: [
              IconButton(
                tooltip: 'Clear selection',
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.close, size: 20),
                onPressed: onClose,
              ),
              Text(
                '$count',
                style: TextStyle(
                  fontWeight: FontWeight.w700,
                  color: accentTextColor(context),
                ),
              ),
              const Spacer(),
              // Tooltip on the wrapper, not the button: a disabled
              // IconButton doesn't show its own tooltip, and the "why is
              // this disabled" case is exactly when guidance is needed.
              Tooltip(
                message: canMerge
                    ? 'Merge into one rule (conditions OR-chained)'
                    : 'Select 2+ rules with the same category to merge',
                child: TextButton.icon(
                  icon: const Icon(Icons.merge_type, size: 20),
                  label: const Text('Merge'),
                  onPressed: canMerge ? onMerge : null,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// An [UppercaseSectionHeader] followed by an [InfoTip], keeping the plain
/// header's left inset and close to its height.
class _TipHeader extends StatelessWidget {
  final String label;
  final InfoTip tip;
  const _TipHeader({required this.label, required this.tip});

  @override
  Widget build(BuildContext context) => Padding(
    // The plain header's 20/6 vertical inset, less the 4dp the tip label
    // adds above and below the text.
    padding: const EdgeInsets.fromLTRB(20, 16, 20, 2),
    // Left-aligned: stretched across the row, the whole width would open
    // the tip.
    child: Align(
      alignment: Alignment.centerLeft,
      child: InfoLabel(
        label: UppercaseSectionHeader(label, padding: EdgeInsets.zero),
        tip: tip,
      ),
    ),
  );
}

/// "↑ Food & Dining (expense)" / "↓ Salary (income)".
String _arrowLabel(TxCategory c) =>
    '${c.type == TxType.income ? '↓' : '↑'} ${c.label} '
    '(${c.type == TxType.income ? 'income' : 'expense'})';

/// What a rule's row says under its first condition: how many more it has,
/// the category or categories, and what else it sets. A pair's two rules
/// read as one.
List<String> _ruleFacts(ClassifierRule rule, ClassifierRule? sib) {
  final cat = rule.isSpamRule ? null : categoryById(rule.categoryId);
  final sibCat = sib == null ? null : categoryById(sib.categoryId);
  final payee = _pairPayeeSet(rule, sib);
  final tags = _pairTags(rule, sib);
  return [
    if (rule.patterns.length > 1)
      'or ${rule.patterns.length - 1} more condition'
          '${rule.patterns.length == 2 ? '' : 's'}',
    if (cat == null)
      'Spam, never imported'
    else if (sibCat != null) ...[
      // Expense side first, whichever rule owns the tile.
      for (final c in [cat, sibCat])
        if (c.type == TxType.expense) _arrowLabel(c),
      for (final c in [cat, sibCat])
        if (c.type == TxType.income) _arrowLabel(c),
    ] else
      '→ ${cat.label} '
          '(${cat.type == TxType.income ? 'income' : 'expense'})',
    // The Paid to and tags it also sets; on a pair, either rule's. One
    // income rule calls its Paid to Received from, as its editor does.
    if (cat != null && (payee.isNotEmpty || tags.isNotEmpty))
      'sets ${ruleExtrasLabel(payee, tags, payeeWord: _rulePayeeWord(rule.categoryId, sib?.categoryId))}',
  ];
}

class _RuleTile extends StatelessWidget {
  final ClassifierRule rule;

  /// The opposite-direction twin (see [directionSiblingOf]); the tile then
  /// reads as one rule pair and edits/deletes both.
  final ClassifierRule? sibling;

  /// What the rule reaches ([_ruleUseOf], a pair's two rules as one), and
  /// the clock its age is told against. Handed in, never read here: the
  /// provider's map costs one rule match per SMS row. Null while no rule
  /// has any match, with no alert history or after a restore (restored
  /// rows carry no alert text): every row would read "No payments yet",
  /// so the row leaves the line out.
  final RuleUse? use;
  final DateTime now;
  final bool selectionMode;
  final bool selected;
  final VoidCallback onToggleSelect;

  const _RuleTile({
    super.key,
    required this.rule,
    this.sibling,
    required this.use,
    required this.now,
    required this.selectionMode,
    required this.selected,
    required this.onToggleSelect,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isSpam = rule.isSpamRule;
    final cat = isSpam ? null : categoryById(rule.categoryId);
    final sib = sibling;
    final use = this.use;
    final last = use?.last;
    final selectMotion = motionDuration(
      context,
      const Duration(milliseconds: 160),
    );

    return ListTile(
      onTap: selectionMode
          ? onToggleSelect
          : () => showRuleDialog(context, existing: rule, sibling: sib),
      onLongPress: onToggleSelect,
      selected: selected,
      selectedColor: accentTextColor(context),
      // The avatar flips to a check when picked (TransactionTile precedent —
      // clearer than a checkbox column that reflows the whole list). Same
      // motion as the transaction tile: the fill eases over and the glyphs
      // swap with a small pop. An AnimatedContainer rather than a
      // CircleAvatar, whose built-in fade ignores Remove animations.
      leading: AnimatedContainer(
        duration: selectMotion,
        curve: Curves.easeOutCubic,
        width: 40,
        height: 40,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: selected
              ? scheme.primary.withValues(alpha: 0.18)
              : isSpam
              ? scheme.error.withValues(alpha: 0.12)
              : cat!.color.withValues(alpha: 0.15),
        ),
        child: AnimatedSwitcher(
          duration: selectMotion,
          switchInCurve: Curves.easeOutCubic,
          switchOutCurve: Curves.easeInCubic,
          transitionBuilder: (child, animation) => FadeTransition(
            opacity: animation,
            child: ScaleTransition(
              scale: Tween(begin: 0.6, end: 1.0).animate(animation),
              child: child,
            ),
          ),
          // A pair shows its own (primary) rule's category like any rule;
          // the subtitle names both directions.
          child: selected
              ? Icon(
                  Icons.check,
                  key: const ValueKey(true),
                  color: scheme.primary,
                  size: 20,
                )
              : Icon(
                  isSpam ? Icons.block : cat!.icon,
                  key: const ValueKey(false),
                  color: isSpam
                      ? scheme.error
                      : categoryGlyphColor(context, cat!.color),
                  size: 20,
                ),
        ),
      ),
      // Patterns pre-filled from an SMS body can be whole sentences — cap
      // the row height instead of letting one rule blow out the list. With
      // several OR-conditions, an explicit count beats an ellipsis that
      // hides conditions 3+ without a trace.
      title: Text(
        rule.patterns.length > 1
            ? 'contains "${rule.patterns.first}"'
            : 'contains ${rule.patterns.map((p) => '"$p"').join()}',
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          // Where the line wraps it breaks after a dot, each part whole
          // ([FactsText]): "sets Paid to, 2 tags" is not split at "2".
          FactsText(_ruleFacts(rule, sib)),
          // What the rule reaches, in the subtitle's own style. Not on a
          // spam rule: the alerts it matches are never kept. Not while no
          // rule has any match either ([use]).
          if (!isSpam && use != null)
            if (last == null)
              const Text('No payments yet')
            else if (_ruleQuiet(last, now))
              // The marker carries the colour, the words stay plain, and
              // the words alone are read out.
              Row(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  ExcludeSemantics(
                    // The empty text is one line tall: the marker sits
                    // mid-line on the first line however the words wrap.
                    child: Stack(
                      alignment: Alignment.center,
                      children: [
                        const Text(''),
                        Icon(
                          Icons.error_outline,
                          size: 14,
                          color: AppColors.of(context).orange,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 4),
                  const Flexible(child: Text('No match in 6 months')),
                ],
              )
            else
              FactsText([
                '${use.count} payment${use.count == 1 ? '' : 's'}',
                'latest ${fmtAgo(last, now: now)}',
              ]),
        ],
      ),
      // Tap edits, and Delete lives in the editor. No chevron while
      // selecting, where a tap ticks the row, or at large text, where the
      // words need the width.
      trailing: selectionMode ? null : rowChevron(context),
    );
  }
}

/// Deletes [rule] and its twin [sib] at once, with Undo. The toast shows
/// first: the delete rebuilds the list, which unmounts the row whose
/// [context] this is.
void _deleteRuleWithUndo(
  BuildContext context,
  ClassifierRule rule,
  ClassifierRule? sib,
) {
  final finance = context.read<FinanceProvider>();
  // Position = match priority; Undo must put each back where it was.
  // Indexes are captured before either delete and restored lowest-first so
  // the second insert lands right.
  final all = finance.rules;
  final index = all.indexWhere((r) => r.id == rule.id);
  final sibIndex = sib == null ? -1 : all.indexWhere((r) => r.id == sib.id);
  // patterns.first, not the raw stored string: the '|' encoding is an
  // implementation detail users never typed.
  showUndoSnackBar(
    context,
    'Deleted rule${sib == null ? '' : ' pair'} '
    '"${rule.patterns.firstOrNull ?? rule.pattern}"'
    '${rule.patterns.length > 1 ? ' (+${rule.patterns.length - 1})' : ''}',
    () {
      if (sib == null) {
        finance.restoreRule(rule, index);
      } else if (sibIndex < index) {
        finance.restoreRule(sib, sibIndex);
        finance.restoreRule(rule, index);
      } else {
        finance.restoreRule(rule, index);
        finance.restoreRule(sib, sibIndex);
      }
    },
    icon: Icons.delete_outline,
    tone: AppToastTone.removal,
  );
  finance.deleteRule(rule.id);
  if (sib != null) finance.deleteRule(sib.id);
}

// ── Import tab ───────────────────────────────────────────────────────────────

/// Shows every criterion the SMS importer applies: the fixed structural
/// checks (read-only) and the editable ignore/spam-signal rules, led by the
/// message tester.
/// The sender codes the user added as a bank, or said are none.
List<ImportRule> bankSenderRules(FinanceProvider finance) => [
  for (final r in finance.importRules)
    if (r.kind == ImportRuleKind.bankSender ||
        r.kind == ImportRuleKind.notBankSender)
      r,
];

/// The structural criteria that are code, not data.
const _coreChecks = [
  (
    Icons.account_balance,
    'Sender must look like a bank or payment app '
        '(DLT ids like VM-HDFCBK, or brand names for '
        'notification-captured alerts).',
  ),
  (Icons.currency_rupee, 'The message must state an amount in Rs, INR or ₹.'),
  (
    Icons.swap_vert,
    'It must contain a debit verb (debited, spent, paid…) or a '
        'credit verb (credited, received…).',
  ),
  (
    Icons.credit_card,
    'Credit-card bill payments import on both sides: the bank '
        'debit as a "Card bill" expense, the card confirmation as a '
        '"Card payment" income. The two cancel out.',
  ),
];

class _ImportTab extends StatefulWidget {
  @override
  State<_ImportTab> createState() => _ImportTabState();
}

class _ImportTabState extends State<_ImportTab> {
  /// Whether the core checks show under their fold row. Folded on each
  /// visit and never stored.
  bool _checksOpen = false;

  @override
  Widget build(BuildContext context) {
    final finance = context.watch<FinanceProvider>();
    final rules = finance.importRules;
    final ignoreRules = rules
        .where((r) => r.kind == ImportRuleKind.ignore)
        .toList();
    final spamRules = rules
        .where((r) => r.kind == ImportRuleKind.spamSignal)
        .toList();
    if (watchNewLook(context)) return _look(context, ignoreRules, spamRules);
    final senderRules = bankSenderRules(finance);

    Widget header(String label) => UppercaseSectionHeader(label);

    final items = <Widget>[
      const _TestMessageCard(),
      _CoreChecksCard(
        open: _checksOpen,
        onToggle: () => setState(() => _checksOpen = !_checksOpen),
      ),
      header('Ignored when containing'),
      if (ignoreRules.isEmpty)
        const EmptyState(
          compact: true,
          icon: Icons.filter_alt_off_outlined,
          message: 'No ignore rules. Every bank alert imports.',
        ),
      ...ignoreRules.map((r) => _ImportRuleTile(rule: r)),
      const _TipHeader(
        label: 'Flagged as spam when containing',
        tip: InfoTip(
          title: 'Flagged as spam when containing',
          message:
              'Flagged messages are still imported, but held in the '
              'suspected spam queue for review. If one of your own rules '
              'matches a message when it is imported, the flag is cleared.',
          link: InfoLink(
            prompt: 'Something flagged by mistake?',
            label: 'Review suspected spam',
            onTap: goReview,
          ),
        ),
      ),
      if (spamRules.isEmpty)
        const EmptyState(
          compact: true,
          icon: Icons.report_off_outlined,
          message: 'No spam signals. Nothing gets flagged for review.',
        ),
      ...spamRules.map((r) => _ImportRuleTile(rule: r)),
      const _TipHeader(
        label: 'Bank senders',
        tip: InfoTip(
          title: 'Bank senders',
          message:
              'Bank SMS come from a sender code such as AD-HDFCBK-S. The app '
              'knows the big banks\' codes. A code added here imports like '
              'theirs; one marked "Not a bank" stays skipped and is never '
              'suggested on the Overview again.',
        ),
      ),
      ...senderRules.map((r) => _SenderRuleTile(rule: r)),
      Padding(
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 0),
        child: Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            icon: const Icon(Icons.add),
            label: const Text('Add bank sender'),
            onPressed: () => _addBankSender(context),
          ),
        ),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
        child: Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            icon: const Icon(Icons.settings_backup_restore),
            label: const Text('Restore defaults'),
            onPressed: () => _confirmRestoreDefaults(context),
          ),
        ),
      ),
    ];
    return ListView.builder(
      padding: const EdgeInsets.only(bottom: 120),
      itemCount: items.length,
      itemBuilder: (context, i) => items[i],
    );
  }

  Future<void> _confirmRestoreDefaults(BuildContext context) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Restore default criteria?'),
        content: const Text(
          'Deleted or edited built-in ignore phrases and spam signals are '
          'reset to their defaults. Rules you created yourself are kept.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Restore'),
          ),
        ],
      ),
    );
    if (ok == true && context.mounted) {
      await context.read<FinanceProvider>().restoreDefaultImportRules();
    }
  }
}

const _testTip =
    'Shows what the parser does with the pasted text. It is '
    'more lenient about senders than the real inbox scan and '
    'does not check for duplicates, so a real import can '
    'still skip the message.';

/// The Import tab's first card: opens the message tester, which shows what
/// import would do with a pasted SMS.
class _TestMessageCard extends StatelessWidget {
  const _TestMessageCard();

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
      child: FrostedPanel(
        radius: BorderRadius.circular(AppRadius.card),
        child: ListTile(
          leading: const CircleAvatar(
            child: Icon(Icons.science_outlined, size: 20),
          ),
          // Left-aligned in the title slot: stretched, the whole width
          // would open the tip.
          title: const Align(
            alignment: Alignment.centerLeft,
            child: InfoLabel(
              icon: true,
              label: Text('Test a message'),
              tip: InfoTip(title: 'Test a message', message: _testTip),
            ),
          ),
          subtitle: const Text('Paste a bank SMS to see what import would do'),
          trailing: OutlinedButton(
            onPressed: () => _showTestMessageSheet(context),
            child: const Text('Test'),
          ),
          onTap: () => _showTestMessageSheet(context),
        ),
      ),
    );
  }
}

/// The structural criteria that are code, not data, shown so the whole
/// import decision is visible in one place. Folded to its header row until
/// [onToggle] opens it.
class _CoreChecksCard extends StatelessWidget {
  final bool open;
  final VoidCallback onToggle;

  const _CoreChecksCard({required this.open, required this.onToggle});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    Widget check(IconData icon, String text) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18, color: scheme.primary),
          const SizedBox(width: 10),
          Expanded(child: Text(text)),
        ],
      ),
    );

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      child: FrostedPanel(
        radius: BorderRadius.circular(AppRadius.card),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // TalkBack says whether the fold is open. Merged, so the state
            // sits on the tile's own node rather than one above it.
            MergeSemantics(
              child: Semantics(
                button: true,
                expanded: open,
                child: ListTile(
                  leading: const CircleAvatar(
                    child: Icon(Icons.fact_check_outlined, size: 20),
                  ),
                  title: const Text('Core checks · 4'),
                  subtitle: const Text(
                    'Always applied: sender, amount, debit or credit word',
                  ),
                  trailing: AnimatedRotation(
                    turns: open ? 0 : 0.5,
                    duration: motionDuration(
                      context,
                      const Duration(milliseconds: 200),
                    ),
                    child: const Icon(Icons.expand_less),
                  ),
                  onTap: onToggle,
                ),
              ),
            ),
            // Built only while it shows: folded, as on each visit, the
            // checks cost nothing.
            AnimatedFold.lazy(
              collapsed: !open,
              builder: (_) => Padding(
                padding: const EdgeInsets.fromLTRB(
                  AppSpace.card,
                  0,
                  AppSpace.card,
                  AppSpace.card,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (final (icon, text) in _coreChecks) check(icon, text),
                    const SizedBox(height: 8),
                    Text(
                      'Changes below apply to future scans. To re-evaluate old '
                      'messages, run Import from SMS with a date range.',
                      style: TextStyle(
                        color: scheme.onSurfaceVariant,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ImportRuleTile extends StatelessWidget {
  final ImportRule rule;
  const _ImportRuleTile({required this.rule});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isIgnore = rule.kind == ImportRuleKind.ignore;
    final color = isIgnore ? scheme.error : AppColors.of(context).orange;

    return ListTile(
      onTap: () => _showImportRuleDialog(context, existing: rule),
      leading: CircleAvatar(
        backgroundColor: color.withValues(alpha: 0.12),
        child: Icon(
          isIgnore ? Icons.block : Icons.flag_outlined,
          color: color,
          size: 20,
        ),
      ),
      title: Text(
        'contains "${rule.pattern}"',
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Text(
        isIgnore
            ? 'Ignored, never imported'
            : 'Flagged for individual review, still imported',
      ),
      // Tap edits, and Delete lives in the editor.
      trailing: rowChevron(context),
    );
  }
}

/// A sender code the user chose: imported as a bank, or not a bank. Delete
/// forgets the choice, with Undo.
class _SenderRuleTile extends StatelessWidget {
  final ImportRule rule;
  const _SenderRuleTile({required this.rule});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final bank = rule.kind == ImportRuleKind.bankSender;
    final color = bank ? scheme.primary : scheme.onSurfaceVariant;
    return ListTile(
      leading: CircleAvatar(
        backgroundColor: color.withValues(alpha: 0.12),
        child: Icon(
          bank ? Icons.account_balance_outlined : Icons.block,
          color: color,
          size: 20,
        ),
      ),
      title: Text(rule.pattern),
      subtitle: Text(
        bank ? 'Imported as a bank' : 'Not a bank, never suggested',
      ),
      trailing: IconButton(
        tooltip: 'Remove',
        icon: const Icon(Icons.delete_outline),
        onPressed: () => _deleteImportRuleWithUndo(context, rule),
      ),
    );
  }
}

/// Asks for a DLT sender code ("TMBANK" from AD-TMBANK-S) and imports from
/// it as a bank from the next scan.
Future<void> _addBankSender(BuildContext context) async {
  final finance = context.read<FinanceProvider>();
  final code = await showDialog<String>(
    context: context,
    builder: (_) => const _BankSenderDialog(),
  );
  if (code == null) return;
  await finance.chooseSender(code, bank: true);
}

class _BankSenderDialog extends StatefulWidget {
  const _BankSenderDialog();

  @override
  State<_BankSenderDialog> createState() => _BankSenderDialogState();
}

class _BankSenderDialogState extends State<_BankSenderDialog> {
  final _ctrl = TextEditingController();

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  /// The code typed, whole sender ids accepted ("AD-TMBANK-S" → "TMBANK").
  /// Only with a hyphen: a bare "TMBANK" also has a sender id's shape, and
  /// would lose its first two letters as the operator prefix.
  String get _code {
    final raw = _ctrl.text.trim().toUpperCase();
    return raw.contains('-') ? SmsTxnParser.dltCodeOf(raw) ?? raw : raw;
  }

  String? get _error {
    final c = _code;
    if (c.isEmpty) return null;
    if (!RegExp(r'^[A-Z0-9]{3,9}$').hasMatch(c)) {
      return '3 to 9 letters or digits, such as TMBANK';
    }
    if (SmsTxnParser.senderLooksFinancial('AD-$c')) {
      return 'SMS from $c already import';
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final error = _error;
    final valid = _code.isNotEmpty && error == null;
    return AlertDialog(
      title: const Text('Add bank sender'),
      content: TextField(
        controller: _ctrl,
        autofocus: true,
        textCapitalization: TextCapitalization.characters,
        onChanged: (_) => setState(() {}),
        decoration: InputDecoration(
          labelText: 'Sender code',
          hintText: 'TMBANK',
          helperText: 'The middle part of the sender, as in AD-TMBANK-S',
          helperMaxLines: 2,
          errorText: error,
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: valid ? () => Navigator.pop(context, _code) : null,
          child: const Text('Add'),
        ),
      ],
    );
  }
}

/// Deletes [rule] with Undo. The toast shows first: the delete rebuilds
/// the list, which unmounts the row whose [context] this is.
void _deleteImportRuleWithUndo(BuildContext context, ImportRule rule) {
  final finance = context.read<FinanceProvider>();
  final index = finance.importRules.indexWhere((r) => r.id == rule.id);
  showUndoSnackBar(
    context,
    'Deleted rule "${rule.pattern}"',
    () => finance.restoreImportRule(rule, index),
    icon: Icons.delete_outline,
    tone: AppToastTone.removal,
  );
  finance.deleteImportRule(rule.id);
}

// ── Transactions tab ─────────────────────────────────────────────────────────

class _TransactionsTab extends StatefulWidget {
  @override
  State<_TransactionsTab> createState() => _TransactionsTabState();
}

class _TransactionsTabState extends State<_TransactionsTab> {
  String _search = '';
  final _searchCtrl = TextEditingController();
  Timer? _searchDebounce;

  /// The row just recategorised. It shows "Make rule" until another row is
  /// moved, the rule is made, or the move is undone: the toast has room for
  /// Undo only.
  String? _ruleOfferId;

  /// Moves [before] to [categoryId], with Undo. Runs here, not in the row:
  /// a search filter can unmount the row while the picker is open.
  Future<void> _recategorise(Tx before, String categoryId) async {
    if (categoryId == before.categoryId) return;
    final finance = context.read<FinanceProvider>();
    // Reclassifying also rewrites tx.type: the category's own type is
    // authoritative, which keeps transfer categories (either direction)
    // consistent with the app-wide `tx.type == category.type` invariant.
    final c = categoryById(categoryId);
    if (finance.refundStopsMove(before, c.id)) {
      showAppToast(context, kRefundStopsPaidBack);
      return;
    }
    // A transfer leg moved out of the transfer categories unlinks its
    // partner too, so Undo puts both back.
    final partner = finance.pairPartnerOf(before);
    await finance.updateTransaction(before.movedTo(c));
    if (!mounted) return;
    setState(() => _ruleOfferId = before.id);
    showUndoSnackBar(context, 'Moved to ${c.label}', () {
      // The snapshot also restores the row's earlier "set by hand" flag.
      finance.restoreEditedTransactions([before, ?partner]);
      if (mounted && _ruleOfferId == before.id) {
        setState(() => _ruleOfferId = null);
      }
    }, icon: Icons.category_outlined);
  }

  /// Opens the rule dialog from the row's message, set to its new category.
  Future<void> _makeRule(Tx tx) {
    setState(() => _ruleOfferId = null);
    return showRuleDialog(
      context,
      patternSuggestion: rulePatternFor(tx),
      categorySuggestion: tx.categoryId,
    );
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _searchCtrl.dispose();
    super.dispose();
  }

  /// Filtering re-runs over the whole ledger, so wait for a pause in typing
  /// rather than doing it per keystroke.
  void _onSearchChanged(String v) {
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 250), () {
      if (mounted) setState(() => _search = v);
    });
  }

  /// The rows the search last found, and the ledger revision and query they
  /// were found for: a recategorise tap rebuilds this tab twice (the edit,
  /// then the Make rule offer), and only the first changes the ledger.
  List<Tx> _found = const [];
  Object? _foundRevision;
  String? _foundQuery;

  @override
  Widget build(BuildContext context) {
    final finance = context.watch<FinanceProvider>();
    final all = finance.transactions;
    // The ledger search's matching: the note, payee, SMS, sender, category,
    // account, merchant and its alias, tags, people on a split, the payer
    // of a repayment and the amount.
    final q = normalizeSearchText(_search);
    if (q.isNotEmpty &&
        (!identical(_foundRevision, finance.revision) || _foundQuery != q)) {
      final alias = finance.merchantAlias;
      _found = all
          .where(
            (t) => rowSearchText(
              t,
              accountName: finance.accountForKey(t.acctKey)?.displayName,
              alias: alias,
            ).contains(q),
          )
          .toList();
      _foundRevision = finance.revision;
      _foundQuery = q;
    }
    final txs = q.isEmpty ? all : _found;

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
          child: TextField(
            controller: _searchCtrl,
            onChanged: _onSearchChanged,
            decoration: InputDecoration(
              hintText: 'Search transactions',
              prefixIcon: const Icon(Icons.search),
              isDense: true,
              suffixIcon: _searchCtrl.text.isEmpty
                  ? null
                  : IconButton(
                      tooltip: 'Clear search',
                      icon: const Icon(Icons.clear),
                      onPressed: () {
                        _searchDebounce?.cancel();
                        _searchCtrl.clear();
                        setState(() => _search = '');
                      },
                    ),
            ),
          ),
        ),
        // The long-press gesture is this tab's whole point and nothing else
        // hints at it — the FAB is hidden here and both gestures are
        // otherwise unlabelled.
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
          // The icon, not a dotted label: the label is a whole instruction
          // sentence.
          child: InfoLabel(
            icon: true,
            label: Text(
              'Tap to recategorise · long-press to make a rule from a message.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            tip: const InfoTip(
              title: 'Tap to recategorise',
              message:
                  'Picking a category also switches the row to that '
                  "category's direction and marks it as set by hand, so "
                  'rules will not change it again.',
              link: InfoLink(
                prompt: 'Transactions not classified right?',
                label: 'Set up transaction rules',
                onTap: goCockpitRules,
              ),
            ),
          ),
        ),
        Expanded(
          child: txs.isEmpty
              ? Center(
                  child: SingleChildScrollView(
                    child: all.isEmpty
                        ? const EmptyState(
                            icon: Icons.receipt_long_outlined,
                            message: 'No confirmed transactions yet.',
                          )
                        : const EmptyState(
                            icon: Icons.search_off,
                            message: 'Nothing matches your search.',
                          ),
                  ),
                )
              : ListView.builder(
                  padding: const EdgeInsets.fromLTRB(0, 4, 0, 88),
                  itemCount: txs.length,
                  itemBuilder: (context, i) => _ClassificationTile(
                    tx: txs[i],
                    named: finance.rowTitleFor(txs[i]),
                    offerRule: txs[i].id == _ruleOfferId,
                    onPicked: _recategorise,
                    onMakeRule: _makeRule,
                  ),
                ),
        ),
      ],
    );
  }
}

/// The pattern a rule made from [tx] starts with: the first line of its SMS
/// (or of the note, for manual rows), since rules match against the SMS
/// text. '|' is the stored OR separator, so a prefill carrying one (common
/// in UPI alerts) would open the dialog already in its error state; it is
/// cut at the pipe, and the fragment before it is still a valid substring.
String rulePatternFor(Tx tx) =>
    tx.smsText.split('\n').first.split('|').first.trim();

/// One Results row: the merchant first, as the ledger names it, then the
/// category and date under it.
class _ClassificationTile extends StatelessWidget {
  final Tx tx;

  /// What the row leads with ([FinanceProvider.rowTitleFor]); null when
  /// the row names no merchant, payee or note, and its category leads.
  final String? named;

  /// Shows "Make rule" under the row: it was just recategorised.
  final bool offerRule;
  final Future<void> Function(Tx before, String categoryId) onPicked;
  final Future<void> Function(Tx tx) onMakeRule;

  const _ClassificationTile({
    required this.tx,
    required this.named,
    required this.offerRule,
    required this.onPicked,
    required this.onMakeRule,
  });

  @override
  Widget build(BuildContext context) {
    final cat = tx.category;
    final isIncome = tx.type == TxType.income;
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    // Green in, red out, plain for a transfer: the Transactions rows' rule.
    final amountColor = moneyColor(
      context,
      type: tx.type,
      transfer: cat.isTransfer,
    );

    // The merchant, not the raw SMS, as the ledger reads; the category,
    // which a tap changes, leads the line under it. The category alone
    // leads when nothing names the merchant.
    final title = named ?? cat.label;
    final date = fmtDateCompact(tx.date);
    final details = named == null ? date : '${cat.label} · $date';
    final canMakeRule = offerRule && rulePatternFor(tx).isNotEmpty;
    // Large text: no icon, and the amount moves under the date, so the
    // words get the row's width (at 320dp and 2x text the title read "Tra…").
    final large = isLargeTextScale(context);
    final amount = Text(
      '${isIncome ? '+' : '−'}${fmtMoney(tx.amount)}',
      style: TextStyle(
        color: amountColor,
        fontWeight: FontWeight.w700,
        fontSize: 15,
      ),
    );

    // No swipe-to-delete, matching TransactionTile — deleting lives in the
    // edit flows (with Undo).
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      child: FrostedPanel(
        radius: BorderRadius.circular(16),
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: () => _showCategoryPicker(context),
          onLongPress: () => _showRuleFromTransaction(context),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    if (!large) ...[
                      // Rounded-square category icon
                      Container(
                        width: 44,
                        height: 44,
                        decoration: BoxDecoration(
                          color: cat.color.withValues(alpha: 0.15),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Icon(
                          cat.icon,
                          color: categoryGlyphColor(context, cat.color),
                          size: 22,
                        ),
                      ),
                      const SizedBox(width: 12),
                    ],
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            title,
                            maxLines: large ? 3 : 1,
                            overflow: TextOverflow.ellipsis,
                            style: textTheme.bodyMedium?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 2),
                          // The amount stays on the right in its money colour,
                          // so the line under the title is the category and
                          // date.
                          Text(
                            details,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: textTheme.bodySmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                          if (large)
                            Padding(
                              padding: const EdgeInsets.only(top: 4),
                              child: amount,
                            ),
                        ],
                      ),
                    ),
                    if (!large) ...[
                      const SizedBox(width: 12),
                      // Width-capped like TransactionTile: shrink extreme
                      // figures instead of overflowing the row.
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 140),
                        child: FittedBox(fit: BoxFit.scaleDown, child: amount),
                      ),
                    ],
                  ],
                ),
                // Its own line under the text, lined up with the title: in
                // the text column at 320dp and 2x text it had room for a
                // letter or two. Large text has no icon to line up with.
                if (canMakeRule)
                  Padding(
                    padding: EdgeInsets.only(left: large ? 0 : 56),
                    // No icon: at 2x text its width wrapped the label.
                    child: TextButton(
                      style: TextButton.styleFrom(
                        padding: EdgeInsets.zero,
                        minimumSize: const Size(48, 48),
                      ),
                      onPressed: () => onMakeRule(tx),
                      child: const Text('Make rule'),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// Category picker — tap to reassign. Changing type is allowed since SMS
  /// imports sometimes miscategorise income vs expense.
  Future<void> _showCategoryPicker(BuildContext context) async {
    final result = await showPickerSheet<String>(
      context: context,
      title: 'Category',
      items: _categoryPickerItems(context, includeSpam: false),
      selected: tx.categoryId,
    );
    final id = result?.value;
    if (id == null) return;
    await onPicked(tx, id);
  }

  /// Long-press shortcut: opens the rule dialog with the transaction body
  /// pre-filled as the pattern and the row's own category, making it easy
  /// to codify a manual correction. A row with no text to match opens
  /// nothing, as Make rule does.
  Future<void> _showRuleFromTransaction(BuildContext context) async {
    final pattern = rulePatternFor(tx);
    if (pattern.isEmpty) return;
    await showRuleDialog(
      context,
      patternSuggestion: pattern,
      categorySuggestion: isToSortCategory(tx.categoryId)
          ? null
          : tx.categoryId,
    );
  }
}

// ── Shared dialog helpers ─────────────────────────────────────────────────────

/// Sectioned category rows for anchored pickers: Expenses / Income /
/// Transfers, led by the Spam pseudo-category when classifying, so it is
/// never a row to scroll past. To sort is left out: a rule always names a
/// real category.
List<PickerItem<String>> _categoryPickerItems(
  BuildContext context, {
  bool includeSpam = true,
}) => [
  if (includeSpam)
    PickerItem(
      value: kSpamCategoryId,
      label: 'Spam: never import',
      leading: Icon(
        Icons.block,
        color: Theme.of(context).colorScheme.error,
        size: 20,
      ),
    ),
  const PickerItem.header('Expenses'),
  for (final c in allCategories)
    if (c.type == TxType.expense && !c.isTransfer && !isToSortCategory(c.id))
      _categoryPickerItem(c),
  const PickerItem.header('Income'),
  for (final c in allCategories)
    if (c.type == TxType.income && !c.isTransfer && !isToSortCategory(c.id))
      _categoryPickerItem(c),
  const PickerItem.header('Transfers'),
  for (final c in allCategories)
    if (c.isTransfer) _categoryPickerItem(c),
];

PickerItem<String> _categoryPickerItem(TxCategory c) => PickerItem(
  value: c.id,
  label: c.label,
  leading: Icon(c.icon, color: c.color, size: 20),
);

/// What Test a message found: a one-line [headline], then the rows the
/// import would fill, each left out when it has no value. [held] marks a
/// suspected spam message the import holds for review.
typedef _TestVerdict = ({
  String headline,
  bool rejected,
  bool held,
  List<(String, String)> rows,
});

/// Runs [sender] and [body] through the importer's checks and the user's
/// rules, as an import would. An empty [sender] is not checked: the body
/// is tested as if a bank sent it.
_TestVerdict _testVerdict(FinanceProvider finance, String sender, String body) {
  final noSender = sender.isEmpty;
  // Any recognised bank code passes the sender check; its bank is never
  // shown (the Account row drops it below).
  final from = noSender ? 'VM-HDFCBK' : sender;
  final explained = SmsTxnParser.explain(
    from,
    body,
    DateTime.now(),
    ignorePhrases: finance.ignorePhrases,
    spamSignals: finance.spamSignals,
  );
  if (!explained.startsWith('Imports as')) {
    return (
      headline: explained.split('\n').first,
      rejected: true,
      held: false,
      rows: const [],
    );
  }
  final parsed = SmsTxnParser.parse(
    from,
    body,
    DateTime.now(),
    relaxedSender: true,
    ignorePhrases: finance.ignorePhrases,
    spamSignals: finance.spamSignals,
  );
  // The provider layer applies classifier rules on import: walk them
  // exactly like _matchRule does so the verdict shows the real outcome,
  // including matches that are SKIPPED for targeting the wrong direction
  // (the tool used to claim a mismatched rule "applies" when the import
  // would ignore it).
  // Every rule the walk meets, skipped ones included, in order.
  final rule = <String>[];
  var dropped = false;
  ClassifierRule? applied;
  String? categoryId = parsed?.categoryId;
  for (final r in finance.rules) {
    if (!r.matches(body)) continue;
    if (r.isSpamRule) {
      rule.add('Dropped by your spam rule "${r.pattern}". Never imported.');
      dropped = true;
      break;
    }
    final target = categoryById(r.categoryId);
    if (parsed != null && target.type != parsed.type) {
      rule.add(
        'Rule "${r.pattern}" matches but targets '
        '${target.type == TxType.income ? 'income' : 'expense'}, so this '
        '${parsed.type == TxType.income ? 'income' : 'expense'} message '
        'skips it. Add a rule for the other direction to classify both '
        'ways.',
      );
      continue;
    }
    rule.add('Rule "${r.pattern}" applies → ${target.label}.');
    categoryId = r.categoryId;
    applied = r;
    break;
  }
  final income = parsed?.type == TxType.income;
  // A spam rule's drop wins: such a message is never imported at all. A
  // rule of the user's own lifts the hold, as the import does; a built-in
  // one does not.
  final held =
      !dropped &&
      (parsed?.spamSuspect ?? false) &&
      !(applied != null && !applied.isBuiltIn);
  // What explain says beyond the rows: how the date was read, the spam
  // signal that matched, and its notes (a brand-name sender, a flipped
  // direction).
  final lines = explained.split('\n');
  final dated = lines.firstWhere(
    (l) => l.startsWith('Dated: '),
    orElse: () => '',
  );
  final timeSource = RegExp(r'\(([^()]*)\)$').firstMatch(dated)?.group(1);
  final signal = RegExp(r'\(matches "(.*)"\)')
      .firstMatch(
        lines.firstWhere(
          (l) => l.startsWith('Flagged as suspected spam'),
          orElse: () => '',
        ),
      )
      ?.group(1);
  final acctKey = parsed?.acctKey;
  return (
    // The same walk as the Rule row, so the two never disagree.
    headline: dropped
        ? 'Not imported: a spam rule matched'
        : held
        ? 'Held for review: looks like spam'
        : income
        ? 'Imports as income'
        : 'Imports as an expense',
    rejected: dropped,
    held: held,
    rows: [
      if (noSender) ('Sender', 'Not checked'),
      if (parsed != null) ...[
        ('Type', income ? 'Income' : 'Expense'),
        ('Amount', fmtMoney(parsed.amount)),
        (
          'Date',
          '${fmtDateMaybeTime(parsed.date)}'
              '${timeSource == null ? '' : ' ($timeSource)'}',
        ),
        if (acctKey != null)
          (
            'Account',
            // With no sender, the digits alone: the stand-in's bank is not
            // the message's.
            '${noSender ? '••${acctKey.substring(acctKey.indexOf(':') + 1)}' : acctKey}'
                '${parsed.isCard ? ' (card)' : ''}',
          ),
        // The alert's Avl Bal, or Avl Lmt on a card.
        if (parsed.balanceAfter case final b?)
          (parsed.isCard ? 'Available limit' : 'Balance', fmtMoney(b)),
        if (parsed.ref case final ref? when ref.isNotEmpty) ('Reference', ref),
      ],
      if (categoryId != null) ('Category', categoryById(categoryId).label),
      if (rule.isNotEmpty) ('Rule', rule.join(' ')),
      if (held && signal != null && signal.isNotEmpty) ('Signal', signal),
      for (final l in lines)
        if (l.startsWith('Note: ')) ('Note', l.substring(6)),
    ],
  );
}

/// Paste any SMS to see exactly how the importer would treat it: which
/// check rejects it, whether it is held for review as suspected spam, or
/// what it imports as (type, amount, date, account, the reported balance,
/// the reference, category and the rule that fires).
///
/// In the new look a page, the verdict large at its top. [sender] and
/// [body] fill it in, tested at once.
Future<void> _showTestMessageSheet(
  BuildContext context, {
  String sender = '',
  String body = '',
}) async {
  final senderCtrl = TextEditingController(text: sender);
  final bodyCtrl = TextEditingController(text: body);
  // Cleared by any edit, so it never describes text no longer there.
  _TestVerdict? verdict = body.trim().isEmpty
      ? null
      : _testVerdict(context.read<FinanceProvider>(), sender.trim(), body);
  // The verdict lands under the fields: Test scrolls to it.
  final verdictKey = GlobalKey();

  await showEditorSheet<void>(
    context,
    page: true,
    builder: (ctx) => DisposeScope(
      disposables: [senderCtrl, bodyCtrl],
      child: StatefulBuilder(
        builder: (ctx, setState) {
          final theme = Theme.of(ctx);
          final scheme = theme.colorScheme;
          final v = verdict;
          final page = isEditorPage(ctx);
          return EditorSheetBody(
            title: 'Test a message',
            footerLabel: 'Test',
            // Disabled on an empty body: a confident verdict about nothing
            // reads as broken.
            onSave: bodyCtrl.text.trim().isEmpty
                ? null
                : () {
                    // With the keyboard up the verdict lands out of sight:
                    // the keyboard goes and the verdict scrolls into view.
                    FocusScope.of(ctx).unfocus();
                    setState(
                      () => verdict = _testVerdict(
                        ctx.read<FinanceProvider>(),
                        senderCtrl.text.trim(),
                        bodyCtrl.text,
                      ),
                    );
                    WidgetsBinding.instance.addPostFrameCallback((_) {
                      final at = verdictKey.currentContext;
                      if (at != null && at.mounted) {
                        Scrollable.ensureVisible(
                          at,
                          duration: const Duration(milliseconds: 200),
                        );
                      }
                    });
                  },
            children: [
              if (page) ...[
                if (v != null)
                  _LookVerdict(v, key: verdictKey)
                else
                  const LookNote(
                    'Paste a bank SMS to see what the app would do with it. '
                    'Nothing is added.',
                  ),
                const SizedBox(height: 12),
              ],
              TextField(
                key: const ValueKey('test-sender'),
                controller: senderCtrl,
                onChanged: (_) => setState(() => verdict = null),
                decoration: const InputDecoration(
                  labelText: 'Sender (optional)',
                  hintText: 'e.g. VM-HDFCBK or "Yes Bank"',
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                key: const ValueKey('test-message'),
                controller: bodyCtrl,
                minLines: 3,
                maxLines: 6,
                onChanged: (_) => setState(() => verdict = null),
                decoration: const InputDecoration(
                  labelText: 'Message text',
                  alignLabelWithHint: true,
                ),
              ),
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerLeft,
                child: ActionChip(
                  key: const ValueKey('test-paste'),
                  avatar: const Icon(Icons.content_paste, size: 18),
                  label: const Text('Paste'),
                  onPressed: () async {
                    final data = await Clipboard.getData(Clipboard.kTextPlain);
                    final text = data?.text;
                    if (text == null || text.isEmpty || !ctx.mounted) return;
                    setState(() {
                      bodyCtrl.text = text;
                      verdict = null;
                    });
                  },
                ),
              ),
              if (page) ...[
                if (v != null)
                  for (final (label, value) in v.rows)
                    LookLine(title: value, sub: label),
                const LookFold(text: _testTip),
              ] else if (v != null) ...[
                const SizedBox(height: 16),
                // Pass or fail lives on the icon; the text stays plain so
                // it never sits on a tint.
                Row(
                  key: verdictKey,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      v.rejected
                          ? Icons.cancel_outlined
                          : v.held
                          ? Icons.warning_amber_rounded
                          : Icons.check_circle_outline,
                      size: 20,
                      color: v.rejected
                          ? scheme.error
                          : v.held
                          ? AppColors.of(ctx).orange
                          : scheme.primary,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        v.headline,
                        key: const ValueKey('test-verdict'),
                        style: theme.textTheme.titleSmall,
                      ),
                    ),
                  ],
                ),
                if (v.rows.isNotEmpty) const SizedBox(height: 8),
                for (final (i, (label, value)) in v.rows.indexed)
                  GroupedSurface(
                    first: i == 0,
                    last: i == v.rows.length - 1,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 10,
                      ),
                      // Label over value: a long rule line wraps under it
                      // at any width.
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            label,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(value, style: theme.textTheme.bodyMedium),
                        ],
                      ),
                    ),
                  ),
              ],
            ],
          );
        },
      ),
    ),
  );
}

Future<void> _showImportRuleDialog(
  BuildContext context, {
  ImportRule? existing,
}) async {
  final patternCtrl = TextEditingController(text: existing?.pattern ?? '');
  var kind = existing?.kind ?? ImportRuleKind.ignore;
  // Delete pops the editor first; the caller's row then deletes with Undo.
  var deleteRequested = false;

  // Same collapse as the rule dialog: matching is a literal substring scan,
  // so an embedded newline from the multiline field could never match a
  // one-line SMS.
  void save(BuildContext ctx) {
    final pattern = _collapseSpaces(patternCtrl.text);
    final finance = ctx.read<FinanceProvider>();
    // The page's messenger: the dialog's goes with it.
    final messenger = ScaffoldMessenger.of(context);
    final newLook = isNewLook(context);
    if (existing == null) {
      finance.addImportRule(pattern, kind);
    } else {
      finance.updateImportRule(existing.copyWith(pattern: pattern, kind: kind));
    }
    Navigator.pop(ctx);
    showAppToastOn(
      messenger,
      existing != null
          ? 'Rule saved'
          : newLook
          ? kind == ImportRuleKind.ignore
                ? 'Messages that say "$pattern" are ignored now'
                : 'Messages that say "$pattern" are held as spam now'
          : kind == ImportRuleKind.ignore
          ? 'Rule added to Ignored when containing'
          : 'Rule added to Flagged as spam when containing',
      tone: AppToastTone.success,
      icon: Icons.rule,
    );
  }

  if (isNewLook(context)) {
    deleteRequested =
        await showEditorSheet<bool>(
          context,
          page: true,
          builder: (_) => DisposeScope(
            disposables: [patternCtrl],
            child: StatefulBuilder(
              builder: (ctx, setState) => _lookImportRule(
                ctx,
                existing: existing,
                pattern: patternCtrl,
                kind: kind,
                onChanged: () => setState(() {}),
                onKind: (k) => setState(() => kind = k),
                onSave: () => save(ctx),
              ),
            ),
          ),
        ) ??
        false;
    if (deleteRequested && existing != null && context.mounted) {
      _deleteImportRuleWithUndo(context, existing);
    }
    return;
  }

  await showDialog(
    context: context,
    builder: (ctx) => DisposeScope(
      disposables: [patternCtrl],
      child: StatefulBuilder(
        builder: (ctx, setState) => AlertDialog(
          title: Text(
            existing == null ? 'New import rule' : 'Edit import rule',
          ),
          // Scrollable: autofocused field + keyboard on a small screen. Top
          // padding keeps the first field's floating label from clipping.
          content: SingleChildScrollView(
            padding: const EdgeInsets.only(top: 8),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(
                  controller: patternCtrl,
                  autofocus: true,
                  // Long phrases pasted from an SMS wrap instead of scrolling
                  // invisibly in a single line.
                  minLines: 2,
                  maxLines: 6,
                  onChanged: (_) => setState(() {}),
                  decoration: const InputDecoration(
                    labelText: 'If the SMS contains…',
                    helperText:
                        'Case-insensitive, matches whole words, '
                        'e.g. "will be debited"',
                  ),
                ),
                // The field's helper line already sits under it; a full 16
                // on top of that left the segment floating apart.
                const SizedBox(height: 12),
                Text('Then', style: Theme.of(ctx).textTheme.labelMedium),
                const SizedBox(height: 4),
                // Two choices in view rather than behind a dropdown; the
                // helper explains the picked one.
                SegmentedButton<ImportRuleKind>(
                  key: const ValueKey('import-rule-kind'),
                  segments: const [
                    ButtonSegment(
                      value: ImportRuleKind.ignore,
                      label: Text('Ignore'),
                    ),
                    ButtonSegment(
                      value: ImportRuleKind.spamSignal,
                      label: Text('Flag as spam'),
                    ),
                  ],
                  selected: {kind},
                  showSelectedIcon: false,
                  onSelectionChanged: (s) => setState(() => kind = s.first),
                ),
                const SizedBox(height: 4),
                Text(
                  kind == ImportRuleKind.ignore
                      ? 'Never imported.'
                      : 'Imported, but held for you to review one by one.',
                  style: Theme.of(ctx).textTheme.bodySmall?.copyWith(
                    color: Theme.of(ctx).colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          actions: [
            if (existing != null)
              TextButton(
                style: TextButton.styleFrom(
                  foregroundColor: Theme.of(ctx).colorScheme.error,
                ),
                onPressed: () {
                  deleteRequested = true;
                  Navigator.pop(ctx);
                },
                child: const Text('Delete'),
              ),
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            // Disabled while the pattern is empty instead of a silent no-op.
            FilledButton(
              onPressed: patternCtrl.text.trim().isEmpty
                  ? null
                  : () => save(ctx),
              child: Text(existing == null ? 'Create' : 'Save'),
            ),
          ],
        ),
      ),
    ),
  );
  if (deleteRequested && existing != null && context.mounted) {
    _deleteImportRuleWithUndo(context, existing);
  }
}

/// Category rows of one money direction only, for the pair's second slot.
List<PickerItem<String?>> _oppositeDirectionItems(TxType type) => [
  const PickerItem<String?>(value: null, label: 'Not for this direction'),
  PickerItem<String?>.header(type == TxType.income ? 'Income' : 'Expenses'),
  for (final c in allCategories)
    if (c.type == type && !c.isTransfer && !isToSortCategory(c.id))
      PickerItem<String?>(
        value: c.id,
        label: c.label,
        leading: Icon(c.icon, color: c.color, size: 20),
      ),
  const PickerItem<String?>.header('Transfers'),
  for (final c in allCategories)
    if (c.type == type && c.isTransfer)
      PickerItem<String?>(
        value: c.id,
        label: c.label,
        leading: Icon(c.icon, color: c.color, size: 20),
      ),
];

/// The user rule a new rule's words go into instead of a second rule: the
/// first in [rules] order that is not built in, classifies as
/// [categoryId] (Spam meets only spam rules) and has the same shape. With
/// no [otherCategoryId] that is a rule with no twin; with one, a rule
/// whose twin classifies as it. A single rule never merges into one leg of
/// a pair, since the twin shares the pattern and would gain the words too.
ClassifierRule? ruleMergeTargetOf(
  List<ClassifierRule> rules,
  String categoryId,
  String? otherCategoryId,
) {
  for (final r in rules) {
    if (r.isBuiltIn || r.categoryId != categoryId) continue;
    final twin = directionSiblingOf(r, rules);
    if (otherCategoryId == null
        ? twin == null
        : twin?.categoryId == otherCategoryId) {
      return r;
    }
  }
  return null;
}

/// A rule named by its conditions, as the delete toast names it: the first
/// condition in quotes, cut at 24 characters (a Make rule condition can be
/// a whole SMS), then how many more.
String _ruleConditionsName(ClassifierRule rule) {
  final first = rule.patterns.firstOrNull ?? rule.pattern;
  final cut = first.length > 24
      ? '${first.substring(0, 24).trimRight()}…'
      : first;
  final more = rule.patterns.length - 1;
  return '"$cut"${more > 0 ? ' (+$more)' : ''}';
}

/// A rule, and its twin, as a save would write them, with the ids of the
/// stored rules they take the place of.
typedef _RuleDraft = ({
  ClassifierRule rule,
  String? replaces,
  ClassifierRule? twin,
  String? replacesTwin,
});

/// Two drafts with one key change the same rows.
String _draftKey(_RuleDraft d) => [
  for (final r in [d.rule, ?d.twin]) ...[
    r.id,
    r.pattern,
    r.categoryId,
    r.payee,
    ...r.tags,
  ],
].join('\n');

/// The New rule / Edit rule sheet. [patternSuggestion] and
/// [categorySuggestion] prefill a new rule; the edit sheet's Make rule
/// passes the selected SMS text and the row's category. A new rule with
/// no suggestion starts with nothing in Classify as.
Future<void> showRuleDialog(
  BuildContext context, {
  ClassifierRule? existing,
  ClassifierRule? sibling,
  String? patternSuggestion,
  String? categorySuggestion,
}) async {
  // The OR-conditions, shown as chips in the order they match. An existing
  // rule's patterns load as they are, duplicates included, so saving it
  // unchanged writes the same pattern back.
  final conditions = <String>[...?existing?.patterns];
  // Ignores case, after the same whitespace collapse save applies.
  bool isDuplicate(String text) {
    final key = _collapseSpaces(text).toLowerCase();
    return conditions.any((c) => _collapseSpaces(c).toLowerCase() == key);
  }

  // A suggestion (Make rule, a long-press) lands as chips, split and
  // collapsed the way save stores it, so the count is right from the start.
  if (existing == null && patternSuggestion != null) {
    for (final part in patternSuggestion.split('|')) {
      final text = _collapseSpaces(part);
      if (text.isNotEmpty && !isDuplicate(text)) conditions.add(text);
    }
  }
  // The Add box. Save counts text left here, so typing a word then Save
  // works in one step.
  final addCtrl = TextEditingController();
  final addFocus = FocusNode();

  // Add and the keyboard's done key: chip the box, clear it, and keep focus
  // there for the next word. A duplicate just clears the box, since the
  // condition is already in the list.
  void addWord(StateSetter setState) {
    final text = _collapseSpaces(addCtrl.text);
    if (text.isEmpty || addCtrl.text.contains('|')) return;
    setState(() {
      if (!isDuplicate(text)) conditions.add(text);
      addCtrl.clear();
    });
    addFocus.requestFocus();
  }

  String? categoryId = existing?.categoryId ?? categorySuggestion;
  // The opposite-direction twin (a second ordinary rule sharing the
  // pattern): pre-filled when editing a rule that already has one.
  final twin =
      sibling ??
      (existing == null
          ? null
          : directionSiblingOf(
              existing,
              context.read<FinanceProvider>().rules,
            ));
  String? otherCategoryId = twin?.categoryId;
  // The other-direction expander starts open on a pair, so its second
  // category is in view.
  var otherOpen = twin != null;
  // Also set: the Paid to and tags the rule puts on a matching row. Both
  // rules of a pair carry the same ones, read from whichever rule has them
  // ([_pairPayee]). Text typed in the tag field but not yet added is saved
  // too (pendingTagsOf). A spam rule sets neither.
  final payeeCtrl = TextEditingController(
    text: existing == null ? '' : _pairPayee(existing, twin),
  );
  final tagCtrl = TextEditingController();
  var tags = <String>[if (existing != null) ..._pairTags(existing, twin)];
  // A transfer carries no Paid to (its edit sheet has no such field), so a
  // rule in a transfer category sets none, and the field shows only while
  // a category that takes one is picked. On a pair each rule follows its
  // own category ([payeeFor]).
  bool takesPayee(String? id) =>
      id != null && id != kSpamCategoryId && !isTransferCategory(id);
  String payeeNow() => takesPayee(categoryId) || takesPayee(otherCategoryId)
      ? normalizePayee(payeeCtrl.text)
      : '';
  String payeeFor(String id) => takesPayee(id) ? payeeNow() : '';
  List<String> tagsNow() =>
      categoryId == kSpamCategoryId ? const [] : pendingTagsOf(tags, tagCtrl);
  // Received from for one rule in an income category, on the field, the
  // closed line and the preview ([_rulePayeeWord]).
  String payeeLabel() => _rulePayeeWord(categoryId, otherCategoryId);
  // The Also set expander starts open on a rule that already sets more.
  var extrasOpen = payeeNow().isNotEmpty || tags.isNotEmpty;
  // Delete pops the editor first; the caller's row then deletes the rule,
  // and its twin, with Undo.
  var deleteRequested = false;
  // How the sheet opened, for the Discard guard.
  final openedWith = (
    conditions: List.of(conditions),
    categoryId: categoryId,
    otherCategoryId: otherCategoryId,
    payee: payeeNow(),
    tags: tagsNow(),
  );
  bool dirty() =>
      addCtrl.text.trim().isNotEmpty ||
      categoryId != openedWith.categoryId ||
      otherCategoryId != openedWith.otherCategoryId ||
      !listEquals(conditions, openedWith.conditions) ||
      payeeNow() != openedWith.payee ||
      !listEquals(tagsNow(), openedWith.tags);

  // What the rule matches, in one line above the button: a pair stays
  // readable while its expander is closed. Empty until a category is
  // picked.
  String helperLine() {
    final id = categoryId;
    if (id == null) return '';
    if (id == kSpamCategoryId) {
      return 'Ignores case. Matching messages are never imported.';
    }
    String side(TxCategory c) => c.type == TxType.income ? 'in' : 'out';
    final first = categoryById(id);
    final other = otherCategoryId;
    if (other == null) {
      return 'Ignores case. Only money ${side(first)} matches '
          '${first.label}.';
    }
    final second = categoryById(other);
    return 'Ignores case. Money ${side(first)} matches ${first.label}, '
        'money ${side(second)} matches ${second.label}.';
  }

  // A condition [rule] already has, compared as isDuplicate does.
  bool inRule(ClassifierRule rule, String text) {
    final key = _collapseSpaces(text).toLowerCase();
    return rule.patterns.any((p) => _collapseSpaces(p).toLowerCase() == key);
  }

  // The conditions a save writes, cleaned. Rules match single-line SMS
  // text: collapse stray newlines and runs of whitespace so a wrapped edit
  // can't silently stop matching. Conditions join with '|', the OR
  // separator ClassifierRule.patterns splits on, so a literal '|' inside a
  // condition (common in UPI alerts) must be neutralised or it silently
  // splits into extra, broader conditions the user never wrote. Text left
  // in the Add box counts as one more condition, unless it repeats a chip.
  List<String> words() => [
    for (final c in [
      ...conditions,
      if (addCtrl.text.trim().isNotEmpty && !isDuplicate(addCtrl.text))
        addCtrl.text,
    ])
      if (c.replaceAll('|', ' ').replaceAll(RegExp(r'\s+'), ' ').trim()
          case final w when w.isNotEmpty)
        w,
  ];

  // The user rule a new rule's words go into ("Add to Food & Dining
  // rule"), found again on every build, so changing Classify as, Other
  // direction or the words moves the header at once. No target while a
  // rule above it would still claim a message with the new words
  // ([shadow]): merging in place keeps the target's position, so the words
  // go into a new rule at the top instead. No target either once the new
  // rule sets a Paid to or tags: a merge keeps the target's own, so the
  // new ones would be lost, and the words are saved as a new rule.
  ({ClassifierRule? target, ClassifierRule? shadow}) merge(
    FinanceProvider finance,
  ) {
    final id = categoryId;
    if (existing != null || id == null) return (target: null, shadow: null);
    if (payeeNow().isNotEmpty || tagsNow().isNotEmpty) {
      return (target: null, shadow: null);
    }
    final rules = finance.rules;
    final target = ruleMergeTargetOf(rules, id, otherCategoryId);
    if (target == null) return (target: null, shadow: null);
    final shadow = finance.ruleShadowingMerge(
      target,
      directionSiblingOf(target, rules),
      [
        for (final w in words())
          if (!inRule(target, w)) w,
      ],
    );
    return shadow == null
        ? (target: target, shadow: null)
        : (target: null, shadow: shadow);
  }

  String ruleLabel(ClassifierRule rule) =>
      rule.isSpamRule ? 'spam' : categoryById(rule.categoryId).label;

  // The footer's one line on what is missing, or null when Save can run.
  String? footerReason(ClassifierRule? target) {
    if (categoryId == null) return 'Pick what to classify as';
    if (conditions.isEmpty && addCtrl.text.trim().isEmpty) {
      return 'Add a word for the rule to match';
    }
    if (addCtrl.text.contains('|')) {
      return 'Remove "|". Add each word on its own.';
    }
    if (target != null &&
        conditions.every((c) => inRule(target, c)) &&
        (addCtrl.text.trim().isEmpty || inRule(target, addCtrl.text))) {
      return 'These words are already in your ${ruleLabel(target)} rule';
    }
    return null;
  }

  // Merging: the rule keeps its own conditions, in order, and gains the
  // new ones after them. The preview counts with the same pattern.
  String mergedPattern(ClassifierRule target, List<String> fresh) =>
      [...target.patterns, ...fresh].join(' | ');

  // Runs only once footerReason() is null, so a category is picked.
  Future<void> save(BuildContext ctx) async {
    final picked = categoryId!;
    final all = words();
    final pattern = all.join(' | ');
    final finance = ctx.read<FinanceProvider>();
    final messenger = ScaffoldMessenger.of(context);
    final target = merge(finance).target;
    final say = payWords(ctx);
    final fresh = [
      if (target != null)
        for (final c in all)
          if (!inRule(target, c)) c,
    ];
    final written = target == null ? pattern : mergedPattern(target, fresh);
    // Warn BEFORE touching the queue: spam rules delete matching pending
    // imports, and incremental scans never bring them back.
    final wouldDrop = finance.pendingSpamDropsFor(
      written,
      picked,
      replacingRuleId: target?.id ?? existing?.id,
    );
    if (wouldDrop > 0) {
      final ok = await showDialog<bool>(
        context: ctx,
        builder: (dCtx) => AlertDialog(
          // Rows waiting for review and rows still marked
          // new (already counted) both drop.
          title: const Text('Drop recent imports?'),
          content: Text(
            isNewLook(dCtx) && picked != kSpamCategoryId
                ? 'Saving drops $wouldDrop recent import'
                      '${wouldDrop == 1 ? '' : 's'} that another rule calls '
                      'spam.'
                : 'This rule matches $wouldDrop recent import'
                      '${wouldDrop == 1 ? '' : 's'} and will remove '
                      '${wouldDrop == 1 ? 'it' : 'them'} as spam.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dCtx, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dCtx, true),
              child: const Text('Apply rule'),
            ),
          ],
        ),
      );
      if (ok != true || !ctx.mounted) return;
    }
    Navigator.pop(ctx);
    if (target != null) {
      // Undo puts back the whole list, as merging selected rules does.
      final before = List.of(finance.rules);
      // Read before the write: the twin is found by the shared pattern.
      final targetTwin = directionSiblingOf(target, finance.rules);
      // In place: the rule keeps its position, so it shadows nothing new.
      // A rule above it that claims a message with these words made this
      // a new rule instead (merge()).
      var applied = await finance.updateRule(target.copyWith(pattern: written));
      if (targetTwin != null) {
        final twinApplied = await finance.updateRule(
          targetTwin.copyWith(pattern: written),
        );
        applied = (
          reclassified: applied.reclassified + twinApplied.reclassified,
          droppedPending: applied.droppedPending + twinApplied.droppedPending,
          dropped: [...applied.dropped, ...twinApplied.dropped],
          // The first write's copy is the original: last, so a restore
          // ends on it.
          reclassifiedRows: [
            ...twinApplied.reclassifiedRows,
            ...applied.reclassifiedRows,
          ],
        );
      }
      final label = ruleLabel(target);
      showAppToastOn(
        messenger,
        [
          fresh.length == 1
              ? 'Added "${fresh.single}" to your $label rule'
              : 'Added ${fresh.length} conditions to your $label rule',
          ..._ruleSaveOutcome(applied, say),
        ].join(' · '),
        tone: AppToastTone.change,
        icon: Icons.rule,
        duration: const Duration(seconds: 5),
        actionLabel: 'Undo',
        onAction: () {
          // No re-sort: a row no rule matches would keep the merged
          // category. The rows the merge moved come back as they were.
          finance.restoreRules(before, reapply: false);
          finance.restoreEditedTransactions(applied.reclassifiedRows);
          if (applied.dropped.isNotEmpty) {
            finance.restoreEditedTransactions(
              applied.dropped,
              reAddMissing: true,
            );
          }
        },
      );
      return;
    }
    // What the rule also sets, the same on both rules of a pair, except
    // that its rule in a transfer category takes no Paid to (payeeFor).
    final ruleTags = tagsNow();
    // For Undo: the whole list, as the merge above takes it.
    final before = List.of(finance.rules);
    var applied = existing == null
        ? await finance.addRule(
            pattern,
            picked,
            payee: payeeFor(picked),
            tags: ruleTags,
          )
        : await finance.updateRule(
            existing.copyWith(
              pattern: pattern,
              categoryId: picked,
              payee: payeeFor(picked),
              tags: ruleTags,
            ),
          );
    // The opposite-direction twin: create, repoint or
    // drop it to match the second slot. Deleting never
    // re-applies (rows keep their categories), same as the
    // tile's delete.
    final other = otherCategoryId;
    if (other != null) {
      final twinApplied = twin == null
          ? await finance.addRule(
              pattern,
              other,
              payee: payeeFor(other),
              tags: ruleTags,
            )
          : await finance.updateRule(
              twin.copyWith(
                pattern: pattern,
                categoryId: other,
                payee: payeeFor(other),
                tags: ruleTags,
              ),
            );
      applied = (
        reclassified: applied.reclassified + twinApplied.reclassified,
        droppedPending: applied.droppedPending + twinApplied.droppedPending,
        dropped: [...applied.dropped, ...twinApplied.dropped],
        reclassifiedRows: [
          ...twinApplied.reclassifiedRows,
          ...applied.reclassifiedRows,
        ],
      );
    } else if (twin != null) {
      await finance.deleteRule(twin.id);
    }
    // Rules re-apply to history immediately: say what that did. A broad
    // spam rule silently emptying the review queue was the worst case, so
    // dropped imports get a Restore action (the rule itself stays in
    // force). A rule that sets a Paid to or tags offers Undo instead,
    // which takes back the rule and what it did to past rows. So does any
    // save that changed a past row's Paid to or tags: they may be another
    // rule's, which a row the re-sort moved to that rule's category takes.
    final parts = _ruleSaveOutcome(applied, say);
    final setsMore = payeeNow().isNotEmpty || ruleTags.isNotEmpty;
    final rowNow = {
      for (final t in finance.transactions) t.id: t,
      for (final t in finance.pendingTransactions) t.id: t,
    };
    final setFields = applied.reclassifiedRows.any((was) {
      final t = rowNow[was.id];
      return t != null &&
          (t.payee != was.payee || !listEquals(t.tags, was.tags));
    });
    if (parts.isNotEmpty && (setsMore || setFields)) {
      final changed = applied;
      showAppToastOn(
        messenger,
        parts.join(' · '),
        tone: AppToastTone.change,
        icon: Icons.rule,
        duration: const Duration(seconds: 5),
        actionLabel: 'Undo',
        onAction: () {
          // As the merge's Undo: no re-sort, the changed rows back.
          finance.restoreRules(before, reapply: false);
          finance.restoreEditedTransactions(changed.reclassifiedRows);
          if (changed.dropped.isNotEmpty) {
            finance.restoreEditedTransactions(
              changed.dropped,
              reAddMissing: true,
            );
          }
        },
      );
    } else if (parts.isNotEmpty) {
      final dropped = applied.dropped;
      showAppToastOn(
        messenger,
        parts.join(' · '),
        tone: dropped.isEmpty ? AppToastTone.info : AppToastTone.change,
        icon: Icons.rule,
        duration: const Duration(seconds: 5),
        actionLabel: dropped.isEmpty ? null : 'Restore',
        onAction: dropped.isEmpty
            ? null
            : () => finance.restoreEditedTransactions(
                dropped,
                reAddMissing: true,
              ),
      );
    }
  }

  // The line under the Also set fields: how many past rows a save would
  // change in Paid to or tags, both rules of a pair counted. While the
  // words go into [target], the save writes that rule and its twin, so
  // they are what is counted. The count is a pass over the ledger, so it
  // is worked out again only when what it depends on changes, not on every
  // rebuild: the rules as the save would write them, and the ledger and
  // rule list they run against ([FinanceProvider.revision]). The Paid to
  // text is part of that, not only whether one is set: a fill is skipped
  // where the text would rename the merchant a row goes by.
  String? previewKey;
  Object? previewRevision;
  var previewCount = 0;
  // The rules as a save would write them. A rule that is being edited or
  // merged into is replaced where it stands; a new one goes first.
  _RuleDraft? draft(ClassifierRule? target, ClassifierRule? targetTwin) {
    final id = categoryId;
    if (id == null) return null;
    final other = otherCategoryId;
    final ClassifierRule first;
    final ClassifierRule? second;
    if (target != null) {
      final written = mergedPattern(target, [
        for (final c in words())
          if (!inRule(target, c)) c,
      ]);
      first = target.copyWith(pattern: written);
      second = targetTwin?.copyWith(pattern: written);
    } else {
      final pattern = words().join(' | ');
      final ruleTags = tagsNow();
      ClassifierRule candidate(String ruleId, String categoryId) =>
          ClassifierRule(
            id: ruleId,
            pattern: pattern,
            categoryId: categoryId,
            payee: payeeFor(categoryId),
            tags: ruleTags,
          );
      first = candidate(existing?.id ?? '_dry_run_', id);
      second = other == null
          ? null
          : candidate(twin?.id ?? '_dry_run_twin_', other);
    }
    return (
      rule: first,
      replaces: target != null || existing != null ? first.id : null,
      twin: second,
      replacesTwin: target != null || twin != null ? second?.id : null,
    );
  }

  String extrasPreview(
    FinanceProvider finance,
    _RuleDraft? draft, {
    required bool counted,
  }) {
    if (draft == null) return '';
    final (rule: first, :replaces, twin: second, :replacesTwin) = draft;
    final fills = first.payee.isNotEmpty || (second?.payee.isNotEmpty ?? false);
    final where = fills ? 'Fills ${payeeLabel()} where you typed none.' : '';
    // The page counts every change once, under Would change.
    if (!counted) return where;
    final key = _draftKey(draft);
    if (key != previewKey || !identical(previewRevision, finance.revision)) {
      previewCount = finance.ruleExtrasChangeCount(
        first,
        replacingRuleId: replaces,
        twin: second,
        replacingTwinId: replacesTwin,
      );
      previewKey = key;
      previewRevision = finance.revision;
    }
    final n = previewCount;
    return '$where${fills ? ' ' : ''}'
        '${n == 0
            ? 'No past payments change.'
            : n == 1
            ? '1 past payment changes.'
            : '$n past payments change.'}';
  }

  // Text typed in the tag field counts as a tag before it is added, so
  // the sheet rebuilds as it changes: the closed line, the preview and the
  // Discard guard all read it. TagInput reports only added tags.
  StateSetter? rebuild;
  tagCtrl.addListener(() => rebuild?.call(() {}));

  void classifyAs(StateSetter setState, String v) => setState(() {
    categoryId = v;
    // The second slot must stay the OPPOSITE direction; drop it when the
    // first pick moves onto its side (or becomes spam, which has no
    // direction).
    final other = otherCategoryId;
    if (v == kSpamCategoryId ||
        (other != null && categoryById(other).type == categoryById(v).type)) {
      otherCategoryId = null;
    }
  });

  await showEditorSheet<void>(
    context,
    page: true,
    builder: (ctx) => DisposeScope(
      disposables: [addCtrl, addFocus, payeeCtrl, tagCtrl],
      child: StatefulBuilder(
        builder: (ctx, setState) {
          rebuild = setState;
          final theme = Theme.of(ctx);
          final id = categoryId;
          final finance = ctx.read<FinanceProvider>();
          final (:target, :shadow) = merge(finance);
          final targetTwin = target == null
              ? null
              : directionSiblingOf(target, finance.rules);
          // While merging, a condition the rule already has shows once,
          // as the rule's own plain chip.
          bool shown(String c) => target == null || !inRule(target, c);
          final count =
              (target?.patterns.length ?? 0) + conditions.where(shown).length;
          final reason = footerReason(target);
          // A merge target has the picked category and pair shape, so this
          // line is also the target's own.
          final helper = helperLine();
          final page = isEditorPage(ctx);
          return EditorSheetBody(
            title: target != null
                ? 'Add to ${ruleLabel(target)} rule'
                : existing == null
                ? 'New rule'
                : twin == null
                ? 'Edit rule'
                : 'Edit rule pair',
            menu: existing == null
                ? null
                : [
                    PopupMenuItem(
                      value: 'delete',
                      child: Text(
                        twin == null ? 'Delete rule' : 'Delete rule pair',
                        style: TextStyle(color: theme.colorScheme.error),
                      ),
                    ),
                  ],
            menuTooltip: 'Rule actions',
            // The caller's row then deletes the rule, and its twin, with
            // Undo.
            onMenu: (_) {
              deleteRequested = true;
              Navigator.pop(ctx);
            },
            footerLabel: target != null
                ? 'Add to rule'
                : existing == null
                ? 'Create'
                : 'Save',
            footerReason: reason,
            footerExtra: helper.isEmpty
                ? null
                : Text(
                    helper,
                    maxLines: page ? 3 : 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
            onSave: reason == null ? () => save(ctx) : null,
            dirty: dirty(),
            children: [
              // In the body, not the footer: the footer's extra line hides
              // while the keyboard is up, and a new rule opens with it up.
              if (shadow != null) ...[
                Text(
                  'Your ${_ruleConditionsName(shadow)} rule comes first for '
                  'a message with these words, so this is saved as a new '
                  'rule above it.',
                  key: const ValueKey('rule-shadow-line'),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 8),
              ],
              Row(
                children: [
                  Expanded(
                    child: page
                        ? const LookHeading(
                            title: 'When the message says any of these',
                          )
                        : Text(
                            'If the SMS contains any of ($count)',
                            style: theme.textTheme.labelLarge?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                  ),
                  InfoTip(
                    title: page
                        ? 'When the message says'
                        : 'If the SMS contains…',
                    message:
                        'Matches whole words in the SMS text, ignoring '
                        'case: "RD Ac" matches "RD Ac 1234" but not '
                        '"card account". Apart from spam rules, a rule '
                        'fires only when the message moves money in its '
                        "category's direction. "
                        '${page ? 'Payments' : 'Transactions'} added by '
                        'hand are never matched.',
                  ),
                ],
              ),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  // The rule's own conditions, plain, then the new ones
                  // highlighted.
                  if (target != null)
                    for (final p in target.patterns)
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 220),
                        child: Chip(
                          label: Text(
                            p,
                            maxLines: 1,
                            softWrap: false,
                            overflow: TextOverflow.ellipsis,
                          ),
                          visualDensity: VisualDensity.compact,
                          materialTapTargetSize:
                              MaterialTapTargetSize.shrinkWrap,
                        ),
                      ),
                  for (var i = 0; i < conditions.length; i++)
                    if (shown(conditions[i]))
                      _ConditionChip(
                        text: conditions[i],
                        isNew: target != null,
                        onRemove: () => setState(() => conditions.removeAt(i)),
                        // Edited in place: the chip's text moves into the
                        // Add box, and Add puts it back at the end. Text
                        // already in the box becomes a chip first, so it
                        // is not overwritten; with a "|" in it the footer
                        // asks to remove that, and the tap does nothing.
                        onEdit: () {
                          if (addCtrl.text.contains('|')) return;
                          setState(() {
                            final edited = conditions.removeAt(i);
                            final pending = _collapseSpaces(addCtrl.text);
                            if (pending.isNotEmpty && !isDuplicate(pending)) {
                              conditions.add(pending);
                            }
                            addCtrl.text = edited;
                          });
                          addFocus.requestFocus();
                        },
                      ),
                ],
              ),
              const SizedBox(height: 8),
              _RuleAddBox(
                key: const ValueKey('rule-add'),
                controller: addCtrl,
                focusNode: addFocus,
                // A new rule types straight away; on an edit the keyboard
                // would only shrink the sheet over the chips.
                autofocus: existing == null,
                onChanged: () => setState(() {}),
                onAdd: () => addWord(setState),
              ),
              const SizedBox(height: 12),
              // The field already has a suffix (the arrow), so the tip
              // trails it.
              Row(
                children: [
                  Expanded(
                    child: page
                        ? const LookHeading(title: 'Then it is')
                        : AppDropdownField<String>(
                            key: const ValueKey('rule-category'),
                            label: 'Classify as',
                            value: id,
                            items: [..._categoryPickerItems(ctx)],
                            onChanged: (v) {
                              if (v != null) classifyAs(setState, v);
                            },
                          ),
                  ),
                  InfoTip(
                    title: page ? 'Then it is' : 'Classify as',
                    message:
                        'Saving applies the rule to past SMS rows right '
                        'away, except rows you categorised by hand. '
                        'Spam: matching messages are never imported, and '
                        'matching recent imports, waiting for review or '
                        'still marked new, are deleted after you confirm.',
                  ),
                ],
              ),
              if (page)
                _RuleCategory(
                  selected: id,
                  onPick: (v) => classifyAs(setState, v),
                ),
              // Rules only fire for alerts moving money in the category's
              // direction (the matcher skips the rest), so one keyword
              // needs a rule per direction to classify both ways. The
              // twin is a second ordinary rule sharing the pattern; most
              // rules need none, so it waits behind an expander. With no
              // category yet there is no direction to oppose.
              if (id != null && id != kSpamCategoryId) ...[
                const SizedBox(height: 16),
                // On a filled surface, as the other editors' folds.
                GroupedSurface(
                  first: true,
                  last: true,
                  child: DialogExpander(
                    title: switch (categoryById(id).type == TxType.income
                        ? 'out'
                        : 'in') {
                      // Two lines hold it at the largest text.
                      final way when page => 'Other category for money $way',
                      final way => 'Money $way goes to another category',
                    },
                    value: otherCategoryId == null
                        ? 'Not set'
                        : categoryById(otherCategoryId!).label,
                    keepClosed: false,
                    open: otherOpen,
                    onToggle: () => setState(() => otherOpen = !otherOpen),
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                      child: Row(
                        children: [
                          Expanded(
                            child: AppDropdownField<String?>(
                              key: const ValueKey('rule-other'),
                              label: 'Other direction',
                              value: otherCategoryId,
                              items: _oppositeDirectionItems(
                                categoryById(id).type == TxType.income
                                    ? TxType.expense
                                    : TxType.income,
                              ),
                              onChanged: (v) =>
                                  setState(() => otherCategoryId = v),
                            ),
                          ),
                          // Explained here, while the pair is being made,
                          // rather than on the finished row in the list.
                          const InfoTip(
                            title: 'Rule pair',
                            message:
                                'Picking a category here makes a rule pair: '
                                'one pattern, two rules, one for money out '
                                'and one for money in. The Rules list shows '
                                'the pair as one row, and editing or deleting '
                                'it changes both. Not for this direction '
                                'removes the second rule.',
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                // What a matching row gets besides the category. Most
                // rules set nothing more, so it waits behind an expander
                // too; a spam rule's messages are never imported, so it
                // has none.
                GroupedSurface(
                  first: true,
                  last: true,
                  child: DialogExpander(
                    key: const ValueKey('rule-extras'),
                    title: 'Also set',
                    // While the words go into a rule, that rule's own:
                    // the rows the new words reach take them. Typing here
                    // makes the save a new rule instead (merge()).
                    value: target != null
                        ? ruleExtrasLabel(
                            _pairPayeeSet(target, targetTwin),
                            _pairTags(target, targetTwin),
                            payeeWord: _rulePayeeWord(
                              target.categoryId,
                              targetTwin?.categoryId,
                            ),
                          )
                        : ruleExtrasLabel(
                            payeeNow(),
                            tagsNow(),
                            payeeWord: payeeLabel(),
                          ),
                    keepClosed: false,
                    open: extrasOpen,
                    onToggle: () => setState(() => extrasOpen = !extrasOpen),
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          // Not for a transfer, which carries no Paid to.
                          if (takesPayee(id) ||
                              takesPayee(otherCategoryId)) ...[
                            TextField(
                              key: const ValueKey('rule-payee'),
                              controller: payeeCtrl,
                              textCapitalization: TextCapitalization.words,
                              textInputAction: TextInputAction.next,
                              decoration: InputDecoration(
                                labelText: payeeLabel(),
                                hintText: payeeLabel() == 'Paid to'
                                    ? 'Shop, person or service'
                                    : 'Person, employer or service',
                                prefixIcon: const Icon(
                                  Icons.storefront_outlined,
                                ),
                              ),
                              onChanged: (_) => setState(() {}),
                            ),
                            const SizedBox(height: 16),
                          ],
                          TagInput(
                            tags: tags,
                            controller: tagCtrl,
                            suggestions: finance.tagSuggestions,
                            colorOf: finance.tagColor,
                            onChanged: (t) => setState(() => tags = t),
                          ),
                          const SizedBox(height: 12),
                          Text(
                            extrasPreview(
                              finance,
                              draft(target, targetTwin),
                              counted: !page,
                            ),
                            key: const ValueKey('rule-extras-preview'),
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
              if (page)
                if (draft(target, targetTwin) case final draft?)
                  _WouldChange(draft: draft),
            ],
          );
        },
      ),
    ),
  );
  if (deleteRequested && existing != null && context.mounted) {
    _deleteRuleWithUndo(context, existing, twin);
  }
}

/// Runs of whitespace as one space, trimmed: rules match single-line SMS
/// text, so a condition is stored the way it can match.
String _collapseSpaces(String s) => s.replaceAll(RegExp(r'\s+'), ' ').trim();

/// The rule dialog's Add box: a field and its Add button. Past
/// [kLargeTextScale] the button drops under the field, which keeps the
/// field wide enough to read on a narrow dialog.
class _RuleAddBox extends StatelessWidget {
  final TextEditingController controller;
  final FocusNode focusNode;
  final bool autofocus;
  final VoidCallback onChanged;
  final VoidCallback onAdd;

  const _RuleAddBox({
    super.key,
    required this.controller,
    required this.focusNode,
    required this.autofocus,
    required this.onChanged,
    required this.onAdd,
  });

  @override
  Widget build(BuildContext context) {
    final text = controller.text;
    final field = TextField(
      controller: controller,
      focusNode: focusNode,
      autofocus: autofocus,
      // An SMS suggestion can run 5-6 lines: four show it for trimming,
      // the rest scrolls.
      minLines: 1,
      maxLines: 4,
      // Done, not newline: the keyboard key adds the word. A multi-line
      // field defaults to the multiline keyboard, whose Enter key many
      // Android keyboards keep as a newline whatever the action says, so the
      // type is plain text; wrapping still comes from maxLines. With
      // onEditingComplete set, done no longer drops focus, so the next word
      // goes straight in.
      keyboardType: TextInputType.text,
      textInputAction: TextInputAction.done,
      onChanged: (_) => onChanged(),
      onEditingComplete: onAdd,
      decoration: InputDecoration(
        labelText: 'Add a word…',
        // '|' is the stored OR separator: typed here it would silently
        // split into extra conditions.
        errorText: text.contains('|')
            ? 'Remove "|". Add each word on its own.'
            : null,
      ),
    );
    final button = FilledButton.tonal(
      onPressed: text.trim().isEmpty || text.contains('|') ? null : onAdd,
      child: const Text('Add'),
    );
    if (isLargeTextScale(context)) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          field,
          const SizedBox(height: 8),
          Align(alignment: Alignment.centerRight, child: button),
        ],
      );
    }
    return Row(
      // Top, not centre: an error line under the field would push a
      // centred button down off the field.
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(child: field),
        const SizedBox(width: 8),
        Padding(padding: const EdgeInsets.only(top: 8), child: button),
      ],
    );
  }
}

/// One condition in the rule sheet: tap to edit it in the Add box, the
/// cross to remove. One line at most 220 wide, or the sheet's width when
/// that is less, so a long phrase ends in an ellipsis instead of taking
/// rows of its own.
class _ConditionChip extends StatelessWidget {
  final String text;
  final VoidCallback onEdit;
  final VoidCallback onRemove;

  /// A word a merge adds to an existing rule: selected, with " · new"
  /// after it.
  final bool isNew;

  const _ConditionChip({
    required this.text,
    required this.onEdit,
    required this.onRemove,
    this.isNew = false,
  });

  @override
  Widget build(BuildContext context) {
    if (isEditorPage(context)) {
      return LookWord(
        isNew ? '$text, new' : text,
        onTap: onEdit,
        onRemove: onRemove,
        removeTip: 'Remove "$text"',
      );
    }
    final chip = ConstrainedBox(
      // Wrap hands each child its full width, and ConstrainedBox keeps the
      // tighter of the two; the chip then shrinks its label to fit.
      constraints: const BoxConstraints(maxWidth: 220),
      child: InputChip(
        selected: isNew,
        showCheckmark: false,
        label: Text(
          isNew ? '$text · new' : text,
          maxLines: 1,
          softWrap: false,
          overflow: TextOverflow.ellipsis,
        ),
        // Compact and with trimmed padding, so 15 conditions take a few lines
        // rather than a screen. The cross gets a 20dp box instead of the
        // chip's full height, which made it as wide as a short word; its tap
        // area is that box plus the label's right padding.
        visualDensity: VisualDensity.compact,
        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
        padding: const EdgeInsets.fromLTRB(2, 4, 2, 4),
        labelPadding: const EdgeInsets.only(left: 6, right: 4),
        deleteIconBoxConstraints: const BoxConstraints.tightFor(
          width: 20,
          height: 20,
        ),
        deleteIcon: const Icon(Icons.close, size: 18),
        deleteButtonTooltipMessage: 'Remove condition',
        onDeleted: onRemove,
        onPressed: onEdit,
      ),
    );
    return isNew ? Semantics(label: 'New condition $text', child: chip) : chip;
  }
}
