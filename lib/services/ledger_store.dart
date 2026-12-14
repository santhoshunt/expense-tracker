import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Preferences key whose presence says the ledger lives in its own files.
/// Absent, the preferences key [kLedgerPrefsKey] holds it, as before 2.4.0.
const String kLedgerMarkerKey = 'ledger_store_v1';
const String kLedgerMarkerValue = 'file';

/// Where the ledger lived up to 2.3.9, and the copy of its unreadable bytes.
const String kLedgerPrefsKey = 'transactions_v1';
const String kLedgerPrefsCorruptKey = 'transactions_v1_corrupt';

/// The files, all in one folder. A save first writes a temporary file named
/// `ledger.json.<epochMs>-<random>.tmp` ([LedgerStore.ledgerTempTime]).
const String kLedgerFile = 'ledger.json';
const String kLedgerBak = 'ledger.json.bak';
const String kLedgerPremigration = 'ledger.premigration.json';
const String kLedgerCorrupt = 'ledger.corrupt.json';
const String kLedgerUnreadable = 'ledger.json.unreadable';
const String kLedgerFromOlderPrefix = 'ledger.from_older_version.';

/// A valid `ledger.json` the move found holding other rows than the
/// preferences string and than the move copy, kept as
/// `ledger.before_move.<n>.json` before the string replaces it. Never read;
/// Delete all data removes it.
const String kLedgerBeforeMovePrefix = 'ledger.before_move.';

/// Present while a Delete all data on this folder is unfinished, across
/// launches. Holds the four bytes `owed`; only its presence counts. Not a
/// ledger file: never read as one, never counted, never swept.
const String kLedgerDeleteOwed = 'ledger.delete_owed';

/// The few file operations the store needs, so a test can stop or fail
/// them one call at a time.
abstract class LedgerFiles {
  /// The file's bytes, or null when there is no such file.
  Future<Uint8List?> read(String name);

  /// Writes [parts], one after another, as the whole file, flushes it to
  /// disk and closes it.
  Future<void> write(String name, List<Uint8List> parts);

  /// Renames [from] to [to], replacing a file already called [to].
  Future<void> rename(String from, String to);

  /// Copies [from] over [to].
  Future<void> copy(String from, String to);

  /// Deletes the file; nothing happens when there is none.
  Future<void> delete(String name);

  Future<bool> exists(String name);

  /// The names of the files in the folder.
  Future<List<String>> list();
}

/// Gives the files for the ledger kept beside [prefs]. Throws when the
/// folder cannot be reached.
typedef LedgerFilesSource =
    Future<LedgerFiles> Function(SharedPreferences prefs);

/// The files in a folder on disk.
class DiskLedgerFiles implements LedgerFiles {
  DiskLedgerFiles(this.dir);

  final Directory dir;

  File _file(String name) => File('${dir.path}${Platform.pathSeparator}$name');

  static DiskLedgerFiles? _app;

  /// The app's own folder, `ledger` under the application support folder
  /// (Android's `files`, which the backup rules exclude). Made on first use.
  static Future<LedgerFiles> app(SharedPreferences _) async {
    final known = _app;
    if (known != null) return known;
    final support = await getApplicationSupportDirectory();
    final dir = Directory('${support.path}${Platform.pathSeparator}ledger');
    await dir.create(recursive: true);
    return _app ??= DiskLedgerFiles(dir);
  }

  /// Forgets the folder [app] found, so a test can point it elsewhere.
  @visibleForTesting
  static void forgetAppFolder() => _app = null;

  @override
  Future<Uint8List?> read(String name) async {
    try {
      return await _file(name).readAsBytes();
    } on PathNotFoundException {
      return null;
    }
  }

  @override
  Future<void> write(String name, List<Uint8List> parts) async {
    final out = await _file(name).open(mode: FileMode.write);
    try {
      for (final part in parts) {
        await out.writeFrom(part);
      }
      await out.flush();
    } finally {
      await out.close();
    }
  }

  @override
  Future<void> rename(String from, String to) async {
    await _file(from).rename(_file(to).path);
  }

  @override
  Future<void> copy(String from, String to) async {
    await _file(from).copy(_file(to).path);
  }

  @override
  Future<void> delete(String name) async {
    try {
      await _file(name).delete();
    } on PathNotFoundException {
      // Already gone.
    }
  }

  @override
  Future<bool> exists(String name) => _file(name).exists();

  @override
  Future<List<String>> list() async => [
    await for (final e in dir.list())
      if (e is File) e.uri.pathSegments.last,
  ];
}

/// The files held in memory: what tests run on. Two sets made over one
/// [files] map share their contents.
class MemoryLedgerFiles implements LedgerFiles {
  MemoryLedgerFiles([Map<String, Uint8List>? files]) : files = files ?? {};

