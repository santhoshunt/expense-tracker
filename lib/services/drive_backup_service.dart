import 'dart:async' show TimeoutException;
import 'dart:convert';
import 'dart:io';
import 'dart:math' show Random;
import 'dart:typed_data' show BytesBuilder;

import 'package:flutter/foundation.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:google_sign_in_platform_interface/google_sign_in_platform_interface.dart';
import 'package:googleapis/drive/v3.dart' as drive;
import 'package:googleapis_auth/googleapis_auth.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../providers/finance_provider.dart';
import '../utils/format.dart';
import 'backup_crypto.dart';

/// Gzips the backup map. Top-level so [compute] can ship it to a worker
/// isolate — a full ledger is ~4 MB of JSON, ~10x smaller gzipped.
Uint8List encodeBackupGz(Map<String, dynamic> data) =>
    Uint8List.fromList(gzip.encode(utf8.encode(jsonEncode(data))));

/// Inverse of [encodeBackupGz]. Throws [FormatException] on anything that
/// isn't a gzipped JSON object.
Map<String, dynamic> decodeBackupGz(Uint8List bytes) {
  final List<int> raw;
  try {
    raw = gzip.decode(bytes);
  } catch (_) {
    throw const FormatException('Not a gzip backup file');
  }
  final decoded = jsonDecode(utf8.decode(raw));
  if (decoded is! Map<String, dynamic>) {
    throw const FormatException('Not an Expense Tracker backup file');
  }
  return decoded;
}

/// A downloaded cloud backup: the parsed payload plus when it was uploaded,
/// so the confirm UI can say which backup is about to be imported.
class CloudBackup {
  final Map<String, dynamic> data;
  final DateTime createdAt;
  final String name;

  const CloudBackup({
    required this.data,
    required this.createdAt,
    required this.name,
  });
}

/// Shown when Drive access has to be granted again (revoked, or a 6.x
/// connection Android didn't carry over). Settings offers Reconnect for it.
const kDriveReconnectMessage =
    'Reconnect Google Drive in Settings to keep backing up.';

/// Recorded when a scheduled backup was due but skipped because a stored
/// collection did not load in full. A successful upload clears it, as it
/// clears any other recorded failure.
const kDriveBackupsPausedMessage =
    'Backups are paused: some data did not load. Restore from a backup, or '
    'use Back up now.';

/// Recorded when a scheduled backup was due on an install that has never
/// uploaded, into a folder that already holds another phone's backups. A
/// short new ledger would otherwise become the newest backup and push the
/// old phone's toward pruning. A restore from Drive or Back up now clears it.
const kDriveOtherPhoneMessage =
    'Backups from another phone are in this Drive folder. Restore one from '
    'Data, Import, From Google Drive, or use Back up now to start backing up '
    'this phone.';

/// What a failed Drive request shows, each with what to do next.
const kDriveOfflineMessage = 'No internet connection. Connect and try again.';
const kDriveFullMessage =
    'Your Google Drive is full. Free up space there, then try again.';
const kDriveRefusedMessage =
    'Google Drive did not allow this. Disconnect Google Drive here, then '
    'connect it again and allow access.';
const kDriveFolderGoneMessage =
    'The backup folder is gone from Google Drive. Try again to make a new one.';
const kDriveBackupGoneMessage =
    'This backup is no longer in Google Drive. Choose another one.';
const kDriveBusyMessage = 'Google Drive is busy. Try again in a few minutes.';
const kDriveUnknownMessage = 'Something went wrong. Try again later.';

/// None of a phone's backups could be read.
const kDriveBackupsUnreadableMessage =
    "None of these backups can be read. Choose another phone's, or import a "
    'backup file.';

const _kDriveCancelled = 'Google Drive access was cancelled.';
const _kDriveNotSetUp =
    "Google Drive access isn't set up for this build of the app.";
const _kDriveNotGranted = "Google Drive access didn't go through. Try again.";
const _kDriveNoAccountName =
    "Couldn't read which Google account was connected.";

/// Every reason a backup attempt records. A build before 3.0.0 recorded the
/// error's own text, which [DriveBackupService.lastError] does not show.
const _kDriveReasons = {
  kDriveReconnectMessage,
  kDriveBackupsPausedMessage,
  kDriveOtherPhoneMessage,
  kDriveOfflineMessage,
  kDriveFullMessage,
  kDriveRefusedMessage,
  kDriveFolderGoneMessage,
  kDriveBusyMessage,
  kDriveUnknownMessage,
  _kDriveCancelled,
  _kDriveNotSetUp,
  _kDriveNotGranted,
  _kDriveNoAccountName,
};

/// Why a Drive request failed and what to do next, in plain words; null for
/// an error that did not come from Drive or the connection. [gone] is what a
/// missing file means where it was asked for. The error's own text belongs
/// in the debug log only.
String? driveErrorText(
  Object error, {
  String gone = kDriveFolderGoneMessage,
}) => switch (error) {
  DriveAuthException(:final message) => message,
  AccessDeniedException() ||
  drive.DetailedApiRequestError(status: 401) => kDriveReconnectMessage,
  drive.DetailedApiRequestError(status: 404) => gone,
  // Google answers 403 for a full Drive, too many requests and a refusal
  // alike; the reason tells them apart.
  drive.DetailedApiRequestError(status: 403, :final errors) => switch ({
    for (final e in errors) ?e.reason?.toLowerCase(),
  }) {
    final r when r.any((x) => x.contains('storagequota')) => kDriveFullMessage,
    final r when r.any((x) => x.contains('limitexceeded')) => kDriveBusyMessage,
    _ => kDriveRefusedMessage,
  },
  drive.DetailedApiRequestError(:final status?)
      when status == 408 || status == 429 || status >= 500 =>
    kDriveBusyMessage,
  drive.ApiRequestError() => kDriveUnknownMessage,
  http.ClientException() ||
  SocketException() ||
  TlsException() ||
  HttpException() ||
  TimeoutException() => kDriveOfflineMessage,
  _ => null,
};

