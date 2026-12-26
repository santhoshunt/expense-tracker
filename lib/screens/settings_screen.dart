import 'dart:async';
import 'dart:convert' show utf8;
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart' show NumberFormat;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../look/layout_page.dart' show openMonthLayout;
import '../look/look_colors.dart';
import '../look/look_parts.dart';
import '../look/look_sheets.dart';
import '../look/look_theme.dart' show kLookRadius;
import '../look/space_paint.dart' show PlanetPainter, StarPainter;
import '../models/account.dart';
import '../models/transaction.dart' show categoryById;
import '../providers/finance_provider.dart';
import '../providers/settings_provider.dart';
import '../services/app_icon_service.dart';
import '../services/app_lock_service.dart';
import '../services/background_import.dart';
import '../services/backup_crypto.dart';
import '../services/backup_service.dart';
import '../services/drive_backup_service.dart';
import '../services/sms_import_service.dart';
import '../services/update_service.dart';
import '../widgets/update_sheet.dart';
import '../services/notification_source.dart';
import '../services/sms_source.dart';
import '../utils/app_palettes.dart';
import '../utils/app_theme.dart';
import '../utils/format.dart';
import '../utils/text_scale.dart';
import '../widgets/backup_passphrase_dialogs.dart';
import '../widgets/editor_sheet.dart';
import '../widgets/export_sheet.dart';
import '../widgets/pdf_export_flow.dart';
import '../widgets/undo_snackbar.dart';
import '../widgets/hue_color_picker.dart';
import '../widgets/glossy.dart';
import '../widgets/grouped_surface.dart';
import '../utils/dates.dart' show calendarDaysBetween;
import '../widgets/import_health_banner.dart';
import '../widgets/info_tip.dart';
import '../widgets/notification_switches.dart';
import '../widgets/one_field_dialog.dart';
import '../widgets/update_banner.dart';
import 'app_nav.dart';
import 'card_rewards_page.dart';
import 'category_management.dart' show editableCategories;
import 'classifiers_screen.dart';

part '../look/backup_page.dart';
part '../look/settings_page.dart';
part 'settings_pages.dart';

/// List padding shared by the Settings root and its group pages. The bottom
/// inset lets the last tile clear the system gesture bar on edge-to-edge
/// devices.
EdgeInsets _settingsPadding(BuildContext context) => EdgeInsets.fromLTRB(
  16,
  16,
  16,
  16 + MediaQuery.viewPaddingOf(context).bottom,
);

/// The Settings root's Backup line: "Last backup today", "Last backup
/// yesterday", "Last backup 2 days ago" (calendar days before [now]), or
/// "Last backup failed" while a failure is recorded. "Reconnect Google
/// Drive" when the recorded failure is [kDriveReconnectMessage], the one
/// DriveBackupService stores when access must be granted again (the Backup
/// page's banner offers Reconnect for the same text). A skipped scheduled
/// backup is not a failure: it reads "Waiting to back up this phone" or
/// "Backups paused". Null when nothing has been backed up and nothing
/// failed: the row then says what the page holds.
String? backupStatusLine(DateTime? last, String? error, DateTime now) {
  if (error == kDriveReconnectMessage) return 'Reconnect Google Drive';
  if (error == kDriveOtherPhoneMessage) return 'Waiting to back up this phone';
  if (error == kDriveBackupsPausedMessage) return 'Backups paused';
  if (error != null) return 'Last backup failed';
  if (last == null) return null;
  final days = DateUtils.dateOnly(
    now,
  ).difference(DateUtils.dateOnly(last)).inDays;
  return switch (days) {
    <= 0 => 'Last backup today',
    1 => 'Last backup yesterday',
    _ => 'Last backup $days days ago',
  };
}

/// After a replacing restore applied a backup's settings: keeps the
/// restored Auto-import mode by the SMS import page's own rule. A backup
/// made on another phone can turn on Every SMS without the Receive SMS
/// permission this phone needs for it, and nothing would then import. The
/// page asks for that permission before it selects Every SMS and asks for
/// nothing before any other mode, so only a restored Every SMS asks here,
/// through [askReceiveSms], and only when this phone was not on it already
/// ([before]). When the ask is refused, or fails, the mode goes back to
/// [before], as the page keeps its mode, and this returns false so the
/// caller can say so.
Future<bool> keepRestoredAutoImport(
  SettingsProvider settings, {
  required AutoImportFrequency before,
  required Future<bool> Function() askReceiveSms,
}) async {
  if (settings.autoImport != AutoImportFrequency.everySms ||
      before == AutoImportFrequency.everySms) {
    return true;
  }
  var allowed = false;
  try {
    allowed = await askReceiveSms();
  } catch (e) {
    // A failed ask must not read as a failed restore, which has landed.
    debugPrint('SMS permission ask after restore failed: $e');
  }
  if (allowed) return true;
  await settings.setAutoImport(before);
  return false;
}

