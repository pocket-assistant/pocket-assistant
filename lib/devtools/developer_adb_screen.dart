import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../agent/harness_factory.dart';
import '../theme/tokens.dart';
import 'adb_bridge.dart';
import 'devtools_controller.dart';

/// Developer Tools: the Shizuku-backed device tools Chief and the LA agent
/// share, plus the optional legacy adb pairing UI.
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
  Timer? _ticker;

  @override
  void initState() {
    super.initState();
    _shareHost.text = widget.devtools.settings.host;
    widget.devtools.addListener(_syncShareHost);
    unawaited(widget.devtools.refreshShizuku());
    // Permission is granted in another app; poll the bridge and the audit file.
    _ticker = Timer.periodic(const Duration(seconds: 5), (_) {
      if (!mounted) return;
      unawaited(widget.devtools.refreshShizuku());
      setState(() {});
    });
  }

  /// Detection can land while the field is idle; an active edit wins.
  void _syncShareHost() {
    final host = widget.devtools.settings.host;
    if (_shareFocus.hasFocus || _shareHost.text == host) return;
    _shareHost.text = host;
  }

  @override
  void dispose() {
    _ticker?.cancel();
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

  Future<void> _copyToken() async {
    final token = widget.devtools.remoteToken;
    if (token.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: token));
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('Token copied')));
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
        title: const Text('Developer tools', style: TextStyle(fontSize: 18)),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
        children: [
          ListenableBuilder(
            listenable: widget.devtools,
            builder: (context, _) {
              final devtools = widget.devtools;
              final settings = devtools.settings;
              final audit = devtools.auditTail();
              return Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Pd.surface,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: Pd.hairline),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            'Device tools · Shizuku: ${devtools.shizukuStatus}',
                            style: const TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                        FilledButton.tonal(
                          onPressed: devtools.shizukuReady
                              ? null
                              : () => switch (devtools.shizukuStatus) {
                                  'stopped' || 'not installed' =>
                                    devtools.openShizuku(),
                                  _ => devtools.requestShizuku(),
                                },
                          child: Text(switch (devtools.shizukuStatus) {
                            'stopped' => 'Open Shizuku',
                            'not installed' => 'Install Shizuku',
                            'permission needed' => 'Grant Shizuku',
                            _ => 'Connect',
                          }),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      devtools.shizukuReady
                          ? 'Commands run as the shell user through Shizuku.'
                          : 'Start Shizuku (and grant it) before device tools answer. '
                                'Until then every tool returns “needs shizuku”.',
                      style: const TextStyle(
                        fontSize: 12,
                        height: 1.45,
                        color: Pd.muted,
                      ),
                    ),
                    if (devtools.shizukuError != null) ...[
                      const SizedBox(height: 8),
                      SelectableText(
                        'Last bridge error: ${devtools.shizukuError}',
                        style: const TextStyle(
                          fontSize: 11.5,
                          height: 1.4,
                          color: Pd.stuckAmber,
                        ),
                      ),
                    ],
                    const SizedBox(height: 12),
                    const Text(
                      'Tailnet URL',
                      style: TextStyle(fontSize: 12, color: Pd.muted),
                    ),
                    SelectableText(
                      devtools.tailnetUrl ?? 'not listening — share is off',
                      style: _mono,
                    ),
                    const SizedBox(height: 2),
                    Text(
                      devtools.relayStatus,
                      style: const TextStyle(fontSize: 12, color: Pd.muted),
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        const Expanded(
                          child: Text(
                            'Bearer token',
                            style: TextStyle(fontSize: 12, color: Pd.muted),
                          ),
                        ),
                        Text(
                          settings.remoteToken.isEmpty
                              ? 'not generated'
                              : '•' * 12,
                          style: _mono,
                        ),
                        IconButton(
                          tooltip: 'Copy token',
                          onPressed: settings.remoteToken.isEmpty
                              ? null
                              : _copyToken,
                          icon: const Icon(Icons.copy, size: 18),
                        ),
                      ],
                    ),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      value: settings.allowRemoteWrites,
                      onChanged: settings.setAllowRemoteWrites,
                      title: const Text(
                        'Allow remote writes',
                        style: TextStyle(fontSize: 14),
                      ),
                      subtitle: const Text(
                        'Tailnet clients may tap, install, push and run commands. '
                        'Chief’s loopback tools stay read-only either way.',
                        style: TextStyle(fontSize: 12, color: Pd.muted),
                      ),
                    ),
                    const SizedBox(height: 6),
                    const Text(
                      'Recent calls',
                      style: TextStyle(fontSize: 12, color: Pd.muted),
                    ),
                    const SizedBox(height: 4),
                    SelectableText(
                      audit.isEmpty
                          ? 'No calls yet.'
                          : audit.reversed.join('\n'),
                      style: _mono,
                    ),
                    const SizedBox(height: 10),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      value: settings.share,
                      onChanged: settings.enabled ? devtools.setShare : null,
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
                          child: _field(
                            _shareHost,
                            'Tailscale IPv4 (100.x)',
                            focus: _shareFocus,
                          ),
                        ),
                        const SizedBox(width: 8),
                        OutlinedButton(
                          onPressed: () => devtools.setHost(_shareHost.text),
                          child: const Text('Apply'),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    SelectableText(
                      'The phone must run a build with Developer Tools. Any node '
                      'the tailnet ACL allows can call the token-protected API on '
                      'tcp:5040; restrict it to tag:la-sandbox.',
                      style: const TextStyle(
                        fontSize: 12,
                        height: 1.45,
                        color: Pd.muted,
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
          const SizedBox(height: 28),
          const Text(
            'ADB pairing · optional, legacy',
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w500,
              color: Pd.muted,
            ),
          ),
          const SizedBox(height: 6),
          const Text(
            'Only needed on a phone without Shizuku. Open Developer options in '
            'the adjacent window so this half stays visible. Then Wireless '
            'debugging → Pair device with pairing code. Use the IP:port from '
            'that dialog, and keep it open.',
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
            child: SelectableText(_output, style: _mono),
          ),
        ],
      ),
    );
  }

  Widget _field(
    TextEditingController controller,
    String hint, {
    TextInputType? keyboard,
    FocusNode? focus,
  }) {
    return TextField(
      controller: controller,
      focusNode: focus,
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
