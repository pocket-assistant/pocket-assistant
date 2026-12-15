import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocketassistant/a2ui/home_controller.dart';
import 'package:pocketassistant/proactive/day_context.dart';
import 'package:pocketassistant/proactive/proactive_controller.dart';
import 'package:pocketassistant/proactive/proactive_runner.dart';
import 'package:pocketassistant/proactive/proactive_store.dart';
import 'package:pocketassistant/screens/proactive_screen.dart';
import 'package:pocketassistant/settings/app_settings.dart';

void main() {
  late Directory data;

  setUp(() {
    data = Directory.systemTemp.createTempSync('proactive-');
    // The screen probes the calendar on init. Without a handler the channel
    // reply never arrives, so the probe's 5 s timeout stays pending and the
    // widget test fails with "A Timer is still pending" whenever the fake
    // clock has not advanced past it. Answer immediately.
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('pocketassistant/permissions'),
      (call) async => false,
    );
  });
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('pocketassistant/permissions'),
      null,
    );
    data.deleteSync(recursive: true);
  });

  testWidgets('persisted dismissal is activity even without a live status', (tester) async {
    tester.view.physicalSize = const Size(384, 832);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final home = HomeController(dataDir: data);
    final controller = ProactiveController(settings: AppSettings(dataDir: data), home: home);
    await tester.runAsync(() async {
      await ProactiveStore(dataDir: data).dismiss(at: DateTime(2026, 12, 12, 14, 34));
      await controller.load();
    });
    await tester.pumpWidget(MaterialApp(home: ProactiveScreen(controller: controller, home: home)));
    await tester.pumpAndSettle();
    // The off-hours card sits above Activity; scroll it into view.
    await tester.drag(find.byType(ListView), const Offset(0, -900));
    await tester.pumpAndSettle();
    expect(find.text('No run yet'), findsNothing);
    expect(find.text('Last activity'), findsOneWidget);
    expect(find.textContaining('2:34 PM · dismissed'), findsOneWidget);
    // The calendar status probe times out after 5 s on a test binding.
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
  });

  test('a proactive run has a session of its own', () {
    // A background turn must not inherit or append to the Chat session.
    expect(proactiveSessionId, 'pocket-proactive');
  });

  test('a posted message is drained once', () async {
    final dir = Directory('${data.path}/workspace/.pocket')
      ..createSync(recursive: true);
    File('${dir.path}/chat-post.jsonl').writeAsStringSync(
      '{"text":"Leaving in 20."}\nnot json\n{"text":"Second."}\n',
    );
    expect(await drainChatPosts(data), ['Leaving in 20.', 'Second.']);
    expect(File('${dir.path}/chat-post.jsonl').existsSync(), isFalse);
    expect(await drainChatPosts(data), isEmpty);
  });

  test('the interval is the whole budget; there is no daily cap', () async {
    final store = ProactiveStore(dataDir: data);
    await store.load();
    final at = DateTime(2026, 12, 11, 9);

    expect(store.canRun(at), isTrue);
    await store.recordRun(signal: 's', outcome: 'updated', at: at);
    expect(store.canRun(at.add(const Duration(minutes: 30))), isFalse);
    expect(store.canRun(at.add(const Duration(minutes: 61))), isTrue);

    // A busy day still runs: nothing counts cards.
    for (var i = 0; i < 6; i++) {
      await store.recordRun(
        signal: 's$i',
        outcome: 'updated',
        at: at.add(Duration(hours: i)),
      );
    }
    expect(store.canRun(at.add(const Duration(hours: 7))), isTrue);
  });

  test('off hours are per day and wrap past midnight', () async {
    final store = ProactiveStore(dataDir: data);
    await store.load();

    // Monday 22:00–07:00 by default.
    expect(store.canRun(DateTime(2026, 12, 14, 23)), isFalse); // Mon night
    expect(store.canRun(DateTime(2026, 12, 15, 1)), isFalse); // Tue, tail of Mon
    expect(store.canRun(DateTime(2026, 12, 15, 9)), isTrue);

    // A day with no window is free, once the previous night is over.
    await store.setOffHours(DateTime.tuesday, null);
    expect(store.canRun(DateTime(2026, 12, 22, 9)), isTrue);
  });

  test('a paused loop blocks a run, and the legacy level migrates', () async {
    final store = ProactiveStore(dataDir: data);
    await store.load();
    await store.setEnabled(false);
    expect(store.canRun(DateTime(2026, 12, 11, 9)), isFalse);

    File('${data.path}/proactive.json').writeAsStringSync(
      '{"enabled":true,"level":"eager","city":"Fresno"}',
    );
    final migrated = ProactiveStore(dataDir: data);
    await migrated.load();
    expect(migrated.intervalMinutes, 15);
    expect(migrated.offHours.length, 7);
    expect(migrated.city, 'Fresno');
  });

  test('the prompt carries the day and the Home contract', () {
    final prompt = buildProactivePrompt(DayContext(
      now: DateTime(2026, 12, 11, 9, 30),
      trigger: 'morning',
      events: [
        CalendarEvent(
          id: '1',
          title: 'Dana sync',
          start: DateTime(2026, 12, 11, 10),
          end: DateTime(2026, 12, 11, 10, 30),
          location: 'Zoom',
        ),
      ],
      weather: const WeatherSnapshot(
        city: 'Austin',
        temperature: 12,
        high: 18,
        low: 6,
        rainChance: 20,
        code: 1,
      ),
      memories: const ['Lives in Austin'],
    ));

    expect(prompt, contains('render_home'));
    expect(prompt, contains('Dana sync'));
    expect(prompt, contains('10:00 AM–10:30 AM'));
    expect(prompt, contains('Austin'));
    expect(prompt, contains('partly cloudy'));
    expect(prompt, contains('NOTHING'));
    expect(prompt, contains('read-only'));
    expect(prompt, contains('create_task'));
    expect(prompt, contains('never do it yourself'));
    expect(prompt, contains('approval'));
    expect(prompt, contains('separate session from Chat'));
    expect(prompt, isNot(contains('same session as Chat')));
  });

  test('calendar parsing prefers epoch millis and keeps local time', () {
    final event = CalendarEvent.fromMap({
      'id': '1',
      'title': 'Dana sync',
      'startMs': 0,
      'endMs': 3600000,
      'start': '2000-01-01T00:00:00Z',
      'end': '2000-01-01T01:00:00Z',
    });

    expect(event, isNotNull);
    expect(event!.start, DateTime.fromMillisecondsSinceEpoch(0));
    expect(event.start.isUtc, isFalse);
    expect(event.title, 'Dana sync');
  });

  test('fahrenheit is persisted and labelled', () async {
    final store = ProactiveStore(dataDir: data, fahrenheit: false);
    await store.load();
    await store.setFahrenheit(true);

    final reloaded = ProactiveStore(dataDir: data, fahrenheit: false);
    await reloaded.load();
    expect(reloaded.fahrenheit, isTrue);

    const weather = WeatherSnapshot(
      city: 'Austin',
      temperature: 68,
      high: 75,
      low: 60,
      rainChance: 10,
      code: 0,
      unit: 'F',
    );
    expect(weather.line, contains('68°F'));
  });

  test('the day snapshot has the calendar and weather the guest reads', () async {
    await writeDayContext(
      DayContext(
        now: DateTime(2026, 12, 11, 9, 30),
        calendarGranted: true,
        events: [
          CalendarEvent(
            id: '1',
            title: 'Dana sync',
            start: DateTime(2026, 12, 11, 10),
            end: DateTime(2026, 12, 11, 10, 30),
          ),
        ],
        weather: const WeatherSnapshot(
          city: 'Austin',
          temperature: 12,
          high: 18,
          low: 6,
          rainChance: 20,
          code: 1,
        ),
      ),
      dataDir: data,
    );

    final raw = await File('${data.path}/workspace/.pocket/day.json').readAsString();
    expect(raw, contains('Dana sync'));
    expect(raw, contains('Austin'));
    expect(raw, contains('"calendar"'));
    expect(raw, contains('"granted":true'));
    expect(raw, contains('"timeLabel"'));
    expect(raw, contains('"unit":"C"'));
  });

  test('weather codes become words, not numbers', () {
    expect(weatherSummary(0), 'clear');
    expect(weatherSummary(61), 'rain');
    expect(weatherSummary(95), 'thunderstorm');
  });
}