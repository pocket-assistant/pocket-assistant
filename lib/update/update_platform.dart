import 'dart:io';

import 'package:flutter/services.dart';

/// The three things only Android can do: report the installed version, verify
/// the APK and hand it to the system installer. Everything else is Dart.
const _channel = MethodChannel('pocketassistant/update');

Future<int> installedVersionCode() async {
  if (!Platform.isAndroid) return 0;
  final version = await _channel.invokeMapMethod<String, Object?>('version');
  return (version?['versionCode'] as num?)?.toInt() ?? 0;
}

/// Returns "started", "permission" when the user must allow installs first,
/// or throws when the file fails verification.
Future<String> installApk({
  required File file,
  required String sha256,
  required int versionCode,
}) async {
  if (!Platform.isAndroid) return 'unsupported';
  return await _channel.invokeMethod<String>('install', {
        'path': file.path,
        'sha256': sha256,
        'versionCode': versionCode,
      }) ??
      'failed';
}

Future<void> openInstallSettings() async {
  if (!Platform.isAndroid) return;
  await _channel.invokeMethod<void>('openInstallSettings');
}
