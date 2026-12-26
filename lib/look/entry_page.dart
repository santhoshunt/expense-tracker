part of '../screens/add_transaction_sheet.dart';

// The new look's two faces of one entry: the amount over number keys, where
// a tap on a category saves, and the page of boxes holding every field, for
// "More details" and for a saved payment. Both draw the State the Classic
// sheet draws, so what is typed, checked and saved is the same code.

/// One box of the page: a tap runs [onTap], or shows [parts] below its row.
typedef _Box = ({
  String label,
  String value,
  Widget? leading,
  VoidCallback? onTap,
  _FoldParts? parts,
});

const _kNoAccount = 'No account';

extension _EntryPage on _AddTransactionFormState {
  Widget _entryPage(BuildContext context, FinanceProvider finance) => Form(
    key: _formKey,
    child: _details
        ? _fieldsPage(context, finance)
        : _amountPage(context, finance),
  );

  /// The 0 in an empty amount.
  TextStyle _emptyFigure(BuildContext context, TextStyle style) =>
      style.copyWith(color: LookColors.of(context).mute);

  /// "Today, 1:12 PM"; the day alone where no time is known.
  String _whenText() {
    final day = txDayName(_date);
    return isEditing && _date.hour == 0 && _date.minute == 0
        ? day
        : '$day, ${fmtTime(_date)}';
  }

  // ---- Amount first ----

