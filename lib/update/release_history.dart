import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

/// One published build's notes, as GitHub returns them.
class ReleaseEntry {
  const ReleaseEntry({
    required this.version,
    required this.title,
    required this.body,
    required this.isPrerelease,
    this.publishedAt,
  });

  /// The tag minus its `v`: `0.11.3` or `0.11.3-pre+24`.
  final String version;
  final String title;
  final String body;
  final bool isPrerelease;
  final DateTime? publishedAt;

  Map<String, Object?> toJson() => {
        'version': version,
        'title': title,
        'body': body,
        'isPrerelease': isPrerelease,
        'publishedAt': publishedAt?.toUtc().toIso8601String(),
      };

  static ReleaseEntry? fromJson(Object? value) {
    if (value is! Map) return null;
    final version = value['version'];
    if (version is! String || version.isEmpty) return null;
    return ReleaseEntry(
      version: version,
      title: value['title'] is String ? value['title'] as String : '',
      body: value['body'] is String ? value['body'] as String : '',
      isPrerelease: value['isPrerelease'] == true,
      publishedAt: DateTime.tryParse('${value['publishedAt']}'),
    );
  }
}

/// Loads every published build the releases API returns, newest first.
typedef FetchReleaseHistory = Future<List<ReleaseEntry>> Function();

const releasesApiUrl =
    'https://api.github.com/repos/pocket-assistant/pocket-assistant/releases?per_page=30';

/// A real app build, not a `runtime-<hash>` payload or another asset release.
final _appTag = RegExp(r'^v(\d+\.\d+\.\d+(?:-pre\+\d+)?)$');

/// Turns the releases JSON into entries, dropping drafts and non-app tags.
List<ReleaseEntry> parseReleaseHistory(Object? decoded) {
  if (decoded is! List) throw const FormatException('releases is not a list');
  final entries = <ReleaseEntry>[];
  for (final raw in decoded) {
    if (raw is! Map || raw['draft'] == true) continue;
    final tag = raw['tag_name'];
    if (tag is! String) continue;
    final match = _appTag.firstMatch(tag);
    if (match == null) continue;
    final version = match.group(1)!;
    entries.add(
      ReleaseEntry(
        version: version,
        title: (raw['name'] is String ? raw['name'] as String : '').trim(),
        body: (raw['body'] is String ? raw['body'] as String : '').trim(),
        // The tag decides the channel, so a mislabelled release still lands in
        // the right chain.
        isPrerelease: version.contains('-pre+'),
        publishedAt: DateTime.tryParse('${raw['published_at']}'),
      ),
    );
  }
  entries.sort((a, b) => _time(b).compareTo(_time(a)));
  return entries;
}

Future<List<ReleaseEntry>> fetchReleaseHistory() async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
  try {
    final request = await client
        .getUrl(Uri.parse(releasesApiUrl))
        .timeout(const Duration(seconds: 8));
    request.headers
      ..set(HttpHeaders.acceptHeader, 'application/vnd.github+json')
      ..set(HttpHeaders.userAgentHeader, 'PocketAssistant')
      ..set('X-GitHub-Api-Version', '2022-11-28');
    final response = await request.close().timeout(const Duration(seconds: 8));
    if (response.statusCode != HttpStatus.ok) {
      throw HttpException('HTTP ${response.statusCode}');
    }
    final raw =
        await utf8.decodeStream(response).timeout(const Duration(seconds: 8));
    return parseReleaseHistory(jsonDecode(raw));
  } finally {
    client.close(force: true);
  }
}

const _maxBodyChars = 20000;
const _maxFileChars = 120000;
const _bodyTruncated = '\n\n_[Entry truncated at 20 KB.]_';
const _fileTruncated = '\n\n_[Changelog truncated.]_';
const _noNotes = '_No notes were published for this build._';

bool _isPreRelease(String version) => version.contains('-pre+');

DateTime _time(ReleaseEntry entry) =>
    entry.publishedAt ?? DateTime.fromMillisecondsSinceEpoch(0);

String _date(ReleaseEntry entry) {
  final at = entry.publishedAt?.toUtc();
  if (at == null) return 'unknown date';
  return at.toIso8601String().substring(0, 10);
}

/// [installedVersion] and everything older, so notes for a newer build are
/// dropped. A version that was not fetched leaves the whole chain in.
List<ReleaseEntry> _cut(List<ReleaseEntry> entries, String installedVersion) {
  final index =
      entries.indexWhere((entry) => entry.version == installedVersion);
  return index < 0 ? entries : entries.sublist(index);
}

String _clipBody(String body) {
  final trimmed = body.trim();
  if (trimmed.isEmpty) return _noNotes;
  return trimmed.length > _maxBodyChars
      ? trimmed.substring(0, _maxBodyChars) + _bodyTruncated
      : trimmed;
}

