part of '../screens/cockpit_tabs.dart';

// The new look's Bills: what is coming up with the lowest point of the
// balance, subscriptions, card EMIs, every reminder, the big bills and the
// calendar. What is due, the balance and every mark come from Classic's code.

/// The parts of the Bills page.
enum LookBills {
  coming('Coming up'),
  subscriptions('Subscriptions'),
  emis('EMIs');

  final String label;
  const LookBills(this.label);
}

/// Opens Bills on [view].
void openLookBills(BuildContext context, [LookBills view = LookBills.coming]) =>
    openLookPage(context, 'bills', (_) => LookBillsPage(view: view));

/// "Today", "Wed 13 Jan": no year on a day close by, though it is another.
String _billDay(DateTime d, {required DateTime now}) =>
    calendarDaysBetween(now, d).abs() > 1 &&
        calendarDaysBetween(now, d).abs() < 90
    ? fmtCountIn(DateTime(d.year, d.month, d.day))
    : fmtDayHeading(d, now: now);

/// One line of Bills. [covered]: a reminder whose bill is listed already, as
/// its card's own or as a payment waiting for review.
typedef _BillRow = ({
  DueBill bill,
  ForwardKind kind,
  String? categoryId,
  bool covered,
});

/// Everything Bills lists, as of [now].
class _BillsAhead {
  final DateTime now;
  final ForwardSeries series;
  final double headline;
  final double waiting;

  /// What a detected payment's actions are looked up in.
  final List<RecurringHit> hits;

  /// The map's bills tile: every bill still due this month.
  final List<DueBill> month;

  /// Due by the month's end and not in [month]: money in, savings, and
  /// reminders [month] leaves out because their bill is there already.
  final List<_BillRow> also;

  /// After the month's end.
  final List<_BillRow> later;

  /// Cards whose bill is paid or has not come yet.
  final List<UpcomingItem> cards;

  /// Each card EMI plan's whole bill, by [idOf] of its charges in [month].
  final Map<String, double> instalments;

  const _BillsAhead._({
    required this.now,
    required this.series,
    required this.headline,
    required this.waiting,
    required this.hits,
    required this.month,
    required this.also,
    required this.later,
    required this.cards,
    required this.instalments,
  });

  static DateTime _day(DateTime d) => DateTime(d.year, d.month, d.day);

  static String idOf(DueBill b) =>
      '${b.patternKey ?? b.reminderId ?? b.emiPlanId ?? b.cardId} '
      '${_day(b.due)}';

  static (Object, _BillsAhead)? _last;

  /// Worked out once per ledger, hidden payments and day: finding the
  /// regular payments reads every row.
  factory _BillsAhead.of(BuildContext context) {
    final finance = context.watch<FinanceProvider>();
    final hiddenKey = context.select<SettingsProvider, String>(
      (s) => hiddenListKey(s.hiddenUpcoming),
    );
    final now = finance.figuresNow;
    final key = (finance, finance.revision, hiddenKey, _day(now));
    if (_last case (final k, final kept) when k == key) return kept;
    final made = _BillsAhead._make(
      finance,
      context.read<SettingsProvider>().hiddenUpcoming,
      now,
    );
    _last = (key, made);
    return made;
  }

