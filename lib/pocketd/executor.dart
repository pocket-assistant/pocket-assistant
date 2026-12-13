import 'dart:async';
import 'dart:io';

import '../devtools/adb_bridge.dart';

/// What a device command said, or why it did not run.
class ExecResult {
  const ExecResult({
    required this.exit,
    required this.out,
    required this.err,
    this.unavailable = false,
  });

  /// 1 with [unavailable] set: no shell could run at all.
  const ExecResult.unavailable(String reason)
    : exit = 1,
      out = '',
      err = reason,
      unavailable = true;

  final int exit;
  final String out;
  final String err;

  /// True when no shell could run at all, as opposed to a command that failed.
  final bool unavailable;

  bool get ok => !unavailable && exit == 0;
}

/// Where device commands run. One implementation, so the tool server never
/// knows how the shell was reached.
abstract class DeviceExecutor {
  Future<ExecResult> exec(String command, {Duration timeout});
}

/// Runs a command as the shell UID through the adb client bundled with the
/// runtime. The key stays in app-private storage, never in the guest.
class AdbExecutor implements DeviceExecutor {
  AdbExecutor(this.bridge);

  final AdbBridge bridge;

  @override
  Future<ExecResult> exec(
    String command, {
    Duration timeout = const Duration(seconds: 30),
  }) async {
    if (!bridge.layout.hasAdb) {
      return const ExecResult.unavailable(
        'adb payload not installed (Settings → Runtime → Install)',
      );
    }
    try {
      final result = await bridge.shell(command, timeout: timeout);
      return ExecResult(
        exit: result.exitCode,
        out: result.stdout,
        err: result.stderr,
      );
    } on ProcessException catch (e) {
      return ExecResult.unavailable(e.message);
    } on TimeoutException {
      return const ExecResult.unavailable('adb timed out');
    }
  }
}
