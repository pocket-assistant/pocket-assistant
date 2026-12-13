import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Public OAuth App (device flow, no client secret on the device).
const githubClientId = 'Ov23li2LHSJzJRIK1zYr';
const githubRepo = 'pocket-assistant/pocket-assistant';

/// Areas a report can be filed under. Each one has an `area:<slug>` label in
/// the repository; the app sends labels but never creates them.
const reportAreas = [
  'app',
  'home',
  'preview',
  'tasks',
  'proactive',
  'chat',
  'connectors',
  'runtime',
  'other',
];

/// Maps a free-form area to a known slug. An unknown area becomes `other` so
/// the app never invents a label.
String reportArea(String? raw) {
  final slug = (raw ?? '')
      .trim()
      .toLowerCase()
      .replaceAll(RegExp(r'[^a-z0-9-]+'), '-')
      .replaceAll(RegExp(r'-{2,}'), '-')
      .replaceAll(RegExp(r'^-+|-+$'), '');
  return reportAreas.contains(slug) ? slug : 'other';
}

final _secure = const FlutterSecureStorage();
const _tokenKey = 'github_report_token';

Future<String?> storedGithubToken() async {
  try {
    return await _secure.read(key: _tokenKey);
  } catch (_) {
    return null;
  }
}

Future<void> storeGithubToken(String token) async {
  await _secure.write(key: _tokenKey, value: token);
}

Future<void> clearGithubToken() async {
  await _secure.delete(key: _tokenKey);
}

class DeviceCode {
  const DeviceCode({
    required this.deviceCode,
    required this.userCode,
    required this.verificationUri,
    required this.expiresIn,
    required this.interval,
  });

  final String deviceCode;
  final String userCode;
  final String verificationUri;
  final int expiresIn;
  final int interval;

  static DeviceCode parse(Map<String, Object?> map) => DeviceCode(
        deviceCode: '${map['device_code']}',
        userCode: '${map['user_code']}',
        verificationUri: '${map['verification_uri']}',
        expiresIn: (map['expires_in'] as num?)?.toInt() ?? 900,
        interval: (map['interval'] as num?)?.toInt() ?? 5,
      );
}

/// Starts the device flow: the user opens [DeviceCode.verificationUri] and
/// enters [DeviceCode.userCode].
Future<DeviceCode> startDeviceFlow({String clientId = githubClientId}) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
  try {
    final request = await client
        .postUrl(Uri.parse('https://github.com/login/device/code'))
        .timeout(const Duration(seconds: 10));
    request.headers
      ..set(HttpHeaders.acceptHeader, 'application/json')
      ..contentType = ContentType.json;
    request.write(jsonEncode({'client_id': clientId, 'scope': 'public_repo'}));
    final response = await request.close().timeout(const Duration(seconds: 15));
    final body = await utf8.decodeStream(response);
    if (response.statusCode != 200) {
      throw HttpException('GitHub returned ${response.statusCode}');
    }
    return DeviceCode.parse(jsonDecode(body) as Map<String, Object?>);
  } finally {
    client.close(force: true);
  }
}

/// Polls until the user approves, the code expires, or they deny. Returns the
/// token; throws with a readable message otherwise.
Future<String> waitForDeviceToken(
  DeviceCode code, {
  String clientId = githubClientId,
}) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
  var interval = Duration(seconds: code.interval);
  final deadline = DateTime.now().add(Duration(seconds: code.expiresIn));
  try {
    while (DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(interval);
      final request = await client
          .postUrl(Uri.parse('https://github.com/login/oauth/access_token'))
          .timeout(const Duration(seconds: 10));
      request.headers
        ..set(HttpHeaders.acceptHeader, 'application/json')
        ..contentType = ContentType.json;
      request.write(jsonEncode({
        'client_id': clientId,
        'device_code': code.deviceCode,
        'grant_type': 'urn:ietf:params:oauth:grant-type:device_code',
      }));
      final response = await request.close().timeout(const Duration(seconds: 15));
      final body = await utf8.decodeStream(response);
      final map = jsonDecode(body) as Map<String, Object?>;
      final token = map['access_token'];
      if (token is String && token.isNotEmpty) return token;
      switch (map['error']) {
        case 'authorization_pending':
          break;
        case 'slow_down':
          interval += const Duration(seconds: 5);
        case 'access_denied':
          throw const HttpException('GitHub authorization was denied.');
        case 'expired_token':
          throw const HttpException('The GitHub code expired. Try again.');
        default:
          throw HttpException('GitHub said: ${map['error'] ?? 'unknown error'}');
      }
    }
    throw const HttpException('The GitHub code expired. Try again.');
  } finally {
    client.close(force: true);
  }
}

class BugReport {
  const BugReport({
    required this.summary,
    required this.steps,
    required this.expected,
    required this.actual,
    required this.version,
    required this.device,
    this.area = 'app',
  });

  final String summary;
  final String steps;
  final String expected;
  final String actual;
  final String version;
  final String device;
  final String area;

  /// The channel the build came from: `0.11.3-pre+4` is a pre-release,
  /// `0.11.3` is stable.
  String get channel => version.contains('-pre') ? 'pre-release' : 'stable';

  String get areaSlug => reportArea(area);

  List<String> get labels => ['from-app', 'bug', channel, 'area:$areaSlug'];

  String get title => summary.trim().isEmpty ? 'Bug report from the app' : summary.trim();

  String markdown() {
    String block(String value) => value.trim().isEmpty ? '_Not provided._' : value.trim();
    return [
      '### What happened',
      '',
      block(steps),
      '',
      '### Expected',
      '',
      block(expected),
      '',
      '### Actual',
      '',
      block(actual),
      '',
      '---',
      '',
      '- Version: $version',
      '- Channel: $channel',
      '- Area: $areaSlug',
      '- Device: $device',
      '',
      '<!-- pocket-report:${title.hashCode} -->',
    ].join('\n');
  }
}

Future<int> createGithubIssue({
  required String token,
  required BugReport report,
}) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
  try {
    // GitHub answers 422 when the token may not apply a label (a reporter
    // without push access, a label removed upstream). File the same issue
    // without labels rather than lose the report.
    for (final labels in [report.labels, const <String>[]]) {
      final request = await client
          .postUrl(Uri.parse('https://api.github.com/repos/$githubRepo/issues'))
          .timeout(const Duration(seconds: 10));
      request.headers
        ..set(HttpHeaders.authorizationHeader, 'Bearer $token')
        ..set(HttpHeaders.acceptHeader, 'application/vnd.github+json')
        ..set('X-GitHub-Api-Version', '2022-11-28')
        ..set(HttpHeaders.userAgentHeader, 'PocketAssistant')
        ..contentType = ContentType.json;
      request.write(jsonEncode({
        'title': report.title,
        'body': report.markdown(),
        if (labels.isNotEmpty) 'labels': labels,
      }));
      final response = await request.close().timeout(const Duration(seconds: 20));
      final body = await utf8.decodeStream(response);
      if (response.statusCode == 201) {
        final map = jsonDecode(body) as Map<String, Object?>;
        return (map['number'] as num?)?.toInt() ?? 0;
      }
      if (response.statusCode == 401) {
        throw const HttpException('GitHub sign-in expired. Sign in again.');
      }
      final retry = response.statusCode == 422 && labels.isNotEmpty;
      if (!retry) {
        throw HttpException('GitHub returned ${response.statusCode}');
      }
    }
    throw const HttpException('GitHub returned 422');
  } finally {
    client.close(force: true);
  }
}
