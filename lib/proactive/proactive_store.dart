import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

/// One day's quiet window, in minutes since midnight. A window that starts
/// later than it ends runs past midnight, which is the normal case: 22:00–07:00.
@immutable
class OffHours {
  const OffHours(this.start, this.end);

  final int start;
  final int end;

  bool get crossesMidnight => start > end;
  bool get allDay => start == end;

  bool contains(DateTime at) {
    if (allDay) return true;
    final minute = at.hour * 60 + at.minute;
    return crossesMidnight
        ? minute >= start || minute < end
        : minute >= start && minute < end;
  }

  String get label => '${_clock(start)}–${_clock(end)}';

  static String _clock(int minutes) {
    final h = (minutes ~/ 60) % 24;
    final m = minutes % 60;
    final hour = h % 12 == 0 ? 12 : h % 12;
    final suffix = h < 12 ? 'AM' : 'PM';
    return '$hour:${m.toString().padLeft(2, '0')} $suffix';
  }

  Map<String, int> toJson() => {'start': start, 'end': end};

  static OffHours? fromJson(Object? value) {
    if (value is! Map) return null;
    final start = (value['start'] as num?)?.toInt();
    final end = (value['end'] as num?)?.toInt();
    if (start == null || end == null) return null;
    if (start < 0 || start > 1439 || end < 0 || end > 1439) return null;
    return OffHours(start, end);
  }
}

/// The proactive loop's settings and its last run. There is no daily cap: the
/// interval and the per-day off hours are the whole policy. The store still
/// remembers what it did so the Activity card and the day snapshot can say.
class ProactiveStore extends ChangeNotifier {
  ProactiveStore({required Directory dataDir, bool? fahrenheit})
      : _directory = dataDir,
        fahrenheit = fahrenheit ?? _localeUsesFahrenheit() {
    _offHours.addAll(_defaultOffHours());
  }

  static bool _localeUsesFahrenheit() {
    try {
      return Platform.localeName.toLowerCase().contains('_us');
    } catch (_) {
      return false;
    }
  }

  static const _fileName = 'proactive.json';

  /// 15 minutes is the floor work can be scheduled at anyway.
  static const minIntervalMinutes = 15;
  static const maxIntervalMinutes = 24 * 60;

  static Map<int, OffHours> _defaultOffHours() => {
        for (var day = 1; day <= 7; day++) day: const OffHours(22 * 60, 7 * 60),
      };

  final Directory _directory;
  final Map<int, OffHours> _offHours = {};

  bool enabled = true;
  int intervalMinutes = 60;
  String city = '';
  bool fahrenheit;
  DateTime? lastRunAt;
  String? lastOutcome;
  int _runsToday = 0;
  DateTime? _runsDate;

  int get runsToday => _runsToday;
  DateTime? get runsDate => _runsDate;

  /// DateTime.weekday (1 = Monday) to its off window. Missing means "not off".
  Map<int, OffHours> get offHours => Map.unmodifiable(_offHours);

  File get _file => File('${_directory.path}/$_fileName');

  Future<void> load() async {
    try {
      final file = _file;
      if (file.existsSync()) {
        final decoded = jsonDecode(file.readAsStringSync());
        if (decoded is Map) {
          enabled = decoded['enabled'] != false;
          // Older files carried level + a daily cap. Map them once so an
          // upgrade does not silently reset the loop.
          final interval = (decoded['intervalMinutes'] as num?)?.toInt();
          intervalMinutes = (interval ?? _legacyInterval(decoded['level']))
              .clamp(minIntervalMinutes, maxIntervalMinutes);
          city = (decoded['city'] as String?)?.trim() ?? '';
          if (decoded['fahrenheit'] is bool) {
            fahrenheit = decoded['fahrenheit'] as bool;
          }
          lastRunAt = DateTime.tryParse((decoded['lastRunAt'] ?? '').toString());
          lastOutcome = decoded['lastOutcome'] as String?;
          _runsToday = (decoded['runs'] as num?)?.toInt() ?? 0;
          _runsDate = DateTime.tryParse((decoded['runsDate'] ?? '').toString());
          final hours = decoded['offHours'];
          if (hours is Map) {
            _offHours.clear();
            for (var day = 1; day <= 7; day++) {
              final parsed = OffHours.fromJson(hours['$day']);
              if (parsed != null) _offHours[day] = parsed;
            }
          }
        }
      }
    } catch (e) {
      debugPrint('proactive: could not load: $e');
    }
    _rollDay(DateTime.now());
    notifyListeners();
  }

