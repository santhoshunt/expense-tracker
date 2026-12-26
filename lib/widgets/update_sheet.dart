import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../look/look_colors.dart';
import '../look/look_parts.dart';
import '../look/look_sheets.dart';
import '../providers/settings_provider.dart';
import '../services/update_downloader.dart';
import '../services/update_installer.dart';
import '../services/update_service.dart';
import '../utils/format.dart';
import 'link_pill.dart';
import 'undo_snackbar.dart';

/// The app's own package, named in the sheet's list of checks.
const kAppPackage = 'com.fabletest.expense_tracker';

/// A version written one way everywhere on the sheet: "v1.38.0", whether it
/// came as a release tag ("v1.38.0") or as the installed version ("1.38.0").
String versionLabel(String version) {
  final v = version.trim();
  return v.startsWith('v') || v.startsWith('V') ? 'v${v.substring(1)}' : 'v$v';
}

/// Lets the user pick one of [updates] and install it: the exact download
/// URL and the checks made before installing are on screen before the tap.
/// Nothing downloads or installs until Download & install.
Future<void> showUpdateSheet(
  BuildContext context,
  UpdateList updates, {
  UpdateInstaller? installer,
  UpdateDownloader? downloader,
}) {
  Widget sheet(BuildContext _) => UpdateSheet(
    updates: updates,
    installer: installer ?? ChannelUpdateInstaller.instance,
    downloader: downloader ?? UpdateDownloader(),
  );
  // The new look's is a page.
  if (isNewLook(context)) {
    return Navigator.of(context).push<void>(MaterialPageRoute(builder: sheet));
  }
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: sheet,
  );
}

/// What the app looks at before it installs a downloaded version.
const _checks = [
  'It is this app ($kAppPackage)',
  "It is signed with this app's key",
  'It is newer than the installed version',
];

/// A version's notes as lines of the new look's page.
List<Widget> _lookNotes(List<String> lines) => [
  if (lines.isEmpty) const LookNote('This version came with no notes.'),
  for (final line in lines)
    Builder(
      builder: (context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 7),
        child: LinkifiedText(
          line,
          style: TextStyle(fontSize: 16, color: LookColors.of(context).ink),
        ),
      ),
    ),
];

/// The download in the page's dock: how much is here, and the same share of
/// a bar. With no [total], the checking and installing after it.
class _LookProgress extends StatelessWidget {
  final int received;
  final int? total;

  const _LookProgress({this.received = 0, this.total});

  @override
  Widget build(BuildContext context) {
    final total = this.total;
    final mb = _UpdateSheetState._mb;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 6,
      children: [
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: AlignmentDirectional.centerStart,
          child: Text(
            total == null
                ? 'Checking and installing'
                : '${mb(received)} of ${mb(total)} MB',
            maxLines: 1,
            semanticsLabel: total == null
                ? null
                : 'Downloading ${mb(received)} of ${mb(total)} MB',
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w500,
              color: LookColors.of(context).ink,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ),
        LinearProgressIndicator(
          minHeight: 8,
          borderRadius: BorderRadius.circular(4),
          value: total == null || total == 0 ? null : received / total,
        ),
      ],
    );
  }
}

/// Where a version comes from and what is looked at before it installs.
class _LookChecks extends StatelessWidget {
  final ReleaseOption option;

  const _LookChecks({required this.option});

