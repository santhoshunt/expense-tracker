part of '../screens/settings_screen.dart';

// The new look's Settings: Classic's Settings and Cockpit as one list, and
// the pages behind it. What is stored, asked and said comes from Classic's
// own state classes; only the drawing is here.

/// Opens Payments from SMS, where the import warnings stand too.
void openSmsSettings(BuildContext context) =>
    openLookPage(context, 'sms settings', (_) => const _SmsImportPage());

/// "3 budgets": a count with its noun, never parted at a line's end.
String _some(int n, String one, [String? many]) =>
    '$n\u{a0}${n == 1 ? one : many ?? '${one}s'}';

/// A card that is there only while it has something to say, clear of the
/// page's edges.
class _Notices extends StatelessWidget {
  final Widget child;

  const _Notices(this.child);

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: kLookSide),
    child: child,
  );
}

extension _LookSettings on _SettingsScreenState {
  Widget _lookSettings(List<(IconData, String, String, WidgetBuilder)> groups) {
    final look = LookColors.of(context);
    final counts = watchCockpitCounts(context);
    final hidden = context.select<SettingsProvider, int>(
      (s) => s.hiddenMonthParts(),
    );
    Widget group(String name, [String? title]) => Column(
      children: [
        for (final (_, own, value, page) in groups)
          if (own == name)
            LookLine(
              title: title ?? own,
              sub: value.replaceAll(' · ', ', '),
              opens: true,
              onTap: () => _open(page),
            ),
      ],
    );
    return SettingsGroupPage(
      title: 'Settings',
      children: [
        const _Notices(UpdateBanner()),
        LookSection(
          title: 'Your money',
          children: [
            LookLine(
              title: 'Budgets',
              sub: [
                if (counts.capSet) 'Monthly budget set',
                _some(counts.budgets, 'budget of your own', 'of your own'),
              ].join(', '),
              // A limit passed is the one thing here that needs acting on.
              trailing: counts.over == 0
                  ? null
                  : Text(
                      '${counts.over} over',
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        color: look.out,
                      ),
                    ),
              opens: true,
              onTap: () => goCockpitBudgets(context),
            ),
            LookLine(
              title: 'Bills',
              sub: 'What is due, and the balance ahead',
              opens: true,
              onTap: () => goBills(context),
            ),
            LookLine(
              title: 'Reminders',
              sub: _some(counts.reminders, 'reminder'),
              opens: true,
              onTap: () => goReminders(context),
            ),
            LookLine(
              title: 'Subscriptions',
              sub: _some(counts.subscriptions, 'subscription'),
              opens: true,
              onTap: () => goCockpitSubscriptions(context),
            ),
            LookLine(
              title: 'EMIs',
              sub: 'Card purchases paid in parts',
              opens: true,
              onTap: () => goCockpitEmis(context),
            ),
            LookLine(
              title: 'Categories, groups and tags',
              sub: [
                _some(editableCategories().length, 'category', 'categories'),
                _some(counts.groups, 'group'),
                _some(counts.tags, 'tag'),
              ].join(', '),
              opens: true,
              onTap: () => goCockpitCategories(context),
            ),
            LookLine(
              title: 'Rules',
              sub: '${_some(counts.ownRules, 'rule')} of your own',
              opens: true,
              onTap: () => goCockpitRules(context),
            ),
            group('Card rewards'),
          ],
        ),
        LookSection(
          title: 'This app',
          children: [
            group('Appearance'),
            group('SMS import', 'Payments from SMS'),
            group('Notifications'),
            LookLine(
              title: 'Month page',
              sub: hidden == 0
                  ? 'What shows, and in what order'
                  : '${_some(hidden, 'part')} hidden',
              opens: true,
              onTap: () => openMonthLayout(context),
            ),
            group('Backup and data'),
            group('Privacy'),
            group('About'),
          ],
        ),
      ],
    );
  }
}

// ---- Appearance ----

/// Choices of one size: side by side and as high as the one whose words take
/// two lines, or under each other where a word has no room in its share.
class _EvenChoices extends StatelessWidget {
  final List<LookChip> chips;

