import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../agent/agent_harness.dart';
import '../agent/harness_factory.dart';
import '../agent/worker_pool.dart';
import '../approvals/approval_controller.dart';
import '../approvals/approval_gate.dart';
import '../memory/memory_store.dart';
import '../proactive/proactive_runner.dart';
import '../settings/app_settings.dart';
import '../skills/skill_store.dart';
import 'task.dart';
import 'task_planner.dart';
import 'task_runner.dart';
import 'task_store.dart';

/// Drives the task list: drains what the agent filed, runs subagents up to the
/// pool size, queues the rest, and reviews finished tasks while other tasks run.
/// Chat is not part of this queue; it has its own single turn.
class TaskController extends ChangeNotifier {
  TaskController({
    required this.settings,
    this.memory,
    this.skills,
    TaskStore? store,
    TaskRunner? runner,
    TaskPlanner? planner,
    this.workers,
    this.strictTaskTools = false,
    this.onPost,
    this.approvals,
    this.gate,
    this.devtools = false,
    this.devtoolsWrites = false,
  }) : store = store ?? TaskStore(dataDir: settings.dataDir),
       _runner =
           runner ??
           TaskRunner(
             settings: settings,
             memory: memory,
             skills: skills,
             workers: workers,
             strictTaskTools: strictTaskTools,
             approvals: approvals,
             gate: gate,
             devtools: devtools,
             devtoolsWrites: devtoolsWrites,
           ),
       _planner = planner ?? DeviceTaskPlanner(settings) {
    this.store.addListener(notifyListeners);
    approvals?.addListener(_syncWaiting);
  }

  final AppSettings settings;
  final MemoryStore? memory;
  final SkillStore? skills;
  final TaskStore store;
  final TaskRunner _runner;
  final TaskPlanner _planner;
  final ApprovalController? approvals;
  final ApprovalGate? gate;
  final bool devtools;
  final bool devtoolsWrites;

  /// The shared read-only pool. Without one, tasks run one at a time.
  final WorkerPool? workers;

  /// Honour the Review model's narrower tool list by cold-starting. Off by
  /// default; see [TaskRunner.strictTaskTools].
  final bool strictTaskTools;

  int get _capacity => workers?.capacity ?? 1;

  /// A message the review chose to post. Nothing is posted automatically.
  final void Function(String text)? onPost;

  Future<void>? _pumpTask;
  Completer<void>? _wake;
  bool _again = false;
  final Set<String> _running = {};
  final Set<String> _reviewing = {};
  bool _syncingWaiting = false;
  String? _preferred;

  File get _commands =>
      File('${settings.dataDir.path}/workspace/.pocket/task-commands.jsonl');

  Future<void> load() async {
    await store.load();
    // An approval only lives in this process: a task still waiting after an
    // app restart can never resume, so it fails instead of hanging open.
    final now = DateTime.now();
    for (final task in store.list) {
      if (task.status != TaskStatus.waiting) continue;
      task.status = TaskStatus.failed;
      task.blockReason = 'approval lost';
      task.updatedAt = now;
      store.upsert(task);
    }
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
          if (decoded is Map && _apply(Map<String, Object?>.from(decoded))) {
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
    if (op is! String) return false;
    final now = DateTime.now();
    // A clear names the ids the guest chose. The app still decides: an open
    // task in that list stays, so a stale or hostile command cannot wipe work
    // that is still queued or running.
    if (op == 'clear') {
      final ids = _strings(command['ids'])
          .where((id) => store.byId(id)?.status.isFinished ?? false)
          .toList(growable: false);
      if (ids.isEmpty) return false;
      store.removeAll(ids);
      return true;
    }
    final id = command['id'];
    if (id is! String || id.isEmpty) return false;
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
    } else if (op == 'cancel') {
      return _stop(task);
    } else if (op == 'delete') {
      if (task.status == TaskStatus.running ||
          task.status == TaskStatus.waiting) {
        return false;
      }
      store.removeAll([id]);
      return true;
    } else if (op == 'retask') {
      // A retask is a fresh task with a new id, not a reset: the old result
      // stays as history and the create path runs again unchanged.
      final newId = command['newId'];
      if (newId is! String || newId.isEmpty || store.byId(newId) != null) {
        return false;
      }
      if (!task.status.isFinished) return false;
      final goal = _text(command['goal']) ?? task.goal;
      if (goal.isEmpty) return false;
      final tools = _strings(command['tools']);
      store.upsert(
        Task(
          id: newId,
          title: task.title,
          goal: goal,
          tools: tools.isEmpty ? task.tools : tools,
          skills: task.skills,
          model: _text(command['model']) ?? task.model,
          createdAt: now,
          updatedAt: now,
        ),
      );
      return true;
    } else {
      return false;
    }
    task.updatedAt = now;
    store.upsert(task);
    return true;
  }

