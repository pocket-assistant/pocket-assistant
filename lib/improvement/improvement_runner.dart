import 'dart:async';

import '../agent/agent_harness.dart';
import '../agent/harness_factory.dart';
import '../memory/memory_store.dart';
import '../settings/app_settings.dart';
import '../skills/skill_store.dart';

const improvementSessionId = 'pocket-improvement';
const improvementTimeout = Duration(minutes: 3);

/// The review model when configured, otherwise the Chat model.
String reviewModelOrChat(AppSettings settings) =>
    settings.reviewModel.isEmpty ? settings.model : settings.reviewModel;

/// One cold-start, read-only improvement turn in its own session. The guest
/// proposes changes through propose_improvement; the app owns every write.
class ImprovementRunner {
  ImprovementRunner({
    required this.settings,
    this.memory,
    this.skills,
    this.buildChoice,
  });

  final AppSettings settings;
  final MemoryStore? memory;
  final SkillStore? skills;

  /// Test seam: overrides the cold-start harness build.
  final Future<HarnessChoice> Function()? buildChoice;

  AgentHarness? _harness;
  bool _cancelled = false;

  /// Returns `ran`, `failed` or `unavailable`.
  Future<String> run(String prompt) async {
    _cancelled = false;
    HarnessChoice choice;
    try {
      choice = await (buildChoice?.call() ??
          buildHarness(
            settings,
            memory: memory,
            skills: skills,
            sessionId: improvementSessionId,
            readOnly: true,
            origin: 'improvement',
            extraTools: const ['propose_improvement'],
            model: reviewModelOrChat(settings),
          ));
    } catch (_) {
      return 'failed';
    }
    if (_cancelled) {
      await choice.harness.dispose();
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
          .send(prompt)
          .forEach((event) {
            if (event is AgentFailed) failed = true;
          })
          .timeout(improvementTimeout);
    } on TimeoutException {
      failed = true;
    } catch (_) {
      failed = true;
    } finally {
      _harness = null;
      await harness.dispose();
    }
    return failed || _cancelled ? 'failed' : 'ran';
  }

  Future<void> cancel() async {
    _cancelled = true;
    final harness = _harness;
    _harness = null;
    await harness?.dispose();
  }
}
