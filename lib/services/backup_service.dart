import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:file_saver/file_saver.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart' show DateTimeRange;
import 'package:flutter/services.dart' show rootBundle;
import 'package:intl/intl.dart' hide TextDirection;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../models/transaction.dart';
import '../providers/finance_provider.dart';
import '../providers/settings_provider.dart';
import '../utils/dates.dart' show monthKey;
import 'recurring_detector.dart' show alertMerchantOf;
import '../utils/fiscal_year.dart';
import 'backup_crypto.dart';

/// Export (JSON backup / CSV / PDF report) and import (JSON / CSV) of the
/// stored data. Files are saved via the platform's save dialog (browser
/// download on web).
class BackupService {
  static String _stamp() =>
      DateFormat('yyyy-MM-dd_HHmm').format(DateTime.now());

  /// Saves bytes, letting the user pick the location where the platform
  /// supports it. Returns the chosen path/name, or null if cancelled.
  static Future<String?> _save(
    String name,
    Uint8List bytes,
    String ext,
    MimeType mime,
  ) async {
    if (kIsWeb) {
      await FileSaver.instance.saveFile(
        name: name,
        bytes: bytes,
        fileExtension: ext,
        mimeType: mime,
      );
      return '$name.$ext (browser downloads)';
    }
    final path = await FileSaver.instance.saveAs(
      name: name,
      bytes: bytes,
      fileExtension: ext,
      mimeType: mime,
    );
    return path == null ? null : savedLabel(path, '$name.$ext');
  }

  /// What a toast shows for where [saved] went. From file_saver 0.4 Android
  /// returns a content:// URI rather than a file path. A shared-storage URI
  /// ends in "primary:Download/name.json", so that part is kept; any other
  /// URI falls back to the file name.
  @visibleForTesting
  static String savedLabel(String saved, String fallback) {
    if (!saved.startsWith('content://')) return saved;
    final uri = Uri.tryParse(saved);
    final last = uri == null || uri.pathSegments.isEmpty
        ? ''
        : uri.pathSegments.last;
    final colon = last.indexOf(':');
    final rest = colon < 0 ? '' : last.substring(colon + 1);
    return rest.contains('/') ? rest : fallback;
  }

  /// The picked file's bytes, or null if the picker was cancelled.
  ///
  /// On Android the picker copies the chosen file into the app's cache
  /// before handing it over, and never deletes that copy: a restored
  /// backup would otherwise stay there as a plain-text copy of the whole
  /// ledger. The copy goes as soon as the bytes are read.
  static Future<Uint8List?> _pick(List<String> extensions) async {
    final picked = await FilePicker.pickFile(
      type: FileType.custom,
      allowedExtensions: extensions,
    );
    if (picked == null) return null;
    try {
      return await picked.readAsBytes();
    } finally {
      if (!kIsWeb) {
        try {
          await FilePicker.clearTemporaryFiles();
        } catch (e) {
          debugPrint('Could not clear the picker cache: $e');
        }
      }
    }
  }

  // --- JSON ------------------------------------------------------------------

  /// Pretty-printing + UTF-8 encoding of a full backup is main-isolate work
  /// proportional to the ledger, so it runs under [compute]. Top-level-style
  /// static so [compute] can send it to a worker isolate.
  static Uint8List _encodeBackupBytes(Map<String, dynamic> data) =>
      Uint8List.fromList(
        utf8.encode(const JsonEncoder.withIndent('  ').convert(data)),
      );

  static dynamic _decodeBackupBytes(Uint8List bytes) =>
      jsonDecode(utf8.decode(bytes));

  /// Saves a JSON backup. Returns the saved path, or null if cancelled.
  /// [settings] adds the SettingsProvider block (monthly cap, alert flags,
  /// theme…) the finance snapshot alone can't see.
  static Future<String?> exportJson(
    FinanceProvider finance, {
    SettingsProvider? settings,
  }) async {
    final bytes = await jsonBackupBytes(finance, settings: settings);
    return _save(
      'expense_tracker_backup_${_stamp()}',
      bytes,
      'json',
      MimeType.json,
    );
  }

  /// The bytes [exportJson] saves: the backup, sealed with the backup
  /// passphrase's key when one is set ([BackupPassphrase]).
  @visibleForTesting
  static Future<Uint8List> jsonBackupBytes(
    FinanceProvider finance, {
    SettingsProvider? settings,
  }) async {
    final data = finance.exportData();
    if (settings != null) data['settings'] = settings.toBackupMap();
    return compute(
      _encodeBackupBytes,
      await BackupPassphrase.sealIfOn(data),
      debugLabel: 'encodeBackup',
    );
  }

  /// Lets the user pick a backup file and reads it for [importBackup].
  /// Null if cancelled. A protected file this phone holds no key for throws
  /// [PassphraseNeededException], before anything is imported.
  static Future<Map<String, dynamic>?> readJson() async {
    final bytes = await _pick(['json']);
    if (bytes == null) return null;
    return decodeJsonBackup(bytes);
  }

  /// A backup file's bytes as the backup map, opened with the stored key
  /// when it is protected ([BackupPassphrase.open]).
  @visibleForTesting
  static Future<Map<String, dynamic>> decodeJsonBackup(Uint8List bytes) async {
    final data = await compute(
      _decodeBackupBytes,
      bytes,
      debugLabel: 'decodeBackup',
    );
    if (data is! Map<String, dynamic>) {
      throw const FormatException('Not an Expense Tracker backup file');
    }
    return BackupPassphrase.open(data);
  }

  /// Imports a backup [readJson] read.
  /// Returns the number of transactions added.
  /// The preference block is applied only on replace: merge means "existing
  /// wins", and silently overwriting the device's cap/theme from a merged
  /// file would contradict that.
  static Future<int> importBackup(
    FinanceProvider finance,
    Map<String, dynamic> data, {
    required bool replace,
    SettingsProvider? settings,
  }) async {
    final added = await finance.importData(data, replace: replace);
    final block = data['settings'];
    if (replace && settings != null && block is Map<String, dynamic>) {
      await settings.applyBackupMap(block);
    }
    return added;
  }

  // --- CSV -------------------------------------------------------------------

