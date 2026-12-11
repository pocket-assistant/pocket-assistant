import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';

import 'memory/memory_store.dart';
import 'screens/chat_screen.dart';
import 'screens/home_screen.dart';
import 'screens/tasks_screen.dart';
import 'connectors/connector_settings.dart';
import 'connectors/github_access.dart';
import 'settings/app_settings.dart';
import 'skills/skill_store.dart';
import 'theme/tokens.dart';
import 'update/updater.dart';
import 'widgets/app_drawer.dart';
import 'widgets/bottom_bar.dart';
import 'widgets/update_banner.dart';

class PocketAssistantApp extends StatefulWidget {
  const PocketAssistantApp({this.settingsOverride, super.key});

  /// Injected by tests, which have no plugin host. The app never sets it.
  final AppSettings? settingsOverride;

  @override
  State<PocketAssistantApp> createState() => _PocketAssistantAppState();
}

class _PocketAssistantAppState extends State<PocketAssistantApp>
    with WidgetsBindingObserver {
  AppSettings? _settings;
  ConnectorSettings? _connectors;
  MemoryStore? _memory;
  SkillStore? _skills;
  Updater? _updater;
  String? _storageError;

  @override
  void initState() {
    super.initState();
    final override = widget.settingsOverride;
    if (override != null) {
      _settings = override;
    } else {
      _load();
      // A check per launch and per resume is cheap; the download is not started
      // until the user taps Update.
      _updater = Updater()..check();
      WidgetsBinding.instance.addObserver(this);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _updater?.check();
  }

  @override
  void dispose() {
    if (_updater != null) {
      WidgetsBinding.instance.removeObserver(this);
      _updater!.dispose();
    }
    super.dispose();
  }

  Future<void> _load() async {
    Directory directory;
    try {
      directory = await getApplicationSupportDirectory();
    } catch (e) {
      // Falling back to systemTemp looks healthy but silently loses every setting
      // and the transcript on the next launch. Say so instead.
      debugPrint('storage unavailable: $e');
      if (mounted) {
        setState(() => _storageError =
            'Pocket Assistant cannot open its storage, so settings and chat cannot be saved.');
      }
      return;
    }
    final connectors = ConnectorSettings(dataDir: directory);
    try {
      await connectors.load();
    } catch (_) {
      // Connectors are optional; a store that will not open must not blank the app.
    }
    final settings = AppSettings(dataDir: directory);
    try {
      await settings.load();
    } catch (_) {
      // A settings store that cannot be read must not blank the app.
    }
    final memory = MemoryStore(dataDir: directory);
    await memory.load();
    final skills = SkillStore(dataDir: directory);
    await skills.load();
    if (mounted) {
      setState(() {
        _settings = settings;
        _connectors = connectors;
        _memory = memory;
        _skills = skills;
      });
      // The binaries are harmless without the opt-in; pre-installing them in the
      // background is what makes the switch instant later.
      unawaited(GitHubAccess.warm(connectors));
    }
  }

  @override
  Widget build(BuildContext context) {
    final settings = _settings;
    final app = MaterialApp(
      title: 'Pocket Assistant',
      theme: buildTheme(),
      debugShowCheckedModeBanner: false,
      home: _storageError != null
          ? _StorageError(message: _storageError!, onRetry: _load)
          : settings == null
              ? const Scaffold(backgroundColor: Pd.canvas, body: SizedBox.shrink())
              : Shell(
                  settings: settings,
                  connectors: _connectors,
                  memory: _memory,
                  skills: _skills,
                ),
    );
    final updater = _updater;
    return updater == null ? app : UpdateScope(updater: updater, child: app);
  }
}

/// Shown when the app support directory cannot be opened. Retrying is cheaper
/// than pretending to work and losing the data later.
class _StorageError extends StatelessWidget {
  const _StorageError({required this.message, required this.onRetry});

  final String message;
  final Future<void> Function() onRetry;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Pd.canvas,
      body: SafeArea(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(32),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.sd_card_alert_outlined, size: 32, color: Pd.stuckAmber),
                const SizedBox(height: 14),
                Text(
                  message,
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 13, height: 1.45, color: Pd.ink),
                ),
                const SizedBox(height: 16),
                FilledButton(
                  style: FilledButton.styleFrom(backgroundColor: Pd.accent),
                  onPressed: onRetry,
                  child: const Text('Retry'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Three tabs, one session, one agent-built surface.
class Shell extends StatefulWidget {
  const Shell({
    required this.settings,
    required this.connectors,
    this.memory,
    this.skills,
    super.key,
  });

  final AppSettings settings;
  final ConnectorSettings? connectors;
  final MemoryStore? memory;
  final SkillStore? skills;

  @override
  State<Shell> createState() => _ShellState();
}

class _ShellState extends State<Shell> {
  int _index = 0;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      drawer: AppDrawer(
        settings: widget.settings,
        connectors: widget.connectors,
        memory: widget.memory,
        skills: widget.skills,
      ),
      body: Column(
        children: [
          Expanded(
            child: IndexedStack(
              index: _index,
              children: [
                HomeScreen(settings: widget.settings),
                ChatScreen(
                  settings: widget.settings,
                  connectors: widget.connectors,
                  memory: widget.memory,
                  skills: widget.skills,
                ),
                TasksScreen(settings: widget.settings),
              ],
            ),
          ),
          const UpdateBanner(),
          BottomBar(index: _index, onChanged: (i) => setState(() => _index = i)),
        ],
      ),
    );
  }
}
