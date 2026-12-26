part of '../screens/card_rewards_page.dart';

// The new look's Rewards of one card. The rules, their saving and their Undo
// are Classic's.

const _groupColors = [
  Color(0xFFF28D7B),
  Color(0xFFA7A5FF),
  Color(0xFF6ADBB8),
  Color(0xFFF3D36B),
  Color(0xFF7FC0FA),
];

extension on _CardRewardsPageState {
  Widget _rewardsPage(Account? account) {
    if (account == null) return const LookGone();
    if (!account.isCard) {
      return const LookPage(
        title: 'Card rewards',
        body: LookSection(children: [LookNote('This card no longer exists.')]),
      );
    }
    final finance = context.watch<FinanceProvider>();
    final look = LookColors.of(context);
    final rewards = account.rewards;
    final groups = rewards?.groups ?? const <RewardGroup>[];
    final points = _unit == RewardUnit.points;
    final earned = finance.cardRewardsFor(account);
    final period = account.statementDay == null ? 'this month' : 'this cycle';
    String money(double v) => points ? fmtPoints(v) : fmtMoneyTidy(v);
    return LookPage(
      title: '${account.displayName} rewards',
      actions: [
        LookButton(
          'Add',
          spoken: 'Add a group',
          onTap: () => _editGroup(groups, null),
        ),
      ],
      body: UnfocusOnScroll(
        child: ListView(
          padding: const EdgeInsets.only(bottom: 24),
          children: [
            LookFigure(
              art: LookArt.star(),
              figure: earned == null
                  ? points
                        ? '0'
                        : fmtMoneyWhole(0)
                  : points
                  ? _wholePoints.format(earned.earned)
                  : fmtMoneyWhole(earned.earned),
              sub: [
                '${points ? 'points ' : ''}earned $period, about',
                if (earned?.rupees case final worth?)
                  'Worth ${fmtMoneyWhole(worth)}',
                if (earned != null)
                  if (finance.cardRewardsFor(account, back: 1) case final last?)
                    rewardCycleLine(
                      account,
                      cardCycleOf(account, finance.figuresNow),
                      last,
                    ).replaceAll(' · ', ', '),
              ].join('. '),
            ),
            LookSection(
              children: [
                LookChoices([
                  LookChip(
                    'Cashback',
                    on: !points,
                    onTap: points
                        ? () => _switchUnit(RewardUnit.cashback)
                        : () {},
                  ),
                  LookChip(
                    'Points',
                    on: points,
                    onTap: points
                        ? () {}
                        : () => _switchUnit(RewardUnit.points),
                  ),
                ]),
                LookNote(
                  points
                      ? 'Rates are points per ₹100 spent.'
                      : 'Rates are a percent of each spend.',
                ),
              ],
            ),
            LookSection(
              title: 'Groups',
              children: [
                if (groups.isEmpty)
                  const LookNote(
                    'A group is a few categories or shop names that earn one '
                    'rate, with a least payment and a most per cycle if the '
                    'card has them.',
                  ),
                for (final (i, g) in groups.indexed)
                  LookMoneyLine(
                    title:
                        '${rewardGroupName(g)}, '
                        '${rewardRateLabel(_unit, g.rate)}',
                    sub: [
                      if (g.cap case final cap?)
                        '${money(earned?.byGroup[g.id] ?? 0)} of ${money(cap)} '
                            'a cycle',
                      if (g.minimum case final least?)
                        'From ${fmtMoneyTidy(least)} a payment',
                      if (g.categoryIds.isNotEmpty)
                        [for (final id in g.categoryIds) categoryById(id).label]
                            .join(', '),
                      if (g.merchantWords.isNotEmpty)
                        'Shops: ${g.merchantWords.join(', ')}',
                    ].join('. '),
                    bar: g.cap == null
                        ? null
                        : LookBar(
                            share: (earned?.byGroup[g.id] ?? 0) / g.cap!,
                            color: _groupColors[i % _groupColors.length],
                          ),
                    figure: money(earned?.byGroup[g.id] ?? 0),
                    figureColor: (earned?.byGroup[g.id] ?? 0) > 0
                        ? look.income
                        : null,
                    onTap: () => _editGroup(groups, i),
                  ),
                const SizedBox(height: 12),
                TextField(
                  controller: _baseCtrl,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  decoration: lookBoxField(context, label: 'Everything else')
                      .copyWith(
                        suffixText: points ? 'points per ₹100' : '%',
                        helperText: 'The rate for payments no group takes',
                        errorText: _baseError,
                      ),
                  onChanged: (_) {
                    _update(() {});
                    if (_base != null) _save();
                  },
                ),
                if (points) ...[
                  const SizedBox(height: 12),
                  TextField(
                    controller: _valueCtrl,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    decoration:
                        lookBoxField(
                          context,
                          label: '₹ per point (optional)',
                        ).copyWith(
                          prefixText: '₹ ',
                          helperText: 'Shows what the points are worth',
                          errorText: _pointValue.ok
                              ? null
                              : 'Enter a value above 0, or leave it blank',
                        ),
                    onChanged: (_) {
                      _update(() {});
                      if (_pointValue.ok) _save();
                    },
                  ),
                ],
              ],
            ),
            LookSection(
              children: [
                LookSwitchLine(
                  title: 'Count whole ₹100s only',
                  sub: '₹180 earns on ₹100',
                  on: _wholeHundreds,
                  onChanged: _switchWholeHundreds,
                ),
                if (rewards != null)
                  LookLine(
                    title: 'Remove rewards',
                    sub: 'Clears every rate on this card',
                    opens: true,
                    onTap: () {
                      holdTaps(Navigator.of(context));
                      _remove(rewards);
                    },
                  ),
              ],
            ),
            LookSection(
              title: 'How it is worked out',
              children: [LookNote(rewardEstimateNote(account))],
            ),
          ],
        ),
      ),
    );
  }
}
