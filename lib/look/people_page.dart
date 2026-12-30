part of '../screens/people_screen.dart';

// The new look's Who owes who, led by the see-saw, and one person's page.
// The figures and every action are Classic's.

/// "Sat 19 Dec", with the year when it is another one.
String _since(DateTime d) => d.year == DateTime.now().year
    ? fmtCountIn(DateUtils.dateOnly(d))
    : fmtDate(d);

/// The day of the oldest thing open with [b]; null with nothing open.
DateTime? _oldestOpen(PersonBalance b) => [
  for (final s in [...b.open, ...b.mine]) s.bill.date,
].fold(null, (DateTime? old, d) => old == null || d.isBefore(old) ? d : old);

/// A person's initials on their side's colour.
class _Initials extends StatelessWidget {
  final String name;
  final Color color;

  const _Initials(this.name, this.color);

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: Container(
      width: 38,
      height: 38,
      alignment: Alignment.center,
      decoration: LookColors.of(context).isSpace
          ? spaceBall(color)
          : BoxDecoration(color: color, borderRadius: BorderRadius.circular(9)),
      child: Text(
        _initials(name),
        textScaler: TextScaler.noScaling,
        style: const TextStyle(
          fontSize: 15,
          fontWeight: FontWeight.w600,
          color: kBlockInk,
        ),
      ),
    ),
  );
}

