import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../agent/agent_harness.dart';
import '../agent/harness_factory.dart';
import '../memory/memory_store.dart';
import '../proactive/proactive_gate.dart';
import '../proactive/proactive_runner.dart';
import '../settings/app_settings.dart';
import '../skills/skill_store.dart';
import 'task.dart';
import 'task_planner.dart';
import 'task_runner.dart';
import 'task_store.dart';

/// Drives the task list: drains what the agent filed, runs one subagent at a
/// time, then reviews the result in the Chat session. One turn at a time, on the
/// same gate as the proactive run.
class TaskController extends ChangeNotifier {
  TaskController({
    required this.settings,
    this.memory,
    this.skills,
    TaskStore? store,
    TaskRunner? runner,
    TaskPlanner? planner,
    this.onPost,
    this.onSessionChanged,
  }) : store = store ?? TaskStore(dataDir: settings.dataDir),
       _runner =
           runner ??
           TaskRunner(settings: settings, memory: memory, skills: skills),
       _planner = planner ?? DeviceTaskPlanner(settings) {
    this.store.addListener(notifyListeners);
  }

  final AppSettings settings;
  final MemoryStore? memory;
  final SkillStore? skills;
  final TaskStore store;
  final TaskRunner _runner;
  final TaskPlanner _planner;

  /// A message the review chose to post. Nothing is posted automatically.
  final void Function(String text)? onPost;

  /// The review turn appended to the Chat session; Chat must recycle Pi.
  final void Function()? onSessionChanged;

  bool _pumping = false;
  Task? _running;

  File get _commands =>
      File('${settings.dataDir.path}/workspace/.pocket/task-commands.jsonl');

  Future<void> load() async {
    await store.load();
    notifyListeners();
  }

  /// Applies everything the guest filed since the last call. A malformed line
  /// costs one command, never the batch.
  Future<bool> drain() async {
    final file = _commands;
    // Claim the file before reading: a command appended between the read and
    // the delete is left for the next drain instead of being deleted unread.
    final claimed = File('${file.path}.drain');
    try {
      file.renameSync(claimed.path);
    } on FileSystemException {
      return false;
    }
    var changed = false;
    try {
      for (final line in claimed.readAsLinesSync()) {
        if (line.trim().isEmpty) continue;
        try {
          final decoded = jsonDecode(line);
          if (decoded is Map &&
              _apply(Map<String, Object?>.from(decoded))) {
            changed = true;
          }
        } catch (_) {
          // One malformed line costs one command, not the batch.
        }
      }
      claimed.deleteSync();
    } on FileSystemException catch (e) {
      debugPrint('tasks: could not drain commands: $e');
    }
    return changed;
  }

  bool _apply(Map<String, Object?> command) {
    final op = command['op'];
    final id = command['id'];
    if (op is! String || id is! String || id.isEmpty) return false;
    final now = DateTime.now();
    if (op == 'create') {
      final title = command['title'];
      if (title is! String || title.trim().isEmpty) return false;
      if (store.byId(id) != null) return false;
      store.upsert(
        Task(
          id: id,
          title: title.trim(),
          goal: _text(command['goal']) ?? '',
          tools: _strings(command['tools']),
          skills: _strings(command['skills']),
          model: _text(command['model']),
          createdAt: now,
          updatedAt: now,
        ),
      );
      return true;
    }
    final task = store.byId(id);
    if (task == null) return false;
    if (op == 'start') {
      task.status = TaskStatus.running;
    } else if (op == 'done') {
      task.status = TaskStatus.done;
      task.result = _text(command['result']);
      task.blockReason = null;
    } else if (op == 'blocked') {
      task.status = TaskStatus.blocked;
      task.blockReason = _text(command['reason']);
    } else {
      return false;
    }
    task.updatedAt = now;
    store.upsert(task);
    return true;
  }

  /// Run the next thing that needs doing: the oldest todo, then one review. The
  /// app calls this on resume, after a Chat turn, and while Tasks is open.
  Future<void> pump() => _pump();