  /// Stops one open task where it stands. A running turn is aborted in the
  /// background; the drain is synchronous and the store write is what matters.
  bool _stop(Task task) {
    if (task.status != TaskStatus.todo &&
        task.status != TaskStatus.running &&
        task.status != TaskStatus.waiting) {
      return false;
    }
    if (_preferred == task.id) _preferred = null;
    if (task.status == TaskStatus.running ||
        task.status == TaskStatus.waiting) {
      unawaited(_runner.cancel(task.id));
    }
    task.status = TaskStatus.blocked;
    task.blockReason = 'stopped';
    task.updatedAt = DateTime.now();
    store.upsert(task);
    // After the blocked write, so the approval listener cannot flip it back.
    approvals?.cancelForTask(task.id);
    return true;
  }

  /// Keeps task rows in step with the approval queue: a card parks its task as
  /// waiting, and the decision or cancellation resumes it while the run lives.
  void _syncWaiting() {
    if (_syncingWaiting) return;
    final queue = approvals;
    if (queue == null) return;
    _syncingWaiting = true;
    try {
      final now = DateTime.now();
      for (final task in store.list) {
        final pending = queue.hasPendingForTask(task.id);
        if (pending && task.status == TaskStatus.running) {
          task.status = TaskStatus.waiting;
          task.updatedAt = now;
          store.upsert(task);
        } else if (!pending &&
            task.status == TaskStatus.waiting &&
            _running.contains(task.id)) {
          task.status = TaskStatus.running;
          task.updatedAt = now;
          store.upsert(task);
        }
      }
    } finally {
      _syncingWaiting = false;
    }
  }

  /// Removes every finished task a filter matches and says what it left alone.
  /// Open tasks (todo, running, waiting) are never removed: they are counted
  /// in [skipped]. The Tasks screen calls this with no filter; the agent's
  /// clear_tasks names the ids it read, and the drain applies the same rule.
  ({int removed, int skipped}) clearTasks({
    TaskStatus? status,
    int olderThanDays = 0,
  }) {
    final cutoff = olderThanDays > 0
        ? DateTime.now().subtract(Duration(days: olderThanDays))
        : null;
    final ids = <String>[];
    var skipped = 0;
    for (final task in store.list) {
      if (status != null && task.status != status) continue;
      if (cutoff != null && task.updatedAt.isAfter(cutoff)) continue;
      if (task.status.isFinished) {
        ids.add(task.id);
      } else {
        skipped++;
      }
    }
    store.removeAll(ids);
    return (removed: ids.length, skipped: skipped);
  }

  /// Removes one task. A running or waiting task is refused; stop it first so
  /// a subagent is not left working on a task nobody can see.
  bool deleteTask(String id) {
    final task = store.byId(id);
    if (task == null ||
        task.status == TaskStatus.running ||
        task.status == TaskStatus.waiting) {
      return false;
    }
    store.removeAll([id]);
    return true;
  }

  /// Stops one queued or running task, the same way [cancel] stops all of them.
  Future<bool> cancelTask(String id) async {
    final task = store.byId(id);
    if (task == null) return false;
    return _stop(task);
  }

