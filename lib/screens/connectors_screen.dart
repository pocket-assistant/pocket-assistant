import 'dart:async';

import 'package:flutter/material.dart';

import '../agent/harness_factory.dart';
import '../connectors/connector_settings.dart';
import '../connectors/github_access.dart';
import '../connectors/nango_client.dart';
import '../theme/tokens.dart';
import 'catalog_screen.dart';
import 'connectors_settings_screen.dart';

/// Connectors: the Nango credential first, then what it can reach.
///
/// Reached from the drawer. The key is validated before it is stored, because a
/// saved key that does not work looks exactly like Nango being down.
class ConnectorsScreen extends StatefulWidget {
  const ConnectorsScreen({required this.settings, super.key});

  final ConnectorSettings settings;

  @override
  State<ConnectorsScreen> createState() => _ConnectorsScreenState();
}

class _ConnectorsScreenState extends State<ConnectorsScreen> {
  final _key = TextEditingController();
  final _url = TextEditingController();
  bool _advanced = false;
  bool _busy = false;
  String? _keyError;
  List<NangoConnection>? _connections;
  String? _listError;

  @override
  void initState() {
    super.initState();
    _url.text = widget.settings.baseUrl;
    if (widget.settings.hasKey) _loadConnections();
  }

  @override
  void dispose() {
    _key.dispose();
    _url.dispose();
    super.dispose();
  }

  Future<void> _loadConnections() async {
    setState(() { _listError = null; });
    final client = await widget.settings.client();
    if (client == null) {
      if (mounted) setState(() => _listError = 'Add a Nango key first.');
      return;
    }
    try {
      final list = await client.connections();
      if (mounted) setState(() => _connections = list);
      if (list.any((connection) => connection.integration == 'github')) {
        unawaited(GitHubAccess.warm(widget.settings));
      }
    } on NangoException catch (e) {
      if (mounted) setState(() => _listError = e.message);
    } catch (e) {
      // Offline must not look like loading forever.
      if (mounted) setState(() => _listError = 'Could not reach Nango: $e');
    } finally {
      client.close();
    }
  }

