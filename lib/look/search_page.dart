part of '../screens/search_screen.dart';

// What the new look's search draws in its own way: the large field, and the
// page before anything is typed. What is found, and how, is the same.

extension _LookSearch on _SearchScreenState {
  InputDecoration _lookField(BuildContext context, Widget? clear) {
    final look = LookColors.of(context);
    final edge = OutlineInputBorder(
      borderRadius: BorderRadius.circular(12),
      borderSide: BorderSide(color: look.ink, width: 2),
    );
    return InputDecoration(
      hintText: 'Name, amount, note or category',
      hintStyle: TextStyle(color: look.mute),
      prefixIcon: Icon(Icons.search, color: look.mute),
      suffixIcon: clear,
      filled: false,
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 16),
      border: edge,
      enabledBorder: edge,
      focusedBorder: edge,
    );
  }

  /// Nothing typed yet: the recent searches, names of this ledger to try,
  /// and the way to the filters.
  Widget _tryPage(BuildContext context, FinanceProvider f) {
    final recent = context.select<SettingsProvider, String>(
      (s) => s.recentSearches.join('\n'),
    );
    final merchants = [..._merchants]
      ..sort((a, b) => b.count.compareTo(a.count));
    final categories = [
      for (final c in allCategories)
        if (!c.isTransfer && (_catYear[c.id]?.count ?? 0) > 0) c,
    ]..sort((a, b) => _catYear[b.id]!.count.compareTo(_catYear[a.id]!.count));
    final tries = [
      for (final m in merchants.take(3))
        if (m.count > 0) m.label,
      for (final c in categories.take(2)) c.label,
      for (final a in f.openAccounts.take(1)) a.displayName,
    ];
    Widget chips(List<String> words) => Wrap(
      spacing: 6,
      runSpacing: 6,
      children: [
        for (final w in words) LookChip(w, onTap: () => _useRecent(w)),
      ],
    );
    return ListView(
      padding: EdgeInsets.only(
        bottom: 24 + MediaQuery.paddingOf(context).bottom,
      ),
      children: [
        if (recent.isNotEmpty)
          LookSection(
            title: 'Recent searches',
            children: [chips(recent.split('\n'))],
          ),
        if (tries.isNotEmpty)
          LookSection(title: 'Try', children: [chips(tries)]),
        LookSection(
          children: [
            LookLine(
              title: 'Filter by hand',
              sub: 'Type, dates, amount, account, tag',
              opens: true,
              onTap: () => AppNav.instance.openTransactions(
                context,
                const TxFilterRequest(openFilters: true),
              ),
            ),
          ],
        ),
      ],
    );
  }
}