  const _EvenChoices(this.chips);

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      const gap = 6.0, bold = FontWeight.w600;
      final share = (box.maxWidth - gap * (chips.length - 1)) / chips.length;
      final beside = chips.every((c) {
        final words = lookNameWidth(
          context,
          c.label,
          15,
          two: true,
          weight: bold,
        );
        return words / kLookHair + LookChip.side * 2 <= share;
      });
      final width = beside ? share : box.maxWidth;
      // Whichever is chosen: that one is bold.
      final words = [
        for (final c in chips)
          lookTextSize(
            context,
            c.label,
            const TextStyle(fontSize: 15, fontWeight: bold),
            width: width - LookChip.side * 2,
          ).height,
      ].reduce(math.max);
      return Wrap(
        spacing: gap,
        runSpacing: gap,
        children: [
          for (final c in chips)
            SizedBox(width: width, height: math.max(48, words + 16), child: c),
        ],
      );
    },
  );
}

extension on _AppearancePage {
  Widget _look(BuildContext context, SettingsProvider settings) {
    // Space has colours of its own: the theme choices would do nothing. The
    // planets in 3D are the Month page's in either look.
    final space = settings.look == AppLook.space;
    return SettingsGroupPage(
      title: 'Appearance',
      children: [
        LookSection(
          title: 'Look',
          children: [
            Wrap(
              spacing: 12,
              runSpacing: 12,
              children: [
                for (final l in AppLook.values)
                  _LookTile(
                    look: l,
                    selected: l == settings.look,
                    onTap: () => context.read<SettingsProvider>().setLook(l),
                  ),
              ],
            ),
            const LookNote(_looksNote),
          ],
        ),
        LookSection(
          title: 'Widgets',
          children: [
            _EvenChoices([
              for (final c in WidgetChoice.values)
                LookChip(
                  c.label,
                  on: c == settings.widgetChoice,
                  onTap: () =>
                      context.read<SettingsProvider>().setWidgetChoice(c),
                ),
            ]),
            LookNote(_widgetsLine(settings.widgetChoice)),
          ],
        ),
        LookSection(
          title: 'Planets in 3D',
          children: [
            const LookNote(
              'The 3D button on the Month page shows the month as planets '
              'round a star. These three are about that view.',
            ),
            for (final (title, sub, on, turn) in _planetSwitches(settings))
              LookSwitchLine(title: title, sub: sub, on: on, onChanged: turn),
          ],
        ),
        if (space)
          const LookSection(title: 'Theme', children: [LookNote(_spaceIsDark)])
        else ...[
          LookSection(
            title: 'Theme',
            children: [
              LookChoices([
                for (final (mode, label) in _themeModes)
                  LookChip(
                    label,
                    on: mode == settings.mode,
                    onTap: () => context.read<SettingsProvider>().setMode(mode),
                  ),
              ]),
              LookNote(
                '${_themeModeLine(settings.mode)}. A new install starts in Dark.',
              ),
            ],
          ),
          LookSection(
            title: 'Dark theme',
            trailing: settings.palette.label,
            children: [
              LookPicks(
                least: 104,
                picks: [
                  for (final p in AppPalette.values)
                    LookPick(
                      color: p.colors.bg,
                      label: '${p.label} theme',
                      on: p == settings.palette,
                      edged: true,
                      height: 64,
                      onTap: () =>
                          context.read<SettingsProvider>().setPalette(p),
                      child: Padding(
                        padding: const EdgeInsets.all(9),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          spacing: 6,
                          children: [
                            FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Text(
                                p.label,
                                maxLines: 1,
                                style: TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w600,
                                  color: p.colors.textPrimary,
                                ),
                              ),
                            ),
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              spacing: 4,
                              children: [
                                for (final c in [
                                  p.colors.surface2,
                                  p.colors.textSecondary,
                                  p.colors.accent,
                                ])
                                  Container(
                                    width: 18,
                                    height: 9,
                                    decoration: BoxDecoration(
                                      color: c,
                                      borderRadius: BorderRadius.circular(3),
                                    ),
                                  ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
              const LookNote(
                'Backgrounds and text in dark mode. Picking one also puts the '
                'accent colour back to Theme.',
              ),
            ],
          ),
          // The planets dress every page in space for as long as they show.
          if (settings.planetsOpen)
            const LookSection(
              children: [LookNote('Shows once you are back on the map.')],
            ),
        ],
        LookSection(
          children: [
            HueColorPicker(
              title: 'Accent colour',
              value: settings.accent,
              onChanged: (c) => context.read<SettingsProvider>().setAccent(c),
              none: settings.palette.colors.accent,
              noneLabel: 'Theme',
              noneIsNeutral: true,
              customTitle: 'Accent colour',
            ),
            const LookNote(
              'Colours the main buttons and what is chosen. Theme leaves them '
              'black and white.',
            ),
          ],
        ),
        if (AppIconService().isSupported)
          const LookSection(
            title: 'App icon',
            children: [
              _AppIconSection(),
              LookNote('Changing it may close the app for a moment.'),
            ],
          ),
        LookSection(
          title: 'Year starts in',
          children: [
            LookChoices([
              for (final y in YearStart.values)
                LookChip(
                  y.label,
                  on: y == settings.yearStart,
                  onTap: () => context.read<SettingsProvider>().setYearStart(y),
                ),
            ]),
            LookNote(
              '${_yearStartLine(settings.yearStart)}. The Year page and the '
              'year report add up this year.',
            ),
          ],
        ),
      ],
    );
  }
}

extension on _AppIconSectionState {
  Widget _look(BuildContext context) {
    final look = LookColors.of(context);
    final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
    return LookPicks(
      least: 84 * (scale < 1 ? 1 : scale),
      picks: [
        for (final icon in kAppIcons)
          LookPick(
            color: look.panel,
            label: icon.label,
            on: icon.key == _current,
            onTap: () => _select(icon),
            child: Padding(
              padding: const EdgeInsets.all(10),
              child: Column(
                spacing: 6,
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(kLookRadius),
                    child: Image.asset(
                      icon.previewAsset,
                      width: 56,
                      height: 56,
                      cacheWidth: 128,
                      filterQuality: FilterQuality.medium,
                    ),
                  ),
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      icon.label,
                      maxLines: 1,
                      style: TextStyle(fontSize: 14, color: look.ink),
                    ),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}

// ---- Payments from SMS ----

extension on _SmsImportPage {
  Widget _look(
    BuildContext context, {
    required AutoImportFrequency autoImport,
    required int filters,
    required bool atmAuto,
  }) {
    final finance = context.watch<FinanceProvider>();
    return SettingsGroupPage(
      title: 'Payments from SMS',
      dock: [
        if (AppNav.instance.canImportSms)
          LookButton(
            'Read older SMS',
            main: true,
            onTap: () => AppNav.instance.importSms(context),
          ),
      ],
      children: [
        // Nothing at all while every bank's alerts come in.
        const _Notices(ImportHealthBanner()),
        LookSection(
          title: 'Read my bank SMS',
          children: [
            LookChoices([
              for (final f in AutoImportFrequency.values.reversed)
                LookChip(
                  f.label,
                  on: f == autoImport,
                  onTap: () => _choose(context, f),
                ),
            ]),
            LookNote('${_autoImportLine(autoImport)}.'),
            const LookFold(
              title: 'How reading works',
              text:
                  'Daily and Weekly also read about every 6 hours while the '
                  'app is closed. Every SMS needs one more permission from '
                  'Android. The first time, the app reads the last 30 days. '
                  'Payments it is sure of count at once, the rest wait in '
                  'Review, and one it has already is skipped. With more than '
                  '5 waiting, a notification says how many.',
              link: InfoLink(label: 'Open Rules', onTap: goCockpitRules),
            ),
          ],
        ),
        LookSection(
          children: [
            LookToggle(
              title: 'Move ATM withdrawals to Cash',
              sub: atmAuto
                  ? 'Each ATM alert becomes a move from the bank to Cash'
                  : 'Review asks about each ATM alert',
              on: atmAuto,
              onChanged: (v) =>
                  context.read<FinanceProvider>().setAtmAutoMove(v),
            ),
            const _NotificationCaptureTile(),
          ],
        ),
        LookSection(
          children: [
            LookLine(
              title: 'Banks',
              sub: switch (bankSenderRules(finance).length) {
                0 => 'Add one whose SMS the app does not know',
                final n =>
                  '${_some(n, 'sender')} you added or refused. Every other '
                      'bank is known',
              },
              opens: true,
              onTap: () => openBankSenders(context),
            ),
            LookLine(
              title: 'Test a message',
              sub: 'See what the app would do with it',
              opens: true,
              onTap: () => openTestMessage(context),
            ),
            LookLine(
              title: 'What gets ignored',
              sub: _some(filters, 'phrase'),
              opens: true,
              onTap: () => goCockpitImport(context),
            ),
          ],
        ),
        const LookSection(
          children: [LookNote('Read on this phone only. Nothing is uploaded.')],
        ),
      ],
    );
  }
}

extension on _NotificationCaptureTileState {
  Widget _look(BuildContext context) {
    final granted = _hasAccess == true;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        LookLine(
          title: 'Bank notifications',
          sub: _hasAccess == null
              ? 'Checking'
              : granted
              ? 'On, ${_lastCaptureLabel()}'
              : 'Off. Tap to allow notification access',
          opens: true,
          onTap: _onTap,
        ),
        const LookFold(title: 'What this reads', text: _captureTip),
      ],
    );
  }
}

/// What the capture of bank notifications has seen, a stage at a time.
class _CapturePage extends StatelessWidget {
  final List<(String, String)> rows;
  final VoidCallback onSettings;

  const _CapturePage({required this.rows, required this.onSettings});

  @override
  Widget build(BuildContext context) => SettingsGroupPage(
    title: 'Bank notifications',
    dock: [LookButton('System settings', onTap: onSettings)],
    children: [
      LookSection(
        children: [
          for (final (label, value) in rows) LookLine(title: label, sub: value),
          const LookNote(_captureNote),
        ],
      ),
    ],
  );
}

// ---- Card rewards ----

extension on _CardRewardsListPage {
  Widget _look(BuildContext context, List<Account> cards) => SettingsGroupPage(
    title: 'Card rewards',
    children: [
      LookSection(
        children: [
          const LookNote(
            'What each credit card pays back. Its page in Accounts shows what '
            'this cycle has earned.',
          ),
          if (cards.isEmpty) ...[
            const LookNote(
              'No credit cards yet. Add one, then set its rewards here.',
            ),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: LookButton('Accounts', onTap: () => goAccounts(context)),
            ),
          ],
          for (final card in cards)
            LookLine(
              leading: Icon(card.icon, color: LookColors.of(context).mute),
              title: card.displayName,
              sub: switch (card.rewards) {
                null => 'Not set up',
                final r => cardRewardsSummary(r),
              },
              opens: true,
              onTap: () => openCardRewards(context, card.id),
            ),
        ],
      ),
    ],
  );
}

// ---- Privacy ----

extension on _PrivacySectionState {
  Widget _look(
    BuildContext context, {
    required bool lock,
    required bool hide,
  }) => LookSection(
    children: [
      LookToggle(
        title: 'App lock',
        sub: 'Fingerprint or phone PIN',
        on: lock,
        onChanged: _busy ? null : _toggle,
      ),
      const LookNote(
        'Asks when the app opens, and again after 2 minutes away. It does '
        'not hide notifications, widgets or the app in recent apps. '
        'Backups leave this setting out.',
      ),
      LookToggle(
        title: 'Hide income',
        sub:
            'In totals and summaries. Single payments still show their '
            'amounts',
        on: hide,
        onChanged: (v) => context.read<SettingsProvider>().setHideIncome(v),
      ),
      const LookNote(
        'Balances still show, and exports and the PDF report still hold '
        'income.',
      ),
    ],
  );
}

// ---- About ----

extension on _AboutSectionState {
  Widget _look(BuildContext context) {
    final version = _AboutSectionState._lastKnownVersion;
    final inApp = _AboutSectionState._installsInApp;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        LookFigure(
          art: LookArt.system,
          figure: version == null ? '…' : versionLabel(version),
          sub: 'the version on this phone',
        ),
        const _Notices(UpdateBanner()),
        LookSection(
          children: [
            LookLine(
              title: 'Check for updates',
              sub: _checking
                  ? 'Checking'
                  : inApp
                  ? 'Lists newer releases on GitHub'
                  : 'Compares with the latest GitHub release',
              trailing: _checking
                  ? const SizedBox.square(
                      dimension: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : null,
              opens: true,
              onTap: _checking ? null : _checkForUpdates,
            ),
            if (inApp)
              Builder(
                builder: (context) {
                  final settings = context.watch<SettingsProvider>();
                  return LookToggle(
                    title: 'Check when the app opens',
                    sub: 'Once a day, on any network',
                    on: settings.updateOnLaunch,
                    onChanged: settings.setUpdateOnLaunch,
                  );
                },
              ),
            LookNote(
              inApp
                  ? 'A newer version shows on the month map. Nothing downloads '
                        'until you tap Update, and only an Expense Tracker '
                        'signed with its own key installs.'
                  : 'Checking only compares. View release opens the page in '
                        'your browser.',
            ),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: LookButton(
                'All releases on GitHub',
                onTap: _AboutSectionState._openReleases,
              ),
            ),
          ],
        ),
      ],
    );
  }
}