  /// Fill every free worker with work: a finished task's review first, then the
  /// oldest todos, and keep going as runs finish. The app calls this on resume,
  /// after a Chat turn, and while Tasks is open; it returns when this wave of
  /// work is done.
  Future<void> pump() {
    final running = _pumpTask;
    if (running != null) {
      _again = true;
      // Wake the round so a free worker is used now, not when the slowest
      // current run happens to finish.
      final wake = _wake;
      if (wake != null && !wake.isCompleted) wake.complete();
      return running;
    }
    final task = _pumpLoop();
    _pumpTask = task;
    return task;
  }

  /// The user pressed Start on a todo task. With a free worker it starts now;
  /// otherwise it is queued for the pump that finishes the current runs.
  Future<void> start(String id) async {
    final task = store.byId(id);
    if (task == null || task.status != TaskStatus.todo) return;
    if (_running.length < _capacity) {
      await _run(task);
      unawaited(pump());
      return;
    }
    _preferred = id;
    unawaited(pump());
  }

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

  Future<void> _pumpLoop() async {
    try {
      do {
        _again = false;
        await drain();
        await _planUnplanned();
        final pending = <Future<void>>[..._startReviews(), ..._startRuns()];
        // Await one run at a time, then refill the freed worker. Waiting for
        // all of them would keep a review behind the slowest task.
        while (pending.isNotEmpty) {
          final wake = Completer<void>();
          _wake = wake;
          final done = await Future.any<Object?>([
            ...pending.map(
              (future) =>
                  future.then<Object?>((_) => _FinishedRun(future)),
            ),
            wake.future.then<Object?>((_) => null),
          ]);
          _wake = null;
          // A wake is not a finished run; a real one is removed before refill.
          if (done is _FinishedRun) pending.remove(done.future);
          pending.addAll(_startReviews());
          pending.addAll(_startRuns());
        }
      } while (_again);
    } catch (e) {
      // A scheduler round must not take the app down; the next tick retries.
      debugPrint('tasks: pump: $e');
    } finally {
      _wake = null;
      _pumpTask = null;
    }
  }

  /// Starts a review for every finished task that has one waiting and a free
  /// worker. Reviews come first: a task that just finished is worth delivering
  /// while another task still runs.
  List<Future<void>> _startReviews() {
    final started = <Future<void>>[];
    final free = _capacity - _running.length - _reviewing.length;
    if (free <= 0) return started;
    for (final task in _unreviewed()) {
      if (started.length >= free) break;
      started.add(_review(task));
    }
    return started;
  }

  List<Future<void>> _startRuns() {
    final started = <Future<void>>[];
    final free = _capacity - _running.length - _reviewing.length;
    if (free <= 0) return started;
    final wanted = _preferred;
    _preferred = null;
    final preferred = wanted == null ? null : store.byId(wanted);
    if (preferred != null && preferred.status == TaskStatus.todo) {
      started.add(_run(preferred));
    }
    for (final task in _runnable()) {
      if (started.length >= free) break;
      if (_running.contains(task.id)) continue;
      started.add(_run(task));
    }
    return started;
  }

  Future<void> _run(Task task) async {
    if (!_running.add(task.id)) return;
    try {
      // A task created by createFromUser or the agent is unplanned until now;
      // name it and choose its tools before the subagent starts.
      if (!task.planned) await _plan(task, reviewTools: true);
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
      _running.remove(task.id);
    }
  }

