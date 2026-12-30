part of '../screens/cockpit_tabs.dart';

// The Tags part of the new look's Categories page. What a tag has spent,
// its count and its dates are Classic's summaries.

extension on TagsTab {
  Widget _look(
    BuildContext context,
    FinanceProvider finance,
    List<TagSummary> summaries,
    Map<String, int> waiting,
  ) {
    final look = LookColors.of(context);
    Color colour(String tag) =>
        blockColor(finance.tagColor(tag) ?? kNoCategoryColor);
    void open(String tag) => showTagEditor(context, tag);
    // The largest first; Classic's order, the latest used first, where two
    // are the same.
    final byAmount = summaries.indexed.toList()
      ..sort((a, b) {
        final more = b.$2.spent.compareTo(a.$2.spent);
        return more != 0 ? more : a.$1.compareTo(b.$1);
      });
    return SingleChildScrollView(
      padding: const EdgeInsets.only(bottom: 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (summaries.isEmpty && finance.emptyTags.isEmpty)
            LookSection(
              children: [
                const LookNote(
                  'No tags yet. Add tags when you add or edit a payment, or '
                  'make one here.',
                ),
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: LookButton(
                    'Add a tag',
                    onTap: () => showNewTagDialog(context),
                  ),
                ),
              ],
            ),
          if (summaries.isNotEmpty)
            LookSection(
              title: 'All time',
              trailing: '${summaries.length}',
              children: [
                for (final (_, s) in byAmount)
                  LookMoneyLine(
                    key: ValueKey('tag-${s.tag}'),
                    leading: Icon(Icons.sell, color: colour(s.tag)),
                    title: s.tag,
                    sub: [
                      '${s.count} ${s.count == 1 ? 'payment' : 'payments'}',
                      fmtDateRange(DateTimeRange(start: s.first, end: s.last)),
                    ].join(', '),
                    figure: fmtMoneyTidy(s.spent),
                    onTap: () => open(s.tag),
                  ),
              ],
            ),
          if (finance.emptyTags.isNotEmpty)
            LookSection(
              title: 'Not used yet',
              trailing: '${finance.emptyTags.length}',
              children: [
                for (final tag in finance.emptyTags)
                  LookLine(
                    leading: Icon(
                      Icons.sell,
                      color: finance.tagColor(tag) == null
                          ? look.mute
                          : colour(tag),
                    ),
                    title: tag,
                    // Imports in review carry it: no spend until confirmed.
                    sub: switch (waiting[tagKey(tag)]) {
                      final n? => '$n waiting in review',
                      null => 'No payments yet',
                    },
                    opens: true,
                    onTap: () => open(tag),
                  ),
              ],
            ),
          const LookSection(
            children: [
              LookFold(
                text:
                    'Labels that cut across categories, like a trip or '
                    '"Reimbursable". A payment can carry up to 5. The figures '
                    'count money out: your share of a split bill, and no '
                    'transfers. Renaming a tag to one that exists merges the '
                    'two.',
              ),
            ],
          ),
        ],
      ),
    );
  }
}
