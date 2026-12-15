import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

/// A calendar item read from the phone. This is the only private source the
/// proactive loop needs beyond memory, and it never leaves the device except in
/// the prompt the model already receives.
class CalendarEvent {
  const CalendarEvent({
    required this.id,
    required this.title,
    required this.start,
    required this.end,
    this.location = '',
    this.allDay = false,
  });

  final String id;
  final String title;
  final DateTime start;
  final DateTime end;
  final String location;
  final bool allDay;

  String get timeLabel {
    if (allDay) return 'all day';
    return '${formatClock(start)}–${formatClock(end)}';
  }

  /// CalendarContract already gives epoch millis; prefer them. Parsing the
  /// debug ISO string as UTC and formatting its hour is what made times wrong.
  static CalendarEvent? fromMap(Map entry) {
    final startMs = entry['startMs'];
    final endMs = entry['endMs'];
    final start = startMs is num
        ? DateTime.fromMillisecondsSinceEpoch(startMs.toInt())
        : DateTime.tryParse((entry['start'] ?? '').toString())?.toLocal();
    if (start == null) return null;
    final end = endMs is num
        ? DateTime.fromMillisecondsSinceEpoch(endMs.toInt())
        : DateTime.tryParse((entry['end'] ?? '').toString())?.toLocal() ?? start;
    final title = (entry['title'] ?? '').toString().trim();
    return CalendarEvent(
      id: (entry['id'] ?? '').toString(),
      title: title.isEmpty ? 'Busy' : title,
      start: start,
      end: end,
      location: (entry['location'] ?? '').toString().trim(),
      allDay: entry['allDay'] == true,
    );
  }
}

class CalendarDay {
  const CalendarDay({required this.granted, required this.events});

  final bool granted;
  final List<CalendarEvent> events;

  static const empty = CalendarDay(granted: false, events: []);
}

/// Read-only access to the device calendar. The app never writes an event and
/// never asks for more than the next day.
class CalendarAccess {
  static const _channel = MethodChannel('pocketassistant/permissions');

  /// A permission call that never answers must not leave a run composing
  /// forever; a device that stalls here has no calendar to read.
  static const timeout = Duration(seconds: 5);

  static Future<bool> status() async {
    try {
      return await _channel
              .invokeMethod<bool>('calendarStatus')
              .timeout(timeout) ??
          false;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> request() async {
    try {
      return await _channel
              .invokeMethod<bool>('requestCalendar')
              .timeout(timeout) ??
          false;
    } catch (_) {
      return false;
    }
  }

  static Future<CalendarDay> read({int hours = 24}) async {
    try {
      final raw = await _channel
          .invokeMethod<Map>('readCalendar', {'hours': hours})
          .timeout(timeout);
      if (raw == null) return CalendarDay.empty;
      final granted = raw['granted'] == true;
      final events = <CalendarEvent>[];
      final list = raw['events'];
      if (list is List) {
        for (final entry in list.whereType<Map>()) {
          final event = CalendarEvent.fromMap(entry);
          if (event != null) events.add(event);
        }
      }
      return CalendarDay(granted: granted, events: events);
    } catch (_) {
      return CalendarDay.empty;
    }
  }
}

/// One day's weather, fetched without a key. A saved city is the whole location
/// model in this release: no location permission, no background tracking.
class WeatherSnapshot {
  const WeatherSnapshot({
    required this.city,
    required this.temperature,
    required this.high,
    required this.low,
    required this.rainChance,
    required this.code,
    this.unit = 'C',
  });

  final String city;
  final double temperature;
  final double high;
  final double low;
  final int rainChance;
  final int code;
  final String unit;

  String get summary => weatherSummary(code);

  String get line =>
      '${temperature.round()}°$unit, $summary · high ${high.round()}° · rain $rainChance%';
}

class WeatherClient {
  Future<WeatherSnapshot?> fetch(String city, {bool fahrenheit = false}) async {
    final name = city.trim();
    if (name.isEmpty) return null;
    final place = await _get(Uri.https(
      'geocoding-api.open-meteo.com',
      '/v1/search',
      {'name': name, 'count': '1', 'language': 'en', 'format': 'json'},
    ));
    final results = place?['results'];
    if (results is! List || results.isEmpty) return null;
    final first = results.first;
    if (first is! Map) return null;
    final latitude = (first['latitude'] as num?)?.toDouble();
    final longitude = (first['longitude'] as num?)?.toDouble();
    if (latitude == null || longitude == null) return null;
    final placeName = (first['name'] as String?)?.trim();
    final region = (first['admin1'] as String?)?.trim();
    final country = (first['country_code'] as String?)?.trim().toUpperCase();
    final label = [placeName, region, country]
        .where((part) => part != null && part.isNotEmpty)
        .cast<String>()
        .join(', ');
    final forecast = await _get(Uri.https(
      'api.open-meteo.com',
      '/v1/forecast',
      {
        'latitude': '$latitude',
        'longitude': '$longitude',
        'current': 'temperature_2m,weather_code',
        'daily': 'temperature_2m_max,temperature_2m_min,precipitation_probability_max',
        'timezone': 'auto',
        'forecast_days': '1',
        if (fahrenheit) 'temperature_unit': 'fahrenheit',
      },
    ));
    if (forecast == null) return null;
    final current = forecast['current'];
    final daily = forecast['daily'];
    if (current is! Map || daily is! Map) return null;
    final temperature = (current['temperature_2m'] as num?)?.toDouble();
    final code = (current['weather_code'] as num?)?.toInt();
    final high = _first(daily['temperature_2m_max']);
    final low = _first(daily['temperature_2m_min']);
    final rain = _first(daily['precipitation_probability_max']);
    if (temperature == null || code == null || high == null || low == null) {
      return null;
    }
    return WeatherSnapshot(
      city: label.isEmpty ? name : label,
      temperature: temperature,
      high: high,
      low: low,
      rainChance: rain?.round() ?? 0,
      code: code,
      unit: fahrenheit ? 'F' : 'C',
    );
  }

  static double? _first(Object? value) {
    if (value is List && value.isNotEmpty) {
      return (value.first as num?)?.toDouble();
    }
    return null;
  }

  Future<Map<String, dynamic>?> _get(Uri uri) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
    try {
      final request = await client.getUrl(uri);
      final response = await request.close().timeout(const Duration(seconds: 10));
      if (response.statusCode != 200) return null;
      final body = await response.transform(utf8.decoder).join();
      final decoded = jsonDecode(body);
      return decoded is Map<String, dynamic> ? decoded : null;
    } catch (_) {
      return null;
    } finally {
      client.close(force: true);
    }
  }
}

/// Everything a proactive turn is allowed to know about the day.
class DayContext {
  const DayContext({
    required this.now,
    required this.events,
    this.calendarGranted = true,
    this.weather,
    this.memories = const [],
    this.lastOutcome,
    this.trigger = 'morning',
  });

