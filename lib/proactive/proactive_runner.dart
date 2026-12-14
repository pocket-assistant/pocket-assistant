import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../agent/agent_harness.dart';
import '../agent/harness_factory.dart';
import '../agent/worker_pool.dart';
import '../approvals/approval_gate.dart';
import '../memory/memory_store.dart';
import '../settings/app_settings.dart';
import '../skills/skill_store.dart';
import 'day_context.dart';

/// The session a proactive run resumes. It is separate from Chat on purpose:
/// the run must not inherit a half-finished conversation, and its turn must not
/// land in the transcript unless it calls `post_to_chat`.
const proactiveSessionId = 'pocket-proactive';

/// One proactive turn in its own session. It shares memory, skills and the MCP
/// file with Chat, so it knows what was remembered; it does not see the Chat
/// transcript. The tool allowlist is read-only: no shell, no edits.
class ProactiveRunner {
  ProactiveRunner({
    required this.settings,
    this.memory,
    this.skills,
    this.workers,
    this.gate,
  });

  final AppSettings settings;
  final MemoryStore? memory;
  final SkillStore? skills;
  final ApprovalGate? gate;

  /// The app's read-only pool. Null cold-starts one Pi for the run.
  final WorkerPool? workers;

  AgentHarness? _harness;
  WorkerLease? _lease;
  bool _cancelled = false;

  /// Returns `updated`, `nothing`, `failed` or `unavailable`.
  Future<String> run(DayContext context) async {
    _cancelled = false;
    final pool = workers;
    if (pool != null) return _runWarm(pool, context);

    HarnessChoice choice;
    try {
      choice = await buildHarness(
        settings,
        memory: memory,
        skills: skills,
        sessionId: proactiveSessionId,
        readOnly: true,
        allowTasks: true,
        gate: gate,
        origin: 'proactive',
      );
    } catch (_) {
      return 'failed';
    }
    if (!choice.real) {
      await choice.harness.dispose();
      return 'unavailable';
    }
    final harness = choice.harness;
    _harness = harness;
    var failed = false;
    try {
      await harness
          .send(buildProactivePrompt(context))
          .forEach((event) {
            if (event is AgentFailed) failed = true;
          })
          .timeout(const Duration(minutes: 2));
    } on TimeoutException {
      failed = true;
    } catch (_) {
      failed = true;
    } finally {
      _harness = null;
      await harness.dispose();
    }
    return failed ? 'failed' : 'ran';
  }

  Future<String> _runWarm(WorkerPool pool, DayContext context) async {
    final lease = await pool.acquire();
    if (lease == null) return 'unavailable';
    // The user started a turn while this run was queued behind the pool.
    if (_cancelled) {
      await lease.release();
      return 'failed';
    }
    _lease = lease;
    var failed = false;
    try {
      await lease.worker
          .run(buildProactivePrompt(context), origin: 'proactive')
          .forEach((event) {
            if (event is AgentFailed) failed = true;
          })
          .timeout(const Duration(minutes: 2));
    } on TimeoutException {
      // The cancelled stream does not stop Pi; kill the stale turn before the
      // worker goes back to the pool.
      await lease.worker.abort();
      failed = true;
    } catch (_) {
      failed = true;
    } finally {
      _lease = null;
      await lease.release();
    }
    return failed ? 'failed' : 'ran';
  }

  /// The user started a turn. Stop the run rather than queue behind it; the
  /// worker returns to the pool on the next run.
  Future<void> cancel() async {
    _cancelled = true;
    final harness = _harness;
    final lease = _lease;
    _harness = null;
    _lease = null;
    // The run's own finally releases the worker once the killed process's
    // stream ends; releasing here would hand it out mid-abort.
    await lease?.worker.abort();
    await harness?.dispose();
  }
}

/// Serializes the file's read-and-delete: two warm workers can finish at once,
/// and a concurrent drain would delete a line the other never read.
Future<void> _chatPostDrain = Future.value();

/// Messages a proactive turn chose to post, drained after the run. The friend
/// appends to the file; the app owns the transcript.
Future<List<String>> drainChatPosts(Directory dataDir) {
  final next = _chatPostDrain.then((_) => _drainChatPosts(dataDir));
  _chatPostDrain = next.then((_) {}, onError: (Object _) {});
  return next;
}

Future<List<String>> _drainChatPosts(Directory dataDir) async {
  final file = File('${dataDir.path}/workspace/.pocket/chat-post.jsonl');
  if (!file.existsSync()) return const [];
  final texts = <String>[];
  try {
    for (final line in await file.readAsLines()) {
      if (line.trim().isEmpty) continue;
      try {
        final decoded = jsonDecode(line);
        if (decoded is Map && decoded['text'] is String) {
          final text = (decoded['text'] as String).trim();
          if (text.isNotEmpty) texts.add(text);
        }
      } catch (_) {
        // One malformed line costs one post, not the batch.
      }
    }
    await file.delete();
  } catch (e) {
    debugPrint('proactive: could not read chat posts: $e');
  }
  return texts;
}