  Future<void> _saveKey() async {
    setState(() { _busy = true; _keyError = null; });
    try {
      await widget.settings.saveKey(key: _key.text, url: _url.text);
      if (!mounted) return;
      setState(() { _busy = false; });
      await _loadConnections();
    } on NangoException catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _keyError = e.isAuthFailure
            ? 'Nango rejected that key. Check it in Environment Settings → API Keys.'
            : e.message;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() { _busy = false; _keyError = 'Could not reach Nango: $e'; });
    }
  }

  @override
  Widget build(BuildContext context) {
    final hasKey = widget.settings.hasKey;
    return Scaffold(
      backgroundColor: Pd.canvas,
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _Header(
              subtitle: hasKey ? 'what Chief can reach outside this phone' : 'not connected yet',
              showActions: hasKey,
              onSettings: () => _openSettings(context),
              onAdd: () => _catalog(context),
            ),
            const Divider(height: 1, color: Pd.hairline),
            Expanded(
              child: hasKey ? _connectedBody(context) : _firstRunBody(context),
            ),
          ],
        ),
      ),
    );
  }

  Widget _firstRunBody(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
      children: [
        const Text(
          'Chief can act in the apps you already use. Nango handles the sign-in, so Chief never sees a password or a token.',
          style: TextStyle(fontSize: 12.5, height: 1.45, color: Pd.muted),
        ),
        const SizedBox(height: 22),
        const _SectionLabel('NANGO'),
        _Card(children: [
          _FieldRow(
            label: 'API key',
            controller: _key,
            hint: 'paste your key',
            obscure: true,
          ),
          _TapRow(
            label: 'Advanced',
            trailing: Icon(_advanced ? Icons.expand_less : Icons.expand_more, size: 18, color: Pd.faint),
            onTap: () => setState(() => _advanced = !_advanced),
          ),
          if (_advanced) ...[
            const _SectionLabel('Nango URL', inline: true),
            _FieldRow(label: '', controller: _url, hint: ConnectorSettings.defaultBaseUrl),
            const Padding(
              padding: EdgeInsets.fromLTRB(14, 0, 14, 12),
              child: Text(
                'Self-hosted? Point this at your own instance. Leave it as it is for Nango Cloud.',
                style: TextStyle(fontSize: 10.5, height: 1.4, color: Pd.faint),
              ),
            ),
          ],
        ]),
        if (_keyError != null) ...[
          const SizedBox(height: 12),
          _Banner(text: _keyError!),
        ],
        const SizedBox(height: 12),
        const Text(
          'The key is kept in the Android Keystore. The app mints short-lived sessions for the agent; nothing is written into the sandbox.',
          style: TextStyle(fontSize: 11, height: 1.45, color: Pd.faint),
        ),
        const SizedBox(height: 20),
        SizedBox(
          height: 48,
          child: FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Pd.accent, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14))),
            onPressed: _busy ? null : _saveKey,
            child: _busy
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                : const Text('Save and continue', style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w500)),
          ),
        ),
      ],
    );
  }

  Widget _connectedBody(BuildContext context) {
    final list = _connections;
    if (_listError != null) {
      return Padding(
        padding: const EdgeInsets.all(16),
        child: _Banner(text: 'Nango: $_listError'),
      );
    }
    if (list == null) {
      return const Center(child: CircularProgressIndicator(strokeWidth: 2, color: Pd.accent));
    }
    if (list.isEmpty) {
      return ListView(
        padding: const EdgeInsets.fromLTRB(16, 40, 16, 24),
        children: [
          Center(
            child: Container(
              width: 64, height: 64,
              decoration: const BoxDecoration(color: Pd.sand, shape: BoxShape.circle),
              child: const Icon(Icons.inbox_outlined, size: 26, color: Pd.faint),
            ),
          ),
          const SizedBox(height: 14),
          const Center(child: Text('Nothing connected yet', style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w500))),
          const SizedBox(height: 6),
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 40),
            child: Text(
              'Open the catalog and pick an app. Nango holds the authorization; Chief only gets the tools.',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 12.5, height: 1.45, color: Pd.muted),
            ),
          ),
          const SizedBox(height: 28),
          _CatalogRow(onTap: () => _catalog(context)),
        ],
      );
    }
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
      children: [
        _SectionLabel('CONNECTED · ${list.length}'),
        const SizedBox(height: 8),
        for (final connection in list) ...[
          _ConnectorRow(
            connection: connection,
            onTap: () => _openConnection(connection),
          ),
          const SizedBox(height: 8),
        ],
        if (list.any((connection) => connection.integration == 'github')) ...[
          const SizedBox(height: 18),
          _SectionLabel('AGENT ACCESS'),
          const SizedBox(height: 8),
          _GitAccessRow(enabled: widget.settings.gitAccess, onChanged: _toggleGitAccess),
          const SizedBox(height: 6),
          const Text(
            'The agent can clone and push to every repository this GitHub account can reach. It never sees the token; git and gh use a local proxy.',
            style: TextStyle(fontSize: 11, height: 1.45, color: Pd.muted),
          ),
        ],
        const SizedBox(height: 20),
        _CatalogRow(onTap: () => _catalog(context)),
      ],
    );
  }

  Future<void> _openConnection(NangoConnection connection) {
    return showModalBottomSheet<void>(
      context: context,
      backgroundColor: Pd.canvas,
      builder: (_) => _ConnectionSheet(connection: connection),
    );
  }

  Future<void> _toggleGitAccess(bool value) async {
    if (!value) {
      widget.settings.setGitAccess(false);
      setState(() {});
      return;
    }

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: Pd.surface,
        title: const Text('Let the agent use git?', style: TextStyle(fontSize: 16)),
        content: const Text(
          'The agent can clone and push to every repository this GitHub account can reach. The token stays in the app; git and gh go through a local proxy.',
          style: TextStyle(fontSize: 12.5, height: 1.45, color: Pd.muted),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(context).pop(false), child: const Text('Cancel')),
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Enable', style: TextStyle(color: Pd.accentInk)),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    final navigator = Navigator.of(context, rootNavigator: true);
    final messenger = ScaffoldMessenger.of(context);
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const AlertDialog(
        backgroundColor: Pd.surface,
        content: Row(
          children: [
            SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)),
            SizedBox(width: 14),
            Text('Installing git and gh…', style: TextStyle(fontSize: 13)),
          ],
        ),
      ),
    );

    try {
      await GitHubAccess.verifyToken(widget.settings);
      final layout = await currentRuntimeLayout();
      await GitHubAccess.ensureInstalled(layout, settings: widget.settings);
      widget.settings.setGitAccess(true);
      navigator.pop();
      if (mounted) setState(() {});
      messenger.showSnackBar(
        const SnackBar(content: Text('git and gh are ready. The next turn uses them.')),
      );
    } catch (e) {
      navigator.pop();
      messenger.showSnackBar(SnackBar(content: Text('Could not enable git: $e')));
    }
  }

  Future<void> _catalog(BuildContext context) async {
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => CatalogScreen(settings: widget.settings),
    ));
    await _loadConnections();
  }

  Future<void> _openSettings(BuildContext context) async {
    final changed = await Navigator.of(context).push<bool>(MaterialPageRoute(
      builder: (_) => ConnectorsSettingsScreen(settings: widget.settings),
    ));
    if (changed == true) {
      setState(() {});
      await _loadConnections();
    }
  }
}

