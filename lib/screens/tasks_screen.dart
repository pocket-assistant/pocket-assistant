import 'dart:async';

import 'package:flutter/material.dart';

import '../tasks/task.dart';
import '../tasks/task_controller.dart';
import '../theme/tokens.dart';
import '../widgets/empty_state.dart';
import '../widgets/menu_button.dart';

/// Tasks is shared: the agent files work here, a subagent does it, the user
/// reads the result. Read-only in this release; nothing here can run a shell.
class TasksScreen extends StatelessWidget {
  const TasksScreen({required this.controller, required this.onAsk, super.key});

  final TaskController controller;

  /// Opens Chat with a review prompt for one task.
  final ValueChanged<String> onAsk;

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      bottom: false,
      child: Column(
        children: [
          const ScreenMenu(),
          Expanded(
            child: AnimatedBuilder(
              animation: controller,
              builder: (context, _) {
                final tasks = controller.store.list;
                if (tasks.isEmpty) {
                  return const Padding(
                    padding: EdgeInsets.fromLTRB(16, 24, 16, 24),
                    child: EmptyState(
                      icon: Icons.checklist_outlined,
                      title: 'No tasks yet',
                      body: 'Chief files work here as it finds it. Nothing lands on this list without you seeing it.',
                    ),
                  );
                }
                final todo = _withStatus(tasks, TaskStatus.todo);
                final running = _withStatus(tasks, TaskStatus.running);
                final finished = tasks
                    .where((task) =>
                        task.status == TaskStatus.done ||
                        task.status == TaskStatus.blocked ||
                        task.status == TaskStatus.failed)
                    .toList(growable: false);
                return ListView(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                  children: [
                    if (todo.isNotEmpty) ...[
                      _Section('TODO · ${todo.length}'),
                      _Rows(tasks: todo, onTap: (task) => _open(context, task)),
                      const SizedBox(height: 18),
                    ],
                    if (running.isNotEmpty) ...[
                      _Section('RUNNING · ${running.length}'),
                      _Rows(tasks: running, onTap: (task) => _open(context, task)),
                      const SizedBox(height: 18),
                    ],
                    if (finished.isNotEmpty) ...[
                      _Section('FINISHED · ${finished.length}'),
                      _Rows(tasks: finished, onTap: (task) => _open(context, task)),
                    ],
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  static List<Task> _withStatus(List<Task> tasks, TaskStatus status) =>
      tasks.where((task) => task.status == status).toList(growable: false);

  Future<void> _open(BuildContext context, Task task) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Pd.canvas,
      builder: (sheet) => _TaskSheet(
        task: task,
        onStart: () {
          Navigator.of(sheet).pop();
          unawaited(controller.start(task.id));
        },
        onReview: () {
          Navigator.of(sheet).pop();
          onAsk('Review task ${task.id}');
        },
      ),
    );
  }
}

class _Section extends StatelessWidget {
  const _Section(this.label);

  final String label;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(left: 4, bottom: 8),
    child: Text(
      label,
      style: const TextStyle(
        fontSize: 9.5,
        letterSpacing: 0.9,
        color: Pd.muted,
        fontWeight: FontWeight.w500,
      ),
    ),
  );
}

class _Rows extends StatelessWidget {
  const _Rows({required this.tasks, required this.onTap});

  final List<Task> tasks;
  final ValueChanged<Task> onTap;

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
          for (var i = 0; i < tasks.length; i++) ...[
            if (i > 0) const Divider(height: 1, indent: 14, endIndent: 14, color: Pd.hairline),
            InkWell(
              onTap: () => onTap(tasks[i]),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(14, 11, 10, 11),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            tasks[i].title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 13.5),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            '${tasks[i].status.label} · ${_toolCount(tasks[i])} · ${_age(tasks[i].updatedAt)}',
                            style: const TextStyle(fontSize: 11, color: Pd.muted),
                          ),
                        ],
                      ),
                    ),
                    const Icon(Icons.chevron_right, size: 18, color: Pd.faint),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  static String _toolCount(Task task) =>
      task.tools.length == 1 ? '1 tool' : '${task.tools.length} tools';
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