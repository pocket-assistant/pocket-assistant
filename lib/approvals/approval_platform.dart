import 'package:flutter/services.dart';

import 'approval_types.dart';

/// Android notification and tap plumbing for approval requests.
class ApprovalPlatform {
  static const _channel = MethodChannel('pocketassistant/approvals');
  static const _maxBody = 180;

  static Future<void> notify(ApprovalRequest request) async {
    final body = '${request.tool}: ${request.argsPreview}';
    final clipped = body.length <= _maxBody
        ? body
        : '${body.substring(0, _maxBody - 1)}…';
    try {
      await _channel.invokeMethod<void>('notify', {
        'id': request.id,
        'title': 'Approval needed',
        'body': clipped,
      });
    } catch (_) {
      // No platform channel in tests, or the notification failed; the card still shows.
    }
  }

  static Future<void> cancel(String id) async {
    try {
      await _channel.invokeMethod<void>('cancel', {'id': id});
    } catch (_) {
      // Missing plugin or the notification is already gone.
    }
  }

  static Future<String?> takePending() async {
    try {
      return await _channel.invokeMethod<String>('takeApprovalRequest');
    } catch (_) {
      return null;
    }
  }

  static void setHandler(void Function(String id) handler) {
    try {
      _channel.setMethodCallHandler((call) async {
        if (call.method == 'approvalTap') {
          final id = call.arguments;
          if (id is String) handler(id);
          return null;
        }
        throw MissingPluginException();
      });
    } catch (_) {
      // No platform channel in tests.
    }
  }

  static void clearHandler() {
    try {
      _channel.setMethodCallHandler(null);
    } catch (_) {
      // No platform channel in tests.
    }
  }
}