  @override
  Widget build(BuildContext context) {
    final look = LookColors.of(context);
    final words = TextStyle(fontSize: 16, color: look.ink);
    return LookPage(
      title: 'How it is checked',
      body: ListView(
        padding: const EdgeInsets.only(bottom: 24),
        children: [
          LookSection(
            title: 'Before installing, the app checks',
            children: [
              for (final check in _checks)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 7),
                  child: Row(
                    spacing: 10,
                    children: [
                      Icon(Icons.check, size: 20, color: look.mute),
                      Expanded(child: Text(check, style: words)),
                    ],
                  ),
                ),
            ],
          ),
          LookSection(
            title: 'Downloads from',
            children: [
              SelectableText(option.downloadUrl, style: words),
              const LookNote(
                "then GitHub's file storage "
                '(release-assets.githubusercontent.com)',
              ),
              // The page, not the APK: a browser download skips the checks.
              LookLine(
                title: 'Release page',
                sub: 'On GitHub, in the browser',
                opens: true,
                onTap: () => openWebLink(context, option.pageUrl),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// What the installed version [tag] brought, read from GitHub when opened,
/// and the switch an update from inside the app may have left on.
Future<void> showWhatsNew(
  BuildContext context,
  String tag, {
  UpdateService? service,
  UpdateInstaller? installer,
}) {
  Widget notes(BuildContext _) => _WhatsNew(
    tag: tag,
    service: service ?? UpdateService(),
    installer: installer ?? ChannelUpdateInstaller.instance,
  );
  if (isNewLook(context)) {
    return Navigator.of(context).push<void>(MaterialPageRoute(builder: notes));
  }
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: notes,
  );
}

class _WhatsNew extends StatefulWidget {
  final String tag;
  final UpdateService service;
  final UpdateInstaller installer;

  const _WhatsNew({
    required this.tag,
    required this.service,
    required this.installer,
  });

  @override
  State<_WhatsNew> createState() => _WhatsNewState();
}

class _WhatsNewState extends State<_WhatsNew> {
  late final Future<String?> _notes = widget.service.notesOf(widget.tag);

  /// Said on Classic's sheet: a toast would draw under it.
  bool _linkFailed = false;

  static const _switchOff =
      'You can turn off Install unknown apps for Expense Tracker again.';

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: _notes,
    builder: (context, got) {
      final waiting = got.connectionState != ConnectionState.done;
      final lines = UpdateService.noteLines(got.data ?? '');
      final failed = !waiting && got.data == null;
      final page = '${UpdateService.releasesPageUrl}/tag/${widget.tag}';
      if (watchNewLook(context)) {
        return LookPage(
          title: "What's new",
          body: ListView(
            padding: const EdgeInsets.only(bottom: 24),
            children: [
              LookFigure(
                art: LookArt.system,
                figure: versionLabel(widget.tag),
                sub: 'You have it',
              ),
              LookSection(
                children: waiting
                    ? const [LinearProgressIndicator()]
                    : failed
                    ? const [LookNote("Couldn't load the notes.")]
                    : _lookNotes(lines),
              ),
              LookSection(
                children: [
                  LookLine(
                    title: 'Release page',
                    sub: 'On GitHub, in the browser',
                    opens: true,
                    onTap: () => openWebLink(context, page),
                  ),
                  LookLine(
                    title: 'Install unknown apps',
                    sub: _switchOff,
                    opens: true,
                    onTap: widget.installer.openInstallSettings,
                  ),
                ],
              ),
            ],
          ),
        );
      }
      final theme = Theme.of(context);
      final muted = theme.textTheme.bodyMedium?.copyWith(
        color: theme.colorScheme.onSurfaceVariant,
      );
      return SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              "What's new in ${versionLabel(widget.tag)}",
              style: theme.textTheme.titleLarge,
            ),
            const SizedBox(height: 12),
            if (waiting)
              const LinearProgressIndicator()
            else if (failed)
              Text("Couldn't load the notes.", style: muted)
            else if (lines.isEmpty)
              Text('This version came with no notes.', style: muted),
            for (final line in lines)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: LinkifiedText(
                  '• $line',
                  style: theme.textTheme.bodyMedium,
                  onLinkFail: () => setState(() => _linkFailed = true),
                ),
              ),
            const SizedBox(height: 12),
            Align(
              alignment: Alignment.centerLeft,
              child: LinkPill(
                label: 'Release page',
                external: true,
                onTap: () => openWebLink(
                  context,
                  page,
                  onFail: () {
                    if (mounted) setState(() => _linkFailed = true);
                  },
                ),
              ),
            ),
            if (_linkFailed) Text("Couldn't open the link.", style: muted),
            const Divider(height: 24),
            Text(_switchOff, style: muted),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                onPressed: widget.installer.openInstallSettings,
                child: const Text('Settings'),
              ),
            ),
          ],
        ),
      );
    },
  );
}

enum _Step { choose, needsPermission, downloading, installing }

class UpdateSheet extends StatefulWidget {
  final UpdateList updates;
  final UpdateInstaller installer;
  final UpdateDownloader downloader;

