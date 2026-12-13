import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import 'release_channel.dart';
import 'release_info.dart';
import 'update_platform.dart' as platform;

enum UpdateStage { idle, checking, available, downloading, downloaded, installing }

class Updater extends ChangeNotifier {
  Updater({
    Future<int> Function()? installedVersionCode,
    Future<String> Function({
      required File file,
      required String sha256,
      required int versionCode,
    })? install,
    Future<void> Function()? openInstallSettings,
    Future<Directory> Function()? cacheDirectory,
    ReleaseChannel channel = ReleaseChannel.stable,
    String? manifestUrl,
    String? downloadUrl,
    String? releasesApiUrl,
    String? releaseAssetBase,
    HttpClient? http,
  })  : _channel = channel,
        // Canary has no fixed URLs; check() fills them from the newest prerelease.
        versionUrl = manifestUrl ?? channel.versionUrl ?? '',
        apkUrl = downloadUrl ?? channel.apkUrl ?? '',
        _fixedUrls = manifestUrl != null || downloadUrl != null,
        _releasesApiUrl = releasesApiUrl ?? channel.releasesApi,
        _assetBase = releaseAssetBase ?? _defaultAssetBase,
        _installedVersionCode = installedVersionCode ?? platform.installedVersionCode,
        _install = install ?? platform.installApk,
        _openInstallSettings = openInstallSettings ?? platform.openInstallSettings,
        _cacheDirectory = cacheDirectory ?? getTemporaryDirectory,
        _http = http ?? HttpClient();

  final Future<int> Function() _installedVersionCode;
  final Future<String> Function({
    required File file,
    required String sha256,
    required int versionCode,
  }) _install;
  final Future<void> Function() _openInstallSettings;
  final Future<Directory> Function() _cacheDirectory;
  final HttpClient _http;
  final bool _fixedUrls;
  final String? _releasesApiUrl;
  final String _assetBase;
  String versionUrl;
  String apkUrl;
  ReleaseChannel _channel;
  bool _checkAgain = false;

  static const _defaultAssetBase =
      'https://github.com/pocket-assistant/pocket-assistant/releases/download';

  ReleaseChannel get channel => _channel;

  /// Switch channels in place. The next check reads the new URLs; a busy check
  /// is followed by one more check rather than silently using the old channel.
  void useChannel(ReleaseChannel channel) {
    if (_channel == channel) return;
    _channel = channel;
    versionUrl = channel.versionUrl ?? '';
    apkUrl = channel.apkUrl ?? '';
    // A download cannot be cancelled; let it finish and check the new channel
    // when the process is free again.
    if (_busy || stage == UpdateStage.downloading || stage == UpdateStage.installing) {
      _checkAgain = true;
      return;
    }
    release = null;
    error = null;
    progress = 0;
    stage = UpdateStage.idle;
    _emit();
    unawaited(check());
  }

  static const _timeout = Duration(seconds: 10);
  static const _idleTimeout = Duration(seconds: 30);

  UpdateStage stage = UpdateStage.idle;
  ReleaseInfo? release;
  double progress = 0;
  String? error;

  File? _file;
  bool _busy = false;
  bool _disposed = false;

  /// True when the newest published release is older than or equal to this one,
  /// or when the check itself failed.
  ///
  /// Two callers asking at once share one request: a channel change starts a
  /// check, and a tap on Updates must not read "busy" as "unreachable".
  Future<bool> check() {
    if (stage == UpdateStage.downloading || stage == UpdateStage.installing) {
      return Future.value(false);
    }
    final pending = _pending;
    if (pending != null) return pending;
    final future = _check();
    _pending = future;
    return future.whenComplete(() {
      if (identical(_pending, future)) _pending = null;
      if (_checkAgain &&
          stage != UpdateStage.downloading &&
          stage != UpdateStage.installing) {
        _checkAgain = false;
        unawaited(check());
      }
    });
  }

  Future<bool>? _pending;

  Future<bool> _check() async {
    final previous = stage;
    _busy = true;
    stage = UpdateStage.checking;
    _emit();
    try {
      final installed = await _installedVersionCode();
      if (installed <= 0) {
        // No platform (tests, desktop): nothing to compare.
        stage = UpdateStage.idle;
        return false;
      }
      if (_channel.isCanary && !_fixedUrls) {
        // Always resolve: a cached tag meant a release published after launch
        // was invisible until the channel was toggled.
        await _resolvePrerelease();
      }
      final request = await _http.getUrl(Uri.parse(versionUrl)).timeout(_timeout);
      final response = await request.close().timeout(_timeout);
      if (response.statusCode != HttpStatus.ok) {
        throw HttpException('HTTP ${response.statusCode}');
      }
      final body = await utf8.decodeStream(response).timeout(_timeout);
      final info = ReleaseInfo.parse(jsonDecode(body));
      if (info.versionCode == release?.versionCode &&
          stage == UpdateStage.downloaded) {
        return true;
      }
      if (info.isNewerThan(installed)) {
        release = info;
        error = null;
        stage = UpdateStage.available;
      } else {
        release = null;
        error = null;
        stage = UpdateStage.idle;
      }
      return true;
    } catch (e) {
      // Offline is normal at launch. Keep what we already know and stay quiet.
      debugPrint('update check failed: $e');
      stage = release == null ? UpdateStage.idle : previous;
      return false;
    } finally {
      _busy = false;
      _emit();
    }
  }

