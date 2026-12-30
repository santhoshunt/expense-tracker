part of '../screens/classifiers_screen.dart';

// The new look's Rules, New rule, What gets ignored, Banks and Test a
// message. The lists, the forms, what they save and their Undo are
// Classic's own.

/// The sender codes the user added or refused.
void openBankSenders(BuildContext context) =>
    openLookPage(context, 'banks', (_) => const _BanksPage());

/// Test a message, with [sender] and [body] filled in and tested.
void openTestMessage(
  BuildContext context, {
  String sender = '',
  String body = '',
}) => _showTestMessageSheet(context, sender: sender, body: body);

extension on _RulesTabState {
  Widget _look(
    BuildContext context, {
    required List<ClassifierRule> own,
    required List<ClassifierRule> builtins,
    required Map<String, ClassifierRule> siblingOf,
    required Map<String, RuleUse> uses,
    required DateTime now,
    required int quietHere,
    required bool quietOnly,
    required int builtinCount,
    required int quietBuiltins,
    required bool canMerge,
  }) {
    // Rules picked are nothing to lose: a widget's tap may close the page.
    if (ModalRoute.of(context) case final route?) {
      reportUnsavedInput(route, () => false);
    }
    final builtin = widget.builtin;
    final searching = _search.trim().isNotEmpty;
    final picking = _picking || _selecting;
    final rows = [...own, ...builtins];
    final picked = rows.where((r) => _selected.contains(r.id)).length;
    void stop() => _set(() {
      _selected.clear();
      _picking = false;
    });

    Widget row(ClassifierRule r) {
      final sibling = siblingOf[r.id];
      return Builder(
        key: ValueKey(r.id),
        builder: (here) => _LookRuleRow(
          rule: r,
          sibling: sibling,
          use: uses.isEmpty ? null : _ruleUseOf(uses, r, sibling),
          now: now,
          checked: picking ? _selected.contains(r.id) : null,
          onPick: () {
            _toggle(r, sibling);
            if (!picking) _keepInView(here);
          },
        ),
      );
    }

    final children = [
      Padding(
        padding: const EdgeInsets.fromLTRB(kLookSide, 0, kLookSide, 6),
        child: LookSearchField(
          controller: _searchCtrl,
          hint: 'Search patterns and categories',
          onChanged: (v) => _set(() => _search = v),
        ),
      ),
      if (quietHere > 0)
        Padding(
          padding: const EdgeInsets.fromLTRB(kLookSide, 6, kLookSide, 0),
          child: LookChoices([
            LookChip(
              'All',
              on: !quietOnly,
              onTap: () => _set(() => _quietOnly = false),
            ),
            LookChip(
              'Needs a look, $quietHere',
              on: quietOnly,
              onTap: () => _set(() => _quietOnly = true),
            ),
          ]),
        ),
      if (quietOnly)
        const _Sided(
          LookNote(
            'No payments yet, or none in 6 months. Deleting a rule leaves '
            'past payments as they are.',
          ),
        ),
      if (rows.isEmpty && searching)
        const _Sided(LookNote('Nothing matches your search.')),
      if (!builtin && (own.isNotEmpty || !searching))
        LookSection(
          key: const ValueKey('rules-own'),
          title: 'Your rules',
          trailing: own.isEmpty ? '' : '${own.length}',
          children: [
            if (own.isEmpty)
              const LookNote(
                'No rules of your own yet. A rule files payments from SMS by '
                'itself: if the message contains "Starbucks", it is Food & '
                'Dining. A rule for Spam keeps matching messages out.',
              )
            else ...[
              const LookNote(
                'Checked from the top, and the first match wins. A new rule '
                'goes to the top.',
              ),
              ...own.map(row),
            ],
          ],
        ),
      if (builtins.isNotEmpty)
        LookSection(
          key: const ValueKey('rules-built-in'),
          title: builtin ? '' : 'Built-in rules',
          trailing: builtin ? '' : '${builtins.length}',
          children: [
            if (builtin)
              LookNote(
                [
                  'Common words such as restaurant, petrol and pharmacy. '
                      'Checked after yours.',
                  if (quietBuiltins > 0)
                    '$quietBuiltins matched nothing in 6 months.',
                ].join(' '),
              ),
            ...builtins.map(row),
          ],
        ),
      // These stay while rules are picked: nothing in the list may come or go
      // then, or the page would move.
      if (!builtin && !searching)
        LookSection(
          children: [
            LookLine(
              title: 'Built-in rules',
              sub: [
                '$builtinCount for common words such as restaurant, petrol '
                    'and pharmacy. Checked after yours.',
                if (quietBuiltins > 0)
                  '$quietBuiltins matched nothing in 6 months.',
              ].join(' '),
              opens: true,
              onTap: () => openLookPage(
                context,
                'built-in rules',
                (_) => const _BuiltinRules(),
              ),
            ),
            LookLine(
              title: 'What gets ignored',
              sub: 'Messages that never come in, or wait as spam',
              opens: true,
              onTap: () => goCockpitImport(context),
            ),
            const LookFold(
              title: 'How rules work',
              text:
                  'Rules are checked top to bottom, and the first match wins. '
                  'Your rules always come before built-in ones, and a new '
                  'rule goes to the top. A payment you filed by hand is '
                  'never moved by a rule.',
              link: InfoLink(
                label: 'See your payments',
                onTap: goAllTransactions,
              ),
            ),
          ],
        ),
      if (builtin && !searching)
        LookSection(
          children: [
            LookLine(
              title: 'Restore built-in rules',
              sub: 'Deleted or edited ones come back as they first were',
              opens: true,
              onTap: _confirmRestoreBuiltins,
            ),
          ],
        ),
    ];
    return PopScope(
      canPop: !picking,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) stop();
      },
      child: LookPage(
        title: picking
            ? '$picked picked'
            : builtin
            ? 'Built-in rules'
            : 'Rules',
        actions: [
          if (!picking) ...[
            if (rows.length > 1)
              LookButton('Select', onTap: () => _set(() => _picking = true)),
            if (!builtin)
              LookButton(
                'Add',
                main: true,
                spoken: 'New rule',
                onTap: () => showRuleDialog(context),
              ),
          ],
        ],
        dock: [
          if (picking) ...[
            LookButton('Cancel', onTap: stop),
            LookButton(
              'Merge',
              main: true,
              spoken: 'Merge into one rule',
              onTap: canMerge
                  ? () => _mergeSelected(context.read<FinanceProvider>())
                  : null,
            ),
          ],
        ],
        body: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // All of it built, so the page keeps its place whatever changes.
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.only(bottom: 24),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: children,
                ),
              ),
            ),
            // Over the buttons, not in the list, which would move down.
            if (picking)
              const _Sided(
                LookNote(
                  'Rules with the same category can be merged into one. Pick '
                  'two or more.',
                ),
              ),
          ],
        ),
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
}

