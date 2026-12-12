import 'package:flutter/material.dart';

import '../agent/harness_factory.dart';
import '../theme/tokens.dart';
import 'adb_bridge.dart';

/// Spike-only screen: pair with Wireless debugging and prove a connection.
/// Nothing here is in the release app, and no Pi tool can call it yet.
class DeveloperAdbScreen extends StatefulWidget {
  const DeveloperAdbScreen({super.key});

  @override
  State<DeveloperAdbScreen> createState() => _DeveloperAdbScreenState();
}

class _DeveloperAdbScreenState extends State<DeveloperAdbScreen> {
  final _pairAddress = TextEditingController();
  final _pairCode = TextEditingController();
  final _connectAddress = TextEditingController();
  String _output = 'Not run yet.';
  bool _busy = false;

  @override
  void dispose() {
    _pairAddress.dispose();
    _pairCode.dispose();
    _connectAddress.dispose();
    super.dispose();
  }

  Future<void> _run(Future<AdbVersion> Function(AdbBridge) action) async {
    setState(() {
      _busy = true;
      _output = 'Running…';
    });
    try {
      final layout = await currentRuntimeLayout();
      if (!layout.hasAdb) {
        if (mounted) setState(() => _output = 'This build has no adb payload.');
        return;
      }
      final result = await action(AdbBridge(layout));
      if (mounted) setState(() => _output = result.report);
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
            'Pair with Developer options → Wireless debugging → Pair device with pairing code. '
            'The code is one-time and is never saved.',
            style: TextStyle(fontSize: 12, height: 1.45, color: Pd.muted),
          ),
          const SizedBox(height: 16),
          _field(_pairAddress, 'Pairing address (IP:port)'),
          const SizedBox(height: 8),
          _field(_pairCode, 'Pairing code', keyboard: TextInputType.number),
          const SizedBox(height: 8),
          FilledButton(
            onPressed: _busy
                ? null
                : () => _run(
                    (b) =>
                        b.pair(_pairAddress.text.trim(), _pairCode.text.trim()),
                  ),
            child: const Text('Pair'),
          ),
          const SizedBox(height: 24),
          _field(
            _connectAddress,
            'Connect address (IP:port from Wireless debugging)',
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            children: [
              FilledButton.tonal(
                onPressed: _busy
                    ? null
                    : () => _run((b) => b.connect(_connectAddress.text.trim())),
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