  /// Names every task the models have not seen yet, including old finished ones
  /// that predate the field. A task with no title hint stays as it is.
  Future<void> _planUnplanned() async {
    for (final task in store.list.reversed) {
      if (task.planned) continue;
      final runs =
          task.status == TaskStatus.todo || task.status == TaskStatus.running;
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
    // A slow plan may outlive a clear or a delete; do not put the task back.
    if (store.byId(task.id) != null) store.upsert(task);
  }

  /// A silent review in a fresh read-only session. It only reaches the
  /// transcript through post_to_chat, and it runs once per task.
  Future<void> _review(Task task) async {
    if (!_reviewing.add(task.id)) return;
    AgentHarness? harness;
    WorkerLease? lease;
    try {
      final pool = workers;
      if (pool != null) {
        lease = await pool.acquire();
        if (lease == null) return;
      } else {
        final choice = await buildHarness(
          settings,
          memory: memory,
          skills: skills,
          readOnly: true,
          gate: gate,
          sessionId: reviewSessionId,
          origin: 'review',
        );
        if (!choice.real) {
          await choice.harness.dispose();
          return;
        }
        harness = choice.harness;
      }
      final watch = Stopwatch()..start();
      try {
        final stream = lease != null
            ? lease.worker.run(buildReviewPrompt(task), origin: 'review')
            : harness!.send(buildReviewPrompt(task));
        await stream.forEach((event) {}).timeout(const Duration(minutes: 2));
      } on TimeoutException {
        // The review is best effort; kill the stale turn before reusing the
        // worker for something else.
        await lease?.worker.abort();
      } catch (e) {
        debugPrint('tasks: review: $e');
      } finally {
        watch.stop();
        debugPrint('tasks: review ${watch.elapsedMilliseconds}ms');
      }
      for (final text in await drainChatPosts(settings.dataDir)) {
        onPost?.call(text);
      }
    } catch (e) {
      debugPrint('tasks: review: $e');
    } finally {
      await lease?.release();
      await harness?.dispose();
      _reviewing.remove(task.id);
      task.reviewed = true;
      task.updatedAt = DateTime.now();
      // A review can outlive a clear or a delete; do not put the task back.
      if (store.byId(task.id) != null) store.upsert(task);
    }
  }

  /// Stop every running task. Their results are gone; the user asked for that.
  Future<void> cancel() async {
    final tasks = _running.map(store.byId).whereType<Task>().toList();
    await _runner.cancel();
    for (final task in tasks) {
      task.status = TaskStatus.blocked;
      task.blockReason = 'stopped';
      task.updatedAt = DateTime.now();
      store.upsert(task);
    }
    // After the blocked writes, so the approval listener cannot flip one back.
    for (final task in tasks) {
      approvals?.cancelForTask(task.id);
    }
  }

  /// Oldest first, so the queue drains in the order the user filed it.
  List<Task> _runnable() {
    // A waiting task is parked on the approval card; only todo or running work
    // can enter the runner.
    final tasks =
        store.list
            .where(
              (task) =>
                  task.status == TaskStatus.todo ||
                  task.status == TaskStatus.running,
            )
            .toList()
          ..sort((a, b) => a.createdAt.compareTo(b.createdAt));
    return tasks;
  }

  List<Task> _unreviewed() {
    final tasks = store.list.where((task) {
      if (task.reviewed) return false;
      // A review already in flight must not be scheduled again: `_review`
      // would return at once, `Future.any` would take that completed future,
      // and the refill would spin in microtasks until Android killed the app.
      if (_reviewing.contains(task.id)) return false;
      // A user task is not reviewed automatically; "Ask Chief to review" in
      // the sheet is the manual path.
      if (!task.notifyOnDone) return false;
      // Only finished work is reviewed; todo, running and waiting are open.
      return task.status.isFinished;
    }).toList()..sort((a, b) => a.createdAt.compareTo(b.createdAt));
    return tasks;
  }

  @override
  void dispose() {
    approvals?.removeListener(_syncWaiting);
    unawaited(_runner.cancel());
    store.removeListener(notifyListeners);
    super.dispose();
  }
}

/// Wraps a finished run so [Future.any] returns the run itself, not its value:
/// `then` flattens a future returned by its callback, so a bare future cannot
/// be used as the marker.
class _FinishedRun {
  const _FinishedRun(this.future);
  final Future<void> future;
}

/// The review turn's own session, separate from Chat: a review is app work,
/// not the user's conversation.
const reviewSessionId = 'pocket-review';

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