/// The built-in rules' page; Classic has them on the Rules tab.
class _BuiltinRules extends StatelessWidget {
  const _BuiltinRules();

  @override
  Widget build(BuildContext context) => watchNewLook(context)
      ? const _RulesTab(builtin: true)
      : const CockpitGroupPage(group: CockpitGroup.classify);
}

/// Words clear of the page's edges.
class _Sided extends StatelessWidget {
  final Widget child;

  const _Sided(this.child);

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: kLookSide),
    child: child,
  );
}

/// One rule: what it looks for, what it does, and how many payments it has
/// reached. [checked] while rules are being picked.
class _LookRuleRow extends StatelessWidget {
  final ClassifierRule rule;
  final ClassifierRule? sibling;
  final RuleUse? use;
  final DateTime now;
  final bool? checked;
  final VoidCallback onPick;

  const _LookRuleRow({
    required this.rule,
    required this.sibling,
    required this.use,
    required this.now,
    required this.checked,
    required this.onPick,
  });

  @override
  Widget build(BuildContext context) {
    final use = rule.isSpamRule ? null : this.use;
    final last = use?.last;
    return MergeSemantics(
      child: Semantics(
        selected: checked,
        child: GestureDetector(
          onLongPress: onPick,
          child: LookMoneyLine(
            leading: _RuleMark(rule.categoryId, checked: checked),
            title: rule.patterns.firstOrNull ?? rule.pattern,
            sub: [
              // The mark before it shows the category; no arrow to it.
              [
                for (final fact in _ruleFacts(rule, sibling))
                  fact.replaceFirst(RegExp('^[→↑↓] '), ''),
              ].join(', '),
              if (use != null)
                last == null
                    ? 'No payments yet'
                    : _ruleQuiet(last, now)
                    ? 'No match in 6 months'
                    : '${use.count} payment${use.count == 1 ? '' : 's'}, '
                          'latest ${fmtAgo(last, now: now)}',
            ].join('\n'),
            onTap: checked != null
                ? onPick
                : () =>
                      showRuleDialog(context, existing: rule, sibling: sibling),
          ),
        ),
      ),
    );
  }
}