  // No smsBody column: raw SMS text never leaves the app in any export.
  // `category` is the internal id (authoritative on re-import);
  // `categoryName` is the display label for humans/spreadsheets.
  static const _csvHeader = [
    'id',
    'date',
    'type',
    'category',
    'categoryName',
    'amount',
    'myShare',
    'note',
    'sender',
    'ref',
    'pending',
    'suspectedSpam',
    'source',
    'acctKey',
    'balanceAfter',
    'userCategorized',
    // Appended last so older column positions are unchanged.
    'pairId',
    // Joined with " | "; normalizeTags keeps `|` out of any one tag.
    'tags',
    // "Name:amount" per person (":settled" appended when settled, then
    // ":paid" when repayments had paid part of it), joined with " | ";
    // normalizePersonName keeps both separators out of names.
    'people',
    'repaidBy',
    // ISO moment the row counts in (Tx.countIn); empty = its own date.
    'countIn',
    // A wallet row the user counts as spending.
    'walletCounted',
    // An imported row the user has not opened yet (Tx.unseen).
    'unseen',
    // The id of the purchase a refund is linked to (Tx.refundOf).
    'refundOf',
    // Who a manual entry paid (Tx.payee); older files lack it.
    'payee',
    // card, debit or bank for the row's account, so a restore on another
    // device rebuilds the right kind; empty when unknown.
    'acctKind',
    // When a re-dated import's alert arrived (Tx.smsAt); usually empty.
    'smsAt',
    // The split payment a row is part of (Tx.splitId); usually empty.
    'splitId',
    // The import guessed the category (Tx.categoryGuessed).
    'guessed',
    // A card row left out of the reward estimate (Tx.cashbackOff).
    'noCashback',
    // The merchant an imported alert names (alertMerchantOf), written in
    // place of the alert text this file leaves out. Without it a restored
    // SMS row loses its title, its merchant name and its subscription.
    'smsMerchant',
    // The reward group picked on a card row and when (Tx.rewardGroup,
    // Tx.rewardPickedAt); empty when nothing was picked.
    'rewardGroup',
    'rewardPickedAt',
    // When an imported alert reached the phone, epoch milliseconds
    // (Tx.receivedAt); empty on manual rows and older imports. A rescan
    // recognises the alert by it, so a restore must keep it.
    'receivedMs',
    // The card EMI plan a charges row records (Tx.emiPlanId); usually
    // empty.
    'emiPlanId',
    // Who money was borrowed from, or who paid the row for the user
    // (Tx.owedTo), written as 'people' is.
    'owedTo',
  ];

  /// A split's people as one CSV cell:
  /// `Arun:1400.00 | Priya:800.00:settled | Ravi:500.00:settled:200.00`.
  static String _peopleCell(List<SplitShare> people) => [
    for (final p in people)
      [
        p.name,
        p.amount.toStringAsFixed(2),
        if (p.settled) 'settled',
        if (p.settled && p.paid > 0) p.paid.toStringAsFixed(2),
      ].join(':'),
  ].join(' | ');

  /// The reverse of [_peopleCell]. Parts without a name and a number are
  /// skipped; range and duplicate rules are the provider sanitizer's.
  static List<SplitShare> _parsePeopleCell(String v) {
    final out = <SplitShare>[];
    for (final part in v.split('|')) {
      final bits = part.split(':').map((s) => s.trim()).toList();
      if (bits.length < 2 || bits[0].isEmpty) continue;
      final amount = _parseMoneyCell(bits[1]);
      if (amount == null || !amount.isFinite) continue;
      final settled = bits.length > 2 && bits[2].toLowerCase() == 'settled';
      final paid = settled && bits.length > 3 ? _parseMoneyCell(bits[3]) : 0.0;
      out.add(
        SplitShare(
          name: bits[0],
          amount: amount,
          settled: settled,
          paid: paid ?? 0,
        ),
      );
    }
    return out;
  }

  /// Quote-escapes [v]; a value that could run as a formula
  /// ([_csvFormulaLike]) additionally gets a `'` prefix. Spreadsheets
  /// evaluate such cells even inside quotes, so a note or an RCS sender name
  /// starting with `=` would otherwise execute on open. `cell()` strips the
  /// prefix on re-import so the app's own round-trip stays lossless.
  static String _csvEscape(String v) {
    final guarded = _csvFormulaLike(v) ? "'$v" : v;
    return '"${guarded.replaceAll('"', '""')}"';
  }

  static final _csvLeadingBlankRe = RegExp(r'[\s\x00-\x1F\x7F]*');

  /// Whether [v] needs [_csvEscape]'s `'` prefix, and on import whether a
  /// value after its `'` had one. Spreadsheets skip leading spaces and
  /// control characters before reading a formula, and OWASP lists a leading
  /// tab or carriage return as a trigger of its own, so the first character
  /// alone is not enough. A value that already starts with `'` before such
  /// text gets one more, so the single `'` the import strips gives back
  /// exactly what was typed.
  static bool _csvFormulaLike(String v) {
    // Counted, not recursed: a hand-edited cell may hold many apostrophes.
    var i = 0;
    while (i < v.length && v[i] == "'") {
      i++;
    }
    if (i == v.length) return false;
    if (v[i] == '\t' || v[i] == '\r') return true;
    final lead = _csvLeadingBlankRe.matchAsPrefix(v, i)!.end;
    return lead < v.length && '=+-@'.contains(v[lead]);
  }

  /// Parses a money cell. Commas are Indian thousands grouping and are
  /// stripped — but a comma-decimal locale cell ("1234,56": no dot, comma
  /// followed by 1-2 trailing digits) would silently inflate the value
  /// 100×, so it parses as null (ambiguous) instead. Indian grouping
  /// always leaves 3 digits after the last comma, so the app's own exports
  /// never trip this.
  static double? _parseMoneyCell(String v) {
    if (v.isEmpty) return null;
    if (!v.contains('.') && RegExp(r',\d{1,2}$').hasMatch(v)) return null;
    return double.tryParse(v.replaceAll(',', ''));
  }

  /// Display labels for every category id in [all], resolved on the main
  /// isolate — the registries behind [categoryById] (custom categories,
  /// built-in overrides) are per-isolate statics that a [compute] worker
  /// re-initialises to defaults.
  static Map<String, String> _labelsFor(List<Tx> all) => {
    for (final id in all.map((t) => t.categoryId).toSet())
      id: categoryById(id).label,
  };

  /// Every transaction (confirmed + pending), date-desc — the Home menu's
  /// full-history export.
  static List<Tx> _allRows(FinanceProvider finance) =>
      [...finance.transactions, ...finance.pendingTransactions]
        ..sort((a, b) => b.date.compareTo(a.date));

  /// Rows dated inside [range] (whole days, both ends inclusive); all of
  /// them when the range is null.
  @visibleForTesting
  static List<Tx> rowsInRange(List<Tx> rows, DateTimeRange? range) {
    if (range == null) return rows;
    final start = DateTime(
      range.start.year,
      range.start.month,
      range.start.day,
    );
    final end = DateTime(range.end.year, range.end.month, range.end.day + 1);
    return [
      for (final t in rows)
        if (!t.date.isBefore(start) && t.date.isBefore(end)) t,
    ];
  }

