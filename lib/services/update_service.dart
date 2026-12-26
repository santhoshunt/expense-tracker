import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';

/// One release the app may update to. Every field was checked by
/// [UpdateService.parseReleases]; [downloadUrl] is always this repo's own
/// release asset URL for [tag].
@immutable
class ReleaseOption {
  final String tag;
  final DateTime? publishedAt;
  final int sizeBytes;

  /// The release body as plain text ([UpdateService.plainNotes]).
  final String notes;
  final String downloadUrl;

  const ReleaseOption({
    required this.tag,
    required this.publishedAt,
    required this.sizeBytes,
    required this.notes,
    required this.downloadUrl,
  });

  /// The release's page on GitHub, for the browser fallback.
  String get pageUrl => '${UpdateService.releasesPageUrl}/tag/$tag';
}

/// The releases newer than [currentVersion], newest first. Never empty when
/// it is published through [availableUpdate].
@immutable
class UpdateList {
  final String currentVersion;
  final List<ReleaseOption> newer;
  const UpdateList(this.currentVersion, this.newer);
}

/// Outcome of a "Check for updates".
sealed class UpdateCheckResult {
  const UpdateCheckResult();
}

class UpToDate extends UpdateCheckResult {
  final String currentVersion;
  const UpToDate(this.currentVersion);
}

class UpdateAvailable extends UpdateCheckResult {
  final UpdateList updates;
  const UpdateAvailable(this.updates);

  /// The newest release's tag, e.g. `v1.2.0`.
  String get latestTag => updates.newer.first.tag;

  /// The newest release's page — where the APK asset lives.
  String get htmlUrl => updates.newer.first.pageUrl;
}

class CheckFailed extends UpdateCheckResult {
  final String message;
  const CheckFailed(this.message);
}

/// What the last successful check found, for the Overview banner: null
/// until a check finds something newer.
final ValueNotifier<UpdateList?> availableUpdate = ValueNotifier(null);

/// Whether the launch check is due: switched on, and a day or more since
/// the last one (or never run).
bool shouldCheckForUpdate({
  required bool enabled,
  required DateTime? lastCheck,
  required DateTime now,
}) {
  if (!enabled) return false;
  if (lastCheck == null) return true;
  return now.difference(lastCheck) >= const Duration(hours: 24);
}

/// Update check against the app's GitHub releases. Settings → About calls
/// it on demand; HomeScreen runs it once a day when that is switched on.
class UpdateService {
  static const repo = 'santhoshunt/expense-tracker';

  static const releasesListUrl =
      'https://api.github.com/repos/$repo/releases?per_page=30';

  /// The human-facing list of every release, for the browser.
  static const releasesPageUrl = 'https://github.com/$repo/releases';

  /// The only asset the app will download.
  static const assetName = 'app-release.apk';

  /// Larger than any real build (about 65 MB), small enough that a bogus
  /// size cannot fill the phone.
  static const maxAssetBytes = 200 * 1024 * 1024;

  /// The one download URL a release may carry for [tag].
  static String assetUrlFor(String tag) =>
      'https://github.com/$repo/releases/download/$tag/$assetName';

  static final _tagPattern = RegExp(r'^v\d+(\.\d+){1,3}$');

  /// Injectable so tests can supply a MockClient.
  final http.Client Function() _clientFactory;

  /// Injectable so tests don't need the platform channel.
  final Future<String> Function() _currentVersion;

  UpdateService({
    http.Client Function()? clientFactory,
    Future<String> Function()? currentVersion,
  }) : _clientFactory = clientFactory ?? http.Client.new,
       _currentVersion =
           currentVersion ??
           (() async => (await PackageInfo.fromPlatform()).version);

  /// Compares two dotted version strings (a leading `v` and any `+build`
  /// suffix are ignored): negative when [a] < [b], 0 when equal or either
  /// side is unreadable (an unparseable tag must not announce an update).
  static int compareVersions(String a, String b) {
    List<int>? parse(String s) {
      var v = s.trim();
      if (v.startsWith('v') || v.startsWith('V')) v = v.substring(1);
      v = v.split('+').first;
      if (v.isEmpty) return null;
      final parts = v.split('.').map(int.tryParse).toList();
      if (parts.any((p) => p == null || p < 0)) return null;
      return parts.cast<int>();
    }

    final pa = parse(a);
    final pb = parse(b);
    if (pa == null || pb == null) return 0;
    for (var i = 0; i < pa.length || i < pb.length; i++) {
      final x = i < pa.length ? pa[i] : 0;
      final y = i < pb.length ? pb[i] : 0;
      if (x != y) return x.compareTo(y);
    }
    return 0;
  }