/// The mark of the category a rule names; a bar across for spam.
class _RuleMark extends StatelessWidget {
  final String categoryId;
  final bool? checked;

  const _RuleMark(this.categoryId, {this.checked});

  @override
  Widget build(BuildContext context) {
    final look = LookColors.of(context);
    if (categoryId != kSpamCategoryId || checked == true) {
      return CategoryMark(
        categoryById(
          categoryId == kSpamCategoryId ? 'other_expense' : categoryId,
        ),
        checked: checked,
      );
    }
    return Container(
      width: 38,
      height: 38,
      decoration: BoxDecoration(
        color: look.panel,
        border: checked == false ? Border.all(color: look.line) : null,
        borderRadius: BorderRadius.circular(kLookRadius),
      ),
      child: checked == false ? null : Icon(Icons.block, color: look.out),
    );
  }
}

// ---- New rule ----

/// "Then it is": the categories used most, the rest behind All, and Spam.
class _RuleCategory extends StatefulWidget {
  final String? selected;
  final ValueChanged<String> onPick;

  const _RuleCategory({required this.selected, required this.onPick});

  @override
  State<_RuleCategory> createState() => _RuleCategoryState();
}

class _RuleCategoryState extends State<_RuleCategory> {
  /// Held while the page is open, so a tap never moves the tiles.
  late final List<TxCategory> _order = orderedCategories(context, [
    for (final c in allCategories)
      if (!isToSortCategory(c.id)) c,
  ]);

  @override
  Widget build(BuildContext context) {
    final id = widget.selected;
    final spam = id == kSpamCategoryId;
    const most = 8;
    final chosen = _order.where((c) => c.id == id).firstOrNull;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 8),
        CategoryTiles(
          // One picked from the rest leads, so what is chosen shows.
          categories: chosen == null || _order.indexOf(chosen) < most - 1
              ? _order
              : [
                  chosen,
                  for (final c in _order)
                    if (c.id != chosen.id) c,
                ],
          selected: id,
          action: 'File as',
          most: most,
          onMore: () async {
            FocusScope.of(context).unfocus();
            final picked = await showPickerSheet<String>(
              context: context,
              title: 'Then it is',
              items: _categoryPickerItems(context),
              selected: id,
            );
            if (picked?.value case final v?) widget.onPick(v);
          },
          onPick: (c) => widget.onPick(c.id),
        ),
        const SizedBox(height: 6),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: LookChip(
            'Spam, never import',
            on: spam,
            onTap: () => widget.onPick(kSpamCategoryId),
          ),
        ),
      ],
    );
  }
}

