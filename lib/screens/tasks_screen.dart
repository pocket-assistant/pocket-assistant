import 'dart:async';

import 'package:flutter/material.dart';

import '../tasks/task.dart';
import '../tasks/task_controller.dart';
import '../theme/tokens.dart';
import '../widgets/empty_state.dart';
import '../widgets/menu_button.dart';

/// Tasks is shared: the agent files work here, a subagent does it, the user
/// reads the result. Read-only in this release; nothing here can run a shell.
class TasksScreen extends StatefulWidget {
  const TasksScreen({required this.controller, required this.onAsk, super.key});

  final TaskController controller;

  /// Opens Chat with a review prompt for one task.
  final ValueChanged<String> onAsk;

  @override
  State<TasksScreen> createState() => _TasksScreenState();
}

class _TasksScreenState extends State<TasksScreen> {
  /// Sections the user folded away. A reading preference, so it lives here and
  /// not in the store.
  final _collapsed = <String>{};

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      bottom: false,
      child: Column(
        children: [
          const ScreenMenu(
            center: Text(
              'Tasks',
              style: TextStyle(fontSize: 15, fontWeight: FontWeight.w500),
            ),
          ),
          Expanded(
            child: AnimatedBuilder(
              animation: widget.controller,
              builder: (context, _) {
                final tasks = widget.controller.store.list;
                final open = tasks
                    .where((task) =>
                        task.status == TaskStatus.todo ||
                        task.status == TaskStatus.running)
                    .length;
                final finished = tasks.length - open;
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _PageHeader(open: open, finished: finished),
                    Expanded(
                      child: tasks.isEmpty
                          ? const Padding(
                              padding: EdgeInsets.fromLTRB(16, 24, 16, 24),
                              child: EmptyState(
                                icon: Icons.checklist_outlined,
                                title: 'No tasks yet',
                                body: 'Chief files work here as it finds it. Nothing lands on this list without you seeing it.',
                              ),
                            )
                          : _TaskList(
                              tasks: tasks,
                              collapsed: _collapsed,
                              onToggle: (title) => setState(() {
                                if (!_collapsed.remove(title)) _collapsed.add(title);
                              }),
                              onTap: _open,
                              onStart: (task) => unawaited(widget.controller.start(task.id)),
                            ),
                    ),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _open(Task task) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Pd.canvas,
      builder: (sheet) => _TaskSheet(
        task: task,
        onStart: () {
          Navigator.of(sheet).pop();
          unawaited(widget.controller.start(task.id));
        },
        onReview: () {
          Navigator.of(sheet).pop();
          widget.onAsk('Review task ${task.id}');
        },
      ),
    );
  }
}

class _PageHeader extends StatelessWidget {
  const _PageHeader({required this.open, required this.finished});

  final int open;
  final int finished;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 6, 16, 12),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'All tasks',
          style: TextStyle(
            fontSize: 29,
            fontWeight: FontWeight.w500,
            letterSpacing: -0.4,
            height: 1.15,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          '$open open · $finished finished',
          style: const TextStyle(fontSize: 12, color: Pd.muted),
        ),
      ],
    ),
  );
}

class _TaskList extends StatelessWidget {
  const _TaskList({
    required this.tasks,
    required this.collapsed,
    required this.onToggle,
    required this.onTap,
    required this.onStart,
  });

  final List<Task> tasks;
  final Set<String> collapsed;
  final ValueChanged<String> onToggle;
  final ValueChanged<Task> onTap;
  final ValueChanged<Task> onStart;

