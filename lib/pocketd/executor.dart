import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

import '../devtools/adb_bridge.dart';

/// What a device command said, or why it did not run.
class ExecResult {
  const ExecResult({
    required this.exit,
    required this.out,
    required this.err,
    this.unavailable = false,
  });

  /// 1 with [unavailable] set: Shizuku is not there to ask.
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
/// knows whether the shell came from Shizuku or adb.
abstract class DeviceExecutor {
  Future<ExecResult> exec(String command, {Duration timeout});
}

/// Runs a command as the shell UID through the Shizuku manager app.
class ShizukuExecutor implements DeviceExecutor {
  static const MethodChannel _channel = MethodChannel(
    'pocketassistant/shizuku',
  );

  /// False when the platform has no Shizuku channel at all (an older build or a
  /// test host); then Shizuku is not merely stopped, it cannot be used.
  Future<bool> get supported async {
    try {
      await _channel.invokeMethod<Object?>('status');
      return true;
    } on MissingPluginException {
      return false;
    } catch (_) {
      // The channel exists and answered with an error: Shizuku owns the state.
      return true;
    }
  }

  /// Opens the Shizuku manager, or its store page when it is missing.
  Future<bool> openManager() async {
    try {
      return await _channel.invokeMethod<bool>('open') ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<Map<String, Object?>> status() async {
    try {
      return await _channel.invokeMapMethod<String, Object?>('status') ??
          const {'available': false, 'error': 'no answer'};
    } on MissingPluginException {
      return const {'available': false, 'error': 'shizuku bridge missing'};
    } on PlatformException catch (e) {
      return {'available': false, 'error': e.message ?? e.code};
    }
  }

  Future<void> requestPermission() async {
    try {
      await _channel.invokeMethod<Object?>('request');
    } on MissingPluginException {
      // Nothing to request; the status stays "not available".
    } on PlatformException {
      // The dialog is the manager's; a refusal shows in the next status.
    }
  }

  @override
  Future<ExecResult> exec(
    String command, {
    Duration timeout = const Duration(seconds: 30),
  }) async {
    if (command.trim().isEmpty) {
      return const ExecResult.unavailable('empty command');
    }
    try {
      final reply = await _channel
          .invokeMapMethod<String, Object?>('exec', {
            'command': command,
            'timeoutMs': timeout.inMilliseconds,
          })
          .timeout(timeout + const Duration(seconds: 5));
      if (reply == null) return const ExecResult.unavailable('no answer');
      if (reply['available'] == false) {
        return ExecResult.unavailable(
          '${reply['error'] ?? 'shizuku unavailable'}',
        );
      }
      return ExecResult(
        exit: (reply['exit'] as num?)?.toInt() ?? 1,
        out: (reply['out'] as String?) ?? '',
        err: (reply['err'] as String?) ?? '',
      );
    } on MissingPluginException {
      return const ExecResult.unavailable('shizuku bridge missing');
    } on TimeoutException {
      return const ExecResult.unavailable('shizuku did not answer');
    } on PlatformException catch (e) {
      return ExecResult.unavailable(e.message ?? e.code);
    }
  }
}

/// Fallback for a build whose platform has no Shizuku channel: adb is already
/// paired, and its shell runs as the shell UID too. Marked as a fallback, not a
/// substitute: the tool server prefers Shizuku whenever the bridge answers.
class AdbExecutor implements DeviceExecutor {
  AdbExecutor(this.bridge);

  final AdbBridge bridge;

  @override
  Future<ExecResult> exec(
    String command, {
    Duration timeout = const Duration(seconds: 30),
  }) async {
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