  factory _BillsAhead._make(
    FinanceProvider finance,
    Set<String> hidden,
    DateTime now,
  ) {
    final patterns = regularPayments(finance, now);
    final (:series, :headline, :waiting) = aheadSeries(
      finance,
      patterns: patterns,
      hidden: hidden,
      now: now,
    );
    // The bills do not depend on the cap, but without one there is no answer
    // at all.
    final counted = computeSafeToSpend(
      finance,
      cap: 1,
      patterns: patterns,
      hidden: hidden,
      now: now,
    )!.bills;
    final month = everyBillThisMonth(finance, counted, now);
    final monthEnd = DateTime(now.year, now.month + 1, 0);
    bool soon(DueBill b) => !_day(b.due).isAfter(monthEnd);
    final items = series.days.expand((d) => d.items).toList();
    // By the same rules, what comes after the month: the cards' bills that
    // are out, and the reminders no card's bill stands for.
    final next = [
      for (final b in everyBillThisMonth(
        finance,
        [
          ...counted,
          for (final i in items)
            if (i.kind == ForwardKind.spend &&
                i.bill.reminderId != null &&
                !soon(i.bill))
              i.bill,
        ],
        now,
        till: series.last.date,
      ))
        if (!soon(b)) b,
    ];
    final own = {
      for (final b in [...month, ...next]) idOf(b),
    };
    final listed = {for (final b in month) idOf(b)};
    final instalments = <String, double>{};
    final rest = <_BillRow>[];
    void add(DueBill b, ForwardKind kind, String? categoryId) => rest.add((
      bill: b,
      kind: kind,
      categoryId: categoryId,
      covered:
          b.reminderId != null &&
          kind != ForwardKind.income &&
          !own.contains(idOf(b)),
    ));
    // As the balance ahead has it: a card's bill saves nothing.
    ForwardKind kindOf(String? categoryId) =>
        categoryId != null &&
            categoryId != kCardBillCategoryId &&
            isTransferCategory(categoryId)
        ? ForwardKind.savings
        : ForwardKind.spend;
    for (final item in items) {
      final id = idOf(item.bill);
      if (listed.add(id)) {
        add(item.bill, item.kind, item.categoryId);
      } else if (item.bill.emiPlanId != null) {
        instalments[id] = item.bill.amount;
      }
    }
    final marks = BillMarks(finance, now);
    for (final b in next) {
      if (!listed.add(idOf(b))) continue;
      final category = marks.reminderOf(b)?.categoryId;
      add(b, kindOf(category), category);
    }
    final cards = <UpcomingItem>[];
    for (final u in buildUpcomingItems(
      finance,
      hits: patterns,
      hidden: hidden,
      now: now,
    )) {
      if (u.muted) {
        cards.add(u);
        continue;
      }
      // Every card bill that is out, and what Next 7 days lists.
      if (u.card == null && !showsInNext7Days(u)) continue;
      final bill = DueBill(
        due: u.due,
        label: u.label,
        amount: u.amount ?? 0,
        patternKey: u.hideKey,
        reminderId: u.reminder?.id,
        cardId: u.card?.id,
      );
      if (listed.add(idOf(bill))) {
        add(
          bill,
          u.type == TxType.income ? ForwardKind.income : kindOf(u.categoryId),
          u.categoryId,
        );
      }
    }
    rest.sort((a, b) => a.bill.due.compareTo(b.bill.due));
    return _BillsAhead._(
      now: now,
      series: series,
      headline: headline,
      waiting: waiting,
      hits: [
        ...patterns,
        for (final i in cachedSubscriptions(finance, hidden).active) i.hit,
      ],
      month: month,
      also: rest.where((r) => soon(r.bill)).toList(),
      later: rest.where((r) => !soon(r.bill)).toList(),
      cards: cards,
      instalments: instalments,
    );
  }

  DateTime get today => _day(now);
  DateTime get monthEnd => DateTime(now.year, now.month + 1, 0);

  /// The balance after [b]'s day, when [b] is part of it.
  double? after(DueBill b) {
    final due = _day(b.due);
    final id = idOf(b);
    for (final d in series.days) {
      if (d.date.isBefore(due)) continue;
      return d.items.any((i) => idOf(i.bill) == id) ? d.balance : null;
    }
    return null;
  }
}

class LookBillsPage extends StatefulWidget {
  final LookBills view;

  const LookBillsPage({super.key, this.view = LookBills.coming});

  @override
  State<LookBillsPage> createState() => _LookBillsPageState();
}

class _LookBillsPageState extends State<LookBillsPage> {
  late LookBills _view = widget.view;

  @override
  Widget build(BuildContext context) {
    final finance = context.watch<FinanceProvider>();
    final cards = [
      for (final a in finance.openAccounts)
        if (a.isCard) a,
    ];
    return LookPage(
      title: 'Bills',
      actions: [
        if (_view == LookBills.coming)
          LookButton(
            'Add',
            spoken: 'Add a bill',
            onTap: () => showReminderEditor(context),
          ),
        if (_view == LookBills.emis && cards.isNotEmpty)
          LookButton(
            'Add',
            spoken: 'Add an EMI plan',
            onTap: () => _addEmiPlan(context, cards),
          ),
      ],
      body: ListView(
        padding: const EdgeInsets.only(bottom: 24),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(kLookSide, 2, kLookSide, 12),
            child: LookChoices([
              for (final v in LookBills.values)
                LookChip(
                  v.label,
                  on: v == _view,
                  onTap: () => setState(() => _view = v),
                ),
            ]),
          ),
          switch (_view) {
            LookBills.coming => const _ComingBills(),
            LookBills.subscriptions => const _LookSubscriptions(),
            LookBills.emis => _LookEmis(cards: cards),
          },
        ],
      ),
    );
  }
}