  /// The user pressed Start on a todo task.
  Future<void> start(String id) => _pump(preferred: id);

  /// The user typed a task in Tasks. It is filed and started without the main
  /// agent, and its result stays in the list instead of being announced.
  Future<void> createFromUser(String text) async {
    final full = text.trim();
    if (full.isEmpty) return;
    final line = full.split('\n').first.trim();
    final now = DateTime.now();
    final task = Task(
      id: 'u-${now.millisecondsSinceEpoch}',
      title: line.length <= 80 ? line : '${line.substring(0, 80).trimRight()}…',
      // The whole text is the brief: nothing else reaches the subagent.
      goal: full,
      createdAt: now,
      updatedAt: now,
      notifyOnDone: false,
    );
    store.upsert(task);
    await start(task.id);
  }

  Future<void> _pump({String? preferred}) async {
    if (_pumping) return;
    _pumping = true;
    try {
      await drain();
      await _planUnplanned();
      final preferredTask = preferred == null ? null : store.byId(preferred);
      if (preferredTask != null) {
        if (preferredTask.status == TaskStatus.todo) await _run(preferredTask);
      } else {
        final next = _nextToRun();
        if (next != null) await _run(next);
      }
      await _reviewNext();
    } finally {
      _pumping = false;
    }
  }

  Future<void> _run(Task task) async {
    if (_running != null) return;
    // A task created by createFromUser or the agent is unplanned until now;
    // name it and choose its tools before the subagent starts.
    if (!task.planned) await _plan(task, reviewTools: true);
    if (!ProactiveGate.tryStartProactive()) return;
    _running = task;
    try {
      task.status = TaskStatus.running;
      task.updatedAt = DateTime.now();
      store.upsert(task);
      // The subagent files its done or blocked command from inside a turn that
      // can run for minutes, so keep reading while it works.
      final watch = Stopwatch()..start();
      final ticker = Timer.periodic(
        const Duration(seconds: 1),
        (_) => unawaited(drain()),
      );
      try {
        await _runner.run(task);
      } finally {
        ticker.cancel();
        watch.stop();
        debugPrint('tasks: run ${watch.elapsedMilliseconds}ms');
      }
      await drain();
      final current = store.byId(task.id) ?? task;
      // The subagent's own commands decide done and blocked. A turn that ended
      // without one — a timeout, a crash — would otherwise look live forever.
      if (current.status == TaskStatus.running) {
        current.status = TaskStatus.failed;
        current.updatedAt = DateTime.now();
        store.upsert(current);
      }
      // A user task has no review turn to carry a post; drop one if the
      // subagent wrote it anyway, or the next pump would deliver it.
      if (!current.notifyOnDone) await drainChatPosts(settings.dataDir);
    } catch (e) {
      debugPrint('tasks: $e');
    } finally {
      _running = null;
      ProactiveGate.endProactive();
    }
  }

  /// Names every task the models have not seen yet, including old finished ones
  /// that predate the field. A task with no title hint stays as it is.
  Future<void> _planUnplanned() async {
    for (final task in store.list.reversed) {
      if (task.planned) continue;
      final runs = task.status == TaskStatus.todo ||
          task.status == TaskStatus.running;
      await _plan(task, reviewTools: runs);
    }
  }

  /// One plan, applied once. A failed call keeps the hint title and the current
  /// tools, and the task still runs.
  Future<void> _plan(Task task, {required bool reviewTools}) async {
    var plan = const TaskPlan();
    try {
      plan = await _planner.plan(task, reviewTools: reviewTools);
    } catch (e) {
      debugPrint('tasks: plan: $e');
    }
    if (plan.title != null) task.title = plan.title!;
    if (plan.tools != null) task.tools = plan.tools!;
    task.planned = true;
    task.updatedAt = DateTime.now();
    store.upsert(task);
  }

