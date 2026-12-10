import 'dart:io';

import 'package:flutter/services.dart';

/// Android 13+ hides the foreground-service notification until the user allows
/// it, and a service without one is easier for the system to kill. Asked for on
/// the first turn, which is when the service starts mattering.
Future<void> requestNotificationPermission() async {
  if (!Platform.isAndroid) return;
  try {
    await const MethodChannel('pocketassistant/permissions')
        .invokeMethod('requestNotifications');
  } catch (_) {
    // No activity (tests) or the platform refused; the turn still runs.
  }
}
