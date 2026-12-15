import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../agent/harness_factory.dart';
import '../approvals/permission_store.dart';
import '../devtools/developer_adb_screen.dart';
import '../devtools/devtools_controller.dart';
import '../devtools/devtools_settings.dart';
import '../app_version.dart';
import '../runtime/runtime_installer.dart';
import '../report/report_screen.dart';
import '../settings/app_settings.dart';
import '../settings/model_catalog.dart';
import '../theme/tokens.dart';
import '../update/release_channel.dart';
import '../update/updater.dart';
import '../widgets/update_banner.dart';
import 'permissions_screen.dart';
import 'providers_screen.dart';

/// App chrome, not agent-driven. The Provider section lives here because it is
/// the setting that decides whether anything works at all.
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({
    required this.settings,
    this.devtools,
    this.permissions,
    super.key,
  });

  final AppSettings settings;
  final DevToolsController? devtools;
  final PermissionStore? permissions;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  /// Null while the probe runs; otherwise what the Runtime row says.
  String? _runtimeStatus;

  @override
  void initState() {
    super.initState();
    _probeRuntime();
  }

  Future<void> _probeRuntime() async {
    final ready = await runtimeInstalled();
    final update = ready && await runtimeUpdateAvailable();
    if (mounted) {
      setState(
        () => _runtimeStatus = !ready
            ? 'not installed'
            : (update ? 'update available' : 'installed'),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final settings = widget.settings;
    final updater = UpdateScope.maybeOf(context);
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
                    _Card(
                      children: [
                        _Row(
                          label: 'Provider',
                          value: settings.provider.label,
                          onTap: () => Navigator.of(context).push(
                            MaterialPageRoute(
                              builder: (_) =>
                                  ProvidersScreen(settings: settings),
                            ),
                          ),
                        ),
                        _Row(
                          label: 'Model',
                          value: settings.model.isEmpty
                              ? (settings.provider.canFetchModels
                                    ? 'fetch models'
                                    : 'not set')
                              : settings.model,
                          accent: settings.model.isEmpty,
                          onTap: () => _pickModel(context),
                        ),
                        // Empty is a real choice here: the Chat model is the
                        // fallback, so no accent for "not set".
                        _Row(
                          label: 'Task model',
                          value: settings.taskModel.isEmpty
                              ? 'same as Chat'
                              : settings.taskModel,
                          onTap: () => _pickModel(context, task: true),
                        ),
                        _Row(
                          label: 'Review model',
                          value: settings.reviewModel.isEmpty
                              ? 'same as Chat'
                              : settings.reviewModel,
                          onTap: () => _pickModel(context, review: true),
                        ),
                        _Row(
                          label: 'API key',
                          value: settings.hasKey ? 'in Keystore' : 'not set',
                          accent: !settings.hasKey,
                          onTap: () => _enterKey(context),
                        ),
                      ],
                    ),
                    if (widget.permissions != null) ...[
                      const SizedBox(height: 20),
                      const _SectionLabel('Permissions'),
                      ListenableBuilder(
                        listenable: widget.permissions!,
                        builder: (context) {
                          final rules = widget.permissions!;
                          final count = rules.rules.length;
                          return _Card(
                            children: [
                              _Row(
                                label: 'Permissions',
                                value: count == 0
                                    ? 'none'
                                    : '$count remembered',
                                onTap: () => Navigator.of(context).push(
                                  MaterialPageRoute(
                                    builder: (_) =>
                                        PermissionsScreen(rules: rules),
                                  ),
                                ),
                              ),
                            ],
                          );
                        },
                      ),
                    ],
                    const SizedBox(height: 20),
                    const _SectionLabel('About'),
                    _Card(
                      children: [
                        const _Row(label: 'Version', value: appVersion),
                        // A debug build has no updater; do not show a dead switch.
                        if (updater != null)
                          _Row(
                            label: 'Update channel',
                            value: settings.releaseChannel.label,
                            onTap: () => _pickChannel(context, settings),
                          ),
                        _Row(
                          label: 'Updates',
                          value: _updateLabel(updater),
                          accent: updater?.release != null,
                          onTap: updater == null
                              ? null
                              : () => _checkUpdates(context, updater),
                        ),
                        _Row(
                          label: 'Report a bug',
                          value: 'GitHub',
                          onTap: () => Navigator.of(context).push(
                            MaterialPageRoute(
                              builder: (_) => const ReportBugScreen(),
                            ),
                          ),
                        ),
                        _Row(
                          label: 'Runtime',
                          value: _runtimeStatus ?? 'checking…',
                          accent:
                              _runtimeStatus != null &&
                              _runtimeStatus != 'installed',
                          onTap: () => _installRuntime(context),
                        ),
                      ],
                    ),
                    if ((devToolsBuild || kDebugMode) &&
                        widget.devtools != null) ...[
                      const SizedBox(height: 20),
                      const _SectionLabel('Developer'),
                      ListenableBuilder(
                        listenable: widget.devtools!,
                        builder: (context) {
                          final devtools = widget.devtools!;
                          return _Card(
                            children: [
                              SwitchListTile(
                                value: devtools.settings.enabled,
                                onChanged: devtools.busy
                                    ? null
                                    : devtools.setEnabled,
                                title: const Text(
                                  'Developer tools',
                                  style: TextStyle(fontSize: 15),
                                ),
                                subtitle: Text(
                                  devtools.status,
                                  style: const TextStyle(
                                    fontSize: 12,
                                    color: Pd.muted,
                                  ),
                                ),
                                contentPadding: const EdgeInsets.symmetric(
                                  horizontal: 14,
                                ),
                              ),
                              _Row(
                                label: 'Device tools',
                                value: devtools.status,
                                onTap: () => Navigator.of(context).push(
                                  MaterialPageRoute(
                                    builder: (_) =>
                                        DeveloperAdbScreen(devtools: devtools),
                                  ),
                                ),
                              ),
                            ],
                          );
                        },
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _pickChannel(BuildContext context, AppSettings settings) async {
    final channel = await showModalBottomSheet<ReleaseChannel>(
      context: context,
      backgroundColor: Pd.canvas,
      builder: (sheet) => SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final option in ReleaseChannel.values)
              ListTile(
                title: Text(option.label, style: const TextStyle(fontSize: 15)),
                subtitle: Text(
                  option.detail,
                  style: const TextStyle(fontSize: 12, color: Pd.muted),
                ),
                trailing: option == settings.releaseChannel
                    ? const Icon(Icons.check, size: 18, color: Pd.accent)
                    : null,
                onTap: () => Navigator.of(sheet).pop(option),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 6, 16, 18),
              child: Text(
                '${ReleaseChannel.canary.label} follows main and updates on every '
                'push. Android will not downgrade a version code, so switching '
                'back to Stable installs the next daily stable release.',
                style: const TextStyle(
                  fontSize: 11,
                  height: 1.4,
                  color: Pd.faint,
                ),
              ),
            ),
          ],
        ),
      ),
    );
    if (channel == null || channel == settings.releaseChannel) return;
    await settings.setReleaseChannel(channel);
    if (!context.mounted) return;
    UpdateScope.maybeOf(context)?.useChannel(channel);
  }

  String _updateLabel(Updater? updater) {
    if (updater == null) return 'automatic';
    final release = updater.release;
    return switch (updater.stage) {
      UpdateStage.checking => 'checking…',
      UpdateStage.downloading =>
        'downloading ${(updater.progress * 100).round()}%',
      UpdateStage.downloaded =>
        release == null ? 'automatic' : '${release.versionName} ready',
      UpdateStage.available =>
        release == null ? 'automatic' : '${release.versionName} available',
      UpdateStage.installing => 'opening installer…',
      UpdateStage.idle =>
        release == null ? 'automatic' : '${release.versionName} available',
    };
  }

  Future<void> _checkUpdates(BuildContext context, Updater updater) async {
    if (updater.stage == UpdateStage.downloading ||
        updater.stage == UpdateStage.installing) {
      return;
    }
    final reachable = await updater.check();
    if (!context.mounted) return;
    final release = updater.release;
    if (release != null) {
      await startUpdate(context, updater);
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          reachable
              ? 'Pocket Assistant is up to date.'
              : 'Could not reach GitHub.',
        ),
      ),
    );
  }

  /// 147 MB of payload and a one-time extraction. Slow, so it is a tap, not
  /// something that happens behind a launch.
  Future<void> _installRuntime(BuildContext context) async {
    final messenger = ScaffoldMessenger.of(context);
    final status = ValueNotifier<String>('Installing the runtime…');
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        backgroundColor: Pd.surface,
        content: Row(
          children: [
            const SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: ValueListenableBuilder<String>(
                valueListenable: status,
                builder: (context, line, _) =>
                    Text(line, style: const TextStyle(fontSize: 13)),
              ),
            ),
          ],
        ),
      ),
    );
    try {
      await installRuntimeIfNeeded((line) => status.value = line);
      await _probeRuntime();
      widget.settings.runtimeChanged();
      if (context.mounted) Navigator.of(context).pop();
      messenger.showSnackBar(
        const SnackBar(content: Text('Runtime installed.')),
      );
    } on RuntimeDownloadException catch (e) {
      if (context.mounted) Navigator.of(context).pop();
      messenger.showSnackBar(SnackBar(content: Text(e.message)));
    } catch (e) {
      if (context.mounted) Navigator.of(context).pop();
      messenger.showSnackBar(SnackBar(content: Text('Runtime failed: $e')));
    }
  }

  /// One sheet for the three models. `task` and `review` add a "same as Chat"
  /// entry and save through their own setter; Chat has no empty choice.
  Future<void> _pickModel(
    BuildContext context, {
    bool task = false,
    bool review = false,
  }) async {
    final settings = widget.settings;
    if (!settings.provider.canFetchModels && settings.provider.models.isEmpty) {
      return;
    }
    final current = task
        ? settings.taskModel
        : review
        ? settings.reviewModel
        : settings.model;
    Future<void> pick(String value) => task
        ? settings.selectTaskModel(value)
        : review
        ? settings.selectReviewModel(value)
        : settings.selectModel(value);

    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: Pd.canvas,
      isScrollControlled: true,
      builder: (context) => SafeArea(
        child: SizedBox(
          height: MediaQuery.of(context).size.height * 0.72,
          child: ListenableBuilder(
            listenable: settings,
            builder: (context) {
              final fetches = settings.provider.canFetchModels;
              final list = fetches
                  ? settings.models
                  : [
                      for (final id in settings.provider.models)
                        ModelInfo(id: id, name: id),
                    ];
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 18, 12, 6),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                settings.provider.label,
                                style: const TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                settings.lastFetchError ??
                                    (settings.modelsFetchedAt != null
                                        ? '${list.length} models'
                                        : fetches
                                        ? 'not fetched yet'
                                        : 'built in'),
                                style: TextStyle(
                                  fontSize: 11,
                                  color: settings.lastFetchError == null
                                      ? Pd.muted
                                      : Pd.stuckAmber,
                                ),
                              ),
                            ],
                          ),
                        ),
                        if (fetches)
                          TextButton(
                            onPressed: settings.refreshModels,
                            child: const Text('Refresh'),
                          ),
                      ],
                    ),
                  ),
                  const Divider(height: 1, color: Pd.hairline),
                  if (task || review)
                    ListTile(
                      title: const Text(
                        'Same as Chat',
                        style: TextStyle(fontSize: 13.5),
                      ),
                      trailing: current.isEmpty
                          ? const Icon(Icons.check, color: Pd.accent)
                          : null,
                      onTap: () async {
                        await pick('');
                        if (context.mounted) Navigator.of(context).pop();
                      },
                    ),
                  Expanded(
                    child: list.isEmpty
                        ? Center(
                            child: Padding(
                              padding: const EdgeInsets.all(24),
                              child: Text(
                                fetches
                                    ? 'No models yet. Tap Refresh to load the list.'
                                    : 'No models built in for this provider.',
                                textAlign: TextAlign.center,
                                style: const TextStyle(
                                  fontSize: 12.5,
                                  color: Pd.muted,
                                ),
                              ),
                            ),
                          )
                        : ListView.builder(
                            itemCount: list.length,
                            itemBuilder: (context, i) {
                              final m = list[i];
                              return ListTile(
                                title: Text(
                                  m.name,
                                  style: const TextStyle(fontSize: 13.5),
                                ),
                                subtitle: m.description == null
                                    ? null
                                    : Text(
                                        m.description!,
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          fontSize: 11,
                                          color: Pd.muted,
                                        ),
                                      ),
                                trailing: m.id == current
                                    ? const Icon(Icons.check, color: Pd.accent)
                                    : null,
                                onTap: () async {
                                  await pick(m.id);
                                  if (context.mounted) {
                                    Navigator.of(context).pop();
                                  }
                                },
                              );
                            },
                          ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  Future<void> _enterKey(BuildContext context) async {
    final settings = widget.settings;
    final controller = TextEditingController();
    final value = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: Pd.surface,
        title: const Text(
          'API key',
          style: TextStyle(fontSize: 17, fontWeight: FontWeight.w500),
        ),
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
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Cancel'),
          ),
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
              Text(
                title,
                style: const TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w500,
                ),
              ),
              Text(
                subtitle,
                style: const TextStyle(fontSize: 11.5, color: Pd.muted),
              ),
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
      style: const TextStyle(
        fontSize: 9.5,
        letterSpacing: 0.9,
        color: Pd.muted,
        fontWeight: FontWeight.w500,
      ),
    ),
  );
}