  /// The HTML GitHub lets through in Markdown, by name: "a <b and c> d" is
  /// no tag.
  static final _htmlTag = RegExp(
    r'</?(a|b|blockquote|br|center|code|dd|del|details|div|dl|dt|em|font|'
    r'h[1-6]|hr|i|img|input|ins|kbd|li|ol|p|picture|pre|q|s|small|source|'
    r'span|strike|strong|sub|summary|sup|table|tbody|td|tfoot|th|thead|tr|'
    r'tt|u|ul|video)'
    r'''(\s+([\w:-]+\s*=\s*("[^"]*"|'[^']*'|[^\s"'>]+)|open|checked|disabled))*'''
    r'\s*/?>',
    caseSensitive: false,
  );

  /// Where [plainNotes] keeps an escaped character: a code point no text
  /// uses, this far up from its own.
  static const _escaped = 0xE000;

  /// GitHub's release body is Markdown ("**Full Changelog**: …", "* Fix by
  /// @x in …"); the sheet shows plain text, so the markup goes: bold and
  /// code marks, heading hashes, `[text](url)` down to its text, and list
  /// markers become bullets. Pictures, HTML, rules, code fences, task boxes
  /// and a table's lines go too; a table row becomes its cells with commas.
  static String plainNotes(String markdown) {
    final lines = <String>[];
    final source = markdown
        .replaceAll('\r\n', '\n')
        .replaceAll(RegExp(r'<!--.*?-->', dotAll: true), '')
        .replaceAll(RegExp(r'!\[[^\]]*\](\([^)]*\)|\[[^\]]*\])'), '')
        // What a picture that was a link leaves.
        .replaceAll(RegExp(r'\[\s*\]\([^)]*\)'), '')
        .replaceAllMapped(RegExp(r'<(https?://[^>\s]+)>'), (m) => m[1]!)
        .replaceAll(_htmlTag, '')
        .split('\n');
    final fence = RegExp(r'^\s*(```|~~~)');
    final tableRule = RegExp(
      r'^\s*\|?\s*:?-{2,}:?\s*(\|\s*:?-{2,}:?\s*)*\|?\s*$',
    );
    var code = false;
    var table = false;
    for (final (i, raw) in source.indexed) {
      if (fence.hasMatch(raw)) {
        code = !code;
        continue;
      }
      var line = raw.trimRight();
      if (code) {
        lines.add(line);
        continue;
      }
      // An escaped mark is only text: it waits as another character, so
      // nothing below reads it, and comes back at the end.
      line = line.replaceAllMapped(
        RegExp(r'\\([\\`*_{}\[\]()#+\-.!|<>~])'),
        (m) => String.fromCharCode(_escaped + m[1]!.codeUnitAt(0)),
      );
      if (!line.contains('|')) {
        table = false;
      } else {
        table =
            table ||
            line.trimLeft().startsWith('|') ||
            (i + 1 < source.length &&
                source[i + 1].contains('|') &&
                tableRule.hasMatch(source[i + 1]));
        if (table && tableRule.hasMatch(line)) continue;
      }
      if (table) {
        line = [
          for (final cell in line.split('|'))
            if (cell.trim().isNotEmpty) cell.trim(),
        ].join(', ');
      }
      // A line across the page, or the one under a heading.
      if (RegExp(r'^\s{0,3}(([-*_])(\s*\2){2,}|=+)\s*$').hasMatch(line)) {
        continue;
      }
      line = line.replaceFirst(RegExp(r'^\s{0,3}(>\s?)+'), '');
      line = line.replaceFirst(RegExp(r'^\s{0,3}#{1,6}\s+'), '');
      line = line.replaceFirstMapped(
        RegExp(r'^(\s*)[*+-](?:\s+|$)(\[[ xX]\]\s+)?'),
        (m) => '${m[1]}• ',
      );
      line = line.replaceAllMapped(
        RegExp(r'\[([^\]]+)\]\([^)]*\)'),
        (m) => m[1]!,
      );
      // Paired marks at word edges only, so FOO__BAR and a lone ** keep
      // their text.
      line = line.replaceAllMapped(
        RegExp(r'(?<!\w)(\*\*|__)(?=\S)(.+?)(?<=\S)\1(?!\w)'),
        (m) => m[2]!,
      );
      line = line.replaceAllMapped(
        RegExp(r'(?<![\w*_])([*_])(?=[^\s*_])([^*_]+?)(?<=\S)\1(?![\w*_])'),
        (m) => m[2]!,
      );
      line = line.replaceAllMapped(
        RegExp(r'~~(?=\S)(.+?)(?<=\S)~~'),
        (m) => m[1]!,
      );
      // GitHub strikes out between single ones too; "~5 to ~10" is neither.
      line = line.replaceAllMapped(
        RegExp(r'(?<![\w~])~(?=[^\s~])([^~]+?)(?<=\S)~(?![\w~])'),
        (m) => m[1]!,
      );
      line = line.replaceAllMapped(RegExp(r'`([^`]*)`'), (m) => m[1]!);
      line = line.replaceAllMapped(
        RegExp('[\\u{E000}-\\u{E07F}]', unicode: true),
        (m) => String.fromCharCode(m[0]!.codeUnitAt(0) - _escaped),
      );
      for (final (code, char) in const [
        ('&nbsp;', ' '),
        ('&lt;', '<'),
        ('&gt;', '>'),
        ('&quot;', '"'),
        ('&#39;', "'"),
        ('&amp;', '&'),
      ]) {
        line = line.replaceAll(code, char);
      }
      // Nothing left of a line that was only a picture or a tag.
      if (line.trim() == '•' ||
          (line.trim().isEmpty && raw.trim().isNotEmpty)) {
        continue;
      }
      lines.add(line);
    }
    return lines.join('\n').replaceAll(RegExp(r'\n{3,}'), '\n\n').trim();
  }

