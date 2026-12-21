import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter/material.dart' show DateTimeRange;
import 'package:shared_preferences/shared_preferences.dart';

import '../providers/finance_provider.dart';
import '../providers/settings_provider.dart' show AutoImportFrequency;
import 'import_health.dart';
import 'notification_source.dart';
import 'sms_parser.dart';
import 'sms_source.dart';

class SmsImportResult {
  final int scanned;
  final int matched;
  final int imported;

  /// Dropped by a user spam rule — never imported.
  final int spamDropped;

  /// Of [imported], the rows that counted at once; the rest wait in
  /// review (the third figure FinanceProvider.addImported returns).
  final int counted;

  const SmsImportResult({
    required this.scanned,
    required this.matched,
    required this.imported,
    required this.spamDropped,
    this.counted = 0,
  });

  int get duplicates => matched - imported - spamDropped;

  /// Imported rows waiting in review.
  int get toReview => imported - counted;
}

/// Orchestrates one import run: permission → query window →
/// parse → hand off to the provider (rules, dedupe, pending state).
class SmsImportService {
  static const _lastScanKey = kSmsLastScanKey;
  static const _autoRunKey = 'sms_auto_import_last_run_millis';
  static const _backfillDays = 30;

  /// A stored scan marker further ahead of the clock than this is wrong.
  static const _markerSlack = Duration(minutes: 5);

  /// How far before the scan marker an incremental scan starts reading. The
  /// messaging app can write a message into the inbox after a scan already
  /// read a later one (a slow database write, a delivery report settling),
  /// and a scan starting at the marker would never see it. Ten minutes
  /// covers such late writes; the import recognises every message it
  /// already holds ([FinanceProvider.addImported]), so the re-read adds
  /// nothing twice.
  static const _scanOverlap = Duration(minutes: 10);

  final SmsSource source;
  final NotificationSource notifications;

  SmsImportService({SmsSource? source, NotificationSource? notifications})
    : source = source ?? SmsSource(),
      notifications = notifications ?? NotificationSource();

  bool get isSupported => source.isSupported;

  Future<void> openAppSettings() => source.openAppSettings();