/// One phone's backups in the Drive folder, newest first: this install's,
/// another install's, or the earlier ones made before backups carried an
/// install id ([installId] null).
class DriveBackupGroup {
  final String? installId;
  final bool mine;
  final List<drive.File> files;

  const DriveBackupGroup({
    required this.installId,
    required this.mine,
    required this.files,
  });

  /// The name the install gave its newest backup; a rename shows from the
  /// next backup on.
  String? get name => files.first.appProperties?['name'];

  DateTime? get newestAt => files.first.createdTime?.toLocal();

  /// Transactions in the newest backup; null for earlier backups.
  int? get newestCount =>
      int.tryParse(files.first.appProperties?['count'] ?? '');

  /// This group without the files whose ids are in [ids], or null when
  /// none is left.
  DriveBackupGroup? without(Set<String> ids) {
    final left = [
      for (final f in files)
        if (!ids.contains(f.id)) f,
    ];
    return left.isEmpty
        ? null
        : DriveBackupGroup(installId: installId, mine: mine, files: left);
  }
}

/// An older backup of a group that a typed passphrase opened after the
/// newest protected one did not. Nothing is restored until the user says.
class OlderDriveBackup {
  final UnlockedBackup unlocked;

  /// When the backup was made: its envelope's date, else Drive's upload
  /// time.
  final DateTime? madeAt;
  final String name;

  const OlderDriveBackup({
    required this.unlocked,
    required this.madeAt,
    required this.name,
  });
}

/// Why Drive access could not be had. [message] is shown as is.
class DriveAuthException implements Exception {
  final String message;
  const DriveAuthException(this.message);
  @override
  String toString() => message;
}

/// Drive access tokens, behind a seam so tests can fake Google.
abstract class DriveAuth {
  /// A token for [scopes] without any UI, or null when the user has to
  /// grant access first. [email] pins the account; without it Google Play
  /// services picks one.
  Future<String?> silentToken(List<String> scopes, {String? email});

  /// Asks the user (account picker, then consent; with [email], that
  /// account's consent only). Throws [DriveAuthException] when cancelled
  /// or refused. Only from a tap.
  Future<String> interactiveToken(List<String> scopes, {String? email});

  /// Drops a token Google rejected, so the next request gets a fresh one.
  Future<void> forget(String accessToken);

  Future<void> signOut();
}

/// [DriveAuth] over google_sign_in 7's authorization client. Authorization
/// only, no sign-in: that needs just the Android OAuth client (package +
/// signing SHA-1), not the Web client ID a Credential Manager sign-in does.
class GoogleDriveAuth implements DriveAuth {
  Future<void>? _init;

  Future<void> _ready() =>
      _init ??= GoogleSignIn.instance.initialize().catchError((Object e) {
        _init = null; // retry next time rather than cache the failure
        throw e;
      });

  static const _cancelled = DriveAuthException(_kDriveCancelled);
  static const _notSetUp = DriveAuthException(_kDriveNotSetUp);

  /// Android's authorize path reports most failures as unknownError with
  /// the Play services status code in the text ("SDK reported an
  /// exception: 16: ..."): 16 is CANCELED, 10 DEVELOPER_ERROR (the OAuth
  /// client's package or signing SHA-1 doesn't match this build), 7
  /// NETWORK_ERROR and 15 TIMEOUT.
  @visibleForTesting
  static DriveAuthException mapped(GoogleSignInException e) {
    switch (e.code) {
      case GoogleSignInExceptionCode.canceled:
      case GoogleSignInExceptionCode.interrupted:
        return _cancelled;
      case GoogleSignInExceptionCode.clientConfigurationError:
      case GoogleSignInExceptionCode.providerConfigurationError:
        return _notSetUp;
      default:
        final status = RegExp(
          r'exception: (\d+)',
        ).firstMatch(e.description ?? '')?.group(1);
        if (status == '16') return _cancelled;
        if (status == '10') return _notSetUp;
        debugPrint('Google Drive authorization failed: ${e.description}');
        return status == '7' || status == '15'
            ? const DriveAuthException(kDriveOfflineMessage)
            : const DriveAuthException(_kDriveNotGranted);
    }
  }

  /// Through the platform interface rather than
  /// `GoogleSignIn.instance.authorizationClient`, whose requests never name
  /// an account: without one, Play services picks the app's default
  /// account, which only a (never used) Credential Manager sign-in sets.
  Future<String?> _authorize(
    List<String> scopes, {
    required String? email,
    required bool prompt,
  }) async {
    await _ready();
    try {
      final data = await GoogleSignInPlatform.instance
          .clientAuthorizationTokensForScopes(
            ClientAuthorizationTokensForScopesParameters(
              request: AuthorizationRequestDetails(
                scopes: scopes,
                userId: null,
                email: email,
                promptIfUnauthorized: prompt,
              ),
            ),
          );
      return data?.accessToken;
    } on GoogleSignInException catch (e) {
      throw mapped(e);
    }
  }

