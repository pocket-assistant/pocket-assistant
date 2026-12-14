import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../agent/agent_harness.dart';
import '../agent/harness_factory.dart';
import '../agent/pi_worker.dart';
import '../agent/worker_pool.dart';
import '../approvals/approval_controller.dart';
import '../approvals/approval_gate.dart';
import '../memory/memory_store.dart';
import '../settings/app_settings.dart';
import '../skills/skill_store.dart';
import 'task.dart';

/// Which model a task turn runs on: the task's own choice, else the Task model
/// from Settings, else null so the harness falls back to the Chat model.
String? taskModelFor(Task task, AppSettings settings) {
  if (task.model?.isNotEmpty ?? false) return task.model;
  return settings.taskModel.isEmpty ? null : settings.taskModel;
}

/// One task subagent turn. It runs in its own Pi session with no shell and no
/// edits: the subagent can read and report, not change the phone. Completion is
/// a command the controller applies; the turn itself only says it ended.
///
/// With a [workers] pool the run takes a warm read-only worker and starts a
/// fresh session in it; without one (tests, or no pool) it cold-starts Pi. The
/// task's planned tool list is advisory on a warm worker, which carries the full
/// read-only set; [strictTaskTools] cold-starts instead when the list is narrower.
class TaskRunner {
  TaskRunner({
    required this.settings,
    this.memory,
    this.skills,
    this.harnessOverride,
    this.workers,
    this.strictTaskTools = false,
    this.approvals,
    this.gate,
    this.devtools = false,
    this.devtoolsWrites = false,
    this.turnTimeout = const Duration(minutes: 10),
  });

  final AppSettings settings;
  final MemoryStore? memory;
  final SkillStore? skills;

  /// Pending approval cards, so a turn pauses its timeout while one is open.
  final ApprovalController? approvals;
  final ApprovalGate? gate;
  final bool devtools;
  final bool devtoolsWrites;

  /// How long a turn may run without a pending approval before it is aborted.
  final Duration turnTimeout;

  /// The app's read-only pool; null cold-starts every run.
  final WorkerPool? workers;

  /// Honour the Review model's narrower tool list at the cost of a cold start.
  /// Off by default: the warm worker's full read-only set covers the task.
  final bool strictTaskTools;

  /// Injected by tests, which run a fake instead of Pi.
  final AgentHarness Function()? harnessOverride;

  /// Keyed by task id, so one task can be stopped without touching another.
  final Map<String, AgentHarness> _active = {};
  final Map<String, AgentWorker> _warm = {};

  File get _current =>
      File('${settings.dataDir.path}/workspace/.pocket/task-current');

  /// `running` means the turn ended and the controller still has to drain the
  /// subagent's command; `failed` means it could not run or errored.
  Future<TaskStatus> run(Task task) async {
    final override = harnessOverride;
    final warm = override == null && _runsWarm(task);
    final lease = warm ? await workers!.acquire() : null;
    if (warm && lease == null) return TaskStatus.failed;
    // Each run names its own file so two warm workers, or a strict cold run
    // beside one, cannot overwrite which task complete_task reports on.
    final guestFile = lease == null && override == null
        ? 'task-${task.id}.current'
        : null;
    final file = lease != null
        ? File(lease.worker.taskFile)
        : guestFile != null
        ? File('${settings.dataDir.path}/workspace/.pocket/$guestFile')
        : _current;
    try {
      file.parent.createSync(recursive: true);
      file.writeAsStringSync(task.id);
    } catch (e) {
      debugPrint('tasks: could not mark the current task: $e');
      await lease?.release();
      return TaskStatus.failed;
    }
    AgentHarness? harness;
    try {
      if (override != null) {
        harness = override();
        _active[task.id] = harness;
        await _awaitTurn(harness.send(buildTaskPrompt(task)), task.id);
      } else if (lease != null) {
        final worker = lease.worker;
        _warm[task.id] = worker;
        await _awaitTurn(
          worker.run(buildTaskPrompt(task), origin: 'task:${task.id}'),
          task.id,
        );
      } else {
        final choice = await buildHarness(
          settings,
          memory: memory,
          skills: skills,
          readOnly: true,
          allowWrites: true,
          gate: gate,
          devtools: devtools,
          devtoolsWrites: devtoolsWrites,
          sessionId: 'task-${task.id}',
          onlyTools: task.tools,
          extraTools: const ['complete_task', 'block_task'],
          taskFile: guestFile,
          model: taskModelFor(task, settings),
          origin: 'task:${task.id}',
        );
        if (!choice.real) {
          await choice.harness.dispose();
          return TaskStatus.failed;
        }
        harness = choice.harness;
        _active[task.id] = harness;
        await _awaitTurn(harness.send(buildTaskPrompt(task)), task.id);
      }
      return TaskStatus.running;
    } on TimeoutException {
      // The stream is cancelled, but Pi keeps working. Kill the process so the
      // next run on this worker does not share it with a stale turn.
      await lease?.worker.abort();
      return TaskStatus.failed;
    } catch (e) {
      debugPrint('tasks: $e');
      return TaskStatus.failed;
    } finally {
      if (harness != null) _active.remove(task.id);
      if (lease != null) _warm.remove(task.id);
      await lease?.release();
      if (harness != null) await harness.dispose();
      try {
        if (file.existsSync()) file.deleteSync();
      } catch (e) {
        debugPrint('tasks: could not clear the current task: $e');
      }
      approvals?.cancelForTask(task.id);
    }
  }