/// This month's bills, each with Paid, and Undo while its mark stands.
/// Bills and its calendar both list them.
class _MonthBills extends StatefulWidget {
  final _BillsAhead ahead;

  const _MonthBills(this.ahead);

  @override
  State<_MonthBills> createState() => _MonthBillsState();
}

class _MonthBillsState extends State<_MonthBills> {
  /// Marked paid on this visit.
  final List<({DueBill bill, BillUndo undo})> _paid = [];

  void _pay(BillMarks marks, DueBill bill) {
    holdTaps(Navigator.of(context));
    final undo = marks.markPaid(bill);
    if (undo == null) return;
    final entry = (bill: bill, undo: undo);
    setState(
      () => _paid
        // Marked unpaid elsewhere since, and paid here again.
        ..removeWhere((p) => _BillsAhead.idOf(p.bill) == _BillsAhead.idOf(bill))
        ..add(entry),
    );
    showUndoSnackBar(
      context,
      '${bill.label} marked paid',
      () => _undo(entry),
      icon: Icons.task_alt,
      tone: AppToastTone.success,
    );
  }

  void _undo(({DueBill bill, BillUndo undo}) entry) {
    // Its toast outlives the row's own Undo, and the page.
    if (!_paid.remove(entry)) return;
    if (mounted) setState(() {});
    if (entry.undo.current()) entry.undo.run();
  }

  @override
  Widget build(BuildContext context) {
    final ahead = widget.ahead;
    final finance = context.watch<FinanceProvider>();
    final marks = BillMarks(finance, ahead.now);
    final navigator = Navigator.of(context);
    final paid = [
      for (final p in _paid)
        if (p.undo.current()) p,
    ];
    final month = ahead.month;
    final total = month.fold(0.0, (s, b) => s + b.amount);
    final rows = <(DateTime, Widget)>[
      for (final b in month)
        (
          b.due,
          _BillLine(
            ahead: ahead,
            row: (
              bill: b,
              kind: ForwardKind.spend,
              categoryId: null,
              covered: false,
            ),
            // Add it for me and card EMI charges record their own payment on
            // the day: marking them paid would skip that.
            onPaid:
                b.emiPlanId != null ||
                    (marks.reminderOf(b)?.autoAdd ?? false) ||
                    marks.payFirstFor(b) != null
                ? null
                : () => _pay(marks, b),
          ),
        ),
      for (final p in paid)
        (
          p.bill.due,
          LookMoneyLine(
            title: p.bill.label,
            sub: 'Marked paid',
            figure: p.bill.amount == 0 ? '' : fmtMoneyWhole(p.bill.amount),
            struck: true,
            button: LookButton(
              'Undo',
              spoken: 'Undo marking ${p.bill.label} paid',
              onTap: () {
                holdTaps(navigator);
                _undo(p);
              },
            ),
          ),
        ),
    ]..sort((a, b) => a.$1.compareTo(b.$1));
    final by = fmtDateCompact(ahead.monthEnd);
    return LookSection(
      title: month.isEmpty
          ? 'No bills due by $by'
          : '${month.length} ${month.length == 1 ? 'bill' : 'bills'} due by $by',
      trailing: total == 0 ? '' : fmtMoneyWhole(total),
      children: [for (final (_, w) in rows) w],
    );
  }
}

/// One line of Bills: what it is, its day and the balance after it. A tap
/// opens what stands behind it: the reminder's or the payment's actions, the
/// EMI plan or the card.
class _BillLine extends StatelessWidget {
  final _BillsAhead ahead;
  final _BillRow row;
  final VoidCallback? onPaid;

  const _BillLine({required this.ahead, required this.row, this.onPaid});

