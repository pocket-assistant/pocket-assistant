import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../agent/agent_harness.dart';
import '../agent/harness_factory.dart';
import '../memory/memory_store.dart';
import '../settings/app_settings.dart';
import '../skills/skill_store.dart';
import 'day_context.dart';

/// One proactive turn inside the Chat session. It shares memory, skills, the
/// MCP file and the conversation with Chat, so it already knows what the user
/// told it; its messages stay out of the transcript unless it calls
/// `post_to_chat`. The tool allowlist is read-only: no shell, no edits.
class ProactiveRunner {
  ProactiveRunner({
    required this.settings,
    this.memory,
    this.skills,
  });

  final AppSettings settings;
  final MemoryStore? memory;
  final SkillStore? skills;

  AgentHarness? _harness;

  /// Returns `updated`, `nothing`, `failed` or `unavailable`.
  Future<String> run(DayContext context) async {
    HarnessChoice choice;
    try {
      choice = await buildHarness(
        settings,
        memory: memory,
        skills: skills,
        sessionId: 'pocket',
        readOnly: true,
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

  /// The user started a turn. A background process must not share the Chat
  /// session with a live one, so the run is stopped rather than queued.
  Future<void> cancel() async {
    final harness = _harness;
    _harness = null;
    await harness?.dispose();
  }
}

/// Messages a proactive turn chose to post, drained after the run. The friend
/// appends to the file; the app owns the transcript.
Future<List<String>> drainChatPosts(Directory dataDir) async {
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