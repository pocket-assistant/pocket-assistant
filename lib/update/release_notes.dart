import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../app_version.dart';
import 'release_channel.dart';

class ReleaseNotes {
  const ReleaseNotes({
    required this.version,
    required this.title,
    required this.body,
  });

  final String version;
  final String title;
  final String body;
}

typedef ReleaseNotesFetch = Future<ReleaseNotes?> Function(String version);

/// Shows the GitHub release notes once per installed version.
///
/// The marker lives beside provider.json, not in it: a corrupt changelog must
/// never take the settings with it.
class ReleaseNotesStore {
  ReleaseNotesStore({
    required Directory dataDir,
    this.version = appVersion,
    this.channel = ReleaseChannel.stable,
    this.fetch,
  }) : _directory = dataDir;

  final Directory _directory;
  final String version;
  final ReleaseChannel channel;
  final ReleaseNotesFetch? fetch;

  File get _file => File('${_directory.path}/changelog.json');

  Future<ReleaseNotes?> takeUnseen() async {
    String? seen;
    try {
      if (_file.existsSync()) {
        final decoded = jsonDecode(_file.readAsStringSync());
        if (decoded is Map && decoded['seen'] is String) {
          seen = decoded['seen'] as String;
        }
      }
    } catch (e) {
      debugPrint('changelog: could not read marker: $e');
    }
    if (seen == version) return null;

    final notes = await (fetch ?? (value) => _fetchFromGitHub(value, channel))(version);
    if (notes == null) return null;
    try {
      _directory.createSync(recursive: true);
      _file.writeAsStringSync(jsonEncode({'seen': version}));
    } catch (e) {
      debugPrint('changelog: could not save marker: $e');
    }
    return notes;
  }

  static Future<ReleaseNotes?> _fetchFromGitHub(
    String version,
    ReleaseChannel channel,
  ) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
    try {
      final request = await client.getUrl(Uri.parse(channel.notesUrlFor(version)));
      request.headers
        ..set(HttpHeaders.acceptHeader, 'application/vnd.github+json')
        ..set(HttpHeaders.userAgentHeader, 'PocketAssistant/$version')
        ..set('X-GitHub-Api-Version', '2022-11-28');
      final response = await request.close().timeout(const Duration(seconds: 10));
      if (response.statusCode != HttpStatus.ok) return null;
      final raw = await response.transform(utf8.decoder).join();
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      final title = (decoded['name'] as String?)?.trim();
      final body = (decoded['body'] as String?)?.trim();
      if (body == null || body.isEmpty) return null;
      return ReleaseNotes(
        version: version,
        title: (title == null || title.isEmpty) ? 'Pocket Assistant $version' : title,
        body: body.length > 20000 ? body.substring(0, 20000) : body,
      );
    } catch (e) {
      debugPrint('changelog: could not fetch notes: $e');
      return null;
    } finally {
      client.close(force: true);
    }
  }
}