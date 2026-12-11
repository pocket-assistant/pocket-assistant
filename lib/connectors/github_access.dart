import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'package:path_provider/path_provider.dart';

import '../runtime/proot_runtime.dart';
import '../runtime/runtime_dns.dart';
import '../runtime/runtime_installer.dart';
import '../runtime/runtime_layout.dart';
import 'apt_proxy.dart';
import 'connector_settings.dart';
import 'nango_client.dart';

/// Installs the packages the agent's git and gh access needs. This is the slow,
/// opt-in, network-dependent half; the token itself never enters the guest.
class GitHubAccess {
  static Future<void>? _installFuture;

  static bool installed(RuntimeLayout layout) =>
      File('${layout.rootfs}/usr/bin/git').existsSync() &&
      File('${layout.rootfs}/usr/bin/gh').existsSync();

  /// The single entry point for the UI and the background warm-up. Concurrent
  /// callers share one install; a finished install is a file check.
  static Future<void> ensureInstalled(RuntimeLayout layout, {ConnectorSettings? settings}) {
    if (installed(layout)) return Future<void>.value();
    return _installFuture ??= _install(layout, settings).whenComplete(() {
      _installFuture = null;
    });
  }

  static Future<void> _install(RuntimeLayout layout, ConnectorSettings? settings) async {
    await install(layout);
    settings?.markGitReady();
  }

  /// Pre-install the binaries in the background once a GitHub connection exists.
  /// It grants nothing by itself: the token and the proxy stay off until the
  /// user flips the switch.
  static Future<void> warm(ConnectorSettings settings) async {
    final directory = await getApplicationSupportDirectory();
    final nativeLibs = await const RuntimeChannel().nativeLibraryDir();
    final layout = RuntimeLayout(dataDir: directory, nativeLibraryDir: nativeLibs);
    if (!layout.isReady || installed(layout)) return;

    final client = await settings.client();
    if (client == null) return;
    try {
      final connections = await client.connections();
      if (!connections.any((connection) => connection.providerConfigKey == 'github')) return;
    } catch (e) {
      debugPrint('github access: warm check failed: $e');
      return;
    } finally {
      client.close();
    }
    try {
      await ensureInstalled(layout, settings: settings);
    } catch (e) {
      // The switch will retry; a background failure must not surface as an
      // unhandled async error.
      debugPrint('github access: warm install failed: $e');
    }
  }

  /// Proves the Nango key is allowed to read the GitHub access token before we
  /// install anything. A 403 here means automatic auth is not possible with this
  /// key; the UI should say so instead of leaving a proxy that cannot work.
  static Future<void> verifyToken(ConnectorSettings settings) async {
    final client = await settings.client();
    if (client == null) throw StateError('Add a Nango key first.');
    try {
      final connections = await client.connections();
      NangoConnection? github;
      for (final connection in connections) {
        if (connection.providerConfigKey == 'github') {
          github = connection;
          break;
        }
      }
      if (github == null) throw StateError('Connect GitHub first.');
      await client.connectionToken('github', github.id);
    } finally {
      client.close();
    }
  }

