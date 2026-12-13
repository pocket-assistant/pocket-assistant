import 'dart:async';

import 'package:flutter/foundation.dart';

import '../a2ui/home_controller.dart';
import '../memory/memory_store.dart';
import '../settings/app_settings.dart';
import '../skills/skill_store.dart';
import 'day_context.dart';
import 'proactive_gate.dart';
import 'proactive_runner.dart';
import 'proactive_store.dart';

/// Decides whether the day is worth a Home update, and runs one turn if it is.
///
/// This release runs in the foreground: on launch, on resume, and on a slow
/// timer while the app is open. WorkManager is the next step, not a half-working
/// service now.
class ProactiveController extends ChangeNotifier {
  ProactiveController({
    required this.settings,
    required this.home,
    this.memory,
    this.skills,
    this.isChatBusy,
    this.onPost,
    this.onRunComplete,
    ProactiveStore? store,
    WeatherClient? weather,
    ProactiveRunner? runner,
  })  : store = store ?? ProactiveStore(dataDir: settings.dataDir),
        _weatherClient = weather ?? WeatherClient(),
        _runner = runner ??
            ProactiveRunner(
              settings: settings,
              memory: memory,
              skills: skills,
            );

  final AppSettings settings;
  final HomeController home;
  final MemoryStore? memory;
  final SkillStore? skills;
  final bool Function()? isChatBusy;

  /// A message the run chose to post to Chat. Nothing is posted automatically.
  final void Function(String text)? onPost;

  /// The run wrote into the Chat session; Chat must reload Pi's session before
  /// its next turn so it sees what the background run learned.
  final void Function()? onRunComplete;
  final ProactiveStore store;
  final WeatherClient _weatherClient;
  final ProactiveRunner _runner;

  bool _running = false;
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

  /// Stop a background turn because the user is about to use Chat.
  Future<void> cancel() => _runner.cancel();

  Future<void> maybeRun({bool force = false}) async {
    if (!ProactiveGate.tryStartProactive()) return;
    try {
      await _maybeRun(force: force);
    } finally {
      ProactiveGate.endProactive();
    }
  }

  Future<void> _maybeRun({required bool force}) async {
    if (_running) return;
    if (isChatBusy?.call() ?? false) return;
    final now = DateTime.now();
    if (!force && !store.canRun(now)) return;

    final calendar = await CalendarAccess.read();
    final signal = _signal(now, calendar.events, force);
    if (signal == null) return;
    if (!force && !store.canRun(DateTime.now())) return;

    _running = true;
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
      // Even a failed run may have appended to the session.
      onRunComplete?.call();
      _running = false;
      notifyListeners();
    }
  }

  /// A dismiss is a snooze for the whole loop, not just this card.
  Future<void> dismiss() => store.dismiss();

  Future<void> runNow() => maybeRun(force: true);

  String? _signal(DateTime now, List<CalendarEvent> events, bool force) {
    if (force) return 'manual';
    if (now.hour >= 5 && now.hour < 11) {
      final key = 'morning:${now.year}-${now.month}-${now.day}';
      if (!store.hasSeen(key)) return key;
    }
    final soon = now.add(const Duration(hours: 2));
    for (final event in events) {
      if (event.allDay) continue;
      if (event.start.isBefore(now.subtract(const Duration(minutes: 5)))) continue;
      if (event.start.isAfter(soon)) continue;
      final key = 'event:${event.id}';
      if (!store.hasSeen(key)) return key;
    }
    // A board left alone all afternoon goes stale. Refresh it at most every
    // two hours; the daily cap and cooldown still decide whether it may run.
    final last = store.lastRunAt;
    if (last == null || now.difference(last) >= const Duration(hours: 2)) {
      return 'stale:${now.year}-${now.month}-${now.day}-${now.hour ~/ 2}';
    }
    return null;
  }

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