  /// Rows that count in the year starting [startMonth] of [year]: their
  /// [Tx.effectiveDate], as a calendar day, falls within [yearBounds], so
  /// the table matches incomeInYear.
  @visibleForTesting
  static List<Tx> rowsInYear(List<Tx> rows, int year, {int startMonth = 1}) {
    final b = yearBounds(year, startMonth);
    return [
      for (final t in rows)
        if (!_day(t.effectiveDate).isBefore(b.first) &&
            !_day(t.effectiveDate).isAfter(b.last))
          t,
    ];
  }

  /// Rows that count in [month] (their [Tx.effectiveDate]), so the table
  /// matches incomeInMonth and the dashboard's month figures.
  @visibleForTesting
  static List<Tx> rowsInMonth(List<Tx> rows, DateTime month) => [
    for (final t in rows)
      if (t.effectiveDate.year == month.year &&
          t.effectiveDate.month == month.month)
        t,
  ];

  static DateTime _day(DateTime d) => DateTime(d.year, d.month, d.day);

  /// Filesystem-safe range suffix for export filenames.
  static String _rangeStamp(DateTimeRange r) {
    final f = DateFormat('yyyyMMdd');
    return '${f.format(r.start)}-${f.format(r.end)}';
  }

  /// Account kind per account key among [rows], for the acctKind column.
  static Map<String, String> acctKindsFor(
    FinanceProvider finance,
    List<Tx> rows,
  ) => {
    for (final key in rows.map((t) => t.acctKey).toSet())
      if (key != null && finance.acctKindOfKey(key).isNotEmpty)
        key: finance.acctKindOfKey(key),
  };

  /// Transactions (confirmed + pending) as CSV text.
  static String buildCsv(FinanceProvider finance) {
    final rows = _allRows(finance);
    return buildCsvOf(rows, kinds: acctKindsFor(finance, rows));
  }

  /// [rows] as CSV text, in the caller's order — the filtered-list export
  /// hands over exactly what the Transactions screen is showing. [kinds]
  /// fills the acctKind column ([acctKindsFor]).
  static String buildCsvOf(
    List<Tx> rows, {
    Map<String, String> kinds = const {},
  }) => _csvOfTxs((rows, _labelsFor(rows), kinds));

  /// The string-building half of [buildCsv]: pure over its input, so
  /// [exportCsv] can run it under [compute]. `Tx` holds only sendable fields;
  /// category labels and account kinds come pre-resolved in the record's
  /// maps.
  static String _csvOfTxs(
    (List<Tx>, Map<String, String>, Map<String, String>) args,
  ) {
    final (all, labels, kinds) = args;
    final rows = <String>[_csvHeader.join(',')];
    for (final t in all) {
      rows.add(
        [
          _csvEscape(t.id),
          _csvEscape(t.date.toIso8601String()),
          _csvEscape(t.type.name),
          _csvEscape(t.categoryId),
          _csvEscape(labels[t.categoryId] ?? t.categoryId),
          t.amount.toStringAsFixed(2),
          t.myShare?.toStringAsFixed(2) ?? '',
          _csvEscape(t.note),
          _csvEscape(t.sender),
          _csvEscape(t.externalRef ?? ''),
          t.pending.toString(),
          t.suspectedSpam.toString(),
          _csvEscape(t.source.name),
          _csvEscape(t.acctKey ?? ''),
          t.balanceAfter?.toStringAsFixed(2) ?? '',
          t.userCategorized.toString(),
          _csvEscape(t.pairId ?? ''),
          _csvEscape(t.tags.join(' | ')),
          _csvEscape(_peopleCell(t.people)),
          _csvEscape(t.repaidBy ?? ''),
          _csvEscape(t.countIn?.toIso8601String() ?? ''),
          t.walletCounted.toString(),
          t.unseen.toString(),
          _csvEscape(t.refundOf ?? ''),
          _csvEscape(t.payee),
          _csvEscape(kinds[t.acctKey] ?? ''),
          _csvEscape(t.smsAt?.toIso8601String() ?? ''),
          _csvEscape(t.splitId ?? ''),
          t.categoryGuessed.toString(),
          t.cashbackOff.toString(),
          // As the JSON backup writes it: read from the alert while the row
          // still holds it, else the merchant a restore carried.
          _csvEscape(alertMerchantOf(t)),
          _csvEscape(t.rewardGroup ?? ''),
          _csvEscape(
            t.rewardGroup == null
                ? ''
                : t.rewardPickedAt?.toIso8601String() ?? '',
          ),
          t.receivedAt?.millisecondsSinceEpoch.toString() ?? '',
          _csvEscape(t.emiPlanId ?? ''),
          _csvEscape(_peopleCell([?t.owedTo])),
        ].join(','),
      );
    }
    return rows.join('\r\n');
  }

  static Uint8List _csvBytesOfTxs(
    (List<Tx>, Map<String, String>, Map<String, String>) args,
  ) => Uint8List.fromList(utf8.encode(_csvOfTxs(args)));

  /// The bytes [exportCsv] writes. Split out so tests can exercise the real
  /// [compute] hop: the record payload has to be isolate-sendable, and the
  /// labels have to be resolved on this side of it.
  @visibleForTesting
  static Future<Uint8List> csvBytes(FinanceProvider finance) {
    final rows = _allRows(finance);
    return csvBytesOf(rows, kinds: acctKindsFor(finance, rows));
  }

  /// Bytes for an explicit row list, in the caller's order.
  @visibleForTesting
  static Future<Uint8List> csvBytesOf(
    List<Tx> rows, {
    Map<String, String> kinds = const {},
  }) => compute(_csvBytesOfTxs, (
    rows,
    _labelsFor(rows),
    kinds,
  ), debugLabel: 'buildCsv');

  /// Saves a CSV of all transactions, optionally only those dated inside
  /// [range]. Returns the path, or null if cancelled.
  static Future<String?> exportCsv(
    FinanceProvider finance, {
    DateTimeRange? range,
  }) {
    final rows = rowsInRange(_allRows(finance), range);
    return exportCsvRows(
      rows,
      range: range,
      kinds: acctKindsFor(finance, rows),
    );
  }

  /// Saves a CSV of exactly [rows] (e.g. the Transactions tab's filtered
  /// list), in the given order. [range] only decorates the filename;
  /// [kinds] fills the acctKind column ([acctKindsFor]).
  /// Returns the path, or null if cancelled.
  static Future<String?> exportCsvRows(
    List<Tx> rows, {
    DateTimeRange? range,
    Map<String, String> kinds = const {},
  }) async {
    final bytes = await csvBytesOf(rows, kinds: kinds);
    return _save(
      range == null
          ? 'expense_tracker_transactions_${_stamp()}'
          : 'expense_tracker_transactions_${_rangeStamp(range)}_${_stamp()}',
      bytes,
      'csv',
      MimeType.csv,
    );
  }

