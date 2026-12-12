import 'package:flutter/material.dart';

import '../connectors/connector_settings.dart';
import '../connectors/nango_client.dart';
import '../theme/tokens.dart';

/// Connectors-scoped settings, reached from the cog on the Connectors screen.
///
/// Deliberately not app Settings: Connectors is reachable from the drawer, and a
/// cog that led back into Settings would be a loop with no exit of its own.
class ConnectorsSettingsScreen extends StatefulWidget {
  const ConnectorsSettingsScreen({required this.settings, super.key});

  final ConnectorSettings settings;

  @override
  State<ConnectorsSettingsScreen> createState() => _ConnectorsSettingsScreenState();
}

class _ConnectorsSettingsScreenState extends State<ConnectorsSettingsScreen> {
  final _key = TextEditingController();
  late final TextEditingController _url = TextEditingController(text: widget.settings.baseUrl);
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _key.dispose();
    _url.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    setState(() { _busy = true; _error = null; });
    try {
      if (_key.text.trim().isNotEmpty) {
        await widget.settings.saveKey(key: _key.text, url: _url.text);
      } else {
        await widget.settings.saveUrl(_url.text);
      }
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } on NangoException catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = e.isAuthFailure ? 'Nango rejected that key.' : e.message;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() { _busy = false; _error = 'Could not reach Nango: $e'; });
    }
  }

  Future<void> _remove() async {
    await widget.settings.removeKey();
    if (!mounted) return;
    Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    final masked = widget.settings.keyLast4 == null ? 'not set' : '•••••••• ${widget.settings.keyLast4}';
    return Scaffold(
      backgroundColor: Pd.canvas,
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 8, 16, 12),
              child: Row(
                children: [
                  IconButton(onPressed: () => Navigator.of(context).maybePop(), icon: const Icon(Icons.chevron_left, color: Pd.ink)),
                  const Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Connector settings', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w500)),
                      Text('the Nango connection', style: TextStyle(fontSize: 11.5, color: Pd.muted)),
                    ],
                  ),
                ],
              ),
            ),
            const Divider(height: 1, color: Pd.hairline),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 20, 16, 24),
                children: [
                  const Padding(
                    padding: EdgeInsets.only(left: 4, bottom: 8),
                    child: Text('NANGO',
                        style: TextStyle(fontSize: 9.5, letterSpacing: 0.9, color: Pd.faint, fontWeight: FontWeight.w500)),
                  ),
                  Container(
                    decoration: BoxDecoration(color: Pd.surface, borderRadius: BorderRadius.circular(14), border: Border.all(color: Pd.hairline)),
                    child: Column(
                      children: [
                        _row('API key', Text(masked, style: const TextStyle(fontSize: 12, color: Pd.muted))),
                        const Divider(height: 1, indent: 14, endIndent: 14, color: Pd.hairline),
                        Padding(
                          padding: const EdgeInsets.fromLTRB(14, 2, 14, 14),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text('New key', style: TextStyle(fontSize: 13)),
                              const SizedBox(height: 8),
                              TextField(
                                controller: _key,
                                obscureText: true,
                                autocorrect: false,
                                enableSuggestions: false,
                                style: const TextStyle(fontSize: 12.5, color: Pd.ink),
                                decoration: InputDecoration(
                                  isDense: true,
                                  filled: true,
                                  fillColor: Pd.surfaceTint,
                                  hintText: 'leave blank to keep the current key',
                                  hintStyle: const TextStyle(fontSize: 12, color: Pd.faint),
                                  contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
                                  border: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(12),
                                    borderSide: const BorderSide(color: Pd.hairline),
                                  ),
                                  enabledBorder: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(12),
                                    borderSide: const BorderSide(color: Pd.hairline),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(color: Pd.surface, borderRadius: BorderRadius.circular(14), border: Border.all(color: Pd.hairline)),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text('Nango URL', style: TextStyle(fontSize: 13)),
                        const SizedBox(height: 8),
                        TextField(
                          controller: _url,
                          autocorrect: false,
                          keyboardType: TextInputType.url,
                          style: const TextStyle(fontSize: 12.5, color: Pd.ink),
                          decoration: InputDecoration(
                            isDense: true,
                            filled: true,
                            fillColor: Pd.surfaceTint,
                            hintText: ConnectorSettings.defaultBaseUrl,
                            contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
                            border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: const BorderSide(color: Pd.hairline)),
                            enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: const BorderSide(color: Pd.hairline)),
                          ),
                        ),
                        const SizedBox(height: 8),
                        const Text(
                          'Self-hosted? Point this at your own instance. Changing it re-validates the key.',
                          style: TextStyle(fontSize: 10.5, height: 1.4, color: Pd.faint),
                        ),
                      ],
                    ),
                  ),
                  if (_error != null) ...[
                    const SizedBox(height: 12),
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(color: const Color(0xFFF6EBDD), borderRadius: BorderRadius.circular(12)),
                      child: Text(_error!, style: const TextStyle(fontSize: 12, height: 1.4, color: Pd.stuckAmber)),
                    ),
                  ],
                  const SizedBox(height: 20),
                  SizedBox(
                    height: 48,
                    child: FilledButton(
                      style: FilledButton.styleFrom(backgroundColor: Pd.accent, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14))),
                      onPressed: _busy ? null : _save,
                      child: _busy
                          ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                          : const Text('Save', style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w500)),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Center(
                    child: TextButton(
                      onPressed: _busy ? null : _remove,
                      child: const Text('Remove the Nango key',
                          style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w500, color: Color(0xFFB4553F))),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _row(String label, Widget trailing) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
        child: Row(
          children: [
            Expanded(child: Text(label, style: const TextStyle(fontSize: 13))),
            ConstrainedBox(constraints: const BoxConstraints(maxWidth: 220), child: trailing),
          ],
        ),
      );
}
