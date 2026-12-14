import 'agent_harness.dart';

/// A read-only Pi that stays warm between runs.
///
/// Task runs, task reviews and proactive runs share a small pool of these. Each
/// [run] starts a fresh session inside the same process, so one run never sees
/// another's context, and the process start, extensions and MCP setup are paid
/// once instead of per run.
abstract interface class AgentWorker {
  /// The host-side file the guest's `complete_task`/`block_task` read as the
  /// current task. Empty and cleared by the runner after a task.
  String get taskFile;

  /// Run one prompt in a fresh session. [origin] is the audit/perf label
  /// (`task:<id>`, `review`, `proactive`).
  Stream<AgentEvent> run(String text, {required String origin});

  /// Stop the in-flight turn. The process is replaced on the next run.
  Future<void> abort();

  Future<void> dispose();
}

class WarmPiWorker implements AgentWorker {
  WarmPiWorker(this._harness, {required this.taskFile});

  final AgentHarness _harness;

  @override
  final String taskFile;

  @override
  Stream<AgentEvent> run(String text, {required String origin}) {
    final harness = _harness;
    if (harness is RunOrigin) (harness as RunOrigin).origin = origin;
    return harness.send(text);
  }

  @override
  Future<void> abort() => _harness.restart();

  @override
  Future<void> dispose() => _harness.dispose();
}