  /// RFC-4180-ish CSV parser: handles quoted fields with embedded commas,
  /// quotes, and newlines.
  ///
  /// Works on code units — `text[i]` allocates a one-character String per
  /// step, which on a multi-megabyte import meant millions of throwaway
  /// allocations. Surrogate halves written back-to-back recombine, so
  /// non-BMP characters survive.
  @visibleForTesting
  static List<List<String>> parseCsv(String text) {
    const quote = 0x22, comma = 0x2C, cr = 0x0D, lf = 0x0A;
    final rows = <List<String>>[];
    var field = StringBuffer();
    var row = <String>[];
    var inQuotes = false;
    for (var i = 0; i < text.length; i++) {
      final c = text.codeUnitAt(i);
      if (inQuotes) {
        if (c == quote) {
          if (i + 1 < text.length && text.codeUnitAt(i + 1) == quote) {
            field.writeCharCode(quote);
            i++;
          } else {
            inQuotes = false;
          }
        } else {
          field.writeCharCode(c);
        }
      } else if (c == quote) {
        inQuotes = true;
      } else if (c == comma) {
        row.add(field.toString());
        field = StringBuffer();
      } else if (c == lf || c == cr) {
        if (c == cr && i + 1 < text.length && text.codeUnitAt(i + 1) == lf) {
          i++;
        }
        row.add(field.toString());
        field = StringBuffer();
        if (row.any((f) => f.isNotEmpty)) rows.add(row);
        row = <String>[];
      } else {
        field.writeCharCode(c);
      }
    }
    row.add(field.toString());
    if (row.any((f) => f.isNotEmpty)) rows.add(row);
    return rows;
  }

  /// Converts parsed CSV rows into transactions.
  /// Throws [FormatException] when mandatory columns are missing.
  @visibleForTesting
  static List<Tx> txsFromCsv(String text) => csvImportOf(text).$1;

  /// [txsFromCsv] plus the acctKind column: account key → `card`, `debit`
  /// or `bank`, for keys a row names a kind for. One parse for both.
  @visibleForTesting
  static (List<Tx>, Map<String, String>) csvImportOf(String text) {
    final rows = parseCsv(text);
    if (rows.isEmpty) throw const FormatException('Empty CSV file');
    final header = rows.first.map((h) => h.trim().toLowerCase()).toList();
    int? col(String name) {
      final i = header.indexOf(name);
      return i == -1 ? null : i;
    }

    final dateCol = col('date');
    final typeCol = col('type');
    final amountCol = col('amount');
    if (dateCol == null || typeCol == null || amountCol == null) {
      throw const FormatException(
        'CSV must have at least date, type, and amount columns',
      );
    }
    final idCol = col('id');
    final categoryCol = col('category');
    // Present only in files written by the current exporter. Its value is
    // deliberately NOT used for mapping — the id column stays authoritative,
    // so a label hand-edited in a spreadsheet can't silently remap rows. It
    // does mark the file as new-format for the note migration below.
    final categoryNameCol = col('categoryname');
    final noteCol = col('note');
    final senderCol = col('sender');
    final refCol = col('ref');
    final pendingCol = col('pending');
    final suspectedSpamCol = col('suspectedspam');
    final sourceCol = col('source');
    final acctKeyCol = col('acctkey');
    final balanceAfterCol = col('balanceafter');
    final smsBodyCol = col('smsbody');
    final myShareCol = col('myshare');
    final userCategorizedCol = col('usercategorized');
    final pairIdCol = col('pairid');
    final tagsCol = col('tags');
    final peopleCol = col('people');
    final repaidByCol = col('repaidby');
    final countInCol = col('countin');
    final walletCountedCol = col('walletcounted');
    // Older files lack the column; their rows read as seen.
    final unseenCol = col('unseen');
    // Older files lack the column; their rows link to no purchase.
    final refundOfCol = col('refundof');
    // Older files lack the column; their rows name no payee.
    final payeeCol = col('payee');
    // Older files lack these; their accounts' kind is derived as before,
    // and their rows carry no arrival time.
    final acctKindCol = col('acctkind');
    final smsAtCol = col('smsat');
    // Older files lack these; their rows are unsplit, placed by hand and
    // earn rewards.
    final splitIdCol = col('splitid');
    final guessedCol = col('guessed');
    final noCashbackCol = col('nocashback');
    // Older files lack these; their SMS rows name no merchant and no card
    // row has a reward pick.
    final smsMerchantCol = col('smsmerchant');
    final rewardGroupCol = col('rewardgroup');
    final rewardPickedAtCol = col('rewardpickedat');
    // Older files lack it; their imported rows are recognised on a rescan
    // by their date, as before.
    final receivedMsCol = col('receivedms');
    // Older files lack it; no row of theirs is a card EMI's charges.
    final emiPlanIdCol = col('emiplanid');
    // Older files lack it; no row of theirs is money the user owes.
    final owedToCol = col('owedto');
    final kinds = <String, String>{};

    String cell(List<String> r, int? c) {
      final v = c == null || c >= r.length ? '' : r[c].trimLeft();
      // Undo _csvEscape's formula guard, keeping the round-trip lossless.
      // The guard's `'` comes before any leading blanks, so they survive;
      // trailing ones are trimmed after it, so a value that was only a tab
      // still reads as empty.
      return (v.startsWith("'") && _csvFormulaLike(v.substring(1))
              ? v.substring(1)
              : v)
          .trimRight();
    }

    // Salted with the import time so fallback ids can never collide across
    // two files (the old `csv_<txDate>_<row>` collided whenever two files
    // shared a date + row index — the second row was silently dropped as
    // "already imported").
    final batchId = DateTime.now().microsecondsSinceEpoch;
    final seenIds = <String>{};
    final txs = <Tx>[];
    for (final (index, r) in rows.skip(1).indexed) {
      final rowNo = index + 2;
      final date = DateTime.tryParse(cell(r, dateCol));
      final type = TxType.values.asNameMap()[cell(r, typeCol).toLowerCase()];
      final amount = _parseMoneyCell(cell(r, amountCol));
      // isFinite: "NaN" parses, passes `<= 0` (false), and then poisons
      // every jsonEncode persist for the rest of the session.
      if (date == null ||
          type == null ||
          amount == null ||
          !amount.isFinite ||
          amount <= 0) {
        throw FormatException('Invalid row $rowNo in CSV');
      }
      final categoryId = cell(r, categoryCol);
      final ref = cell(r, refCol);
      // A duplicate id within one file would make deleteTransaction remove
      // both rows later — the second occurrence gets a generated id.
      var id = cell(r, idCol);
      if (id.isEmpty || seenIds.contains(id)) id = 'csv_${batchId}_$rowNo';
      seenIds.add(id);
      final acctKey = cell(r, acctKeyCol);
      // Same money parsing as amount — this cell used to skip the comma
      // strip, silently dropping any thousands-grouped balance to null.
      final parsedBalance = _parseMoneyCell(cell(r, balanceAfterCol));
      final balanceAfter = parsedBalance != null && parsedBalance.isFinite
          ? parsedBalance
          : null;
      // Sanity cap: real bank alerts are a few hundred chars; an absurd
      // cell would bloat the ledger blob forever.
      var smsBody = cell(r, smsBodyCol);
      if (smsBody.length > 4000) smsBody = smsBody.substring(0, 4000);
      // Group-split share. Range/row-type invariants are enforced by
      // _sanitizeImportedTx on the provider side, like category ids.
      final parsedShare = _parseMoneyCell(cell(r, myShareCol));
      final myShare = parsedShare != null && parsedShare.isFinite
          ? parsedShare
          : null;
      final pending = cell(r, pendingCol).toLowerCase() == 'true';
      final tx = Tx(
        id: id,
        type: type,
        categoryId: categoryId.isEmpty
            ? (type == TxType.expense ? 'other_expense' : 'other_income')
            : categoryId,
        amount: amount,
        note: cell(r, noteCol),
        smsBody: smsBody,
        date: date,
        sender: cell(r, senderCol),
        externalRef: ref.isEmpty ? null : ref,
        pending: pending,
        suspectedSpam: cell(r, suspectedSpamCol).toLowerCase() == 'true',
        userCategorized: cell(r, userCategorizedCol).toLowerCase() == 'true',
        source:
            TxSource.values.asNameMap()[cell(r, sourceCol)] ?? TxSource.manual,
        acctKey: acctKey.isEmpty ? null : acctKey,
        balanceAfter: balanceAfter,
        myShare: myShare,
        pairId: switch (cell(r, pairIdCol)) {
          '' => null,
          final p => p,
        },
        tags: normalizeTags(cell(r, tagsCol).split('|')),
        people: _parsePeopleCell(cell(r, peopleCol)),
        repaidBy: switch (cell(r, repaidByCol)) {
          '' => null,
          final p => p,
        },
        owedTo: _parsePeopleCell(cell(r, owedToCol)).firstOrNull,
        countIn: Tx.normalizeCountIn(
          DateTime.tryParse(cell(r, countInCol)),
          date,
        ),
        walletCounted: cell(r, walletCountedCol).toLowerCase() == 'true',
        // A pending row is never unseen: the flag marks confirmed imports.
        unseen: !pending && cell(r, unseenCol).toLowerCase() == 'true',
        // Kept as written, even when no row has the id: the provider's
        // validity rules decide whether the link counts.
        refundOf: switch (cell(r, refundOfCol)) {
          '' => null,
          final p => p,
        },
        payee: normalizePayee(cell(r, payeeCol)),
        // Only on an import whose date differs from it, as Tx keeps it.
        smsAt: switch (DateTime.tryParse(cell(r, smsAtCol))) {
          final at?
              when cell(r, sourceCol) == TxSource.sms.name &&
                  !at.isAtSameMomentAs(date) =>
            at,
          _ => null,
        },
        splitId: switch (cell(r, splitIdCol)) {
          '' => null,
          final s => s,
        },
        categoryGuessed: cell(r, guessedCol).toLowerCase() == 'true',
        cashbackOff: cell(r, noCashbackCol).toLowerCase() == 'true',
        // Only an imported row names an alert's merchant, as Tx keeps it.
        smsMerchant: cell(r, sourceCol) == TxSource.sms.name
            ? cell(r, smsMerchantCol)
            : '',
        // The pick time only with a pick, as Tx.toJson writes it.
        rewardGroup: switch (cell(r, rewardGroupCol)) {
          '' => null,
          final g => g,
        },
        rewardPickedAt: cell(r, rewardGroupCol).isEmpty
            ? null
            : DateTime.tryParse(cell(r, rewardPickedAtCol)),
        // Only an imported row has an alert arrival, as Tx keeps it; a value
        // that is not a whole number in DateTime's range reads as absent.
        receivedAt: switch (int.tryParse(cell(r, receivedMsCol))) {
          final ms?
              when cell(r, sourceCol) == TxSource.sms.name &&
                  ms.abs() <= 8640000000000000 =>
            DateTime.fromMillisecondsSinceEpoch(ms),
          _ => null,
        },
        emiPlanId: switch (cell(r, emiPlanIdCol)) {
          '' => null,
          final p => p,
        },
      );
      final kind = cell(r, acctKindCol).toLowerCase();
      if (acctKey.isNotEmpty &&
          (kind == 'card' || kind == 'debit' || kind == 'bank')) {
        kinds[acctKey] ??= kind;
      }
      // CSVs written before the smsBody column existed kept the raw SMS in
      // the note, so that note has to be moved. Files with either the
      // smsBody column (the old exporter) or categoryName (the current one,
      // which omits SMS text entirely) are trusted verbatim — without the
      // categoryName check, re-importing a current export would move a
      // user's note on an SMS row into smsBody and blank the note.
      final legacyNoteFormat = smsBodyCol == null && categoryNameCol == null;
      txs.add(legacyNoteFormat ? tx.migrateSmsBodyFromNote() : tx);
    }
    return (txs, kinds);
  }