  /// Waits for a turn to end, timing out after [turnTimeout] unless its task is
  /// parked on an approval: an approval has no deadline, so re-arm the timer.
  Future<void> _awaitTurn(Stream<AgentEvent> stream, String taskId) {
    final completer = Completer<void>();
    StreamSubscription<AgentEvent>? subscription;
    Timer? timer;

    void settle({Object? error, StackTrace? stackTrace}) {
      timer?.cancel();
      timer = null;
      if (completer.isCompleted) return;
      if (error == null) {
        completer.complete();
      } else {
        completer.completeError(error, stackTrace);
      }
    }

    void arm() {
      timer?.cancel();
      timer = Timer(turnTimeout, () {
        if (approvals?.hasPendingForTask(taskId) == true) {
          arm();
          return;
        }
        settle(error: TimeoutException('task turn timed out'));
        unawaited(subscription?.cancel());
      });
    }

    arm();
    subscription = stream.listen(
      (_) {},
      onError: (Object error, StackTrace stackTrace) {
        settle(error: error, stackTrace: stackTrace);
        unawaited(subscription?.cancel());
      },
      onDone: () => settle(),
      cancelOnError: true,
    );
    return completer.future;
  }

  bool _runsWarm(Task task) =>
      workers != null && !(strictTaskTools && _narrower(task));

  /// The Review model chose fewer tools than the warm set. A warm worker would
  /// ignore that; a cold start is the only way to honour it.
  bool _narrower(Task task) {
    if (task.tools.isEmpty) return false;
    final kept = task.tools.where(taskToolNames.contains).toSet();
    return kept.length < taskToolNames.length;
  }

  /// The user started a turn or the app is leaving; the subagent stops rather
  /// than finishing against a session nobody is watching. With [id], only that
  /// task's turn stops and every other run keeps going.
  Future<void> cancel([String? id]) async {
    final warm = [
      for (final entry in _warm.entries)
        if (id == null || entry.key == id) entry.value,
    ];
    final harnesses = [
      for (final entry in _active.entries)
        if (id == null || entry.key == id) entry.value,
    ];
    _warm.removeWhere((key, _) => id == null || key == id);
    _active.removeWhere((key, _) => id == null || key == id);
    for (final worker in warm) {
      await worker.abort();
    }
    for (final harness in harnesses) {
      await harness.dispose();
    }
  }
}

/// The whole brief. The subagent has no conversation and cannot ask, so the goal
/// is the only context it gets.
String buildTaskPrompt(Task task) =>
    'You are a task subagent for Pocket Assistant, in a session of your own. '
    'Task: ${task.title}. Goal: ${task.goal}. '
    'You do not see the chat history; this brief is all you have. If a detail you '
    'need (a name, a file, a time, an identifier) is missing, call '
    'block_task(reason) naming it instead of guessing. '
    'Work now with the tools you have. Do not ask the user a question. When done call '
    'complete_task(result). Your result reaches the user only when the app shows '
    'it; the text of this turn is not delivered.'
    // A user task already has the user's attention; a post would be noise.
    '${task.notifyOnDone ? '' : ' Do not call post_to_chat: the result is in the task list.'}';
