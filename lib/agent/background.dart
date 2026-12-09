import 'package:flutter/services.dart';

/// Keeps the process alive while a turn is in flight. No-op where the platform
/// channel is absent, such as widget tests.
class BackgroundWork {
  static const _channel = MethodChannel('pocketassistant/background');

  static Future<void> start() async {
    try {
      await _channel.invokeMethod('start');
    } catch (_) {
      // Tests and unsupported platforms have no service to start.
    }
  }

  static Future<void> stop() async {
    try {
      await _channel.invokeMethod('stop');
    } catch (_) {}
  }
}