  @override
  Widget build(BuildContext context) {
    final look = LookColors.of(context);
    final finance = context.read<FinanceProvider>();
    final hideIncome = context.select<SettingsProvider, bool>(
      (s) => s.hideIncome,
    );
    final b = row.bill;
    final income = row.kind == ForwardKind.income;
    final marks = BillMarks(finance, ahead.now);
    final reminder = marks.reminderOf(b);
    final due = _BillsAhead._day(b.due);
    final late = due.isBefore(ahead.today);
    // A detected payment's date is the app's guess.
    final guess = b.patternKey != null;
    final day = _billDay(due, now: ahead.now);
    final after = ahead.after(b);
    final instalment = ahead.instalments[_BillsAhead.idOf(b)];
    final account = finance.accountById(reminder?.accountId ?? '');
    final card = finance.accountById(b.cardId ?? '');
    final facts = [
      late
          ? guess
                ? 'Expected $day, not seen yet'
                : 'Overdue since $day'
          : guess
          ? 'Expected $day'
          : day,
      if (row.covered)
        'The same as a bill listed here, or as a payment waiting for '
            'review'
      else
        ?marks.payFirstFor(b),
      if (row.kind == ForwardKind.savings) 'To savings',
      // On this month's list an EMI is its charges alone.
      if (b.emiPlanId != null && ahead.month.contains(b))
        instalment == null
            ? 'Charges, added for you'
            : 'Charges on the ${fmtMoneyWhole(instalment)} instalment, added '
                  'for you',
      if (reminder?.autoAdd ?? false)
        'Added for you on the day'
            '${account == null ? ', on no account' : ' from ${account.displayName}'}',
      if (b.cardId != null)
        card != null && finance.isOrphanedAccount(card)
            ? 'Not counted. No payments use the card'
            : 'Already in your balance'
      else if (b.amount == 0)
        'No amount set'
      else if (after != null)
        '${fmtMoneyWhole(after)} after',
    ];
    final open = b.cardId != null
        ? () => showLookAccount(context, b.cardId!)
        : billOpens(
            context,
            finance,
            b,
            (ctx, key) => ahead.hits.any((h) => h.key == key)
                ? () => showDetectedActions(ctx, key, ahead.hits)
                : null,
          );
    return LookMoneyLine(
      key: ValueKey('bill-${_BillsAhead.idOf(b)}'),
      title: b.label.replaceAll(' · ', ', '),
      sub: facts.join('. '),
      figure: b.amount == 0
          ? ''
          : income
          ? hideIncome
                ? kMaskedAmount
                : '+${fmtMoneyWhole(b.amount)}'
          : fmtMoneyWhole(b.amount),
      figureColor: income
          ? look.income
          : late
          ? look.out
          : null,
      onTap: open,
      button: switch (onPaid) {
        null => null,
        final paid => LookButton(
          'Paid',
          spoken: [
            'Mark ${b.label} paid',
            'due $day',
            if (b.amount > 0) fmtMoneyWhole(b.amount),
          ].join(', '),
          onTap: paid,
        ),
      },
    );
  }
}

class _ComingBills extends StatelessWidget {
  const _ComingBills();

  @override
  Widget build(BuildContext context) {
    final finance = context.watch<FinanceProvider>();
    final hideIncome = context.select<SettingsProvider, bool>(
      (s) => s.hideIncome,
    );
    final ahead = _BillsAhead.of(context);
    final series = ahead.series;
    final lowest = series.lowest;
    final last = series.last;
    final navigator = Navigator.of(context);
    String on(DateTime d) =>
        d == ahead.today ? 'today' : 'on ${_billDay(d, now: ahead.now)}';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        LookFigure(
          art: LookArt.comet,
          figure: fmtMoneyWhole(lowest.balance),
          bad: asShown(lowest.balance, fmtMoneyWhole) < 0,
          sub:
              'is the lowest your balance gets, ${on(lowest.date)}. It is '
              '${fmtMoneyWhole(last.balance)} ${on(last.date)}.',
        ),
        _MonthBills(ahead),
        if (ahead.also.isNotEmpty)
          LookSection(
            title: 'Also by ${fmtDateCompact(ahead.monthEnd)}',
            children: [
              for (final r in ahead.also) _BillLine(ahead: ahead, row: r),
            ],
          ),
        if (ahead.later.isNotEmpty)
          LookSection(
            title: 'After that, till ${fmtDateCompact(last.date)}',
            children: [
              for (final r in ahead.later) _BillLine(ahead: ahead, row: r),
            ],
          ),
        if (ahead.cards.isNotEmpty)
          LookSection(
            title: 'Cards with nothing due now',
            children: [
              for (final u in ahead.cards)
                LookMoneyLine(
                  title: u.label,
                  sub: u.paid
                      ? 'Paid. Next due ${_billDay(u.due, now: ahead.now)}'
                      : 'Comes ${_billDay(u.cardStatus!.statementDate!, now: ahead.now)}, '
                            'due ${_billDay(u.due, now: ahead.now)}',
                  figure: fmtMoneyWhole(u.amount!),
                  onTap: () => showLookAccount(context, u.card!.id),
                  button: u.paid
                      ? LookButton(
                          'Mark unpaid',
                          spoken: 'Mark ${u.label} unpaid',
                          onTap: () {
                            holdTaps(navigator);
                            markCardUnpaid(context, u.card!);
                          },
                        )
                      : null,
                ),
            ],
          ),
        LookSection(
          children: [
            LookLine(
              title: 'Show as a calendar',
              opens: true,
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => const _LookBillsCalendar(),
                ),
              ),
            ),
            LookLine(
              title: 'All reminders',
              sub: finance.reminders.isEmpty
                  ? 'None yet'
                  : '${finance.reminders.length}, those further ahead too',
              opens: true,
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(builder: (_) => const _LookReminders()),
              ),
            ),
            LookLine(
              title: 'Big bills ahead',
              sub: 'The ones that come every 3, 6 or 12 months',
              opens: true,
              onTap: () => openLookBigBills(context),
            ),
          ],
        ),
        LookSection(
          title: 'How the balance moves',
          children: [
            for (final (name, amount) in [
              ('Your balance now', ahead.headline),
              if (ahead.waiting > 0) ('Waiting for review', -ahead.waiting),
              if (series.spendReminders > 0)
                ('Reminders', -series.spendReminders),
              if (series.spendSubscriptions > 0)
                ('Regular payments', -series.spendSubscriptions),
              if (series.cardEmi > 0) ('Card EMIs', -series.cardEmi),
              if (series.savings > 0) ('To savings', -series.savings),
              if (series.income > 0) ('Money in', series.income),
              ('On ${_billDay(last.date, now: ahead.now)}', last.balance),
            ])
              LookMoneyLine(
                title: name,
                figure: name == 'Money in'
                    ? hideIncome
                          ? kMaskedAmount
                          : '+${fmtMoneyWhole(amount)}'
                    : fmtMoneyWhole(amount),
              ),
            const LookNote(
              'Only bills, subscriptions and income the app knows about. No '
              'everyday spending is guessed.',
            ),
          ],
        ),
      ],
    );
  }
}