  const UpdateSheet({
    super.key,
    required this.updates,
    required this.installer,
    required this.downloader,
  });

  @override
  State<UpdateSheet> createState() => _UpdateSheetState();
}

class _UpdateSheetState extends State<UpdateSheet> with WidgetsBindingObserver {
  late ReleaseOption _picked = widget.updates.newer.first;

  /// The newest release's notes start open: they are what the update is.
  late final Set<String> _notesOpen = {widget.updates.newer.first.tag};
  _Step _step = _Step.choose;
  int _received = 0;
  DownloadCancel? _cancel;

  /// True from the tap until the download has started: a second tap in
  /// that window must not start a second download.
  bool _starting = false;

  /// The running (or winding-down cancelled) attempt; a new one waits for
  /// it, so two attempts never share the updates folder.
  Future<void>? _attempt;

  /// Completes when the app is back in front; see [_whenResumed].
  Completer<void>? _resumed;

  /// A link on the sheet failed to open. Said on the sheet itself: the
  /// app-level toast would draw under it. A later link that opens takes
  /// the line back.
  bool _linkFailed = false;

  /// The last download's failure, said on the sheet; Retry starts again.
  String? _failed;

  void _onLinkFail() {
    if (mounted) setState(() => _linkFailed = true);
  }

  void _onLinkOpened() {
    if (mounted && _linkFailed) setState(() => _linkFailed = false);
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _cancel?.cancel();
    // A download waiting for the app to come back would otherwise wait for
    // good, and its file would never be cleared.
    _resumed?.complete();
    _resumed = null;
    _scroll.dispose();
    super.dispose();
  }

