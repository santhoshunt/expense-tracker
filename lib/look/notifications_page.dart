part of '../widgets/notification_switches.dart';

// The new look's Notifications: Classic's switches under three questions.

extension on _NotificationSwitchesState {
  Widget _look(BuildContext context, SettingsProvider settings, bool hasCap) {
    final budgets = settings.budgetAlerts && hasCap;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_blocked(settings, hasCap) case final blocked?)
          LookSection(
            children: [
              LookNotice(
                title: 'Alerts cannot show',
                text: blocked,
                buttons: [
                  if (_notifStatus == NotificationStatus.appBlocked)
                    LookButton('Ask Android', onTap: _request),
                ],
              ),
            ],
          ),
        LookSection(
          title: 'Ask me about',
          children: [
            LookToggle(
              title: 'Payments to check',
              sub:
                  'Each new payment counted with a guess or as To sort, with '
                  'Keep and Change on the note',
              on: settings.importChecks,
              onChanged: _turnImportChecks,
            ),
          ],
        ),
        LookSection(
          title: 'Tell me when',
          children: [
            LookToggle(
              title: 'A bill is due',
              sub:
                  'Card bills from 5 days before, your reminders and '
                  'repeating payments from 2 days before',
              on: settings.upcomingReminders,
              onChanged: (on) => _turn(on, settings.setUpcomingReminders),
            ),
            LookLine(
              title: 'Add a bill',
              sub: 'For one the app cannot see in SMS',
              opens: true,
              onTap: () => goNewReminder(context),
            ),
            LookToggle(
              title: 'A budget is nearly used',
              sub: hasCap
                  ? 'The monthly budget and your own, once a month at each '
                        'level'
                  : 'Set a budget first',
              on: budgets,
              onChanged: hasCap
                  ? (on) => _turn(on, settings.setBudgetAlerts)
                  : null,
            ),
            if (!hasCap)
              LookLine(
                title: 'Set a budget',
                opens: true,
                onTap: () => goCockpitBudgets(context),
              ),
            if (budgets)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: LookChoices([
                  for (final (level, label, on) in [
                    (80, 'At 80%', settings.alert80),
                    (90, 'At 90%', settings.alert90),
                    (100, 'Over it', settings.alertOver),
                  ])
                    LookChip(
                      label,
                      on: on,
                      onTap: () => settings.setAlertThreshold(level, !on),
                    ),
                ]),
              ),
            LookToggle(
              title: 'Spending is unusual',
              sub:
                  'A category at 1.5 times its usual month and at least '
                  '₹1,000 more',
              on: settings.unusualAlerts,
              onChanged: (on) => _turn(on, settings.setUnusualAlerts),
            ),
            const LookFold(
              title: 'What counts as usual',
              text:
                  'The middle of up to 6 whole months. A category needs 2 '
                  'whole months since its first payment before it can alert, '
                  'and it alerts once a month. Tapping the alert opens the '
                  'category\'s history.',
            ),
            LookToggle(
              title: 'A subscription costs more',
              sub: 'At least ₹10 and 5% more than the payment before',
              on: settings.priceRiseAlerts,
              onChanged: (on) => _turn(on, settings.setPriceRiseAlerts),
            ),
            LookToggle(
              title: 'The week is over',
              sub:
                  'A note on Monday at 9 AM about last week, with no amounts. '
                  'This week in the map\'s menu opens it any time',
              on: settings.weeklyDigest,
              onChanged: (on) => _turn(on, settings.setWeeklyDigest),
            ),
            LookLine(
              title: 'A balance is low',
              sub: 'Set on each bank account',
              opens: true,
              onTap: () => goAccounts(context),
            ),
          ],
        ),
        LookSection(
          title: 'On the lock screen',
          children: [
            LookToggle(
              title: 'Hide details',
              sub:
                  'No amounts, names or account digits. Open the app to see '
                  'them',
              on: settings.hideNotificationDetails,
              onChanged: settings.setHideNotificationDetails,
            ),
            const LookNote(
              'While this is on, a payment to check has no Keep and Change '
              'buttons: tap the note to open the payment.',
            ),
          ],
        ),
      ],
    );
  }
}
