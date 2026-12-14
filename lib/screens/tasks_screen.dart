import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../agent/harness_factory.dart';
import '../dictation/composer_recorder.dart';
import '../dictation/dictation_controller.dart';
import '../dictation/mic_control.dart';
import '../dictation/whisper_transcriber.dart';
import '../tasks/task.dart';
import '../tasks/task_controller.dart';
import '../theme/tokens.dart';
import '../widgets/empty_state.dart';
import '../widgets/menu_button.dart';
import '../widgets/update_banner.dart';

/// Tasks is shared: the agent files work here, the user can add one from the
/// composer, a subagent does it, and the user reads the result. Read-only in
/// this release; nothing here can run a shell.
class TasksScreen extends StatefulWidget {
  const TasksScreen({
    required this.controller,
    required this.onAsk,
    this.dictation,
    super.key,
  });

  final TaskController controller;

  /// Opens Chat with a review prompt for one task.
  final ValueChanged<String> onAsk;

  /// Injected by tests with a fake recorder and transcriber, so no test needs a
  /// microphone. The app builds the real one from the runtime layout.
  final Dictation? dictation;

  @override
  State<TasksScreen> createState() => _TasksScreenState();
}

class _TasksScreenState extends State<TasksScreen> {
  /// Sections the user folded away. A reading preference, so it lives here and
  /// not in the store.
  final _collapsed = <String>{};

  final TextEditingController _input = TextEditingController();
  final FocusNode _inputFocus = FocusNode();

  /// Null until the runtime layout resolves, or when this build has no
  /// microphone at all; the composer then has no mic button.
  DictationController? _dictation;

  @override
  void initState() {
    super.initState();
    _startDictation();
  }

  @override
  void dispose() {
    _dictation?.dispose();
    _input.dispose();
    _inputFocus.dispose();
    super.dispose();
  }

  void _startDictation() {
    final injected = widget.dictation;
    if (injected != null) {
      _dictation = _buildDictation(injected);
      return;
    }
    unawaited(_deviceDictation());
  }

  /// The real seam needs the runtime layout, which is a platform lookup. No
  /// whisper in the runtime means no mic here; text still files a task.
  Future<void> _deviceDictation() async {
    try {
      final layout = await currentRuntimeLayout();
      if (!mounted || !layout.hasWhisper) return;
      setState(() {
        _dictation = _buildDictation(
          Dictation(
            recorder: DeviceComposerRecorder(),
            transcriber: WhisperTranscriber(layout),
          ),
        );
      });
    } catch (e) {
      debugPrint('dictation: unavailable: $e');
    }
  }

  DictationController _buildDictation(Dictation dictation) =>
      DictationController(
        dictation: dictation,
        // Inside the workspace, because the guest transcribes it from there.
        directory:
            '${widget.controller.settings.dataDir.path}/workspace/.pocket/dictation',
        onTranscript: _insertTranscript,
        onNote: _note,
      );

  /// The transcript is inserted, never sent: it is text the user still edits.
  void _insertTranscript(String text) {
    if (!mounted) return;
    final existing = _input.text.trimRight();
    final joined = existing.isEmpty ? text : '$existing $text';
    _input.value = TextEditingValue(
      text: joined,
      selection: TextSelection.collapsed(offset: joined.length),
    );
    _inputFocus.requestFocus();
    setState(() {});
  }

  void _note(String message) {
    if (!mounted) return;
    ScaffoldMessenger.maybeOf(
      context,
    )?.showSnackBar(SnackBar(content: Text(message)));
  }

