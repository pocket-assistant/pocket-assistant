import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

enum ProactiveLevel { quiet, normal, eager }

extension ProactiveLevelLabel on ProactiveLevel {
  String get label => switch (this) {
        ProactiveLevel.quiet => 'Quiet',
        ProactiveLevel.normal => 'Normal',
        ProactiveLevel.eager => 'Eager',
      };

  String get detail => switch (this) {
        ProactiveLevel.quiet => 'one card a day',
        ProactiveLevel.normal => 'up to three cards a day',
        ProactiveLevel.eager => 'up to six cards a day',
      };

  int get dailyCap => switch (this) {
        ProactiveLevel.quiet => 1,
        ProactiveLevel.normal => 3,
        ProactiveLevel.eager => 6,
      };

  Duration get cooldown => switch (this) {
        ProactiveLevel.quiet => const Duration(hours: 6),
        ProactiveLevel.normal => const Duration(minutes: 45),
        ProactiveLevel.eager => const Duration(minutes: 15),
      };
}

/// What the app remembers about proactive runs. The cap, cooldown and seen
/// signals are the difference between a useful board and the same question
/// every time the app opens.
class ProactiveStore extends ChangeNotifier {
  ProactiveStore({required Directory dataDir, bool? fahrenheit})
      : _directory = dataDir,
        fahrenheit = fahrenheit ?? _localeUsesFahrenheit();

  /// US locales expect °F; everyone else starts in °C. The Proactivity screen
  /// makes it an explicit choice after that.
  static bool _localeUsesFahrenheit() {
    try {
      return Platform.localeName.toLowerCase().contains('_us');
    } catch (_) {
      return false;
    }
  }

  static const _fileName = 'proactive.json';
  static const _maxSeen = 60;

  final Directory _directory;
  final Set<String> _seen = {};
  bool enabled = true;
  ProactiveLevel level = ProactiveLevel.normal;
  String city = '';
  bool fahrenheit;
  DateTime? lastRunAt;
  String? lastOutcome;
  int _runsToday = 0;
  DateTime? _runsDate;

  int get runsToday => _runsToday;
  DateTime? get runsDate => _runsDate;
  Set<String> get seen => Set.unmodifiable(_seen);

  File get _file => File('${_directory.path}/$_fileName');

  Future<void> load() async {
    try {
      final file = _file;
      if (file.existsSync()) {
        final decoded = jsonDecode(file.readAsStringSync());
        if (decoded is Map) {
          enabled = decoded['enabled'] != false;
          level = ProactiveLevel.values.firstWhere(
            (value) => value.name == decoded['level'],
            orElse: () => ProactiveLevel.normal,
          );
          city = (decoded['city'] as String?)?.trim() ?? '';
          if (decoded['fahrenheit'] is bool) {
            fahrenheit = decoded['fahrenheit'] as bool;
          }
          lastRunAt = DateTime.tryParse((decoded['lastRunAt'] ?? '').toString());
          lastOutcome = decoded['lastOutcome'] as String?;
          _runsToday = (decoded['runs'] as num?)?.toInt() ?? 0;
          _runsDate = DateTime.tryParse((decoded['runsDate'] ?? '').toString());
          final seen = decoded['seen'];
          if (seen is List) {
            _seen.addAll(seen.whereType<String>());
          }
        }
      }
    } catch (e) {
      debugPrint('proactive: could not load: $e');
    }
    _rollDay(DateTime.now());
    notifyListeners();
  }

  bool inQuietHours([DateTime? at]) {
    final hour = (at ?? DateTime.now()).hour;
    return hour >= 22 || hour < 7;
  }

  /// Whether a new run is allowed right now. A signal also has to be present;
  /// this only answers the budget question.
  bool canRun(DateTime now) {
    if (!enabled || inQuietHours(now)) return false;
    _rollDay(now);
    if (_runsToday >= level.dailyCap) return false;
    final last = lastRunAt;
    return last == null || now.difference(last) >= level.cooldown;
  }

  bool hasSeen(String signal) => _seen.contains(signal);

  Future<void> recordRun({
    required String signal,
    required String outcome,
    DateTime? at,
  }) async {
    final now = at ?? DateTime.now();
    _rollDay(now);
    _seen.add(signal);
    _runsToday++;
    lastRunAt = now;
    lastOutcome = outcome;
    while (_seen.length > _maxSeen) {
      _seen.remove(_seen.first);
    }
    notifyListeners();
    await _save();
  }

  /// Dismissing the card snoozes the whole loop: the same question must not
  /// return on the next resume.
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

  Future<void> setLevel(ProactiveLevel value) async {
    level = value;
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
    _seen.clear();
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
        'level': level.name,
        'city': city,
        'fahrenheit': fahrenheit,
        if (lastRunAt != null) 'lastRunAt': lastRunAt!.toIso8601String(),
        if (lastOutcome != null) 'lastOutcome': lastOutcome,
        'runs': _runsToday,
        if (_runsDate != null) 'runsDate': _runsDate!.toIso8601String(),
        'seen': _seen.toList(),
      });
      final temp = File('${_file.path}.tmp');
      temp.writeAsStringSync(encoded);
      temp.renameSync(_file.path);
    } catch (e) {
      debugPrint('proactive: could not save: $e');
    }
  }
}
