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

  /// Expose the loopback adb server on the phone's tailnet IPv4. Needs
  /// [enabled]: Developer Tools owns that server and kills it when off.
  bool share = false;
  String host = '';

  /// Set once the user types a host; detection never overwrites it.
  bool hostManual = false;
  int revision = 0;

  File get _file => File('${_directory.path}/$_fileName');

  Future<void> load() async {
    try {
      if (!_file.existsSync()) return;
      final decoded = jsonDecode(_file.readAsStringSync());
      if (decoded is Map) {
        enabled = decoded['enabled'] == true;
        address = (decoded['address'] as String?) ?? '';
        share = decoded['share'] == true;
        host = (decoded['host'] as String?) ?? '';
        hostManual = decoded['hostManual'] == true;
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

  Future<void> setShare(bool value) async {
    if (share == value) return;
    share = value;
    notifyListeners();
    await _save();
  }

  /// Detection passes `manual: false`; a typed address wins for good.
  Future<void> setHost(String value, {bool manual = true}) async {
    if (!manual && hostManual) return;
    if (host == value && (!manual || hostManual)) return;
    host = value;
    if (manual) hostManual = true;
    notifyListeners();
    await _save();
  }

  Future<void> _save() async {
    try {
      _directory.createSync(recursive: true);
      _file.writeAsStringSync(
        jsonEncode({
          'enabled': enabled,
          'address': address,
          'share': share,
          'host': host,
          'hostManual': hostManual,
        }),
      );
    } catch (e) {
      debugPrint('devtools: could not save: $e');
    }
  }
}
