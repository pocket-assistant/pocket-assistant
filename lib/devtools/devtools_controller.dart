import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../agent/background.dart';
import '../agent/harness_factory.dart';
import '../pocketd/executor.dart';
import '../pocketd/pocketd.dart';
import 'adb_bridge.dart';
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

/// Owns the device-tool server while Developer Tools is enabled.
///
/// Device commands run as the shell UID through Shizuku; adb pairing stays as
/// an optional, legacy way to reach a phone that has no Shizuku yet.
class DevToolsController extends ChangeNotifier {
  DevToolsController({required this.settings});

  final DevToolsSettings settings;

  String status = 'Off';

  /// Tailnet listener state, separate from [status] (the legacy wireless link).
  String relayStatus = 'Off';

  /// not installed / stopped / permission needed / ready, from the bridge.
  String shizukuStatus = 'unknown';
  bool shizukuReady = false;

  /// The bridge's own last bind failure, shown on the Developer card.
  String? shizukuError;
  bool busy = false;
  Future<void>? _connecting;
  DateTime? _lastAttempt;
  PocketdServer? _server;
  Future<void> _queue = Future<void>.value();
  bool _disposed = false;

  String? get tailnetUrl => _server?.tailnetUrl;
  String get remoteToken => settings.remoteToken;

  List<String> auditTail({int lines = 10}) =>
      _server?.auditTail(lines: lines) ?? const [];

  Future<void> load() async {
    await settings.load();
    await settings.ensureRemoteToken();
    if (settings.enabled) {
      await _startServer();
      // No adb: a running Shizuku is asked for its grant as soon as the app
      // starts, so the tools are live before the agent needs them.
      await connectShizuku();
      unawaited(ensureConnected());
    }
    if (settings.share) {
      // A process restarted by the worker has no UI state; sharing still owns
      // the service.
      unawaited(BackgroundWork.setRemote(true));
      unawaited(_queued(_applyShare));
    }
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
    // Start the server before the revision bump restarts Pi: the extension must
    // not load without a config file to call.
    if (value) {
      await _startServer();
      await connectShizuku();
    }
    await settings.setEnabled(value);
    if (!value) {
      status = 'Off';
      notifyListeners();
      await _stopServer();
      relayStatus = 'Off';
      notifyListeners();
      await _queued(_applyShare);
      // Turning Developer Tools off must not leave a legacy adb server up.
      unawaited(_killServer());
      return;
    }
    await ensureConnected();
    if (settings.share) await _queued(_applyShare);
  }

  Future<void> setShare(bool value) => _queued(() async {
    if (value && !await ensureLocalNetworkAccess()) {
      if (_disposed) return;
      relayStatus = 'Local network permission denied';
      notifyListeners();
      return;
    }
    await settings.setShare(value);
    // Remote access owns the service, not just the turn that happens to run.
    await BackgroundWork.setRemote(value);
    if (!value) {
      await _server?.setTailnet(null);
      relayStatus = 'Off';
      notifyListeners();
      return;
    }
    await _applyShare();
  });

  /// A manual address is used as given; detection only fills an empty field.
  Future<void> setHost(String value) => _queued(() async {
    await settings.setHost(value.trim());
    if (_sharing) await _applyShare();
  });

  /// Binding needs no adb server and no Pi: an unreachable tailnet just leaves
  /// the listener closed until the next resume tries again.
  Future<void> _queued(Future<void> Function() action) {
    final next = _queue.then((_) => action());
    _queue = next.catchError((Object _) {});
    return next;
  }

  /// Sharing needs Developer Tools: they own the server, and their off switch
  /// closes it.
  bool get _sharing => settings.share && settings.enabled;