  @override
  Future<String?> silentToken(List<String> scopes, {String? email}) =>
      _authorize(scopes, email: email, prompt: false);

  @override
  Future<String> interactiveToken(List<String> scopes, {String? email}) async {
    final token = await _authorize(scopes, email: email, prompt: true);
    if (token == null) throw _cancelled;
    return token;
  }

  @override
  Future<void> forget(String accessToken) async {
    try {
      await _ready();
      await GoogleSignIn.instance.authorizationClient.clearAuthorizationToken(
        accessToken: accessToken,
      );
    } catch (_) {
      // Best effort: an unusable token simply fails again.
    }
  }

  @override
  Future<void> signOut() async {
    try {
      await _ready();
      await GoogleSignIn.instance.signOut();
    } catch (_) {
      // Nothing signed in, or no plugin (tests).
    }
  }
}

/// Google Drive backup: daily/weekly/monthly auto-upload of the JSON backup
/// (gzipped) into a visible "Expense Tracker Backups" folder in My Drive,
/// plus restore of a phone's newest one. Each file carries the install
/// that made it, so each phone prunes only its own.
///
/// Prerequisites (one-time, Google Cloud Console):
///  1. A project with the Drive API enabled and an OAuth consent screen
///     listing the user's account.
///  2. An Android OAuth client for applicationId
///     `com.fabletest.expense_tracker` registered with the signing SHA-1
///     (release keystore, plus the debug keystore for `flutter run`).
///     No google-services.json and no Web client ID: the app asks only for
///     Drive access, never a Google sign-in. A missing or mismatched client
///     shows as "isn't set up for this build".
///
/// Scope is `drive.file`: the app can only see files it created — enough to
/// manage its folder and backups, and that access survives reinstalls
/// (identity is the OAuth client, not the install).
///
/// google_sign_in 7 keeps no signed-in user, so "connected" is the email
/// stored at connect time. A connection made by 6.x (before 1.21) is
/// adopted silently on first use when Android still holds the grant.
class DriveBackupService {
  static const _freqKey = 'drive_backup_frequency';
  static const _lastKey = 'drive_last_backup_at';
  static const _folderIdKey = 'drive_backup_folder_id';
  static const _lastErrorKey = 'drive_last_error';
  static const _emailKey = 'drive_connected_email';
  // This install's own marks, kept out of backups so a restore on another
  // phone never copies them.
  static const _installIdKey = 'drive_install_id';
  static const _nameKey = 'drive_backup_name';
  static const _restoredKey = 'drive_restored_here';

  static const folderName = 'Expense Tracker Backups';
  static const _filePrefix = 'expense_tracker_backup_';

  /// How many backups of each phone stay in Drive; older ones are pruned
  /// after each upload.
  static const keepBackups = 7;

  /// Drive holds at most 124 bytes per app property, key and value
  /// together in UTF-8, and refuses the whole upload over it. The name's
  /// key is 'name'.
  static const maxNameBytes = 120;

  static const _scopes = [drive.DriveApi.driveFileScope];

  final DriveAuth _auth;
  final http.Client Function() _httpClient;

  DriveBackupService({DriveAuth? auth, http.Client Function()? httpClient})
    : _auth = auth ?? GoogleDriveAuth(),
      _httpClient = httpClient ?? http.Client.new;

  /// The token of the last Drive request, for [disconnect] to drop.
  String? _lastToken;

  // --- Connection -------------------------------------------------------------

  /// The connected Google account's email, or null when Drive backup is
  /// off. Never shows UI. A 6.x-era connection (a last backup or a folder,
  /// but no stored email) is adopted here when Android still has its
  /// grant; when it doesn't, the reconnect message lands in [lastError].
  Future<String?> connectedEmail() async {
    final prefs = await SharedPreferences.getInstance();
    final stored = prefs.getString(_emailKey);
    if (stored != null) return stored;
    if (prefs.getString(_lastKey) == null &&
        prefs.getString(_folderIdKey) == null) {
      return null; // never connected
    }
    try {
      final token = await _auth.silentToken(_scopes);
      if (token == null) {
        await prefs.setString(_lastErrorKey, kDriveReconnectMessage);
        return null;
      }
      final email = await _emailFor(token);
      await prefs.setString(_emailKey, email);
      return email;
    } on DriveAuthException catch (e) {
      await prefs.setString(_lastErrorKey, e.message);
      return null;
    } on AccessDeniedException {
      await prefs.setString(_lastErrorKey, kDriveReconnectMessage);
      return null;
    } catch (e) {
      // Offline, most likely: the grant may be fine, so no reconnect
      // prompt; the next launch tries again.
      debugPrint('Drive connection check failed: $e');
      return null;
    }
  }