  /// Files and starts the task without waiting for the subagent: the card is in
  /// the list as soon as the store takes it.
  void _send() {
    final text = _input.text;
    if (text.trim().isEmpty) return;
    _input.clear();
    _inputFocus.requestFocus();
    unawaited(widget.controller.createFromUser(text));
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      const SnackBar(
        content: Text('Task filed'),
        duration: Duration(seconds: 2),
      ),
    );
  }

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
                    .where((task) => !task.status.isFinished)
                    .length;
                final finished = tasks.length - open;
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _PageHeader(
                      open: open,
                      finished: finished,
                      onClear: finished > 0 ? _clearFinished : null,
                    ),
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
                              onStop: (task) => unawaited(widget.controller.cancelTask(task.id)),
                            ),
                    ),
                  ],
                );
              },
            ),
          ),
          const ComposerUpdatePill(),
          // The body is already resized above the keyboard by the Scaffold;
          // this padding covers a host that does not do that.
          Padding(
            padding: EdgeInsets.only(
              bottom: MediaQuery.viewInsetsOf(context).bottom,
            ),
            child: _TaskComposer(
              controller: _input,
              focusNode: _inputFocus,
              dictation: _dictation,
              onSend: _send,
            ),
          ),
        ],
      ),
    );
  }

  /// The same housekeeping the agent has through clear_tasks, for a user with
  /// no agent: results are the bulk of the list, so they are what goes.
  Future<void> _clearFinished() async {
    final finished = widget.controller.store.list
        .where((task) => task.status.isFinished)
        .length;
    if (finished == 0) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        backgroundColor: Pd.surface,
        title: Text(
          finished == 1
              ? 'Clear 1 finished task?'
              : 'Clear $finished finished tasks?',
          style: const TextStyle(fontSize: 16),
        ),
        content: const Text(
          'Their results are removed from the list. A task that is still open stays.',
          style: TextStyle(fontSize: 12.5, height: 1.45, color: Pd.muted),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialog).pop(false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialog).pop(true),
            child: const Text('Clear', style: TextStyle(color: Pd.accentInk)),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final result = widget.controller.clearTasks();
    if (!mounted) return;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(
        content: Text(
          result.removed == 1
              ? 'Cleared 1 finished task'
              : 'Cleared ${result.removed} finished tasks',
        ),
        duration: const Duration(seconds: 2),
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
  const _PageHeader({
    required this.open,
    required this.finished,
    this.onClear,
  });

  final int open;
  final int finished;

  /// Null when there is nothing finished to clear, which hides the action.
  final VoidCallback? onClear;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 6, 16, 12),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Expanded(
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
        ),
        if (onClear != null)
          TextButton(
            key: const Key('tasks-clear-finished'),
            onPressed: onClear,
            style: TextButton.styleFrom(
              minimumSize: const Size(0, 28),
              padding: const EdgeInsets.symmetric(horizontal: 4),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: const Text(
              'Clear finished',
              style: TextStyle(fontSize: 12.5, color: Pd.accentInk),
            ),
          ),
      ],
    ),
  );
}