/// The past payments a save would change, a moment after the typing stops:
/// how many, and the newest few with what changes on each.
class _WouldChange extends StatefulWidget {
  final _RuleDraft draft;

  const _WouldChange({required this.draft});

  @override
  State<_WouldChange> createState() => _WouldChangeState();
}

class _WouldChangeState extends State<_WouldChange> {
  static const _shown = 5;

  Timer? _wait;

  /// Raised with every count asked for: an older one still under way stops.
  int _run = 0;

  /// The payments and rules the count stands for ([FinanceProvider.revision]).
  Object? _revision;

  /// Null while it is being counted: the page says so, never an old number.
  ({List<({Tx was, Tx now})> changed, int byOthers, int dropped})? _found;

  /// Also runs when a payment comes in or changes while the page is open.
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final revision = Provider.of<FinanceProvider>(context).revision;
    if (identical(revision, _revision)) return;
    _count(_revision == null ? Duration.zero : _pause);
    _revision = revision;
  }

  static const _pause = Duration(milliseconds: 300);

  @override
  void didUpdateWidget(_WouldChange old) {
    super.didUpdateWidget(old);
    if (_draftKey(old.draft) != _draftKey(widget.draft)) _count(_pause);
  }

  @override
  void dispose() {
    _wait?.cancel();
    super.dispose();
  }

  void _count(Duration after) {
    final run = ++_run;
    _found = null;
    _wait?.cancel();
    if (widget.draft.rule.patterns.isEmpty) return;
    _wait = Timer(after, () async {
      final (:rule, :replaces, :twin, :replacesTwin) = widget.draft;
      final found = await context.read<FinanceProvider>().ruleOutcome(
        rule,
        replacingRuleId: replaces,
        twin: twin,
        replacingTwinId: replacesTwin,
        wanted: () => mounted && run == _run,
      );
      if (found != null && mounted && run == _run) {
        setState(() => _found = found);
      }
    });
  }

  static String _what(Tx was, Tx now) => [
    if (now.categoryId != was.categoryId)
      '${was.category.label} to ${now.category.label}'
    else if (now.categoryGuessed != was.categoryGuessed)
      '${now.category.label}, no longer a guess',
    if (now.payee != was.payee)
      '${now.type == TxType.income ? 'received from' : 'paid to'} ${now.payee}',
    if (now.tags.where((t) => !was.tags.contains(t)).toList() case final added
        when added.isNotEmpty)
      'adds ${added.map((t) => '#$t').join(' ')}',
  ].join(', ');

  @override
  Widget build(BuildContext context) {
    if (widget.draft.rule.patterns.isEmpty) return const SizedBox.shrink();
    final spam = widget.draft.rule.isSpamRule;
    final found = _found;
    final n = found?.changed.length ?? 0;
    final others = found?.byOthers ?? 0;
    final drops = found?.dropped ?? 0;
    final finance = context.read<FinanceProvider>();
    String payments(int n) =>
        found == null ? 'Counting…' : '$n payment${n == 1 ? '' : 's'}';
    return Padding(
      key: const ValueKey('rule-would-change'),
      padding: const EdgeInsets.only(top: 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (spam || drops > 0) ...[
            LookHeading(title: 'Would drop', trailing: payments(drops)),
            LookNote(
              spam
                  ? 'Only payments waiting for review or still marked new can '
                        'be dropped.'
                  : 'Waiting for review or still marked new, and another rule '
                        'calls them spam.',
            ),
          ],
          if (!spam || n > 0) ...[
            LookHeading(title: 'Would change', trailing: payments(n)),
            if (found != null)
              for (final (:was, :now) in found.changed.take(_shown))
                LookLine(
                  title: finance.rowTitleFor(was) ?? was.category.label,
                  sub: '${fmtDateCompact(was.date)}, ${_what(was, now)}',
                ),
            if (n > _shown) LookNote('The $_shown newest of $n.'),
            if (others > 0)
              LookNote(
                'Another rule changes '
                '${others < n
                    ? '$others of them'
                    : n == 1
                    ? 'it'
                    : 'all of them'}. '
                'Saving a rule sorts every payment from SMS again.',
              ),
            if (found != null && n == 0)
              const LookNote(
                'No past payment changes. The rule files the ones to come.',
              ),
          ],
        ],
      ),
    );
  }
}

