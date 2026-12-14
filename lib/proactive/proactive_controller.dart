import 'dart:async';

import 'package:flutter/foundation.dart';

import '../a2ui/home_controller.dart';
import '../agent/worker_pool.dart';
import '../approvals/approval_gate.dart';
import '../memory/memory_store.dart';
import '../settings/app_settings.dart';
import '../skills/skill_store.dart';
import 'day_context.dart';
import 'proactive_runner.dart';
import 'proactive_store.dart';

/// Decides whether the day is worth a Home update, and runs one turn if it is.
///
/// A run starts when the interval is due and the day's off hours allow it: on
/// launch, on resume, on an in-app timer, and from WorkManager while the app is
/// closed.
class ProactiveController extends ChangeNotifier {
  ProactiveController({
    required this.settings,
    required this.home,
    this.memory,
    this.skills,
    this.workers,
    this.onPost,
    this.gate,
    ProactiveStore? store,
    WeatherClient? weather,
    ProactiveRunner? runner,
  }) : store = store ?? ProactiveStore(dataDir: settings.dataDir),
       _weatherClient = weather ?? WeatherClient(),
       _runner =
           runner ??
           ProactiveRunner(
             settings: settings,
             memory: memory,
             skills: skills,
             workers: workers,
             gate: gate,
           );

  final AppSettings settings;
  final HomeController home;
  final MemoryStore? memory;
  final SkillStore? skills;

  /// The shared read-only pool. Null cold-starts the run.
  final WorkerPool? workers;

  /// A message the run chose to post to Chat. Nothing is posted automatically.
  final void Function(String text)? onPost;

  /// The shared approval gate, so proactive calls still obey the policy.
  final ApprovalGate? gate;

  final ProactiveStore store;
  final WeatherClient _weatherClient;
  final ProactiveRunner _runner;

  bool _running = false;
  bool _cancelled = false;
  String? _status;
  WeatherSnapshot? _weather;
  DateTime? _weatherAt;
  String _weatherCity = '';
  bool _weatherFahrenheit = false;

  bool get running => _running;
  String? get status => _status;

  Future<void> load() async {
    await store.load();
    notifyListeners();
  }

  /// Stop a background turn because the user is about to use Chat. A run still
  /// reading the day is stopped before it borrows a worker.
  Future<void> cancel() async {
    _cancelled = true;
    await _runner.cancel();
  }

  Future<void> maybeRun({bool force = false}) async {
    // Claimed before the first await so two triggers cannot both start a run.
    if (_running) return;
    _running = true;
    _cancelled = false;
    try {
      await _maybeRun(force: force);
    } finally {
      _running = false;
      notifyListeners();
    }
  }

  Future<void> _maybeRun({required bool force}) async {
    final now = DateTime.now();
    if (!force && !store.canRun(now)) return;
    // Without a provider key or a model there is nothing to run: the empty
    // state and Settings already say what is missing, and the turn would only
    // write a day snapshot nobody reads.
    if (!settings.hasKey || settings.model.isEmpty) return;

    final calendar = await CalendarAccess.read();
    // The interval is the trigger now: every due turn runs, and the prompt
    // still lets the agent reply NOTHING without touching Home.
    final signal = force ? 'manual' : 'scheduled';
    if (!force && !store.canRun(DateTime.now())) return;

    _status = 'Reading your day…';
    notifyListeners();
    try {
      final context = DayContext(
        now: now,
        events: calendar.events,
        calendarGranted: calendar.granted,
        weather: await _weatherFor(store.city),
        memories: memory?.entries.map((entry) => entry.text).toList(growable: false) ?? const [],
        lastOutcome: store.lastOutcome,
        trigger: signal,
      );
      // The same snapshot Chat's read_day tool sees. Written before the run so
      // a follow-up question starts from the day the board was built from.
      await writeDayContext(context, dataDir: settings.dataDir);
      // The user started a turn while the day was being read.
      if (_cancelled) return;
      final outcome = await _runner.run(context);
      // Only a run that called post_to_chat writes here; the file is the seam
      // between the guest and the transcript.
      for (final text in await drainChatPosts(settings.dataDir)) {
        onPost?.call(text);
      }
      if (outcome == 'unavailable') {
        _status = 'Add an API key and install the runtime to use proactive Home.';
        return;
      }
      await home.load();
      final shown = !home.isEmpty;
      await store.recordRun(
        signal: signal,
        outcome: shown ? 'updated' : outcome,
      );
      _status = switch (outcome) {
        'failed' => 'The run failed; Home is unchanged.',
        _ when shown => 'Home updated.',
        _ => 'Nothing needed you.',
      };
    } catch (e) {
      debugPrint('proactive: $e');
      _status = 'The run failed; Home is unchanged.';
    } finally {
      notifyListeners();
    }
  }

  /// A dismiss is a snooze for the whole loop, not just this card.
  Future<void> dismiss() => store.dismiss();

  Future<void> runNow() => maybeRun(force: true);

  Future<WeatherSnapshot?> _weatherFor(String city) async {
    if (city.isEmpty) return null;
    final at = _weatherAt;
    if (_weather != null &&
        at != null &&
        _weatherCity == city &&
        _weatherFahrenheit == store.fahrenheit &&
        DateTime.now().difference(at) < const Duration(minutes: 30)) {
      return _weather;
    }
    final snapshot =
        await _weatherClient.fetch(city, fahrenheit: store.fahrenheit);
    if (snapshot != null) {
      _weather = snapshot;
      _weatherAt = DateTime.now();
      _weatherCity = city;
      _weatherFahrenheit = store.fahrenheit;
    }
    return snapshot;
  }
}
