import 'package:flutter/material.dart';

import '../widgets/empty_state.dart';

/// Tasks is shared: the agent files work here, the user completes it.
class TasksScreen extends StatelessWidget {
  const TasksScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return const SafeArea(
      bottom: false,
      child: Padding(
        padding: EdgeInsets.fromLTRB(16, 24, 16, 24),
        child: EmptyState(
          icon: Icons.checklist_outlined,
          title: 'No tasks yet',
          body: 'Chief files work here as it finds it. Nothing lands on this list without you seeing it.',
        ),
      ),
    );
  }
}
