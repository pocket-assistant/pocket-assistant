import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'runtime_dns.dart';
import 'runtime_installer.dart';
import 'runtime_layout.dart';

/// Outcome of running one short command through PRoot.
///
/// The detail carries the command's own stderr, because "the runtime failed to
/// start" without the linker's sentence is not diagnosable remotely.
class ProotSmokeResult {
  const ProotSmokeResult({
    required this.ok,
    required this.detail,
    this.exitCode,
  });

  final bool ok;
  final String detail;
  final int? exitCode;

  @override
  String toString() => ok ? 'ok: $detail' : 'failed: $detail';
}

/// The on-device runtime: PRoot, a glibc rootfs, and Pi inside it.
///
/// No virtual machine and no hypervisor. PRoot is a ptrace-based path
/// translator, which is why it runs on a stock Samsung phone where an AVF guest
/// cannot.
class ProotRuntime {
  ProotRuntime(this.layout, {RuntimeChannel? channel})
    : _channel = channel ?? const RuntimeChannel();

  final RuntimeLayout layout;
  final RuntimeChannel _channel;

  static const fetchRuntimeScript = 'tool/fetch_runtime.sh';

  /// PRoot cannot find its own loader or libtalloc by itself on Android: the
  /// paths baked into the termux build point at a prefix that does not exist in
  /// our app. These are not optional and their absence is not self-explanatory.
  Map<String, String> get environment => {
    'PROOT_LOADER': layout.loader,
    'LD_LIBRARY_PATH': layout.nativeLibraryDir,
    'PROOT_TMP_DIR': layout.tmpDir,
    'HOME': '/root',
    // inherited from the app, which uses Android's own PATH; the guest needs
    // its own or every command inside fails with "not found"
    'PATH': '/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin',
  };

  /// `-0` fakes uid 0 inside; `-b` binds the device files Android apps expect;
  /// `-w` sets the working directory so Pi does not inherit ours.
  List<String> wrap(List<String> command) => [
    '-0',
    '-r',
    layout.rootfs,
    '-b',
    '/dev',
    '-b',
    '/proc',
    '-b',
    '/sys',
    '-b',
    '${layout.workspace}:/workspace',
    '-w',
    '/workspace',
    ...command,
  ];

  /// Pi in RPC mode with a fixed session under the persistent workspace, so
  /// restarting the app resumes the same conversation and context.
  List<String> get piArgs => wrap([
    '/usr/local/bin/pi',
    '--mode',
    'rpc',
    '--session-dir',
    '/workspace/.pi/sessions',
    '--session-id',
    'pocket',
  ]);

  Future<Process> startPi() async {
    if (!layout.isReady) {
      throw StateError(
        'Runtime is incomplete at ${layout.dataDir.path}: missing ${layout.missing.join(", ")}. '
        'Run $fetchRuntimeScript and tool/bundle_runtime.sh, then reinstall the app.',
      );
    }
    Directory(layout.tmpDir).createSync(recursive: true);
    Directory(layout.workspace).createSync(recursive: true);
    Directory(layout.sessions).createSync(recursive: true);
    Directory(layout.guestWorkspace).createSync(recursive: true);
    // Last chance to heal DNS: an existing install can predate the write, or
    // the phone may have moved networks since.
    await RuntimeDns(layout, lookup: _channel.dnsServers).ensure();
    return Process.start(
      layout.proot,
      piArgs,
      workingDirectory: layout.dataDir.path,
      environment: environment,
    );
  }

  /// Runs `pi --version` through PRoot once, to prove execution and dynamic
  /// linking actually work on this device.
  ///
  /// This catches what file-existence checks cannot: a libtalloc whose SONAME
  /// does not match the binary, a loader at the wrong path, an ELF Android's
  /// linker refuses to map. It is deliberately short: Pi's `--version` does not
  /// touch the network or the model.
  Future<ProotSmokeResult> smokeTest({
    Duration timeout = const Duration(seconds: 45),
  }) async {
    if (!layout.isReady) {
      return ProotSmokeResult(
        ok: false,
        detail: 'missing ${layout.missing.join(", ")}',
      );
    }

    Directory(layout.tmpDir).createSync(recursive: true);
    Directory(layout.workspace).createSync(recursive: true);
    Directory(layout.sessions).createSync(recursive: true);
    Directory(layout.guestWorkspace).createSync(recursive: true);
    try {
      await RuntimeDns(layout, lookup: _channel.dnsServers).ensure();
    } catch (_) {
      // DNS is not needed for --version, and an unusable resolver is reported
      // separately; do not turn it into an execution failure.
    }

    Process process;
    try {
      process = await Process.start(
        layout.proot,
        wrap(['/usr/local/bin/pi', '--version']),
        workingDirectory: layout.dataDir.path,
        environment: environment,
      );
    } on ProcessException catch (e) {
      return ProotSmokeResult(
        ok: false,
        detail: 'could not execute ${layout.proot}: ${e.message}',
      );
    }

    final stdoutText = process.stdout
        .transform(const Utf8Decoder(allowMalformed: true))
        .join();
    final stderrText = process.stderr
        .transform(const Utf8Decoder(allowMalformed: true))
        .join();

    try {
      final output = await Future.wait([stdoutText, stderrText])
          .timeout(timeout);
      final exitCode = await process.exitCode.timeout(timeout);
      final stderr = output[1].trim();
      final stdout = output[0].trim();
      final seen = stderr.isNotEmpty ? stderr : stdout;
      final firstLine = seen.isEmpty ? '(no output)' : seen.split('\n').first;

      if (exitCode == 0) {
        return ProotSmokeResult(
          ok: true,
          exitCode: exitCode,
          detail: firstLine,
        );
      }
      return ProotSmokeResult(
        ok: false,
        exitCode: exitCode,
        detail:
            'pi --version exited $exitCode: ${seen.isEmpty ? '(no output)' : seen}',
      );
    } on TimeoutException {
      process.kill();
      return ProotSmokeResult(
        ok: false,
        detail: 'pi --version did not finish within ${timeout.inSeconds}s',
      );
    }
  }
}
