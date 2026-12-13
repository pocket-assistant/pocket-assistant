import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';

/// Every release build sets this, and debug builds always have it; only a
/// hand-built APK without the define can ship without the bridge.
const bool devToolsBuild = bool.fromEnvironment(
  'DEVTOOLS',
  defaultValue: false,
);

/// App-owned Developer Tools state. The ADB key is in adb-home and the pairing
/// code is never stored; [remoteToken] is the tailnet bearer token and stays in
/// this directory, never in the repo or a log.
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

  /// Bearer token for the tailnet tool listener. Generated once, then kept so
  /// the LA client's environment stays valid across launches.
  String remoteToken = '';

  /// Device tools write to the phone from the tailnet only when the user says
  /// so. Loopback writes are always allowed; Chief only reads.
  bool allowRemoteWrites = false;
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
        remoteToken = (decoded['remoteToken'] as String?) ?? '';
        allowRemoteWrites = decoded['allowRemoteWrites'] == true;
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

  /// Called before the tool server starts; the first launch mints the token.
  Future<void> ensureRemoteToken() async {
    if (remoteToken.isNotEmpty) return;
    final random = Random.secure();
    remoteToken = base64UrlEncode(
      List<int>.generate(32, (_) => random.nextInt(256)),
    );
    notifyListeners();
    await _save();
  }

  Future<void> setAllowRemoteWrites(bool value) async {
    if (allowRemoteWrites == value) return;
    allowRemoteWrites = value;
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
          'remoteToken': remoteToken,
          'allowRemoteWrites': allowRemoteWrites,
        }),
      );
    } catch (e) {
      debugPrint('devtools: could not save: $e');
    }
  }
}
