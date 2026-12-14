import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../agent/harness_factory.dart';
import '../audit/call_audit.dart';
import '../theme/tokens.dart';
import 'adb_bridge.dart';
import 'devtools_controller.dart';

/// Developer Tools: the device-tool server Chief and the LA agent share, the
/// wireless-debugging pairing assistant, and the manual adb escape hatch.
class DeveloperAdbScreen extends StatefulWidget {
  const DeveloperAdbScreen({required this.devtools, super.key});

  final DevToolsController devtools;

  @override
  State<DeveloperAdbScreen> createState() => _DeveloperAdbScreenState();
}

class _DeveloperAdbScreenState extends State<DeveloperAdbScreen> {
  static const _channel = MethodChannel('pocketassistant/devtools');
  static const _pairing = MethodChannel('pocketassistant/pairing');
  static const _mono = TextStyle(
    fontSize: 12,
    height: 1.45,
    fontFamily: 'monospace',
  );

  final _pairAddress = TextEditingController();
  final _manualCode = TextEditingController();
  final _code = TextEditingController();
  final _codeFocus = FocusNode();
  final _connectAddress = TextEditingController();
  final _shareHost = TextEditingController();
  final _shareFocus = FocusNode();
  static const _noService =
      'No pairing service yet — open Wireless debugging and tap Pair device '
      'with pairing code';

  String _output = 'Not run yet.';
  String? _pairStatus;
  int _pairPort = 0;
  bool _searching = false;
  bool _busy = false;
  Timer? _ticker;
  Timer? _searchTimeout;
  CallAudit? _calls;

  @override
  void initState() {
    super.initState();
    _shareHost.text = widget.devtools.settings.host;
    widget.devtools.addListener(_syncShareHost);
    _pairing.setMethodCallHandler(_onPairingCall);
    unawaited(_takePairRequest());
    unawaited(_openCallAudit());
    // The audit file grows in the background; the bridge has no event.
    _ticker = Timer.periodic(const Duration(seconds: 5), (_) {
      if (mounted) setState(() {});
    });
  }

  /// The call audit lives in app support, which only path_provider knows.
  Future<void> _openCallAudit() async {
    try {
      final layout = await currentRuntimeLayout();
      if (mounted) {
        setState(
          () => _calls = CallAudit(
            directory: Directory('${layout.workspace}/.pocket'),
          ),
        );
      }
    } catch (e) {
      debugPrint('devtools: no call audit: $e');
    }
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
    _searchTimeout?.cancel();
    widget.devtools.removeListener(_syncShareHost);
    unawaited(_stopDiscovery());
    _pairAddress.dispose();
    _manualCode.dispose();
    _code.dispose();
    _codeFocus.dispose();
    _connectAddress.dispose();
    _shareHost.dispose();
    _shareFocus.dispose();
    super.dispose();
  }

  Future<Object?> _onPairingCall(MethodCall call) async {
    switch (call.method) {
      case 'pairingService':
        final port = (call.arguments as Map?)?['port'];
        final parsed = port is int ? port : int.tryParse('$port') ?? 0;
        if (!mounted || parsed <= 0) return null;
        _searchTimeout?.cancel();
        setState(() {
          _pairPort = parsed;
          _searching = false;
          _pairStatus =
              'Found the pairing service. Enter the 6-digit code '
              'from Developer options.';
        });
        _codeFocus.requestFocus();
      case 'pairRequest':
        await _takePairRequest();
    }
    return null;
  }

  /// The notification tap that opened the app may predate this screen.
  Future<void> _takePairRequest() async {
    try {
      if (await _pairing.invokeMethod<bool>('takePairRequest') == true) {
        await _beginPairing();
      }
    } on MissingPluginException {
      // Not Android, or an older build: the Advanced fields still work.
    }
  }

