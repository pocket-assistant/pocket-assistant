import 'dart:io';

import 'package:flutter/services.dart';

import 'runtime_layout.dart';

/// Bridges the two places Android keeps the runtime: executable payload in
/// `nativeLibraryDir`, everything else in AAB/APK assets that must be copied out
/// on first run. Dart can reach neither by itself.
class RuntimeChannel {
  const RuntimeChannel([this.channel = const MethodChannel('pocketassistant/runtime')]);

  final MethodChannel channel;

  Future<String> nativeLibraryDir() async {
    final dir = await channel.invokeMethod<String>('nativeLibraryDir');
    if (dir == null || dir.isEmpty) {
      throw StateError('The platform did not report a nativeLibraryDir.');
    }
    return dir;
  }

  Future<int> copyAsset({required String asset, required String destination}) async {
    final bytes = await channel.invokeMethod<int>('copyAsset', {
      'asset': asset,
      'destination': destination,
    });
    return bytes ?? 0;
  }
}

/// Installs the bundled runtime on first run.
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
    void Function(String line)? onProgress,
  })  : _channel = channel ?? const RuntimeChannel(),
        _progress = onProgress ?? ((_) {});

  final RuntimeLayout layout;
  final RuntimeChannel _channel;
  final String assetRoot;
  final void Function(String line) _progress;

  /// True when the runtime is already extracted and complete.
  bool get isInstalled => layout.isReady;

  /// Copies the rootfs and Pi out of the APK and makes both usable. Safe to call
  /// when already installed: it returns immediately.
  Future<void> install({bool force = false}) async {
    if (isInstalled && !force) return;

    layout.dataDir.createSync(recursive: true);
    Directory(layout.tmpDir).createSync(recursive: true);

    final archive = File('${layout.dataDir.path}/rootfs.tar.gz');
    _progress('Copying the rootfs out of the app');
    await _channel.copyAsset(asset: '$assetRoot/rootfs.tar.gz', destination: archive.path);

    _progress('Extracting');
    if (!Directory(layout.rootfs).existsSync()) {
      Directory(layout.rootfs).createSync(recursive: true);
    }
    final tar = await Process.run('tar', ['-xzf', archive.path, '-C', layout.rootfs]);
    if (tar.exitCode != 0) {
      throw StateError('Extracting the rootfs failed: ${tar.stderr}');
    }
    archive.deleteSync();

    _progress('Installing Pi');
    final piBytes = await _channel.copyAsset(asset: '$assetRoot/pi', destination: layout.pi);
    if (piBytes == 0) throw StateError('Pi was copied as an empty file.');
    final chmod = await Process.run('chmod', ['755', layout.pi]);
    if (chmod.exitCode != 0) {
      throw StateError('Could not make Pi executable: ${chmod.stderr}');
    }

    if (!layout.isReady) {
      throw StateError('Runtime is still incomplete after installing: missing ${layout.missing.join(", ")}.');
    }
    _progress('Ready');
  }
}
