part of '../screens/transactions_screen.dart';

// The new look's Payments: the list by day under the month in view, its
// Filter page and its Select mode. It draws the State that Classic draws, so filters, links into the
// tab and every action on a selection are the same code.

const _typeLabels = {
  _Filter.all: 'All',
  _Filter.expense: 'Spent',
  _Filter.income: 'Came in',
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

  /// The month of the first row in sight.
  DateTime? _monthAtTop(_PageData page) {
    if (page.months.isEmpty) return null;
    final seen = _listPositions[_filter]!.itemPositions.value;
    if (seen.isEmpty) return page.months.first;
    final top = seen.fold(page.rowMonths.length - 1, (top, p) {
      return math.min(top, p.index);
    });
    return page.rowMonths[top];
  }

  /// The list says what it shows, after each frame it moved in: the month
  /// follows. Only the page's top is drawn again, and only on another month.
  void _followMonth() {
    if (!_newLook) return;
    _listNew = false;
    // On its way to a month picked, which stands at the top already.
    if (_jumping.value) return;
    _monthInView.show(_monthAtTop(_activeData));
  }

  Future<void> _jumpToMonth() async {
    final months = _activeData.months;
    if (months.isEmpty) return;
    final picked = await showMonthPickerSheet(
      context,
      title: 'Jump to month',
      months: months,
      selected: _monthInView.month,
    );
    if (picked != null && mounted) _goToMonth(picked);
  }

  /// Brings the first day of [month] in the list to its top; the page's top
  /// names the month, so its own line in the list stays above it.
  void _goToMonth(DateTime month) {
    final list = _listCtrls[_filter]!;
    final line = _activeData.monthIndexes[month];
    if (line == null || !list.isAttached) return;
    final to = line == 0 ? 0 : line + 1;
    final run = ++_jumpRun;
    _jumping.value = true;
    _monthInView.show(month);
    // The rows it landed on are known at the end of the frame, after what
    // this adds to it.
    void landed() => WidgetsBinding.instance
      ..addPostFrameCallback(
        (_) => scheduleMicrotask(() {
          if (!mounted || run != _jumpRun) return;
          _jumping.value = false;
          _followMonth();
        }),
      )
      ..ensureVisualUpdate();
    if (MediaQuery.disableAnimationsOf(context)) {
      list.jumpTo(index: to);
      landed();
    } else {
      list
          .scrollTo(
            index: to,
            duration: const Duration(milliseconds: 400),
            curve: Curves.easeOut,
          )
          .whenComplete(landed);
    }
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
    // Another filter, type or sort is another list, read from its top.
    final inputs = '${_filter.index}|$_pipelineFingerprint';
    if (inputs != _listInputs) {
      _listInputs = inputs;
      _listRun++;
      _listNew = true;
      _jumpRun++;
      _jumping.value = false;
    }
    // Known before the list is drawn: the top never names a month of the
    // rows that were there before.
    if (_listNew) {
      _monthInView.month = page.months.firstOrNull;
    } else if (!_jumping.value || !page.months.contains(_monthInView.month)) {
      _monthInView.month = _monthAtTop(page);
    }
    // They scroll with the rows and stay while rows are chosen: no row moves
    // under the finger that holds one.
    final above = [
      if (allConfirmed.isNotEmpty)
        Padding(
          padding: const EdgeInsets.fromLTRB(kLookSide, 6, kLookSide, 4),
          child: LookChoices([
            for (final MapEntry(key: f, value: label) in _typeLabels.entries)
              LookChip(label, on: f == _filter, onTap: () => _setFilter(f)),
          ]),
        ),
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
    // The row of four says the type, so it has no chip of its own above.
    final on = filterChips.length + (_filter == _Filter.all ? 0 : 1);
    return ColoredBox(
      // The page round it has the sky.
      color: look.page,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ListenableBuilder(
            listenable: _monthInView,
            builder: (context, _) => _PaymentsTop(
              month: _monthInView.month,
              page: page,
              filters: on,
              onBack: widget.onBack,
              onJump: _jumpToMonth,
              onFilter: _openFilterSheet,
              onSelect: _enterSelectMode,
              menuTab: _menuTab,
              choice: !_selecting
                  ? null
                  : (
                      count: picked.length,
                      all: all,
                      onEnd: _endSelection,
                      onMonth: _selectMonth,
                      onAll: () => _update(() {
                        if (all) {
                          _selected.clear();
                          _selectMode = true;
                        } else {
                          _selected.addAll(page.byId.keys);
                        }
                      }),
                    ),
            ),
          ),
          _chipStrip(filterChips),
          Expanded(
            // What stands round it comes and goes; without a key the list
            // would be a new one each time, back at its top.
            key: const ValueKey('payments-list'),
            child: page.filtered.isEmpty
                // As one page: in large text what stands above fills it.
                ? CustomScrollView(
                    slivers: [
                      SliverList.list(children: above),
                      SliverFillRemaining(
                        hasScrollBody: false,
                        child: _emptyPage(allConfirmed),
                      ),
                    ],
                  )
                : ScrollablePositionedList.builder(
                    // One list for all four types: a type is a filter here.
                    itemScrollController: _listCtrls[_filter],
                    itemPositionsListener: _listPositions[_filter],
                    key: ValueKey((_filter, _listRun)),
                    itemCount: page.rows.length,
                    padding: const EdgeInsets.only(bottom: 24),
                    // The first month stands at the page's top: its line in
                    // the list holds what scrolls above the rows.
                    itemBuilder: (_, i) => i > 0
                        ? _paymentItem(page, i, byDate)
                        : Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: above,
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
      return _MonthLine(month: month, txs: page.groups[month]!);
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

  /// The Filter page over [draft]: a line for each filter, saying what is
  /// chosen, that opens in its place.
  Widget _filterPage(
    BuildContext ctx, {
    required _Filters draft,

    /// The saved filter the draft still is.
    required String? loaded,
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
    // The chips of one kind under its name; nothing where there are none.
    List<Widget> kind(String name, List<Widget> chips) => [
      if (chips.isNotEmpty) ...[
        Semantics(
          header: true,
          child: Text(
            name,
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w600,
              color: look.mute,
            ),
          ),
        ),
        wrap(chips),
      ],
    ];
    // Both sides have an Other and a To sort: a screen reader, which may not
    // have read the heading, hears which they are.
    String name(TxCategory c) =>
        !allCategories.any((o) => o.id != c.id && o.label == c.label)
        ? categoryWords(c)
        : '${c.label}, ${c.type == TxType.income ? 'income' : 'spending'}';
    final categories = orderedCategories(context, [...allCategories]);
    List<Widget> marked(bool Function(TxCategory) test) => [
      for (final c in categories)
        if (test(c))
          LookChip(
            c.label,
            spoken: name(c),
            leading: CategoryMark(c, size: 24),
            on: draft.categories.contains(c.id),
            onTap: () => toggle(draft.categories, c.id),
          ),
    ];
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

    // One chosen by its name, more by how many.
    String? chosen(Iterable<String> names) => switch (names.length) {
      0 => null,
      1 => names.single,
      final n => '$n chosen',
    };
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
      body: _FilterLines([
        if (saved.isNotEmpty)
          (
            id: 'saved',
            title: 'Saved',
            any: '${saved.length}',
            chosen: loaded,
            body: () => [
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
        (
          id: 'type',
          title: 'Type',
          any: _typeLabels[_Filter.all]!,
          chosen: type == _Filter.all ? null : _typeLabels[type],
          body: () => [
            wrap([
              for (final MapEntry(key: f, value: label) in _typeLabels.entries)
                LookChip(label, on: f == type, onTap: () => onType(f)),
            ]),
          ],
        ),
        (
          id: 'when',
          title: 'When',
          any: 'All time',
          chosen: draft.month == null ? rangeName : fmtMonth(draft.month!),
          body: () => [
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
        if (finance.accounts.isNotEmpty)
          (
            id: 'account',
            title: 'Account',
            any: 'Any',
            chosen: draft.accountId == null
                ? null
                : finance.accountById(draft.accountId!)?.displayName,
            body: () => [
              // As the Accounts page lists them, debit cards with the cards.
              for (final (label, types) in const [
                ('Cash', [AccountType.cash]),
                ('Banks', [AccountType.bank]),
                ('Cards', [AccountType.creditCard, AccountType.debitCard]),
                ('Savings', [AccountType.savings]),
                ('Wallets', [AccountType.wallet]),
              ])
                ...kind(label, [
                  for (final t in types)
                    for (final a in finance.accounts)
                      if (a.type == t)
                        LookChip(
                          a.displayName,
                          on: draft.accountId == a.id,
                          onTap: () =>
                              onAccount(draft.accountId == a.id ? null : a.id),
                        ),
                ]),
            ],
          ),
        (
          id: 'category',
          title: 'Category',
          any: 'Any',
          chosen: chosen([
            for (final c in categories)
              if (draft.categories.contains(c.id)) c.label,
          ]),
          body: () => [
            ...kind(
              'Spending',
              marked((c) => !c.isTransfer && c.type == TxType.expense),
            ),
            ...kind(
              'Income',
              marked((c) => !c.isTransfer && c.type == TxType.income),
            ),
            ...kind('Money that only moves', marked((c) => c.isTransfer)),
          ],
        ),
        (
          id: 'group',
          title: 'Group',
          any: 'Any',
          chosen: chosen([
            for (final g in finance.groups)
              if (draft.groups.contains(g.id)) g.label,
            if (draft.groups.contains(kUngroupedFilterKey)) 'In no group',
          ]),
          body: () => [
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
        if (finance.allTags.isNotEmpty)
          (
            id: 'tag',
            title: 'Tag',
            any: 'Any',
            chosen: chosen([
              for (final u in finance.allTags)
                if (draft.tags.contains(tagKey(u.tag))) '# ${u.tag}',
            ]),
            body: () => [
              wrap([
                for (final u in finance.allTags)
                  LookChip(
                    '# ${u.tag}',
                    spoken: 'Tag ${u.tag}',
                    leading: switch (finance.tagColor(u.tag)) {
                      null => null,
                      final c => Container(
                        width: 12,
                        height: 12,
                        decoration: BoxDecoration(
                          color: blockColor(c),
                          borderRadius: BorderRadius.circular(
                            look.isSpace ? 6 : 3,
                          ),
                        ),
                      ),
                    },
                    on: draft.tags.contains(tagKey(u.tag)),
                    onTap: () => toggle(draft.tags, tagKey(u.tag)),
                  ),
              ]),
            ],
          ),
        if (finance.budgets.isNotEmpty)
          (
            id: 'budget',
            title: 'Budget',
            any: 'Any',
            chosen: chosen([
              for (final b in finance.budgets)
                if (draft.budgets.contains(b.id)) b.name,
            ]),
            body: () => [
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
        (
          id: 'amount',
          title: 'Amount',
          any: 'Any',
          chosen: draft.min == null && draft.max == null
              ? null
              : toBeginningOfSentenceCase(
                  _TransactionsScreenState._amountChipLabel(
                    draft.min,
                    draft.max,
                  ).substring('Amount '.length),
                ),
          body: () => [
            wrap([
              range('Under ₹500', null, 500),
              range('₹500 to ₹2,000', 500, 2000),
              range('Over ₹2,000', 2000, null),
            ]),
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
        (
          id: 'words',
          title: 'Words',
          any: 'Any',
          chosen: chosen([if (words.text.trim().isNotEmpty) words.text.trim()]),
          body: () => [
            TextField(
              key: const ValueKey('filters-words'),
              controller: words,
              // Nothing else to do there: typing starts at once.
              autofocus: true,
              style: TextStyle(fontSize: 17, color: look.ink),
              decoration: const InputDecoration(
                hintText: 'Name, note or account',
              ),
              onChanged: (_) => onText(),
            ),
          ],
        ),
      ]),
    );
  }
}

/// One filter of the Filter page: its name, what it says with nothing chosen
/// ([any]) or what is [chosen], and its choices.
typedef _FilterPart = ({
  String id,
  String title,
  String any,
  String? chosen,
  List<Widget> Function() body,
});

/// The filters, a line each; a tap opens one in its place and closes the one
/// that was open.
class _FilterLines extends StatefulWidget {
  final List<_FilterPart> parts;

  const _FilterLines(this.parts);

  @override
  State<_FilterLines> createState() => _FilterLinesState();
}

class _FilterLinesState extends State<_FilterLines> {
  final _scroll = ScrollController();
  final _parts = <String, GlobalKey>{};
  final _body = GlobalKey();
  String? _open;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _toggle(String id) {
    final at = _scroll.position;
    int place(String? id) => widget.parts.indexWhere((p) => p.id == id);
    // What closes above the line takes its height along: the page moves by
    // as much, and the line stays under the finger.
    if (_open != null && place(_open) < place(id)) {
      final gone = _body.currentContext?.size?.height ?? 0;
      at.jumpTo(math.max(at.minScrollExtent, at.pixels - gone));
    }
    FocusScope.of(context).unfocus();
    holdTaps(Navigator.of(context));
    setState(() => _open = _open == id ? null : id);
    if (_open != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _reveal(id));
    }
  }

  /// Brings the choices just opened up into sight, as far as their own line
  /// stays there.
  void _reveal(String id) {
    final part = _parts[id]?.currentContext?.findRenderObject();
    if (!mounted || part == null) return;
    final view = RenderAbstractViewport.of(part);
    final at = _scroll.position;
    final to = math.min(
      math.max(at.pixels, view.getOffsetToReveal(part, 1).offset),
      view.getOffsetToReveal(part, 0).offset,
    );
    if ((to - at.pixels).abs() < 1) return;
    if (MediaQuery.disableAnimationsOf(context)) {
      at.jumpTo(to);
    } else {
      at.animateTo(
        to,
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOut,
      );
    }
  }

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    controller: _scroll,
    padding: const EdgeInsets.fromLTRB(kLookSide, 0, kLookSide, 16),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final p in widget.parts)
          Column(
            key: _parts.putIfAbsent(p.id, GlobalKey.new),
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _line(context, p),
              if (p.id == _open)
                Padding(
                  key: _body,
                  padding: const EdgeInsets.only(top: 10, bottom: 14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: 10,
                    children: p.body(),
                  ),
                ),
            ],
          ),
      ],
    ),
  );

  Widget _line(BuildContext context, _FilterPart p) {
    final look = LookColors.of(context);
    final open = p.id == _open;
    final chosen = p.chosen;
    final title = Text(
      p.title,
      style: TextStyle(
        fontSize: 17,
        fontWeight: FontWeight.w500,
        color: look.ink,
      ),
    );
    final value = chosen == null
        ? Text(p.any, style: TextStyle(fontSize: 15, color: look.mute))
        // Filled, as a choice that is on.
        : DecoratedBox(
            decoration: BoxDecoration(
              color: look.main,
              borderRadius: BorderRadius.circular(look.isSpace ? 17 : 10),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
              child: Text(
                chosen,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                  color: look.onMain,
                ),
              ),
            ),
          );
    // In large text what is chosen goes under the name.
    final large = MediaQuery.textScalerOf(context).scale(16) / 16 > 1.3;
    return Semantics(
      container: true,
      button: true,
      expanded: open,
      label: '${p.title}, ${chosen ?? p.any}',
      onTap: () => _toggle(p.id),
      excludeSemantics: true,
      child: InkWell(
        key: ValueKey('filter-${p.id}'),
        onTap: () => _toggle(p.id),
        child: Container(
          constraints: const BoxConstraints(minHeight: 60),
          padding: const EdgeInsets.symmetric(vertical: 8),
          decoration: BoxDecoration(
            border: Border(bottom: BorderSide(color: look.thin)),
          ),
          child: Row(
            spacing: 10,
            children: [
              if (large)
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    spacing: 4,
                    children: [title, value],
                  ),
                )
              else ...[
                title,
                Expanded(
                  child: Align(
                    alignment: AlignmentDirectional.centerEnd,
                    child: value,
                  ),
                ),
              ],
              Icon(
                open ? Icons.expand_less : Icons.expand_more,
                color: look.mute,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The month the page's top names. [month] is set while the page itself is
/// being drawn, [show] when the list has moved.
class _MonthInView extends ChangeNotifier {
  DateTime? month;

  void show(DateTime? to) {
    if (to == month) return;
    month = to;
    notifyListeners();
  }
}

/// "₹1,450 out, ₹92,000 in" of [txs], or how many there are where none
/// counts.
String _monthTotals(BuildContext context, List<Tx> txs) {
  final (income, expense) = _MonthHeader._totals[txs] ??= _listTotals(
    txs,
    context.read<FinanceProvider>(),
  );
  final masked =
      income > 0 && context.select<SettingsProvider, bool>((s) => s.hideIncome);
  return income <= 0 && expense <= 0
      ? '${txs.length} payment${txs.length == 1 ? '' : 's'}'
      : [
          if (expense > 0) '${fmtMoneyWhole(expense)} out',
          if (income > 0)
            '${masked ? kMaskedAmount : fmtMoneyWhole(income)} in',
        ].join(', ');
}

/// Payments being chosen, for the page's top.
typedef _Choice = ({
  int count,
  bool all,
  VoidCallback onEnd,
  VoidCallback onAll,
  ValueChanged<DateTime> onMonth,
});

/// The page's top: the month in view as its name, and under it what went out
/// and came in then; while payments are chosen how many, and that month to
/// choose whole. As high in both, so the list under it stays where it is.
class _PaymentsTop extends StatelessWidget {
  final DateTime? month;
  final _PageData page;
  final int filters;
  final VoidCallback? onBack;
  final VoidCallback onJump;
  final VoidCallback onFilter;
  final VoidCallback onSelect;
  final int menuTab;
  final _Choice? choice;

  const _PaymentsTop({
    required this.month,
    required this.page,
    required this.filters,
    required this.onBack,
    required this.onJump,
    required this.onFilter,
    required this.onSelect,
    required this.menuTab,
    required this.choice,
  });

  static const _small = TextStyle(fontSize: 15, height: kLookLine);

  /// Whether Select has room beside the shortest name of a month. Where it
  /// has not, it is in the menu, whichever month is in view.
  bool _selectFits(BuildContext context) {
    double wide(String word) =>
        lookTextSize(
          context,
          word,
          const TextStyle(fontSize: 16, fontWeight: FontWeight.w500),
        ).width +
        26;
    final width = MediaQuery.sizeOf(context).width;
    final buttons = math.min(
      width * 0.64,
      wide('Filter 8') + wide('Select') + 48 + 12,
    );
    return width - (onBack == null ? 16 : 60) - 16 - buttons >=
        _MonthName.least(context, page.months);
  }

  @override
  Widget build(BuildContext context) {
    final look = LookColors.of(context);
    final month = this.month;
    final choice = this.choice;
    final txs = month == null ? null : page.groups[month];
    // Never under the 40 that a button 48 high needs below the row above.
    final line = math.max(40.0, lookTextSize(context, '₹0', _small).height + 8);
    final words = choice != null && month != null
        ? fmtMonth(month)
        : txs == null
        ? ''
        : _monthTotals(context, txs);
    // They share one line with a name or a button, as the header's own do.
    Widget held(WidgetBuilder builder) => MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.3,
      child: Builder(builder: builder),
    );
    return Stack(
      children: [
        Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            held(
              (context) => choice != null
                  ? LookHeader(
                      title: '${choice.count} selected',
                      onBack: choice.onEnd,
                      actions: [
                        LookButton(
                          choice.all ? 'None' : 'All',
                          spoken: choice.all
                              ? 'Select none'
                              : 'Select all shown',
                          onTap: choice.onAll,
                        ),
                      ],
                    )
                  : LookHeader(
                      title: 'Payments',
                      onBack: onBack,
                      lead: month == null
                          ? null
                          : _MonthName(month, page.months, onTap: onJump),
                      actions: [
                        LookButton(
                          filters == 0 ? 'Filter' : 'Filter $filters',
                          spoken: filters == 0
                              ? 'Filter'
                              : 'Filter, $filters on',
                          onTap: onFilter,
                        ),
                        // Nothing to select in an empty list.
                        if (month != null && _selectFits(context))
                          LookButton('Select', onTap: onSelect),
                        HomeMenu(tab: menuTab, withSettings: true),
                      ],
                    ),
            ),
            SizedBox(
              height: line,
              child: Padding(
                padding: EdgeInsetsDirectional.fromSTEB(
                  kLookSide,
                  0,
                  choice == null
                      ? kLookSide
                      // The button beside it, its edge and a gap.
                      : MediaQuery.sizeOf(context).width * 0.45 + 18,
                  8,
                ),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: AlignmentDirectional.centerStart,
                  child: Text(
                    words,
                    maxLines: 1,
                    style: _small.copyWith(
                      color: choice == null ? look.mute : look.ink,
                      fontWeight: FontWeight.w500,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
        if (choice != null && month != null)
          PositionedDirectional(
            end: 10,
            bottom: line - 40,
            height: 48,
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: MediaQuery.sizeOf(context).width * 0.45,
              ),
              child: held(
                (_) => LookLowButton(
                  'Select month',
                  spoken: 'Select ${fmtMonth(month)}',
                  onTap: () => choice.onMonth(month),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// The month in view as the page's name: with its year when that is another
/// one, in short where the whole does not fit. One size for all of [months],
/// so it does not change as they go by.
class _MonthName extends StatelessWidget {
  final DateTime month;
  final List<DateTime> months;
  final VoidCallback onTap;

  const _MonthName(this.month, this.months, {required this.onTap});

  static const _style = TextStyle(
    fontSize: 25,
    height: kLookLine,
    fontWeight: FontWeight.w600,
  );
  static const _arrow = 22.0;

  /// Measured once each: every month of the list is asked for as it scrolls.
  static final _widths = <(String, TextScaler, bool), double>{};

  /// The smallest it gets before it is cut.
  static const _smallest = 16.0;

  static bool _thisYear(DateTime m) => m.year == DateTime.now().year;

  static String _name(DateTime m, {required bool short}) => _thisYear(m)
      ? (short ? _MonthHeader._short : monthFormat).format(m)
      : short
      ? _MonthHeader._shortYear.format(m)
      : fmtMonth(m);

  static double _widest(
    BuildContext context,
    Iterable<DateTime> months, {
    required bool short,
  }) => {for (final m in months) _name(m, short: short)}.fold(
    0,
    (wide, name) => math.max(
      wide,
      _widths[(
        name,
        MediaQuery.textScalerOf(context),
        MediaQuery.boldTextOf(context),
      )] ??= lookTextSize(
        context,
        name,
        _style,
      ).width,
    ),
  );

  /// The room the longest of [months] needs, written short and small.
  static double least(BuildContext context, List<DateTime> months) =>
      _widest(context, months, short: true) *
          _smallest /
          MediaQuery.textScalerOf(context).scale(25) +
      _arrow;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final ink = LookColors.of(context).ink;
      final room = box.maxWidth - _arrow;
      // This year's names and those with a year each fit whole or go short
      // together.
      var wide = 0.0;
      var short = false;
      for (final thisYear in [true, false]) {
        final these = months.where((m) => _thisYear(m) == thisYear);
        final whole = _widest(context, these, short: false);
        final brief = whole * 0.8 > room;
        if (thisYear == _thisYear(month)) short = brief;
        wide = math.max(
          wide,
          brief ? _widest(context, these, short: true) : whole,
        );
      }
      final asked = MediaQuery.textScalerOf(context).scale(25);
      return Semantics(
        header: true,
        button: true,
        label: 'Payments, ${fmtMonth(month)}, jump to month',
        onTap: onTap,
        excludeSemantics: true,
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48, minWidth: 48),
            child: Row(
              children: [
                Flexible(
                  child: Text(
                    _name(month, short: short),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textScaler: TextScaler.noScaling,
                    style: _style.copyWith(
                      color: ink,
                      fontSize: math.max(
                        math.min(_smallest, asked),
                        asked * math.min(1.0, room / wide * kLookHair),
                      ),
                    ),
                  ),
                ),
                Icon(Icons.expand_more, size: _arrow, color: ink),
              ],
            ),
          ),
        ),
      );
    },
  );
}

/// A month's name and its totals between two months of the list.
class _MonthLine extends StatelessWidget {
  final DateTime month;
  final List<Tx> txs;

  const _MonthLine({required this.month, required this.txs});

  @override
  Widget build(BuildContext context) {
    final look = LookColors.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(kLookSide, 24, kLookSide, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Semantics(
            header: true,
            child: Text(
              _MonthName._name(month, short: false),
              style: TextStyle(
                fontSize: 22,
                fontWeight: FontWeight.w600,
                color: look.ink,
              ),
            ),
          ),
          Text(
            _monthTotals(context, txs),
            style: TextStyle(fontSize: 14, color: look.mute),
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