  /// What [notes] says, one entry per list item or line. A list item's
  /// wrapped lines join it. GitHub's own heading and its bare "Full
  /// Changelog" link say nothing about the version, so they are left out.
  static List<String> noteLines(String notes) {
    final out = <String>[];
    for (final line in notes.split('\n')) {
      final text = line.trim();
      if (text.isEmpty ||
          RegExp(
            r"^(full changelog:?\s*\S*|what['’]s (changed|new):?)$",
            caseSensitive: false,
          ).hasMatch(text)) {
        continue;
      }
      if (text.startsWith('• ')) {
        out.add(text.substring(2).trim());
      } else if (line.startsWith(' ') && out.isNotEmpty) {
        out.last = '${out.last} $text';
      } else {
        out.add(text);
      }
    }
    return out;
  }

  /// The notes of the release [tag], as [plainNotes] gives them; null when
  /// GitHub does not answer with them.
  Future<String?> notesOf(String tag) async {
    if (!_tagPattern.hasMatch(tag)) return null;
    final client = _clientFactory();
    try {
      final response = await client
          .get(
            Uri.parse('https://api.github.com/repos/$repo/releases/tags/$tag'),
            headers: const {'Accept': 'application/vnd.github+json'},
          )
          .timeout(const Duration(seconds: 10));
      if (response.statusCode != 200) return null;
      final data = jsonDecode(response.body);
      if (data is! Map) return null;
      final body = data['body'];
      return body is String ? plainNotes(body) : '';
    } catch (_) {
      return null;
    } finally {
      client.close();
    }
  }

  /// The releases in a GitHub `/releases` response that the app may offer,
  /// newest first. The response is data from the network, so anything that
  /// does not look exactly like this repo's own release is dropped: drafts
  /// and prereleases, tags that are not newer or not `vX.Y.Z`, and any
  /// release without exactly one `app-release.apk` at its own URL with a
  /// sane size.
  static List<ReleaseOption> parseReleases(Object? json, String current) {
    if (json is! List) return const [];
    final out = <ReleaseOption>[];
    for (final r in json) {
      if (r is! Map) continue;
      if (r['draft'] != false || r['prerelease'] != false) continue;
      final tag = r['tag_name'];
      if (tag is! String || !_tagPattern.hasMatch(tag)) continue;
      if (compareVersions(current, tag) >= 0) continue;
      final assets = r['assets'];
      if (assets is! List) continue;
      final apks = [
        for (final a in assets)
          if (a is Map && a['name'] == assetName) a,
      ];
      if (apks.length != 1) continue;
      final apk = apks.single;
      if (apk['browser_download_url'] != assetUrlFor(tag)) continue;
      final size = apk['size'];
      if (size is! int || size <= 0 || size > maxAssetBytes) continue;
      final body = r['body'];
      final published = r['published_at'];
      out.add(
        ReleaseOption(
          tag: tag,
          publishedAt: published is String
              ? DateTime.tryParse(published)?.toLocal()
              : null,
          sizeBytes: size,
          notes: body is String ? plainNotes(body) : '',
          downloadUrl: assetUrlFor(tag),
        ),
      );
    }
    out.sort((a, b) => compareVersions(b.tag, a.tag));
    return out;
  }

  /// The releases newer than this build, or why they could not be listed.
  Future<UpdateCheckResult> check() async {
    final String current;
    try {
      current = await _currentVersion();
    } catch (e) {
      return CheckFailed('Could not read the app version: $e');
    }
    final client = _clientFactory();
    try {
      final response = await client
          .get(
            Uri.parse(releasesListUrl),
            headers: const {'Accept': 'application/vnd.github+json'},
          )
          .timeout(const Duration(seconds: 10));
      if (response.statusCode != 200) {
        return CheckFailed('GitHub returned HTTP ${response.statusCode}');
      }
      final data = jsonDecode(response.body);
      if (data is! List) {
        return const CheckFailed('Unexpected response from GitHub');
      }
      final newer = parseReleases(data, current);
      return newer.isEmpty
          ? UpToDate(current)
          : UpdateAvailable(UpdateList(current, newer));
    } catch (e) {
      return CheckFailed('Could not reach GitHub: $e');
    } finally {
      client.close();
    }
  }
}