  @override
  Widget build(BuildContext context) {
    final sections = <(String, List<Task>)>[
      ('To do', _withStatus(tasks, TaskStatus.todo)),
      ('Running', _withStatus(tasks, TaskStatus.running)),
      (
        'Finished',
        tasks
            .where((task) =>
                task.status == TaskStatus.done ||
                task.status == TaskStatus.blocked ||
                task.status == TaskStatus.failed)
            .toList(growable: false),
      ),
    ];
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 28),
      children: [
        for (final (title, items) in sections)
          if (items.isNotEmpty) ...[
            _SectionHeader(
              label: '$title · ${items.length}',
              expanded: !collapsed.contains(title),
              onTap: () => onToggle(title),
            ),
            if (!collapsed.contains(title))
              for (final task in items)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: _TaskCard(
                    task: task,
                    onTap: () => onTap(task),
                    onStart: () => onStart(task),
                  ),
                ),
            const SizedBox(height: 12),
          ],
      ],
    );
  }

  static List<Task> _withStatus(List<Task> tasks, TaskStatus status) =>
      tasks.where((task) => task.status == status).toList(growable: false);
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader({required this.label, required this.expanded, required this.onTap});

  final String label;
  final bool expanded;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(2, 4, 2, 10),
        child: Row(
          children: [
            Text(
              label,
              style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w500, color: Pd.ink),
            ),
            const SizedBox(width: 4),
            Icon(
              expanded ? Icons.expand_more : Icons.chevron_right,
              size: 16,
              color: Pd.faint,
            ),
          ],
        ),
      ),
    );
  }
}

class _TaskCard extends StatelessWidget {
  const _TaskCard({required this.task, required this.onTap, required this.onStart});

  final Task task;
  final VoidCallback onTap;
  final VoidCallback onStart;

  @override
  Widget build(BuildContext context) {
    final reason = task.blockReason?.trim() ?? '';
    final blocked = task.status == TaskStatus.blocked && reason.isNotEmpty;
    return Material(
      color: Pd.surface,
      clipBehavior: Clip.antiAlias,
      borderRadius: BorderRadius.circular(Pd.radiusCard),
      child: InkWell(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.fromLTRB(12, 12, 10, 12),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(Pd.radiusCard),
            border: Border.all(color: Pd.hairline),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _StatusBadge(status: task.status),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      task.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500, height: 1.3),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      blocked
                          ? 'Needs input · ${_tools(task)} · ${_age(task.updatedAt)}'
                          : '${task.status.label} · ${_tools(task)} · ${_age(task.updatedAt)}',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: blocked ? Pd.stuckAmber : Pd.muted,
                      ),
                    ),
                    if (blocked) ...[
                      const SizedBox(height: 2),
                      Text(
                        reason,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 11.5, height: 1.35, color: Pd.stuckAmber),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 8),
              _Trailing(task: task, onStart: onStart),
            ],
          ),
        ),
      ),
    );
  }

  static String _tools(Task task) =>
      task.tools.length == 1 ? '1 tool' : '${task.tools.length} tools';
}

class _StatusBadge extends StatelessWidget {
  const _StatusBadge({required this.status});

  final TaskStatus status;

  @override
  Widget build(BuildContext context) {
    final (background, foreground) = switch (status) {
      TaskStatus.todo => (Pd.accentSoft, Pd.accentInk),
      TaskStatus.running => (Pd.liveSoft, Pd.liveGreen),
      TaskStatus.done => (Pd.liveSoft, Pd.liveGreen),
      TaskStatus.blocked => (Pd.sand, Pd.stuckAmber),
      TaskStatus.failed => (Pd.sand, Pd.muted),
    };
    return Container(
      width: 30,
      height: 30,
      decoration: BoxDecoration(color: background, shape: BoxShape.circle),
      child: Center(
        child: switch (status) {
          TaskStatus.todo => Icon(Icons.lightbulb_outline, size: 17, color: foreground),
          TaskStatus.running => Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(color: foreground, shape: BoxShape.circle),
          ),
          TaskStatus.done => Icon(Icons.check, size: 17, color: foreground),
          TaskStatus.blocked => Icon(Icons.error_outline, size: 17, color: foreground),
          TaskStatus.failed => Icon(Icons.priority_high, size: 17, color: foreground),
        },
      ),
    );
  }
}

class _Trailing extends StatelessWidget {
  const _Trailing({required this.task, required this.onStart});

  final Task task;
  final VoidCallback onStart;