/// Settings root: one row per group, each opening a [SettingsGroupPage]
/// (built in settings_pages.dart). A group with no supported section on
/// this device is left out.
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  /// [backupStatusLine] once the Drive state has loaded; null until then.
  String? _backupLine;

  @override
  void initState() {
    super.initState();
    _loadBackupLine();
  }

  /// Reads only the stored last backup and last failure: asking for the
  /// account would reach the platform's sign-in.
  Future<void> _loadBackupLine() async {
    final svc = context.read<DriveBackupService>();
    final last = await svc.lastBackupAt();
    final error = await svc.lastError();
    if (!mounted) return;
    setState(() => _backupLine = backupStatusLine(last, error, DateTime.now()));
  }

  /// Back from a page: a backup may have run or failed there.
  Future<void> _open(WidgetBuilder page) async {
    await Navigator.push(context, MaterialPageRoute(builder: page));
    if (mounted) await _loadBackupLine();
  }

  @override
  Widget build(BuildContext context) {
    // Rows show what is set now rather than what the page holds. Watched:
    // the root stays mounted under a group page and follows its changes.
    final settings = context.watch<SettingsProvider>();
    final mode = settings.look == AppLook.space
        ? 'Space'
        : switch (settings.mode) {
            ThemeMode.system => 'System',
            ThemeMode.light => 'Light',
            ThemeMode.dark => 'Dark',
          };
    // The accent by the dark theme it came from, or by its colour once
    // picked by hand.
    final accent = settings.accent == settings.palette.colors.accent
        ? settings.palette.label
        : hueColorName(settings.accent);
    final smsImport = switch (settings.autoImport) {
      AutoImportFrequency.off => 'Automatic import off',
      final f => f.label,
    };
    final privacy = [
      settings.appLock ? 'Lock on' : 'Lock off',
      if (settings.hideIncome) 'Income hidden',
    ].join(' · ');
    final large = isLargeTextScale(context);
    // Budget alerts count as on only with a cap or a custom budget to
    // watch, as their switch on the Notifications page shows.
    final hasLimit =
        settings.monthlyBudget > 0 ||
        context.select<FinanceProvider, bool>(
          (f) => f.budgets.any((b) => b.limit > 0),
        );
    final switches = [
      // The new look's page lists it with the rest.
      if (isNewLook(context)) settings.importChecks,
      settings.budgetAlerts && hasLimit,
      settings.unusualAlerts,
      settings.weeklyDigest,
      settings.upcomingReminders,
      settings.priceRiseAlerts,
    ];
    final notificationsOn = switches.where((on) => on).length;
    final notifications = notificationsOn == 0
        ? 'All off'
        : '$notificationsOn of ${switches.length} on';
    final (cards, cardsSetUp) = context.select<FinanceProvider, (int, int)>((
      f,
    ) {
      final open = f.openAccounts.where((a) => a.isCard);
      return (open.length, open.where((a) => a.rewards != null).length);
    });
    final cardRewards = cards == 0
        ? 'No credit cards'
        : '$cardsSetUp of $cards ${cards == 1 ? 'card' : 'cards'} set up';
    // Backup shows the last backup once it has loaded. About has no stored
    // value to show: the version loads on its own page.
    final groups = <(IconData, String, String, WidgetBuilder)>[
      (
        Icons.palette_outlined,
        'Appearance',
        '$mode · $accent accent',
        (_) => const _AppearancePage(),
      ),
      if (SmsSource().isSupported)
        (
          Icons.sms_outlined,
          'SMS import',
          smsImport,
          (_) => const _SmsImportPage(),
        ),
      // On every device: the alerts need no SMS access.
      (
        Icons.notifications_outlined,
        'Notifications',
        notifications,
        (_) => const NotificationsPage(),
      ),
      (
        Icons.redeem_outlined,
        'Card rewards',
        cardRewards,
        (_) => const _CardRewardsListPage(),
      ),
      (
        Icons.cloud_outlined,
        'Backup and data',
        _backupLine ?? 'Google Drive, export, import, delete',
        (_) => const _BackupDataPage(),
      ),
      (Icons.lock_outline, 'Privacy', privacy, (_) => const _PrivacyPage()),
      (
        Icons.info_outline,
        'About',
        'Version, updates',
        (_) => const _AboutPage(),
      ),
    ];
    if (watchNewLook(context)) return _lookSettings(groups);

    return AmbientBackground(
      child: Scaffold(
        backgroundColor: Colors.transparent,
        appBar: AppBar(title: const Text('Settings')),
        body: ListView(
          padding: _settingsPadding(context),
          // The Cockpit on its own card on top, then one grouped card: the
          // rows touch, a hairline between them.
          children: [
            GroupedSurface(
              first: true,
              last: true,
              child: ListTile(
                leading: large ? null : const Icon(Icons.tune),
                title: const Text('Cockpit'),
                subtitle: const Text(
                  'Rules, categories, budgets, dashboard layout',
                ),
                trailing: large ? null : const Icon(Icons.chevron_right),
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => const ClassifiersScreen()),
                ),
              ),
            ),
            const SizedBox(height: 12),
            for (final (i, (icon, title, value, page)) in groups.indexed)
              GroupedSurface(
                first: i == 0,
                last: i == groups.length - 1,
                // At large text the icon and chevron go, so the words get
                // the row's width ("Appearanc/e" broke mid-word at 320dp).
                child: ListTile(
                  leading: large ? null : Icon(icon),
                  title: Text(title),
                  subtitle: Text(value),
                  trailing: large ? null : const Icon(Icons.chevron_right),
                  onTap: () => _open(page),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Radio rows for a choice-type setting: one dense row per option. Tabs
/// read as navigation, not as picking a stored option.
class _RadioSetting<T> extends StatelessWidget {
  final List<(T, String)> options;
  final T selected;
  final ValueChanged<T> onChanged;

  /// One short line under an option saying what it does; null for none.
  final String? Function(T)? subtitle;

  const _RadioSetting({
    required this.options,
    required this.selected,
    required this.onChanged,
    this.subtitle,
  });

  @override
  Widget build(BuildContext context) => RadioGroup<T>(
    groupValue: selected,
    onChanged: (v) {
      if (v != null) onChanged(v);
    },
    // Transparent Material: ListTiles paint splashes on the NEAREST
    // Material, and the AmbientBackground ColoredBox behind this page
    // otherwise hides them (same fix FrostedPanel documents).
    child: Material(
      type: MaterialType.transparency,
      child: Column(
        children: [
          for (final (value, label) in options)
            RadioListTile<T>(
              dense: true,
              contentPadding: EdgeInsets.zero,
              visualDensity: VisualDensity.compact,
              title: Text(label),
              subtitle: switch (subtitle?.call(value)) {
                final s? => Text(s),
                null => null,
              },
              value: value,
            ),
        ],
      ),
    ),
  );
}

/// Google Drive backup: connect / status / frequency / back-up-now.
/// Mirrors the Orbit app's section. Scheduled uploads run silently from
/// app launch, so the one thing this section must never hide is a recorded
/// failure — hence the amber banner.
class _DriveBackupSection extends StatefulWidget {
  const _DriveBackupSection();

  @override
  State<_DriveBackupSection> createState() => _DriveBackupSectionState();
}

class _DriveBackupSectionState extends State<_DriveBackupSection> {
  bool _loading = true;

  /// The connected Google account, or null when Drive backup is off.
  String? _email;
  String _freq = 'daily';
  DateTime? _lastBackup;
  String? _lastError;
  String _backupName = '';
  bool _uploading = false;

  /// Kept for [dispose], where the context can no longer be read.
  late final DriveBackupService _svc;

  @override
  void initState() {
    super.initState();
    _load();
    // A restore from the Data section below clears the waiting message;
    // reload so its banner goes at once.
    _svc = context.read<DriveBackupService>()
      ..restoredSignal.addListener(_load);
    // "Last backup: Just now" goes stale while Settings sits open — the
    // relative label is recomputed per build, but nothing was rebuilding.
    _clockTick = Timer.periodic(const Duration(minutes: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  Timer? _clockTick;

  @override
  void dispose() {
    _svc.restoredSignal.removeListener(_load);
    _clockTick?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    final svc = context.read<DriveBackupService>();
    String? email;
    try {
      email = await svc.connectedEmail();
    } catch (_) {
      // Platform channel unavailable (tests / unsupported OS) → signed out.
      email = null;
    }
    final freq = await svc.getFrequency();
    final last = await svc.lastBackupAt();
    final error = await svc.lastError();
    final backupName = await svc.backupName();
    if (!mounted) return;
    setState(() {
      _email = email;
      _freq = freq;
      _lastBackup = last;
      _lastError = error;
      _backupName = backupName;
      _loading = false;
    });
  }

  Future<void> _rename() async {
    final svc = context.read<DriveBackupService>();
    final text = await showOneFieldDialog(
      context,
      title: 'Backup name',
      label: 'Name',
      tip: const InfoTip(
        title: 'Name',
        message:
            'Names this phone in the list a restore from Google Drive shows '
            'on your other phones. Backups made from now on carry it.',
      ),
      keyboard: TextInputType.text,
      capitalization: TextCapitalization.sentences,
      initial: _backupName,
      problem: (t) {
        final name = t.trim();
        if (name.isEmpty) return 'Enter a name';
        // Drive refuses an upload whose name runs past its property limit,
        // and backups would stop.
        return utf8.encode(name).length > DriveBackupService.maxNameBytes
            ? 'Use a shorter name'
            : null;
      },
    );
    if (text == null) return;
    await svc.setBackupName(text.trim());
    if (mounted) setState(() => _backupName = text.trim());
  }

  Future<void> _connect() async {
    final messenger = ScaffoldMessenger.of(context);
    final svc = context.read<DriveBackupService>();
    try {
      await svc.connect();
    } on DriveAuthException catch (e) {
      if (mounted) {
        showAppToastOn(
          messenger,
          e.message,
          tone: AppToastTone.error,
          duration: const Duration(seconds: 5),
        );
      }
      return;
    } catch (e) {
      debugPrint('Drive connect failed: $e');
      if (mounted) {
        showAppToastOn(
          messenger,
          "Couldn't connect Google Drive. Try again.",
          tone: AppToastTone.error,
        );
      }
      return;
    }
    if (!mounted) return;
    // Full reload, not just the account: last-backup / error state is
    // account-scoped and must reflect the newly connected account.
    await _load();
  }

  Future<void> _disconnect() async {
    // A whole row now, not a small button: ask before stopping backups.
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Disconnect Google Drive?'),
        content: const Text(
          'Backups from this phone stop. Backups already in your Drive '
          'stay there.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Disconnect'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    await context.read<DriveBackupService>().disconnect();
    // disconnect cleared the account-scoped prefs; re-read everything so a
    // stale "backup failed" banner can't sit above "Connect Google Drive".
    if (mounted) await _load();
  }

  Future<void> _backupNow() async {
    if (_uploading) return;
    final messenger = ScaffoldMessenger.of(context);
    final svc = context.read<DriveBackupService>();
    final finance = context.read<FinanceProvider>();
    final settings = context.read<SettingsProvider>();
    setState(() => _uploading = true);
    try {
      final name = await svc.uploadNow(
        finance,
        settings: settings.toBackupMap(),
        interactive: true,
      );
      final last = await svc.lastBackupAt();
      if (!mounted) return;
      setState(() {
        _lastBackup = last;
        _lastError = null; // success clears the recorded failure
      });
      showAppToastOn(
        messenger,
        'Saved to Drive: $name',
        tone: AppToastTone.success,
        icon: Icons.cloud_done_outlined,
      );
    } catch (e) {
      // uploadNow also persisted the failure; mirror it locally so the
      // banner appears without leaving and re-entering Settings.
      final why = driveErrorText(e) ?? kDriveUnknownMessage;
      if (mounted) setState(() => _lastError = why);
      showAppToastOn(
        messenger,
        'Drive backup failed: $why',
        tone: AppToastTone.error,
      );
    } finally {
      if (mounted) setState(() => _uploading = false);
    }
  }

  /// Optimistic like every other setting: the visible value must not snap
  /// back while the prefs write completes.
  Future<void> _setFreq(String v) async {
    setState(() => _freq = v);
    await context.read<DriveBackupService>().setFrequency(v);
  }

  @override
  Widget build(BuildContext context) {
    if (watchNewLook(context)) return _look(context);
    final scheme = Theme.of(context).colorScheme;
    if (_loading) {
      return const FrostedPanel(
        radius: BorderRadius.all(Radius.circular(AppRadius.section)),
        child: Padding(
          padding: EdgeInsets.all(16),
          child: LinearProgressIndicator(),
        ),
      );
    }
    return FrostedPanel(
      radius: BorderRadius.circular(AppRadius.section),
      child: Column(
        children: [
          if (_lastError != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
              // The red outline and icon carry the warning; the text stays
              // plain so it never sits on a colour.
              child: Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(AppRadius.control),
                  border: Border.all(
                    color: scheme.error.withValues(alpha: 0.6),
                  ),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      Icons.cloud_off_outlined,
                      size: 18,
                      color: scheme.error,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      // Nothing failed while backups wait for this phone's
                      // first restore or Back up now: shown as it is.
                      child: Text(
                        _lastError == kDriveReconnectMessage ||
                                _lastError == kDriveOtherPhoneMessage
                            ? _lastError!
                            : 'The last Drive backup failed: $_lastError',
                        // Six: the waiting message ends in what to do, and
                        // at 1.3 times text on 360dp it takes five lines.
                        maxLines: 6,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ),
                    if (_lastError == kDriveReconnectMessage)
                      TextButton(
                        onPressed: _connect,
                        child: const Text('Reconnect'),
                      ),
                  ],
                ),
              ),
            ),
          if (_email == null)
            ListTile(
              leading: const Icon(Icons.cloud_off_outlined),
              title: const Text('Connect Google Drive'),
              subtitle: const Text('Off until connected. Nothing is uploaded.'),
              trailing: const Icon(Icons.chevron_right),
              onTap: _connect,
            )
          else ...[
            ListTile(
              leading: Icon(Icons.cloud_done_outlined, color: scheme.primary),
              title: Text(
                _email!,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(
                'Last backup: '
                '${DriveBackupService.formatLastBackup(_lastBackup)}',
              ),
            ),
            // Its own row: beside the email it left the address about
            // eleven characters.
            ListTile(
              leading: Icon(Icons.link_off, color: scheme.error),
              title: InfoLabel(
                icon: true,
                label: Text(
                  'Disconnect',
                  style: TextStyle(color: scheme.error),
                ),
                tip: InfoTip(
                  title: 'Disconnect',
                  message:
                      'Stops backups from this phone. Backups already in your '
                      'Drive stay there. To remove the app from your Google '
                      'account entirely, use Google Account, Security, '
                      'Third-party access.',
                ),
              ),
              onTap: _disconnect,
            ),
            ListTile(
              leading: const Icon(Icons.schedule_outlined),
              title: const InfoLabel(
                icon: true,
                label: Text('Frequency'),
                tip: InfoTip(
                  title: 'Frequency',
                  message:
                      'Checked when the app starts fresh. Returning to it does '
                      'not check, so backups run only on days you open the '
                      'app. '
                      'Daily waits at least 23 hours, weekly 6 days, monthly '
                      '28 days. An empty ledger is never uploaded on schedule.',
                ),
              ),
              // The three choices under the row, one tap each.
              subtitle: Padding(
                padding: const EdgeInsets.only(top: 8),
                child: SegmentedButton<String>(
                  key: const ValueKey('drive-frequency'),
                  showSelectedIcon: false,
                  segments: [
                    for (final f in const ['daily', 'weekly', 'monthly'])
                      ButtonSegment(
                        value: f,
                        label: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(DriveBackupService.freqLabel(f)),
                        ),
                      ),
                  ],
                  selected: {_freq},
                  onSelectionChanged: (s) => _setFreq(s.first),
                ),
              ),
            ),
            ListTile(
              key: const ValueKey('drive-backup-name'),
              leading: const Icon(Icons.smartphone_outlined),
              title: const Text('Backup name'),
              subtitle: Text(
                _backupName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              onTap: _rename,
            ),
            ListTile(
              leading: _uploading
                  ? const SizedBox(
                      width: 24,
                      height: 24,
                      child: CircularProgressIndicator(strokeWidth: 2.5),
                    )
                  : const Icon(Icons.cloud_upload_outlined),
              title: const InfoLabel(
                icon: true,
                label: Text('Back up now'),
                tip: InfoTip(
                  title: 'Back up now',
                  message:
                      'Uploads right away, even when there are no '
                      "transactions. Only this phone's 7 newest backups are "
                      'kept, so repeated empty uploads can push out older '
                      'good ones.',
                ),
              ),
              enabled: !_uploading,
              onTap: _backupNow,
            ),
          ],
        ],
      ),
    );
  }
}

/// Launcher-icon picker: previews of the default (provided) receipt logo and
/// the alternates, applied via Android activity-alias switching.
class _AppIconSection extends StatefulWidget {
  const _AppIconSection();

  @override
  State<_AppIconSection> createState() => _AppIconSectionState();
}

class _AppIconSectionState extends State<_AppIconSection> {
  // Survives State re-creation so a rebuilt section renders the settled
  // value immediately instead of flashing 'default' until the async check
  // returns — a late size/style change mid-scroll jerks the list.
  static String? _lastKnownCurrent;

  final _service = AppIconService();
  late String _current = _lastKnownCurrent ?? 'default';

  @override
  void initState() {
    super.initState();
    _service.current().then((v) {
      _lastKnownCurrent = v;
      if (mounted) setState(() => _current = v);
    });
  }

  Future<void> _select(AppIconOption icon) async {
    // Only mark the tile selected when the launcher switch really
    // landed — on locked-down ROMs the call fails and the old
    // unconditional update showed the wrong icon as current (and
    // cached it in the static) until the next Settings visit.
    final messenger = ScaffoldMessenger.of(context);
    final ok = await _service.select(icon.key);
    if (!ok) {
      showAppToastOn(
        messenger,
        'Could not change the app icon on this device.',
        tone: AppToastTone.error,
      );
      return;
    }
    _lastKnownCurrent = icon.key;
    if (mounted) setState(() => _current = icon.key);
  }

  @override
  Widget build(BuildContext context) {
    if (watchNewLook(context)) return _look(context);
    final scheme = Theme.of(context).colorScheme;
    return Wrap(
      spacing: 12,
      runSpacing: 12,
      children: [
        for (final icon in kAppIcons)
          InkWell(
            borderRadius: BorderRadius.circular(AppRadius.card),
            onTap: () => _select(icon),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                AnimatedContainer(
                  duration: const Duration(milliseconds: 200),
                  padding: const EdgeInsets.all(3),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(AppRadius.card),
                    border: Border.all(
                      color: icon.key == _current
                          ? scheme.primary
                          : scheme.outlineVariant,
                      width: icon.key == _current ? 2.5 : 1,
                    ),
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(AppRadius.control),
                    child: Image.asset(
                      icon.previewAsset,
                      width: 64,
                      height: 64,
                      // Decode at display size: the source PNGs are 256×256
                      // and this settings list keeps every child resident.
                      cacheWidth: 128,
                      filterQuality: FilterQuality.medium,
                    ),
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  icon.label,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    fontWeight: icon.key == _current
                        ? FontWeight.w700
                        : FontWeight.w400,
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

/// One dark theme choice: a miniature of its background, a card in its text
/// colours, and its accent, framed like the app-icon tiles.
class _PaletteTile extends StatelessWidget {
  final AppPalette palette;
  final bool selected;
  final VoidCallback onTap;

  const _PaletteTile({
    required this.palette,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final c = palette.colors;
    Widget bar(double width, Color color) => Container(
      width: width,
      height: 5,
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(3),
      ),
    );
    return Semantics(
      button: true,
      selected: selected,
      label: '${palette.label} theme',
      excludeSemantics: true,
      child: InkWell(
        borderRadius: BorderRadius.circular(AppRadius.card),
        onTap: onTap,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            AnimatedContainer(
              duration: const Duration(milliseconds: 200),
              padding: const EdgeInsets.all(3),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(AppRadius.card),
                border: Border.all(
                  color: selected ? scheme.primary : scheme.outlineVariant,
                  width: selected ? 2.5 : 1,
                ),
              ),
              child: Container(
                width: 76,
                height: 64,
                padding: const EdgeInsets.all(7),
                decoration: BoxDecoration(
                  color: c.bg,
                  borderRadius: BorderRadius.circular(AppRadius.control),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(6),
                      decoration: BoxDecoration(
                        color: c.surface,
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(color: c.border),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          bar(22, c.textSecondary),
                          const SizedBox(height: 4),
                          bar(36, c.textPrimary),
                        ],
                      ),
                    ),
                    const Spacer(),
                    Row(
                      children: [
                        Expanded(child: bar(double.infinity, c.surface2)),
                        const SizedBox(width: 5),
                        Container(
                          width: 12,
                          height: 12,
                          decoration: BoxDecoration(
                            color: c.accent,
                            shape: BoxShape.circle,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 4),
            Text(
              palette.label,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                fontWeight: selected ? FontWeight.w700 : FontWeight.w400,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// What the capture of notifications is for, and what its counts mean.
const _captureTip =
    "RCS chats from verified senders, such as a bank's chat "
    'alerts, cannot be read as SMS. With notification access, '
    'the app picks up bank alerts from messaging-app '
    'notifications that mention an amount in ₹, Rs or INR as '
    'they arrive. Older messages are not backfilled. It works '
    'even when automatic import is Off: captured alerts import '
    'each time you open the app. To stop it, revoke '
    'notification access in Android settings.';
const _captureNote =
    'Counts reset only when app data is cleared. If "last message '
    'seen" shows hidden or redacted text instead of the bank alert, '
    'Android is withholding sensitive notification content from '
    'the listener.';

/// Enable/status tile for notification capture — the only way to import RCS
/// business-chat alerts, which are invisible to the SMS provider. Re-checks
/// access when the app resumes (the grant happens on a system settings page).
class _NotificationCaptureTile extends StatefulWidget {
  const _NotificationCaptureTile();

  @override
  State<_NotificationCaptureTile> createState() =>
      _NotificationCaptureTileState();
}

class _NotificationCaptureTileState extends State<_NotificationCaptureTile>
    with WidgetsBindingObserver {
  // Survive State re-creation: the granted/denied layouts differ in height,
  // and a late flip after rebuild jerks the list mid-scroll.
  static bool? _lastKnownAccess;
  static DateTime? _lastKnownCapture;

  final _source = NotificationSource();
  bool? _hasAccess = _lastKnownAccess;
  DateTime? _lastCapture = _lastKnownCapture;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _check();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _check();
  }

  Future<void> _check() async {
    final v = await _source.hasAccess();
    final last = v ? await _source.lastCapture() : null;
    _lastKnownAccess = v;
    _lastKnownCapture = last;
    if (mounted) {
      setState(() {
        _hasAccess = v;
        _lastCapture = last;
      });
    }
  }

  static String _fmtDateTime(DateTime t) {
    const months = [
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sep',
      'Oct',
      'Nov',
      'Dec',
    ];
    final hh = t.hour.toString().padLeft(2, '0');
    final mm = t.minute.toString().padLeft(2, '0');
    return '${t.day} ${months[t.month - 1]}, $hh:$mm';
  }

  /// "never", "just now", "38 min ago", "5 h ago" or "3 Jul, 14:20".
  String _lastCaptureLabel() {
    final t = _lastCapture;
    if (t == null) return 'no alert captured yet';
    final d = DateTime.now().difference(t);
    if (d.inMinutes < 1) return 'last alert just now';
    if (d.inHours < 1) return 'last alert ${d.inMinutes} min ago';
    if (d.inHours < 24) return 'last alert ${d.inHours} h ago';
    return 'last alert ${_fmtDateTime(t)}';
  }

  /// Millis-or-zero prefs value → "never" or a short timestamp.
  static String _fmtMillis(Object? v) {
    final ms = (v is num) ? v.toInt() : 0;
    if (ms <= 0) return 'never';
    return _fmtDateTime(DateTime.fromMillisecondsSinceEpoch(ms));
  }

  /// Per-stage capture-chain state, so "nothing imported" reports pinpoint
  /// the dead stage without another debugging round-trip.
  Future<void> _showDiagnostics() async {
    final d = await _source.diagnostics();
    if (!mounted) return;
    final connectedAt = (d['connectedAt'] as num?)?.toInt() ?? 0;
    final disconnectedAt = (d['disconnectedAt'] as num?)?.toInt() ?? 0;
    final String connected;
    if (connectedAt <= 0) {
      connected = 'never connected, capture is not running';
    } else if (disconnectedAt > connectedAt) {
      connected = 'disconnected ${_fmtMillis(disconnectedAt)}';
    } else {
      connected = 'connected since ${_fmtMillis(connectedAt)}';
    }
    final rows = <(String, String)>[
      ('Listener', connected),
      ('Notifications seen', '${d['eventsTotal'] ?? 0}'),
      ('From messaging apps', '${d['eventsWatched'] ?? 0}'),
      ('With an amount in ₹ or Rs', '${d['eventsMoney'] ?? 0}'),
      ('Captured', '${d['storedTotal'] ?? 0}'),
      ('Waiting for import', '${d['bufferSize'] ?? 0}'),
      ('Last capture', _fmtMillis(d['lastCapture'])),
      ('Last message seen', (d['lastSample'] as String?) ?? 'None yet'),
    ];
    if (isNewLook(context)) {
      return openLookPage(
        context,
        'capture',
        (_) => _CapturePage(rows: rows, onSettings: _source.openAccessSettings),
      );
    }
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('RCS capture diagnostics'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final (label, value) in rows)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(label, style: Theme.of(ctx).textTheme.labelMedium),
                      Text(value, style: Theme.of(ctx).textTheme.bodySmall),
                    ],
                  ),
                ),
              Text(
                _captureNote,
                style: Theme.of(ctx).textTheme.bodySmall?.copyWith(
                  color: Theme.of(ctx).colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => _source.openAccessSettings(),
            child: const Text('System settings'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  /// Still checking access: a tap does nothing until the row knows which of
  /// the two it opens.
  VoidCallback? get _onTap => switch (_hasAccess) {
    null => null,
    true => _showDiagnostics,
    false => () => _source.openAccessSettings(),
  };

  @override
  Widget build(BuildContext context) {
    if (watchNewLook(context)) return _look(context);
    final scheme = Theme.of(context).colorScheme;
    final granted = _hasAccess == true;
    return FrostedPanel(
      radius: BorderRadius.circular(AppRadius.card),
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
        leading: Icon(
          granted
              ? Icons.notifications_active
              : Icons.notifications_off_outlined,
          color: granted ? scheme.primary : scheme.onSurfaceVariant,
        ),
        title: const Text('Capture RCS alerts'),
        subtitle: Text(
          granted
              ? 'On · ${_lastCaptureLabel()} · tap for diagnostics'
              : 'Off · tap to allow notification access',
          style: Theme.of(context).textTheme.bodySmall,
        ),
        // The explanation sits in the tip, beside the row's chevron.
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            // 48dp, so a near miss on the tip does not open Android
            // settings through the row.
            InfoTipTarget(
              size: 48,
              child: InfoTip(
                title: 'Capture RCS alerts',
                message: _captureTip,
                link: InfoLink(
                  prompt: 'Change what this app can read?',
                  label: 'Open notification access',
                  onTap: (_) => _source.openAccessSettings(),
                ),
              ),
            ),
            const Icon(Icons.chevron_right),
          ],
        ),
        onTap: _onTap,
      ),
    );
  }
}

/// Export / import / delete-all, moved here from the home screen's ⋮ menu.
/// The handlers are ports of the old home_screen methods; format choice now
/// goes through the standard picker sheet instead of nested submenus.
class _DataSection extends StatefulWidget {
  const _DataSection();

  @override
  State<_DataSection> createState() => _DataSectionState();
}

class _DataSectionState extends State<_DataSection> {
  final _smsImport = SmsImportService();

  /// Whether backups are protected with a passphrase; null until read.
  bool? _protected;

  @override
  void initState() {
    super.initState();
    _refreshProtected();
  }

  /// The switch follows what is stored, whatever happened before.
  Future<void> _refreshProtected() async {
    bool? on;
    try {
      on = await BackupPassphrase.isOn();
    } catch (e) {
      debugPrint('Reading backup protection failed: $e');
    }
    if (mounted && on != null) setState(() => _protected = on);
  }

  /// On asks for the passphrase first and stays off on Cancel; off needs
  /// no dialog. A failure says so, and either way the switch is read back
  /// from what is stored, so it never shows one state while backups do the
  /// other.
  Future<void> _setProtected(bool on) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      if (!on) {
        await BackupPassphrase.turnOff();
      } else {
        final passphrase = await showSetPassphraseDialog(context);
        if (passphrase == null || !mounted) return;
        await _withBusy(
          'Setting the passphrase…',
          () => BackupPassphrase.turnOn(passphrase),
        );
      }
    } catch (e) {
      debugPrint('Changing backup protection failed: $e');
      showAppToastOn(
        messenger,
        'Could not change backup protection.',
        tone: AppToastTone.error,
      );
    } finally {
      await _refreshProtected();
    }
  }

  /// Runs [read] behind the spinner. A protected backup this phone holds
  /// no key for asks for its passphrase, and [opened] wraps what it opens;
  /// [UnlockedBackup] then comes along for [_adopt]. Null when the picker or
  /// the passphrase dialog was cancelled. Nothing is imported until this
  /// returns, so Replace never deletes first.
  ///
  /// [older] (a Drive restore) runs when the typed passphrase does not open
  /// the backup: it tries that passphrase on the group's older backups and
  /// returns the first it opens, or null. One that opens is restored only
  /// after the user agrees to it by date; [olderAt] then carries that date.
  Future<({T value, UnlockedBackup? unlocked, DateTime? olderAt})?>
  _readBackup<T>(
    String label,
    Future<T?> Function() read,
    T Function(Map<String, dynamic> data, PassphraseNeededException locked)
    opened, {
    Future<({T value, UnlockedBackup unlocked, DateTime? madeAt})?> Function(
      PassphraseNeededException locked,
      String passphrase,
      Map<String, Uint8List> keys,
    )?
    older,
  }) async {
    try {
      final value = await _withBusy(label, read);
      return value == null
          ? null
          : (value: value, unlocked: null, olderAt: null);
    } on PassphraseNeededException catch (locked) {
      if (!mounted) return null;
      final got =
          await showRestorePassphraseDialog<
            ({T value, UnlockedBackup unlocked, DateTime? olderAt, bool older})
          >(
            context,
            madeAt: locked.madeAt,
            open: (passphrase) => _withBusy('Opening backup…', () async {
              // Keys derived from this entry only; dropped with it.
              final keys = <String, Uint8List>{};
              try {
                final unlocked = await locked.open(passphrase, keys: keys);
                return (
                  value: opened(unlocked.data, locked),
                  unlocked: unlocked,
                  olderAt: null,
                  older: false,
                );
              } on Exception catch (e) {
                // A wrong passphrase and a damaged file fail alike; a
                // backup a later release made is neither.
                if (older == null ||
                    e is! WrongPassphraseException && e is! FormatException) {
                  rethrow;
                }
                final found = await older(locked, passphrase, keys);
                if (found == null) rethrow;
                return (
                  value: found.value,
                  unlocked: found.unlocked,
                  olderAt: found.madeAt,
                  older: true,
                );
              }
            }),
          );
      if (got == null || !mounted) return null;
      if (got.older && !await _confirmOlderBackup(got.olderAt)) return null;
      return (value: got.value, unlocked: got.unlocked, olderAt: got.olderAt);
    }
  }

  /// "23 Nov" this year, "23 Nov 2025" before, as the Drive picker writes
  /// it.
  static String _backupDay(DateTime d) =>
      d.year == DateTime.now().year ? dayMonthFormat.format(d) : fmtDate(d);

  /// Whether to restore the older backup made on [madeAt] that the typed
  /// passphrase opened after the newest did not.
  Future<bool> _confirmOlderBackup(DateTime? madeAt) async {
    final restore = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: const Text('Restore an older backup?'),
        content: Text(
          madeAt == null
              ? "The newest backup didn't open. Restore an older one "
                    'instead?'
              : "The newest backup didn't open. Restore the one from "
                    '${_backupDay(madeAt)} instead?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: const ValueKey('older-backup-restore'),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Restore'),
          ),
        ],
      ),
    );
    return restore == true;
  }

  /// After a restore that a typed passphrase opened: this phone keeps its
  /// key when it has none ([UnlockedBackup.adopt]), and the switch shows
  /// it. Returns the sentence the restore toast adds, or ''.
  Future<String> _adopt(UnlockedBackup? unlocked) async {
    if (unlocked == null) return '';
    var adopted = false;
    try {
      adopted = await unlocked.adopt();
    } catch (e) {
      // The restore has landed; only the protection did not carry over.
      debugPrint('Keeping the backup passphrase failed: $e');
    }
    await _refreshProtected();
    return adopted
        ? ' Backups from this phone are now protected with the same '
              'passphrase.'
        : '';
  }

  /// Runs [work] behind a modal spinner so a full-ledger export/import isn't
  /// a frozen, feedback-free screen. The barrier also blocks a second tap
  /// while the first operation is still writing.
  Future<T> _withBusy<T>(String label, Future<T> Function() work) =>
      withBusySpinner(context, label, work);

  /// [keepRestoredAutoImport] after the file and the Drive restore, with
  /// the SMS import page's own ask. Only where that page is offered. The
  /// toast comes after the restore's own, which it replaces.
  Future<void> _checkRestoredAutoImport(
    SettingsProvider settings,
    AutoImportFrequency before,
    ScaffoldMessengerState messenger,
  ) async {
    if (!SmsSource().isSupported) return;
    final kept = await keepRestoredAutoImport(
      settings,
      before: before,
      askReceiveSms: BackgroundImportScheduler.requestReceiveSms,
    );
    if (kept) return;
    showAppToastOn(
      messenger,
      'Auto-import stays as it was: Every SMS needs the SMS permission.',
      tone: AppToastTone.error,
    );
  }

  /// [range] is the export sheet's dates for a CSV or PDF (null for all);
  /// [replace] is the import sheet's Merge or Replace.
  Future<void> _handleBackupAction(
    String action, {
    bool replace = false,
    DateTimeRange? range,
  }) async {
    final messenger = ScaffoldMessenger.of(context);
    final finance = context.read<FinanceProvider>();
    final say = payWords(context);
    try {
      switch (action) {
        case 'export_json':
          final path = await _withBusy(
            'Building backup…',
            () => BackupService.exportJson(
              finance,
              settings: context.read<SettingsProvider>(),
            ),
          );
          if (path != null && path.isNotEmpty) {
            showAppToastOn(
              messenger,
              'Saved to $path',
              tone: AppToastTone.success,
              icon: Icons.download_done,
            );
          }
        case 'export_pdf':
          // The shared flow: spinner, report and its own toasts. The export
          // sheet already asked which dates.
          await exportPdfWithRange(
            context,
            finance,
            range: range,
            rangeChosen: true,
          );
        case 'delete_all':
          final includeConfig = await _confirmDeleteAll();
          if (includeConfig == null) return;
          // Same busy barrier as every other branch: the wipe persists up to
          // seven blobs, and no second action must land mid-write.
          final deleted = await _withBusy('Deleting…', () async {
            final landed = await finance.clearAll(includeConfig: includeConfig);
            await _smsImport.resetLastScan();
            return landed;
          });
          // A write that failed leaves old data in storage: the storage
          // banner shows, and the toast does not say it is gone.
          if (!deleted) {
            showAppToastOn(
              messenger,
              "Couldn't delete everything. Try again.",
              tone: AppToastTone.error,
            );
            return;
          }
          showAppToastOn(
            messenger,
            includeConfig
                ? 'All data deleted; rules & categories reset to defaults.'
                : say(
                    'Transactions and accounts deleted. Rules, categories, '
                    'groups and budgets were kept.',
                  ),
            tone: AppToastTone.removal,
            icon: Icons.delete_forever_outlined,
          );
        case 'export_csv':
          final path = await _withBusy(
            'Building CSV…',
            () => BackupService.exportCsv(finance, range: range),
          );
          if (path != null && path.isNotEmpty) {
            showAppToastOn(
              messenger,
              'Saved to $path',
              tone: AppToastTone.success,
              icon: Icons.download_done,
            );
          }
        case 'import_json':
          final settings = context.read<SettingsProvider>();
          final importBefore = settings.autoImport;
          final read = await _readBackup(
            'Importing backup…',
            BackupService.readJson,
            (data, _) => data,
          );
          if (read == null) return; // picker or passphrase cancelled
          final txAdded = await _withBusy(
            'Importing backup…',
            () => BackupService.importBackup(
              finance,
              read.value,
              replace: replace,
              settings: settings,
            ),
          );
          final adoptedLine = await _adopt(read.unlocked);
          showAppToastOn(
            messenger,
            say(
                  replace
                      ? 'Restored $txAdded transactions.'
                      : 'Imported $txAdded new transactions.',
                ) +
                adoptedLine,
            tone: AppToastTone.success,
            icon: Icons.file_download_done,
          );
          if (replace) {
            await _checkRestoredAutoImport(settings, importBefore, messenger);
          }
        case 'import_csv':
          final added = await _withBusy(
            'Importing CSV…',
            () => BackupService.importCsv(finance, replace: replace),
          );
          if (added == null) return; // picker cancelled
          showAppToastOn(
            messenger,
            say(
              replace
                  ? 'Replaced transactions with $added rows from CSV.'
                  : 'Imported $added new transactions from CSV.',
            ),
            tone: AppToastTone.success,
            icon: Icons.file_download_done,
          );
        case 'import_drive':
          final driveService = context.read<DriveBackupService>();
          // Interactive connect only when not connected already — and
          // before the busy dialog, so the account picker isn't fighting a
          // barrier. A cancel lands in the DriveAuthException catch below.
          if (await driveService.connectedEmail() == null) {
            await driveService.connect();
          }
          if (!mounted) return;
          final groups = await _withBusy(
            'Looking for backups…',
            () => driveService.listBackups(interactive: true),
          );
          if (!mounted) return;
          // One phone's backups need no choice; the restore takes its newest.
          final group = groups.length == 1
              ? groups.single
              : await _pickDriveBackup(groups, driveService, messenger);
          if (group == null || !mounted) return;
          final settingsProvider = context.read<SettingsProvider>();
          final driveBefore = settingsProvider.autoImport;
          // Older files fetched while trying a passphrase, kept across
          // entries so a retyped one downloads nothing again.
          final envelopes = <String, Map<String, dynamic>?>{};
          final read = await _readBackup(
            'Restoring cloud backup…',
            () => driveService.download(group, interactive: true),
            (data, locked) => CloudBackup(
              data: data,
              createdAt: locked.madeAt ?? DateTime.now(),
              name: locked.name ?? '',
            ),
            older: (locked, passphrase, keys) async {
              final OlderDriveBackup? found;
              try {
                found = await driveService.openOlder(
                  group,
                  passphrase,
                  newest: locked,
                  envelopes: envelopes,
                  keys: keys,
                  interactive: true,
                );
              } on NewerBackupFormatException {
                rethrow;
              } on Exception catch (e) {
                // Offline or refused: the newest's own message stands.
                debugPrint('Trying older cloud backups failed: $e');
                return null;
              }
              if (found == null) return null;
              return (
                value: CloudBackup(
                  data: found.unlocked.data,
                  createdAt: found.madeAt ?? DateTime.now(),
                  name: found.name,
                ),
                unlocked: found.unlocked,
                madeAt: found.madeAt,
              );
            },
          );
          if (read == null || !mounted) return; // passphrase cancelled
          final backup = read.value;
          final restored = await _withBusy('Restoring cloud backup…', () async {
            final added = await finance.importData(
              backup.data,
              replace: replace,
            );
            await driveService.markRestored();
            // Same rule as the file import: the preference block only
            // applies on replace — merge keeps the device's own settings.
            final block = backup.data['settings'];
            if (replace && block is Map<String, dynamic>) {
              await settingsProvider.applyBackupMap(block);
            }
            return (backup: backup, added: added);
          });
          final adoptedLine = await _adopt(read.unlocked);
          // An older backup taken in place of the newest names its date,
          // as the question that offered it did.
          final olderAt = read.olderAt;
          final olderDay = olderAt == null ? '' : ' of ${_backupDay(olderAt)}';
          showAppToastOn(
            messenger,
            say(
                  replace
                      ? olderAt != null
                            ? 'Restored ${restored.added} transactions from '
                                  'the cloud backup$olderDay.'
                            : 'Restored ${restored.added} transactions from '
                                  'the cloud backup '
                                  '(${DriveBackupService.formatLastBackup(restored.backup.createdAt)}).'
                      : 'Imported ${restored.added} new transactions from the '
                            'cloud backup$olderDay.',
                ) +
                adoptedLine,
            tone: AppToastTone.success,
            icon: Icons.cloud_download_outlined,
          );
          if (replace) {
            await _checkRestoredAutoImport(
              settingsProvider,
              driveBefore,
              messenger,
            );
          }
      }
    } on DriveAuthException catch (e) {
      showAppToastOn(messenger, e.message, tone: AppToastTone.error);
    } on NewerBackupFormatException catch (e) {
      // A protected backup a later release made, from a file or Drive.
      showAppToastOn(messenger, e.message, tone: AppToastTone.error);
    } on FormatException catch (e) {
      showAppToastOn(
        messenger,
        'Import failed: ${e.message}',
        tone: AppToastTone.error,
      );
    } catch (e) {
      debugPrint('$action failed: $e');
      // Drive and the connection fail in their own ways: no file was read.
      final drive = action == 'import_drive'
          ? driveErrorText(e, gone: kDriveBackupGoneMessage)
          : null;
      // That one is about backing up and names a button only a failed backup
      // shows; this says how to get access back from here.
      final why = drive == kDriveReconnectMessage
          ? kDriveRefusedMessage
          : drive;
      // Any import action, not just JSON — a failed CSV import used to report
      // that an *export* had failed.
      showAppToastOn(
        messenger,
        action.startsWith('import')
            ? 'Import failed: ${why ?? 'could not read that file.'}'
            : 'Export failed.',
        tone: AppToastTone.error,
      );
    }
  }

  /// null = cancelled; otherwise whether rules & config are wiped too.
  Future<bool?> _confirmDeleteAll() async {
    // Confirmed + pending, without filtering or sorting either list.
    final count = context.read<FinanceProvider>().transactionCount;
    var includeConfig = false;
    return showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setState) => AlertDialog(
          scrollable: true,
          icon: Icon(
            Icons.warning_amber_rounded,
            color: Theme.of(ctx).colorScheme.error,
          ),
          title: const Text('Delete all data?'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                payWords(ctx)(
                  'This permanently deletes $count transaction${count == 1 ? '' : 's'} '
                  'and all accounts. '
                  'This cannot be undone.',
                ),
              ),
              // Closes this dialog first: the export runs on the page.
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton(
                  key: const ValueKey('delete-all-export'),
                  onPressed: () {
                    Navigator.pop(ctx);
                    _showExport();
                  },
                  child: const Text('Export a backup first'),
                ),
              ),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                // Everything clearAll(includeConfig: true) removes.
                title: const Text(
                  'Also delete rules, categories, groups, budgets, '
                  'reminders, tags, tag colours, subscription marks, bills '
                  'marked paid and merchant names',
                ),
                // clearAll reseeds only rules, import rules and groups, and
                // resets built-in category edits; the rest goes.
                subtitle: const Text(
                  'Built-in rules, categories and groups come back. '
                  'Everything else listed is deleted.',
                ),
                value: includeConfig,
                onChanged: (v) => setState(() => includeConfig = v ?? false),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            // Names what goes: the button follows the box.
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: Theme.of(ctx).colorScheme.error,
                foregroundColor: Theme.of(ctx).colorScheme.onError,
              ),
              onPressed: () => Navigator.pop(ctx, includeConfig),
              child: Text(
                includeConfig
                    ? 'Delete everything'
                    : payWords(ctx)('Delete transactions and accounts'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// The import sheet: what to import and Merge or Replace, then the
  /// chosen import runs. [format] is chosen when it opens.
  Future<void> _showImport([String format = 'import_json']) async {
    final finance = context.read<FinanceProvider>();
    final picked = await showEditorSheet<({String format, bool replace})>(
      context,
      page: true,
      builder: (_) => _ImportSheet(
        format: format,
        // Confirmed + pending: Replace clears the whole ledger, and
        // `transactions` alone leaves out rows still awaiting review.
        txCount: finance.transactionCount,
        acctCount: finance.accounts.length,
      ),
    );
    if (picked == null || !mounted) return;
    await _handleBackupAction(picked.format, replace: picked.replace);
  }

  /// The export sheet, shared by the Export tile, the Delete all tip's
  /// "Export a backup" link and the delete dialog's Export a backup first.
  Future<void> _showExport() async {
    final picked = await showExportSheet(context);
    if (picked == null || !mounted) return;
    await _handleBackupAction(picked.format, range: picked.range);
  }

  /// Indian grouping, as amounts read across the app ("1,204", "1,25,000").
  /// format.dart groups only money and points, each with its own sign or
  /// word.
  static final _countGrouping = NumberFormat.decimalPattern('en_IN');

  /// The picker's name for [g].
  static String _groupTitle(DriveBackupGroup g) => g.mine
      ? 'This phone'
      : g.installId == null
      ? 'Earlier backups'
      : g.name ?? 'Another phone';

  /// Asks before [g]'s backups are deleted from Drive, which cannot be
  /// undone. True on Delete.
  Future<bool> _confirmDeleteGroup(
    BuildContext context,
    DriveBackupGroup g,
  ) async {
    final n = g.files.length;
    final backups = n == 1 ? '1 backup' : '$n backups';
    final delete = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        icon: Icon(
          Icons.warning_amber_rounded,
          color: Theme.of(ctx).colorScheme.error,
        ),
        // "from Earlier backups" would read oddly, so that group is named
        // in the count.
        title: Text(
          g.installId == null
              ? 'Delete ${n == 1 ? '1 earlier backup' : '$n earlier backups'}?'
              : 'Delete $backups from ${_groupTitle(g)}?',
        ),
        // The newest date tells apart two phones with one default name.
        content: Text(
          [
            if (g.newestAt case final at?) 'Newest from ${_backupDay(at)}.',
            g.files.length == 1
                ? "It is removed from your Google Drive. This can't be undone."
                : "They are removed from your Google Drive. This can't be "
                      'undone.',
          ].join(' '),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: const ValueKey('drive-group-delete'),
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(ctx).colorScheme.error,
              foregroundColor: Theme.of(ctx).colorScheme.onError,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    return delete == true;
  }

  /// Which phone's backups to restore: one row per phone with its newest
  /// backup's date and count, as the new account sheet lists its types.
  /// Null when the sheet is closed.
  ///
  /// Every row but This phone carries a delete button for that group's
  /// backups (a reinstall leaves the old install's behind for good). After
  /// a delete the list is read again; the sheet stays open while any row
  /// is left, so a restore never starts without a tap, and closes, ending
  /// the restore, when none is.
  Future<DriveBackupGroup?> _pickDriveBackup(
    List<DriveBackupGroup> groups,
    DriveBackupService driveService,
    ScaffoldMessengerState pageMessenger,
  ) {
    var shown = groups;

    /// Deletes [g]'s backups after the confirm, then lists Drive again.
    /// [sheet] is below the sheet's own toast host.
    Future<void> deleteGroup(
      BuildContext sheet,
      DriveBackupGroup g,
      StateSetter setSheet,
    ) async {
      if (!await _confirmDeleteGroup(sheet, g) || !sheet.mounted) return;
      // Ids of the files that went, filled as each goes, so a failure part
      // way still knows which rows point at deleted files.
      final gone = <String>{};
      // The rows without the files that went; no row may point at one.
      List<DriveBackupGroup> withoutGone() => [
        for (final x in shown) ?x.without(gone),
      ];
      List<DriveBackupGroup> left;
      String message;
      var tone = AppToastTone.error;
      try {
        final ((:deleted, :failed), rows) = await withBusySpinner(
          sheet,
          'Deleting backups…',
          () async {
            final result = await driveService.deleteGroup(
              g,
              interactive: true,
              gone: gone,
            );
            List<DriveBackupGroup> left;
            try {
              left = await driveService.listBackups(interactive: true);
            } on FormatException {
              left = const []; // nothing left in the folder
            } on Exception catch (e) {
              // The deletes stand, and the rows lose what went.
              debugPrint('Listing Drive backups again failed: $e');
              left = withoutGone();
            }
            return (result, left);
          },
        );
        left = rows;
        if (failed > 0 && deleted == 0) {
          message = "Couldn't delete the backups. They stayed in Drive.";
        } else if (failed > 0) {
          message =
              'Deleted $deleted of ${deleted + failed} backups. The rest '
              'stayed in Drive.';
        } else if (deleted == 0) {
          message = 'Those backups changed in Drive, so none were deleted.';
        } else {
          message = deleted == 1
              ? 'Deleted 1 backup'
              : 'Deleted $deleted backups';
          tone = AppToastTone.removal;
        }
      } catch (e) {
        debugPrint('Deleting Drive backups failed: $e');
        // Deletes that landed before the failure still take their files
        // off the rows.
        left = withoutGone();
        // A retry after a rejected token may follow deletes that landed,
        // so this does not claim every backup stayed.
        final why = driveErrorText(e, gone: kDriveUnknownMessage);
        message = e is DriveAuthException
            ? e.message
            : [
                "Couldn't delete the backups.",
                // That one is about backing up, not about this.
                if (why != kDriveReconnectMessage) why ?? kDriveUnknownMessage,
              ].join(' ');
      }
      if (!sheet.mounted) return;
      if (left.isEmpty) {
        Navigator.pop(sheet);
        showAppToastOn(
          pageMessenger,
          message,
          tone: tone,
          icon: tone == AppToastTone.removal ? Icons.delete_outline : null,
        );
        return;
      }
      setSheet(() => shown = left);
      showAppToast(
        sheet,
        message,
        tone: tone,
        icon: tone == AppToastTone.removal ? Icons.delete_outline : null,
      );
    }

    if (isNewLook(context)) {
      return Navigator.of(context).push<DriveBackupGroup>(
        MaterialPageRoute(
          builder: (_) => StatefulBuilder(
            builder: (ctx, setPage) => _driveGroupPage(
              shown,
              onPick: (g) => Navigator.pop(ctx, g),
              onDelete: (g) => deleteGroup(ctx, g, setPage),
            ),
          ),
        ),
      );
    }
    return showEditorSheet<DriveBackupGroup>(
      context,
      // Below the sheet's toast host, so its toasts show above the sheet.
      builder: (_) => StatefulBuilder(
        builder: (ctx, setSheet) => _driveGroupList(
          ctx,
          shown,
          onDelete: (g) => deleteGroup(ctx, g, setSheet),
        ),
      ),
    );
  }

  /// The newest backup's day, with its year when it is another one, and how
  /// many payments it holds.
  static List<String> _groupFacts(DriveBackupGroup g) => [
    if (g.newestAt case final at?) _backupDay(at),
    if (g.newestCount case final n?)
      '${_countGrouping.format(n)} '
          '${n == 1 ? 'transaction' : 'transactions'}',
  ];

  Widget _driveGroupList(
    BuildContext ctx,
    List<DriveBackupGroup> groups, {
    required ValueChanged<DriveBackupGroup> onDelete,
  }) => SafeArea(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 8, 8),
          child: Text(
            'Choose a backup',
            style: Theme.of(ctx).textTheme.titleLarge,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        Flexible(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final (i, g) in groups.indexed)
                  GroupedSurface(
                    first: i == 0,
                    last: i == groups.length - 1,
                    child: ListTile(
                      title: Text(_groupTitle(g)),
                      subtitle: Text(joinFacts(_groupFacts(g))),
                      // The trailing action list rows use elsewhere
                      // (Cockpit's bank senders), before the chevron.
                      trailing: g.mine
                          ? const Icon(Icons.chevron_right)
                          : Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                IconButton(
                                  tooltip: 'Delete these backups',
                                  icon: const Icon(Icons.delete_outline),
                                  style: IconButton.styleFrom(
                                    minimumSize: const Size.square(48),
                                  ),
                                  onPressed: () => onDelete(g),
                                ),
                                const Icon(Icons.chevron_right),
                              ],
                            ),
                      onTap: () => Navigator.pop(ctx, g),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    if (watchNewLook(context)) return _look(context);
    final scheme = Theme.of(context).colorScheme;
    return FrostedPanel(
      radius: BorderRadius.circular(AppRadius.card),
      child: Column(
        children: [
          ListTile(
            leading: const Icon(Icons.file_upload_outlined),
            title: const InfoLabel(
              icon: true,
              label: Text('Export…'),
              tip: InfoTip(
                title: 'Export…',
                message:
                    'Backup (JSON): everything needed to restore, without SMS '
                    'text. Transactions (CSV): confirmed and pending rows, for '
                    'spreadsheets. Report (PDF): confirmed rows only, and it '
                    'shows income totals even with Hide income on. With '
                    'Protect with a passphrase on, the JSON backup is '
                    'protected. CSV and PDF are not.',
              ),
            ),
            subtitle: Text(
              'Backup (JSON), transactions (CSV) or a PDF report',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            trailing: const Icon(Icons.chevron_right),
            onTap: _showExport,
          ),
          // Covers the backup file and the Google Drive copy, so it sits
          // here rather than in the Drive section, which hides its rows
          // until Drive is connected.
          ListTile(
            key: const ValueKey('backup-passphrase'),
            enabled: _protected != null,
            leading: const Icon(Icons.key_outlined),
            title: const Text('Protect with a passphrase'),
            subtitle: Text(
              'Needed to restore. Cannot be recovered.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            // Named so the switch is not announced as an unlabelled toggle.
            trailing: Semantics(
              label: 'Protect with a passphrase',
              child: Switch(
                value: _protected ?? false,
                onChanged: _protected == null ? null : _setProtected,
              ),
            ),
            onTap: _protected == null
                ? null
                : () => _setProtected(!_protected!),
          ),

          ListTile(
            leading: const Icon(Icons.file_download_outlined),
            title: const InfoLabel(
              icon: true,
              label: Text('Import…'),
              tip: InfoTip(
                title: 'Import…',
                message:
                    'Merge adds only what is new; anything already in the app '
                    'wins. Replace clears transactions and accounts first; a '
                    'JSON or Drive backup also replaces your rules, '
                    'categories, budgets and settings. A CSV without row ids '
                    'gets new ids, so merging the same CSV twice creates '
                    'duplicates. Imported rows do not carry their original '
                    'SMS text.',
              ),
            ),
            subtitle: Text(
              'From a backup file, a CSV, or Google Drive',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            trailing: const Icon(Icons.chevron_right),
            onTap: _showImport,
          ),
          ListTile(
            leading: Icon(Icons.delete_forever_outlined, color: scheme.error),
            title: InfoLabel(
              icon: true,
              label: Text(
                'Delete all data',
                style: TextStyle(color: scheme.error),
              ),
              tip: InfoTip(
                title: 'Delete all data',
                message:
                    'Always deletes transactions and accounts. With the box '
                    'ticked, it also resets rules, import rules, categories, '
                    'groups and budgets to the defaults and clears reminders '
                    'and merchant names. It never touches your monthly cap, '
                    'theme, other settings or Drive backups. The next SMS scan '
                    're-imports the last 30 days.',
                link: InfoLink(
                  prompt: 'Want a copy first?',
                  label: 'Export a backup',
                  onTap: (_) => _showExport(),
                ),
              ),
            ),
            onTap: () => _handleBackupAction('delete_all'),
          ),
        ],
      ),
    );
  }
}

/// The import sheet: what to import, then Merge or Replace, with what
/// Replace deletes counted. Pops the backup action key ('import_json',
/// 'import_csv', 'import_drive') and the mode.
class _ImportSheet extends StatefulWidget {
  final String format;
  final int txCount;
  final int acctCount;

  const _ImportSheet({
    required this.format,
    required this.txCount,
    required this.acctCount,
  });

  @override
  State<_ImportSheet> createState() => _ImportSheetState();
}

class _ImportSheetState extends State<_ImportSheet> {
  late var _format = widget.format;
  var _replace = false;

  void _set(VoidCallback change) => setState(change);

  /// States the blast radius in numbers, as the delete-all dialog counts
  /// what it destroys.
  String get _modeLine {
    final tx = widget.txCount;
    final acct = widget.acctCount;
    return _replace
        ? 'Replace deletes your current $tx transaction'
              '${tx == 1 ? '' : 's'} and $acct account'
              '${acct == 1 ? '' : 's'} (including manually created '
              'ones), then restores only the backup.'
        : 'Merge keeps your current data and adds entries from the '
              'backup that are not already present.';
  }

  @override
  Widget build(BuildContext context) {
    if (watchNewLook(context)) return _look(context);
    final theme = Theme.of(context);
    final text = theme.textTheme;
    final scheme = theme.colorScheme;
    final sheet = EditorSheetBody(
      title: _format == 'import_csv' ? 'Import transactions' : 'Import backup',
      footerLabel: _replace ? 'Replace and import' : 'Import',
      onSave: () =>
          Navigator.pop(context, (format: _format, replace: _replace)),
      children: [
        Wrap(
          key: const ValueKey('import-format'),
          spacing: 8,
          runSpacing: 4,
          children: [
            for (final (value, label) in const [
              ('import_json', 'Backup (JSON)'),
              ('import_csv', 'Transactions (CSV)'),
              ('import_drive', 'From Google Drive'),
            ])
              ChoiceChip(
                label: Text(label),
                selected: _format == value,
                onSelected: (_) => setState(() => _format = value),
              ),
          ],
        ),
        const SizedBox(height: 16),
        SegmentedButton<bool>(
          key: const ValueKey('import-mode'),
          showSelectedIcon: false,
          segments: const [
            ButtonSegment(value: false, label: Text('Merge')),
            ButtonSegment(value: true, label: Text('Replace')),
          ],
          selected: {_replace},
          onSelectionChanged: (s) => setState(() => _replace = s.first),
        ),
        const SizedBox(height: 8),
        Text(
          _modeLine,
          style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
        ),
      ],
    );
    // Replace deletes before it restores, and nothing asks again after the
    // file picker: the button says so, in the error style. A Theme either
    // way, so switching keeps the sheet's state.
    return Theme(
      data: _replace
          ? theme.copyWith(
              filledButtonTheme: FilledButtonThemeData(
                style: FilledButton.styleFrom(
                  backgroundColor: scheme.error,
                  foregroundColor: scheme.onError,
                ),
              ),
            )
          : theme,
      child: sheet,
    );
  }
}

/// App lock toggle. Enabling requires one successful authentication first:
/// a device that cannot authenticate must never be able to arm a lock it
/// cannot open. Disabling requires one too, so someone holding the unlocked
/// phone (the lock only re-arms after 2 minutes away) cannot switch it off.
/// The exception is a device that can no longer authenticate at all (screen
/// lock removed): the lock could never be opened again, so it turns off
/// without a prompt.
class _PrivacySection extends StatefulWidget {
  const _PrivacySection();

  @override
  State<_PrivacySection> createState() => _PrivacySectionState();
}

class _PrivacySectionState extends State<_PrivacySection> {
  final _lock = AppLockService();
  bool _busy = false;

  Future<void> _toggle(bool on) async {
    if (_busy) return;
    final settings = context.read<SettingsProvider>();
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _busy = true);
    try {
      if (!on) {
        // No prompt possible (screen lock removed since): the lock could
        // never be opened again, so let it go rather than trap the user.
        if (await _lock.canAuthenticate() == false ||
            await _lock.authenticate()) {
          await settings.setAppLock(false);
        }
        return;
      }
      if (!await _lock.isSupported()) {
        showAppToastOn(
          messenger,
          'Set up a screen lock (PIN or fingerprint) on this device first.',
        );
        return;
      }
      if (await _lock.authenticate()) await settings.setAppLock(true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final enabled = context.select<SettingsProvider, bool>((s) => s.appLock);
    final hideIncome = context.select<SettingsProvider, bool>(
      (s) => s.hideIncome,
    );
    if (watchNewLook(context)) {
      return _look(context, lock: enabled, hide: hideIncome);
    }
    return FrostedPanel(
      radius: BorderRadius.circular(AppRadius.card),
      child: Column(
        children: [
          _TipSwitchTile(
            icon: Icons.lock_outline,
            label: 'App lock',
            tip:
                'Asks for your fingerprint or device PIN when the app opens, '
                'or returns after 2 minutes away. It does not hide '
                'notification text, the home-screen widget or the app preview '
                'in recent apps. This setting is not included in backups.',
            subtitle: 'Require fingerprint or device PIN when opening the app',
            value: enabled,
            onChanged: _busy ? null : _toggle,
          ),
          _TipSwitchTile(
            icon: Icons.visibility_off_outlined,
            label: 'Hide income',
            tip:
                'Hides income totals on the dashboard, in month headers and '
                'in the balance breakdown. The balance figure still shows, '
                'and exports and the PDF report still include income.',
            subtitle:
                'Hide income totals on the dashboard and in monthly '
                'summaries. Individual transactions still show their amounts.',
            value: hideIncome,
            onChanged: (v) => context.read<SettingsProvider>().setHideIncome(v),
          ),
        ],
      ),
    );
  }
}

/// A switch row with an "i" after its label. Not a SwitchListTile: that
/// merges every descendant into one semantics node, which would swallow the
/// tip's own button (a screen reader could only toggle the switch). The row
/// tap still toggles, as a SwitchListTile's does.
class _TipSwitchTile extends StatelessWidget {
  final IconData icon;
  final String label;
  final String tip;
  final String subtitle;
  final bool value;
  final ValueChanged<bool>? onChanged;

  const _TipSwitchTile({
    required this.icon,
    required this.label,
    required this.tip,
    required this.subtitle,
    required this.value,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final onChanged = this.onChanged;
    return ListTile(
      enabled: onChanged != null,
      leading: Icon(icon),
      title: InfoLabel(
        icon: true,
        label: Text(label),
        tip: InfoTip(title: label, message: tip),
      ),
      subtitle: Text(subtitle, style: Theme.of(context).textTheme.bodySmall),
      // Named so the switch is not announced as an unlabelled toggle.
      trailing: Semantics(
        label: label,
        child: Switch(value: value, onChanged: onChanged),
      ),
      onTap: onChanged == null ? null : () => onChanged(!value),
    );
  }
}

/// Version + manual update check against the GitHub releases API.
class _AboutSection extends StatefulWidget {
  const _AboutSection();

  @override
  State<_AboutSection> createState() => _AboutSectionState();
}

class _AboutSectionState extends State<_AboutSection> {
  /// Settled-value convention (see _AppIconSectionState): the version can't
  /// change within a process, and a static survives the tile being rebuilt,
  /// so the async lookup runs once and never shifts tile height again.
  static String? _lastKnownVersion;
  bool _checking = false;

  @override
  void initState() {
    super.initState();
    if (_lastKnownVersion == null) _loadVersion();
  }

  Future<void> _loadVersion() async {
    try {
      final info = await PackageInfo.fromPlatform();
      if (mounted) {
        // Version name only: the Android build number in parentheses read
        // as noise next to it.
        setState(() => _lastKnownVersion = info.version);
      }
    } catch (_) {
      // Leave the placeholder; the tile is informational only.
    }
  }

  /// Android downloads and installs in the app; elsewhere the check points
  /// at the release page, as before.
  static bool get _installsInApp =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  Future<void> _checkForUpdates() async {
    if (_checking) return;
    setState(() => _checking = true);
    final messenger = ScaffoldMessenger.of(context);
    try {
      final result = await UpdateService().check();
      if (!mounted) return;
      // The answer is in: the spinner stops before any sheet or dialog.
      setState(() => _checking = false);
      switch (result) {
        case UpToDate(:final currentVersion):
          showAppToastOn(
            messenger,
            "You're on the latest version (${versionLabel(currentVersion)}).",
            tone: AppToastTone.success,
            icon: Icons.verified_outlined,
          );
        case UpdateAvailable(:final updates) when _installsInApp:
          availableUpdate.value = updates;
          await showUpdateSheet(context, updates);
        case UpdateAvailable(:final latestTag):
          await showDialog<void>(
            context: context,
            builder: (ctx) => AlertDialog(
              title: const Text('Update available'),
              content: Text(
                'Version $latestTag is out. The release page on GitHub has '
                'the APK.',
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('Not now'),
                ),
                FilledButton(
                  onPressed: () {
                    Navigator.pop(ctx);
                    // The app's own constant, never a URL from the network
                    // response, which a tampered answer could point anywhere.
                    launchUrl(
                      Uri.parse(UpdateService.releasesPageUrl),
                      mode: LaunchMode.externalApplication,
                    );
                  },
                  child: const Text('View release'),
                ),
              ],
            ),
          );
        case CheckFailed(:final message):
          showAppToastOn(messenger, message, tone: AppToastTone.error);
      }
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  static void _openReleases() => launchUrl(
    Uri.parse(UpdateService.releasesPageUrl),
    mode: LaunchMode.externalApplication,
  );

  @override
  Widget build(BuildContext context) {
    if (watchNewLook(context)) return _look(context);
    return FrostedPanel(
      radius: BorderRadius.circular(AppRadius.card),
      child: Column(
        children: [
          ListTile(
            leading: const Icon(Icons.info_outline),
            title: const Text('Version'),
            // Written as the update sheet writes it: "v1.38.1".
            subtitle: Text(switch (_lastKnownVersion) {
              final v? => versionLabel(v),
              null => '…',
            }),
          ),
          ListTile(
            leading: const Icon(Icons.system_update_alt),
            title: InfoLabel(
              icon: true,
              label: const Text('Check for updates'),
              tip: InfoTip(
                title: 'Check for updates',
                message: _installsInApp
                    ? 'Lists the releases on GitHub newer than this version. '
                          'Nothing downloads until you pick one and tap '
                          "Download & install. The app installs only a newer "
                          'Expense Tracker signed with its own key.'
                    : 'Compares this version with the latest release on '
                          'GitHub. It does not download or install anything; '
                          'View release opens the page in your browser.',
                link: InfoLink(
                  prompt: 'See what changed in each version?',
                  label: 'All releases on GitHub',
                  onTap: (_) => _openReleases(),
                ),
              ),
            ),
            subtitle: Text(
              _installsInApp
                  ? 'Lists newer releases on GitHub'
                  : 'Compares with the latest GitHub release',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            trailing: _checking
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.chevron_right),
            onTap: _checking ? null : _checkForUpdates,
          ),
          if (_installsInApp)
            Builder(
              builder: (context) {
                final settings = context.watch<SettingsProvider>();
                return _TipSwitchTile(
                  icon: Icons.update,
                  label: 'Check for updates on launch',
                  tip:
                      'Once a day, on opening, the app asks GitHub for newer '
                      'releases and shows a card on the Overview when it '
                      'finds one. It never downloads without your tap.',
                  subtitle: 'Once a day, on any network',
                  value: settings.updateOnLaunch,
                  onChanged: settings.setUpdateOnLaunch,
                );
              },
            ),
        ],
      ),
    );
  }
}
