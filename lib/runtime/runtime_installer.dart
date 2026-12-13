import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';

import 'proot_runtime.dart';
import 'runtime_dns.dart';
import 'runtime_layout.dart';

/// Bridges the two places Android keeps the runtime: executable payload in
/// `nativeLibraryDir`, everything else in AAB/APK assets that must be copied out
/// on first run. Dart can reach neither by itself.
class RuntimeChannel {
  const RuntimeChannel([
    this.channel = const MethodChannel('pocketassistant/runtime'),
  ]);

  final MethodChannel channel;

  Future<String> nativeLibraryDir() async {
    final dir = await channel.invokeMethod<String>('nativeLibraryDir');
    if (dir == null || dir.isEmpty) {
      throw StateError('The platform did not report a nativeLibraryDir.');
    }
    return dir;
  }

  Future<int> copyAsset({
    required String asset,
    required String destination,
  }) async {
    final bytes = await channel.invokeMethod<int>('copyAsset', {
      'asset': asset,
      'destination': destination,
    });
    return bytes ?? 0;
  }

  /// An asset as text, or null when this build does not ship it.
  Future<String?> readAsset(String asset) =>
      channel.invokeMethod<String>('readAsset', {'asset': asset});

  /// True when the APK has assets under [asset]. A build without the runtime
  /// payload answers false and downloads it instead.
  Future<bool> hasAssetDirectory(String asset) async =>
      await channel.invokeMethod<bool>('hasAssetDirectory', {'asset': asset}) ??
      false;

  /// The resolvers of the network the phone is on. Android owns this knowledge;
  /// the guest cannot discover it, because PRoot does not proxy DNS.
  Future<List<String>> dnsServers() async {
    final servers = await channel.invokeMethod<List<Object?>>('dnsServers');
    return (servers ?? const [])
        .whereType<String>()
        .where((s) => s.isNotEmpty)
        .toList(growable: false);
  }
}

/// The published payload this build should download, written by
/// `tool/runtime_archive.sh` and shipped as `assets/runtime.json`.
class RuntimeManifest {
  RuntimeManifest({
    required this.url,
    required this.sha256,
    required this.size,
    required this.pins,
  });

  final String url;
  final String sha256;
  final int size;
  final String pins;

  static final _shaPattern = RegExp(r'^[0-9a-f]{64}$');

  /// Throws [FormatException] on anything unexpected, like `ReleaseInfo`.
  factory RuntimeManifest.fromJsonString(String source) {
    final decoded = jsonDecode(source);
    if (decoded is! Map) {
      throw const FormatException('runtime.json is not an object');
    }
    String need(String key) {
      final value = decoded[key];
      if (value is! String || value.isEmpty) {
        throw FormatException('runtime.json is missing $key');
      }
      return value;
    }

    final url = need('url');
    final sha = need('sha256');
    final size = decoded['size'];
    if (!url.startsWith('http://') && !url.startsWith('https://')) {
      throw const FormatException('runtime.json url is not a URL');
    }
    if (!_shaPattern.hasMatch(sha)) {
      throw const FormatException('runtime.json sha256 is not a hex digest');
    }
    if (size is! int || size <= 0) {
      throw const FormatException('runtime.json size is missing');
    }
    return RuntimeManifest(
      url: url,
      sha256: sha,
      size: size,
      pins: need('pins'),
    );
  }
}

/// A runtime install failure whose message is written for the user.
class RuntimeDownloadException implements Exception {
  const RuntimeDownloadException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Installs the runtime on first run.
///
/// Extraction uses the platform `tar` rather than a Dart tar reader: a rootfs
/// contains symlinks, device nodes and ownership we would otherwise have to
/// reproduce, and getting that subtly wrong produces a runtime that starts and
/// then fails somewhere unrelated.
class RuntimeInstaller {
  RuntimeInstaller({
    required this.layout,
    RuntimeChannel? channel,
    this.assetRoot = 'runtime',
    this.manifestAsset = 'runtime.json',
    void Function(String line)? onProgress,
    this.onDownloadProgress,
    this.http,
    this.verifyAfterInstall = true,
  }) : _channel = channel ?? const RuntimeChannel(),
       _progress = onProgress ?? ((_) {});

  final RuntimeLayout layout;
  final RuntimeChannel _channel;
  final String assetRoot;
  final String manifestAsset;
  final void Function(String line) _progress;

  /// Bytes received and the expected total, for a download indicator.
  final void Function(int received, int total)? onDownloadProgress;

  /// Injected in tests. A client the installer opens for one download is
  /// closed again; a caller's is the caller's to dispose.
  final HttpClient? http;

