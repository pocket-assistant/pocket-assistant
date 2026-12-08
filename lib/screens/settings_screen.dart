import 'package:flutter/material.dart';

import '../agent/harness_factory.dart';
import '../settings/app_settings.dart';
import '../theme/tokens.dart';
import 'providers_screen.dart';

/// App chrome, not agent-driven. The Provider section lives here because it is
/// the setting that decides whether anything works at all.
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({required this.settings, super.key});

  final AppSettings settings;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  bool? _runtimeReady;

  @override
  void initState() {
    super.initState();
    _probeRuntime();
  }

  Future<void> _probeRuntime() async {
    final ready = await runtimeInstalled();
    if (mounted) setState(() => _runtimeReady = ready);
  }

  @override
  Widget build(BuildContext context) {
    final settings = widget.settings;
    return Scaffold(
      backgroundColor: Pd.canvas,
      body: SafeArea(
        child: ListenableBuilder(
          listenable: settings,
          builder: (context) => Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _Header(title: 'Settings', subtitle: 'this app, on this phone'),
              const Divider(height: 1, color: Pd.hairline),
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(16, 20, 16, 24),
                  children: [
                    const _SectionLabel('Provider'),
                    _Card(children: [
                      _Row(
                        label: 'Provider',
                        value: settings.provider.label,
                        onTap: () => Navigator.of(context).push(MaterialPageRoute(
                          builder: (_) => ProvidersScreen(settings: settings),
                        )),
                      ),
                      _Row(
                        label: 'Model',
                        value: settings.model.isEmpty ? 'not set' : settings.model,
                        onTap: () => _pickModel(context),
                      ),
                      _Row(
                        label: 'API key',
                        value: settings.hasKey ? 'in Keystore' : 'not set',
                        accent: !settings.hasKey,
                        onTap: () => _enterKey(context),
                      ),
                    ]),
                    const SizedBox(height: 20),
                    const _SectionLabel('About'),
                    _Card(children: [
                      const _Row(label: 'Version', value: '0.1.0'),
                      _Row(
                        label: 'Runtime',
                        value: _runtimeReady == null ? 'checking…' : (_runtimeReady! ? 'installed' : 'not installed'),
                        onTap: () => _installRuntime(context),
                      ),
                    ]),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 146 MB of assets to copy and extract. Slow and one-time, so it is a tap, not
  /// something that happens behind a launch.
  Future<void> _installRuntime(BuildContext context) async {
    final messenger = ScaffoldMessenger.of(context);
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (context) => const AlertDialog(
        backgroundColor: Pd.surface,
        content: Row(
          children: [
            SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)),
            SizedBox(width: 14),
            Text('Installing the runtime…', style: TextStyle(fontSize: 13)),
          ],
        ),
      ),
    );
    try {
      await installRuntimeIfNeeded((_) {});
      await _probeRuntime();
      if (context.mounted) Navigator.of(context).pop();
      messenger.showSnackBar(const SnackBar(content: Text('Runtime installed.')));
    } catch (e) {
      if (context.mounted) Navigator.of(context).pop();
      messenger.showSnackBar(SnackBar(content: Text('Runtime failed: $e')));
    }
  }

  Future<void> _pickModel(BuildContext context) async {
    final settings = widget.settings;
    final models = settings.provider.models;
    if (models.isEmpty) return;
    final chosen = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: Pd.canvas,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final m in models)
              ListTile(
                title: Text(m, style: const TextStyle(fontSize: 14)),
                trailing: m == settings.model ? const Icon(Icons.check, color: Pd.accent) : null,
                onTap: () => Navigator.of(context).pop(m),
              ),
          ],
        ),
      ),
    );
    if (chosen != null) await settings.selectModel(chosen);
  }

  Future<void> _enterKey(BuildContext context) async {
    final settings = widget.settings;
    final controller = TextEditingController();
    final value = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: Pd.surface,
        title: const Text('API key', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w500)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: controller,
              obscureText: true,
              autofocus: true,
              decoration: const InputDecoration(hintText: 'paste the key'),
              style: const TextStyle(fontSize: 14),
            ),
            const SizedBox(height: 10),
            const Text(
              'Kept in the Android Keystore. Chief asks for it per request and never holds it.',
              style: TextStyle(fontSize: 11, height: 1.4, color: Pd.muted),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Pd.accent),
            onPressed: () => Navigator.of(context).pop(controller.text),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    if (value != null) await settings.setKey(value);
  }
}

class _Header extends StatelessWidget {
  const _Header({required this.title, required this.subtitle});

  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 8, 16, 12),
      child: Row(
        children: [
          IconButton(
            onPressed: () => Navigator.of(context).maybePop(),
            icon: const Icon(Icons.chevron_left, color: Pd.ink),
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w500)),
              Text(subtitle, style: const TextStyle(fontSize: 11.5, color: Pd.muted)),
            ],
          ),
        ],
      ),
    );
  }
}

class _SectionLabel extends StatelessWidget {
  const _SectionLabel(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(left: 4, bottom: 8),
        child: Text(
          text.toUpperCase(),
          style: const TextStyle(fontSize: 9.5, letterSpacing: 0.9, color: Pd.faint, fontWeight: FontWeight.w500),
        ),
      );
}

class _Card extends StatelessWidget {
  const _Card({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: Pd.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Pd.hairline),
      ),
      child: Column(
        children: [
          for (var i = 0; i < children.length; i++) ...[
            if (i > 0) const Divider(height: 1, indent: 14, endIndent: 14, color: Pd.hairline),
            children[i],
          ],
        ],
      ),
    );
  }
}

class _Row extends StatelessWidget {
  const _Row({required this.label, required this.value, this.onTap, this.accent = false});

  final String label;
  final String value;
  final VoidCallback? onTap;
  final bool accent;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
        child: Row(
          children: [
            Expanded(child: Text(label, style: const TextStyle(fontSize: 13))),
            Text(
              value,
              style: TextStyle(fontSize: 12, color: accent ? Pd.stuckAmber : Pd.muted),
            ),
            const SizedBox(width: 6),
            const Icon(Icons.chevron_right, size: 18, color: Pd.faint),
          ],
        ),
      ),
    );
  }
}

/// Minimal ListenableBuilder stand-in kept local so the screen has no extra
/// dependency and no state management beyond ChangeNotifier.
class ListenableBuilder extends StatelessWidget {
  const ListenableBuilder({required this.listenable, required this.builder, super.key});

  final Listenable listenable;
  final Widget Function(BuildContext) builder;

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: listenable,
        builder: (context, _) => builder(context),
      );
}
