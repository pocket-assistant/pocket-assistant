import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';

import 'screens/chat_screen.dart';
import 'screens/home_screen.dart';
import 'screens/tasks_screen.dart';
import 'settings/app_settings.dart';
import 'theme/tokens.dart';
import 'widgets/app_drawer.dart';
import 'widgets/bottom_bar.dart';

class PocketAssistantApp extends StatefulWidget {
  const PocketAssistantApp({this.settingsOverride, super.key});

  /// Injected by tests, which have no plugin host. The app never sets it.
  final AppSettings? settingsOverride;

  @override
  State<PocketAssistantApp> createState() => _PocketAssistantAppState();
}

class _PocketAssistantAppState extends State<PocketAssistantApp> {
  AppSettings? _settings;

  @override
  void initState() {
    super.initState();
    final override = widget.settingsOverride;
    if (override != null) {
      _settings = override;
    } else {
      _load();
    }
  }

  Future<void> _load() async {
    Directory directory;
    try {
      directory = await getApplicationSupportDirectory();
    } catch (_) {
      // Tests, and any host without the plugin: settings still work, they just
      // do not persist. Better than a blank screen and a stack trace.
      directory = Directory.systemTemp;
    }
    final settings = AppSettings(dataDir: directory);
    try {
      await settings.load();
    } catch (_) {
      // A settings store that cannot be read must not blank the app.
    }
    if (mounted) setState(() => _settings = settings);
  }

  @override
  Widget build(BuildContext context) {
    final settings = _settings;
    return MaterialApp(
      title: 'Pocket Assistant',
      theme: buildTheme(),
      debugShowCheckedModeBanner: false,
      home: settings == null
          ? const Scaffold(backgroundColor: Pd.canvas, body: SizedBox.shrink())
          : Shell(settings: settings),
    );
  }
}

/// Three tabs, one session, one agent-built surface.
class Shell extends StatefulWidget {
  const Shell({required this.settings, super.key});

  final AppSettings settings;

  @override
  State<Shell> createState() => _ShellState();
}

class _ShellState extends State<Shell> {
  int _index = 0;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      drawer: AppDrawer(settings: widget.settings),
      body: Column(
        children: [
          Expanded(
            child: IndexedStack(
              index: _index,
              children: [
                HomeScreen(settings: widget.settings),
                ChatScreen(settings: widget.settings),
                TasksScreen(settings: widget.settings),
              ],
            ),
          ),
          BottomBar(index: _index, onChanged: (i) => setState(() => _index = i)),
        ],
      ),
    );
  }
}