  /// Runs Pi once through PRoot after installing. Off only in tests: on a phone
  /// this is the difference between "installed" and "installed and starts",
  /// and the first real user would otherwise be the smoke test.
  final bool verifyAfterInstall;

  static const _connectTimeout = Duration(seconds: 10);
  static const _idleTimeout = Duration(seconds: 30);

  /// True when the runtime is already extracted and complete.
  bool get isInstalled => layout.isReady;

  /// The manifest of the payload that is installed, written beside it so a
  /// later APK can tell whether it ships a newer one.
  String get installedManifestPath =>
      '${layout.dataDir.path}/runtime-installed.json';

  /// The pins of the installed payload, or null when this install predates the
  /// record or came from the build's own assets.
  String? get installedPins {
    final file = File(installedManifestPath);
    if (!file.existsSync()) return null;
    try {
      return RuntimeManifest.fromJsonString(file.readAsStringSync()).pins;
    } on FormatException {
      return null;
    } on FileSystemException {
      return null;
    }
  }

  /// True when the manifest this build ships names a different payload than the
  /// one installed, so a new rootfs or Pi reaches a phone that installed an
  /// older app. An install with no record counts as different: the app cannot
  /// tell, and one re-download is cheaper than a runtime that silently lacks
  /// the payload the build expects.
  Future<bool> needsUpdate() async {
    if (!isInstalled) return false;
    // A build that bundles assets/runtime installed what it carries.
    if (await _channel.hasAssetDirectory(assetRoot)) return false;
    try {
      return (await _manifest()).pins != installedPins;
    } on RuntimeDownloadException {
      return false;
    }
  }

  /// Installs the rootfs and Pi and makes both usable. Safe to call when
  /// already installed: it returns immediately unless the build ships a
  /// manifest for different pins.
  ///
  /// A build that still bundles `assets/runtime` copies out of the APK. Every
  /// other build downloads the published archive once, verifies it, and keeps
  /// it so a reinstall does not download 147 MB again.
  Future<void> install({bool force = false}) async {
    if (!force && isInstalled && !await needsUpdate()) return;

    layout.dataDir.createSync(recursive: true);
    Directory(layout.tmpDir).createSync(recursive: true);

    // A failed extraction leaves a partial rootfs and an old archive behind.
    // Clear both so a retry cannot inherit the previous attempt's tree.
    if (Directory(layout.rootfs).existsSync()) {
      Directory(layout.rootfs).deleteSync(recursive: true);
    }
    final archive = File('${layout.dataDir.path}/rootfs.bin');
    if (archive.existsSync()) archive.deleteSync();

    final (payload, manifest) = await _payload();

    if (payload == null) {
      _progress('Copying the rootfs out of the app');
      await _channel.copyAsset(
        asset: '$assetRoot/rootfs.bin',
        destination: archive.path,
      );
    } else {
      // Same filesystem as the extracted rootfs, so this is a rename.
      File('${payload.path}/rootfs.bin').renameSync(archive.path);
    }

    _progress('Extracting');
    if (!Directory(layout.rootfs).existsSync()) {
      Directory(layout.rootfs).createSync(recursive: true);
    }
    final tar = await Process.run('tar', [
      '-xzf',
      archive.path,
      '-C',
      layout.rootfs,
    ]);
    if (tar.exitCode != 0) {
      throw StateError('Extracting the rootfs failed: ${tar.stderr}');
    }
    archive.deleteSync();

    _progress('Installing Pi');
    final piBytes = payload == null
        ? await _channel.copyAsset(
            asset: '$assetRoot/pi',
            destination: layout.pi,
          )
        : File('${payload.path}/pi').renameSync(layout.pi).lengthSync();
    if (piBytes == 0) throw StateError('Pi was copied as an empty file.');
    final chmod = await Process.run('chmod', ['755', layout.pi]);
    if (chmod.exitCode != 0) {
      throw StateError('Could not make Pi executable: ${chmod.stderr}');
    }

    _progress('Configuring DNS');
    await RuntimeDns(layout, lookup: _channel.dnsServers).ensure(force: true);

    if (!layout.isReady) {
      throw StateError(
        'Runtime is still incomplete after installing: missing ${layout.missing.join(", ")}.',
      );
    }

    if (verifyAfterInstall) {
      _progress('Checking that Pi starts');
      final smoke = await ProotRuntime(layout, channel: _channel).smokeTest();
      if (!smoke.ok) {
        // The command's own output is the only useful diagnosis here; wrapping
        // it in "install failed" without it produces a bug report that says
        // nothing.
        throw StateError(
          'The runtime installed but Pi did not start: ${smoke.detail}',
        );
      }
      _progress('Runtime ready (${smoke.detail})');
    } else {
      _progress('Ready');
    }

    if (manifest == null) {
      // Installed from this build's own assets: there is no published manifest
      // to remember, and a stale record would report an update that is not
      // there.
      final record = File(installedManifestPath);
      if (record.existsSync()) record.deleteSync();
    } else {
      File(installedManifestPath).writeAsStringSync(
        jsonEncode({
          'url': manifest.url,
          'sha256': manifest.sha256,
          'size': manifest.size,
          'pins': manifest.pins,
        }),
      );
    }
  }