  /// Asks for Drive access (account picker, consent) and remembers the
  /// account. Only call from an explicit user tap. Throws
  /// [DriveAuthException] when it doesn't happen.
  Future<String> connect() async {
    try {
      final token = await _auth.interactiveToken(_scopes);
      final email = await _emailFor(token);
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_emailKey, email);
      await prefs.remove(_lastErrorKey);
      return email;
    } on DriveAuthException {
      rethrow;
    } catch (e) {
      debugPrint('Drive connect failed: $e');
      throw const DriveAuthException(
        "Couldn't connect Google Drive. Check the connection and try again.",
      );
    }
  }

  Future<void> disconnect() async {
    final token = _lastToken;
    _lastToken = null;
    if (token != null) await _auth.forget(token);
    await _auth.signOut();
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_emailKey);
    await prefs.remove(_folderIdKey);
    // Account-scoped state must not survive a disconnect: a stale error
    // banner would contradict "Off until connected", and a stale last-backup
    // timestamp both shows "Last backup: 2h ago" for a new account that has
    // never been backed up AND makes isDue skip that account's first cycle.
    await prefs.remove(_lastKey);
    await prefs.remove(_lastErrorKey);
    // A restore ended the wait for this account's folder only.
    await prefs.remove(_restoredKey);
  }

  /// The account behind [token], from Drive's own about.get (allowed under
  /// `drive.file`), so no Google sign-in is needed to name it.
  Future<String> _emailFor(String token) async {
    final about = await _withDrive(
      (api) => api.about.get($fields: 'user(emailAddress)'),
      firstToken: token,
    );
    final email = about.user?.emailAddress;
    if (email == null || email.isEmpty) {
      throw const DriveAuthException(_kDriveNoAccountName);
    }
    return email;
  }

  /// A fresh token for each operation (they last an hour; nothing here
  /// tracks expiry), for the stored account. Null from the silent path
  /// means access has to be granted again: a tap ([interactive]) asks for
  /// it there and then; a scheduled run records the reconnect message.
  Future<String> _token({bool interactive = false}) async {
    final prefs = await SharedPreferences.getInstance();
    final email = prefs.getString(_emailKey);
    var token = await _auth.silentToken(_scopes, email: email);
    if (token == null && interactive) {
      token = await _auth.interactiveToken(_scopes, email: email);
    }
    if (token == null) throw const DriveAuthException(kDriveReconnectMessage);
    _lastToken = token;
    return token;
  }

  Future<T> _run<T>(
    String token,
    Future<T> Function(drive.DriveApi api) op,
  ) async {
    final base = _httpClient();
    final client = authenticatedClient(
      base,
      AccessCredentials(
        AccessToken(
          'Bearer',
          token,
          DateTime.now().toUtc().add(const Duration(minutes: 55)),
        ),
        null,
        _scopes,
      ),
    );
    try {
      return await op(drive.DriveApi(client));
    } finally {
      client.close();
      base.close();
    }
  }

  /// Runs [op] against Drive. A token Google rejects is dropped and the
  /// operation retried once with a fresh one. Google answers a bad token
  /// with 401 plus `WWW-Authenticate`, which googleapis_auth turns into
  /// [AccessDeniedException] before googleapis sees it; a bare 401 arrives
  /// as [drive.DetailedApiRequestError].
  Future<T> _withDrive<T>(
    Future<T> Function(drive.DriveApi api) op, {
    String? firstToken,
    bool interactive = false,
  }) async {
    final token = firstToken ?? await _token(interactive: interactive);
    _lastToken = token;
    try {
      return await _run(token, op);
    } on Exception catch (e) {
      final rejected =
          e is AccessDeniedException ||
          (e is drive.DetailedApiRequestError && e.status == 401);
      if (!rejected) rethrow;
      await _auth.forget(token);
      return _run(await _token(interactive: interactive), op);
    }
  }

  // --- Preferences ------------------------------------------------------------

  Future<String> getFrequency() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_freqKey) ?? 'daily';
  }

  Future<void> setFrequency(String freq) async {
    assert(freq == 'daily' || freq == 'weekly' || freq == 'monthly');
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_freqKey, freq);
  }

  Future<DateTime?> lastBackupAt() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_lastKey);
    return raw == null ? null : DateTime.tryParse(raw);
  }

  /// Why the most recent backup attempt failed, or null when it succeeded.
  /// Scheduled runs swallow errors to protect startup, so Settings surfaces
  /// this — otherwise expired auth or quota errors go unnoticed forever.
  /// Always one of [_kDriveReasons]; the raw text an older build stored
  /// reads as [kDriveUnknownMessage].
  Future<String?> lastError() async {
    final prefs = await SharedPreferences.getInstance();
    final stored = prefs.getString(_lastErrorKey);
    return stored == null || _kDriveReasons.contains(stored)
        ? stored
        : kDriveUnknownMessage;
  }

  /// This install's random id, made on first use and kept from then on.
  Future<String> _installId() async {
    final prefs = await SharedPreferences.getInstance();
    final stored = prefs.getString(_installIdKey);
    if (stored != null) return stored;
    final random = Random.secure();
    final id = [
      for (var i = 0; i < 16; i++) random.nextInt(16).toRadixString(16),
    ].join();
    await prefs.setString(_installIdKey, id);
    return id;
  }

  /// The name this install's backups carry. Until the first backup stores
  /// it, the default it would get today.
  Future<String> backupName() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_nameKey) ?? _defaultName(DateTime.now());
  }

  static String _defaultName(DateTime firstBackup) =>
      'Phone set up ${fmtDate(firstBackup)}';

  Future<void> setBackupName(String name) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_nameKey, name);
  }

  /// Counts restores from Drive, so the Cloud backup section on the same
  /// page reloads and drops the message [markRestored] cleared.
  final restoredSignal = ValueNotifier<int>(0);

  /// A restore from Drive ends the wait [checkAndRunScheduled] keeps on a
  /// new install, and clears its message.
  Future<void> markRestored() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_restoredKey, true);
    if (prefs.getString(_lastErrorKey) == kDriveOtherPhoneMessage) {
      await prefs.remove(_lastErrorKey);
    }
    restoredSignal.value++;
  }

  /// Whether this install has uploaded or restored, so it has nothing to
  /// wait for.
  static bool _started(SharedPreferences prefs) =>
      prefs.getString(_lastKey) != null || prefs.getBool(_restoredKey) == true;

  // --- Folder -----------------------------------------------------------------

  /// Find-or-create the visible backups folder in My Drive. The id is cached
  /// in prefs; a vanished folder (user deleted it) is transparently
  /// re-created.
  Future<String> _folderId(drive.DriveApi api) async {
    final prefs = await SharedPreferences.getInstance();
    final cached = prefs.getString(_folderIdKey);
    if (cached != null) {
      try {
        final f =
            await api.files.get(cached, $fields: 'id, trashed') as drive.File;
        if (f.trashed != true) return cached;
      } catch (_) {
        // 404 → fall through to lookup/create.
      }
    }
    final existing = await api.files.list(
      q:
          "name = '$folderName' and "
          "mimeType = 'application/vnd.google-apps.folder' and trashed = false",
      $fields: 'files(id)',
      pageSize: 1,
    );
    String? id = existing.files?.firstOrNull?.id;
    id ??= (await api.files.create(
      drive.File()
        ..name = folderName
        ..mimeType = 'application/vnd.google-apps.folder',
    )).id;
    if (id == null) throw Exception('Could not create the Drive folder');
    await prefs.setString(_folderIdKey, id);
    return id;
  }

  // --- Backup -----------------------------------------------------------------

  @visibleForTesting
  static String backupFileName(DateTime now) =>
      '$_filePrefix${now.toIso8601String().split('.').first.replaceAll(':', '-')}'
      '.json.gz';

  /// A second uploadNow while one is in flight joins it instead of running a
  /// duplicate (a startup-scheduled upload racing a manual "Back up now"
  /// used to double-upload — two identically-named files, racing prefs
  /// writes and racing prunes).
  Future<String>? _inFlightUpload;

  /// Uploads a fresh backup and prunes old ones down to [keepBackups].
  /// Returns the uploaded file name.
  /// [interactive] (a tap) may ask for Drive access again when it was
  /// lost; the scheduled run never does.
  Future<String> uploadNow(
    FinanceProvider finance, {
    Map<String, dynamic>? settings,
    bool interactive = false,
  }) {
    return _inFlightUpload ??= () async {
      try {
        return await _uploadNow(
          finance,
          settings: settings,
          interactive: interactive,
        );
      } catch (e) {
        // Persist the failure so Settings shows it even when the caller
        // only toasts — a failed manual "Back up now" used to leave no
        // trace once the snackbar expired.
        debugPrint('Drive backup failed: $e');
        try {
          final prefs = await SharedPreferences.getInstance();
          await prefs.setString(
            _lastErrorKey,
            driveErrorText(e) ?? kDriveUnknownMessage,
          );
        } catch (_) {
          // Recording the failure failed too — the rethrow still surfaces.
        }
        rethrow;
      } finally {
        _inFlightUpload = null;
      }
    }();
  }

  Future<String> _uploadNow(
    FinanceProvider finance, {
    Map<String, dynamic>? settings,
    required bool interactive,
  }) async {
    // Snapshot the ledger BEFORE any network await: sign-in and folder
    // lookups take seconds, and a "Delete all data" landing in that window
    // used to upload the emptied ledger as the newest backup.
    final payload = finance.exportData();
    // Preference block (monthly cap, alert flags, theme…) — SettingsProvider
    // state the finance snapshot can't see. Callers pass it when they have
    // the provider; a replace-mode restore applies it back.
    if (settings != null) payload['settings'] = settings;

    // Sealed with the backup passphrase's key when one is set. Gzip stays
    // the outer layer, so a download still decodes before it opens.
    final sealed = await BackupPassphrase.sealIfOn(payload);
    final bytes = await compute(
      encodeBackupGz,
      sealed,
      debugLabel: 'encodeBackupGz',
    );
    final now = DateTime.now();
    final name = backupFileName(now);
    final installId = await _installId();
    final prefs = await SharedPreferences.getInstance();
    final backupName = prefs.getString(_nameKey) ?? _defaultName(now);

    return _withDrive(interactive: interactive, (api) async {
      final folderId = await _folderId(api);
      // A fresh Media per attempt: its stream is single-subscription, so it
      // must never be reused across retries (the 401 retry included).
      await api.files.create(
        drive.File()
          ..name = name
          ..mimeType = 'application/gzip'
          ..parents = [folderId]
          // Private to the app and returned by files.list, so the restore
          // list can name the phone and count without downloading.
          ..appProperties = {
            'install': installId,
            'name': backupName,
            'count': '${(payload['transactions'] as List).length}',
          },
        uploadMedia: drive.Media(
          Stream.fromIterable([bytes]),
          bytes.length,
          contentType: 'application/gzip',
        ),
      );

      // The default name keeps the date of this install's first backup.
      // Read again: a rename saved while this upload ran must stand.
      if (prefs.getString(_nameKey) == null) {
        await prefs.setString(_nameKey, backupName);
      }
      await prefs.setString(_lastKey, now.toIso8601String());
      await prefs.remove(_lastErrorKey);
      await _prune(api, folderId, installId);
      return name;
    });
  }

  static String? _installOf(drive.File f) => f.appProperties?['install'];

  /// Every backup in the folder, newest first. Paged: a folder that ever
  /// exceeds one page (e.g. after repeated prune failures) must still be
  /// seen in full, not just its first 100 entries.
  Future<List<drive.File>> _listAll(drive.DriveApi api, String folderId) async {
    final all = <drive.File>[];
    String? pageToken;
    do {
      final listed = await api.files.list(
        q:
            "'$folderId' in parents and name contains '$_filePrefix' "
            'and trashed = false',
        orderBy: 'createdTime desc',
        $fields: 'nextPageToken, files(id, name, createdTime, appProperties)',
        pageSize: 100,
        pageToken: pageToken,
      );
      all.addAll(listed.files ?? const <drive.File>[]);
      pageToken = listed.nextPageToken;
    } while (pageToken != null);
    return all;
  }

  /// Retention: this install's newest [keepBackups] stay, older ones go.
  /// Another install's backups are never touched; the earlier ones with no
  /// install id are one group any install keeps to its newest
  /// [keepBackups], as every install did before. Best-effort: a prune
  /// hiccup must not fail the successful upload.
  Future<void> _prune(
    drive.DriveApi api,
    String folderId,
    String installId,
  ) async {
    try {
      final all = await _listAll(api, folderId);
      for (final owner in [installId, null]) {
        final group = all.where((f) => _installOf(f) == owner);
        for (final f in group.skip(keepBackups)) {
          final id = f.id;
          if (id != null) await api.files.delete(id);
        }
      }
    } catch (e) {
      debugPrint('Drive prune failed (upload succeeded): $e');
    }
  }

  /// The folder's backups by phone: this install's first, then the others
  /// by their newest backup. Throws when there are none.
  Future<List<DriveBackupGroup>> listBackups({bool interactive = false}) async {
    final installId = await _installId();
    final files = await _withDrive(
      interactive: interactive,
      (api) async => _listAll(api, await _folderId(api)),
    );
    if (files.isEmpty) {
      throw FormatException(
        'No cloud backup found in "$folderName" for this Google account.',
      );
    }
    // Files come newest first, so each phone lands in the order of its
    // newest backup.
    final byInstall = <String?, List<drive.File>>{};
    for (final f in files) {
      (byInstall[_installOf(f)] ??= []).add(f);
    }
    final groups = [
      for (final MapEntry(:key, :value) in byInstall.entries)
        DriveBackupGroup(installId: key, mine: key == installId, files: value),
    ];
    return [...groups.where((g) => g.mine), ...groups.where((g) => !g.mine)];
  }

  /// Downloads [group]'s newest backup, parsed and ready for
  /// `FinanceProvider.importData`.
  ///
  /// Falls back through the group's next-newest files when the newest one
  /// is corrupt (e.g. an upload aborted mid-create): one bad file must not
  /// make every older good backup unreachable.
  ///
  /// A protected file this phone holds no key for is not corrupt: it throws
  /// [PassphraseNeededException] and no older file is tried, as an older
  /// one would restore data the user did not choose. A protected file in a
  /// form a later release made throws [NewerBackupFormatException], also
  /// without falling back.
  Future<CloudBackup> download(
    DriveBackupGroup group, {
    bool interactive = false,
  }) => _withDrive(
    (api) => _downloadNewest(api, group.files),
    interactive: interactive,
  );

  Future<CloudBackup> _downloadNewest(
    drive.DriveApi api,
    List<drive.File> candidates,
  ) async {
    Object? lastError;
    for (final f in candidates) {
      final id = f.id;
      if (id == null) continue;
      try {
        final media =
            await api.files.get(
                  id,
                  downloadOptions: drive.DownloadOptions.fullMedia,
                )
                as drive.Media;
        final builder = BytesBuilder(copy: false);
        await for (final chunk in media.stream) {
          builder.add(chunk);
        }
        final decoded = await compute(
          decodeBackupGz,
          builder.takeBytes(),
          debugLabel: 'decodeBackupGz',
        );
        // A malformed envelope, or one the stored key matches but does not
        // open, is a FormatException and falls back like any corrupt file.
        // PassphraseNeededException and NewerBackupFormatException are not,
        // so they stop here.
        final data = await BackupPassphrase.open(
          decoded,
          madeAt: f.createdTime?.toLocal(),
          name: f.name,
          id: id,
        );
        return CloudBackup(
          data: data,
          createdAt: f.createdTime ?? DateTime.now(),
          name: f.name ?? '',
        );
      } on FormatException catch (e) {
        // Corrupt file — try the next-newest.
        debugPrint('Skipping corrupt cloud backup ${f.name}: ${e.message}');
        lastError = e;
      }
    }
    // Its own words for a damaged protected backup; a decoder's are not for
    // the screen.
    if (lastError case FormatException(message: kDamagedBackupMessage)) {
      throw lastError;
    }
    throw const FormatException(kDriveBackupsUnreadableMessage);
  }

  /// After a typed passphrase did not open [newest] (the backup of [group]
  /// that asked for it), tries the same passphrase on the group's older
  /// backups, newest first, and returns the first it opens, or null when
  /// none does. Nothing is restored here.
  ///
  /// Only an older backup sealed with [newest]'s salt and iteration count
  /// is tried: it needs the same key, so one that opens proves [newest] is
  /// damaged. One with another salt was made under another passphrase,
  /// and opening it would only show the other phone changed its
  /// passphrase since. When [newest]'s own salt cannot be read, nothing is
  /// tried. The search stops at a plain backup, so no protected backup
  /// older than a readable one is offered, and looks at most
  /// [keepBackups] - 1 files back. A file that fails to download counts
  /// as unusable and the search goes on.
  ///
  /// Throws [NewerBackupFormatException] at once for a backup a later
  /// release made, without trying any older one. [envelopes] keeps each
  /// downloaded file by id across tries (an empty map for a plain backup,
  /// null for one that cannot be used) and [keys] the keys derived from
  /// [passphrase], so a retyped passphrase fetches nothing again and each
  /// salt derives once.
  Future<OlderDriveBackup?> openOlder(
    DriveBackupGroup group,
    String passphrase, {
    required PassphraseNeededException newest,
    Map<String, Map<String, dynamic>?>? envelopes,
    Map<String, Uint8List>? keys,
    bool interactive = false,
  }) async {
    final start = group.files.indexWhere(
      (f) => f.id != null && f.id == newest.id,
    );
    if (start < 0) return null;
    final String slot;
    try {
      slot = backupKeySlot(newest.envelope);
    } on FormatException {
      return null;
    }
    final seen = envelopes ?? <String, Map<String, dynamic>?>{};
    for (final f in group.files.skip(start + 1).take(keepBackups - 1)) {
      final id = f.id;
      if (id == null) continue;
      if (!seen.containsKey(id)) {
        try {
          seen[id] = await _withDrive(
            (api) => _envelopeOf(api, f),
            interactive: interactive,
          );
        } on drive.DetailedApiRequestError catch (e) {
          // Gone from Drive or refused: this file only. A rejected token
          // was already retried, so a 401 here is not this file's.
          if (e.status == 401) rethrow;
          debugPrint('Skipping cloud backup ${f.name}: $e');
          seen[id] = null;
        }
      }
      final envelope = seen[id];
      if (envelope == null) continue;
      if (!isSealedBackup(envelope)) return null;
      final made = envelope['made'];
      final madeAt =
          (made is String ? DateTime.tryParse(made)?.toLocal() : null) ??
          f.createdTime?.toLocal();
      try {
        // A later release's form throws here, before the slot is compared.
        if (backupKeySlot(envelope) != slot) continue;
        final unlocked = await PassphraseNeededException(
          envelope,
          madeAt: madeAt,
          name: f.name,
          id: id,
        ).open(passphrase, keys: keys);
        return OlderDriveBackup(
          unlocked: unlocked,
          madeAt: madeAt,
          name: f.name ?? '',
        );
      } on WrongPassphraseException {
        continue;
      } on FormatException catch (e) {
        debugPrint('Skipping unreadable cloud backup ${f.name}: ${e.message}');
      }
    }
    return null;
  }

  /// [f]'s protected envelope, an empty map when [f] is a plain backup
  /// (readable as it is), or null when it cannot be decoded.
  Future<Map<String, dynamic>?> _envelopeOf(
    drive.DriveApi api,
    drive.File f,
  ) async {
    final media =
        await api.files.get(
              f.id!,
              downloadOptions: drive.DownloadOptions.fullMedia,
            )
            as drive.Media;
    final builder = BytesBuilder(copy: false);
    await for (final chunk in media.stream) {
      builder.add(chunk);
    }
    try {
      final decoded = await compute(
        decodeBackupGz,
        builder.takeBytes(),
        debugLabel: 'decodeBackupGz',
      );
      return isSealedBackup(decoded) ? decoded : <String, dynamic>{};
    } on FormatException catch (e) {
      debugPrint('Skipping corrupt cloud backup ${f.name}: ${e.message}');
      return null;
    }
  }

  /// Deletes [group]'s backups from Drive: an old phone's, or the earlier
  /// ones with no install id. Drive is listed again first and only files
  /// still in [group] and still carrying its install go, so a file that
  /// changed group in between stays. This install's own backups are never
  /// deleted here: asking for them throws [ArgumentError]. Returns how
  /// many went and how many Drive refused. A Drive delete cannot be
  /// undone.
  ///
  /// [gone] gets the id of each of [group]'s files as it goes, or as it is
  /// found gone already, even when this throws part way, so the caller can
  /// drop exactly those files from what it shows.
  Future<({int deleted, int failed})> deleteGroup(
    DriveBackupGroup group, {
    bool interactive = false,
    Set<String>? gone,
  }) async {
    final installId = await _installId();
    if (group.mine || group.installId == installId) {
      throw ArgumentError("This phone's own backups are not deleted here.");
    }
    final wanted = {for (final f in group.files) ?f.id};
    final went = <String>{};
    var failed = 0;
    await _withDrive(interactive: interactive, (api) async {
      // A retry after a rejected token lists again; what went stays gone.
      failed = 0;
      final all = await _listAll(api, await _folderId(api));
      // Not in the folder any more: gone by another phone or by hand.
      gone?.addAll(wanted.difference({for (final f in all) ?f.id}));
      for (final f in all) {
        final id = f.id;
        if (id == null || !wanted.contains(id) || went.contains(id)) continue;
        if (_installOf(f) != group.installId) continue;
        try {
          await api.files.delete(id);
          went.add(id);
          gone?.add(id);
        } on Exception catch (e) {
          // A rejected token goes back to _withDrive for its one retry.
          if (e is AccessDeniedException ||
              (e is drive.DetailedApiRequestError && e.status == 401)) {
            rethrow;
          }
          // Gone already, by another phone or by hand.
          if (e is drive.DetailedApiRequestError && e.status == 404) {
            went.add(id);
            gone?.add(id);
            continue;
          }
          debugPrint('Deleting cloud backup ${f.name} failed: $e');
          failed++;
        }
      }
    });
    return (deleted: went.length, failed: failed);
  }

  // --- Scheduled check — call on app start ------------------------------------

  /// Uploads silently when the cadence says one is due. Never blocks or
  /// crashes startup; failures land in [lastError] for Settings to show.
  Future<void> checkAndRunScheduled(
    FinanceProvider finance, {
    Map<String, dynamic>? settings,
  }) async {
    try {
      final email = await connectedEmail();
      if (email == null) return; // Drive backup not connected — opt-in.
      // Never let an empty ledger become the newest backup: a scheduled run
      // racing "Delete all data" (or firing on a freshly wiped device)
      // would push the real backups toward the retention cliff.
      if (!finance.hasTransactions) return;
      final last = await lastBackupAt();
      final freq = await getFrequency();
      if (!isDue(last, freq, DateTime.now())) return;
      // A collection that failed to decode at start-up is missing or partial
      // in memory, so a backup now would leave rows out, and each such
      // upload pushes an older good backup toward pruning. The background
      // SMS import stops for the same reason (main.dart). 'setup' is not
      // one of these: a later start-up step threw after every collection
      // loaded. The skip is recorded so Settings says why the date stands
      // still, written once rather than on every launch. Back up now still
      // runs on request.
      if (finance.loadWarnings.any((w) => w != 'setup')) {
        final prefs = await SharedPreferences.getInstance();
        if (prefs.getString(_lastErrorKey) != kDriveBackupsPausedMessage) {
          await prefs.setString(_lastErrorKey, kDriveBackupsPausedMessage);
        }
        return;
      }
      // A new phone's first scan holds a few weeks of rows: uploaded on
      // schedule beside an old phone's backups, it would become the newest
      // backup, so this install waits for a restore or Back up now. Written
      // once, as above.
      if (await _waitsForUser()) {
        final prefs = await SharedPreferences.getInstance();
        // A Back up now or a restore may have finished while Drive was
        // listed: the message must not follow its success.
        if (_started(prefs)) return;
        if (prefs.getString(_lastErrorKey) != kDriveOtherPhoneMessage) {
          await prefs.setString(_lastErrorKey, kDriveOtherPhoneMessage);
        }
        return;
      }
      await uploadNow(finance, settings: settings);
    } catch (e) {
      debugPrint('Scheduled Drive backup failed: $e');
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(
          _lastErrorKey,
          driveErrorText(e) ?? kDriveUnknownMessage,
        );
      } catch (_) {
        // Even recording the failure failed — nothing more to do silently.
      }
    }
  }

  /// Whether this install has neither uploaded nor restored while the
  /// folder holds backups that are not its own. A last backup date or a
  /// restore answers without asking Drive, so an install that has started
  /// backing up lists nothing on launch. An install updated from before
  /// install ids has a last backup date, so its own unmarked files never
  /// make it wait.
  Future<bool> _waitsForUser() async {
    final prefs = await SharedPreferences.getInstance();
    if (_started(prefs)) return false;
    final installId = await _installId();
    final files = await _withDrive(
      (api) async => _listAll(api, await _folderId(api)),
    );
    // Its own file there (made before a disconnect cleared the date) means
    // this install has backed up before.
    return files.isNotEmpty && !files.any((f) => _installOf(f) == installId);
  }

  @visibleForTesting
  static bool isDue(DateTime? last, String freq, DateTime now) {
    if (last == null) return true;
    // Clock moved backwards (manual change, TZ shenanigans): a "future" last
    // backup would otherwise stall the schedule indefinitely.
    if (last.isAfter(now)) return true;
    final diff = now.difference(last);
    return switch (freq) {
      'daily' => diff.inHours >= 23,
      'weekly' => diff.inDays >= 6,
      'monthly' => diff.inDays >= 28,
      _ => diff.inHours >= 23,
    };
  }

  // --- Display helpers ----------------------------------------------------------

  static String freqLabel(String freq) => switch (freq) {
    'daily' => 'Daily',
    'weekly' => 'Weekly',
    'monthly' => 'Monthly',
    _ => 'Daily',
  };

  static String formatLastBackup(DateTime? dt) {
    if (dt == null) return 'Never';
    final diff = DateTime.now().difference(dt);
    if (diff.inMinutes < 2) return 'Just now';
    if (diff.inHours < 1) return '${diff.inMinutes}m ago';
    if (diff.inDays < 1) return '${diff.inHours}h ago';
    return '${dt.day}/${dt.month}/${dt.year}';
  }
}