  @override
  Widget build(BuildContext context) {
    if (task.status == TaskStatus.todo) {
      return FilledButton(
        onPressed: onStart,
        style: FilledButton.styleFrom(
          backgroundColor: Pd.accent,
          foregroundColor: Colors.white,
          minimumSize: const Size(0, 30),
          padding: const EdgeInsets.symmetric(horizontal: 14),
          textStyle: const TextStyle(fontSize: 12, fontWeight: FontWeight.w500),
          shape: const StadiumBorder(),
        ),
        child: const Text('Start'),
      );
    }
    if (task.status == TaskStatus.running) {
      return Padding(
        padding: const EdgeInsets.only(top: 1, right: 2),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 6,
              height: 6,
              decoration: const BoxDecoration(color: Pd.liveGreen, shape: BoxShape.circle),
            ),
            const SizedBox(width: 6),
            Text(
              _age(task.updatedAt),
              style: const TextStyle(fontSize: 11.5, color: Pd.liveGreen),
            ),
          ],
        ),
      );
    }
    return const Padding(
      padding: EdgeInsets.only(top: 5),
      child: Icon(Icons.chevron_right, size: 18, color: Pd.faint),
    );
  }
}
class _TaskSheet extends StatelessWidget {
  const _TaskSheet({required this.task, required this.onStart, required this.onReview});

  final Task task;
  final VoidCallback onStart;
  final VoidCallback onReview;

  @override
  Widget build(BuildContext context) {
    final result = task.result?.trim() ?? '';
    final reason = task.blockReason?.trim() ?? '';
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 18, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(task.title,
                style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w500)),
            const SizedBox(height: 4),
            Text('${task.status.label} · ${_age(task.updatedAt)}',
                style: const TextStyle(fontSize: 11.5, color: Pd.muted)),
            if (task.goal.isNotEmpty) ...[
              const SizedBox(height: 16),
              const _Label('GOAL'),
              const SizedBox(height: 6),
              Text(task.goal,
                  style: const TextStyle(fontSize: 13, height: 1.45, color: Pd.ink)),
            ],
            if (task.tools.isNotEmpty) ...[
              const SizedBox(height: 16),
              const _Label('TOOLS'),
              const SizedBox(height: 6),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  for (final tool in task.tools)
                    Chip(
                      label: Text(tool, style: const TextStyle(fontSize: 11.5)),
                      backgroundColor: Pd.surface,
                      side: const BorderSide(color: Pd.hairline),
                      visualDensity: VisualDensity.compact,
                    ),
                ],
              ),
            ],
            if (result.isNotEmpty) ...[
              const SizedBox(height: 16),
              const _Label('RESULT'),
              const SizedBox(height: 6),
              Text(result,
                  style: const TextStyle(fontSize: 13, height: 1.45, color: Pd.ink)),
            ],
            if (reason.isNotEmpty) ...[
              const SizedBox(height: 16),
              const _Label('BLOCKED'),
              const SizedBox(height: 6),
              Text(reason,
                  style: const TextStyle(fontSize: 13, height: 1.45, color: Pd.stuckAmber)),
            ],
            const SizedBox(height: 20),
            Row(
              children: [
                if (task.status == TaskStatus.todo)
                  FilledButton(
                    style: FilledButton.styleFrom(backgroundColor: Pd.accent),
                    onPressed: onStart,
                    child: const Text('Start'),
                  ),
                const Spacer(),
                TextButton(
                  onPressed: onReview,
                  child: const Text(
                    'Ask Chief to review',
                    style: TextStyle(fontSize: 12.5, color: Pd.accentInk),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _Label extends StatelessWidget {
  const _Label(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Text(
    text,
    style: const TextStyle(
      fontSize: 9.5,
      letterSpacing: 0.9,
      color: Pd.muted,
      fontWeight: FontWeight.w500,
    ),
  );
}

/// "just now", "12m ago", "3h ago", "2d ago" is enough for a list this short.
String _age(DateTime at) {
  final elapsed = DateTime.now().difference(at);
  if (elapsed.inMinutes < 1) return 'just now';
  if (elapsed.inMinutes < 60) return '${elapsed.inMinutes}m ago';
  if (elapsed.inHours < 24) return '${elapsed.inHours}h ago';
  return '${elapsed.inDays}d ago';
}