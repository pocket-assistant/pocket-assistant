import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../agent/harness_factory.dart';
import '../theme/tokens.dart';
import 'adb_bridge.dart';
import 'devtools_controller.dart';

/// Spike-only screen: pair with Wireless debugging and prove a connection.
/// Nothing here is in the release app, and no Pi tool can call it yet.
class DeveloperAdbScreen extends StatefulWidget {
  const DeveloperAdbScreen({required this.devtools, super.key});

  final DevToolsController devtools;

  @override
  State<DeveloperAdbScreen> createState() => _DeveloperAdbScreenState();
}

class _DeveloperAdbScreenState extends State<DeveloperAdbScreen> {
  static const _channel = MethodChannel('pocketassistant/devtools');
  static const _mono = TextStyle(
    fontSize: 12,
    height: 1.45,
    fontFamily: 'monospace',
  );

  final _pairAddress = TextEditingController();
  final _pairCode = TextEditingController();
  final _connectAddress = TextEditingController();
  final _shareHost = TextEditingController();
  final _shareFocus = FocusNode();
  String _output = 'Not run yet.';
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _shareHost.text = widget.devtools.settings.host;
    widget.devtools.addListener(_syncShareHost);
  }

  /// Detection can land while the field is idle; an active edit wins.
  void _syncShareHost() {
    final host = widget.devtools.settings.host;
    if (_shareFocus.hasFocus || _shareHost.text == host) return;
    _shareHost.text = host;
  }

  @override
  void dispose() {
    widget.devtools.removeListener(_syncShareHost);
    _pairAddress.dispose();
    _pairCode.dispose();
    _connectAddress.dispose();
    _shareHost.dispose();
    _shareFocus.dispose();
    super.dispose();
  }

  Future<void> _openDeveloperOptions() async {
    try {
      await _channel.invokeMethod<void>('openDeveloperOptions');
    } catch (e) {
      if (mounted) setState(() => _output = 'Could not open Settings: $e');
    }
  }

  Future<AdbVersion?> _run(
    Future<AdbVersion> Function(AdbBridge) action,
  ) async {
    setState(() {
      _busy = true;
      _output = 'Running…';
    });
    try {
      final layout = await currentRuntimeLayout();
      if (!layout.hasAdb) {
        if (mounted) setState(() => _output = 'This build has no adb payload.');
        return null;
      }
      final result = await action(AdbBridge(layout));
      if (mounted) setState(() => _output = result.report);
      return result;
    } catch (e) {
      if (mounted) setState(() => _output = 'Failed: $e');
      return null;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _connect() async {
    final address = _connectAddress.text.trim();
    final result = await _run((b) => b.connect(address));
    if (result != null && adbConnected(result)) {
      await widget.devtools.markConnected(address);
    }
  }

  Future<void> _pair() async {
    setState(() {
      _busy = true;
      _output = 'Pairing…';
    });
    try {
      final layout = await currentRuntimeLayout();
      if (!layout.hasAdb) {
        if (mounted) setState(() => _output = 'This build has no adb payload.');
        return;
      }
      final bridge = AdbBridge(layout);
      final paired = await bridge.pair(
        _pairAddress.text.trim(),
        _pairCode.text.trim(),
      );
      if (mounted) setState(() => _output = paired.report);
      if (paired.exitCode != 0) return;

      // The connect port is advertised over mDNS once pairing completes; retry
      // briefly instead of making the user copy it out of Settings.
      String? address;
      for (var attempt = 0; attempt < 5 && address == null; attempt++) {
        final mdns = await bridge.mdnsServices();
        address = findConnectAddress(mdns.stdout);
        if (address == null) {
          await Future<void>.delayed(const Duration(seconds: 1));
        }
      }
      if (address == null) {
        if (mounted) {
          setState(
            () => _output =
                '${paired.report}\n\nPaired. Enter the IP:port from the main Wireless debugging screen and tap Connect.',
          );
        }
        return;
      }
      final found = address;
      if (mounted) setState(() => _connectAddress.text = found);
      final connected = await bridge.connect(found);
      if (!adbConnected(connected)) {
        if (mounted) setState(() => _output = connected.report);
        return;
      }
      await widget.devtools.markConnected(found);
      final devices = await bridge.devices();
      if (mounted) setState(() => _output = devices.report);
    } catch (e) {
      if (mounted) setState(() => _output = 'Failed: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Pd.canvas,
      appBar: AppBar(
        backgroundColor: Pd.canvas,
        foregroundColor: Pd.ink,
        title: const Text('ADB bridge', style: TextStyle(fontSize: 18)),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
        children: [
          const Text(
            'Open Developer options in the adjacent window so this half stays '
            'visible. Then Wireless debugging → Pair device with pairing code. '
            'Use the IP:port from that dialog, and keep it open.',
            style: TextStyle(fontSize: 12, height: 1.45, color: Pd.muted),
          ),
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton(
              onPressed: _busy ? null : _openDeveloperOptions,
              child: const Text('Open Developer options'),
            ),
          ),
          const SizedBox(height: 16),
          _field(_pairAddress, 'Pairing address (IP:port)'),
          const SizedBox(height: 8),
          _field(_pairCode, 'Pairing code', keyboard: TextInputType.number),
          const SizedBox(height: 8),
          FilledButton(
            onPressed: _busy ? null : _pair,
            child: const Text('Pair'),
          ),
          const SizedBox(height: 24),
          _field(_connectAddress, 'Connect address (IP:port)'),
          const SizedBox(height: 4),
          const Text(
            'Found automatically after pairing.',
            style: TextStyle(fontSize: 12, color: Pd.muted),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            children: [
              FilledButton.tonal(
                onPressed: _busy ? null : _connect,
                child: const Text('Connect'),
              ),
              OutlinedButton(
                onPressed: _busy ? null : () => _run((b) => b.version()),
                child: const Text('Version'),
              ),
              OutlinedButton(
                onPressed: _busy ? null : () => _run((b) => b.devices()),
                child: const Text('Devices'),
              ),
            ],
          ),
          const SizedBox(height: 24),
          ListenableBuilder(
            listenable: widget.devtools,
            builder: (context, _) {
              final devtools = widget.devtools;
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    value: devtools.settings.share,
                    // Sharing needs Developer Tools: they own the adb server.
                    onChanged: devtools.settings.enabled
                        ? devtools.setShare
                        : null,
                    title: const Text(
                      'Share on Tailscale',
                      style: TextStyle(fontSize: 14),
                    ),
                    subtitle: Text(
                      devtools.relayStatus,
                      style: const TextStyle(fontSize: 12, color: Pd.muted),
                    ),
                  ),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _shareHost,
                          focusNode: _shareFocus,
                          keyboardType: TextInputType.text,
                          autocorrect: false,
                          decoration: InputDecoration(
                            hintText: 'Tailscale IPv4 (100.x)',
                            isDense: true,
                            filled: true,
                            fillColor: Pd.surface,
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(12),
                              borderSide: BorderSide.none,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      OutlinedButton(
                        onPressed: () => devtools.setHost(_shareHost.text),
                        child: const Text('Apply'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  const Text(
                    'On the LA node:',
                    style: TextStyle(fontSize: 12, color: Pd.muted),
                  ),
                  const SelectableText(
                    'ADB_REJECT_KILL_SERVER=1 ADB_SERVER_SOCKET=tcp:127.0.0.1:15037 adb devices -l',
                    style: _mono,
                  ),
                  const SizedBox(height: 6),
                  const Text(
                    'Fallback:',
                    style: TextStyle(fontSize: 12, color: Pd.muted),
                  ),
                  const SelectableText(
                    'ADB_REJECT_KILL_SERVER=1 \\'
                    'adb -H 127.0.0.1 -P 15037 devices -l',
                    style: _mono,
                  ),
                  const SizedBox(height: 8),
                  SelectableText(
                    'The phone relay listens on ${AdbBridge.serverPort}. On the LA '
                    'node set PHONE_PORT=${AdbBridge.serverPort} when that is not '
                    'the default 5038. The phone must run a build with Developer '
                    'Tools: every release and debug build has it.',
                    style: const TextStyle(
                      fontSize: 12,
                      height: 1.45,
                      color: Pd.muted,
                    ),
                  ),
                  const SizedBox(height: 8),
                  SelectableText(
                    'Any node the tailnet ACL allows has full adb: keep the rule '
                    'to tcp:${AdbBridge.serverPort} and tag:la-sandbox.',
                    style: const TextStyle(
                      fontSize: 12,
                      height: 1.45,
                      color: Pd.muted,
                    ),
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    'While Developer Tools is on, any app on the phone can also '
                    'reach the loopback adb server: it is unauthenticated.',
                    style: TextStyle(
                      fontSize: 12,
                      height: 1.45,
                      color: Pd.muted,
                    ),
                  ),
                ],
              );
            },
          ),
          const SizedBox(height: 24),
          const Text(
            'Output',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w500,
              color: Pd.muted,
            ),
          ),
          const SizedBox(height: 6),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: Pd.surface,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: Pd.hairline),
            ),
            child: SelectableText(
              _output,
              style: const TextStyle(
                fontSize: 12,
                height: 1.45,
                fontFamily: 'monospace',
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _field(
    TextEditingController controller,
    String hint, {
    TextInputType? keyboard,
  }) {
    return TextField(
      controller: controller,
      keyboardType: keyboard,
      autocorrect: false,
      decoration: InputDecoration(
        hintText: hint,
        isDense: true,
        filled: true,
        fillColor: Pd.surface,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide.none,
        ),
      ),
    );
  }
}