// ---- What gets ignored ----

extension on _ImportTabState {
  Widget _look(
    BuildContext context,
    List<ImportRule> ignored,
    List<ImportRule> spam,
  ) {
    Widget row(ImportRule r) => LookLine(
      title: r.pattern,
      opens: true,
      onTap: () => _showImportRuleDialog(context, existing: r),
    );
    return LookPage(
      title: 'What gets ignored',
      actions: [
        LookButton(
          'Add',
          main: true,
          spoken: 'New import rule',
          onTap: () => _showImportRuleDialog(context),
        ),
      ],
      body: ListView(
        padding: const EdgeInsets.only(bottom: 24),
        children: [
          LookSection(
            title: 'Ignored when a message says',
            trailing: ignored.isEmpty ? '' : '${ignored.length}',
            children: [
              if (ignored.isEmpty)
                const LookNote('No ignore rules. Every bank alert imports.'),
              ...ignored.map(row),
            ],
          ),
          LookSection(
            title: 'Held as spam when a message says',
            trailing: spam.isEmpty ? '' : '${spam.length}',
            children: [
              const LookNote(
                'These still come in, and wait in Review as suspected spam. A '
                'rule of your own that matches lets the message through.',
              ),
              if (spam.isEmpty)
                const LookNote(
                  'No spam signals. Nothing gets flagged for review.',
                ),
              ...spam.map(row),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: LookButton(
                    'Open Review',
                    onTap: () => goReview(context),
                  ),
                ),
              ),
            ],
          ),
          LookSection(
            title: 'Always checked',
            children: [
              for (final (icon, text) in _coreChecks)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    spacing: 10,
                    children: [
                      Icon(icon, size: 20, color: LookColors.of(context).mute),
                      Expanded(
                        child: Text(text, style: const TextStyle(fontSize: 15)),
                      ),
                    ],
                  ),
                ),
              const LookNote(
                'Changes here apply to messages still to come. For older ones, '
                'use Read older SMS.',
              ),
            ],
          ),
          LookSection(
            children: [
              LookLine(
                title: 'Test a message',
                sub: 'See what the app would do with it',
                opens: true,
                onTap: () => _showTestMessageSheet(context),
              ),
              LookLine(
                title: 'Banks',
                sub: 'Senders you added or refused',
                opens: true,
                onTap: () => openBankSenders(context),
              ),
              LookLine(
                title: 'Restore defaults',
                sub: 'Built-in phrases as they first were. Yours stay',
                opens: true,
                onTap: () => _confirmRestoreDefaults(context),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// New import rule and Edit import rule as a page. Pops true for Delete.
Widget _lookImportRule(
  BuildContext context, {
  required ImportRule? existing,
  required TextEditingController pattern,
  required ImportRuleKind kind,
  required VoidCallback onChanged,
  required ValueChanged<ImportRuleKind> onKind,
  required VoidCallback onSave,
}) {
  final empty = pattern.text.trim().isEmpty;
  return EditorSheetBody(
    title: existing == null ? 'New import rule' : 'Edit import rule',
    menu: existing == null
        ? null
        : [
            PopupMenuItem(
              value: 'delete',
              child: Text(
                'Delete rule',
                style: TextStyle(color: LookColors.of(context).out),
              ),
            ),
          ],
    menuTooltip: 'Rule actions',
    onMenu: (_) => Navigator.pop(context, true),
    footerLabel: existing == null ? 'Create' : 'Save',
    footerReason: empty ? 'Enter the words to look for' : null,
    onSave: empty ? null : onSave,
    dirty:
        pattern.text != (existing?.pattern ?? '') ||
        kind != (existing?.kind ?? ImportRuleKind.ignore),
    children: [
      TextField(
        controller: pattern,
        autofocus: existing == null,
        minLines: 2,
        maxLines: 6,
        onChanged: (_) => onChanged(),
        decoration: const InputDecoration(
          labelText: 'When the message says',
          helperText:
              'Case-insensitive, matches whole words, e.g. "will be debited"',
          helperMaxLines: 3,
        ),
      ),
      const SizedBox(height: 18),
      const LookHeading(title: 'Then'),
      LookChoices(key: const ValueKey('import-rule-kind'), [
        for (final (k, label) in const [
          (ImportRuleKind.ignore, 'Ignore it'),
          (ImportRuleKind.spamSignal, 'Hold it as spam'),
        ])
          LookChip(label, on: k == kind, onTap: () => onKind(k)),
      ]),
      LookNote(
        kind == ImportRuleKind.ignore
            ? 'Never imported.'
            : 'Imported, but held for you to review one by one.',
      ),
    ],
  );
}

// ---- Banks ----

class _BanksPage extends StatelessWidget {
  const _BanksPage();

  @override
  Widget build(BuildContext context) {
    // Classic has these on its Import tab.
    if (!watchNewLook(context)) {
      return const CockpitGroupPage(
        group: CockpitGroup.classify,
        initialTab: kCockpitTabImport,
      );
    }
    final senders = bankSenderRules(context.watch<FinanceProvider>());
    return LookPage(
      title: 'Banks',
      dock: [
        LookButton(
          'Add a sender',
          main: true,
          onTap: () => _addBankSender(context),
        ),
      ],
      body: ListView(
        padding: const EdgeInsets.fromLTRB(kLookSide, 0, kLookSide, 24),
        children: [
          const LookNote(
            'Bank SMS come from a sender code such as AD-HDFCBK-S. The app '
            'knows the big banks\' codes. A code added here imports like '
            'theirs. One marked "Not a bank" stays skipped and is never '
            'suggested again.',
          ),
          if (senders.isEmpty) const LookNote('None added or refused yet.'),
          for (final r in senders)
            LookMoneyLine(
              key: ValueKey(r.id),
              title: r.pattern,
              sub: r.kind == ImportRuleKind.bankSender
                  ? 'Imported as a bank'
                  : 'Not a bank, never suggested',
              button: LookButton(
                'Remove',
                spoken: 'Remove ${r.pattern}',
                onTap: () {
                  // The next one moves up under the finger.
                  holdTaps(Navigator.of(context));
                  _deleteImportRuleWithUndo(context, r);
                },
              ),
            ),
        ],
      ),
    );
  }
}

// ---- Test a message ----

/// What the import would do, large: the amount when there is one, and the
/// verdict. Red only where nothing comes in.
class _LookVerdict extends StatelessWidget {
  final _TestVerdict verdict;

  const _LookVerdict(this.verdict, {super.key});

  @override
  Widget build(BuildContext context) {
    final look = LookColors.of(context);
    final amount = [
      for (final (label, value) in verdict.rows)
        if (label == 'Amount') value,
    ].firstOrNull;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (amount != null)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                amount,
                maxLines: 1,
                style: lookFigureStyle(look.ink),
              ),
            ),
          ),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 8,
          children: [
            Icon(
              verdict.rejected
                  ? Icons.cancel_outlined
                  : verdict.held
                  ? Icons.warning_amber_rounded
                  : Icons.check_circle_outline,
              color: verdict.rejected ? look.out : look.ink,
            ),
            Expanded(
              child: Text(
                // Classic's name for the page that is called Banks here.
                verdict.headline.replaceAll(
                  'Bank senders in this tab',
                  'Banks',
                ),
                key: const ValueKey('test-verdict'),
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w600,
                  color: look.ink,
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }
}