  /// Forgets the incremental-scan marker so the next default run backfills.
  /// Also forgets the auto-run marker: after "Delete all data" a daily
  /// auto-import that already ran today would otherwise wait until tomorrow
  /// to re-backfill.
  Future<void> resetLastScan() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_lastScanKey);
    await prefs.remove(_autoRunKey);
  }

  /// Runs a scheduled incremental import when [frequency] says one is due.
  /// Silent by design: never prompts for permission (skips when not yet
  /// granted) and returns null when nothing was due.
  ///
  /// "Daily" fires on the first launch of each calendar day — opening the
  /// app any time after end-of-day catches up on the whole previous day.
  Future<SmsImportResult?> maybeAutoRun(
    FinanceProvider finance,
    AutoImportFrequency frequency,
  ) async {
    if (!isSupported || frequency == AutoImportFrequency.off) return null;
    if (!await source.hasPermission()) return null;

    final prefs = await SharedPreferences.getInstance();
    final last = DateTime.fromMillisecondsSinceEpoch(
      prefs.getInt(_autoRunKey) ?? 0,
    );
    final now = DateTime.now();
    final due = switch (frequency) {
      AutoImportFrequency.off => false,
      AutoImportFrequency.everyOpen || AutoImportFrequency.everySms => true,
      AutoImportFrequency.daily =>
        last.year != now.year || last.month != now.month || last.day != now.day,
      // `last.isAfter(now)`: a clock that ever jumped forward wrote a
      // future marker, and the plain difference then stays negative forever.
      AutoImportFrequency.weekly =>
        last.isAfter(now) || now.difference(last) >= const Duration(days: 7),
    };
    if (!due) return null;

    final result = await run(finance);
    if (result != null) {
      await prefs.setInt(_autoRunKey, now.millisecondsSinceEpoch);
    }
    return result;
  }

  /// Returns null when permission was not granted (or platform unsupported);
  /// [lastPermission] then tells the caller whether the dialog was suppressed.
  SmsPermission lastPermission = SmsPermission.denied;

  /// Keeps [body] for the Overview's import warning when it looked like a
  /// bank alert but the parser could not read it.
  static void _noteMiss(
    List<ImportMiss> misses,
    String sender,
    String body,
    DateTime date,
    bool relaxedSender,
    List<String> ignorePhrases,
    List<String> spamSignals,
  ) {
    if (SmsTxnParser.looksUnreadable(
      sender,
      body,
      relaxedSender: relaxedSender,
      ignorePhrases: ignorePhrases,
      spamSignals: spamSignals,
    )) {
      misses.add((
        sender: sender,
        body: body,
        date: date,
        // looksUnreadable passes such a body only when it states a
        // completed debit or credit beside an amount.
        droppedButDone: !SmsTxnParser.bodyLooksTransactional(
          body,
          ignorePhrases: ignorePhrases,
        ),
        unknownSender: false,
      ));
    } else if (SmsTxnParser.unknownSenderAlert(
          sender,
          body,
          date,
          ignorePhrases: ignorePhrases,
          spamSignals: spamSignals,
        ) !=
        null) {
      // Readable, but from a sender code the app does not know: the
      // Overview offers to import from it.
      misses.add((
        sender: sender,
        body: body,
        date: date,
        droppedButDone: false,
        unknownSender: true,
      ));
    }
  }

  /// Best effort: a failed write costs a warning, never the import.
  static Future<void> _recordMisses(List<ImportMiss> misses) async {
    if (misses.isEmpty) return;
    try {
      await ImportHealth.recordUnreadable(misses);
    } catch (e) {
      debugPrint('Import health write failed: $e');
    }
  }

  /// Imports the RCS notification buffer, then clears what was saved.
  /// Safe to call on every launch — [NotificationSource.peek] is a no-op
  /// when notification access is not granted or the platform is not Android.
  ///
  /// Returns how many rows it added; [lastDrainCounted] says how many of
  /// those counted at once.
  Future<int> drainNotifications(FinanceProvider finance) async {
    lastDrainCounted = 0;
    // Captures are ephemeral (no backfill), so the buffer is cleared only
    // once the rows are saved. While ledger writes are known to be failing,
    // leave the messages buffered — importing them now would hold them only
    // in memory, and an app kill would lose them permanently.
    if (finance.persistFailed) return 0;
    final batch = await notifications.peek();
    final msgs = batch.messages;
    if (msgs.isEmpty) return 0;
    final ignorePhrases = finance.ignorePhrases;
    final spamSignals = finance.spamSignals;
    final parsed = <ParsedTxn>[];
    final misses = <ImportMiss>[];
    for (final msg in msgs) {
      final txn = SmsTxnParser.parse(
        msg.sender,
        msg.body,
        msg.date,
        relaxedSender: true,
        ignorePhrases: ignorePhrases,
        spamSignals: spamSignals,
      );
      if (txn != null) {
        parsed.add(txn);
      } else {
        _noteMiss(
          misses,
          msg.sender,
          msg.body,
          msg.date,
          true,
          ignorePhrases,
          spamSignals,
        );
      }
    }
    final (imported, _, counted) = await finance.addImported(parsed);
    lastDrainCounted = counted;
    await _recordMisses(misses);
    if (!finance.persistFailed) await notifications.ack(batch);
    return imported;
  }

  /// Of the rows the last [drainNotifications] added, how many counted at
  /// once rather than waiting in review. Zero when it imported nothing.
  int lastDrainCounted = 0;

  /// Scan window, by precedence: [range] (explicit calendar range) >
  /// [lookback] (e.g. last 90 days) > incremental since the last run
  /// (first run: 30-day backfill).
  Future<SmsImportResult?> run(
    FinanceProvider finance, {
    Duration? lookback,
    DateTimeRange? range,
  }) async {
    lastPermission = await source.requestPermission();

    // SMS permission denied — still attempt to drain any buffered RCS alerts.
    // Returns null only when the buffer is also empty so the caller can show
    // the correct "permission denied" message without silently losing RCS data.
    if (lastPermission != SmsPermission.granted) {
      // Same durability guard as drainNotifications: don't empty the
      // one-shot RCS buffer while ledger writes are failing.
      if (finance.persistFailed) return null;
      final batch = await notifications.peek();
      final notifMsgs = batch.messages;
      if (notifMsgs.isEmpty) return null;
      final ignorePhrases = finance.ignorePhrases;
      final spamSignals = finance.spamSignals;
      final parsed = <ParsedTxn>[];
      final misses = <ImportMiss>[];
      for (final msg in notifMsgs) {
        final txn = SmsTxnParser.parse(
          msg.sender,
          msg.body,
          msg.date,
          relaxedSender: true,
          ignorePhrases: ignorePhrases,
          spamSignals: spamSignals,
        );
        if (txn != null) {
          parsed.add(txn);
        } else {
          _noteMiss(
            misses,
            msg.sender,
            msg.body,
            msg.date,
            true,
            ignorePhrases,
            spamSignals,
          );
        }
      }
      final (imported, spamDropped, counted) = await finance.addImported(
        parsed,
      );
      await _recordMisses(misses);
      if (!finance.persistFailed) await notifications.ack(batch);
      return SmsImportResult(
        scanned: notifMsgs.length,
        matched: parsed.length,
        imported: imported,
        spamDropped: spamDropped,
        counted: counted,
      );
    }

    final prefs = await SharedPreferences.getInstance();
    // No message counts toward the marker past this moment: one dated ahead
    // (a wrong phone clock, a carrier's bad timestamp) would otherwise make
    // every later scan start after it and skip real alerts until that date.
    final scanStart = DateTime.now();
    final scanStartMillis = scanStart.millisecondsSinceEpoch;
    // A marker already ahead of the clock is taken as now: what arrived
    // between the real last scan and now cannot be told apart.
    final stored = prefs.getInt(_lastScanKey);
    if (stored != null &&
        stored > scanStart.add(_markerSlack).millisecondsSinceEpoch) {
      await prefs.setInt(_lastScanKey, scanStartMillis);
    }
    final int sinceMillis;
    // An incremental scan's marker: messages at or before it were read by an
    // earlier scan and are read again only for the overlap.
    int? rereadUpTo;
    if (range != null) {
      sinceMillis = range.start.millisecondsSinceEpoch;
    } else if (lookback != null) {
      sinceMillis = scanStart.subtract(lookback).millisecondsSinceEpoch;
    } else {
      rereadUpTo = prefs.getInt(_lastScanKey);
      sinceMillis = rereadUpTo != null
          ? rereadUpTo - _scanOverlap.inMilliseconds
          : scanStart
                .subtract(const Duration(days: _backfillDays))
                .millisecondsSinceEpoch;
    }
    // Range end is inclusive: include the whole end day.
    final untilMillis = range == null
        ? null
        : DateTime(
            range.end.year,
            range.end.month,
            range.end.day + 1,
          ).millisecondsSinceEpoch;

    final queryResult = await source.query(
      since: DateTime.fromMillisecondsSinceEpoch(sinceMillis),
      until: untilMillis == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(untilMillis),
    );
    final messages = queryResult.messages;

    final parsed = <ParsedTxn>[];
    // Read again only for the overlap: kept out of this run's counts unless
    // they import, so the result reads as it did before the overlap.
    final reread = <ParsedTxn>[];
    final misses = <ImportMiss>[];
    var scanned = 0;
    var newestMillis = sinceMillis;
    final ignorePhrases = finance.ignorePhrases;
    final spamSignals = finance.spamSignals;
    for (final msg in messages) {
      final millis = msg.date.millisecondsSinceEpoch;
      if (untilMillis != null && millis >= untilMillis) continue;
      final again = rereadUpTo != null && millis <= rereadUpTo;
      if (!again) scanned++;
      final upTo = millis > scanStartMillis ? scanStartMillis : millis;
      if (upTo > newestMillis) newestMillis = upTo;
      final txn = SmsTxnParser.parse(
        msg.sender,
        msg.body,
        msg.date,
        ignorePhrases: ignorePhrases,
        spamSignals: spamSignals,
      );
      if (txn != null) {
        (again ? reread : parsed).add(txn);
      } else if (!again) {
        // A message read again for the overlap was noted by the scan that
        // first read it. Noted again, after the bank's list was trimmed it
        // would come back with a new time and could bring back a warning
        // the user dismissed.
        _noteMiss(
          misses,
          msg.sender,
          msg.body,
          msg.date,
          false,
          ignorePhrases,
          spamSignals,
        );
      }
    }

    // Notification-captured alerts (RCS business chats the SMS provider can't
    // see). The buffer is ephemeral, so it is drained on every run regardless
    // of the scan window — relaxed sender matching because RCS senders are
    // brand names ("Yes Bank"), not DLT codes. Skipped while ledger writes
    // are failing: SMS stays re-scannable from the inbox, drained RCS does
    // not.
    var batch = NotificationBatch.empty;
    if (!finance.persistFailed) {
      batch = await notifications.peek();
      for (final msg in batch.messages) {
        scanned++;
        final txn = SmsTxnParser.parse(
          msg.sender,
          msg.body,
          msg.date,
          relaxedSender: true,
          ignorePhrases: ignorePhrases,
          spamSignals: spamSignals,
        );
        if (txn != null) {
          parsed.add(txn);
        } else {
          _noteMiss(
            misses,
            msg.sender,
            msg.body,
            msg.date,
            true,
            ignorePhrases,
            spamSignals,
          );
        }
      }
    }

    // The re-read messages first, so the main batch meets any that import.
    // Only those that import count: a message written late into the
    // overlap is new to this run.
    final (rereadImported, _, rereadCounted) = reread.isEmpty
        ? (0, 0, 0)
        : await finance.addImported(reread);
    scanned += rereadImported;
    final (mainImported, spamDropped, mainCounted) = await finance.addImported(
      parsed,
    );
    final imported = mainImported + rereadImported;
    final counted = mainCounted + rereadCounted;
    await _recordMisses(misses);
    if (!finance.persistFailed) await notifications.ack(batch);
    // Advance the marker only when this scan is authoritative up to
    // `newestMillis`:
    //  * complete — the platform read the whole window (not truncated at
    //    its ceiling, not aborted mid-scan);
    //  * contiguous — the window starts at or before the current marker.
    //    A short lookback after a long gap ("Last 7 days" when the marker
    //    is 20 days old) used to jump the marker to now, permanently
    //    skipping the unscanned 13 days in between. A first run (no marker
    //    yet) is always contiguous — the backfill window defines the start.
    //  * durable — the ledger write behind addImported actually landed.
    //    _persist swallows its errors into persistFailed; advancing past
    //    rows that exist only in memory would skip those alerts on every
    //    future incremental scan even though they are still in the inbox.
    // Never move the marker backwards either way; only a marker ahead of the
    // clock is pulled back, at the start of the run.
    final existing = prefs.getInt(_lastScanKey);
    final contiguous = existing == null || sinceMillis <= existing;
    if (queryResult.complete &&
        contiguous &&
        !finance.persistFailed &&
        newestMillis > (existing ?? 0)) {
      await prefs.setInt(_lastScanKey, newestMillis);
      // Silence is measured up to this marker.
      ImportHealth.changed();
    }

    return SmsImportResult(
      scanned: scanned,
      matched: parsed.length + rereadImported,
      imported: imported,
      spamDropped: spamDropped,
      counted: counted,
    );
  }
}
