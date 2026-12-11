import 'dart:async';
import 'dart:convert';
import 'dart:io';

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
  static bool installed(RuntimeLayout layout) =>
      File('${layout.rootfs}/usr/bin/git').existsSync() &&
      File('${layout.rootfs}/usr/bin/gh').existsSync();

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

      onProgress?.call('Installing git, gh and certificates…');
      await _run(runtime, [
        '/usr/bin/apt-get',
        '-o',
        'APT::Sandbox::User=root',
        'install',
        '-y',
        '--no-install-recommends',
        'gh',
        'git',
        'ca-certificates',
      ]);

      if (!installed(layout)) {
        throw StateError('apt finished but git or gh is still missing.');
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