  final Map<String, Uint8List> files;

  @override
  Future<Uint8List?> read(String name) async {
    final bytes = files[name];
    return bytes == null ? null : Uint8List.fromList(bytes);
  }

  @override
  Future<void> write(String name, List<Uint8List> parts) async {
    final all = BytesBuilder();
    for (final part in parts) {
      all.add(part);
    }
    files[name] = all.takeBytes();
  }

  @override
  Future<void> rename(String from, String to) async {
    final bytes = files.remove(from);
    if (bytes == null) throw FileSystemException('No such file', from);
    files[to] = bytes;
  }

  @override
  Future<void> copy(String from, String to) async {
    final bytes = files[from];
    if (bytes == null) throw FileSystemException('No such file', from);
    files[to] = Uint8List.fromList(bytes);
  }

  @override
  Future<void> delete(String name) async {
    files.remove(name);
  }

  @override
  Future<bool> exists(String name) async => files.containsKey(name);

  @override
  Future<List<String>> list() async => files.keys.toList();
}

/// Runs jobs one at a time, in the order they were asked for. A job asked
/// for while none runs starts at once instead of waiting on an earlier,
/// finished future: one made in another zone (a test's fake clock) might
/// never deliver.
class _Lane {
  int _pending = 0;
  Future<void>? _tail;

  Future<T> run<T>(Future<T> Function() job) async {
    final before = _pending == 0 ? null : _tail;
    _pending++;
    final done = Completer<void>();
    _tail = done.future;
    try {
      if (before != null) await before;
      return await job();
    } finally {
      _pending--;
      done.complete();
    }
  }
}

/// Where this launch reads and saves the ledger.
enum LedgerMode {
  /// The preferences key, as up to 2.3.9: the files could not take it yet.
  legacy,

  /// The files.
  file,

  /// The files hold the ledger, or may, but cannot be reached or read:
  /// every save fails, so nothing is written over them.
  unreachable,
}

/// What [LedgerStore.open] found.
class LedgerRead {
  const LedgerRead({this.payload, this.failed = false, this.stale = false});

  /// The stored JSON array text, or null when there is none to decode.
  final String? payload;

  /// No readable copy: the 'transactions' load warning.
  final bool failed;

  /// Read from a copy other than `ledger.json` (the backup, a temporary
  /// file or the copy made at the move): rows saved after it are missing.
  /// The 'some transactions' load warning.
  final bool stale;
}

/// The transactions ledger in its own file, replaced whole on each save.
///
/// The marker [kLedgerMarkerKey] decides which store is authoritative:
/// absent, the preferences key [kLedgerPrefsKey]; present, the files.
///
/// A save writes a temporary file of its own, copies `ledger.json` to the
/// backup, then renames the temporary file over `ledger.json`; that one
/// rename is the save. So once `ledger.json` exists it is never missing and
/// never part written: an app stopped at any point reads the ledger before
/// the save or the one after it. Two engines saving at once each rename a
/// whole file, and the last rename wins: `ledger.json` holds one engine's
/// whole ledger and the other engine's save is lost, as two writers of the
/// preferences key lost one in 2.3.9.
///
/// Delete all data removes every older copy, then writes the empty ledger.
/// Until that has run through with every copy gone, the file
/// [kLedgerDeleteOwed] stays in the folder. Within the launch, the next
/// ledger save removes the older copies again and keeps no backup. A later
/// launch that finds the file finishes it at load, before it reads
/// anything ([_finishOwedDelete]): with `ledger.json` valid (or the
/// preferences string still the ledger) it removes the older copies, never
/// `ledger.json`, and the file once every copy is gone; with `ledger.json`
/// missing or damaged it removes only the file, since every copy may then
/// be needed and the user, seeing the warning and the rows, can delete
/// again. A delete stopped with the old ledger still whole shows the old
/// rows at that launch. After any load nothing is owed, so that launch's
/// saves are ordinary, and copies it sets aside are never swept by a
/// delete from an earlier launch. A delete finished at load leaves the
/// copies loads make, the quarantine copy and the unreadable copies, until
/// the next Delete all data.
class LedgerStore {
  LedgerStore(this._source);

  final LedgerFilesSource _source;

  LedgerMode? _mode;

  /// File mode with the marker not yet set: a fresh install, or one whose
  /// marker write failed. Each save tries again once the file reads back.
  bool _markerPending = false;

  SharedPreferences? _prefs;
  LedgerFiles? _files;