  Future<void> _beginPairing() async {
    if (_searching) return;
    final layout = await currentRuntimeLayout();
    if (!layout.hasAdb) {
      if (!mounted) return;
      setState(() {
        _pairStatus =
            'This build has no adb payload. Install the runtime in Settings → '
            'Runtime first.';
      });
      return;
    }
    if (!mounted) return;
    setState(() {
      _searching = true;
      _pairPort = 0;
      _pairStatus = 'Searching for the pairing service…';
    });
    try {
      await _pairing.invokeMethod<void>('startDiscovery');
      _searchTimeout?.cancel();
      // NSD reports nothing at all when Wireless debugging is off, so the
      // search ends with the same guide instead of spinning forever.
      _searchTimeout = Timer(const Duration(seconds: 30), () {
        if (!mounted || !_searching) return;
        unawaited(_stopDiscovery());
        setState(() {
          _searching = false;
          _pairStatus = _noService;
        });
      });
    } on MissingPluginException {
      if (mounted) {
        setState(() {
          _searching = false;
          _pairStatus = 'Pairing is Android only.';
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _searching = false;
          _pairStatus = 'Could not start the pairing search: $e';
        });
      }
    }
  }

  Future<void> _stopDiscovery() async {
    try {
      await _pairing.invokeMethod<void>('stopDiscovery');
    } catch (_) {
      // Nothing is listening; the service stops itself with the process.
    }
  }

