import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../runtime/runtime_layout.dart';

/// What an adb command said, or why it did not run.
class AdbVersion {
  const AdbVersion({
    required this.exitCode,
    required this.stdout,
    required this.stderr,
  });

  final int exitCode;
  final String stdout;
  final String stderr;

  String get report => [
    if (stdout.trim().isNotEmpty) stdout.trim(),
    if (stderr.trim().isNotEmpty) stderr.trim(),
    'exit $exitCode',
  ].join('\n');
}

/// Runs the adb client that ships as `libadb.so`.
///
/// This is the host side: the client's key lives in app-private storage, not in
/// the guest, so a tool call can never read the credential that authorizes the
/// phone. Developer Tools is the only caller.
class AdbBridge {
  AdbBridge(this.layout);

  final RuntimeLayout layout;

  /// The loopback port this build's adb server listens on. The relay forwards
  /// to the same port, so the two must agree.
  static int get serverPort => kDebugMode ? 5039 : 5038;

  Future<AdbVersion> version() => _run(const ['version']);

  /// Pairs with the phone's Wireless debugging dialog. [code] is one-time and
  /// is deliberately not logged, stored or echoed back.
  Future<AdbVersion> pair(String address, String code) =>
      _run(['pair', address, code], timeout: const Duration(seconds: 60));

  Future<AdbVersion> connect(String address) =>
      _run(['connect', address], timeout: const Duration(seconds: 30));

  Future<AdbVersion> devices() => _run(const ['devices', '-l']);

  /// Advertised `_adb-tls-connect` services, used to find the connect port
  /// after pairing without making the user copy it from Settings.
  Future<AdbVersion> mdnsServices() =>
      _run(const ['mdns', 'services'], timeout: const Duration(seconds: 15));

  /// Stops the app's adb server and its connections. The key stays on disk.
  Future<AdbVersion> killServer() =>
      _run(const ['kill-server'], timeout: const Duration(seconds: 10));

  /// Read-only device calls. Nothing here takes a free-form shell string.
  Future<AdbVersion> getProp() =>
      _run(const ['shell', 'getprop'], timeout: const Duration(seconds: 20));

  Future<AdbVersion> battery() => _run(const [
    'shell',
    'dumpsys',
    'battery',
  ], timeout: const Duration(seconds: 20));

  Future<AdbVersion> logcat({int lines = 200, String? tag}) {
    final args = ['logcat', '-d', '-t', '$lines'];
    if (tag != null && tag.isNotEmpty) args.addAll(['-s', tag]);
    return _run(args, timeout: const Duration(seconds: 30));
  }

  Future<AdbVersion> dumpsys(String service) =>
      _run(['shell', 'dumpsys', service], timeout: const Duration(seconds: 30));

  Future<AdbVersion> packages({bool thirdParty = false}) => _run([
    'shell',
    'pm',
    'list',
    'packages',
    if (thirdParty) '-3',
  ], timeout: const Duration(seconds: 30));

  Future<AdbVersion> window() => _run(const [
    'shell',
    'dumpsys',
    'window',
  ], timeout: const Duration(seconds: 30));

  /// One shell command, for the fallback executor. The tool server has already
  /// parsed its own arguments; nothing free-form reaches here without a token.
  Future<AdbVersion> shell(
    String command, {
    Duration timeout = const Duration(seconds: 30),
  }) => _run(['shell', command], timeout: timeout);

  /// Captures the screen as PNG bytes. exec-out avoids a temporary file on the
  /// phone.
  Future<List<int>> screenshot() async {
    final process = await Process.start(layout.adb, const [
      'exec-out',
      'screencap',
      '-p',
    ], environment: _environment).timeout(const Duration(seconds: 30));
    final bytes = <int>[];
    await for (final chunk in process.stdout) {
      bytes.addAll(chunk);
    }
    final code = await process.exitCode;
    if (code != 0) {
      final error = await utf8.decodeStream(process.stderr);
      throw ProcessException(
        'adb',
        const ['exec-out', 'screencap', '-p'],
        error.trim().isEmpty ? 'screencap failed' : error.trim(),
        code,
      );
    }
    return bytes;
  }

  /// The debug and release packages share the phone's loopback, so both would
  /// otherwise use one adb server on 5037. A debug app left installed then makes
  /// the release app talk to the debug server, and pairing times out. Give each
  /// build its own port.
  Map<String, String> get _environment {
    final home = Directory('${layout.dataDir.path}/adb-home')
      ..createSync(recursive: true);
    return {
      // adb is dynamically linked against the Termux libraries that ship as
      // jniLibs; nativeLibraryDir is where Android extracts them.
      'LD_LIBRARY_PATH': layout.nativeLibraryDir,
      'HOME': home.path,
      'PATH': '/system/bin:/system/xbin',
      'ANDROID_ADB_SERVER_PORT': '$serverPort',
      // The phone's server is spawned by this app's own client, same build, so
      // a mismatch cannot kill it. The LA client sets the flag for itself.
    };
  }

  Future<AdbVersion> _run(
    List<String> arguments, {
    Duration timeout = const Duration(seconds: 20),
  }) async {
    final result = await Process.run(
      layout.adb,
      arguments,
      environment: _environment,
      stdoutEncoding: utf8,
      stderrEncoding: utf8,
    ).timeout(timeout);
    return AdbVersion(
      exitCode: result.exitCode,
      stdout: '${result.stdout}',
      stderr: '${result.stderr}',
    );
  }
}