  /// This launch's load found the move copy beside a valid `ledger.json`
  /// and read the rows from that file, in file mode, with the marker set
  /// and no preferences string when it began: the move ran in an earlier
  /// launch, and [removeMoveCopy] may delete the copy.
  bool _moveCopyRemovable = false;

  /// The files a Delete all data in this launch started on and has not
  /// finished with ([clearForDeleteAll]; one from an earlier launch is
  /// finished at load instead, [_finishOwedDelete]). Until it is finished,
  /// each save through this store on those files first sweeps the older
  /// copies again ([_sweepCopies]) and, in file mode, keeps no backup, so
  /// the old rows never reach `ledger.json.bak`; a save that lands after a
  /// clean sweep finishes it ([_finishDelete]).
  LedgerFiles? _deleteOwedOn;

  /// This store's saves run one after another, in the order asked for.
  final _Lane _saves = _Lane();

  /// Within one isolate, file operations on one set of files never
  /// interleave, whichever store asks. Engines are separate isolates: these
  /// lanes do not reach across them (see the class comment).
  static final Expando<_Lane> _lanes = Expando('ledger file lane');

  static Future<T> _serial<T>(LedgerFiles files, Future<T> Function() job) =>
      (_lanes[files] ??= _Lane()).run(job);

  /// The time temporary file names carry, and the cleanup measures against.
  @visibleForTesting
  static DateTime Function() clock = DateTime.now;

  static final Random _random = Random();

  /// Temporary files younger than this are left alone at load: a live save
  /// (in another engine, stalled, or across a clock change) may still be
  /// about to rename one.
  static const Duration tempKeep = Duration(hours: 24);

  static final RegExp _tempName = RegExp(
    r'^(ledger\..+)\.(\d+)-[0-9a-f]+\.tmp$',
  );

  /// A temporary name of its own for writing [base].
  static String _newTempName(String base) {
    final rand = _random.nextInt(1 << 32).toRadixString(16).padLeft(8, '0');
    return '$base.${clock().millisecondsSinceEpoch}-$rand.tmp';
  }

  /// When the temporary file [name] was started, for any file the store
  /// writes through one; null when [name] is not such a file.
  static DateTime? tempTime(String name) {
    final m = _tempName.firstMatch(name);
    if (m == null) return null;
    return DateTime.fromMillisecondsSinceEpoch(int.parse(m.group(2)!));
  }

  /// As [tempTime], for a save of `ledger.json` only.
  static DateTime? ledgerTempTime(String name) {
    final m = _tempName.firstMatch(name);
    if (m == null || m.group(1) != kLedgerFile) return null;
    return DateTime.fromMillisecondsSinceEpoch(int.parse(m.group(2)!));
  }

  // --- File format -----------------------------------------------------------

  static final Uint32List _crcTable = () {
    final table = Uint32List(256);
    for (var n = 0; n < 256; n++) {
      var c = n;
      for (var k = 0; k < 8; k++) {
        c = (c & 1) != 0 ? 0xEDB88320 ^ (c >>> 1) : c >>> 1;
      }
      table[n] = c;
    }
    return table;
  }();

  /// CRC-32 (the zip and PNG one) of [bytes].
  static int crc32(Uint8List bytes) {
    final table = _crcTable;
    var c = 0xFFFFFFFF;
    final n = bytes.length;
    for (var i = 0; i < n; i++) {
      c = table[(c ^ bytes[i]) & 0xFF] ^ (c >>> 8);
    }
    return (c ^ 0xFFFFFFFF) & 0xFFFFFFFF;
  }

  static String _hex(int crc) => crc.toRadixString(16).padLeft(8, '0');

  /// `ledger.json`'s header line for [payload].
  static Uint8List header(Uint8List payload) => utf8.encode(
    '{"ledger":1,"bytes":${payload.length},'
    '"crc32":"${_hex(crc32(payload))}"}\n',
  );

  /// `ledger.json`'s bytes in one buffer: the header line, then [payload].
  /// Saves write the two parts without joining them.
  static Uint8List frame(List<int> payload) {
    final bytes = payload is Uint8List ? payload : Uint8List.fromList(payload);
    return (BytesBuilder(copy: false)
          ..add(header(bytes))
          ..add(bytes))
        .takeBytes();
  }

  /// The payload of a valid file, or null: the header must parse, name
  /// version 1, and give the payload's length and checksum.
  static Uint8List? payloadOf(Uint8List? file) {
    if (file == null) return null;
    final end = file.indexOf(10);
    if (end < 0) return null;
    try {
      final header = jsonDecode(
        utf8.decode(Uint8List.sublistView(file, 0, end)),
      );
      if (header is! Map ||
          header['ledger'] != 1 ||
          header['bytes'] is! int ||
          header['crc32'] is! String) {
        return null;
      }
      final payload = Uint8List.sublistView(file, end + 1);
      if (payload.length != header['bytes']) return null;
      if (header['crc32'] != _hex(crc32(payload))) return null;
      return payload;
    } catch (_) {
      return null;
    }
  }

