part of '../screens/transactions_screen.dart';

// The new look's Payments: the list by day, its Filter page and its Select
// mode. It draws the State that Classic draws, so filters, links into the
// tab and every action on a selection are the same code.

const _typeLabels = {
  _Filter.all: 'All',
  _Filter.expense: 'Expenses',
  _Filter.income: 'Income',
  _Filter.transfers: 'Transfers',
};

/// The payments [request] asks for, over the page it was asked on: Back
/// returns there, and the Payments tab keeps its own list.
void openLookPayments(BuildContext context, TxFilterRequest request) =>
    openLookPage(context, 'payments', (_) => _LookPaymentsPage(request));

class _LookPaymentsPage extends StatefulWidget {
  final TxFilterRequest request;

  const _LookPaymentsPage(this.request);

  @override
  State<_LookPaymentsPage> createState() => _LookPaymentsPageState();
}

class _LookPaymentsPageState extends State<_LookPaymentsPage> {
  final _back = ValueNotifier<VoidCallback?>(null);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Rows picked are nothing to lose: a widget's tap may close the page.
    if (ModalRoute.of(context) case final route?) {
      reportUnsavedInput(route, () => false);
    }
  }

  @override
  void dispose() {
    _back.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: _back,
    builder: (context, step, page) => PopScope(
      canPop: step == null,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _back.value?.call();
      },
      child: page!,
    ),
    child: LookBackground(
      child: Scaffold(
        backgroundColor: Colors.transparent,
        body: SafeArea(
          top: false,
          child: TransactionsScreen(
            request: widget.request,
            backStep: _back,
            onBack: () => Navigator.maybePop(context),
          ),
        ),
      ),
    ),
  );
}

extension _PaymentsPage on _TransactionsScreenState {
  void _endSelection() => _update(() {
    _selected.clear();
    _selectMode = false;
  });

