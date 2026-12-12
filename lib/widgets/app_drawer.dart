import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../a2ui/home_controller.dart';
import '../app_version.dart';
import '../connectors/connector_settings.dart';
import '../devtools/devtools_controller.dart';
import '../memory/memory_store.dart';
import '../proactive/proactive_controller.dart';
import '../screens/connectors_screen.dart';
import '../screens/memory_screen.dart';
import '../screens/proactive_screen.dart';
import '../screens/settings_screen.dart';
import '../screens/skills_screen.dart';
import '../settings/app_settings.dart';
import '../skills/skill_store.dart';
import '../theme/tokens.dart';

/// The drawer behind the hamburger on every tab. Memory, Skills, Schedules and
/// Connectors are the agent's surface; Settings and About are the app's.
class AppDrawer extends StatelessWidget {
  const AppDrawer({
    required this.settings,
    this.connectors,
    this.memory,
    this.skills,
    this.devtools,
    this.proactive,
    this.home,
    super.key,
  });

  final AppSettings settings;
  final ConnectorSettings? connectors;
  final MemoryStore? memory;
  final SkillStore? skills;
  final DevToolsController? devtools;
  final ProactiveController? proactive;
  final HomeController? home;

  @override
  Widget build(BuildContext context) {
    return Drawer(
      width: 300,
      backgroundColor: Pd.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.horizontal(right: Radius.circular(24)),
      ),
      child: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 16, 16, 0),
              child: _Header(),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 18, 16, 8),
              child: Container(height: 1, color: Pd.hairline),
            ),
            const _Section('CHIEF'),
            _Item(
              icon: Icons.bookmarks_outlined,
              label: 'Memory',
              onTap: () => _openMemory(context),
            ),
            _Item(
              icon: Icons.auto_awesome_outlined,
              label: 'Skills',
              onTap: () => _openSkills(context),
            ),
            _Item(
              icon: Icons.wb_twilight_outlined,
              label: 'Proactivity',
              onTap: () => _openProactive(context),
            ),
            _Item(
              icon: Icons.schedule_outlined,
              label: 'Schedules',
              onTap: () => _soon(context, 'Schedules'),
            ),
            _Item(
              icon: Icons.power_outlined,
              label: 'Connectors',
              onTap: () => _openConnectors(context),
            ),
            const SizedBox(height: 10),
            const _Section('APP'),
            _Item(
              icon: Icons.settings_outlined,
              label: 'Settings',
              onTap: () => _openSettings(context),
            ),
            _Item(
              icon: Icons.info_outline,
              label: 'About',
              onTap: () => _soon(context, 'About'),
            ),
            const Spacer(),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
              child: Text(
                'v$appVersion',
                style: const TextStyle(fontSize: 11, color: Pd.faint),
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _soon(BuildContext context, String label) {
    final messenger = ScaffoldMessenger.of(context);
    Navigator.of(context).pop();
    messenger.showSnackBar(SnackBar(content: Text('$label is not built yet')));
  }

  void _openConnectors(BuildContext context) {
    final navigator = Navigator.of(context);
    final connectors = this.connectors;
    navigator.pop();
    if (connectors == null) return;
    navigator.push(
      MaterialPageRoute(builder: (_) => ConnectorsScreen(settings: connectors)),
    );
  }

  void _openMemory(BuildContext context) {
    final navigator = Navigator.of(context);
    final memory = this.memory;
    navigator.pop();
    if (memory == null) return;
    navigator.push(
      MaterialPageRoute(builder: (_) => MemoryScreen(memory: memory)),
    );
  }

  void _openSkills(BuildContext context) {
    final navigator = Navigator.of(context);
    final skills = this.skills;
    navigator.pop();
    if (skills == null) return;
    navigator.push(
      MaterialPageRoute(builder: (_) => SkillsScreen(skills: skills)),
    );
  }

  void _openSettings(BuildContext context) {
    final navigator = Navigator.of(context);
    navigator.pop();
    navigator.push(
      MaterialPageRoute(
        builder: (_) => SettingsScreen(settings: settings, devtools: devtools),
      ),
    );
  }

  void _openProactive(BuildContext context) {
    final navigator = Navigator.of(context);
    final proactive = this.proactive;
    final home = this.home;
    navigator.pop();
    if (proactive == null || home == null) return;
    navigator.push(
      MaterialPageRoute(
        builder: (_) => ProactiveScreen(controller: proactive, home: home),
      ),
    );
  }
}

class _Header extends StatelessWidget {
  const _Header();

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Container(
          width: 48,
          height: 48,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: const Color(0xFFD9C4B4),
            border: Border.all(color: Colors.white, width: 2),
            boxShadow: const [
              BoxShadow(
                color: Color(0x1F1C1712),
                blurRadius: 10,
                offset: Offset(0, 2),
              ),
            ],
          ),
          child: ClipOval(
            child: SvgPicture.asset(
              'assets/figma/avatar.svg',
              width: 48,
              height: 48,
            ),
          ),
        ),
        const SizedBox(width: 12),
        const Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  'Chief',
                  style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w500,
                    color: Pd.ink,
                  ),
                ),
                SizedBox(width: 6),
                SizedBox(width: 7, height: 7, child: _LiveDot()),
              ],
            ),
            SizedBox(height: 2),
            Text(
              'on this phone',
              style: TextStyle(fontSize: 12, color: Pd.muted),
            ),
          ],
        ),
      ],
    );
  }
}

class _LiveDot extends StatelessWidget {
  const _LiveDot();

  @override
  Widget build(BuildContext context) =>
      SvgPicture.asset('assets/figma/live.svg', width: 7, height: 7);
}

class _Section extends StatelessWidget {
  const _Section(this.label);

  final String label;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
      child: Text(
        label,
        style: const TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w500,
          letterSpacing: 1.1,
          color: Pd.faint,
        ),
      ),
    );
  }
}

class _Item extends StatelessWidget {
  const _Item({required this.icon, required this.label, required this.onTap});

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
        child: Row(
          children: [
            Icon(icon, size: 20, color: Pd.ink),
            const SizedBox(width: 14),
            Text(label, style: const TextStyle(fontSize: 16, color: Pd.ink)),
          ],
        ),
      ),
    );
  }
}