  /// Whether Android lets this app install. A check that fails counts as
  /// no, as in [ChannelUpdateInstaller.canInstall]: the sheet then explains
  /// the switch, and its Back button still works.
  Future<bool> _canInstall() =>
      widget.installer.canInstall().catchError((Object _) => false);

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    final resumed = _resumed;
    _resumed = null;
    resumed?.complete();
    // Back from the system settings page: if the switch is now on, the
    // user is returned to the list to tap Download & install again.
    if (_step != _Step.needsPermission) return;
    _canInstall().then((ok) {
      if (ok && mounted) setState(() => _step = _Step.choose);
    });
  }

  /// Android shows its confirm screen only for an app in front, so an
  /// install finished downloading in the background waits for the return.
  Future<void> _whenResumed() async {
    final state = WidgetsBinding.instance.lifecycleState;
    if (state == null || state == AppLifecycleState.resumed) return;
    await (_resumed ??= Completer<void>()).future;
  }

  /// The new look's page, which can stand scrolled down its notes.
  final _scroll = ScrollController();

  /// Shows what the page has just put at its top: a refusal, a failure or
  /// the permission step.
  void _toTop() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (!mounted || !_scroll.hasClients || _scroll.offset == 0) return;
    if (MediaQuery.disableAnimationsOf(context)) {
      _scroll.jumpTo(0);
    } else {
      _scroll.animateTo(
        0,
        duration: const Duration(milliseconds: 250),
        curve: Curves.easeOut,
      );
    }
  });

  static String _mb(int bytes) => (bytes / (1024 * 1024)).toStringAsFixed(1);

  Future<void> _start() async {
    // A second tap can land before the rebuild hides the button.
    if (_starting || _step != _Step.choose) return;
    _starting = true;
    try {
      await _attempt;
      if (!await _canInstall()) {
        if (mounted) setState(() => _step = _Step.needsPermission);
        _toTop();
        return;
      }
      if (!mounted) return;
      setState(() {
        _step = _Step.downloading;
        _received = 0;
        _failed = null;
      });
    } finally {
      _starting = false;
    }
    final run = _attempt = _run(_picked, _cancel = DownloadCancel());
    await run;
    if (identical(_attempt, run)) _attempt = null;
  }

  Future<void> _run(ReleaseOption option, DownloadCancel cancel) async {
    final messenger = ScaffoldMessenger.of(context);
    final settings = context.read<SettingsProvider>();
    // The sheet's own route, so the end closes it and not a page pushed
    // over it meanwhile (withBusySpinner's shape).
    final navigator = Navigator.of(context);
    final route = ModalRoute.of(context);
    String? problem;
    String? failed;
    var keep = false;
    try {
      final apk = await widget.downloader.download(
        option,
        cancel: cancel,
        onProgress: (received, _) {
          if (mounted && !cancel.cancelled) {
            setState(() => _received = received);
          }
        },
      );
      if (cancel.cancelled || !mounted) return;
      setState(() => _step = _Step.installing);
      _toTop();
      await _whenResumed();
      if (cancel.cancelled || !mounted) return;
      await settings.setUpdateInstallingTag(option.tag);
      problem = await widget.installer.install(apk);
      if (problem != null) await settings.setUpdateInstallingTag(null);
    } on UpdateDownloadException catch (e) {
      if (cancel.cancelled) return;
      failed = e.message;
      keep = e.resumable;
    } finally {
      // The install session holds its own copy once committed. A dropped
      // download keeps its partial file, so Retry resumes it; the next
      // launch sweeps it otherwise.
      if (!keep) await widget.downloader.cleanup();
    }
    if (failed != null) {
      if (mounted) {
        setState(() {
          _step = _Step.choose;
          _failed = failed;
        });
        _toTop();
      }
      return;
    }
    // A failed download stays on the sheet with Retry. Past it, null: the
    // install is under way (success closes the app) or the system stopped
    // reporting; either way the sheet has nothing left.
    if (mounted && route != null) {
      if (route.isCurrent) {
        navigator.pop();
      } else if (route.isActive) {
        navigator.removeRoute(route);
      }
    }
    if (problem == null) return;
    showAppToastOn(
      messenger,
      problem,
      tone: AppToastTone.error,
      actionLabel: 'Release page',
      onAction: () => launchUrl(
        Uri.parse(option.pageUrl),
        mode: LaunchMode.externalApplication,
      ),
      duration: const Duration(seconds: 8),
    );
  }

  void _cancelDownload() {
    _cancel?.cancel();
    setState(() => _step = _Step.choose);
  }

  void _pick(String tag) => setState(() {
    _picked = widget.updates.newer.firstWhere((o) => o.tag == tag);
    _failed = null;
  });

  void _toggleNotes(String tag) => setState(() {
    if (!_notesOpen.remove(tag)) _notesOpen.add(tag);
  });

  /// The new look's page: the version, what is new in it, and the step's
  /// buttons at the bottom. The rest is one tap away.
  Widget _look(BuildContext context, {required bool busy}) {
    final others = [
      for (final o in widget.updates.newer)
        if (o.tag != _picked.tag) o,
    ];
    return LookPage(
      title: 'Update',
      dock: switch (_step) {
        _Step.choose => [
          LookButton(
            _failed == null ? 'Update' : 'Retry',
            main: true,
            onTap: _start,
          ),
        ],
        _Step.needsPermission => [
          LookButton('Back', onTap: () => setState(() => _step = _Step.choose)),
          LookButton(
            'Open settings',
            main: true,
            onTap: widget.installer.openInstallSettings,
          ),
        ],
        _Step.downloading => [
          _LookProgress(received: _received, total: _picked.sizeBytes),
          LookButton('Cancel', onTap: _cancelDownload),
        ],
        _Step.installing => const [_LookProgress()],
      },
      body: ListView(
        controller: _scroll,
        padding: const EdgeInsets.only(bottom: 24),
        children: [
          // Above the version: [_toTop] brings it into view.
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: kLookSide),
            child: switch (_step) {
              _Step.choose when _failed != null => LookNotice(
                title: '',
                text: _failed!,
              ),
              _Step.needsPermission => const LookNotice(
                title: 'Android needs your OK first',
                text:
                    'Turn on "Allow from this source" for Expense Tracker, '
                    'then come back here. You can turn it off again after '
                    'updating.',
              ),
              _Step.installing => const LookNotice(
                title: '',
                text:
                    'The app closes when it is done; open it again to finish.',
                warn: false,
              ),
              _ => const SizedBox.shrink(),
            },
          ),
          LookFigure(
            art: LookArt.system,
            figure: versionLabel(_picked.tag),
            sub:
                'You have ${versionLabel(widget.updates.currentVersion)}. '
                '${_facts(_picked)}',
          ),
          LookSection(
            title: "What's new",
            children: _lookNotes(UpdateService.noteLines(_picked.notes)),
          ),
          LookSection(
            children: [
              LookLine(
                title: 'How it is checked',
                sub: "From GitHub, signed with this app's key",
                opens: true,
                onTap: () => openLookPage(
                  context,
                  'update-checks',
                  (_) => _LookChecks(option: _picked),
                ),
              ),
              if (others.isNotEmpty)
                LookLine(
                  title: 'Other versions',
                  sub: busy
                      ? 'After this download'
                      : others.map((o) => versionLabel(o.tag)).join(', '),
                  opens: true,
                  onTap: busy ? null : () => _pickOther(others),
                ),
            ],
          ),
        ],
      ),
    );
  }

  /// The other newer versions on a page of their own; a tap brings one back
  /// as the version to update to.
  Future<void> _pickOther(List<ReleaseOption> others) async {
    final tag = await Navigator.of(context).push<String>(
      MaterialPageRoute(
        builder: (page) => LookPage(
          title: 'Other versions',
          body: ListView(
            padding: const EdgeInsets.fromLTRB(kLookSide, 0, kLookSide, 24),
            children: [
              for (final o in others)
                LookLine(
                  title: versionLabel(o.tag),
                  sub: _facts(o),
                  onTap: () => Navigator.pop(page, o.tag),
                ),
            ],
          ),
        ),
      ),
    );
    // Also while it waits for Android's switch; not once a download runs.
    if (tag != null &&
        mounted &&
        _step != _Step.downloading &&
        _step != _Step.installing) {
      _pick(tag);
    }
  }

  static String _facts(ReleaseOption o) => [
    '${(o.sizeBytes / (1024 * 1024)).round()} MB',
    if (o.publishedAt case final at?)
      at.year == DateTime.now().year ? dayMonthFormat.format(at) : fmtDate(at),
  ].join(', ');

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final muted = theme.textTheme.bodySmall?.copyWith(
      color: scheme.onSurfaceVariant,
    );
    final busy = _step == _Step.downloading || _step == _Step.installing;
    final newer = widget.updates.newer;
    if (watchNewLook(context)) return _look(context, busy: busy);
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  // Nothing to choose between when one version is offered.
                  newer.length == 1
                      ? 'Update to ${versionLabel(newer.first.tag)}'
                      : 'Choose a version',
                  style: theme.textTheme.titleLarge,
                ),
              ),
              Text(
                'On ${versionLabel(widget.updates.currentVersion)}',
                style: muted,
              ),
            ],
          ),
          const SizedBox(height: 8),
          RadioGroup<String>(
            groupValue: _picked.tag,
            onChanged: (tag) {
              if (!busy && tag != null) _pick(tag);
            },
            child: Column(
              children: [
                for (final o in widget.updates.newer) _versionTile(o, muted),
              ],
            ),
          ),
          const Divider(height: 24),
          Text('Downloads from', style: theme.textTheme.titleSmall),
          const SizedBox(height: 4),
          SelectableText(_picked.downloadUrl, style: theme.textTheme.bodySmall),
          const SizedBox(height: 2),
          Text(
            "then GitHub's file storage "
            '(release-assets.githubusercontent.com)',
            style: muted,
          ),
          const SizedBox(height: 8),
          // The page, not the APK: a browser download skips the checks below.
          Align(
            alignment: Alignment.centerLeft,
            child: LinkPill(
              label: 'Release page',
              external: true,
              onTap: () => openWebLink(
                context,
                _picked.pageUrl,
                onFail: _onLinkFail,
                onOpened: _onLinkOpened,
              ),
            ),
          ),
          if (_linkFailed) ...[
            const SizedBox(height: 4),
            Text(
              "Couldn't open the link.",
              style: theme.textTheme.bodySmall?.copyWith(color: scheme.error),
            ),
          ],
          const SizedBox(height: 12),
          Text(
            'Before installing, the app checks',
            style: theme.textTheme.titleSmall,
          ),
          const SizedBox(height: 4),
          for (final check in _checks)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Row(
                children: [
                  Icon(
                    Icons.verified_user_outlined,
                    size: 16,
                    color: muted?.color,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(check, style: theme.textTheme.bodySmall),
                  ),
                ],
              ),
            ),
          const SizedBox(height: 16),
          ..._stepBody(theme, muted),
        ],
      ),
    );
  }

  Widget _versionTile(ReleaseOption o, TextStyle? muted) {
    final date = o.publishedAt == null ? null : fmtDate(o.publishedAt!);
    final open = _notesOpen.contains(o.tag);
    // One version: nothing to choose, so no radio button.
    final only = widget.updates.newer.length == 1;
    final notesButton = o.notes.isEmpty
        ? null
        : IconButton(
            tooltip: open ? 'Hide notes' : 'Show notes',
            icon: Icon(open ? Icons.expand_less : Icons.expand_more),
            onPressed: () => _toggleNotes(o.tag),
          );
    final title = Text(versionLabel(o.tag));
    final subtitle = Text([?date, '${_mb(o.sizeBytes)} MB'].join(' · '));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (only)
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: title,
            subtitle: subtitle,
            trailing: notesButton,
          )
        else
          RadioListTile<String>(
            value: o.tag,
            contentPadding: EdgeInsets.zero,
            title: title,
            subtitle: subtitle,
            secondary: notesButton,
          ),
        if (open)
          Padding(
            // Lined up with the version label: the radio and its gap take
            // 56dp; with no radio the label starts at the edge.
            padding: EdgeInsets.fromLTRB(only ? 0 : 56, 0, 8, 8),
            child: LinkifiedText(
              o.notes,
              style: muted,
              onLinkFail: _onLinkFail,
              onLinkOpened: _onLinkOpened,
            ),
          ),
      ],
    );
  }

  List<Widget> _stepBody(ThemeData theme, TextStyle? muted) {
    switch (_step) {
      case _Step.choose:
        return [
          if (_failed != null) ...[
            Row(
              children: [
                Icon(
                  Icons.error_outline,
                  size: 18,
                  color: theme.colorScheme.error,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(_failed!, style: theme.textTheme.bodyMedium),
                ),
              ],
            ),
            const SizedBox(height: 12),
          ],
          // Stacks the buttons, right-aligned, when one row cannot hold
          // them (320dp at 2x text).
          OverflowBar(
            alignment: MainAxisAlignment.end,
            overflowAlignment: OverflowBarAlignment.end,
            spacing: 8,
            overflowSpacing: 8,
            children: [
              TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('Cancel'),
              ),
              FilledButton.icon(
                onPressed: _start,
                icon: Icon(
                  _failed == null ? Icons.system_update_alt : Icons.refresh,
                ),
                label: Text(_failed == null ? 'Download & install' : 'Retry'),
              ),
            ],
          ),
        ];
      case _Step.needsPermission:
        return [
          Text(
            'Android needs your OK first. Turn on "Allow from this source" '
            'for Expense Tracker, then come back here. You can turn it off '
            'again after updating.',
            style: theme.textTheme.bodyMedium,
          ),
          const SizedBox(height: 12),
          OverflowBar(
            alignment: MainAxisAlignment.end,
            overflowAlignment: OverflowBarAlignment.end,
            spacing: 8,
            overflowSpacing: 8,
            children: [
              TextButton(
                onPressed: () => setState(() => _step = _Step.choose),
                child: const Text('Back'),
              ),
              FilledButton(
                onPressed: widget.installer.openInstallSettings,
                child: const Text('Open settings'),
              ),
            ],
          ),
        ];
      case _Step.downloading:
        final total = _picked.sizeBytes;
        return [
          LinearProgressIndicator(value: total == 0 ? null : _received / total),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: Text(
                  'Downloading ${_mb(_received)} of ${_mb(total)} MB',
                  style: muted,
                ),
              ),
              TextButton(
                onPressed: _cancelDownload,
                child: const Text('Cancel'),
              ),
            ],
          ),
        ];
      case _Step.installing:
        return [
          const LinearProgressIndicator(),
          const SizedBox(height: 8),
          Text(
            'Checking and installing. The app closes when it is done; open '
            'it again to finish.',
            style: muted,
          ),
        ];
    }
  }
}