  static String? _text(Uint8List? bytes) {
    if (bytes == null) return null;
    try {
      return utf8.decode(bytes);
    } catch (_) {
      return null;
    }
  }

  static bool _same(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  /// [_same], with a missing file never the same.
  static bool _sameAs(List<int>? a, List<int> b) => a != null && _same(a, b);

  /// [raw] as UTF-8, or null when it would not come back the same: a string
  /// holding a lone surrogate half cannot be kept byte for byte.
  static Uint8List? _exactBytes(String raw) {
    final bytes = utf8.encode(raw);
    return utf8.decode(bytes, allowMalformed: true) == raw ? bytes : null;
  }

  // --- Load ------------------------------------------------------------------

  /// Decides this launch's mode, moves the ledger out of preferences when
  /// it is still there, and returns what to decode. Never throws for a
  /// file failure: one that hides the ledger comes back as [LedgerRead.failed].
  Future<LedgerRead> open(SharedPreferences prefs) async {
    _prefs = prefs;
    _files = null;
    _markerPending = false;
    _moveCopyRemovable = false;
    final LedgerFiles files;
    try {
      files = await _source(prefs);
    } catch (_) {
      // The folder cannot be reached. Before the move, preferences still
      // hold the ledger: this launch keeps using them and the move waits
      // for the next one. After it, nothing may look like an empty ledger.
      if (prefs.containsKey(kLedgerMarkerKey)) {
        _mode = LedgerMode.unreachable;
        return const LedgerRead(failed: true);
      }
      _mode = LedgerMode.legacy;
      return LedgerRead(payload: prefs.getString(kLedgerPrefsKey));
    }
    _files = files;
    return _serial(files, () => _resolve(prefs, files));
  }

  Future<LedgerRead> _resolve(
    SharedPreferences prefs,
    LedgerFiles files,
  ) async {
    final raw = prefs.getString(kLedgerPrefsKey);
    final marker = prefs.containsKey(kLedgerMarkerKey);
    await _finishOwedDelete(files, filesAreLedger: marker || raw == null);
    if (!marker && raw != null) {
      // The preferences string wins over any file an interrupted move
      // left behind.
      if (await _migrate(prefs, files, raw)) {
        _mode = LedgerMode.file;
        await _moveCorruptKey(prefs, files);
      } else {
        _mode = LedgerMode.legacy;
      }
      return LedgerRead(payload: raw);
    }
    if (marker) {
      // A preferences string after the move is a leftover, or came back
      // with an older app version.
      if (raw != null) await _settleLeftover(prefs, files, raw);
      await _moveCorruptKey(prefs, files);
    }
    (String, bool, String)? found;
    final bool unreadable;
    try {
      found = await _readCandidates(files);
      // Ledger files exist but none reads. With the marker set the ledger
      // has moved, so a missing file counts as unreadable too.
      unreadable = found == null && (marker || await _hasLedgerFiles(files));
      if (found != null && !marker && found.$3 != kLedgerFile) {
        found = await _promoteFirstSave(files, found);
      }
    } catch (_) {
      // A file operation that throws is a storage fault: never an empty
      // ledger that looks whole, and nothing written over it.
      _mode = LedgerMode.unreachable;
      return const LedgerRead(failed: true);
    }
    // The launch that moves, or adopts files with no marker, has not yet
    // shown that ledger.json loads; a leftover string is told apart from
    // the copy by comparing the two ([_settleLeftover]).
    if (!marker || raw != null) _moveCopyRemovable = false;
    _mode = LedgerMode.file;
    if (found == null) {
      // Unreadable content warns but never locks the app: the unreadable
      // ledger.json is kept aside, and the first save writes a new one
      // (setting the marker when absent), as 2.3.9 saved over an
      // undecodable preferences string. With no ledger files at all this
      // is a fresh install, written at its first save.
      _markerPending = !marker;
      return unreadable ? const LedgerRead(failed: true) : const LedgerRead();
    }
    if (!marker) {
      // A save landed but its marker did not: the copy found is adopted.
      _markerPending = !await _setMarker(prefs);
      if (!_markerPending) await _moveCorruptKey(prefs, files);
    }
    return LedgerRead(payload: found.$1, stale: found.$2);
  }

  /// A Delete all data an earlier launch did not finish ([kLedgerDeleteOwed]
  /// is in the folder) is finished here, before the load reads anything.
  /// With `ledger.json` valid, or the files not the ledger this launch
  /// ([filesAreLedger] false: the preferences string still is), the older
  /// copies go (never `ledger.json`; with the string the ledger, not the
  /// move copy either, which the move about to run rewrites and needs to
  /// know its own earlier output by), and the file goes once every copy
  /// this sweep is responsible for has. The copies a load makes, the
  /// quarantine copy and the unreadable copies, are never swept here (an
  /// owed file that outlives a launch must not reach the copies that
  /// launch's load made); Delete all data itself and this launch's owed
  /// saves still remove them. Otherwise (`ledger.json` missing or damaged)
  /// nothing is swept: keeping every copy matters more than finishing the
  /// delete, so only the file goes. Never throws.
  static Future<void> _finishOwedDelete(
    LedgerFiles files, {
    required bool filesAreLedger,
  }) async {
    try {
      if (!await files.exists(kLedgerDeleteOwed)) return;
      final sweep =
          !filesAreLedger || payloadOf(await files.read(kLedgerFile)) != null;
      if (sweep &&
          !await _sweepCopies(
            files,
            legacy: false,
            keepMoveCopy: !filesAreLedger,
            keepLoadCopies: true,
          )) {
        return;
      }
      await _quietDelete(files, kLedgerDeleteOwed);
    } catch (_) {}
  }

  /// Before the marker is set, a valid temporary file that is the only
  /// ledger file (no `ledger.json`, backup, move copy or unreadable copy
  /// exists) is a fresh install's first save stopped before its rename:
  /// nothing was lost, so it becomes `ledger.json`, with no warning. Any
  /// other candidate comes back unchanged.
  static Future<(String, bool, String)> _promoteFirstSave(
    LedgerFiles files,
    (String, bool, String) found,
  ) async {
    if (ledgerTempTime(found.$3) == null) return found;
    if (await _hasLedgerFiles(files)) return found;
    try {
      await files.rename(found.$3, kLedgerFile);
    } catch (_) {
      // Left as it was: read from the temporary file, with the warning.
      return found;
    }
    return (found.$1, false, kLedgerFile);
  }

  /// Whether a ledger file other than a temporary one exists.
  static Future<bool> _hasLedgerFiles(LedgerFiles files) async {
    for (final name in await files.list()) {
      if (name == kLedgerFile ||
          name == kLedgerBak ||
          name == kLedgerPremigration ||
          name.startsWith(kLedgerUnreadable)) {
        return true;
      }
    }
    return false;
  }

  /// The first valid copy, whether it is one other than `ledger.json`, and
  /// its file name: `ledger.json`, the backup, the newest temporary file
  /// (read only here), the copy made at the move. Null when none is valid.
  /// A temporary file never wins over `ledger.json` or the backup, so a
  /// save that failed does not appear on the next launch. The move copy
  /// stays last in this order for as long as it exists: just after the
  /// move it is the only other copy.
  Future<(String, bool, String)?> _readCandidates(LedgerFiles files) async {
    final names = await files.list();
    final current = await files.read(kLedgerFile);
    final currentText = _text(payloadOf(current));
    if (currentText != null) {
      await _dropOldTemps(files, names);
      _moveCopyRemovable = names.contains(kLedgerPremigration);
      return (currentText, false, kLedgerFile);
    }
    String? text;
    var from = kLedgerBak;
    text = _text(payloadOf(await files.read(kLedgerBak)));
    if (text == null) {
      final temps = [
        for (final n in names)
          if (ledgerTempTime(n) != null) n,
      ]..sort((a, b) => ledgerTempTime(b)!.compareTo(ledgerTempTime(a)!));
      for (final name in temps) {
        text = _text(payloadOf(await files.read(name)));
        if (text != null) {
          from = name;
          break;
        }
      }
    }
    if (text == null) {
      final pre = await files.read(kLedgerPremigration);
      final preText = pre == null || pre.isEmpty ? null : _text(pre);
      if (preText != null && _isJsonArray(preText)) {
        text = preText;
        from = kLedgerPremigration;
      }
    }
    // An unreadable ledger.json is kept aside, never deleted by a load,
    // before a later copy is used or a save writes a new one.
    if (current != null) await _setAside(files);
    return text == null ? null : (text, true, from);
  }

  /// With `ledger.json` valid, temporary files older than [tempKeep] are
  /// left from saves that never finished. Younger ones may be another
  /// engine's save in progress and stay. Best effort.
  static Future<void> _dropOldTemps(
    LedgerFiles files,
    List<String> names,
  ) async {
    final cutoff = clock().subtract(tempKeep);
    for (final name in names) {
      final at = tempTime(name);
      if (at == null || !at.isBefore(cutoff)) continue;
      try {
        await files.delete(name);
      } catch (_) {}
    }
  }

  static bool _isJsonArray(String text) {
    try {
      return jsonDecode(text) is List;
    } catch (_) {
      return false;
    }
  }

  /// Renames an unreadable `ledger.json` to [kLedgerUnreadable], or, when
  /// one is already there, to a name of its own, so neither is lost.
  Future<void> _setAside(LedgerFiles files) async {
    var name = kLedgerUnreadable;
    if (await files.exists(name)) {
      name = await _freeName(files, (n) => '$kLedgerUnreadable.$n');
    }
    await files.rename(kLedgerFile, name);
  }

  static Future<String> _freeName(
    LedgerFiles files,
    String Function(int n) nameFor,
  ) async {
    var n = clock().millisecondsSinceEpoch;
    while (await files.exists(nameFor(n))) {
      n++;
    }
    return nameFor(n);
  }

  /// The move out of preferences. True once the marker is set; false
  /// leaves `transactions_v1` untouched for this launch to keep using, and
  /// the next launch starts again.
  Future<bool> _migrate(
    SharedPreferences prefs,
    LedgerFiles files,
    String raw,
  ) async {
    var markerTried = false;
    try {
      final bytes = _exactBytes(raw);
      if (bytes == null) return false;
      // 0. A valid ledger.json holding other rows (a launch that saved to
      // the files and then lost the marker) is kept in a file of its own:
      // the string still wins, and the file is never saved over. One equal
      // to the move copy is an earlier move's own output, which the string
      // has moved on from: it goes to the backup at once, as 2.4.0 put it
      // there, before step 1 rewrites the move copy, so a stop later in
      // this move cannot leave it to be set aside on the next launch.
      final current = payloadOf(await files.read(kLedgerFile));
      if (current != null && !_same(current, bytes)) {
        if (_sameAs(await files.read(kLedgerPremigration), current)) {
          await files.rename(kLedgerFile, kLedgerBak);
        } else {
          final name = await _freeName(
            files,
            (n) => '$kLedgerBeforeMovePrefix$n.json',
          );
          await files.rename(kLedgerFile, name);
        }
      }
      // 1. The string as it is, kept until a later launch has loaded
      // ledger.json whole ([removeMoveCopy]).
      await _writeReplacing(files, kLedgerPremigration, bytes);
      // 2. The ledger file, rows as stored, none re-encoded.
      await _saveSequence(files, bytes);
      // 3. Both read back the same.
      final pre = await files.read(kLedgerPremigration);
      final saved = payloadOf(await files.read(kLedgerFile));
      if (pre == null || saved == null) return false;
      if (!_same(pre, bytes) || !_same(saved, bytes)) return false;
      // 4. The files are authoritative from here.
      markerTried = true;
      if (!await prefs.setString(kLedgerMarkerKey, kLedgerMarkerValue)) {
        throw StateError('The ledger marker was not saved');
      }
    } catch (_) {
      // Android keeps a refused write in memory, and the next write of any
      // key would take it to disk: it is taken back (in memory, whatever
      // the answer), so this launch's saves to preferences stay
      // authoritative.
      if (markerTried) {
        try {
          await prefs.remove(kLedgerMarkerKey);
        } catch (_) {}
      }
      return false;
    }
    // 5. A key left behind here is removed on the next launch.
    try {
      await prefs.remove(kLedgerPrefsKey);
    } catch (_) {}
    return true;
  }

  /// Step 6 of the move, repeated on every load until it completes: the
  /// preferences copy of unreadable ledger bytes goes to its file.
  Future<void> _moveCorruptKey(
    SharedPreferences prefs,
    LedgerFiles files,
  ) async {
    try {
      final copy = prefs.getString(kLedgerPrefsCorruptKey);
      if (copy == null) return;
      final bytes = _exactBytes(copy);
      if (bytes == null) return;
      if (!await files.exists(kLedgerCorrupt)) {
        await _writeReplacing(files, kLedgerCorrupt, bytes);
      }
      final back = await files.read(kLedgerCorrupt);
      // A different copy already in the file keeps this one in preferences.
      if (back != null && _same(back, bytes)) {
        await prefs.remove(kLedgerPrefsCorruptKey);
      }
    } catch (_) {}
  }

  /// A `transactions_v1` string found after the move: the leftover of a
  /// move cut short goes; any other string (an older app version was put
  /// back over this one) is kept in a file of its own first. The files win
  /// either way.
  Future<void> _settleLeftover(
    SharedPreferences prefs,
    LedgerFiles files,
    String raw,
  ) async {
    try {
      final bytes = _exactBytes(raw);
      if (bytes == null) return;
      final pre = await files.read(kLedgerPremigration);
      if (pre != null && _same(pre, bytes)) {
        await prefs.remove(kLedgerPrefsKey);
        return;
      }
      final name = await _freeName(
        files,
        (n) => '$kLedgerFromOlderPrefix$n.json',
      );
      await _writeReplacing(files, name, bytes);
      final back = await files.read(name);
      if (back != null && _same(back, bytes)) {
        await prefs.remove(kLedgerPrefsKey);
      }
    } catch (_) {}
  }

  Future<bool> _setMarker(SharedPreferences prefs) async {
    try {
      return await prefs.setString(kLedgerMarkerKey, kLedgerMarkerValue);
    } catch (_) {
      return false;
    }
  }

  // --- Save ------------------------------------------------------------------

  static Future<void> _quietDelete(LedgerFiles files, String name) async {
    try {
      await files.delete(name);
    } catch (_) {}
  }

  /// Writes [name] whole through a temporary file of its own and a rename.
  /// A failure deletes that temporary file and throws.
  static Future<void> _writeReplacing(
    LedgerFiles files,
    String name,
    Uint8List bytes,
  ) async {
    final tmp = _newTempName(name);
    try {
      await files.write(tmp, [bytes]);
      await files.rename(tmp, name);
    } catch (_) {
      await _quietDelete(files, tmp);
      rethrow;
    }
  }

  /// The save sequence: the new file in full under a temporary name of its
  /// own; the current `ledger.json` copied to the backup ([backup], best
  /// effort); then the one rename that is the save. A failed write or
  /// rename deletes the temporary file and throws.
  static Future<void> _saveSequence(
    LedgerFiles files,
    Uint8List payload, {
    bool backup = true,
  }) async {
    final tmp = _newTempName(kLedgerFile);
    try {
      await files.write(tmp, [header(payload), payload]);
    } catch (_) {
      await _quietDelete(files, tmp);
      rethrow;
    }
    if (backup) {
      try {
        if (await files.exists(kLedgerFile)) {
          await files.copy(kLedgerFile, kLedgerBak);
        }
      } catch (_) {}
    }
    try {
      await files.rename(tmp, kLedgerFile);
    } catch (_) {
      await _quietDelete(files, tmp);
      rethrow;
    }
  }

  /// Saves [blob], the ledger's JSON array. Completes true once it is
  /// stored; a failure comes back as false (preferences) or a throw (files),
  /// both of which the caller treats as a failed save. A store not opened
  /// yet (a save before any load) is opened first.
  Future<bool> save(SharedPreferences prefs, String blob) =>
      _saves.run(() => _saveNow(prefs, blob));

  Future<bool> _saveNow(SharedPreferences prefs, String blob) async {
    if (_mode == null || !identical(prefs, _prefs)) await open(prefs);
    // A Delete all data not finished on these files is finished first.
    final owedOn = _files != null && identical(_deleteOwedOn, _files)
        ? _files
        : null;
    final owed = owedOn != null;
    switch (_mode!) {
      case LedgerMode.legacy:
        if (owedOn == null) return prefs.setString(kLedgerPrefsKey, blob);
        final clean = await _serial(
          owedOn,
          () => _sweepCopies(owedOn, legacy: true),
        );
        final saved = await prefs.setString(kLedgerPrefsKey, blob);
        if (saved && clean) {
          await _serial(owedOn, () => _finishDelete(owedOn));
        }
        return saved;
      case LedgerMode.unreachable:
        throw StateError('The ledger store cannot be reached');
      case LedgerMode.file:
        break;
    }
    final files = _files!;
    final bytes = utf8.encode(blob);
    return _serial(files, () async {
      final clean = !owed || await _sweepCopies(files, legacy: false);
      await _saveSequence(files, bytes, backup: !owed);
      if (_markerPending) {
        final back = payloadOf(await files.read(kLedgerFile));
        if (back == null || !_same(back, bytes)) {
          throw StateError('The saved ledger did not read back');
        }
        _markerPending = !await _setMarker(prefs);
      }
      if (owed && clean) await _finishDelete(files);
      return true;
    });
  }

  /// Ends the Delete all data owed on [files] (run in their lane): the
  /// file [kLedgerDeleteOwed] goes, best effort (one that stays makes the
  /// next launch sweep once more), and so does the state in memory.
  Future<void> _finishDelete(LedgerFiles files) async {
    await _quietDelete(files, kLedgerDeleteOwed);
    _deleteOwedOn = null;
  }

  /// Keeps [raw], ledger bytes that did not decode whole, where this
  /// launch's ledger lives.
  Future<void> quarantine(SharedPreferences prefs, String raw) async {
    switch (_mode) {
      case LedgerMode.file:
        final files = _files!;
        await _serial(
          files,
          () => _writeReplacing(files, kLedgerCorrupt, utf8.encode(raw)),
        );
      case LedgerMode.unreachable:
        return;
      case LedgerMode.legacy || null:
        await prefs.setString(kLedgerPrefsCorruptKey, raw);
    }
  }

  /// Removes the file copy of unreadable ledger bytes (the preferences copy
  /// is the caller's). Best effort.
  Future<void> removeCorrupt() async {
    final files = _files;
    if (_mode != LedgerMode.file || files == null) return;
    try {
      await _serial(files, () => files.delete(kLedgerCorrupt));
    } catch (_) {}
  }

  /// Deletes the move copy once this launch's load has shown, after an
  /// earlier launch's move, that `ledger.json` loads ([_moveCopyRemovable]);
  /// the caller asks only when every row also decoded. The copy goes only
  /// when [wholeRows] answers true for its text: a JSON array whose every
  /// entry decodes as a row. It is the one ledger file not written from
  /// decoded rows, so any other copy stays, as every damaged copy does: a
  /// row it alone holds, or a load that found nothing readable since, may
  /// have left a `ledger.json` that does not hold all of it. Best effort:
  /// one that stays is tried again by a later launch. No file call when
  /// the load did not list the copy.
  Future<void> removeMoveCopy(bool Function(String text) wholeRows) async {
    final files = _files;
    if (!_moveCopyRemovable || _mode != LedgerMode.file || files == null) {
      return;
    }
    _moveCopyRemovable = false;
    try {
      await _serial(files, () async {
        final pre = await files.read(kLedgerPremigration);
        final text = pre == null || pre.isEmpty ? null : _text(pre);
        if (text != null && wholeRows(text)) {
          await files.delete(kLedgerPremigration);
        }
      });
    } catch (_) {}
  }

  /// Deletes every older copy of the ledger (each holds bank alert text)
  /// and every temporary file; in [legacy] mode `ledger.json` too, with
  /// [keepMoveCopy] not the move copy, and with [keepLoadCopies] not the
  /// copies a load makes (the quarantine copy and the unreadable copies).
  /// Throws when the folder cannot be listed. A copy that would not delete
  /// stays, and the answer is false.
  static Future<bool> _sweepCopies(
    LedgerFiles files, {
    required bool legacy,
    bool keepMoveCopy = false,
    bool keepLoadCopies = false,
  }) async {
    var clean = true;
    for (final name in await files.list()) {
      if (name == kLedgerBak ||
          (name == kLedgerPremigration && !keepMoveCopy) ||
          (name == kLedgerCorrupt && !keepLoadCopies) ||
          (name.startsWith(kLedgerUnreadable) && !keepLoadCopies) ||
          name.startsWith(kLedgerFromOlderPrefix) ||
          name.startsWith(kLedgerBeforeMovePrefix) ||
          (name.startsWith('ledger.') && name.endsWith('.tmp')) ||
          (legacy && name == kLedgerFile)) {
        try {
          await files.delete(name);
        } catch (_) {
          clean = false;
        }
      }
    }
    return clean;
  }

  /// Delete all data's part of the files, as one job in the store's lanes,
  /// so no other save of this engine runs inside it: every older copy goes
  /// and every temporary file ([_sweepCopies]); then, in file mode, the
  /// empty `ledger.json` is written with no backup copy. In legacy mode
  /// `ledger.json` goes too and the caller saves the empty preferences
  /// string. Throws when the folder cannot be listed or the empty ledger
  /// could not be written. Until this job has run through with every copy
  /// gone, the file [kLedgerDeleteOwed] stays (written first, best effort):
  /// the next ledger save of this launch repeats the sweep and keeps no
  /// backup ([_deleteOwedOn]), and a later launch finishes it at load
  /// ([_finishOwedDelete]), so the old rows are not copied anywhere.
  Future<void> clearForDeleteAll(SharedPreferences prefs) =>
      _saves.run(() async {
        if (_mode == null || !identical(prefs, _prefs)) await open(prefs);
        final files = _files;
        if (files == null || _mode == LedgerMode.unreachable) return;
        final legacy = _mode == LedgerMode.legacy;
        _deleteOwedOn = files;
        await _serial(files, () async {
          try {
            await files.write(kLedgerDeleteOwed, [utf8.encode('owed')]);
          } catch (_) {
            // This launch still finishes it from memory.
          }
          final clean = await _sweepCopies(files, legacy: legacy);
          if (!legacy) {
            await _saveSequence(files, utf8.encode('[]'), backup: false);
          }
          if (clean) await _finishDelete(files);
        });
      });
}
