part of '../screens/settings_screen.dart';

// The new look's Backup and data, and the pages it opens: Import, and Choose
// a backup. The Drive state draws the page, since the button at its bottom
// is that state's; Data is its lower part. Every action, question and
// message is Classic's.

extension on _DriveBackupSectionState {
  /// How long ago the last backup was, in a word or a date.
  String get _bigWord {
    if (_loading) return 'Checking';
    if (_email == null) return 'Off';
    final last = _lastBackup;
    if (last == null) return 'Not yet';
    return switch (calendarDaysBetween(last, DateTime.now())) {
      <= 0 => 'Today',
      1 => 'Yesterday',
      _ => _DataSectionState._backupDay(last),
    };
  }

  /// The recorded failure in the words of this page.
  (String title, String text)? get _problem => switch (_lastError) {
    null => null,
    kDriveReconnectMessage => (
      'Reconnect Google Drive',
      'Backups have stopped until you do.',
    ),
    kDriveOtherPhoneMessage => (
      'Waiting to back up this phone',
      'Backups from another phone are in this Drive folder. Restore one below, '
          'or tap Back up now to start backing up this phone.',
    ),
    final error => ('The last backup failed', error),
  };

  Widget _look(BuildContext context) {
    final email = _email;
    final last = _lastBackup;
    return SettingsGroupPage(
      title: 'Backup and data',
      dock: [
        if (!_loading)
          email == null
              ? LookButton('Connect Google Drive', main: true, onTap: _connect)
              : LookButton(
                  _uploading ? 'Backing up…' : 'Back up now',
                  main: true,
                  onTap: _uploading ? null : _backupNow,
                ),
      ],
      children: [
        if (_problem case (final title, final text)?)
          LookSection(
            children: [
              LookNotice(
                title: title,
                text: text,
                buttons: [
                  if (_lastError == kDriveReconnectMessage)
                    LookButton('Reconnect', onTap: _connect),
                ],
              ),
            ],
          ),
        LookFigure(
          figure: _bigWord,
          sub: _loading
              ? 'Looking at Google Drive'
              : email == null
              ? 'Nothing is uploaded until you connect Google Drive.'
              : last == null
              ? 'Nothing is in $email yet.'
              : '${fmtTime(last)}, to $email',
        ),
        if (email != null)
          LookSection(
            title: 'Back up',
            children: [
              LookChoices([
                for (final f in const ['daily', 'weekly', 'monthly'])
                  LookChip(
                    DriveBackupService.freqLabel(f),
                    on: f == _freq,
                    onTap: () => _setFreq(f),
                  ),
              ]),
              const LookNote(
                'Checked when the app starts fresh, so only on days you open '
                'it. Daily waits at least 23 hours, Weekly 6 days, Monthly 28 '
                'days. With no payments, nothing is uploaded on schedule.',
              ),
              LookLine(
                key: const ValueKey('drive-backup-name'),
                title: 'This phone\'s name',
                sub: _backupName,
                opens: true,
                onTap: _rename,
              ),
            ],
          ),
        const _DataSection(),
        LookSection(
          children: [
            const LookFold(
              text:
                  'A backup holds your payments, accounts, rules, categories, '
                  'budgets and most settings. It leaves out SMS text, the app '
                  'lock, the look, the app icon and this schedule. Each phone '
                  'keeps its newest 7 in the Expense Tracker Backups folder '
                  'of your Google Drive. Back up now uploads even with no '
                  'payments, so repeated empty ones can push out good ones.',
            ),
            if (email != null) ...[
              LookLine(
                title: 'Disconnect Google Drive',
                sub: 'Backups already there stay',
                opens: true,
                onTap: _disconnect,
              ),
              const LookNote(
                'To take the app off your Google account as well, open your '
                'Google Account, then Security, then Third-party access.',
              ),
            ],
          ],
        ),
      ],
    );
  }
}