  final DateTime now;
  final List<CalendarEvent> events;
  final bool calendarGranted;
  final WeatherSnapshot? weather;
  final List<String> memories;
  final String? lastOutcome;
  final String trigger;

  String get daypart {
    final hour = now.hour;
    if (hour < 5) return 'night';
    if (hour < 12) return 'morning';
    if (hour < 17) return 'afternoon';
    if (hour < 21) return 'evening';
    return 'night';
  }

  /// What the guest's read_day tool (and a Chat turn) can see. No memory here:
  /// AGENTS.md already carries it, and this is the day, not the person.
  Map<String, Object?> toJson() => {
        'now': now.toIso8601String(),
        'nowLabel': '${formatDayLong(now)}, ${formatClock(now)}',
        'utcOffsetMinutes': now.timeZoneOffset.inMinutes,
        'daypart': daypart,
        'calendar': {
          'granted': calendarGranted,
          'events': [
            for (final event in events)
              {
                'id': event.id,
                'title': event.title,
                'start': event.start.toIso8601String(),
                'end': event.end.toIso8601String(),
                'timeLabel': event.timeLabel,
                'location': event.location,
                'allDay': event.allDay,
              },
          ],
        },
        'weather': weather == null
            ? null
            : {
                'city': weather!.city,
                'temperature': weather!.temperature,
                'high': weather!.high,
                'low': weather!.low,
                'rainChance': weather!.rainChance,
                'unit': weather!.unit,
                'summary': weather!.summary,
              },
      };
}

/// Writes the snapshot the guest reads through read_day. The app is the only
/// writer: the guest gets the day, not permission to rewrite it.
Future<void> writeDayContext(DayContext context, {required Directory dataDir}) async {
  try {
    final file = File('${dataDir.path}/workspace/.pocket/day.json');
    await file.parent.create(recursive: true);
    final temp = File('${file.path}.tmp');
    await temp.writeAsString(jsonEncode(context.toJson()));
    await temp.rename(file.path);
  } catch (_) {
    // A missing snapshot makes read_day say unavailable; it must not fail a turn.
  }
}

/// The Chat path: read the phone once before a turn, then let the guest's
/// read_day tool answer from the same snapshot the proactive run would see.
Future<void> writeDaySnapshot({
  required Directory dataDir,
  required String city,
  bool fahrenheit = false,
  DateTime? now,
}) async {
  final at = now ?? DateTime.now();
  // A platform channel that never answers must not hold up a Chat turn.
  final calendar = await CalendarAccess.read()
      .timeout(const Duration(seconds: 2), onTimeout: () => CalendarDay.empty);
  WeatherSnapshot? weather;
  if (city.trim().isNotEmpty) {
    weather = await WeatherClient()
        .fetch(city, fahrenheit: fahrenheit)
        .timeout(const Duration(seconds: 3), onTimeout: () => null);
  }
  await writeDayContext(
    DayContext(
      now: at,
      events: calendar.events,
      calendarGranted: calendar.granted,
      weather: weather,
      trigger: 'chat',
    ),
    dataDir: dataDir,
  );
}

String buildProactivePrompt(DayContext context) {
  final buffer = StringBuffer()
    ..writeln('You are Chief, the on-device assistant for this phone.')
    ..writeln('Compose the Home board for right now.')
    ..writeln()
    ..writeln('Observed:')
    ..writeln('- Now: ${formatDayLong(context.now)}, ${formatClock(context.now)} (${context.daypart})')
    ..writeln('- Trigger: ${context.trigger}');
  final weather = context.weather;
  if (weather != null) {
    buffer.writeln('- Weather in ${weather.city}: ${weather.line}');
  } else {
    buffer.writeln('- Weather: unavailable');
  }
  if (!context.calendarGranted) {
    buffer.writeln('- Calendar: not allowed (the user can allow it in Proactivity)');
  } else if (context.events.isEmpty) {
    buffer.writeln('- Calendar, next 24 hours: nothing');
  } else {
    buffer.writeln('- Calendar, next 24 hours:');
    for (final event in context.events.take(8)) {
      final where = event.location.isEmpty ? '' : ' @ ${event.location}';
      buffer.writeln('  - ${event.timeLabel} ${event.title}$where');
    }
  }
  if (context.memories.isEmpty) {
    buffer.writeln('- Remembered: nothing yet');
  } else {
    buffer.writeln('- Remembered:');
    for (final memory in context.memories.take(20)) {
      buffer.writeln('  - $memory');
    }
  }
  final last = context.lastOutcome;
  if (last != null && last.isNotEmpty) {
    buffer.writeln('- Last proactive result: $last');
  }
  buffer
    ..writeln()
    ..writeln('Follow the home-layout skill. Call render_home once with the complete board:')
    ..writeln('date, weather only if known, at most two calendar items, and at most one question card.')
    ..writeln()
    ..writeln('Rules:')
    ..writeln('- A question must be specific, grounded in the observations, and answerable in one tap.')
    ..writeln('- Use QuestionCard for the question; it supplies the card, kicker, pill and actions.')
    ..writeln('- Use two or three Choice rows and a primary Button. Every action is')
    ..writeln('  {"event":{"name":"choose","context":{"prompt":"..."}}} with the exact message to send to Chat.')
    ..writeln('  Add a borderless "Not now" button with {"event":{"name":"dismiss_home"}}.')
    ..writeln('- Never invent an event, person, time, price or forecast.')
    ..writeln('- Write times as 9:30 AM, never 09:30 or 18:00. Use 12-hour time everywhere.')
    ..writeln('- This run is read-only: do not send, pay, delete, book or change anything yourself.')
    ..writeln('- To write, delete or do anything consequential, file a task with create_task and never do it yourself; the task may ask for approval.')
    ..writeln('- This is a separate session from Chat: you do not see what the user told it.')
    ..writeln('- Call post_to_chat only when the user should read something now: one short sentence,')
    ..writeln('  at most one per run, never a restatement of the board. Silence is the default.')
    ..writeln('- If nothing is worth putting on Home, do not call render_home. Reply exactly NOTHING.');
  return buffer.toString();
}

String formatDayLong(DateTime time) =>
    '${_weekdays[time.weekday - 1]}, ${time.day} ${_months[time.month - 1]} ${time.year}';

String formatClock(DateTime time) {
  final hour = time.hour % 12 == 0 ? 12 : time.hour % 12;
  final minute = time.minute.toString().padLeft(2, '0');
  final suffix = time.hour < 12 ? 'AM' : 'PM';
  return '$hour:$minute $suffix';
}

String weatherSummary(int code) {
  if (code == 0) return 'clear';
  if (code <= 3) return 'partly cloudy';
  if (code == 45 || code == 48) return 'fog';
  if (code >= 51 && code <= 57) return 'drizzle';
  if (code >= 61 && code <= 67) return 'rain';
  if (code >= 71 && code <= 77) return 'snow';
  if (code >= 80 && code <= 82) return 'showers';
  if (code >= 85 && code <= 86) return 'snow showers';
  if (code >= 95) return 'thunderstorm';
  return 'cloudy';
}

const _weekdays = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];
const _months = [
  'January', 'February', 'March', 'April', 'May', 'June',
  'July', 'August', 'September', 'October', 'November', 'December',
];
