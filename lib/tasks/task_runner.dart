import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../agent/agent_harness.dart';
import '../agent/harness_factory.dart';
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
class TaskRunner {
  TaskRunner({
    required this.settings,
    this.memory,
    this.skills,
    this.harnessOverride,
  });

  final AppSettings settings;
  final MemoryStore? memory;
  final SkillStore? skills;

  /// Injected by tests, which run a fake instead of Pi.
  final AgentHarness Function()? harnessOverride;

  AgentHarness? _harness;

  /// The id the subagent's complete_task and block_task report on. Written for
  /// the duration of the run so the extension never guesses which task it is.
  File get _current =>
      File('${settings.dataDir.path}/workspace/.pocket/task-current');

  /// `running` means the turn ended and the controller still has to drain the
  /// subagent's command; `failed` means it could not run or errored.
  Future<TaskStatus> run(Task task) async {
    try {
      _current.parent.createSync(recursive: true);
      _current.writeAsStringSync(task.id);
    } catch (e) {
      debugPrint('tasks: could not mark the current task: $e');
      return TaskStatus.failed;
    }
    AgentHarness? harness;
    try {
      final override = harnessOverride;
      if (override != null) {
        harness = override();
      } else {
        final choice = await buildHarness(
          settings,
          memory: memory,
          skills: skills,
          readOnly: true,
          sessionId: 'task-${task.id}',
          onlyTools: task.tools,
          extraTools: const ['complete_task', 'block_task'],
          model: taskModelFor(task, settings),
          origin: 'task:${task.id}',
        );
        if (!choice.real) {
          await choice.harness.dispose();
          return TaskStatus.failed;
        }
        harness = choice.harness;
      }
      _harness = harness;
      await harness
          .send(buildTaskPrompt(task))
          .forEach((event) {})
          .timeout(const Duration(minutes: 10));
      return TaskStatus.running;
    } on TimeoutException {
      return TaskStatus.failed;
    } catch (e) {
      debugPrint('tasks: $e');
      return TaskStatus.failed;
    } finally {
      _harness = null;
      await harness?.dispose();
      try {
        if (_current.existsSync()) _current.deleteSync();
      } catch (e) {
        debugPrint('tasks: could not clear the current task: $e');
      }
    }
  }

  /// The user started a turn or the app is leaving; the subagent stops rather
  /// than finishing against a session nobody is watching.
  Future<void> cancel() async {
    final harness = _harness;
    _harness = null;
    await harness?.dispose();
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
