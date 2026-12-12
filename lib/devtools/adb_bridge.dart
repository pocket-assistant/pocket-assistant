import 'dart:convert';
import 'dart:io';

import '../runtime/runtime_layout.dart';

/// What `adb version` said, or why it did not run.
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
/// phone. Developer Tools is the only caller; nothing here touches the network
/// until a device command is added.
class AdbBridge {
  AdbBridge(this.layout);

  final RuntimeLayout layout;

  Future<AdbVersion> version() async {
    final home = Directory('${layout.dataDir.path}/adb-home')
      ..createSync(recursive: true);
    final result = await Process.run(
      layout.adb,
      const ['version'],
      environment: {
        // adb is dynamically linked against the Termux libraries that ship as
        // jniLibs; nativeLibraryDir is where Android extracts them.
        'LD_LIBRARY_PATH': layout.nativeLibraryDir,
        'HOME': home.path,
        'PATH': '/system/bin:/system/xbin',
      },
      stdoutEncoding: utf8,
      stderrEncoding: utf8,
    ).timeout(const Duration(seconds: 20));
    return AdbVersion(
      exitCode: result.exitCode,
      stdout: '${result.stdout}',
      stderr: '${result.stderr}',
    );
  }
}