  /// Picks a CSV file and imports the transactions in it. With [replace] all
  /// existing transactions are replaced (goals are untouched); otherwise rows
  /// whose ids already exist are skipped. Returns transactions added, or null
  /// if the picker was cancelled.
  static Future<int?> importCsv(
    FinanceProvider finance, {
    required bool replace,
  }) async {
    final bytes = await _pick(['csv']);
    if (bytes == null) return null;
    // Parse off the main isolate: txsFromCsv is pure string → Tx work (the
    // category registry is not consulted — ids are carried verbatim).
    final (txs, kinds) = await compute(
      csvImportOf,
      utf8.decode(bytes),
      debugLabel: 'parseCsv',
    );
    return finance.importTransactions(txs, replace: replace, acctKinds: kinds);
  }

  // --- PDF -------------------------------------------------------------------

  // Lakh grouping ("₹1,42,500.00"), as fmtMoney writes amounts in the app.
  static final _money = NumberFormat.currency(
    locale: 'en_IN',
    symbol: '₹',
    decimalDigits: 2,
  );
  static final _date = DateFormat('dd-MM-yy');

  static const PdfColor _green = PdfColor.fromInt(0xFF2E7D6B);
  static const PdfColor _greenLight = PdfColor.fromInt(0xFFE4F2EE);
  static const PdfColor _zebra = PdfColor.fromInt(0xFFF4F6F5);
  static const PdfColor _red = PdfColor.fromInt(0xFFC62828);
  static const PdfColor _greenText = PdfColor.fromInt(0xFF1B5E20);