extension on _DataSectionState {
  Widget _look(BuildContext context) {
    final on = _protected;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        LookSection(
          title: 'Your data',
          children: [
            // Covers the file as well as the Drive copy.
            LookToggle(
              key: const ValueKey('backup-passphrase'),
              title: 'Protect with a passphrase',
              sub: 'Needed to restore. It cannot be recovered',
              on: on ?? false,
              onChanged: on == null ? null : _setProtected,
            ),
            LookLine(
              title: 'Restore a backup',
              sub: 'From Google Drive, this phone\'s or another\'s',
              opens: true,
              onTap: () => _showImport('import_drive'),
            ),
            LookLine(
              title: 'Bring in a file',
              sub: 'A backup file or a spreadsheet (CSV)',
              opens: true,
              onTap: () => _showImport('import_json'),
            ),
            LookLine(
              title: 'Export',
              sub: 'A backup file, a spreadsheet or a PDF',
              opens: true,
              onTap: _showExport,
            ),
            _DeleteAllLine(onTap: () => _handleBackupAction('delete_all')),
            LookFold(
              title: 'What Delete all data takes',
              text:
                  'Always payments and accounts. With the box ticked, also '
                  'rules, ignored phrases, categories, groups, budgets, '
                  'reminders and merchant names. Never your monthly budget, '
                  'theme, other settings or Drive backups. The next SMS scan '
                  'brings the last 30 days back.',
              link: InfoLink(
                label: 'Export a backup first',
                onTap: (_) => _showExport(),
              ),
            ),
          ],
        ),
      ],
    );
  }

  /// Choose a backup: a line for each phone, with Delete on every other
  /// phone's.
  Widget _driveGroupPage(
    List<DriveBackupGroup> groups, {
    required ValueChanged<DriveBackupGroup> onPick,
    required ValueChanged<DriveBackupGroup> onDelete,
  }) => LookPage(
    title: 'Choose a backup',
    body: ListView(
      padding: const EdgeInsets.fromLTRB(kLookSide, 0, kLookSide, 24),
      children: [
        const LookNote('The newest backup of the one you tap is restored.'),
        for (final g in groups)
          LookMoneyLine(
            title: _DataSectionState._groupTitle(g),
            sub: payWords(context)(_DataSectionState._groupFacts(g).join(', ')),
            onTap: () => onPick(g),
            button: g.mine
                ? null
                : LookButton(
                    'Delete',
                    spoken: 'Delete these backups',
                    onTap: () => onDelete(g),
                  ),
          ),
      ],
    ),
  );
}

/// The last line of the page, in red words: it leads to every question
/// Classic asks.
class _DeleteAllLine extends StatelessWidget {
  final VoidCallback onTap;

  const _DeleteAllLine({required this.onTap});

  @override
  Widget build(BuildContext context) {
    final look = LookColors.of(context);
    return Theme(
      // The line takes its ink from the look's colours.
      data: Theme.of(
        context,
      ).copyWith(extensions: [look.copyWith(ink: look.out)]),
      child: LookLine(
        title: 'Delete all data',
        sub: 'Asks first, and says what goes',
        opens: true,
        onTap: onTap,
      ),
    );
  }
}

extension on _ImportSheetState {
  Widget _look(BuildContext context) {
    void done() => Navigator.pop(context, (format: _format, replace: _replace));
    return LookPage(
      title: 'Import',
      dock: [
        _replace
            ? LookDangerButton('Replace and import', onTap: done)
            : LookButton('Import', main: true, onTap: done),
      ],
      body: ListView(
        padding: const EdgeInsets.only(bottom: 24),
        children: [
          LookSection(
            title: 'From',
            children: [
              for (final (value, label, sub) in const [
                ('import_drive', 'Google Drive', 'A backup made by a phone'),
                ('import_json', 'A backup file', 'Exported from this app'),
                ('import_csv', 'A spreadsheet (CSV)', 'Payments only'),
              ])
                LookSelectLine(
                  title: label,
                  sub: sub,
                  on: _format == value,
                  onTap: () => _set(() => _format = value),
                ),
            ],
          ),
          LookSection(
            title: 'And what is here now',
            children: [
              LookChoices(key: const ValueKey('import-mode'), [
                LookChip(
                  'Merge',
                  on: !_replace,
                  onTap: () => _set(() => _replace = false),
                ),
                LookChip(
                  'Replace',
                  on: _replace,
                  onTap: () => _set(() => _replace = true),
                ),
              ]),
              // What Replace deletes, counted: nothing asks again after this.
              LookNote(payWords(context)(_modeLine)),
              const LookFold(
                title: 'What comes along',
                text:
                    'Replace with a backup also replaces your rules, '
                    'categories, budgets and settings. A spreadsheet without '
                    'row ids gets new ones, so merging it twice doubles its '
                    'payments. Imported payments do not carry their SMS text.',
              ),
            ],
          ),
        ],
      ),
    );
  }
}
