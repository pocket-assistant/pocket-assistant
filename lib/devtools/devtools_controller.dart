import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../agent/harness_factory.dart';
import 'adb_bridge.dart';
import 'devtools_proxy.dart';
import 'devtools_settings.dart';
import 'remote_adb_relay.dart';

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

/// Android 17 blocks inbound accepts on 100.64/10 until the local-network
/// permission is granted. Older builds and unit tests have no such method and
/// are treated as granted.
Future<bool> ensureLocalNetworkAccess() async {
  const channel = MethodChannel('pocketassistant/devtools');
  Future<bool> granted() async {
    try {
      return await channel.invokeMethod<bool>('localNetworkGranted') ?? true;
    } on MissingPluginException {
      return true;
    } on PlatformException {
      return true;
    }
  }

  if (await granted()) return true;
  for (var attempt = 0; attempt < 3; attempt++) {
    try {
      await channel.invokeMethod<bool>('requestLocalNetwork');
    } on MissingPluginException {
      return true;
    } on PlatformException {
      return true;
    }
    // The prompt reports nothing back: wait for the user, then ask the system.
    await Future<void>.delayed(const Duration(seconds: 1));
    if (await granted()) return true;
  }
  return false;
}

/// Keeps the wireless connection warm while Developer Tools is enabled.
class DevToolsController extends ChangeNotifier {
  DevToolsController({required this.settings});

  final DevToolsSettings settings;

  String status = 'Off';

  /// Tailnet share state, separate from [status] (the wireless link).
  String relayStatus = 'Off';
  bool busy = false;
  Future<void>? _connecting;
  DateTime? _lastAttempt;
  DevToolsProxy? _proxy;
  RemoteAdbRelay? _relay;
  Future<void> _relayQueue = Future<void>.value();
  String? _detectedHost;
  bool _disposed = false;

  Future<void> load() async {
    await settings.load();
    if (settings.enabled) {
      await _startProxy();
      unawaited(ensureConnected());
    }
    if (settings.share) unawaited(_queued(_applyShare));
  }

  Future<void> setEnabled(bool value) async {
    if (settings.enabled == value) return;
    if (value && !await ensureLocalNetworkAccess()) {
      if (_disposed) return;
      status = 'Local network permission denied';
      notifyListeners();
      return;
    }
    if (_disposed) return;
    // Start the proxy before the revision bump restarts Pi: the extension must
    // not load without a config file to call.
    if (value) await _startProxy();
    await settings.setEnabled(value);
    if (!value) {
      status = 'Off';
      notifyListeners();
      await _stopProxy();
      // Turning Developer Tools off must not leave adb listening on the
      // tailnet; the adb server it forwarded to is killed next.
      await _queued(_applyShare);
      unawaited(_killServer());
      return;
    }
    await ensureConnected();
    if (settings.share) await _queued(_applyShare);
  }

  /// Binding needs no adb server: a client that arrives before the loopback
  /// server exists is refused per connection and retries.
  Future<void> setShare(bool value) => _queued(() async {
    if (value && !await ensureLocalNetworkAccess()) {
      if (_disposed) return;
      relayStatus = 'Local network permission denied';
      notifyListeners();
      return;
    }
    await settings.setShare(value);
    if (!value) {
      await _stopRelay();
      relayStatus = 'Off';
      notifyListeners();
      return;
    }
    await _applyShare();
  });

  /// A manual address is used as given; detection only fills an empty field.
  Future<void> setHost(String value) => _queued(() async {
    await settings.setHost(value.trim());
    if (_sharing) await _startRelay();
  });

  /// Relay work is serialised so two toggles cannot race for the same port.
  /// Calls queued before dispose still land here, hence the _disposed guards.
  Future<void> _queued(Future<void> Function() action) {
    final next = _relayQueue.then((_) => action());
    _relayQueue = next.catchError((Object _) {});
    return next;
  }

  /// Sharing needs Developer Tools: they own the loopback server, and their
  /// off switch kills it.
  bool get _sharing => settings.share && settings.enabled;

  Future<void> _applyShare() async {
    if (_disposed) return;
    if (!_sharing) {
      await _stopRelay();
      if (!_disposed && relayStatus != 'Off') {
        relayStatus = settings.share ? 'Developer tools off' : 'Off';
        notifyListeners();
      }
      return;
    }
    // Android 17 refuses the tailnet inbound accept without the permission.
    if (!await ensureLocalNetworkAccess()) {
      if (_disposed) return;
      relayStatus = 'Local network permission denied';
      notifyListeners();
      return;
    }
    // The relay forwards to the loopback adb server; make sure it exists.
    await ensureConnected();
    if (_disposed) return;
    final detected = await detectTailscaleAddress();
    _detectedHost = detected;
    if (detected != null) await settings.setHost(detected, manual: false);
    await _startRelay();
  }

  Future<void> _startRelay() async {
    if (_disposed) return;
    final host = settings.host.trim();
    // A live relay on the same address stays up: a rebind would drop clients.
    final current = _relay;
    if (current != null && current.running && current.host == host) return;
    await _stopRelay();
    if (_disposed || !_sharing) return;
    if (host.isEmpty) {
      relayStatus = 'no Tailscale address';
      notifyListeners();
      return;
    }
    final relay = RemoteAdbRelay(host: host, port: AdbBridge.serverPort);
    try {
      await relay.start();
      if (_disposed) {
        await relay.stop();
        return;
      }
      _relay = relay;
      final detected = _detectedHost;
      relayStatus = detected != null && detected != host
          ? 'Sharing on ${relay.host}:${relay.boundPort} (detected $detected)'
          : 'Sharing on ${relay.host}:${relay.boundPort}';
    } on ArgumentError {
      // The relay refuses anything but a 100.64/10 tailnet address.
      relayStatus = 'Host must be a Tailscale 100.64/10 address';
    } on SocketException catch (e) {
      debugPrint('devtools: relay bind failed: $e');
      relayStatus =
          'Could not bind $host:${AdbBridge.serverPort} (${e.osError?.message ?? e.message})';
    } catch (e) {
      debugPrint('devtools: relay start failed: $e');
      relayStatus = 'Relay failed: $e';
    }
    if (_disposed) return;
    notifyListeners();
  }

  Future<void> _stopRelay() async {
    final relay = _relay;
    _relay = null;
    await relay?.stop();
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
      if (!layout.hasAdb) return;
      final result = await AdbBridge(layout).killServer();
      if (result.exitCode != 0) {
        debugPrint('devtools: kill-server exited ${result.exitCode}');
      }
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
    // A resume can land on a new tailnet address.
    if (_sharing) unawaited(_queued(_followAddress));
  }

  Future<void> _followAddress() async {
    if (_disposed || !_sharing) return;
    final before = settings.host;
    final detected = await detectTailscaleAddress();
    _detectedHost = detected;
    if (detected != null) await settings.setHost(detected, manual: false);
    if (_disposed) return;
    final relay = _relay;
    if (relay == null || !relay.running || settings.host != before) {
      await _startRelay();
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
    _disposed = true;
    unawaited(_stopProxy());
    unawaited(_stopRelay());
    super.dispose();
  }
}
