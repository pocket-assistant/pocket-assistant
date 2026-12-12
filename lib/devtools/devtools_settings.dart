import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

/// Canary builds opt into Developer Tools until the release gate exists. The
/// stable workflow does not set this, so a stable APK never creates the bridge.
const bool devToolsBuild = bool.fromEnvironment(
  'DEVTOOLS',
  defaultValue: false,
);

/// App-owned Developer Tools state. No secret lives here: the ADB key is in
/// adb-home and the pairing code is never stored.
class DevToolsSettings extends ChangeNotifier {
  DevToolsSettings({required Directory dataDir}) : _directory = dataDir;

  static const _fileName = 'devtools.json';

  final Directory _directory;

  bool enabled = false;
  String address = '';
  int revision = 0;

  File get _file => File('${_directory.path}/$_fileName');

  Future<void> load() async {
    try {
      if (!_file.existsSync()) return;
      final decoded = jsonDecode(_file.readAsStringSync());
      if (decoded is Map) {
        enabled = decoded['enabled'] == true;
        address = (decoded['address'] as String?) ?? '';
      }
    } catch (e) {
      debugPrint('devtools: could not load: $e');
    }
  }

  Future<void> setEnabled(bool value) async {
    if (enabled == value) return;
    enabled = value;
    revision++;
    notifyListeners();
    await _save();
  }

  Future<void> setAddress(String value) async {
    if (address == value) return;
    address = value;
    notifyListeners();
    await _save();
  }

  Future<void> _save() async {
    try {
      _directory.createSync(recursive: true);
      _file.writeAsStringSync(
        jsonEncode({'enabled': enabled, 'address': address}),
      );
    } catch (e) {
      debugPrint('devtools: could not save: $e');
    }
  }
}