/// The quick-add composer. It files one task per send; the subagent starts on
/// its own and nothing here waits for it.
class _TaskComposer extends StatelessWidget {
  const _TaskComposer({
    required this.controller,
    required this.focusNode,
    required this.dictation,
    required this.onSend,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final DictationController? dictation;
  final VoidCallback onSend;

  @override
  Widget build(BuildContext context) {
    // The field is the only thing that decides whether Send is live, so watch
    // it directly instead of rebuilding the page for every keystroke.
    return ValueListenableBuilder<TextEditingValue>(
      valueListenable: controller,
      builder: (context, value, _) {
        final canSend = value.text.trim().isNotEmpty;
        return Container(
          margin: const EdgeInsets.fromLTRB(16, 4, 16, 8),
          padding: const EdgeInsets.fromLTRB(16, 4, 4, 4),
          decoration: BoxDecoration(
            color: Pd.surface,
            borderRadius: BorderRadius.circular(28),
            border: Border.all(color: Pd.hairline),
            boxShadow: const [
              BoxShadow(
                color: Color(0x1A1C1712),
                blurRadius: 5,
                offset: Offset(0, 2),
              ),
            ],
          ),
          child: Row(
            children: [
              Expanded(
                child: ConstrainedBox(
                  // Four lines is as tall as a quick add can spare; past that
                  // the field scrolls.
                  constraints: const BoxConstraints(maxHeight: 132),
                  child: TextField(
                    controller: controller,
                    focusNode: focusNode,
                    minLines: 1,
                    maxLines: 4,
                    textInputAction: TextInputAction.send,
                    onSubmitted: (_) => onSend(),
                    decoration: const InputDecoration(
                      isCollapsed: true,
                      border: InputBorder.none,
                      hintText: 'Add a task…',
                      hintStyle: TextStyle(fontSize: 14, color: Pd.muted),
                    ),
                    style: const TextStyle(
                      fontSize: 14,
                      height: 20 / 14,
                      color: Pd.ink,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              if (dictation != null)
                MicControl(
                  dictation: dictation!,
                  prefix: 'tasks',
                  // The idle mic gives way to text; a live take keeps its
                  // stop button either way.
                  idleHidden: value.text.trim().isNotEmpty,
                ),
              Semantics(
                button: true,
                label: 'File task',
                child: GestureDetector(
                  key: const Key('tasks-send'),
                  onTap: canSend ? onSend : null,
                  child: Container(
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(
                      color: canSend ? Pd.accent : Pd.hairline,
                      shape: BoxShape.circle,
                      boxShadow: const [
                        BoxShadow(
                          color: Color(0x291C1712),
                          blurRadius: 5,
                          offset: Offset(0, 2),
                        ),
                      ],
                    ),
                    child: SvgPicture.asset(
                      'assets/figma/send.svg',
                      width: 20,
                      height: 20,
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
class _TaskList extends StatelessWidget {
  const _TaskList({
    required this.tasks,
    required this.collapsed,
    required this.onToggle,
    required this.onTap,
    required this.onStart,
    required this.onStop,
  });

  final List<Task> tasks;
  final Set<String> collapsed;
  final ValueChanged<String> onToggle;
  final ValueChanged<Task> onTap;
  final ValueChanged<Task> onStart;
  final ValueChanged<Task> onStop;

  @override
  Widget build(BuildContext context) {
    final sections = <(String, List<Task>)>[
      ('To do', _withStatus(tasks, TaskStatus.todo)),
      ('Running', _withStatus(tasks, TaskStatus.running)),
      ('Waiting', _withStatus(tasks, TaskStatus.waiting)),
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
                    onStop: () => onStop(task),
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
  const _TaskCard({
    required this.task,
    required this.onTap,
    required this.onStart,
    required this.onStop,
  });

  final Task task;
  final VoidCallback onTap;
  final VoidCallback onStart;
  final VoidCallback onStop;

  @override
  Widget build(BuildContext context) {
    final reason = task.blockReason?.trim() ?? '';
    final blocked = task.status == TaskStatus.blocked && reason.isNotEmpty;
    final waiting = task.status == TaskStatus.waiting;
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
                          : waiting
                          ? 'Waiting for approval · ${_tools(task)} · ${_age(task.updatedAt)}'
                          : '${task.status.label} · ${_tools(task)} · ${_age(task.updatedAt)}',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: blocked || waiting ? Pd.stuckAmber : Pd.muted,
                      ),
                    ),
                    if (blocked || (waiting && reason.isNotEmpty)) ...[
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
              _Trailing(task: task, onStart: onStart, onStop: onStop),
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
      TaskStatus.waiting => (Pd.sand, Pd.stuckAmber),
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
          TaskStatus.waiting => Icon(Icons.hourglass_empty, size: 17, color: foreground),
          TaskStatus.done => Icon(Icons.check, size: 17, color: foreground),
          TaskStatus.blocked => Icon(Icons.error_outline, size: 17, color: foreground),
          TaskStatus.failed => Icon(Icons.priority_high, size: 17, color: foreground),
        },
      ),
    );
  }
}

class _Trailing extends StatelessWidget {
  const _Trailing({
    required this.task,
    required this.onStart,
    required this.onStop,
  });

  final Task task;
  final VoidCallback onStart;
  final VoidCallback onStop;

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
    if (task.status == TaskStatus.waiting) {
      return TextButton(
        key: Key('task-stop-${task.id}'),
        onPressed: onStop,
        style: TextButton.styleFrom(
          minimumSize: const Size(0, 30),
          padding: const EdgeInsets.symmetric(horizontal: 8),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          textStyle: const TextStyle(fontSize: 12, fontWeight: FontWeight.w500),
        ),
        child: const Text(
          'Stop',
          style: TextStyle(color: Pd.stuckAmber),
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