  Future<void> _applyShare() async {
    if (_disposed) return;
    final server = _server;
    if (!_sharing || server == null) {
      await server?.setTailnet(null);
      if (!_disposed) {
        relayStatus = settings.share && !settings.enabled
            ? 'Developer tools off'
            : 'Off';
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
    final detected = await detectTailscaleAddress();
    if (detected != null) await settings.setHost(detected, manual: false);
    if (_disposed) return;
    final host = settings.host.trim();
    if (host.isEmpty) {
      relayStatus = 'no Tailscale address';
      notifyListeners();
      return;
    }
    try {
      await server.setTailnet(host);
      relayStatus = 'Serving ${server.tailnetUrl}';
    } on ArgumentError {
      // The server refuses anything but a 100.64/10 tailnet address.
      relayStatus = 'Host must be a Tailscale 100.64/10 address';
    } on SocketException catch (e) {
      debugPrint('devtools: tailnet bind failed: $e');
      relayStatus =
          'Could not bind $host:${server.tailnetPort} (${e.osError?.message ?? e.message})';
    } catch (e) {
      debugPrint('devtools: tailnet start failed: $e');
      relayStatus = 'Share failed: $e';
    }
    if (_disposed) return;
    notifyListeners();
  }

  Future<void> _startServer() async {
    if (_server != null) {
      await refreshShizuku();
      return;
    }
    try {
      final layout = await currentRuntimeLayout();
      final shizuku = ShizukuExecutor();
      DeviceExecutor executor = shizuku;
      if (!await shizuku.supported) {
        // No Shizuku channel in this platform at all. A stopped or uninstalled
        // Shizuku still has the channel, so it answers 503 instead.
        if (layout.hasAdb) executor = AdbExecutor(AdbBridge(layout));
      }
      final server = PocketdServer(
        executor: executor,
        settings: settings,
        layout: layout,
      );
      await server.start();
      _server = server;
      await refreshShizuku();
    } catch (e) {
      debugPrint('devtools: tool server start failed: $e');
    }
  }

  Future<void> _stopServer() async {
    final server = _server;
    _server = null;
    await server?.stop();
    shizukuReady = false;
    shizukuStatus = 'unknown';
    shizukuError = null;
  }

  /// Connects to a running Shizuku and asks for the grant. Called on launch,
  /// on resume and when Developer Tools is switched on. Shizuku itself still
  /// starts outside the app: one tap in the manager, or adb/root once per boot.
  Future<void> connectShizuku() async {
    await refreshShizuku();
    if (_disposed || shizukuReady) return;
    if (shizukuStatus == 'permission needed') await requestShizuku();
  }

  /// Opens the Shizuku app, or its store page when it is not installed.
  Future<void> openShizuku() async {
    await ShizukuExecutor().openManager();
    await refreshShizuku();
  }

  /// Reads the bridge's own state; the Developer screen calls this on a timer.
  Future<void> refreshShizuku() async {
    final map = await ShizukuExecutor().status();
    final lastError = (map['lastError'] as String?)?.trim();
    shizukuError = (lastError == null || lastError.isEmpty) ? null : lastError;
    final available = map['available'] != false;
    final running = map['running'] == true;
    final installed = map['installed'] == true;
    final granted = map['granted'] == true;
    shizukuReady = running && granted;
    if (!available) {
      final error = '${map['error'] ?? ''}';
      shizukuStatus = error.contains('bridge missing')
          ? 'bridge missing'
          : 'unavailable';
    } else if (!running) {
      shizukuStatus = installed
          ? (shizukuError != null && shizukuError!.contains('answer')
              ? 'not answering'
              : 'stopped')
          : 'not installed';
    } else if (!granted) {
      shizukuStatus = 'permission needed';
    } else {
      shizukuStatus = 'ready';
    }
    if (!_disposed) notifyListeners();
  }

  Future<void> requestShizuku() async {
    await ShizukuExecutor().requestPermission();
    // The manager's dialog answers asynchronously; the next status sees it.
    await refreshShizuku();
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

  /// Reconnect after launch, resume or a toggle. Legacy pairing only: the tool
  /// server does not need it. A resume also retries the tailnet bind.
  Future<void> ensureConnected() async {
    if (_sharing) unawaited(_queued(_applyShare));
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
    // A manual pair/connect is the opt-in: keep the legacy link warm from now on.
    if (!settings.enabled) {
      await _startServer();
      await settings.setEnabled(true);
    }
    await settings.setAddress(address);
    status = 'Connected';
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(_stopServer());
    unawaited(BackgroundWork.setRemote(false));
    super.dispose();
  }
}