  /// Saves a PDF statement — the whole ledger, one [month] or [year] of it,
  /// or the rows inside [range]. [startMonth] is the year's first month (1
  /// for a calendar year). Returns the saved path, or null if cancelled.
  ///
  /// One report at a time: asked again while one is being made or saved (a
  /// second tap on the button), it does nothing and answers null.
  static Future<String?> exportPdf(
    FinanceProvider finance, {
    int? year,
    DateTime? month,
    DateTimeRange? range,
    int startMonth = 1,
  }) async {
    if (_pdfRunning) return null;
    _pdfRunning = true;
    try {
      return await _exportPdf(finance, year, month, range, startMonth);
    } finally {
      _pdfRunning = false;
    }
  }

  static bool _pdfRunning = false;

  static Future<String?> _exportPdf(
    FinanceProvider finance,
    int? year,
    DateTime? month,
    DateTimeRange? range,
    int startMonth,
  ) async {
    final bytes = await buildPdf(
      finance,
      year: year,
      month: month,
      range: range,
      startMonth: startMonth,
    );
    // "2026-10", "2026" or "FY2026-27": no spaces in the file name. A range
    // wins over both, as in buildPdf.
    final periodStamp = range != null
        ? null
        : month != null
        ? monthKey(month)
        : year == null
        ? null
        : yearLabel(year, startMonth).replaceAll(' ', '');
    return _save(
      periodStamp != null
          ? 'expense_tracker_report_${periodStamp}_${_stamp()}'
          : range != null
          ? 'expense_tracker_report_${_rangeStamp(range)}_${_stamp()}'
          : 'expense_tracker_report_${_stamp()}',
      bytes,
      'pdf',
      MimeType.pdf,
    );
  }