class _Header extends StatelessWidget {
  const _Header({required this.subtitle, required this.showActions, required this.onSettings, required this.onAdd});

  final String subtitle;
  final bool showActions;
  final VoidCallback onSettings;
  final VoidCallback onAdd;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 8, 8, 12),
      child: Row(
        children: [
          IconButton(onPressed: () => Navigator.of(context).maybePop(), icon: const Icon(Icons.chevron_left, color: Pd.ink)),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Connectors', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w500)),
                Text(subtitle, style: const TextStyle(fontSize: 11.5, color: Pd.muted)),
              ],
            ),
          ),
          if (showActions) ...[
            IconButton(onPressed: onSettings, icon: const Icon(Icons.settings_outlined, size: 22, color: Pd.ink)),
            IconButton(onPressed: onAdd, icon: const Icon(Icons.add, size: 24, color: Pd.ink)),
          ],
        ],
      ),
    );
  }
}

class _SectionLabel extends StatelessWidget {
  const _SectionLabel(this.text, {this.inline = false});

  final String text;
  final bool inline;

  @override
  Widget build(BuildContext context) => Padding(
        padding: inline ? const EdgeInsets.fromLTRB(14, 10, 14, 6) : const EdgeInsets.only(left: 4, bottom: 8),
        child: Text(text.toUpperCase(),
            style: const TextStyle(fontSize: 9.5, letterSpacing: 0.9, color: Pd.muted, fontWeight: FontWeight.w500)),
      );
}

class _Card extends StatelessWidget {
  const _Card({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(color: Pd.surface, borderRadius: BorderRadius.circular(14), border: Border.all(color: Pd.hairline)),
      child: Column(
        children: [
          for (var i = 0; i < children.length; i++) ...[
            if (i > 0 && children[i - 1] is _FieldRow == false) const Divider(height: 1, indent: 14, endIndent: 14, color: Pd.hairline),
            children[i],
          ],
        ],
      ),
    );
  }
}

class _FieldRow extends StatelessWidget {
  const _FieldRow({required this.label, required this.controller, required this.hint, this.obscure = false});

  final String label;
  final TextEditingController controller;
  final String hint;
  final bool obscure;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      child: Row(
        children: [
          if (label.isNotEmpty) ...[
            SizedBox(
              width: 96,
              child: Text(label, style: const TextStyle(fontSize: 13)),
            ),
          ],
          Expanded(
            child: TextField(
              controller: controller,
              obscureText: obscure,
              autocorrect: false,
              enableSuggestions: false,
              textAlign: label.isEmpty ? TextAlign.left : TextAlign.right,
              style: const TextStyle(fontSize: 12.5, color: Pd.ink),
              decoration: InputDecoration(
                isCollapsed: true,
                border: InputBorder.none,
                hintText: hint,
                hintStyle: const TextStyle(fontSize: 12.5, color: Pd.faint),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _TapRow extends StatelessWidget {
  const _TapRow({required this.label, required this.trailing, required this.onTap});

  final String label;
  final Widget trailing;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
        child: Row(
          children: [
            Expanded(child: Text(label, style: const TextStyle(fontSize: 13))),
            trailing,
          ],
        ),
      ),
    );
  }
}

class _Banner extends StatelessWidget {
  const _Banner({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: const Color(0xFFF6EBDD), borderRadius: BorderRadius.circular(12)),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.error_outline, size: 16, color: Pd.stuckAmber),
          const SizedBox(width: 8),
          Expanded(child: Text(text, style: const TextStyle(fontSize: 12, height: 1.4, color: Pd.stuckAmber))),
        ],
      ),
    );
  }
}