  /// Canary publishes a new prerelease per push, so its tag is read once from
  /// the releases list and its asset URLs are built from that tag.
  Future<void> _resolvePrerelease() async {
    final request = await _http.getUrl(Uri.parse(_releasesApiUrl!)).timeout(_timeout);
    request.headers
      ..set(HttpHeaders.acceptHeader, 'application/vnd.github+json')
      ..set(HttpHeaders.userAgentHeader, 'PocketAssistant')
      ..set('X-GitHub-Api-Version', '2022-11-28');
    final response = await request.close().timeout(_timeout);
    if (response.statusCode != HttpStatus.ok) {
      throw HttpException('HTTP ${response.statusCode}');
    }
    final decoded = jsonDecode(await utf8.decodeStream(response).timeout(_timeout));
    if (decoded is! List) throw const FormatException('releases is not a list');
    // The releases list is sorted by tag name, so pre+9 sits above pre+10
    // (string order). Newest means most recently published, not first.
    String? tag;
    DateTime? newest;
    for (final entry in decoded) {
      if (entry is! Map || entry['prerelease'] != true) continue;
      final name = entry['tag_name'];
      // The runtime payload now ships inside the app release that first needs
      // it, but the older `runtime-<hash>` payload releases are kept forever
      // and are still listed: they are not app builds and have no version.json.
      if (name is! String || !name.startsWith('v')) continue;
      final published = DateTime.tryParse('${entry['published_at']}');
      if (tag == null || (published != null && (newest == null || published.isAfter(newest)))) {
        tag = name;
        newest = published;
      }
    }
    if (tag == null) throw const FormatException('no prerelease');
    versionUrl = '$_assetBase/$tag/version.json';
    apkUrl = '$_assetBase/$tag/pocket-assistant.apk';
  }

  Future<void> download() async {
    final info = release;
    if (info == null || _busy) return;
    _busy = true;
    stage = UpdateStage.downloading;
    progress = 0;
    error = null;
    _emit();

    File? target;
    try {
      final directory = Directory('${(await _cacheDirectory()).path}/updates');
      await directory.create(recursive: true);
      final file = File('${directory.path}/pocket-assistant-${info.versionCode}.apk');
      target = file;
      if (await file.exists()) await file.delete();

      final request = await _http.getUrl(Uri.parse(apkUrl)).timeout(_timeout);
      final response = await request.close().timeout(_timeout);
      if (response.statusCode != HttpStatus.ok) {
        throw HttpException('HTTP ${response.statusCode}');
      }
      final total = response.contentLength > 0 ? response.contentLength : info.size;
      var received = 0;
      final sink = file.openWrite();
      try {
        await for (final chunk in response.timeout(_idleTimeout)) {
          sink.add(chunk);
          received += chunk.length;
          final next = total <= 0 ? 0.0 : (received / total).clamp(0.0, 1.0);
          if (next - progress >= 0.01) {
            progress = next;
            _emit();
          }
        }
      } finally {
        await sink.close();
      }
      if (received != info.size) {
        throw const FormatException('size');
      }

      final digest = await sha256.bind(file.openRead()).first;
      if (digest.toString() != info.sha256) {
        throw const FormatException('checksum');
      }

      _file = file;
      progress = 1;
      stage = UpdateStage.downloaded;
    } catch (e) {
      final failed = target;
      if (failed != null) await _deleteQuietly(failed);
      _file = null;
      progress = 0;
      stage = UpdateStage.available;
      error = _friendly(e);
      debugPrint('update download failed: $e');
    } finally {
      _busy = false;
      _emit();
    }
  }

  /// Returns "started", "permission" or "failed".
  Future<String> install() async {
    final info = release;
    final file = _file;
    if (info == null || file == null || _busy) return 'failed';
    _busy = true;
    stage = UpdateStage.installing;
    error = null;
    _emit();
    try {
      final result = await _install(
        file: file,
        sha256: info.sha256,
        versionCode: info.versionCode,
      );
      if (result == 'permission') {
        error = 'Allow installs from Pocket Assistant, then try again.';
      } else if (result != 'started') {
        error = 'The installer did not open ($result).';
      }
      return result;
    } catch (e) {
      error = 'The installer refused the update.';
      debugPrint('update install failed: $e');
      return 'failed';
    } finally {
      stage = UpdateStage.downloaded;
      _busy = false;
      _emit();
    }
  }

  Future<void> openInstallSettings() => _openInstallSettings();

  String _friendly(Object error) {
    final text = error.toString();
    if (text.contains('checksum')) {
      return 'The download did not match the release checksum.';
    }
    if (text.contains('size')) return 'The download was incomplete.';
    if (error is TimeoutException) return 'The update server took too long.';
    if (error is HttpException) return 'The update server returned an error.';
    return 'The update download failed.';
  }

  Future<void> _deleteQuietly(File file) async {
    try {
      await file.delete();
    } on FileSystemException {
      return;
    }
  }

  void _emit() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _http.close(force: true);
    super.dispose();
  }
}