  static Future<void> install(
    RuntimeLayout layout, {
    void Function(String message)? onProgress,
    RuntimeChannel? channel,
  }) async {
    if (!layout.isReady) {
      throw StateError('Install the runtime before enabling git access.');
    }
    final runtime = ProotRuntime(layout);
    Directory(layout.tmpDir).createSync(recursive: true);
    Directory(layout.workspace).createSync(recursive: true);
    Directory(layout.sessions).createSync(recursive: true);
    Directory(layout.guestWorkspace).createSync(recursive: true);
    await RuntimeDns(layout, lookup: (channel ?? const RuntimeChannel()).dnsServers).ensure();

    if (installed(layout)) return;

    final proxy = AptProxy();
    await proxy.start();
    final aptConfig = File('${layout.rootfs}/etc/apt/apt.conf.d/99pocket-proxy');
    aptConfig.parent.createSync(recursive: true);
    aptConfig.writeAsStringSync('Acquire::http::Proxy "http://${proxy.host}";\n');

    var updateLog = '';
    try {
      onProgress?.call('Updating package lists…');
      updateLog = await _run(runtime, [
        '/usr/bin/apt-get',
        '-o',
        'APT::Sandbox::User=root',
        'update',
      ]);

      final lists = Directory('${layout.rootfs}/var/lib/apt/lists');
      final downloaded = lists.existsSync() && lists.listSync().isNotEmpty;
      if (!downloaded) {
        throw StateError(
          'The sandbox could not download the Ubuntu package lists.\n$updateLog',
        );
      }

      // dpkg makes backup hardlinks while unpacking, and Android denies link()
      // inside app data. Download the debs with apt, then extract their data
      // directly with tar --hard-dereference; no maintainer scripts and no dpkg.
      // shortcut: no dpkg database, upgrade to a prebuilt rootfs if apt is
      // needed for anything else later.
      onProgress?.call('Downloading git, gh and certificates…');
      String? downloadError;
      try {
        await _run(runtime, [
          '/usr/bin/apt-get',
          '-o',
          'APT::Sandbox::User=root',
          'install',
          '--download-only',
          '--no-upgrade',
          '-y',
          '--no-install-recommends',
          'gh',
          'git',
          'ca-certificates',
        ]);
      } catch (e) {
        // A previous half-finished unpack can make apt refuse; the archives may
        // still be there, so let extraction try.
        downloadError = e.toString();
        debugPrint('github access: download-only failed: $e');
      }

      final archives = Directory('${layout.rootfs}/var/cache/apt/archives');
      final debs = archives.existsSync()
          ? archives
              .listSync()
              .whereType<File>()
              .where((file) => file.path.endsWith('.deb'))
              .toList()
          : <File>[];
      if (debs.isEmpty) {
        throw StateError(
          'apt downloaded no packages.${downloadError == null ? '' : '\n$downloadError'}',
        );
      }

      onProgress?.call('Unpacking git and gh…');
      await _run(runtime, [
        '/usr/bin/bash',
        '-lc',
        r'''
set -e
for deb in /var/cache/apt/archives/*.deb; do
  [ -f "$deb" ] || continue
  dpkg-deb --fsys-tarfile "$deb" | tar -x --hard-dereference -C /
done
/usr/sbin/ldconfig 2>/dev/null || true
if [ -x /usr/sbin/update-ca-certificates ]; then
  /usr/sbin/update-ca-certificates || true
fi
''',
      ]);

      await _run(runtime, ['/usr/bin/git', '--version']);
      await _run(runtime, ['/usr/bin/gh', '--version']);

      if (!installed(layout)) {
        throw StateError('git or gh is still missing after unpacking.');
      }
    } catch (e) {
      throw StateError('$e${updateLog.isEmpty ? '' : '\n\napt update output:\n$updateLog'}');
    } finally {
      if (aptConfig.existsSync()) aptConfig.deleteSync();
      await proxy.stop();
    }
  }

  static Future<String> _run(ProotRuntime runtime, List<String> args) async {
    final process = await Process.start(
      runtime.layout.proot,
      runtime.wrap(args),
      workingDirectory: runtime.layout.dataDir.path,
      environment: {
        ...runtime.environment,
        'DEBIAN_FRONTEND': 'noninteractive',
      },
    );
    final output = StringBuffer();
    final stdoutDone = process.stdout
        .transform(const Utf8Decoder(allowMalformed: true))
        .listen(output.write)
        .asFuture<void>();
    final stderrDone = process.stderr
        .transform(const Utf8Decoder(allowMalformed: true))
        .listen(output.write)
        .asFuture<void>();

    int code;
    try {
      code = await process.exitCode.timeout(const Duration(minutes: 10));
      await Future.wait([stdoutDone, stderrDone]);
    } on TimeoutException {
      process.kill();
      throw StateError('Package installation timed out.');
    }

    final text = output.toString().trim();
    if (code != 0) {
      final tail = text.length > 1200 ? text.substring(text.length - 1200) : text;
      throw StateError('apt-get failed ($code): $tail');
    }
    return text;
  }
}
