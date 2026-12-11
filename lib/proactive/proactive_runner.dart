import 'dart:async';

import '../agent/agent_harness.dart';
import '../agent/harness_factory.dart';
import '../memory/memory_store.dart';
import '../settings/app_settings.dart';
import '../skills/skill_store.dart';
import 'day_context.dart';

/// One proactive turn in its own Pi session. It shares memory, skills and the
/// MCP file with Chat, but never writes into the user's transcript.
class ProactiveRunner {
  ProactiveRunner({
    required this.settings,
    this.memory,
    this.skills,
  });

  final AppSettings settings;
  final MemoryStore? memory;
  final SkillStore? skills;

  /// Returns `updated`, `nothing`, `failed` or `unavailable`.
  Future<String> run(DayContext context) async {
    HarnessChoice choice;
    try {
      choice = await buildHarness(
        settings,
        memory: memory,
        skills: skills,
        sessionId: 'pocket-proactive',
        restoreProviderConfig: true,
      );
    } catch (_) {
      return 'failed';
    }
    if (!choice.real) {
      await choice.harness.dispose();
      return 'unavailable';
    }
    var failed = false;
    try {
      await choice.harness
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
      await choice.harness.dispose();
    }
    return failed ? 'failed' : 'ran';
  }
}