class _Card extends StatelessWidget {
  const _Card({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Pd.surface,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: const BorderSide(color: Pd.hairline),
      ),
      child: Column(
        children: [
          for (var i = 0; i < children.length; i++) ...[
            if (i > 0)
              const Divider(
                height: 1,
                indent: 14,
                endIndent: 14,
                color: Pd.hairline,
              ),
            children[i],
          ],
        ],
      ),
    );
  }
}

class _Row extends StatelessWidget {
  const _Row({
    required this.label,
    required this.value,
    this.onTap,
    this.accent = false,
  });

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
            Expanded(
              child: Text(
                value,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.right,
                style: TextStyle(
                  fontSize: 12,
                  color: accent ? Pd.stuckAmber : Pd.muted,
                ),
              ),
            ),
            const SizedBox(width: 6),
            if (onTap != null)
              const Icon(Icons.chevron_right, size: 18, color: Pd.faint)
            else
              const SizedBox(width: 18),
          ],
        ),
      ),
    );
  }
}

/// Minimal ListenableBuilder stand-in kept local so the screen has no extra
/// dependency and no state management beyond ChangeNotifier.
class ListenableBuilder extends StatelessWidget {
  const ListenableBuilder({
    required this.listenable,
    required this.builder,
    super.key,
  });

  final Listenable listenable;
  final Widget Function(BuildContext) builder;

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: listenable,
    builder: (context, _) => builder(context),
  );
}
