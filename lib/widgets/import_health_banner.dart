import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../look/look_colors.dart';
import '../look/look_parts.dart';
import '../look/look_sheets.dart';
import '../models/transaction.dart';
import '../providers/finance_provider.dart';
import '../screens/app_nav.dart';
import '../screens/classifiers_screen.dart' show openTestMessage;
import '../services/import_health.dart';
import '../services/sms_parser.dart';
import '../services/sms_source.dart';
import '../utils/format.dart';
import '../utils/money_colors.dart';
import 'undo_snackbar.dart';

/// The Overview's "bank alerts stopped importing" card: a bank whose alerts
/// look like transactions but cannot be read, or one that alerted regularly
/// and went quiet. Dismiss hides it until a newer problem; See alerts lists
/// the unread texts so one can be checked or sent for a parser fix.
class ImportHealthBanner extends StatefulWidget {
  const ImportHealthBanner({super.key});

  /// Whether the mounted card shows a warning, for a NoticeStack to count.
  /// Its warnings load asynchronously, so the card reports them here after
  /// each build rather than being asked.
  static final ValueNotifier<bool> showing = ValueNotifier(false);

  @override
  State<ImportHealthBanner> createState() => _ImportHealthBannerState();
}

class _ImportHealthBannerState extends State<ImportHealthBanner>
    with WidgetsBindingObserver {
  ImportHealthState _health = ImportHealthState.empty;
  DateTime? _lastScan;
  Object? _rev;
  List<BankSilence> _silent = const [];
  DateTime? _silentFor;
  Object? _silentRev;

  /// Whether the app went to the background since the last resume.
  bool _away = false;

  @override
  void initState() {
    super.initState();
    // An import that added no rows (every alert unreadable, say) does not
    // change the ledger, so it signals here instead.
    importHealthChanged.addListener(_onChanged);
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    importHealthChanged.removeListener(_onChanged);
    WidgetsBinding.instance.removeObserver(this);
    // Gone with the card: it no longer counts.
    _report(false);
    super.dispose();
  }

  void _onChanged() => unawaited(_reload(fromStorage: true));

  /// Back from the background: the headless import may have written the
  /// record and the scan marker from its own isolate, which only a read
  /// from storage sees. Not on every resume: the notification shade passes
  /// through inactive and back without leaving the app.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused) {
      _away = true;
    } else if (state == AppLifecycleState.resumed && _away) {
      _away = false;
      unawaited(_reload(fromStorage: true));
    }
  }

  /// Mounted cards that currently show a warning: the notice is up while
  /// any does, so a card going never clears one that is mounting.
  static int _showingCards = 0;

  /// Whether this card counts in [_showingCards].
  bool _reported = false;

  void _report(bool value) {
    if (_reported == value) return;
    _reported = value;
    _showingCards += value ? 1 : -1;
    _publish();
  }

  /// After the frame: a listener setting state mid-build would throw.
  static void _publish() => WidgetsBinding.instance.addPostFrameCallback(
    (_) => ImportHealthBanner.showing.value = _showingCards > 0,
  );

  /// Read [fromStorage] on mount, on [importHealthChanged] and on a return
  /// from the background; on a ledger change from the cached prefs. Delete
  /// all data removes the record with no signal, so a ledger change still
  /// reads it, but without re-reading every stored key.
  Future<void> _reload({bool fromStorage = false}) async {
    final (health, lastScan) = await loadImportHealth(fromStorage: fromStorage);
    if (!mounted) return;
    setState(() {
      _health = health;
      _lastScan = lastScan;
    });
  }

  Future<void> _dismiss(List<ImportWarning> warnings) async {
    final now = DateTime.now();
    for (final w in warnings) {
      await ImportHealth.dismiss(w.bank, now);
    }
    await _reload();
  }

  @override
  Widget build(BuildContext context) {
    final finance = context.watch<FinanceProvider>();
    final now = DateTime.now();
    if (!identical(_rev, finance.revision)) {
      // From storage only on the first build, the mount.
      final mount = _rev == null;
      _rev = finance.revision;
      _silentFor = null;
      unawaited(_reload(fromStorage: mount));
    }
    // Worked out again when the ledger or the last scan moves.
    if (_silentFor != _lastScan || _silentRev != _rev) {
      _silentFor = _lastScan;
      _silentRev = _rev;
      _silent = detectSilentBanks(
        // Walked once, without copying the ledger into a new list.
        finance.transactions.followedBy(finance.pendingTransactions),
        now,
        scannedUntil: _lastScan,
      );
    }
    final all = buildImportWarnings(_health, _silent, now);
    _report(all.isNotEmpty);
    if (all.isEmpty) return const SizedBox.shrink();
    final unknown = [
      for (final w in all)
        if (w.kind == ImportWarningKind.unknownSender) w,
    ];
    final warnings = [
      for (final w in all)
        if (w.kind != ImportWarningKind.unknownSender) w,
    ];
    if (unknown.isNotEmpty) {
      return Column(
        children: [
          for (final w in unknown) _UnknownSenderCard(warning: w),
          if (warnings.isNotEmpty) _warningCard(context, warnings),
        ],
      );
    }
    return _warningCard(context, warnings);
  }

  /// The card for unreadable alerts and silent banks, [warnings] most
  /// urgent first.
  Widget _warningCard(BuildContext context, List<ImportWarning> warnings) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final first = warnings.first;
    final one = first.count == 1;
    final title = importWarningTitle(first);
    final detail = first.kind != ImportWarningKind.unreadable
        ? 'It usually sends one every ${first.usualGapDays} '
              '${first.usualGapDays == 1 ? 'day' : 'days'}. Check SMS '
              'permission and notification access, or dismiss this if the '
              'account is closed.'
        : first.droppedButDone
        ? (one
              ? 'It states a completed payment, but the app skipped it. Add '
                    'it by hand until the app can read it.'
              : 'They state completed payments, but the app skipped them. '
                    'Add them by hand until the app can read them.')
        : (one
              ? 'Its format may have changed. It is not imported until the '
                    'app can read it.'
              : 'Their format may have changed. They are not imported until '
                    'the app can read them.');
    final more = warnings.length - 1;
    if (watchNewLook(context)) {
      return LookNotice(
        title: title,
        text: more > 0
            ? '$detail And $more more ${more == 1 ? 'bank' : 'banks'}.'
            : detail,
        buttons: [
          LookButton(
            'See alerts',
            main: true,
            onTap: () => showImportHealthSheet(context, warnings),
          ),
          LookButton(
            'Dismiss',
            onTap: () {
              // The card goes, and what is under it moves up.
              holdTaps(Navigator.of(context));
              _dismiss(warnings);
            },
          ),
        ],
      );
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    Icons.report_problem_outlined,
                    size: 20,
                    color: scheme.error,
                  ),
                  const SizedBox(width: 8),
                  Expanded(child: Text(title, style: text.titleMedium)),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                more > 0
                    ? '$detail And $more more '
                          '${more == 1 ? 'bank' : 'banks'}.'
                    : detail,
                style: text.bodyMedium?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton(
                    onPressed: () => showImportHealthSheet(context, warnings),
                    child: const Text('See alerts'),
                  ),
                  OutlinedButton(
                    onPressed: () => _dismiss(warnings),
                    child: const Text('Dismiss'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The import record, and how far the inbox was read: what the warnings are
/// built from, for the banner and the money map's review tile.
Future<(ImportHealthState, DateTime?)> loadImportHealth({
  bool fromStorage = false,
}) async {
  final health = await ImportHealth.load(fromStorage: fromStorage);
  final lastScan = await ImportHealth.lastScan();
  // With Read SMS revoked the marker stops, and silence measured to it
  // would never grow: that is the case the warning's advice names, so
  // count to today instead.
  return (
    health,
    lastScan == null || await _smsReadable() ? lastScan : DateTime.now(),
  );
}

Future<bool> _smsReadable() async {
  final source = SmsSource();
  if (!source.isSupported) return true;
  try {
    return await source.hasPermission();
  } catch (_) {
    // No platform answer (tests, a plugin hiccup): assume nothing changed.
    return true;
  }
}

/// A warning in one line: its card's heading.
String importWarningTitle(ImportWarning w) => switch (w.kind) {
  ImportWarningKind.unreadable =>
    '${w.count} ${bankLabel(w.bank)} ${w.count == 1 ? 'alert' : 'alerts'} in '
        '$kUnreadWindowDays days could not be read',
  ImportWarningKind.silent =>
    'No ${bankLabel(w.bank)} alerts since ${fmtDate(w.since)}',
  ImportWarningKind.unknownSender => 'New bank sender: ${w.bank}',
};

/// Readable bank alerts skipped because the app does not know their DLT
/// sender: each payment (date, account, amount), then Import from it, which
/// scans again from the first one, or Not a bank, never asked again.
class _UnknownSenderCard extends StatelessWidget {
  final ImportWarning warning;
  const _UnknownSenderCard({required this.warning});

  @override
  Widget build(BuildContext context) {
    final finance = context.read<FinanceProvider>();
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final code = warning.bank;
    final rows = <ParsedTxn>[
      for (final s
          in (warning.health?.samples ?? const <UnreadSample>[]).reversed)
        ?SmsTxnParser.skippedAlert(
          s.sender,
          s.body,
          s.at,
          ignorePhrases: finance.ignorePhrases,
          spamSignals: finance.spamSignals,
        ),
    ];
    final one = warning.count == 1;
    final unlisted = warning.count - rows.length;
    void import() {
      // The parser's list changes before the save lands, so the scan below
      // already imports from it. With the record full, its oldest alerts
      // were dropped: scan all the record keeps.
      unawaited(finance.chooseSender(code, bank: true));
      AppNav.instance.importSmsSince(
        context,
        warning.count >= kMaxUnreadTimes
            ? DateTime.now().subtract(const Duration(days: kSilenceGiveUpDays))
            : warning.since,
      );
    }

    void refuse() {
      unawaited(finance.chooseSender(code, bank: false));
      showUndoSnackBar(
        context,
        '$code won\'t be suggested again',
        () => finance.clearSenderChoice(code),
        icon: Icons.block,
        tone: AppToastTone.removal,
      );
    }

    final why = one
        ? 'This payment was skipped because the app doesn\'t '
              'know this sender.'
        : 'These payments were skipped because the app doesn\'t '
              'know this sender.';
    String facts(ParsedTxn t, String dot) =>
        // With its time: two on one day otherwise differ only by amount.
        '${fmtDateCompact(t.date)}$dot${t.isCard ? 'Card' : 'A/c'} '
        '••${t.acctKey!.split(':').last}';
    String amount(ParsedTxn t) =>
        '${t.type == TxType.income ? '+' : '−'}${fmtMoney(t.amount)}';
    if (watchNewLook(context)) {
      return LookNotice(
        title: importWarningTitle(warning),
        text: why,
        warn: false,
        buttons: [
          LookButton('Import from $code', main: true, onTap: import),
          LookButton(
            'Not a bank',
            onTap: () {
              // The card goes, and what is under it moves up.
              holdTaps(Navigator.of(context));
              refuse();
            },
          ),
        ],
        children: [
          for (final t in rows)
            LookMoneyLine(
              title: facts(t, ', '),
              figure: amount(t),
              figureColor: moneyColor(context, type: t.type),
            ),
          if (unlisted > 0)
            LookNote('$unlisted more since ${fmtDate(warning.since)}.'),
        ],
      );
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    Icons.account_balance_outlined,
                    size: 20,
                    color: scheme.primary,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      importWarningTitle(warning),
                      style: text.titleMedium,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                why,
                style: text.bodyMedium?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 8),
              for (final t in rows)
                Container(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  decoration: BoxDecoration(
                    border: Border(
                      top: BorderSide(color: scheme.outlineVariant),
                    ),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          facts(t, ' · '),
                          style: text.bodyMedium?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                      Text(
                        amount(t),
                        style: text.bodyMedium?.copyWith(
                          color: moneyColor(context, type: t.type),
                        ),
                      ),
                    ],
                  ),
                ),
              if (unlisted > 0)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    '$unlisted more since ${fmtDate(warning.since)}.',
                    style: text.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton(
                    onPressed: import,
                    child: Text('Import from $code'),
                  ),
                  TextButton(
                    onPressed: refuse,
                    child: const Text('Not a bank'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Why a bank is listed: what could not be read, or how long it is quiet.
String _reason(ImportWarning w, String Function(String) say) =>
    w.kind == ImportWarningKind.unreadable
    ? say(
        w.count == 1
            ? 'An alert on ${fmtDate(w.since)} looked like a '
                  'transaction but could not be read.'
            : '${w.count} alerts since ${fmtDate(w.since)} '
                  'looked like transactions but could not be '
                  'read.',
      )
    : 'Last alert read on ${fmtDate(w.since)}; it usually '
          'sends one every ${w.usualGapDays} '
          '${w.usualGapDays == 1 ? 'day' : 'days'}.';

/// The new look's page of [showImportHealthSheet]: each text can also be
/// tested, which says why it was not read.
class _NotImportingPage extends StatefulWidget {
  final List<ImportWarning> warnings;

  const _NotImportingPage(this.warnings);

  @override
  State<_NotImportingPage> createState() => _NotImportingPageState();
}

class _NotImportingPageState extends State<_NotImportingPage> {
  /// Said on the button itself, not in a toast.
  final _copied = <UnreadSample>{};

  Future<void> _copy(UnreadSample s) async {
    await Clipboard.setData(ClipboardData(text: s.body));
    if (mounted) setState(() => _copied.add(s));
  }

  @override
  Widget build(BuildContext context) => LookPage(
    title: 'Not importing',
    body: ListView(
      padding: const EdgeInsets.only(bottom: 24),
      children: [
        for (final w in widget.warnings)
          LookSection(
            title: bankLabel(w.bank),
            children: [
              LookNote(_reason(w, payWords(context))),
              if (w.kind == ImportWarningKind.unreadable)
                for (final s
                    in (w.health?.samples ?? const <UnreadSample>[]).reversed)
                  LookNotice(
                    title: '',
                    warn: false,
                    buttons: [
                      LookButton(
                        'Test this message',
                        onTap: () => openTestMessage(
                          context,
                          sender: s.sender,
                          body: s.body,
                        ),
                      ),
                      LookButton(
                        _copied.contains(s) ? 'Copied' : 'Copy',
                        onTap: () => _copy(s),
                      ),
                    ],
                    children: [
                      Text(
                        '${s.sender}, ${fmtDateTime(s.at)}',
                        style: TextStyle(
                          fontSize: 14,
                          color: LookColors.of(context).mute,
                        ),
                      ),
                      // Tall enough to hold down, to copy a part of it.
                      ConstrainedBox(
                        constraints: const BoxConstraints(minHeight: 48),
                        child: SelectableText(s.body),
                      ),
                    ],
                  ),
            ],
          ),
      ],
    ),
  );
}

/// Each warning with its reason and, for unreadable alerts, the stored
/// sample texts, each with Copy.
Future<void> showImportHealthSheet(
  BuildContext context,
  List<ImportWarning> warnings,
) {
  if (isNewLook(context)) {
    return Navigator.of(context).push<void>(
      MaterialPageRoute(builder: (_) => _NotImportingPage(warnings)),
    );
  }
  return showModalBottomSheet<void>(
    context: context,
    useSafeArea: true,
    showDragHandle: true,
    isScrollControlled: true,
    constraints: BoxConstraints(
      maxHeight: MediaQuery.sizeOf(context).height * 0.8,
    ),
    builder: (ctx) {
      final scheme = Theme.of(ctx).colorScheme;
      final text = Theme.of(ctx).textTheme;
      // Copied samples show a tick instead of a toast, which would sit
      // under this sheet.
      final copied = <String>{};
      return StatefulBuilder(
        builder: (ctx, setState) {
          return ListView(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
            children: [
              Text('Bank alerts not importing', style: text.titleMedium),
              const SizedBox(height: 12),
              for (final w in warnings) ...[
                Text(bankLabel(w.bank), style: text.titleSmall),
                const SizedBox(height: 2),
                Text(
                  _reason(w, payWords(ctx)),
                  style: text.bodyMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 8),
                if (w.kind == ImportWarningKind.unreadable)
                  for (final s in (w.health?.samples ?? const []).reversed)
                    Builder(
                      builder: (_) {
                        final id = '${w.bank}|${s.at.millisecondsSinceEpoch}';
                        return Card(
                          margin: const EdgeInsets.only(bottom: 8),
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        '${s.sender} · '
                                        '${fmtDateTime(s.at)}',
                                        style: text.labelSmall?.copyWith(
                                          color: scheme.onSurfaceVariant,
                                        ),
                                      ),
                                      const SizedBox(height: 4),
                                      SelectableText(
                                        s.body,
                                        style: text.bodySmall,
                                      ),
                                    ],
                                  ),
                                ),
                                IconButton(
                                  tooltip: copied.contains(id)
                                      ? 'Copied'
                                      : 'Copy',
                                  icon: Icon(
                                    copied.contains(id)
                                        ? Icons.check
                                        : Icons.copy_outlined,
                                  ),
                                  onPressed: () async {
                                    await Clipboard.setData(
                                      ClipboardData(text: s.body),
                                    );
                                    setState(() => copied.add(id));
                                  },
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
                const SizedBox(height: 8),
              ],
              Text(
                'To see why one fails, paste it into Cockpit, Categories and '
                'rules, Import, Test a message.',
                style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
              ),
            ],
          );
        },
      );
    },
  );
}