extension on _PeopleScreenState {
  Widget _peoplePage(List<PersonBalance> active, List<PersonBalance> settled) {
    final look = LookColors.of(context);
    final owe = [
      for (final b in active)
        if (b.owed > 0) b,
    ]..sort((a, b) => b.owed.compareTo(a.owed));
    final mine = [
      for (final b in active)
        if (b.credit > 0) b,
    ]..sort((a, b) => b.credit.compareTo(a.credit));
    final even = [
      for (final b in active)
        if (b.owed <= 0 && b.credit <= 0) b,
    ];
    final sumOwed = owe.fold(0.0, (s, b) => s + b.owed);
    final sumMine = mine.fold(0.0, (s, b) => s + b.credit);
    // Within half a paisa the sides are even.
    final net = (sumOwed - sumMine).abs() < 0.005 ? 0.0 : sumOwed - sumMine;
    final actions = _PersonActions(context);

    Widget row(PersonBalance b, {required bool owesYou}) {
      final open = b.open.length + b.mine.length;
      final facts = [
        if (_oldestOpen(b) case final d?)
          ['Since ${_since(d)}', if (open > 1) '$open open'].join(', '),
        if (b.paidExtra > 0) 'They paid extra',
        if (b.paidExtraToThem > 0) 'You paid extra',
      ];
      return LookMoneyLine(
        leading: _Initials(b.name, owesYou ? kOwesYou : kYouOwe),
        title: b.name,
        sub: facts.join('. '),
        figure: fmtMoneyTidy(owesYou ? b.owed : b.credit),
        figureColor: owesYou ? null : look.out,
        onTap: () => showPersonSheet(context, b.key),
        // Both open the form that records the money. Settling without any
        // is in the person's More.
        button: LookButton(
          owesYou ? 'Paid me' : 'Pay',
          spoken: owesYou
              ? 'Record money ${b.name} paid you, of ${fmtMoneyTidy(b.owed)}'
              : 'Pay ${b.name} back ${fmtMoneyTidy(b.credit)}',
          onTap: () => actions.record(b, out: !owesYou),
        ),
      );
    }

    Widget quiet(PersonBalance b, String sub) => LookLine(
      leading: _Initials(b.name, look.line),
      title: b.name,
      sub: sub,
      opens: true,
      onTap: () => showPersonSheet(context, b.key),
    );

    return LookPage(
      title: 'Who owes who',
      dock: [
        if (FinanceProvider.canLend)
          LookButton(
            'I lent',
            onTap: () => _startLoan(context, kPaidForOthersCategoryId),
          ),
        LookButton(
          'I borrowed',
          onTap: () => _startLoan(context, kBorrowedCategoryId),
        ),
        LookButton(
          'They paid',
          spoken: 'Someone paid for me',
          onTap: () => _startLoan(context, null),
        ),
      ],
      body: SingleChildScrollView(
        padding: const EdgeInsets.only(bottom: 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            LookFigure(
              figure: fmtMoneyTidy(net.abs()),
              sub: owe.isEmpty && mine.isEmpty
                  ? 'Nobody owes anything right now.'
                  : net == 0
                  ? 'to pay or to get. The two sides are even.'
                  : net > 0
                  ? 'comes to you once everyone settles'
                  : 'to pay once everyone settles',
            ),
            // The figure is the difference of the two.
            if (owe.isNotEmpty && mine.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(kLookSide, 2, kLookSide, 0),
                child: LookWords(
                  '${fmtMoneyTidy(sumOwed)} to get, '
                  '${fmtMoneyTidy(sumMine)} to pay',
                  maxLines: 3,
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                    color: look.ink,
                  ),
                ),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 0),
              child: SeeSaw(
                left: [for (final b in owe) (name: b.name, amount: b.owed)],
                right: [for (final b in mine) (name: b.name, amount: b.credit)],
                onPerson: (name) => showPersonSheet(
                  context,
                  active.firstWhere((b) => b.name == name).key,
                ),
                onMore: () {
                  final list = _listsKey.currentContext;
                  if (list == null) return;
                  Scrollable.ensureVisible(
                    list,
                    duration: motionDuration(
                      context,
                      const Duration(milliseconds: 250),
                    ),
                  );
                },
              ),
            ),
            KeyedSubtree(
              key: _listsKey,
              child: owe.isEmpty
                  ? const SizedBox.shrink()
                  : LookSection(
                      title: 'Owe you',
                      trailing: fmtMoneyTidy(sumOwed),
                      children: [for (final b in owe) row(b, owesYou: true)],
                    ),
            ),
            if (mine.isNotEmpty)
              LookSection(
                title: 'You owe',
                trailing: fmtMoneyTidy(sumMine),
                children: [for (final b in mine) row(b, owesYou: false)],
              ),
            if (even.isNotEmpty)
              LookSection(
                title: 'Even',
                children: [
                  for (final b in even)
                    quiet(b, 'What is open both ways cancels out'),
                ],
              ),
            if (active.isEmpty && settled.isEmpty)
              const LookSection(
                children: [
                  LookNote(
                    'Add money you lent or borrowed with the buttons below. '
                    'For a bill you paid for others too, split it on the '
                    'payment and add who owes what.',
                  ),
                ],
              ),
            if (settled.isNotEmpty)
              LookSection(
                children: [
                  LookLine(
                    title: 'Settled',
                    sub:
                        '${settled.length} '
                        '${settled.length == 1 ? 'person' : 'people'}',
                    onTap: _toggleSettled,
                    trailing: Icon(
                      _settledOpen ? Icons.expand_less : Icons.expand_more,
                      color: look.mute,
                    ),
                  ),
                  if (_settledOpen)
                    for (final b in settled) quiet(b, 'All settled'),
                ],
              ),
            const LookSection(
              title: 'How it counts',
              children: [
                LookNote(
                  'Each person has one figure: what they owe you, less what '
                  'you owe them. Money lent, borrowed and paid back is never '
                  'spending or income. Your share of something they paid for '
                  'counts as spending on the day, so paying them back does '
                  'not count it again. Repayments pay off the oldest first, '
                  'and part payments count.',
                ),
                LookNote(
                  'If a bank alert already added the money, open that payment '
                  'and pick Borrowed, Paid back, Repaid to me or Paid for '
                  'Others instead of adding it again. Splits without names '
                  'are not counted. Settling without recording money is under '
                  'More on a person\'s page.',
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

extension on _PersonSheetState {
  Widget _personPage(FinanceProvider finance, PersonBalance? b) {
    if (b == null) {
      return const LookPage(
        title: 'Who owes who',
        body: LookSection(
          children: [LookNote('Nothing on record for this person any more.')],
        ),
      );
    }
    final look = LookColors.of(context);
    final iOwe = b.credit > 0;
    final (_, figure) = _standing(b);
    final even = figure == null && _hasOpenItems(b);
    final settled = figure == null && !even;
    final canLink = finance
        .repaymentCandidates(near: iOwe ? b.credit : b.owed, out: iOwe)
        .isNotEmpty;
    final navigator = Navigator.of(context);
    String billTitle(Tx t) =>
        finance.rowTitleFor(t) ?? (t.isLent ? 'Lent' : t.category.label);

    // It reads as "they paid me", and records nothing: asked first.
    Future<void> settleOne(
      String what,
      double left, {
      required bool mine,
      Tx? bill,
    }) async {
      final instead = mine
          ? (iOwe ? 'Pay back' : '"I paid them back" under More')
          : (iOwe || even ? '"They paid me back" under More' : 'Paid me');
      final sure = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          scrollable: true,
          title: const Text('Settle without money?'),
          content: Text(
            '${fmtMoneyTidy(left)} for $what is closed and no money is '
            'recorded. If money was paid, use $instead.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Settle'),
            ),
          ],
        ),
      );
      if (sure != true || !mounted) return;
      await _settle(b, bill: bill, extra: bill == null);
    }

    List<Widget> side(
      String title,
      List<ShareLeft> open,
      double extra,
      String extraTitle,
      String extraNote,
    ) {
      if (open.isEmpty && extra <= 0) return const [];
      return [
        LookSection(
          title: title,
          trailing: fmtMoneyTidy(open.fold(extra, (s, e) => s + e.left)),
          children: [
            for (final s in open)
              LookMoneyLine(
                title: billTitle(s.bill),
                sub: s.left == s.share
                    ? _since(s.bill.date)
                    : 'Left of ${fmtMoneyTidy(s.share)}, '
                          '${_since(s.bill.date)}',
                figure: fmtMoneyTidy(s.left),
                onTap: () => showAddTransactionSheet(context, existing: s.bill),
                button: LookButton(
                  'Settle',
                  spoken:
                      'Settle ${billTitle(s.bill)}, ${fmtMoneyTidy(s.left)}',
                  onTap: () => settleOne(
                    billTitle(s.bill),
                    s.left,
                    mine: s.bill.owedTo != null,
                    bill: s.bill,
                  ),
                ),
              ),
            if (extra > 0)
              LookMoneyLine(
                title: extraTitle,
                sub: extraNote,
                figure: fmtMoneyTidy(extra),
                button: LookButton(
                  'Settle',
                  spoken: 'Settle the extra ${fmtMoneyTidy(extra)}',
                  onTap: () => settleOne(
                    extraTitle.toLowerCase(),
                    extra,
                    mine: b.paidExtra > 0,
                  ),
                ),
              ),
          ],
        ),
      ];
    }

    // The ways that are not on the buttons below.
    void more() => showLookMore(
      context,
      title: 'More with ${b.name}',
      actions: [
        if (iOwe || even || settled)
          (
            title: 'They paid me back',
            sub: 'Record money ${b.name} gave you',
            run: () => _record(b),
          ),
        if (!iOwe)
          (
            title: 'I paid them back',
            sub: 'Record money you gave ${b.name}',
            run: () => _record(b, out: true),
          ),
        if (FinanceProvider.canLend)
          (
            title: 'Lend',
            sub: 'Money you give ${b.name} to pay back',
            run: () => _start(b, kPaidForOthersCategoryId),
          ),
        (
          title: 'Borrow',
          sub: 'Money ${b.name} gives you to pay back',
          run: () => _start(b, kBorrowedCategoryId),
        ),
        (
          title: 'They paid for me',
          sub: 'Your share counts as spending, and you owe it',
          run: () => _start(b),
        ),
        if (_hasOpenItems(b) || figure != null)
          (
            title: 'Settle without money',
            sub: 'Closes all that is open. No money is recorded',
            run: () => _settle(b),
          ),
      ],
    );

    return LookPage(
      title: b.name,
      actions: [LookButton('More', spoken: 'More with ${b.name}', onTap: more)],
      dock: [
        if (even)
          LookButton(
            'Mark all settled',
            main: true,
            onTap: () {
              holdTaps(navigator);
              _settle(b);
            },
          )
        else ...[
          if (FinanceProvider.canLend)
            LookButton(
              'Lend',
              onTap: () => _start(b, kPaidForOthersCategoryId),
            ),
          LookButton(
            'Link payment',
            spoken: 'Link a payment already here',
            onTap: canLink ? () => _link(b, out: iOwe) : null,
          ),
          LookButton(
            iOwe ? 'Pay back' : 'Paid me',
            main: true,
            spoken: iOwe
                ? 'Record money you paid ${b.name} back'
                : 'Record money ${b.name} paid you',
            onTap: () => _record(b, out: iOwe),
          ),
        ],
      ],
      body: ListView(
        padding: const EdgeInsets.only(bottom: 24),
        children: [
          LookFigure(
            art: LookArt.planet(b.name, iOwe ? kYouOwe : kOwesYou),
            figure: fmtMoneyTidy(figure ?? 0),
            bad: iOwe,
            sub: even
                ? 'What is open both ways cancels out'
                : settled
                ? 'All settled'
                : iOwe
                ? 'You owe ${b.name}'
                : '${b.name} owes you',
          ),
          ...side(
            b.mine.isEmpty && b.paidExtra <= 0 ? 'Open' : '${b.name} owes you',
            b.open,
            b.paidExtraToThem,
            'You paid extra',
            'More than you owed them',
          ),
          ...side(
            'You owe ${b.name}',
            b.mine,
            b.paidExtra,
            'They paid extra',
            'More than they owed you',
          ),
          if (!even)
            LookSection(
              children: [
                LookNote(
                  '${iOwe ? 'Pay back' : 'Paid me'} is for cash. Paid by UPI '
                  'or bank? Use Link payment.'
                  '${canLink ? '' : ' No money ${iOwe ? 'out' : 'in'} from the last 90 days to link.'}',
                ),
              ],
            ),
          if (b.repayments.isNotEmpty)
            LookSection(
              title: 'Paid back',
              children: [
                for (final r in b.repayments)
                  LookMoneyLine(
                    title: r.categoryId == kPaidBackCategoryId
                        ? 'You paid them'
                        : 'They paid you',
                    sub: [
                      _since(r.date),
                      if (r.letGo > 0) '${fmtMoneyTidy(r.letGo)} extra settled',
                    ].join('. '),
                    figure: fmtMoneyTidy(r.amount),
                    onTap: () => showAddTransactionSheet(context, existing: r),
                  ),
              ],
            ),
          if (b.settled.isNotEmpty)
            LookSection(
              children: [
                LookLine(
                  title: 'Settled',
                  sub: '${b.settled.length}',
                  onTap: _toggleSettled,
                  trailing: Icon(
                    _settledOpen ? Icons.expand_less : Icons.expand_more,
                    color: look.mute,
                  ),
                ),
                if (_settledOpen)
                  for (final s in b.settled.reversed)
                    LookMoneyLine(
                      title: billTitle(s.bill),
                      sub:
                          '${_since(s.bill.date)}. '
                          '${s.bill.owedTo != null ? 'You owed them' : 'They owed you'}',
                      figure: fmtMoneyTidy(s.share),
                      figureColor: look.mute,
                      onTap: () =>
                          showAddTransactionSheet(context, existing: s.bill),
                    ),
              ],
            ),
        ],
      ),
    );
  }
}