  static int _legacyInterval(Object? level) => switch (level) {
        'quiet' => 360,
        'eager' => 15,
        _ => 60,
      };

  /// True while the current day's window, or the tail of yesterday's
  /// cross-midnight window, covers [at].
  bool inOffHours(DateTime at) {
    final today = _offHours[at.weekday];
    if (today != null && today.contains(at)) return true;
    final yesterday = _offHours[at.weekday == 1 ? 7 : at.weekday - 1];
    if (yesterday != null && yesterday.crossesMidnight) {
      final minute = at.hour * 60 + at.minute;
      if (minute < yesterday.end) return true;
    }
    return false;
  }

  /// No cap: a run is due when the loop is on, the day is not off, and the
  /// interval has passed since the last run.
  bool canRun(DateTime now) {
    if (!enabled || inOffHours(now)) return false;
    final last = lastRunAt;
    return last == null || now.difference(last) >= Duration(minutes: intervalMinutes);
  }

  Future<void> recordRun({
    required String signal,
    required String outcome,
    DateTime? at,
  }) async {
    final now = at ?? DateTime.now();
    _rollDay(now);
    _runsToday++;
    lastRunAt = now;
    lastOutcome = outcome;
    notifyListeners();
    await _save();
  }

  /// Dismissing the card snoozes the loop for one interval.
  Future<void> dismiss({DateTime? at}) async {
    lastRunAt = at ?? DateTime.now();
    lastOutcome = 'dismissed';
    notifyListeners();
    await _save();
  }

  Future<void> setEnabled(bool value) async {
    enabled = value;
    notifyListeners();
    await _save();
  }

  Future<void> setInterval(int minutes) async {
    intervalMinutes = minutes.clamp(minIntervalMinutes, maxIntervalMinutes);
    notifyListeners();
    await _save();
  }

  Future<void> setOffHours(int weekday, OffHours? hours) async {
    if (hours == null) {
      _offHours.remove(weekday);
    } else {
      _offHours[weekday] = hours;
    }
    notifyListeners();
    await _save();
  }

  Future<void> setCity(String value) async {
    city = value.trim();
    notifyListeners();
    await _save();
  }

  Future<void> setFahrenheit(bool value) async {
    fahrenheit = value;
    notifyListeners();
    await _save();
  }

  Future<void> clearHistory() async {
    _runsToday = 0;
    _runsDate = null;
    lastRunAt = null;
    lastOutcome = null;
    notifyListeners();
    await _save();
  }

  void _rollDay(DateTime now) {
    final date = DateTime(now.year, now.month, now.day);
    if (_runsDate == null || !_sameDay(_runsDate!, date)) {
      _runsDate = date;
      _runsToday = 0;
    }
  }

  static bool _sameDay(DateTime a, DateTime b) =>
      a.year == b.year && a.month == b.month && a.day == b.day;

  Future<void> _save() async {
    try {
      _directory.createSync(recursive: true);
      final encoded = jsonEncode({
        'enabled': enabled,
        'intervalMinutes': intervalMinutes,
        'offHours': {for (final entry in _offHours.entries) '${entry.key}': entry.value.toJson()},
        'city': city,
        'fahrenheit': fahrenheit,
        if (lastRunAt != null) 'lastRunAt': lastRunAt!.toIso8601String(),
        if (lastOutcome != null) 'lastOutcome': lastOutcome,
        'runs': _runsToday,
        if (_runsDate != null) 'runsDate': _runsDate!.toIso8601String(),
      });
      final temp = File('${_file.path}.tmp');
      temp.writeAsStringSync(encoded);
      temp.renameSync(_file.path);
    } catch (e) {
      debugPrint('proactive: could not save: $e');
    }
  }
}