  /// The pairing dialog's address is a one-time code, not a device name; adb
  /// pairs over loopback and the discovered port is the only part that matters.
  Future<void> _submitCode() async {
    final code = _code.text.trim();
    if (_pairPort <= 0) {
      setState(() => _pairStatus = _noService);
      return;
    }
    if (code.length != 6) {
      setState(() => _pairStatus = 'Enter the 6-digit code.');
      return;
    }
    _searchTimeout?.cancel();
    setState(() => _pairStatus = 'Pairing…');
    final error = await _pair('127.0.0.1:$_pairPort', code);
    await _stopDiscovery();
    if (!mounted) return;
    setState(() {
      _searching = false;
      _pairStatus = error ?? 'Paired and connected. Device tools answer now.';
      if (error == null) _code.clear();
    });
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

  /// Pairs, then connects on the port the pairing unlocked. Null means the
  /// phone is connected; otherwise the message to show the user.
  Future<String?> _pair(String address, String code) async {
    setState(() {
      _busy = true;
      _output = 'Pairing…';
    });
    try {
      final layout = await currentRuntimeLayout();
      if (!layout.hasAdb) {
        if (mounted) setState(() => _output = 'This build has no adb payload.');
        return 'Install the runtime in Settings → Runtime first.';
      }
      final bridge = AdbBridge(layout);
      final paired = await bridge.pair(address, code);
      if (mounted) setState(() => _output = paired.report);
      if (paired.exitCode != 0) return 'That code did not work';

      // The connect port is advertised over mDNS once pairing completes; retry
      // briefly instead of making the user copy it out of Settings.
      String? found;
      for (var attempt = 0; attempt < 5 && found == null; attempt++) {
        final mdns = await bridge.mdnsServices();
        found = findConnectAddress(mdns.stdout);
        if (found == null) {
          await Future<void>.delayed(const Duration(seconds: 1));
        }
      }
      final connectAddress = found;
      if (connectAddress == null) {
        if (mounted) {
          setState(
            () => _output =
                '${paired.report}\n\nPaired, but the connect port is not '
                'advertised yet. Enter the IP:port from the main Wireless '
                'debugging screen under Advanced.',
          );
        }
        return 'Paired. Connect from Advanced when the port appears.';
      }
      if (mounted) setState(() => _connectAddress.text = connectAddress);
      final connected = await bridge.connect(connectAddress);
      if (!adbConnected(connected)) {
        if (mounted) setState(() => _output = connected.report);
        return 'Paired, but the phone did not accept the connection.';
      }
      await widget.devtools.markConnected(connectAddress);
      final devices = await bridge.devices();
      if (mounted) setState(() => _output = devices.report);
      return null;
    } catch (e) {
      if (mounted) setState(() => _output = 'Failed: $e');
      return 'Pairing failed: $e';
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
          const Text(
            'Wireless debugging',
            style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500),
          ),
          const SizedBox(height: 6),
          const Text(
            'Developer options → Wireless debugging → Pair device with pairing '
            'code. Leave that dialog open: the app finds its port, then asks '
            'you for the code.',
            style: TextStyle(fontSize: 12, height: 1.45, color: Pd.muted),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FilledButton(
                onPressed: _busy || _searching ? null : _beginPairing,
                child: Text(_searching ? 'Searching…' : 'Pair this phone'),
              ),
              OutlinedButton(
                onPressed: _openDeveloperOptions,
                child: const Text('Open Developer options'),
              ),
            ],
          ),
          if (_pairStatus != null) ...[
            const SizedBox(height: 8),
            Text(
              _pairStatus!,
              style: const TextStyle(
                fontSize: 12,
                height: 1.45,
                color: Pd.muted,
              ),
            ),
          ],
          const SizedBox(height: 12),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: _field(
                  _code,
                  '6-digit pairing code',
                  keyboard: TextInputType.number,
                  focus: _codeFocus,
                  enabled: _pairPort > 0 && !_busy,
                  formatters: [
                    FilteringTextInputFormatter.digitsOnly,
                    LengthLimitingTextInputFormatter(6),
                  ],
                  onSubmitted: (_) => _submitCode(),
                ),
              ),
              const SizedBox(width: 8),
              FilledButton.tonal(
                // Enabled with no port too: the press explains what is missing.
                onPressed: _busy ? null : _submitCode,
                child: const Text('Submit'),
              ),
            ],
          ),
          const SizedBox(height: 28),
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
                        const Expanded(
                          child: Text(
                            'Device tools',
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                        Text(
                          devtools.status,
                          style: const TextStyle(fontSize: 12, color: Pd.muted),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    const Text(
                      'Commands run as the shell user through adb. Chief’s '
                      'loopback tools stay read-only; the LA agent may write '
                      'only when allowed below.',
                      style: TextStyle(
                        fontSize: 12,
                        height: 1.45,
                        color: Pd.muted,
                      ),
                    ),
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
          Theme(
            data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
            child: ExpansionTile(
              tilePadding: EdgeInsets.zero,
              childrenPadding: const EdgeInsets.only(bottom: 8),
              title: const Text(
                'Recent agent calls',
                style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500),
              ),
              children: [
                Align(
                  alignment: Alignment.centerLeft,
                  child: SelectableText(
                    _callsText(),
                    style: _mono,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 28),
          Theme(
            // An ExpansionTile border inside a themed list looks like a second
            // header; keep the section quiet.
            data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
            child: ExpansionTile(
              tilePadding: EdgeInsets.zero,
              childrenPadding: const EdgeInsets.only(bottom: 8),
              title: const Text(
                'Advanced · manual adb',
                style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500),
              ),
              children: [
                const Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    'Only for a phone where discovery finds nothing. Use the '
                    'IP:port shown in the Wireless debugging dialog.',
                    style: TextStyle(
                      fontSize: 12,
                      height: 1.45,
                      color: Pd.muted,
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                _field(_pairAddress, 'Pairing address (IP:port)'),
                const SizedBox(height: 8),
                _field(
                  _manualCode,
                  'Pairing code',
                  keyboard: TextInputType.number,
                ),
                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerLeft,
                  child: OutlinedButton(
                    onPressed: _busy
                        ? null
                        : () => _pair(
                            _pairAddress.text.trim(),
                            _manualCode.text.trim(),
                          ),
                    child: const Text('Pair manually'),
                  ),
                ),
                const SizedBox(height: 16),
                _field(_connectAddress, 'Connect address (IP:port)'),
                const SizedBox(height: 4),
                const Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    'Filled in automatically after pairing.',
                    style: TextStyle(fontSize: 12, color: Pd.muted),
                  ),
                ),
                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerLeft,
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      FilledButton.tonal(
                        onPressed: _busy ? null : _connect,
                        child: const Text('Connect'),
                      ),
                      OutlinedButton(
                        onPressed: _busy
                            ? null
                            : () => _run((b) => b.version()),
                        child: const Text('Version'),
                      ),
                      OutlinedButton(
                        onPressed: _busy
                            ? null
                            : () => _run((b) => b.devices()),
                        child: const Text('Devices'),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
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

  String _callsText() {
    final tail = _calls?.tail() ?? const <String>[];
    return tail.isEmpty ? 'No agent calls yet.' : tail.reversed.join('\n');
  }

  Widget _field(
    TextEditingController controller,
    String hint, {
    TextInputType? keyboard,
    FocusNode? focus,
    bool enabled = true,
    List<TextInputFormatter>? formatters,
    ValueChanged<String>? onSubmitted,
  }) {
    return TextField(
      controller: controller,
      focusNode: focus,
      keyboardType: keyboard,
      enabled: enabled,
      inputFormatters: formatters,
      onSubmitted: onSubmitted,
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
