import 'dart:io';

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
    this.verifyAfterInstall = true,
  }) : _channel = channel ?? const RuntimeChannel(),
       _progress = onProgress ?? ((_) {});

  final RuntimeLayout layout;
  final RuntimeChannel _channel;
  final String assetRoot;
  final void Function(String line) _progress;

  /// Runs Pi once through PRoot after installing. Off only in tests: on a phone
  /// this is the difference between "installed" and "installed and starts",
  /// and the first real user would otherwise be the smoke test.
  final bool verifyAfterInstall;

  /// True when the runtime is already extracted and complete.
  bool get isInstalled => layout.isReady;

  /// Copies the rootfs and Pi out of the APK and makes both usable. Safe to call
  /// when already installed: it returns immediately.
  Future<void> install({bool force = false}) async {
    if (isInstalled && !force) return;

    layout.dataDir.createSync(recursive: true);
    Directory(layout.tmpDir).createSync(recursive: true);

    // A failed extraction leaves a partial rootfs and an old archive behind.
    // Clear both so a retry cannot inherit the previous attempt's tree.
    if (Directory(layout.rootfs).existsSync()) {
      Directory(layout.rootfs).deleteSync(recursive: true);
    }
    final staleArchive = File('${layout.dataDir.path}/rootfs.bin');
    if (staleArchive.existsSync()) staleArchive.deleteSync();

    final archive = File('${layout.dataDir.path}/rootfs.bin');
    _progress('Copying the rootfs out of the app');
    await _channel.copyAsset(
      asset: '$assetRoot/rootfs.bin',
      destination: archive.path,
    );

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
    final piBytes = await _channel.copyAsset(
      asset: '$assetRoot/pi',
      destination: layout.pi,
    );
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
  }
}