  static pw.Widget _summaryBox(String label, double value, PdfColor color) =>
      pw.Expanded(
        child: pw.Container(
          margin: const pw.EdgeInsets.symmetric(horizontal: 3),
          padding: const pw.EdgeInsets.all(8),
          decoration: pw.BoxDecoration(
            color: _greenLight,
            borderRadius: pw.BorderRadius.circular(6),
          ),
          child: pw.Column(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              pw.Text(
                label,
                style: const pw.TextStyle(
                  fontSize: 8,
                  color: PdfColors.grey700,
                ),
              ),
              pw.SizedBox(height: 3),
              pw.Text(
                _money.format(value),
                style: pw.TextStyle(
                  fontSize: 11,
                  fontWeight: pw.FontWeight.bold,
                  color: color,
                ),
              ),
            ],
          ),
        ),
      );

  /// One roll-up line under the PDF accounts table (label left, figure
  /// right) — the print counterpart of the in-app balance breakdown rows.
  static pw.Widget _netLine(String label, String value, {bool bold = false}) {
    final style = pw.TextStyle(
      fontSize: 8.5,
      fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal,
    );
    return pw.Padding(
      padding: const pw.EdgeInsets.symmetric(vertical: 1),
      child: pw.Row(
        mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
        children: [
          pw.Text(label, style: style),
          pw.Text(value, style: style),
        ],
      ),
    );
  }

  /// The report's summary boxes for [txs], the rows of the period [year],
  /// [month] or [range] picks (the whole ledger when none does): income,
  /// expense, what went to savings, and the net.
  ///
  /// The figures follow the same population as the table: whole-ledger
  /// provider totals, the period's own sums, or (for a range) sums folded
  /// from the filtered rows with the provider's rules, transfers excluded,
  /// splits counting only the user's own share. [savings] counts the To
  /// savings rows whether or not the category is a transfer, like the Saved
  /// card. The net takes off only the part that is a transfer: rows of an
  /// un-transferred To savings are already in [expense].
  @visibleForTesting
  static ({double income, double expense, double savings, double net})
  summaryFigures(
    FinanceProvider finance,
    List<Tx> txs, {
    int? year,
    DateTime? month,
    DateTimeRange? range,
    int startMonth = 1,
  }) {
    final double income;
    final double expense;
    final double savings;
    final double savingsTransfers;
    if (range != null) {
      // countsInTotals: an uncounted wallet row is in no total, as in-app.
      // A linked refund is not income; it comes off its purchase instead.
      income = txs
          .where(
            (t) =>
                t.type == TxType.income &&
                !isTransferCategory(t.categoryId) &&
                finance.countsInTotals(t) &&
                !finance.isLinkedRefund(t),
          )
          .fold(0.0, (s, t) => s + t.amount);
      expense = txs
          .where(
            (t) =>
                t.type == TxType.expense &&
                !isTransferCategory(t.categoryId) &&
                finance.countsInTotals(t),
          )
          .fold(0.0, (s, t) => s + finance.netSpendOf(t));
      final savingsRows = txs.where(
        (t) =>
            t.type == TxType.expense &&
            t.categoryId == kSavingsTransferCategoryId &&
            finance.countsInTotals(t),
      );
      savings = savingsRows.fold(0.0, (s, t) => s + t.amount);
      savingsTransfers = isTransferCategory(kSavingsTransferCategoryId)
          ? savings
          : 0;
    } else if (month != null) {
      income = finance.incomeInMonth(month);
      expense = finance.expenseInMonth(month);
      savings = finance.savingsOutflowInMonth(month);
      savingsTransfers = finance.savingsTransfersInMonth(month);
    } else if (year != null) {
      income = finance.incomeInYear(year, startMonth: startMonth);
      expense = finance.expenseInYear(year, startMonth: startMonth);
      savings = finance.savingsOutflowInYear(year, startMonth: startMonth);
      savingsTransfers = finance.savingsTransfersInYear(
        year,
        startMonth: startMonth,
      );
    } else {
      income = finance.totalIncome;
      expense = finance.totalExpense;
      savings = finance.totalSavingsTransfers;
      savingsTransfers = finance.totalSavingsTransfers;
    }
    return (
      income: income,
      expense: expense,
      savings: savings,
      net: income - expense - savingsTransfers,
    );
  }

  /// Builds the report bytes. Exposed separately so tests can render it
  /// without touching the platform save dialog. [range], [month] and [year]
  /// are alternatives, taken in that order when more than one is given.
  /// [year] names the year starting [startMonth] (1 for a calendar year).
  static Future<Uint8List> buildPdf(
    FinanceProvider finance, {
    int? year,
    DateTime? month,
    DateTimeRange? range,
    int startMonth = 1,
  }) async {
    if (range != null) {
      year = null;
      month = null;
    }
    if (month != null) year = null;
    final baseFont = pw.Font.ttf(
      await rootBundle.load('assets/fonts/NotoSans-Regular.ttf'),
    );
    final boldFont = pw.Font.ttf(
      await rootBundle.load('assets/fonts/NotoSans-Bold.ttf'),
    );

    final doc = pw.Document(
      theme: pw.ThemeData.withFont(base: baseFont, bold: boldFont),
    );
    final txs = month != null
        ? rowsInMonth(finance.transactions, month)
        : year != null
        ? rowsInYear(finance.transactions, year, startMonth: startMonth)
        : rowsInRange(finance.transactions, range);
    // "October 2026", "2026" or "FY 2026-27"; null for the ledger or a range.
    final periodName = month != null
        ? DateFormat('MMMM yyyy').format(month)
        : year == null
        ? null
        : yearLabel(year, startMonth);
    final (
      income: sumIncome,
      expense: sumExpense,
      savings: sumSavings,
      net: sumNet,
    ) = summaryFigures(
      finance,
      txs,
      year: year,
      month: month,
      range: range,
      startMonth: startMonth,
    );

    // Group transactions by month, newest first: the month a row counts in,
    // like the app's month figures, except in a range export, which is
    // about dates things happened.
    final byMonth = <DateTime, List<Tx>>{};
    for (final t in txs) {
      final d = range == null ? t.effectiveDate : t.date;
      byMonth.putIfAbsent(DateTime(d.year, d.month), () => []).add(t);
    }
    final months = byMonth.keys.toList()..sort((a, b) => b.compareTo(a));
    for (final list in byMonth.values) {
      list.sort((a, b) => b.date.compareTo(a.date));
    }

    // Overall expense breakdown by category. Transfers are excluded so the
    // shares use the same population as the TOTAL EXPENSES box (provider
    // totals) — including them let category shares exceed 100%.
    final catTotals = <String, double>{};
    for (final t in txs.where(
      (t) =>
          t.type == TxType.expense &&
          !isTransferCategory(t.categoryId) &&
          finance.countsInTotals(t),
    )) {
      // Group splits contribute only the user's own share, less linked
      // refunds, like the totals. A purchase refunded in full adds no ₹0
      // category row, as in-app.
      final spend = finance.netSpendOf(t);
      if (spend == 0 && finance.refundedFor(t) > 0) continue;
      catTotals[t.categoryId] = (catTotals[t.categoryId] ?? 0) + spend;
    }
    final catEntries = catTotals.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final totalExpense = sumExpense;

    String clip(String s, [int max = 160]) {
      final oneLine = s.replaceAll(RegExp(r'\s+'), ' ').trim();
      return oneLine.length <= max ? oneLine : '${oneLine.substring(0, max)}…';
    }

    doc.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.fromLTRB(28, 28, 28, 36),
        footer: (ctx) => pw.Padding(
          padding: const pw.EdgeInsets.only(top: 6),
          child: pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            children: [
              pw.Text(
                'Expense Tracker',
                style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey),
              ),
              pw.Text(
                'Page ${ctx.pageNumber} of ${ctx.pagesCount}',
                style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey),
              ),
            ],
          ),
        ),
        build: (ctx) => [
          // Header band
          pw.Container(
            padding: const pw.EdgeInsets.all(14),
            decoration: pw.BoxDecoration(
              color: _green,
              borderRadius: pw.BorderRadius.circular(8),
            ),
            child: pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              crossAxisAlignment: pw.CrossAxisAlignment.end,
              children: [
                pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.start,
                  children: [
                    pw.Text(
                      periodName == null
                          ? 'Expense Tracker: Statement'
                          : 'Expense Tracker: Report $periodName',
                      style: pw.TextStyle(
                        fontSize: 16,
                        fontWeight: pw.FontWeight.bold,
                        color: PdfColors.white,
                      ),
                    ),
                    if (range != null)
                      pw.Text(
                        'Period: '
                        '${DateFormat('dd MMM yyyy').format(range.start)}'
                        ' till ${DateFormat('dd MMM yyyy').format(range.end)}',
                        style: const pw.TextStyle(
                          fontSize: 9,
                          color: PdfColors.grey200,
                        ),
                      ),
                  ],
                ),
                pw.Text(
                  DateFormat('dd MMM yyyy, HH:mm').format(DateTime.now()),
                  style: const pw.TextStyle(
                    fontSize: 9,
                    color: PdfColors.grey200,
                  ),
                ),
              ],
            ),
          ),
          pw.SizedBox(height: 10),
          pw.Row(
            children: [
              _summaryBox('TOTAL INCOME', sumIncome, _greenText),
              _summaryBox('TOTAL EXPENSES', sumExpense, _red),
              _summaryBox('TO SAVINGS', sumSavings, _green),
              // Balance is a running figure; a bounded slice (month, year or
              // range) has a net instead.
              if (periodName == null && range == null)
                _summaryBox('AVAILABLE BALANCE', finance.balance, _green)
              else
                _summaryBox(
                  periodName == null
                      ? 'NET FOR PERIOD'
                      : 'NET FOR ${periodName.toUpperCase()}',
                  sumNet,
                  _green,
                ),
            ],
          ),
          if (finance.openAccounts.isNotEmpty) ...[
            pw.SizedBox(height: 16),
            pw.Text(
              'Accounts',
              style: pw.TextStyle(fontSize: 12, fontWeight: pw.FontWeight.bold),
            ),
            pw.Text(
              'Live balances at export time, not scoped to the report '
              'period.',
              style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey700),
            ),
            pw.SizedBox(height: 6),
            pw.TableHelper.fromTextArray(
              columnWidths: {
                0: const pw.FlexColumnWidth(),
                1: const pw.FixedColumnWidth(75),
                2: const pw.FixedColumnWidth(130),
                3: const pw.FixedColumnWidth(95),
              },
              headers: ['Account', 'Type', 'Numbers', 'Balance'],
              headerStyle: pw.TextStyle(
                fontSize: 8.5,
                fontWeight: pw.FontWeight.bold,
              ),
              headerDecoration: const pw.BoxDecoration(color: _greenLight),
              cellStyle: const pw.TextStyle(fontSize: 8.5),
              cellAlignments: {3: pw.Alignment.centerRight},
              oddRowDecoration: const pw.BoxDecoration(color: _zebra),
              cellPadding: const pw.EdgeInsets.symmetric(
                horizontal: 6,
                vertical: 3,
              ),
              data: [
                for (final a in finance.openAccounts)
                  [
                    a.displayName,
                    a.typeLabel,
                    // A wallet's or Cash account's keys are per-row by-hand
                    // links, not numbers.
                    a.keys.isEmpty || a.isWallet || a.isCash
                        ? '—'
                        : [
                            for (final k in a.keys) k.replaceFirst(':', ' ••'),
                          ].join(', '),
                    // A linked debit card's money is its bank's balance,
                    // and stays out of the bank total below.
                    if (finance.linkedAccountOf(a) case final bank?)
                      'via ${bank.displayName}'
                    else if (a.isCard)
                      // What it owes now, EMI not billed yet left out.
                      switch (finance.cardDue(a)) {
                        null => 'owed —',
                        // Below zero the bank owes the user.
                        final o when o < -0.005 =>
                          '${_money.format(-o)} in credit',
                        final o => '${_money.format(o)} owed',
                      }
                    else
                      _money.format(finance.accountBalance(a)),
                  ],
              ],
            ),
            pw.SizedBox(height: 6),
            // The same roll-up the in-app balance breakdown shows.
            _netLine('Bank balances', _money.format(finance.bankBalanceTotal)),
            if (finance.cashBalanceCount > 0)
              _netLine('Cash in hand', _money.format(finance.cashBalanceTotal)),
            _netLine(
              'Credit card outstanding',
              // A hyphen: the report's NotoSans has no true minus (U+2212).
              '- ${_money.format(finance.cardOutstandingTotal)}',
            ),
            if (finance.cardCreditTotal > 0)
              _netLine(
                'Credit on cards',
                '+ ${_money.format(finance.cardCreditTotal)}',
              ),
            if (finance.cardsMissingLimit > 0)
              pw.Text(
                '${finance.cardsMissingLimit} card(s) with unknown '
                'outstanding are not counted.',
                style: const pw.TextStyle(
                  fontSize: 7.5,
                  color: PdfColors.grey700,
                ),
              ),
            _netLine(
              'Net balance (liquid)',
              _money.format(finance.netWorth),
              bold: true,
            ),
            if (finance.savingsBalanceTotal > 0)
              _netLine(
                'In savings & assets (not liquid)',
                _money.format(finance.savingsBalanceTotal),
              ),
            if (finance.cardEmiUnbilledTotal > 0)
              _netLine(
                'Card EMI not billed yet (not in net balance)',
                _money.format(finance.cardEmiUnbilledTotal),
              ),
          ],
          if (catEntries.isNotEmpty) ...[
            pw.SizedBox(height: 16),
            pw.Text(
              'Spending by category',
              style: pw.TextStyle(fontSize: 12, fontWeight: pw.FontWeight.bold),
            ),
            pw.SizedBox(height: 6),
            pw.TableHelper.fromTextArray(
              columnWidths: {
                0: const pw.FlexColumnWidth(),
                1: const pw.FixedColumnWidth(90),
                2: const pw.FixedColumnWidth(50),
              },
              headers: ['Category', 'Amount', 'Share'],
              headerStyle: pw.TextStyle(
                fontSize: 8.5,
                fontWeight: pw.FontWeight.bold,
              ),
              headerDecoration: const pw.BoxDecoration(color: _greenLight),
              cellStyle: const pw.TextStyle(fontSize: 8.5),
              cellAlignments: {
                1: pw.Alignment.centerRight,
                2: pw.Alignment.centerRight,
              },
              oddRowDecoration: const pw.BoxDecoration(color: _zebra),
              cellPadding: const pw.EdgeInsets.symmetric(
                horizontal: 6,
                vertical: 3,
              ),
              data: [
                for (final e in catEntries)
                  [
                    categoryById(e.key).label,
                    _money.format(e.value),
                    // A zero-share split can leave entries with totalExpense
                    // 0.0 — 0/0 printed "NaN%".
                    totalExpense <= 0
                        ? '—'
                        : '${(e.value / totalExpense * 100).toStringAsFixed(1)}%',
                  ],
              ],
            ),
          ],
          pw.SizedBox(height: 16),
          pw.Text(
            'Transactions (${txs.length})',
            style: pw.TextStyle(fontSize: 12, fontWeight: pw.FontWeight.bold),
          ),
          if (txs.isEmpty) pw.Text('No transactions recorded.'),
          for (final month in months) ...[
            pw.SizedBox(height: 10),
            pw.Container(
              padding: const pw.EdgeInsets.symmetric(
                horizontal: 8,
                vertical: 4,
              ),
              decoration: pw.BoxDecoration(
                color: _greenLight,
                borderRadius: pw.BorderRadius.circular(4),
              ),
              child: pw.Row(
                mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                children: [
                  pw.Text(
                    DateFormat('MMMM yyyy').format(month),
                    style: pw.TextStyle(
                      fontSize: 10,
                      fontWeight: pw.FontWeight.bold,
                      color: _green,
                    ),
                  ),
                  pw.Text(
                    // Transfers excluded — these mirror the app's own month
                    // header figures; transfer rows stay in the table below.
                    'in ${_money.format(byMonth[month]!.where((t) => t.type == TxType.income && !isTransferCategory(t.categoryId) && finance.countsInTotals(t) && !finance.isLinkedRefund(t)).fold(0.0, (s, t) => s + t.amount))}'
                    '   out ${_money.format(byMonth[month]!.where((t) => t.type == TxType.expense && !isTransferCategory(t.categoryId) && finance.countsInTotals(t)).fold(0.0, (s, t) => s + finance.netSpendOf(t)))}',
                    style: const pw.TextStyle(
                      fontSize: 8,
                      color: PdfColors.grey700,
                    ),
                  ),
                ],
              ),
            ),
            pw.SizedBox(height: 4),
            pw.TableHelper.fromTextArray(
              columnWidths: {
                0: const pw.FixedColumnWidth(48),
                1: const pw.FixedColumnWidth(68),
                2: const pw.FlexColumnWidth(),
                3: const pw.FixedColumnWidth(72),
              },
              headers: ['Date', 'Category', 'Details', 'Amount'],
              headerStyle: pw.TextStyle(
                fontSize: 8,
                fontWeight: pw.FontWeight.bold,
              ),
              headerDecoration: const pw.BoxDecoration(
                color: PdfColors.grey300,
              ),
              cellStyle: const pw.TextStyle(fontSize: 7.5),
              cellAlignments: {3: pw.Alignment.centerRight},
              oddRowDecoration: const pw.BoxDecoration(color: _zebra),
              cellPadding: const pw.EdgeInsets.symmetric(
                horizontal: 5,
                vertical: 2.5,
              ),
              data: [
                for (final t in byMonth[month]!)
                  [
                    _date.format(t.date),
                    // Split rows: the Amount column shows the full debit
                    // while every total on the page counts only the share —
                    // without the annotation the statement doesn't add up
                    // from the artifact alone.
                    [
                      t.isSplit
                          ? '${t.category.label} '
                                '(split, own share ${_money.format(t.spendAmount)})'
                          : t.category.label,
                      // Why a Sep 30 row sits under October.
                      if (t.countIn != null)
                        'counts in ${DateFormat('d MMM').format(t.countIn!)}',
                    ].join(' · '),
                    // The user's own words only: Paid to and the note. Blank
                    // stays blank; the raw SMS body never leaves the app.
                    clip(
                      [
                        t.payee,
                        t.note,
                      ].where((s) => s.trim().isNotEmpty).join(' · '),
                    ),
                    '${t.type == TxType.income ? '+' : '-'}${_money.format(t.amount)}',
                  ],
              ],
            ),
          ],
        ],
      ),
    );
    return doc.save();
  }
}