class _CatalogRow extends StatelessWidget {
  const _CatalogRow({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(14),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 16),
        decoration: BoxDecoration(color: Pd.surfaceTint, borderRadius: BorderRadius.circular(14), border: Border.all(color: Pd.hairline)),
        child: const Row(
          children: [
            Icon(Icons.grid_view_rounded, size: 18, color: Pd.accent),
            SizedBox(width: 12),
            Expanded(child: Text('Catalog', style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w500))),
            Text('1,600 apps', style: TextStyle(fontSize: 11, color: Pd.muted)),
            SizedBox(width: 4),
            Icon(Icons.chevron_right, size: 18, color: Pd.faint),
          ],
        ),
      ),
    );
  }
}

class _GitAccessRow extends StatelessWidget {
  const _GitAccessRow({required this.enabled, required this.onChanged});

  final bool enabled;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
      decoration: BoxDecoration(
        color: Pd.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Pd.hairline),
      ),
      child: Row(
        children: [
          const Icon(Icons.terminal, size: 20, color: Pd.accentInk),
          const SizedBox(width: 12),
          const Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Git & gh access', style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w500)),
                SizedBox(height: 2),
                Text('clone and push through the app', style: TextStyle(fontSize: 11, color: Pd.muted)),
              ],
            ),
          ),
          Switch(
            value: enabled,
            onChanged: onChanged,
            thumbColor: const WidgetStatePropertyAll(Colors.white),
            trackColor: WidgetStateProperty.resolveWith(
              (states) => states.contains(WidgetState.selected) ? Pd.accent : Pd.sand,
            ),
            trackOutlineColor: const WidgetStatePropertyAll(Colors.transparent),
          ),
        ],
      ),
    );
  }
}

class _ConnectorRow extends StatelessWidget {
  const _ConnectorRow({required this.connection, required this.onTap});

  final NangoConnection connection;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final label = connection.integration;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(14),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
        decoration: BoxDecoration(color: Pd.surface, borderRadius: BorderRadius.circular(14), border: Border.all(color: Pd.hairline)),
        child: Row(
          children: [
            Container(
              width: 34, height: 34,
              decoration: BoxDecoration(color: Pd.surfaceTint, borderRadius: BorderRadius.circular(10), border: Border.all(color: Pd.hairline)),
              alignment: Alignment.center,
              child: Text(label.isEmpty ? '?' : label.substring(0, 1).toUpperCase(),
                  style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500, color: Pd.muted)),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(label, style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w500)),
                  const SizedBox(height: 2),
                  Text(connection.subtitle,
                      style: const TextStyle(fontSize: 11, color: Pd.muted)),
                ],
              ),
            ),
            const Icon(Icons.chevron_right, size: 18, color: Pd.muted),
          ],
        ),
      ),
    );
  }
}

/// What a connected row opens: the integration Nango holds for this account.
/// Tokens stay in the app, so there is nothing secret to show here.
class _ConnectionSheet extends StatelessWidget {
  const _ConnectionSheet({required this.connection});

  final NangoConnection connection;

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 18, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(connection.integration,
                style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w500)),
            const SizedBox(height: 4),
            Text(connection.subtitle,
                style: const TextStyle(fontSize: 11.5, color: Pd.muted)),
            const SizedBox(height: 16),
            const _SectionLabel('CONNECTION ID'),
            Text(connection.id,
                style: const TextStyle(fontSize: 13, height: 1.4, color: Pd.ink)),
          ],
        ),
      ),
    );
  }
}