/// The Markdown the agent reads: stable notes for a stable build, the stable
/// notes plus the pre-release chain for a pre-release build.
String buildChangelogMarkdown(
  List<ReleaseEntry> entries, {
  required String installedVersion,
}) {
  final sorted = [...entries]..sort((a, b) => _time(b).compareTo(_time(a)));
  final stable = _cut(
    sorted.where((entry) => !entry.isPrerelease).toList(growable: false),
    installedVersion,
  );
  final pre = _cut(
    sorted.where((entry) => entry.isPrerelease).toList(growable: false),
    installedVersion,
  );
  final isPre = _isPreRelease(installedVersion);
  final chosen = isPre ? [...stable, ...pre] : stable;
  if (chosen.isEmpty) return '# Changelog\n\nNo release notes cached yet.\n';

  final found = chosen.any((entry) => entry.version == installedVersion);
  final rule = isPre
      ? 'The full stable release notes, then pre-release notes up to this '
          'build, newest first'
          '${found ? ', notes published after it excluded' : ''}; stable notes '
          'are shown whole, even when published later.'
      : 'Stable release notes only, newest first, down to this build.';
  final buffer = StringBuffer()
    ..writeln('# Changelog')
    ..writeln()
    ..writeln(
      'Installed build: $installedVersion '
      '(${isPre ? 'pre-release' : 'stable'} channel). $rule',
    );
  if (!found) {
    buffer.writeln(
      'This build\'s tag was not in the fetched releases, so every fetched '
      'note is included.',
    );
  }
  for (final entry in chosen) {
    buffer
      ..writeln()
      ..writeln(
        '## ${entry.version} — ${_date(entry)} — '
        '${entry.isPrerelease ? 'pre-release' : 'stable'}',
      )
      ..writeln()
      ..writeln(_clipBody(entry.body));
  }
  final markdown = buffer.toString();
  if (markdown.length <= _maxFileChars) return markdown;
  final cut = markdown.lastIndexOf('\n', _maxFileChars);
  return markdown.substring(0, cut < 0 ? _maxFileChars : cut) + _fileTruncated;
}

/// Owns the cached release list and the Markdown copy in the guest workspace.
class ReleaseHistoryStore {
  ReleaseHistoryStore({
    required this.dataDir,
    required this.installedVersion,
    FetchReleaseHistory? fetch,
    DateTime? now,
  })  : _fetch = fetch ?? fetchReleaseHistory,
        _now = now ?? DateTime.now();

  /// GitHub is not asked again within this window.
  static const maxAge = Duration(hours: 6);

  final Directory dataDir;
  final String installedVersion;
  final FetchReleaseHistory _fetch;
  final DateTime _now;

  File get cacheFile => File('${dataDir.path}/release-history.json');
  File get markdownFile =>
      File('${dataDir.path}/workspace/.pocket/changelog.md');

  /// Refreshes the cache when it is old, rebuilds the Markdown for this build
  /// and writes it atomically. Returns what was written.
  Future<String> ensure() async {
    final cached = _readCache();
    var entries = cached.entries;
    final age =
        cached.fetchedAt == null ? null : _now.difference(cached.fetchedAt!);
    // A fresh cache that predates this build would answer with older notes, so
    // a missing build fetches again; `checkedFor` stops that retry when the
    // tag is not published at all.
    final missing = !entries.any((e) => e.version == installedVersion);
    final shouldFetch = age == null ||
        age > maxAge ||
        (missing && cached.checkedFor != installedVersion);
    if (shouldFetch) {
      try {
        entries = await _fetch();
        _writeCache(entries, checkedFor: installedVersion);
      } catch (e) {
        // Offline is normal: the last cache still answers, the stub when there
        // is none.
        debugPrint('changelog: could not fetch release history: $e');
      }
    }
    final markdown =
        buildChangelogMarkdown(entries, installedVersion: installedVersion);
    await _writeMarkdown(markdown);
    return markdown;
  }

  ({DateTime? fetchedAt, List<ReleaseEntry> entries, String? checkedFor})
      _readCache() {
    try {
      if (!cacheFile.existsSync()) {
        return (fetchedAt: null, entries: const [], checkedFor: null);
      }
      final decoded = jsonDecode(cacheFile.readAsStringSync());
      if (decoded is! Map) {
        return (fetchedAt: null, entries: const [], checkedFor: null);
      }
      final raw = decoded['entries'];
      final entries = raw is List
          ? raw.map(ReleaseEntry.fromJson).whereType<ReleaseEntry>().toList()
          : <ReleaseEntry>[];
      return (
        fetchedAt: DateTime.tryParse('${decoded['fetchedAt']}'),
        entries: entries,
        checkedFor: decoded['checkedFor'] is String
            ? decoded['checkedFor'] as String
            : null,
      );
    } catch (e) {
      debugPrint('changelog: could not read cache: $e');
      return (fetchedAt: null, entries: const [], checkedFor: null);
    }
  }

  void _writeCache(List<ReleaseEntry> entries, {required String checkedFor}) {
    try {
      cacheFile.parent.createSync(recursive: true);
      cacheFile.writeAsStringSync(
        jsonEncode({
          'fetchedAt': _now.toUtc().toIso8601String(),
          // The build this fetch was made for, so a tag that is missing from
          // the list does not fetch on every harness build.
          'checkedFor': checkedFor,
          'entries': entries.map((entry) => entry.toJson()).toList(),
        }),
      );
    } catch (e) {
      debugPrint('changelog: could not save cache: $e');
    }
  }

  Future<void> _writeMarkdown(String markdown) async {
    final file = markdownFile;
    await file.parent.create(recursive: true);
    final temp = File('${file.path}.tmp');
    await temp.writeAsString(markdown, flush: true);
    await temp.rename(file.path);
  }
}

Future<String> ensureChangelog(
  Directory dataDir, {
  required String installedVersion,
  FetchReleaseHistory? fetch,
  DateTime? now,
}) =>
    ReleaseHistoryStore(
      dataDir: dataDir,
      installedVersion: installedVersion,
      fetch: fetch,
      now: now,
    ).ensure();