  Widget _amountPage(BuildContext context, FinanceProvider finance) {
    final look = LookColors.of(context);
    final now = DateTime.now();
    final favourites = finance.favourites;
    final accounts = finance.openAccounts;
    final sum = sumHelper(_amountCtrl.text);
    final perPoint = _perPoint(finance);
    final set = _detailsSet();
    // What is typed is what a favourite saves, so none names its own then.
    final typed = _amountTyped && _amountCtrl.text.trim().isNotEmpty;

    final when = PopupMenuButton<VoidCallback>(
      tooltip: 'When, ${_whenText()}',
      onSelected: (run) => run(),
      itemBuilder: (_) => [
        for (final (label, day) in [
          ('Today', now),
          ('Yesterday', DateTime(now.year, now.month, now.day - 1)),
        ])
          PopupMenuItem(
            value: () => _update(() => _moveDay(day)),
            child: Text(label),
          ),
        PopupMenuItem(value: _pickDate, child: const Text('Pick a date')),
        PopupMenuItem(value: _pickTime, child: const Text('Pick a time')),
      ],
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 48),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          spacing: 6,
          children: [
            Flexible(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  _whenText(),
                  maxLines: 1,
                  style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w500,
                    color: look.ink,
                  ),
                ),
              ),
            ),
            Icon(Icons.expand_more, size: 20, color: look.mute),
          ],
        ),
      ),
    );

    return LookBackground(
      child: Scaffold(
        backgroundColor: Colors.transparent,
        body: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            LookHeader(
              title: '',
              lead: Align(
                alignment: AlignmentDirectional.centerStart,
                child: when,
              ),
              actions: [
                if (_kind != _EntryKind.expense)
                  Text(
                    _kind == _EntryKind.income ? 'Money in' : 'Transfer',
                    style: TextStyle(fontSize: 16, color: look.mute),
                  ),
                IconButton(
                  tooltip: 'Close',
                  color: look.ink,
                  icon: const Icon(Icons.close, size: 26),
                  onPressed: () => Navigator.maybePop(context),
                ),
              ],
            ),
            Expanded(
              child: SingleChildScrollView(
                padding: EdgeInsets.fromLTRB(
                  kLookSide,
                  0,
                  kLookSide,
                  12 + MediaQuery.viewPaddingOf(context).bottom,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 10,
                  children: [
                    MediaQuery.withClampedTextScaling(
                      maxScaleFactor: 1.3,
                      child: Center(
                        child: IntrinsicWidth(
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(minWidth: 96),
                            child: _amountInput(
                              context,
                              out: false,
                              keypad: true,
                              style: TextStyle(
                                fontSize:
                                    60 *
                                    6 /
                                    _amountCtrl.text.length.clamp(6, 14),
                                height: 1.1,
                                fontWeight: FontWeight.w700,
                                letterSpacing: -1,
                                color: look.ink,
                                fontFeatures: const [
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                    if (sum != null && perPoint == null)
                      Text(
                        sum,
                        textAlign: TextAlign.center,
                        style: TextStyle(fontSize: 17, color: look.mute),
                      ),
                    if (accounts.isNotEmpty && !_friendPaid)
                      _accountRow(finance, accounts),
                    ?_walletSwitch(finance),
                    if (!_allTiles) _Keypad(onKey: _key),
                    Text(
                      'Tap a category to save',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w500,
                        color: look.mute,
                      ),
                    ),
                    CategoryTiles(
                      categories: _categoriesFor(_kind),
                      action: 'Save to',
                      most: _allTiles ? null : 8,
                      onMore: () => _update(() => _allTiles = true),
                      onPick: _saveTo,
                    ),
                    if (_allTiles)
                      LookButton(
                        'Back to the number keys',
                        onTap: () => _update(() => _allTiles = false),
                      ),
                    SingleChildScrollView(
                      key: const ValueKey('favourite-chips'),
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        spacing: 6,
                        children: [
                          for (final f in favourites)
                            LookChip(
                              f.amount == null || typed
                                  ? f.name
                                  : '${f.name} ${fmtMoneyTidy(f.amount!)}',
                              key: ValueKey('favourite-${f.id}'),
                              spoken: f.amount == null || typed
                                  ? 'Favourite ${f.name}'
                                  : 'Favourite ${f.name}, '
                                        '${fmtMoneyTidy(f.amount!)}',
                              onTap: () => _useFavourite(finance, f),
                            ),
                          LookChip(
                            favourites.isEmpty
                                ? 'Add a favourite'
                                : 'Edit favourites',
                            onTap: () => showFavouritesSheet(context),
                          ),
                        ],
                      ),
                    ),
                    LookButton(
                      set.isEmpty ? 'Name, split, note or type' : set,
                      spoken: 'More details${set.isEmpty ? '' : ', $set'}',
                      onTap: () => _update(() => _details = true),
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

  /// What the page of fields holds already, so nothing typed there is saved
  /// out of sight.
  String _detailsSet() {
    final tags = pendingTagsOf(_tags, _tagCtrl);
    return [
      if (_showsPayee && _payeeCtrl.text.trim().isNotEmpty)
        _payeeCtrl.text.trim(),
      if (_personName.isNotEmpty) _personName,
      if (_kind == _EntryKind.expense && _isSplit)
        _friendPaid ? 'someone else paid' : 'split',
      if (_noteCtrl.text.trim().isNotEmpty) 'note',
      if (tags.isNotEmpty) tags.map((t) => '# $t').join(' '),
      if (_countIn != null) 'counts in ${fmtCountIn(_countIn!)}',
    ].join(', ');
  }

  /// Up to three accounts and "No account" beside them; with more, two, the
  /// chosen one always among them, the rest and "No account" behind the last
  /// button. The filled one is used; with none filled, a line says so.
  Widget _accountRow(FinanceProvider finance, List<Account> accounts) {
    final few = accounts.length <= 3;
    final shown = few ? accounts : accounts.take(2).toList();
    final chosen = accounts.where((a) => a.id == _accountId).firstOrNull;
    if (!few && chosen != null && !shown.contains(chosen)) shown[1] = chosen;
    LookChip chip(String label, String? id) => LookChip(
      label,
      on: id == _accountId,
      onTap: () => _update(() => _pickAccountByHand(finance, id)),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 4,
      children: [
        if (!few && chosen == null)
          Text(
            'No account chosen',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 15, color: LookColors.of(context).mute),
          ),
        LookChoices(
          [
            for (final a in shown) chip(a.displayName, a.id),
            if (few) chip(_kNoAccount, null),
          ],
          alignment: WrapAlignment.center,
          end: few
              ? null
              : LookChip(
                  'All ${accounts.length}',
                  spoken: 'All ${accounts.length} accounts',
                  onTap: () => _chooseAccount(finance),
                ),
        ),
      ],
    );
  }

  /// What a save says: the category, the amount, and the account it is on.
  String _addedLine(FinanceProvider finance, Tx t) => t.isPersonMoney
      ? addedMessage(t)
      : [
          'Added ${t.category.label}',
          fmtMoneyTidy(t.amount),
          if (finance.accountForKey(t.acctKey) case final a?)
            a.displayName
          else if (finance.openAccounts.isNotEmpty)
            _kNoAccount.toLowerCase(),
        ].join(', ');

  /// Whether two things fit side by side at this width and text size.
  static bool _roomy(BuildContext context) =>
      MediaQuery.sizeOf(context).width >=
      300 * MediaQuery.textScalerOf(context).scale(1);

  Future<void> _chooseAccount(FinanceProvider finance) async {
    final picked = await showPickerSheet<String>(
      context: context,
      title: _type == TxType.income ? 'Paid into' : 'Paid with',
      items: [
        // A save never takes a payment off the account it is on.
        if (!isEditing || _initialAccountId == null)
          const PickerItem(value: null, label: _kNoAccount),
        for (final a in _accountChoices(finance))
          PickerItem(
            value: a.id,
            label: a.displayName,
            leading: Icon(a.icon, size: 18),
          ),
      ],
      selected: _accountId,
    );
    if (picked == null || !mounted) return;
    _update(() => _pickAccountByHand(finance, picked.value));
  }

  /// A number key typed at the cursor, or at the end where there is none.
  void _key(String key) {
    final text = _amountCtrl.text;
    final at = _amountCtrl.selection;
    final before = at.isValid ? at.textBefore(text) : text;
    final after = at.isValid ? at.textAfter(text) : '';
    final whole = at.isValid && !at.isCollapsed;
    final String now;
    switch (key) {
      case 'Clear':
        return _setAmount('', '');
      case '⌫':
        now = whole || before.isEmpty
            ? before
            : before.substring(0, before.length - 1);
      case '+':
        // Nothing to add to yet, or already waiting for the next amount.
        if (before.isEmpty || before.endsWith('+')) return;
        now = '$before+';
      default:
        if (text.length + key.length > 24) return;
        now = '$before$key';
    }
    _setAmount(now, after);
  }

  void _setAmount(String before, String after) {
    _amountCtrl.value = TextEditingValue(
      text: '$before$after',
      selection: TextSelection.collapsed(offset: before.length),
    );
    _amountChanged();
  }

  /// A category tapped under the keys: saves, unless something is missing.
  /// A name or a split is asked for on the page of fields.
  Future<void> _saveTo(TxCategory category) async {
    if (_busy) return;
    if (_amountProblem(_amountCtrl.text) case final problem?) {
      showAppToast(
        context,
        _amountCtrl.text.trim().isEmpty ? 'Type an amount first' : problem,
      );
      return;
    }
    _update(() => _categoryId = category.id);
    if ((_personLabel != null && _personName.isEmpty) ||
        (_kind == _EntryKind.expense && _isSplit)) {
      _update(() => _details = true);
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted || !_splitReady) return;
    }
    await _save();
  }

  /// Whether a split filled in on the page of fields can be saved from here.
  bool get _splitReady =>
      _isSplit &&
      _personLabel == null &&
      (_someonePaid
          ? normalizePersonName(_payerCtrl.text).isNotEmpty
          : _myShare() != null);

  /// A favourite with an amount, its own or the one typed, saves at once;
  /// without one it fills the page in and waits for it.
  Future<void> _useFavourite(FinanceProvider finance, Favourite f) async {
    if (_busy) return;
    _fillFrom(finance, f);
    if (_amountCtrl.text.trim().isEmpty ||
        _personLabel != null ||
        (_kind == _EntryKind.expense && _isSplit)) {
      return _update(() => _details = true);
    }
    await _save();
  }

  // ---- Every field ----

  Widget _fieldsPage(BuildContext context, FinanceProvider finance) {
    final look = LookColors.of(context);
    final tx = isEditing ? _live(finance) ?? widget.existing! : null;
    final again = tx != null && canAddAgain(tx);
    final income = _kind == _EntryKind.income;
    final sms = _smsFold(context);
    // Worked out here, not on the tap: both follow the ledger.
    final split = _splitAction(context);
    final emi = _emiAction(context);
    final alert =
        tx != null && tx.source == TxSource.sms && tx.smsBody.isNotEmpty;
    return LookPage(
      title: tx == null
          ? _title ?? 'New payment'
          : finance.rowTitleFor(tx) ?? tx.category.label,
      actions: [
        if (tx != null)
          LookButton(
            'More',
            spoken: 'More for this payment',
            onTap: _busy
                ? null
                : () => _moreForPayment(finance, tx, split: split, emi: emi),
          ),
      ],
      dock: [
        if (tx != null) LookButton('Delete', onTap: _busy ? null : _delete),
        if (again) LookButton('Add again', onTap: _busy ? null : _addAgain),
        LookButton(
          tx != null && widget.existing!.pending ? 'Save and confirm' : 'Save',
          main: true,
          onTap: _busy ? null : _save,
        ),
      ],
      body: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(kLookSide, 0, kLookSide, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (tx != null) ...[
              ..._guessBanners(context),
              ..._pairedBanners(context),
              ..._refundBanners(context),
            ],
            // Its planet, clear of the amount as it is typed.
            ListenableBuilder(
              listenable: _amountCtrl,
              builder: (context, field) {
                final amount = lookTextSize(
                  context,
                  '−₹ ${_amountCtrl.text}',
                  lookFigureStyle(look.ink),
                );
                return LookBeside(
                  art: isToSortCategory(_categoryId)
                      ? null
                      : LookArt.category(categoryById(_categoryId)),
                  wide: amount.width,
                  tall: amount.height + 12,
                  child: field!,
                );
              },
              child: _amountField(context, start: true),
            ),
            if (tx != null)
              Text(
                _whenText(),
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w500,
                  color: look.mute,
                ),
              ),
            const SizedBox(height: 14),
            ..._grid(context, _boxes(context, finance)),
            ?_walletSwitch(finance),
            const SizedBox(height: 2),
            if (_showsPayee) ...[
              Focus(
                canRequestFocus: false,
                skipTraversal: true,
                onFocusChange: (on) => _update(() => _payeeFocused = on),
                child: TextFormField(
                  controller: _payeeCtrl,
                  textCapitalization: TextCapitalization.words,
                  textInputAction: TextInputAction.next,
                  style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w500,
                    color: look.ink,
                  ),
                  decoration: lookBoxField(
                    context,
                    label: income ? 'Received from' : 'Paid to',
                    hint: income
                        ? 'Person, employer or service'
                        : 'Shop, person or service',
                  ),
                  onChanged: (_) => _update(() {}),
                ),
              ),
              if (_payeeFocused) ..._payeeSuggestions(context),
              const SizedBox(height: 6),
            ],
            if (_personLabel != null) ...[
              const SizedBox(height: 6),
              ..._personField(context),
            ],
            TextFormField(
              controller: _noteCtrl,
              maxLines: 3,
              minLines: 1,
              style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w500,
                color: look.ink,
              ),
              decoration: lookBoxField(
                context,
                label: 'Note',
                hint: 'Add a note',
              ),
              onChanged: (_) => _update(() {}),
            ),
            const SizedBox(height: 18),
            const LookHeading(title: 'Type'),
            LookChoices([
              for (final (kind, label, side) in const [
                (_EntryKind.expense, 'Expense', TxType.expense),
                (_EntryKind.income, 'Income', TxType.income),
                (_EntryKind.transfer, 'Transfer', null),
              ])
                LookChip(
                  label,
                  on: _kind == kind,
                  // A split part keeps its direction.
                  onTap:
                      _inSplit && side != null && widget.existing!.type != side
                      ? null
                      : () {
                          if (kind != _kind) _changeKind(kind);
                        },
                ),
            ]),
            if (sms != null) ...[
              const SizedBox(height: 18),
              LookHeading(title: alert ? 'From the bank SMS' : sms.title),
              const SizedBox(height: 6),
              ...sms.body,
              if (alert) ...[
                const SizedBox(height: 10),
                LookButton(
                  'Make a rule from this message',
                  onTap: _busy
                      ? null
                      : () => _makeRule(switch (alertMerchantOf(tx).trim()) {
                          // It names no merchant: its own first line.
                          '' => rulePatternFor(tx),
                          final merchant => merchant,
                        }),
                ),
              ],
            ],
          ],
        ),
      ),
    );
  }

  List<_Box> _boxes(BuildContext context, FinanceProvider finance) {
    final category = categoryById(_categoryId);
    final toSort = isToSortCategory(_categoryId);
    final accounts = _accountChoices(finance);
    final tags = pendingTagsOf(_tags, _tagCtrl);
    final split = _splitFold(context, finance);
    final subscription = _subscriptionField(context);
    final key = _subscriptionKey();
    final change = _subscriptionChange();
    final subscribed = key != null && (change?.on ?? _subscriptionShowsOn());
    _Box fold(_FoldParts parts, [String? value]) => (
      label: parts.title,
      value: value ?? parts.value,
      leading: null,
      onTap: () => _toggleFold(context, parts.fold),
      parts: parts,
    );
    return [
      (
        label: 'Category',
        value: toSort ? 'Pick one' : categoryWords(category),
        leading: toSort ? null : CategoryMark(category, size: 24),
        onTap: () => _chooseCategory(context),
        parts: null,
      ),
      // What someone else paid came out of none.
      if (accounts.isNotEmpty && !_friendPaid)
        (
          label: _type == TxType.income ? 'Paid into' : 'Paid with',
          value: _accountId == null
              ? _kNoAccount
              : finance.accountById(_accountId!)?.displayName ?? _kNoAccount,
          leading: null,
          onTap: _inSplit ? null : () => _chooseAccount(finance),
          parts: null,
        ),
      fold((
        fold: _Fold.when,
        title: 'When',
        value: _whenText(),
        body: _whenField(context),
      )),
      if (split != null)
        fold(split, split.value == 'Off' ? 'Not split' : split.value),
      fold((
        fold: _Fold.tags,
        title: 'Tags',
        value: tags.isEmpty ? 'None' : tags.map((t) => '# $t').join(' '),
        body: [_tagField(context)],
      )),
      if (subscription.isNotEmpty)
        fold((
          fold: _Fold.subscription,
          title: 'Subscription',
          value: subscribed
              ? (change?.cycle ?? _subscriptionNow(key).cycle).label
              : 'No',
          body: subscription,
        )),
      fold((
        fold: _Fold.countIn,
        title: 'Counts in',
        value: _countIn == null ? 'Its own month' : fmtCountIn(_countIn!),
        body: [_countInField()],
      )),
      if (_rewardsFold(context, finance) case final rewards?) fold(rewards),
    ];
  }

  /// The boxes two to a row, one with large text; the open one's fields
  /// show right under its row.
  List<Widget> _grid(BuildContext context, List<_Box> boxes) {
    final per = _roomy(context) ? 2 : 1;
    return [
      for (var i = 0; i < boxes.length; i += per) ...[
        IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 6,
            children: [
              for (final b in boxes.skip(i).take(per))
                Expanded(
                  child: LookBox(
                    key: b.parts == null
                        ? null
                        : ValueKey('fold-${b.parts!.fold.name}'),
                    label: b.label,
                    value: b.value,
                    leading: b.leading,
                    open: b.parts == null ? null : _open == b.parts!.fold,
                    onTap: b.onTap,
                  ),
                ),
              // An odd last box keeps its half.
              if (i > 0 && boxes.length - i < per)
                const Expanded(child: SizedBox()),
            ],
          ),
        ),
        for (final b in boxes.skip(i).take(per))
          if (b.parts case final parts? when _open == parts.fold)
            Padding(
              key: _foldKeys[parts.fold],
              padding: const EdgeInsets.fromLTRB(0, 14, 0, 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: parts.body,
              ),
            ),
        const SizedBox(height: 6),
      ],
    ];
  }

  Future<void> _chooseCategory(BuildContext context) async {
    FocusScope.of(context).unfocus();
    final picked = await pickCategoryTile(
      context,
      title: 'Category',
      categories: _categoriesFor(_kind),
      selected: _categoryId,
    );
    if (picked != null && mounted) _update(() => _categoryId = picked.id);
  }

  // ---- More for a saved payment ----

  void _moreForPayment(
    FinanceProvider finance,
    Tx tx, {
    required ({String label, VoidCallback run})? split,
    required ({String label, VoidCallback run})? emi,
  }) {
    final spend = tx.type == TxType.expense && tx.emiPlanId == null;
    final confirmed = !tx.pending;
    showLookMore(
      context,
      title: 'More for this payment',
      actions: [
        (
          title: 'Save as favourite',
          sub: canAddAgain(tx)
              ? 'One tap to add it next time'
              : 'Not for a payment in review, a paired transfer or money '
                    'with a person',
          run: canAddAgain(tx) ? _saveFavourite : null,
        ),
        if (tx.type == TxType.expense)
          (
            title: 'Link a refund',
            sub: confirmed && _hasRefundRoom(finance, tx)
                ? 'Takes money back off this purchase'
                : 'Not for a split bill, a transfer or money with a person',
            run: confirmed && _hasRefundRoom(finance, tx)
                ? () => _linkRefundTo(finance, tx)
                : null,
          )
        else if (_AddTransactionFormState._canLinkToPurchase(finance, tx))
          (
            title: 'Link to a purchase',
            sub: 'This is money back for something you bought',
            run: () => _linkToPurchase(finance, tx),
          ),
        (
          title: 'Pair as a transfer',
          sub: confirmed && _canPair(finance, tx)
              ? 'It moved between your own accounts'
              : tx.pairId != null
              ? 'It is paired already'
              : tx.refundOf != null || finance.refundedFor(tx) > 0
              ? 'It has a refund linked. Unlink the refund first'
              : 'Not for a part of a split, a wallet or a payment in review',
          run: confirmed && _canPair(finance, tx)
              ? () => _pairWith(finance, tx)
              : null,
        ),
        if (confirmed && finance.isAtmCandidate(tx))
          (
            title: 'Move to Cash',
            sub: 'It was an ATM withdrawal',
            run: () => _moveToCash(finance, tx),
          ),
        (
          title: split?.label ?? 'Split by category',
          sub: split == null
              ? 'Not for this payment as it is'
              : 'One payment, several categories',
          run: split?.run,
        ),
        if (emi != null)
          (title: emi.label, sub: 'The card bills it in parts', run: emi.run),
        if (spend)
          (
            title: 'Repeat as a bill',
            sub: 'Ask me again next month',
            run: () {
              if (_saveFirst()) return;
              showReminderEditor(
                context,
                name: finance.rowTitleFor(tx) ?? tx.category.label,
                dayOfMonth: tx.date.day,
                amount: tx.amount,
                categoryId: isToSortCategory(tx.categoryId)
                    ? null
                    : tx.categoryId,
              );
            },
          ),
      ],
    );
  }

  static bool _hasRefundRoom(FinanceProvider finance, Tx tx) =>
      _AddTransactionFormState._takesRefund(finance, tx) &&
      finance.refundableLeftOf(tx) > 0.005;

  static bool _canPair(FinanceProvider finance, Tx tx) =>
      tx.pairId == null &&
      tx.splitId == null &&
      !tx.isFriendPaid &&
      // A transfer takes no refund: the link would break and the money back
      // count as income again.
      tx.refundOf == null &&
      finance.refundedFor(tx) == 0 &&
      finance.accountForKey(tx.acctKey)?.isWallet != true;

  /// A money-in row for the picker: who, then how much and when.
  PickerItem<String> _rowItem(FinanceProvider finance, Tx t) => PickerItem(
    value: t.id,
    label: finance.merchantLabelFor(t) ?? t.category.label,
    subtitle: '${fmtMoney(t.amount)} · ${fmtDateCompact(t.date)}',
    leading: Icon(t.category.icon, size: 20),
  );

  /// Picks the money that came back for [purchase] and links it, as Link to
  /// a purchase does from the other side.
  Future<void> _linkRefundTo(FinanceProvider finance, Tx purchase) async {
    if (_busy || _saveFirst()) return;
    final left = finance.refundableLeftOf(purchase);
    final rows = [
      for (final t in finance.transactions)
        if (_AddTransactionFormState._canLinkToPurchase(finance, t) &&
            t.amount <= left + 0.005 &&
            refundDayGap(purchase, t) >= 0 &&
            refundDayGap(purchase, t) <= kRefundWindowDays)
          t,
    ];
    if (rows.isEmpty) {
      showAppToast(
        context,
        'No money in of ${fmtMoney(left)} or less in the $kRefundWindowDays '
        'days after it',
      );
      return;
    }
    final picked = await showPickerSheet<String>(
      context: context,
      title: 'Link a refund',
      subtitle:
          'It comes off what this purchase cost. You can unlink it later.',
      items: [for (final t in rows) _rowItem(finance, t)],
    );
    final refund = rows.where((t) => t.id == picked?.value).firstOrNull;
    if (refund == null || !mounted) return;
    final wasInReview = finance.refundReviewIds.contains(refund.id);
    final linked = await finance.linkRefund(refund.id, purchase.id);
    _afterLink(finance, refund, linked, true, wasInReview);
  }

  /// Picks the other side of [tx] among rows of the same amount and pairs
  /// the two. The pair changes this row, so the page closes, as after
  /// Unpair.
  Future<void> _pairWith(FinanceProvider finance, Tx tx) async {
    if (_busy || _saveFirst()) return;
    int gap(Tx t) => t.date.difference(tx.date).abs().inMinutes;
    final rows = [
      for (final t in finance.transactions)
        if (t.type != tx.type &&
            _canPair(finance, t) &&
            (t.amount - tx.amount).abs() < 0.005)
          t,
    ]..sort((a, b) => gap(a).compareTo(gap(b)));
    if (rows.isEmpty) {
      showAppToast(
        context,
        'No payment of ${fmtMoney(tx.amount)} going the other way to pair '
        'it with',
      );
      return;
    }
    final picked = await showPickerSheet<String>(
      context: context,
      title: 'Pair as a transfer',
      subtitle:
          'The other side of the move. Neither counts as spending or '
          'income then.',
      items: [for (final t in rows.take(20)) _rowItem(finance, t)],
    );
    final other = rows.where((t) => t.id == picked?.value).firstOrNull;
    if (other == null || !mounted) return;
    final navigator = Navigator.of(context);
    final route = ModalRoute.of(context);
    final outer = _outerMessenger();
    _update(() => _busy = true);
    final pairId = await finance.pairTransactions(tx.id, other.id);
    if (pairId == null) {
      if (mounted) {
        _update(() => _busy = false);
        showAppToast(
          context,
          "Couldn't pair them: one has changed",
          tone: AppToastTone.error,
        );
      }
      return;
    }
    _offerUndo(
      'Paired as transfer',
      () => finance.restoreEditedTransactions([tx, other]),
      icon: Icons.link,
      tone: AppToastTone.change,
      closes: true,
      outer: outer,
    );
    _AddTransactionFormState._close(navigator, route);
  }
}

/// Number keys for the amount, with + for a sum.
class _Keypad extends StatelessWidget {
  final ValueChanged<String> onKey;

  const _Keypad({required this.onKey});

  static const _keys = [
    ['1', '2', '3', '⌫'],
    ['4', '5', '6', '+'],
    ['7', '8', '9', '.'],
    ['00', '0', '000', 'Clear'],
  ];

  static const _spoken = {
    '⌫': 'Delete the last digit',
    '+': 'Add another amount',
    '.': 'Point',
    '00': 'Two zeros',
    '000': 'Three zeros',
    'Clear': 'Clear the amount',
  };

  @override
  Widget build(BuildContext context) {
    final look = LookColors.of(context);
    // Short phones get lower keys, never under a full tap.
    final height = (MediaQuery.sizeOf(context).height * 0.064).clamp(
      48.0,
      56.0,
    );
    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.3,
      child: Column(
        spacing: 6,
        children: [
          for (final row in _keys)
            Row(
              spacing: 6,
              children: [
                for (final key in row)
                  Expanded(
                    child: SizedBox(
                      height: height,
                      child: LookBlock(
                        color: look.panel,
                        label: _spoken[key] ?? key,
                        onTap: () {
                          Haptics.tick();
                          onKey(key);
                        },
                        child: Center(
                          child: key == '⌫'
                              ? Icon(
                                  Icons.backspace_outlined,
                                  size: 22,
                                  color: look.ink,
                                )
                              : Text(
                                  key,
                                  style: TextStyle(
                                    fontSize: key == 'Clear' ? 16 : 24,
                                    fontWeight: FontWeight.w500,
                                    color: look.ink,
                                  ),
                                ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
        ],
      ),
    );
  }
}