  /// The manifest this build ships, or a failure written for the user.
  Future<RuntimeManifest> _manifest() async {
    final source = await _channel.readAsset(manifestAsset);
    if (source == null) {
      throw const RuntimeDownloadException(
        'This build has no runtime payload. Update the app.',
      );
    }
    try {
      return RuntimeManifest.fromJsonString(source);
    } on FormatException catch (e) {
      throw RuntimeDownloadException('The runtime manifest is invalid ($e).');
    }
  }

  /// The staged payload and the manifest it came from, or `(null, null)` when
  /// it has to be copied out of the APK's bundled assets.
  Future<(Directory?, RuntimeManifest?)> _payload() async {
    if (await _channel.hasAssetDirectory(assetRoot)) return (null, null);

    final manifest = await _manifest();
    final archive = await _cached(manifest);
    _progress('Extracting the runtime archive');
    final tar = await Process.run('tar', [
      '-xzf',
      archive.path,
      '-C',
      layout.tmpDir,
    ]);
    if (tar.exitCode != 0) {
      throw StateError('Extracting the runtime archive failed: ${tar.stderr}');
    }
    final staged = Directory(layout.tmpDir);
    if (!File('${staged.path}/rootfs.bin').existsSync() ||
        !File('${staged.path}/pi').existsSync()) {
      throw StateError('The runtime archive is missing rootfs.bin or pi.');
    }
    return (staged, manifest);
  }

  /// The verified archive: `runtime-<sha>.tar.gz` in app storage. Only ever
  /// renamed there after the checksum matched, so its presence is the cache.
  Future<File> _cached(RuntimeManifest manifest) async {
    final cached = File(
      '${layout.dataDir.path}/runtime-${manifest.sha256}.tar.gz',
    );
    if (cached.existsSync()) return cached;

    final target = File('${layout.dataDir.path}/runtime-download.tar.gz');
    if (target.existsSync()) target.deleteSync();
    _progress('Downloading the runtime');
    final client = http ?? HttpClient();
    try {
      final request = await client
          .getUrl(Uri.parse(manifest.url))
          .timeout(_connectTimeout);
      final response = await request.close().timeout(_connectTimeout);
      if (response.statusCode != HttpStatus.ok) {
        throw HttpException('HTTP ${response.statusCode}');
      }
      final total = response.contentLength > 0
          ? response.contentLength
          : manifest.size;
      var received = 0;
      var shown = -1;
      final sink = target.openWrite();
      try {
        await for (final chunk in response.timeout(_idleTimeout)) {
          sink.add(chunk);
          received += chunk.length;
          onDownloadProgress?.call(received, total);
          final percent = total <= 0 ? 0 : received * 100 ~/ total;
          if (percent != shown && percent % 5 == 0) {
            shown = percent;
            _progress('Downloading the runtime… $percent%');
          }
        }
      } finally {
        await sink.close();
      }
      if (received != manifest.size) {
        throw const RuntimeDownloadException(
          'The runtime download was incomplete.',
        );
      }
      final digest = await sha256.bind(target.openRead()).first;
      if (digest.toString() != manifest.sha256) {
        throw const RuntimeDownloadException(
          'The runtime download did not match its checksum.',
        );
      }
    } catch (e) {
      _deleteQuietly(target);
      if (e is RuntimeDownloadException) rethrow;
      throw RuntimeDownloadException(
        'Could not download the runtime (${_reason(e)}).',
      );
    } finally {
      if (http == null) client.close(force: true);
    }
    target.renameSync(cached.path);
    // A new payload means the previous archive is dead weight in app storage.
    for (final old in layout.dataDir.listSync().whereType<File>()) {
      final name = old.uri.pathSegments.last;
      if (name.startsWith('runtime-') && name.endsWith('.tar.gz')) {
        if (old.path != cached.path) _deleteQuietly(old);
      }
    }
    return cached;
  }

  static String _reason(Object error) {
    if (error is TimeoutException) return 'the connection timed out';
    if (error is SocketException) return 'no connection';
    if (error is HttpException) return error.message;
    return '$error';
  }

  static void _deleteQuietly(File file) {
    try {
      if (file.existsSync()) file.deleteSync();
    } on FileSystemException {
      return;
    }
  }
}