/// The bills of the next [kAheadDays] days, month by month: darker days cost
/// more. A tap shows the day.
class _LookBillsCalendar extends StatelessWidget {
  const _LookBillsCalendar();

  static const _shades = [
    Color(0xFFDAD9FF),
    Color(0xFFA7A5FF),
    Color(0xFF8683F5),
  ];

  @override
  Widget build(BuildContext context) {
    final look = LookColors.of(context);
    final ahead = _BillsAhead.of(context);
    final byDay = <DateTime, List<DueBill>>{};
    for (final b in [
      ...ahead.month,
      for (final r in [...ahead.also, ...ahead.later])
        if (r.kind != ForwardKind.income && !r.covered) r.bill,
    ]) {
      final due = _BillsAhead._day(b.due);
      // An overdue one waits on today.
      (byDay[due.isBefore(ahead.today) ? ahead.today : due] ??= []).add(b);
    }
    double sum(DateTime d) =>
        (byDay[d] ?? const []).fold(0.0, (s, b) => s + b.amount);
    final most = byDay.keys.map(sum).fold(0.0, (m, v) => v > m ? v : m);
    final last = ahead.series.last.date;

    Widget cell(DateTime d) {
      final bills = byDay[d];
      final inside = !d.isBefore(ahead.today) && !d.isAfter(last);
      final amount = sum(d);
      final color = bills == null
          ? inside
                ? look.panel
                : look.page
          : _shades[most <= 0
                ? 0
                : (amount / most * _shades.length).ceil().clamp(1, 3) - 1];
      final picture = look.isSpace && inside
          ? spaceDayPicture(
              context,
              // One with no amount is still a bill.
              share: bills == null
                  ? 0
                  : most <= 0
                  ? 0.1
                  : math.max(0.1, amount / most),
            )
          : null;
      final ink = picture != null
          ? look.ink
          : bills == null
          ? inside
                ? look.ink
                : look.mute
          : kBlockInk;
      return LookBlock(
        color: picture == null ? color : Colors.transparent,
        label: [
          _billDay(d, now: ahead.now),
          if (bills == null)
            'nothing due'
          else ...[
            '${bills.length} ${bills.length == 1 ? 'bill' : 'bills'}',
            if (amount > 0) fmtMoneyWhole(amount),
          ],
        ].join(', '),
        onTap: inside
            ? () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => LookDayPage(
                    now: ahead.now,
                    day: d,
                    bills: bills ?? const [],
                    ahead: d.isAfter(ahead.today),
                    choice: null,
                  ),
                ),
              )
            : null,
        child: DecoratedBox(
          position: DecorationPosition.foreground,
          decoration: BoxDecoration(
            border: d == ahead.today
                ? Border.all(color: look.ink, width: 2)
                : null,
            borderRadius: BorderRadius.circular(
              look.isSpace ? 16 : kLookRadius,
            ),
          ),
          child: lookDayWords(
            picture,
            Padding(
              padding: const EdgeInsets.all(4),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Flexible(
                    child: FittedBox(
                      child: Text(
                        '${d.day}',
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                          color: ink,
                        ),
                      ),
                    ),
                  ),
                  if (amount > 0)
                    Flexible(
                      child: FittedBox(
                        child: Text(
                          fmtMoneyCompact(amount),
                          style: TextStyle(fontSize: 12, color: ink),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    Widget month(DateTime m) {
      final days = daysInMonth(m.year, m.month);
      final cells = [
        for (var i = 1; i < m.weekday; i++) null,
        for (var i = 1; i <= days; i++) DateTime(m.year, m.month, i),
      ];
      return LookSection(
        title: fmtMonth(m),
        children: [
          Row(
            children: [
              for (final l in const ['M', 'T', 'W', 'T', 'F', 'S', 'S'])
                Expanded(
                  child: ExcludeSemantics(
                    child: Text(
                      l,
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 14, color: look.mute),
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 4),
          for (var w = 0; w < cells.length; w += 7)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: SizedBox(
                height: 52,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 4,
                  children: [
                    for (var i = w; i < w + 7; i++)
                      Expanded(
                        child: switch (i < cells.length ? cells[i] : null) {
                          null => const SizedBox.shrink(),
                          final d => cell(d),
                        },
                      ),
                  ],
                ),
              ),
            ),
        ],
      );
    }

    final first = DateTime(ahead.now.year, ahead.now.month);
    return LookPage(
      title: 'Bills on a calendar',
      body: ListView(
        padding: const EdgeInsets.only(bottom: 24),
        children: [
          for (
            var m = first;
            !m.isAfter(last);
            m = DateTime(m.year, m.month + 1)
          )
            month(m),
          LookSection(
            children: [
              LookNote(
                '${look.isSpace ? 'Larger and warmer' : 'Darker'} is more. Tap '
                'a day to see its bills.',
              ),
            ],
          ),
          _MonthBills(ahead),
        ],
      ),
    );
  }
}

/// Every reminder, those far ahead, finished or with no amount too.
class _LookReminders extends StatelessWidget {
  const _LookReminders();

  @override
  Widget build(BuildContext context) {
    final finance = context.watch<FinanceProvider>();
    final hideIncome = context.select<SettingsProvider, bool>(
      (s) => s.hideIncome,
    );
    final now = finance.figuresNow;
    final navigator = Navigator.of(context);
    const section = _RemindersSection();
    return LookPage(
      title: 'All reminders',
      actions: [
        LookButton(
          'Add',
          spoken: 'Add a bill',
          onTap: () => showReminderEditor(context),
        ),
      ],
      body: ListView(
        padding: const EdgeInsets.fromLTRB(kLookSide, 0, kLookSide, 24),
        children: [
          const LookNote(
            'Bills the app cannot detect from SMS: cash, a new payee, money '
            'to send home. You are told from 2 days before they are due, '
            'while Payment reminders is on.',
          ),
          LookLine(
            title: 'Notification settings',
            opens: true,
            onTap: () => goNotificationSettings(context),
          ),
          if (finance.reminders.isEmpty) const LookNote('No reminders yet.'),
          for (final r in finance.reminders)
            LookMoneyLine(
              key: ValueKey('reminder-${r.id}'),
              leading: CategoryMark(categoryById(r.categoryId)),
              title: r.name,
              sub: [
                reminderCycleLabel(r),
                if (r.autoAdd) 'Added for you',
                if (reminderFinished(r, now))
                  'Done'
                else if (reminderPaidThisPeriod(r, now))
                  'Paid'
                else
                  'Next ${_billDay(reminderNextDue(r, now), now: now)}',
              ].join('. '),
              figure: r.expectedAmount == null
                  ? ''
                  : hideIncome && reminderIsIncome(r)
                  ? kMaskedAmount
                  : fmtMoneyTidy(r.expectedAmount!),
              onTap: () =>
                  showReminderEditor(context, existing: r, allowDelete: true),
              button: _RemindersSection._markedPaid(r, now)
                  ? LookButton(
                      'Mark unpaid',
                      spoken: 'Mark ${r.name} unpaid',
                      onTap: () {
                        holdTaps(navigator);
                        section._markUnpaid(context, r);
                      },
                    )
                  : null,
            ),
        ],
      ),
    );
  }
}

/// Opens the bills that come every 3, 6 or 12 months.
void openLookBigBills(BuildContext context) =>
    openLookPage(context, 'big bills', (_) => const _LookBigBills());

class _LookBigBills extends StatelessWidget {
  const _LookBigBills();

  @override
  Widget build(BuildContext context) {
    final finance = context.watch<FinanceProvider>();
    final ahead = _BillsAhead.of(context);
    final plan = buildBigBillsPlan(
      finance,
      patterns: regularPayments(finance, ahead.now),
      hidden: context.read<SettingsProvider>().hiddenUpcoming,
      now: ahead.now,
    );
    return LookPage(
      title: 'Big bills ahead',
      body: ListView(
        padding: const EdgeInsets.only(bottom: 24),
        children: [
          LookFigure(
            art: LookArt.comet,
            figure: fmtMoneyWhole(plan.monthly),
            sub: 'a month to set aside. ${fmtMoneyWhole(plan.yearly)} a year.',
          ),
          LookSection(children: [BigBillsStrip(plan: plan, height: 96)]),
          LookSection(
            children: [
              if (plan.isEmpty)
                const LookNote('No quarterly, half-yearly or yearly bills.'),
              for (final b in plan.bills)
                LookMoneyLine(
                  leading: CategoryMark(categoryById(b.categoryId)),
                  title: b.label,
                  sub:
                      '${b.cycle.label}, next '
                      '${_billDay(b.nextDue, now: ahead.now)}. '
                      '${fmtMoneyWhole(b.monthly)} a month',
                  figure: fmtMoneyWhole(b.amount),
                  onTap: switch (finance.reminders
                      .where((r) => r.id == b.reminderId)
                      .firstOrNull) {
                    null => () => openLookBills(
                      context,
                      LookBills.subscriptions,
                    ),
                    final r => () => showReminderEditor(context, existing: r),
                  },
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _LookSubscriptions extends StatelessWidget {
  const _LookSubscriptions();

  @override
  Widget build(BuildContext context) {
    final finance = context.watch<FinanceProvider>();
    context.select<SettingsProvider, String>(
      (s) => hiddenListKey(s.hiddenUpcoming),
    );
    final summary = cachedSubscriptions(
      finance,
      context.read<SettingsProvider>().hiddenUpcoming,
    );
    final now = finance.figuresNow;
    final saves = summary.active.any((i) => i.isSavings);
    void open(SubscriptionItem i, _SubKind kind) =>
        _SubscriptionTile(item: i, kind: kind)._actions(context);
    TxCategory category(SubscriptionItem i) =>
        categoryById(i.hit.categoryId, fallbackType: i.hit.type);
    String cycle(SubscriptionItem i) =>
        (finance.subscriptionPinOf(i.hit.key) ?? SubscriptionCycle.monthly)
            .label
            .toLowerCase();

    Widget line(SubscriptionItem i, _SubKind kind) => LookMoneyLine(
      leading: CategoryMark(category(i)),
      title: i.hit.label,
      sub: [
        if (kind == _SubKind.active)
          '${_billDay(i.hit.nextDue, now: now)}, ${cycle(i)}'
        else if (i.hit.type == TxType.expense)
          'Last paid ${_billDay(i.hit.lastDate, now: now)}'
        else
          'Last received ${_billDay(i.hit.lastDate, now: now)}',
        if (kind == _SubKind.active)
          if (i.priceRise case final rise?)
            'Up ${fmtMoneyTidy(rise.amount)} since '
                '${fmtDateCompact(rise.since)}',
        if (i.isSavings) 'Savings',
        if (finance.subscriptionPinOf(i.hit.key) != null) 'Marked by you',
      ].join('. '),
      figure: fmtMoneyTidy(i.hit.expectedAmount),
      onTap: () => open(i, kind),
      button: kind == _SubKind.hidden
          ? LookButton(
              'Unhide',
              spoken: 'Unhide ${i.hit.label}',
              onTap: () {
                holdTaps(Navigator.of(context));
                context.read<SettingsProvider>().unhideUpcoming(i.hit.key);
              },
            )
          : null,
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        LookFigure(
          art: LookArt.comet,
          figure: fmtMoneyTidy(summary.monthlyTotal),
          sub: [
            'a month',
            '${fmtMoneyTidy(summary.yearlyTotal)} a year',
            if (saves)
              'And ${fmtMoneyTidy(summary.savingsMonthlyTotal)} a month to '
                  'savings, ${fmtMoneyTidy(summary.savingsYearlyTotal)} a year',
          ].join('. '),
        ),
        const SizedBox(height: 14),
        LookBlocks([
          for (final i in summary.active)
            (
              key: ValueKey('subscription-${i.hit.key}'),
              name: i.hit.label,
              figure: fmtMoneyTidy(i.hit.expectedAmount),
              // Sized by what it costs a month: a yearly figure says so.
              sub:
                  // One word, or a narrow block breaks the date.
                  '${_billDay(i.hit.nextDue, now: now).replaceAll(' ', '\u{00A0}')}'
                  '${cycle(i) == 'monthly' ? '' : ', ${cycle(i)}'}',
              weight: i.monthly,
              color: blockColor(category(i).color),
              planet: category(i).id,
              striped: false,
              spoken:
                  '${i.hit.label}, ${fmtMoneyTidy(i.hit.expectedAmount)} '
                  '${cycle(i)}',
              onTap: () => open(i, _SubKind.active),
            ),
        ]),
        if (summary.active.isEmpty)
          const LookSection(
            children: [LookNote('No regular payments spotted yet.')],
          )
        else
          LookSection(
            title: 'Next payments',
            children: [
              for (final i in summary.active) line(i, _SubKind.active),
            ],
          ),
        if (summary.stopped.isNotEmpty)
          LookSection(
            title: 'Stopped',
            children: [
              for (final i in summary.stopped) line(i, _SubKind.stopped),
            ],
          ),
        if (summary.hidden.isNotEmpty)
          LookSection(
            title: 'Hidden',
            children: [
              for (final i in summary.hidden) line(i, _SubKind.hidden),
            ],
          ),
        const LookSection(
          title: 'How they are found',
          children: [
            LookNote(
              '3 or more payments to the same shop about a month apart, and '
              'the ones you mark as a subscription on a payment. More than a '
              'week past its date, one moves to Stopped. Hiding one also '
              'hides it from Coming up.',
            ),
          ],
        ),
      ],
    );
  }
}

class _LookEmis extends StatelessWidget {
  final List<Account> cards;

  const _LookEmis({required this.cards});

  @override
  Widget build(BuildContext context) {
    final finance = context.watch<FinanceProvider>();
    final plans = openCardEmiPlans(finance);
    final now = finance.figuresNow;
    if (plans.isEmpty) {
      return LookSection(
        title: 'No EMI plans',
        children: [
          const LookNote(
            '$kEmiWhatItIs Add one to see each bill coming up and keep the '
            'part not billed yet out of your balance.',
          ),
          if (cards.isEmpty) ...[
            const LookNote('No open credit card yet. Add one first.'),
            LookButton(
              'Open Accounts',
              main: true,
              onTap: () => goAccounts(context),
            ),
          ] else
            LookButton(
              'Add an EMI plan',
              main: true,
              onTap: () => _addEmiPlan(context, cards),
            ),
        ],
      );
    }
    final (:coming, :notBilled) = _emiTotals(finance, plans);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        LookFigure(
          art: LookArt.comet,
          figure: fmtMoneyWhole(notBilled),
          sub:
              'not billed yet, on ${plans.length} '
              '${plans.length == 1 ? 'plan' : 'plans'}. '
              '${fmtMoneyWhole(coming)} is billed in the next $kAheadDays days.',
        ),
        LookSection(
          title: 'Plans',
          children: [
            for (final e in plans)
              LookMoneyLine(
                key: ValueKey('emis-tab-${e.plan.id}'),
                title: e.plan.label.trim().isEmpty
                    ? 'EMI'
                    : e.plan.label.trim(),
                sub:
                    '${e.card.displayName}. '
                    '${fmtMoneyWhole(e.plan.unbilled(now))} not billed yet. '
                    '${e.plan.monthsLeft(now)} of '
                    '${e.plan.months} months left, next '
                    '${fmtDateCompact(e.next.date)}',
                bar: LookBar(
                  share: 1 - e.plan.monthsLeft(now) / e.plan.months,
                  color: const Color(0xFF7FC0FA),
                ),
                figure: fmtMoneyWhole(e.next.total),
                onTap: () =>
                    showEmiPlanEditor(context, card: e.card, existing: e.plan),
              ),
          ],
        ),
        const LookSection(
          title: 'What it is',
          children: [
            LookNote(
              '$kEmiWhatItIs The part not billed yet stays out of your '
              'balance. Each bill\'s interest, fee and GST count as spending '
              'on its day.',
            ),
          ],
        ),
      ],
    );
  }
}
