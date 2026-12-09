import 'package:flutter/material.dart';

import '../settings/app_settings.dart';
import '../widgets/empty_state.dart';
import '../widgets/menu_button.dart';

/// Tasks is shared: the agent files work here, the user completes it.
class TasksScreen extends StatelessWidget {
  const TasksScreen({required this.settings, super.key});

  final AppSettings settings;

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      bottom: false,
      child: Column(
        children: [
          ScreenMenu(settings: settings),
          const Expanded(
            child: Padding(
              padding: EdgeInsets.fromLTRB(16, 24, 16, 24),
              child: EmptyState(
                icon: Icons.checklist_outlined,
                title: 'No tasks yet',
                body: 'Chief files work here as it finds it. Nothing lands on this list without you seeing it.',
              ),
            ),
          ),
        ],
      ),
    );
  }
}