  /// A silent turn in the Chat session. It only reaches the transcript through
  /// post_to_chat, and it runs once per task; a busy gate defers to the next pump.
  Future<void> _reviewNext() async {
    final task = _oldestUnreviewed();
    if (task == null) return;
    if (!ProactiveGate.tryStartProactive()) return;
    AgentHarness? harness;
    var ran = false;
    try {
      final choice = await buildHarness(
        settings,
        memory: memory,
        skills: skills,
        readOnly: true,
        sessionId: 'pocket',
        origin: 'review',
      );
      if (!choice.real) {
        await choice.harness.dispose();
        return;
      }
      harness = choice.harness;
      ran = true;
      try {
        final watch = Stopwatch()..start();
        try {
          await harness
              .send(buildReviewPrompt(task))
              .forEach((event) {})
              .timeout(const Duration(minutes: 2));
        } finally {
          watch.stop();
          debugPrint('tasks: review ${watch.elapsedMilliseconds}ms');
        }
      } on TimeoutException {
        // The review is best effort; the task is finished either way.
      } catch (e) {
        debugPrint('tasks: review: $e');
      }
      for (final text in await drainChatPosts(settings.dataDir)) {
        onPost?.call(text);
      }
    } catch (e) {
      debugPrint('tasks: review: $e');
    } finally {
      await harness?.dispose();
      task.reviewed = true;
      task.updatedAt = DateTime.now();
      store.upsert(task);
      ProactiveGate.endProactive();
      if (ran) onSessionChanged?.call();
    }
  }

  /// Stop the running task. Its result is gone; the user asked for that.
  Future<void> cancel() async {
    final task = _running;
    await _runner.cancel();
    if (task == null) return;
    task.status = TaskStatus.blocked;
    task.blockReason = 'stopped';
    task.updatedAt = DateTime.now();
    store.upsert(task);
  }

  /// The oldest task waiting for a subagent: a todo, or a running one whose
  /// start command arrived after the previous pump.
  Task? _nextToRun() {
    Task? oldest;
    for (final task in store.list) {
      if (task.status != TaskStatus.todo &&
          task.status != TaskStatus.running) {
        continue;
      }
      if (oldest == null || task.createdAt.isBefore(oldest.createdAt)) {
        oldest = task;
      }
    }
    return oldest;
  }

  Task? _oldestUnreviewed() {
    Task? oldest;
    for (final task in store.list) {
      if (task.reviewed) continue;
      // A user task is not reviewed automatically; "Ask Chief to review" in
      // the sheet is the manual path.
      if (!task.notifyOnDone) continue;
      if (task.status == TaskStatus.todo ||
          task.status == TaskStatus.running) {
        continue;
      }
      if (oldest == null || task.createdAt.isBefore(oldest.createdAt)) {
        oldest = task;
      }
    }
    return oldest;
  }

  @override
  void dispose() {
    unawaited(_runner.cancel());
    store.removeListener(notifyListeners);
    super.dispose();
  }
}

const _reviewClosing =
    'Check the work. If the user needs to know, call post_to_chat once; '
    'otherwise reply NOTHING.';

/// What the review turn sees: the brief and the outcome, never the subagent's
/// transcript.
String buildReviewPrompt(Task task) {
  final outcome = switch (task.status) {
    TaskStatus.done => 'Result: ${task.result ?? 'no result'}',
    TaskStatus.blocked => 'Blocked: ${task.blockReason ?? 'no reason given'}',
    _ => 'No result.',
  };
  return 'A task you filed has finished.\n'
      'Task: ${task.title}\n'
      'Goal: ${task.goal}\n'
      'Status: ${task.status.label}\n'
      '$outcome\n\n'
      '$_reviewClosing';
}

String? _text(Object? raw) {
  if (raw is! String) return null;
  final trimmed = raw.trim();
  return trimmed.isEmpty ? null : trimmed;
}

List<String> _strings(Object? raw) => raw is List
    ? raw
          .whereType<String>()
          .map((value) => value.trim())
          .where((value) => value.isNotEmpty)
          .toList(growable: false)
    : const [];