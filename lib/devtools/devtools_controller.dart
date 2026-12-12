import 'dart:async';

import 'package:flutter/foundation.dart';

import '../agent/harness_factory.dart';
import 'adb_bridge.dart';
import 'devtools_proxy.dart';
import 'devtools_settings.dart';

/// The first `_adb-tls-connect` address in `adb mdns services` output.
String? findConnectAddress(String output) {
  for (final line in output.split('\n')) {
    if (!line.contains('_adb-tls-connect._tcp')) continue;
    final match = RegExp(r'(\d{1,3}(?:\.\d{1,3}){3}:\d+)').firstMatch(line);
    if (match != null) return match.group(1);
  }
  return null;
}

bool adbHasDevice(String output) =>
    RegExp(r'^\S+\s+device\b', multiLine: true).hasMatch(output);

bool adbConnected(AdbVersion version) =>
    version.exitCode == 0 &&
    (version.stdout.contains('connected to') ||
        version.stdout.contains('already connected'));

/// Keeps the wireless connection warm while Developer Tools is enabled.
class DevToolsController extends ChangeNotifier {
  DevToolsController({required this.settings});

  final DevToolsSettings settings;

  String status = 'Off';
  bool busy = false;
  Future<void>? _connecting;
  DateTime? _lastAttempt;
  DevToolsProxy? _proxy;

  Future<void> load() async {
    await settings.load();
    if (settings.enabled) {
      await _startProxy();
      unawaited(ensureConnected());
    }
  }

  Future<void> setEnabled(bool value) async {
    if (settings.enabled == value) return;
    // Start the proxy before the revision bump restarts Pi: the extension must
    // not load without a config file to call.
    if (value) await _startProxy();
    await settings.setEnabled(value);
    if (!value) {
      status = 'Off';
      notifyListeners();
      await _stopProxy();
      unawaited(_killServer());
      return;
    }
    await ensureConnected();
  }

  Future<void> _startProxy() async {
    if (_proxy != null) return;
    try {
      final layout = await currentRuntimeLayout();
      if (!layout.hasAdb) {
        debugPrint('devtools: no adb payload, tools unavailable');
        return;
      }
      final proxy = DevToolsProxy(bridge: AdbBridge(layout), layout: layout);
      await proxy.start();
      _proxy = proxy;
    } catch (e) {
      debugPrint('devtools: proxy start failed: $e');
    }
  }

  Future<void> _stopProxy() async {
    await _proxy?.stop();
    _proxy = null;
  }

  Future<void> _killServer() async {
    try {
      final layout = await currentRuntimeLayout();
      if (layout.hasAdb) await AdbBridge(layout).killServer();
    } catch (e) {
      debugPrint('devtools: kill-server failed: $e');
    }
  }

  /// Reconnect after launch, resume or a toggle. The last address is tried
  /// first; if the port changed, mDNS finds the current one.
  Future<void> ensureConnected() async {
    if (!settings.enabled) {
      status = 'Off';
      notifyListeners();
      return;
    }
    if (_connecting != null) return _connecting;
    final now = DateTime.now();
    if (_lastAttempt != null &&
        now.difference(_lastAttempt!) < const Duration(seconds: 10)) {
      return;
    }
    _lastAttempt = now;
    _connecting = _connect();
    try {
      await _connecting;
    } finally {
      _connecting = null;
    }
  }

  Future<void> _connect() async {
    busy = true;
    status = 'Connecting…';
    notifyListeners();
    try {
      final layout = await currentRuntimeLayout();
      if (!layout.hasAdb) {
        status = 'No adb payload';
        return;
      }
      final bridge = AdbBridge(layout);
      final devices = await bridge.devices();
      if (adbHasDevice(devices.stdout)) {
        status = 'Connected';
        return;
      }
      if (settings.address.isNotEmpty) {
        final result = await bridge.connect(settings.address);
        if (adbConnected(result)) {
          status = 'Connected';
          return;
        }
      }
      for (var attempt = 0; attempt < 3; attempt++) {
        final mdns = await bridge.mdnsServices();
        final found = findConnectAddress(mdns.stdout);
        if (found != null) {
          final result = await bridge.connect(found);
          if (adbConnected(result)) {
            await settings.setAddress(found);
            status = 'Connected';
            return;
          }
        }
        await Future<void>.delayed(const Duration(seconds: 1));
      }
      status = 'Not connected';
    } catch (e) {
      debugPrint('devtools: connect failed: $e');
      status = 'Not connected';
    } finally {
      busy = false;
      notifyListeners();
    }
  }

  Future<void> markConnected(String address) async {
    // A manual pair/connect is the opt-in: keep the connection warm from now on.
    if (!settings.enabled) {
      await _startProxy();
      await settings.setEnabled(true);
    }
    await settings.setAddress(address);
    status = 'Connected';
    notifyListeners();
  }

  @override
  void dispose() {
    unawaited(_stopProxy());
    super.dispose();
  }
}