  /// Tells Home what Back does here, after the frame: it rebuilds on it.
  void _publishBack() {
    final step = widget.backStep;
    if (step == null) return;
    final back = _newLook && _selecting ? _endSelection : null;
    if ((step.value == null) == (back == null)) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) step.value = _newLook && _selecting ? _endSelection : null;
    });
  }

  Future<void> _jumpToMonth([DateTime? from]) async {
    final months = _activeData.months;
    if (months.isEmpty) return;
    final picked = await showMonthPickerSheet(
      context,
      title: 'Jump to month',
      months: months,
      selected: from ?? months.first,
    );
    if (picked != null && mounted) _scrollToMonth(picked);
  }

  Widget _paymentsPage(
    FinanceProvider finance,
    _PageData page,
    List<Tx> allConfirmed,
    List<(String, Widget)> filterChips,
  ) {
    final look = LookColors.of(context);
    final dismissed = context.select<SettingsProvider, Set<String>>(
      (s) => s.dismissedPairSuggestions,
    );
    final reviews = finance.reviewCount(dismissed);
    final picked = [for (final id in _selected) ?page.byId[id]];
    final all =
        picked.length == page.filtered.length && page.filtered.isNotEmpty;
    final byDate = _sort == _Sort.dateDesc || _sort == _Sort.dateAsc;
    final waiting = [
      if (reviews > 0)
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: kLookSide),
          child: LookLine(
            title: '$reviews to review',
            sub: 'Not counted until you answer',
            opens: true,
            onTap: () => showReviewSheet(context),
          ),
        ),
      if (finance.unseenCount > 0) _UnseenLine(count: finance.unseenCount),
    ];
    return ColoredBox(
      // The page round it has the sky.
      color: look.page,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_selecting)
            LookHeader(
              title: '${picked.length} selected',
              onBack: _endSelection,
              actions: [
                LookButton(
                  all ? 'None' : 'All',
                  spoken: all ? 'Select none' : 'Select all shown',
                  onTap: () => _update(() {
                    if (all) {
                      _selected.clear();
                      _selectMode = true;
                    } else {
                      _selected.addAll(page.byId.keys);
                    }
                  }),
                ),
              ],
            )
          else
            LookHeader(
              title: 'Payments',
              onBack: widget.onBack,
              actions: [
                LookButton(
                  filterChips.isEmpty
                      ? 'Filter'
                      : 'Filter ${filterChips.length}',
                  spoken: filterChips.isEmpty
                      ? 'Filter'
                      : 'Filter, ${filterChips.length} on',
                  onTap: _openFilterSheet,
                ),
                LookButton('Select', onTap: _enterSelectMode),
                HomeMenu(tab: _menuTab, withSettings: true),
              ],
            ),
          _chipStrip(filterChips),
          Expanded(
            // What stands round it comes and goes; without a key the list
            // would be a new one each time, back at its top.
            key: const ValueKey('payments-list'),
            child: page.filtered.isEmpty
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      ...waiting,
                      Expanded(child: _emptyPage(allConfirmed)),
                    ],
                  )
                : ScrollablePositionedList.builder(
                    // One list for all four types: a type is a filter here.
                    itemScrollController: _listCtrls[_filter],
                    itemPositionsListener: _listPositions[_filter],
                    key: ValueKey(_filter),
                    itemCount: page.rows.length,
                    padding: const EdgeInsets.only(bottom: 24),
                    // They scroll with the rows and stay while rows are
                    // chosen: no row moves under the finger that holds one.
                    itemBuilder: (_, i) => i > 0 || waiting.isEmpty
                        ? _paymentItem(page, i, byDate)
                        : Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              ...waiting,
                              _paymentItem(page, i, byDate),
                            ],
                          ),
                  ),
          ),
          if (_selecting) ...[
            if (picked.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(kLookSide, 10, kLookSide, 0),
                child: Text(
                  _sumOf(picked),
                  style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w500,
                    color: look.ink,
                  ),
                ),
              ),
            LookDock(
              children: [
                LookButton(
                  'Category',
                  main: true,
                  onTap: picked.isEmpty ? null : () => _pickForSelected(picked),
                ),
                LookButton('Tag', onTap: picked.isEmpty ? null : _bulkTags),
                LookButton(
                  'Delete',
                  onTap: picked.isEmpty ? null : _bulkDelete,
                ),
                LookButton(
                  'More',
                  spoken: 'More for the selected payments',
                  onTap: picked.isEmpty ? null : () => _moreFor(picked),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  /// The buttons that come up below cover a [row] held near the bottom: it
  /// moves up just enough to be seen.
  void _keepInView(BuildContext row) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!row.mounted) return;
      Scrollable.ensureVisible(
        row,
        alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
        duration: MediaQuery.disableAnimationsOf(row)
            ? Duration.zero
            : const Duration(milliseconds: 200),
      );
    });
  }

  Widget _paymentItem(_PageData page, int i, bool byDate) {
    // Positions can still ask for the previous, longer list for a frame.
    if (i >= page.rows.length) return const SizedBox.shrink();
    final (month, tx) = page.rows[i];
    if (month != null) {
      final txs = page.groups[month]!;
      return _MonthLine(
        month: month,
        txs: txs,
        first: i == 0,
        onJump: () => _jumpToMonth(month),
        onSelect: _selecting ? () => _selectMonth(month) : null,
      );
    }
    final day = page.shapes[i].day;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (day != null)
          LookDay(
            day: tx!.date,
            txs: day,
            within: page.groups[page.rowMonths[i]]!,
          ),
        Builder(
          builder: (row) => LookPaymentRow(
            key: ValueKey(tx!.id),
            tx: tx,
            selectionMode: _selecting,
            selected: _selected.contains(tx.id),
            onToggleSelect: () {
              final starts = !_selecting;
              _toggleSelect(tx.id);
              if (starts) _keepInView(row);
            },
            showDate: !byDate,
          ),
        ),
      ],
    );
  }

  /// "₹1,450 in all", or what went out and what came in of a mixed pick.
  String _sumOf(List<Tx> picked) {
    double sum(TxType type) =>
        picked.where((t) => t.type == type).fold(0.0, (s, t) => s + t.amount);
    final out = sum(TxType.expense);
    final income = sum(TxType.income);
    final hidden = context.select<SettingsProvider, bool>((s) => s.hideIncome);
    final money = hidden && income > 0 ? kMaskedAmount : fmtMoneyTidy(income);
    if (income == 0) return '${fmtMoneyTidy(out)} in all';
    if (out == 0) return '$money in all';
    return '${fmtMoneyTidy(out)} out, $money in';
  }

  /// The tiles for the selection's own sides; a category reaches only the
  /// rows of its side, as in Classic.
  Future<void> _pickForSelected(List<Tx> picked) async {
    final finance = context.read<FinanceProvider>();
    final types = {for (final t in picked) t.type};
    final shared = {for (final t in picked) t.categoryId};
    final category = await pickCategoryTile(
      context,
      title: picked.length == 1
          ? 'Move 1 payment to'
          : 'Move ${picked.length} payments to',
      note: types.length > 1
          ? 'Money in and money out are both selected. A category moves only '
                'its own side.'
          : null,
      categories: orderedCategories(context, [
        for (final c in allCategories)
          if (types.contains(c.type) && !isToSortCategory(c.id)) c,
      ]),
      selected: shared.length == 1 ? shared.single : null,
    );
    if (category != null && mounted) await _fileSelected(finance, category.id);
  }

  void _moreFor(List<Tx> picked) {
    final finance = context.read<FinanceProvider>();
    final n = picked.length;
    final single = n == 1 ? picked.single : null;
    // A transfer takes no refund: the link would break.
    final refunded = picked.any(
      (t) => t.refundOf != null || finance.refundedFor(t) > 0,
    );
    showLookMore(
      context,
      title: n == 1 ? 'More for 1 payment' : 'More for $n payments',
      actions: [
        (
          title: 'Add again',
          sub: single == null
              ? 'Needs one payment selected'
              : canAddAgain(single)
              ? 'The same payment, dated now'
              : 'Not for a paired transfer, money with a person, or one '
                    'still to sort',
          run: single != null && canAddAgain(single)
              ? () => _addAgain(single)
              : null,
        ),
        (
          title: 'Move to an account',
          sub: 'Changes both balances',
          run: _bulkAccount,
        ),
        (
          title: 'Mark as subscription',
          sub: 'Repeats every month, or on the cycle you pick',
          run: _bulkSubscription,
        ),
        (
          title: 'Change date and time',
          sub: 'One date and time for all of them',
          run: _bulkDateTime,
        ),
        (
          title: 'Count in another month',
          sub: 'The payment keeps its own date',
          run: _bulkCountIn,
        ),
        (
          title: 'Link as a refund',
          sub: _refundPairIn(finance, _activeData.byId) == null
              ? 'Needs one payment in and one out'
              : 'Takes the money back off the purchase',
          run: _refundPairIn(finance, _activeData.byId) == null
              ? null
              : _bulkLinkRefund,
        ),
        (
          title: 'Pair as a transfer',
          sub: n != 2
              ? 'Needs two payments selected'
              : refunded
              ? 'One has a refund linked. Unlink the refund first'
              : 'It moved between your own accounts',
          run: n == 2 && !refunded ? _bulkPair : null,
        ),
        (
          title: 'Export these',
          sub: 'CSV',
          run: () => _exportCsv(only: {for (final t in picked) t.id}),
        ),
      ],
    );
  }

  /// The filters as a sheet, or as the new look's page.
  Future<void> _showFilters({required WidgetBuilder builder}) => _newLook
      ? Navigator.of(context).push(MaterialPageRoute<void>(builder: builder))
      : showModalBottomSheet<void>(
          context: context,
          isScrollControlled: true,
          // Keeps the sheet (and its drag handle) below the status bar /
          // notch.
          useSafeArea: true,
          showDragHandle: true,
          // One height for every section, so the rail does not move under
          // the finger when a short section replaces a long one.
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * 0.85,
          ),
          builder: builder,
        );

  /// The Filter page over [draft]: every choice open, nothing folded.
  Widget _filterPage(
    BuildContext ctx, {
    required _Filters draft,
    required _Filter type,
    required ValueChanged<_Filter> onType,
    required ValueChanged<DateTime?> onMonth,
    required VoidCallback pickMonth,
    required String? rangeName,
    required VoidCallback pickRange,
    required ValueChanged<String?> onAccount,
    required void Function(Set<String> of, String id) toggle,
    required TextEditingController min,
    required TextEditingController max,
    required TextEditingController words,
    required VoidCallback onText,
    required ValueChanged<SavedFilter> onLoad,
    required ValueChanged<SavedFilter> onRename,
    required ValueChanged<SavedFilter> onDelete,
    required VoidCallback? onSave,
    required VoidCallback onClear,
    required int shown,
    required VoidCallback onShow,
  }) {
    final look = LookColors.of(ctx);
    final finance = context.read<FinanceProvider>();
    final now = DateTime.now();
    final thisMonth = DateTime(now.year, now.month);
    final lastMonth = DateTime(now.year, now.month - 1);
    final other =
        draft.month != null &&
        draft.month != thisMonth &&
        draft.month != lastMonth;
    Widget wrap(List<Widget> chips) =>
        Wrap(spacing: 6, runSpacing: 6, children: chips);
    Widget dot(Color color) => Container(
      width: 12,
      height: 12,
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(look.isSpace ? 6 : 3),
      ),
    );
    // Both sides have an Other and a To sort: those say which they are.
    String name(TxCategory c) =>
        !allCategories.any((o) => o.id != c.id && o.label == c.label)
        ? c.label
        : c.isTransfer
        ? categoryWords(c)
        : '${c.label}, ${c.type == TxType.income ? 'income' : 'spending'}';
    // Its colour, and for a transfer the arrows Classic's chips have.
    Widget mark(TxCategory c, {required bool on}) => Row(
      mainAxisSize: MainAxisSize.min,
      spacing: 5,
      children: [
        if (look.isSpace)
          spaceCategoryPicture(context, c, size: 17)
        else
          dot(blockColor(c.color)),
        if (c.isTransfer)
          Icon(Icons.sync_alt, size: 14, color: on ? look.onMain : look.mute),
      ],
    );
    void amounts(double? from, double? to) {
      min.text = from == null ? '' : fmtFieldNumber(from);
      max.text = to == null ? '' : fmtFieldNumber(to);
      onText();
    }

    Widget range(String label, double? from, double? to) {
      final on = draft.min == from && draft.max == to;
      return LookChip(
        label,
        on: on,
        onTap: () => on ? amounts(null, null) : amounts(from, to),
      );
    }

    Widget amountField(TextEditingController ctrl, String label, String key) =>
        Expanded(
          child: TextField(
            key: ValueKey(key),
            controller: ctrl,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: InputDecoration(
              labelText: label,
              prefixText: '₹ ',
              errorText:
                  ctrl == max &&
                      draft.min != null &&
                      draft.max != null &&
                      draft.max! < draft.min!
                  ? 'Max is below Min'
                  : null,
            ),
            onChanged: (_) => onText(),
          ),
        );

    final saved = finance.savedFilters;
    return LookPage(
      title: 'Filter',
      actions: [LookButton('Clear', spoken: 'Clear all', onTap: onClear)],
      dock: [
        LookButton('Save filter', onTap: onSave),
        LookButton(
          'Show $shown',
          key: const ValueKey('filters-show'),
          main: true,
          onTap: onShow,
        ),
      ],
      body: ListView(
        padding: const EdgeInsets.only(bottom: 20),
        children: [
          if (saved.isNotEmpty)
            LookSection(
              title: 'Saved',
              children: [
                for (final f in saved)
                  LookLine(
                    key: ValueKey('saved-filter-${f.id}'),
                    title: f.name,
                    onTap: () => onLoad(f),
                    trailing: PopupMenuButton<VoidCallback>(
                      tooltip: 'Saved filter actions',
                      icon: const Icon(Icons.more_vert),
                      onSelected: (run) => run(),
                      itemBuilder: (_) => [
                        PopupMenuItem(
                          value: () => onRename(f),
                          child: const Text('Rename'),
                        ),
                        PopupMenuItem(
                          value: () => onDelete(f),
                          child: const Text('Delete'),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          LookSection(
            title: 'Type',
            children: [
              wrap([
                for (final MapEntry(key: f, value: label)
                    in _typeLabels.entries)
                  LookChip(label, on: f == type, onTap: () => onType(f)),
              ]),
            ],
          ),
          LookSection(
            title: 'When',
            children: [
              wrap([
                LookChip(
                  'All time',
                  on: draft.month == null && draft.range == null,
                  onTap: () => onMonth(null),
                ),
                for (final m in [thisMonth, lastMonth])
                  LookChip(
                    monthFormat.format(m),
                    on: draft.month == m,
                    onTap: () => onMonth(m),
                  ),
                LookChip(
                  other ? fmtMonth(draft.month!) : 'Pick a month',
                  on: other,
                  onTap: pickMonth,
                ),
                LookChip(
                  rangeName ?? 'Pick dates',
                  on: draft.range != null,
                  onTap: pickRange,
                ),
              ]),
            ],
          ),
          LookSection(
            title: 'Category',
            children: [
              wrap([
                for (final c in orderedCategories(context, [...allCategories]))
                  LookChip(
                    name(c),
                    spoken: c.isTransfer ? categoryWords(c) : null,
                    leading: mark(c, on: draft.categories.contains(c.id)),
                    on: draft.categories.contains(c.id),
                    onTap: () => toggle(draft.categories, c.id),
                  ),
              ]),
            ],
          ),
          LookSection(
            title: 'Amount',
            children: [
              wrap([
                range('Under ₹500', null, 500),
                range('₹500 to ₹2,000', 500, 2000),
                range('Over ₹2,000', 2000, null),
              ]),
              const SizedBox(height: 10),
              Row(
                spacing: 6,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  amountField(min, 'Min', 'filters-min'),
                  amountField(max, 'Max', 'filters-max'),
                ],
              ),
            ],
          ),
          if (finance.accounts.isNotEmpty)
            LookSection(
              title: 'Account',
              children: [
                wrap([
                  for (final a in finance.accounts)
                    LookChip(
                      a.displayName,
                      on: draft.accountId == a.id,
                      onTap: () =>
                          onAccount(draft.accountId == a.id ? null : a.id),
                    ),
                ]),
              ],
            ),
          if (finance.allTags.isNotEmpty)
            LookSection(
              title: 'Tag',
              children: [
                wrap([
                  for (final u in finance.allTags)
                    LookChip(
                      '# ${u.tag}',
                      spoken: 'Tag ${u.tag}',
                      leading: switch (finance.tagColor(u.tag)) {
                        null => null,
                        final c => dot(blockColor(c)),
                      },
                      on: draft.tags.contains(tagKey(u.tag)),
                      onTap: () => toggle(draft.tags, tagKey(u.tag)),
                    ),
                ]),
              ],
            ),
          LookSection(
            title: 'Group',
            children: [
              wrap([
                for (final g in finance.groups)
                  LookChip(
                    g.label,
                    on: draft.groups.contains(g.id),
                    onTap: () => toggle(draft.groups, g.id),
                  ),
                LookChip(
                  'In no group',
                  on: draft.groups.contains(kUngroupedFilterKey),
                  onTap: () => toggle(draft.groups, kUngroupedFilterKey),
                ),
              ]),
            ],
          ),
          if (finance.budgets.isNotEmpty)
            LookSection(
              title: 'Budget',
              children: [
                wrap([
                  for (final b in finance.budgets)
                    LookChip(
                      b.name,
                      on: draft.budgets.contains(b.id),
                      onTap: () => toggle(draft.budgets, b.id),
                    ),
                ]),
              ],
            ),
          LookSection(
            title: 'Words',
            children: [
              TextField(
                key: const ValueKey('filters-words'),
                controller: words,
                style: TextStyle(fontSize: 17, color: look.ink),
                decoration: const InputDecoration(
                  hintText: 'Name, note or account',
                ),
                onChanged: (_) => onText(),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// A month's name and its totals between two months of the list, and its
/// Select month button while rows are being chosen. A tap on the name jumps
/// to another month.
class _MonthLine extends StatelessWidget {
  final DateTime month;
  final List<Tx> txs;

  /// Right under the page's name.
  final bool first;
  final VoidCallback onJump;
  final VoidCallback? onSelect;

  const _MonthLine({
    required this.month,
    required this.txs,
    required this.first,
    required this.onJump,
    required this.onSelect,
  });

  @override
  Widget build(BuildContext context) {
    final look = LookColors.of(context);
    final (income, expense) = _MonthHeader._totals[txs] ??= _listTotals(
      txs,
      context.read<FinanceProvider>(),
    );
    final masked =
        income > 0 &&
        context.select<SettingsProvider, bool>((s) => s.hideIncome);
    final name = month.year == DateTime.now().year
        ? monthFormat.format(month)
        : fmtMonth(month);
    final totals = [
      if (expense > 0) '${fmtMoneyWhole(expense)} out',
      if (income > 0) '${masked ? kMaskedAmount : fmtMoneyWhole(income)} in',
    ].join(', ');
    // One line at one height, smaller beside the button: no row below moves
    // as the button comes and goes.
    Widget line(String words, TextStyle style) => SizedBox(
      height: lookTextSize(context, words, style).height,
      child: FittedBox(
        fit: BoxFit.scaleDown,
        alignment: AlignmentDirectional.centerStart,
        child: Text(words, maxLines: 1, style: style),
      ),
    );
    final head = Semantics(
      button: true,
      header: true,
      hint: 'Jump to month',
      child: InkWell(
        onTap: onJump,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              line(
                name,
                TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.w600,
                  color: look.ink,
                ),
              ),
              if (totals.isNotEmpty)
                line(totals, TextStyle(fontSize: 14, color: look.mute)),
            ],
          ),
        ),
      ),
    );
    final button = onSelect == null
        ? null
        : LookButton('Select month', spoken: 'Select $name', onTap: onSelect);
    return Padding(
      padding: EdgeInsets.fromLTRB(kLookSide, first ? 6 : 24, kLookSide, 0),
      child: Row(
        spacing: 10,
        children: [
          Expanded(child: head),
          if (button != null)
            ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: MediaQuery.sizeOf(context).width * 0.45,
              ),
              child: button,
            ),
        ],
      ),
    );
  }
}

/// A day's name with its net, over a strip of what it was spent on: a piece
/// per category, the whole as long as the day is beside the other days of
/// [within], its month.
class LookDay extends StatelessWidget {
  final DateTime day;
  final List<Tx> txs;
  final List<Tx> within;

  const LookDay({
    super.key,
    required this.day,
    required this.txs,
    required this.within,
  });

  static final _spent = Expando<List<(Color, double)>>();
  static final _tops = Expando<double>();

  /// What counts as spending in [txs], by category, largest first.
  static List<(Color, double)> _pieces(List<Tx> txs, FinanceProvider f) =>
      _spent[txs] ??= () {
        final by = <String, double>{};
        for (final t in txs) {
          final spend =
              t.type == TxType.expense &&
                  !isTransferCategory(t.categoryId) &&
                  f.countsInTotals(t)
              ? f.netSpendOf(t)
              : 0.0;
          if (spend > 0) by[t.categoryId] = (by[t.categoryId] ?? 0) + spend;
        }
        final pieces = [
          for (final e in by.entries)
            (blockColor(categoryById(e.key).color), e.value),
        ];
        return pieces..sort((a, b) => b.$2.compareTo(a.$2));
      }();

  /// The day in [within] that fills the strip: one of the larger ones, not
  /// the largest, or rent day would leave every other a stub.
  static double _top(List<Tx> within, FinanceProvider f) =>
      _tops[within] ??= () {
        final byDay = <DateTime, double>{};
        for (final t in within) {
          if (t.type != TxType.expense ||
              isTransferCategory(t.categoryId) ||
              !f.countsInTotals(t)) {
            continue;
          }
          final d = DateUtils.dateOnly(t.date);
          byDay[d] = (byDay[d] ?? 0) + f.netSpendOf(t);
        }
        final sums = byDay.values.where((v) => v > 0).toList()..sort();
        return sums.isEmpty ? 0.0 : sums[((sums.length - 1) * 0.85).floor()];
      }();

  @override
  Widget build(BuildContext context) {
    final finance = context.read<FinanceProvider>();
    final (income, expense) = TxDayHeader._totals[txs] ??= _listTotals(
      txs,
      finance,
    );
    final net = income - expense;
    // A net would give away a hidden income.
    final masked =
        income > 0 &&
        context.select<SettingsProvider, bool>((s) => s.hideIncome);
    final pieces = _pieces(txs, finance);
    final top = _top(within, finance);
    final sum = pieces.fold(0.0, (s, p) => s + p.$2);
    return Padding(
      padding: const EdgeInsets.fromLTRB(kLookSide, 18, kLookSide, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          LookHeading(
            title: txDayName(day),
            trailing: income == 0 && expense == 0
                ? ''
                : masked
                ? kMaskedAmount
                : net > 0
                ? '+${fmtMoneyTidy(net)}'
                : fmtMoneyTidy(net),
          ),
          if (pieces.isNotEmpty)
            ExcludeSemantics(
              child: FractionallySizedBox(
                alignment: AlignmentDirectional.centerStart,
                widthFactor: top <= 0 ? 1 : (sum / top).clamp(0.08, 1.0),
                child: SizedBox(
                  height: 12,
                  child: Row(
                    spacing: 2,
                    children: [
                      for (final (color, spent) in pieces)
                        Expanded(
                          flex: math.max(1, (spent / sum * 1000).round()),
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              color: color,
                              borderRadius: BorderRadius.circular(3),
                            ),
                            child: const SizedBox.expand(),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
