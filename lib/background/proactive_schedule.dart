import 'package:flutter/services.dart';

/// Tells WorkManager how often to wake the app. The Dart side owns the value;
/// the platform only needs the number.
const _channel = MethodChannel('pocketassistant/background');

Future<void> scheduleProactive(int minutes) async {
  try {
    await _channel.invokeMethod<void>('scheduleProactive', {'minutes': minutes});
  } catch (_) {
    // A build without the channel (tests) simply keeps the default schedule.
  }
}
