import 'dart:io';

import 'package:flutter/material.dart';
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

  setUp(() => data = Directory.systemTemp.createTempSync('proactive-'));
  tearDown(() => data.deleteSync(recursive: true));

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
    expect(find.text('No run yet'), findsNothing);
    expect(find.text('Last activity'), findsOneWidget);
    expect(find.textContaining('2:34 PM · dismissed'), findsOneWidget);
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

  test('the daily cap stops runs and resets the next day', () async {
    final store = ProactiveStore(dataDir: data);
    await store.load();
    final at = DateTime(2026, 12, 11, 9);

    expect(store.canRun(at), isTrue);
    for (var i = 0; i < 3; i++) {
      await store.recordRun(
        signal: 's$i',
        outcome: 'updated',
        at: at.add(Duration(minutes: 60 * i)),
      );
    }

    expect(store.canRun(at.add(const Duration(hours: 4))), isFalse);
    expect(store.canRun(DateTime(2026, 12, 12, 9)), isTrue);
    expect(store.runsToday, 0);
  });

  test('quiet hours and a paused loop block a run', () async {
    final store = ProactiveStore(dataDir: data);
    await store.load();

    expect(store.canRun(DateTime(2026, 12, 11, 23)), isFalse);
    await store.setEnabled(false);
    expect(store.canRun(DateTime(2026, 12, 11, 9)), isFalse);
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