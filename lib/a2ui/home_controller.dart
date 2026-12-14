import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'pocket_catalog.dart';

/// The agent-owned Home surface, read from the workspace file the render_home
/// extension writes. The A2UI processor validates the components; this only
/// bounds the file and pins the surface and catalog the app can render.
class HomeController extends ChangeNotifier {
  HomeController({required Directory dataDir}) : _directory = dataDir;

  static const maxBytes = 256 * 1024;
  static const maxMessages = 100;

  final Directory _directory;
  List<Map<String, Object?>> _messages = const [];
  int _revision = 0;
  String? _error;
  int? _hash;

  List<Map<String, Object?>> get messages => _messages;
  int get revision => _revision;
  bool get isEmpty => _messages.isEmpty;
  String? get error => _error;

  File get _file => File('${_directory.path}/workspace/.pocket/home.json');

  Future<void> load() async {
    try {
      final file = _file;
      if (!file.existsSync()) {
        _hash = null;
        _messages = const [];
        _error = null;
        _revision++;
        notifyListeners();
        return;
      }
      final bytes = file.readAsBytesSync();
      _apply(bytes, bytes.length);
    } catch (e) {
      _fail(e);
    }
  }

  /// A cheap poll while the app is open: Chat can write Home without a tab
  /// switch, and the preview needs the new board.
  ///
  /// The hash, not the stat, is the change signal: the guest can rewrite the
  /// board with the same length inside the filesystem's mtime tick, which the
  /// old size+modified comparison missed. An unchanged file costs one read and
  /// no decode.
  Future<void> reloadIfChanged() async {
    try {
      final file = _file;
      if (!file.existsSync()) {
        if (_messages.isNotEmpty) await load();
        return;
      }
      final bytes = file.readAsBytesSync();
      if (_hash != null && _hash == _fnv(bytes)) return;
      _apply(bytes, bytes.length);
    } catch (e) {
      _fail(e);
    }
  }

  void _apply(Uint8List bytes, int size) {
    _hash = _fnv(bytes);
    if (size > maxBytes) {
      _error = 'Home surface is too large';
      notifyListeners();
      return;
    }
    final decoded = jsonDecode(utf8.decode(bytes));
    if (decoded is! List) {
      _error = 'Home surface is not a list';
      notifyListeners();
      return;
    }
    final messages = decoded
        .whereType<Map>()
        .take(maxMessages)
        .map((entry) => _normalize(Map<String, Object?>.from(entry)))
        .toList(growable: false);
    final hasBoard = messages.any((message) {
      final update = message['updateComponents'];
      if (update is Map) {
        final components = update['components'];
        return components is List && components.isNotEmpty;
      }
      return false;
    });
    if (!hasBoard) {
      _messages = const [];
      _error = 'Home surface has no components';
      _revision++;
      notifyListeners();
      return;
    }
    _messages = messages;
    _error = null;
    _revision++;
    notifyListeners();
  }

  void _fail(Object e) {
    _error = 'Home surface could not be read';
    debugPrint('home: $e');
    notifyListeners();
  }

  /// 32-bit FNV-1a: cheap enough to run on every 2-second poll.
  static int _fnv(List<int> bytes) {
    var hash = 0x811c9dc5;
    for (final byte in bytes) {
      hash = ((hash ^ byte) * 0x01000193) & 0xffffffff;
    }
    return hash;
  }

  /// The guest writes this file, so the surface and catalog are app decisions,
  /// not the agent's. A wrong id would render a blank page with no explanation.
  Map<String, Object?> _normalize(Map<String, Object?> message) {
    final create = message['createSurface'];
    if (create is Map) {
      return {
        ...message,
        'version': '1.0',
        'createSurface': {
          ...Map<String, Object?>.from(create),
          'surfaceId': 'home',
          'catalogId': pocketCatalogId,
        },
      };
    }
    final update = message['updateComponents'];
    if (update is Map) {
      return {
        ...message,
        'version': '1.0',
        'updateComponents': {
          ...Map<String, Object?>.from(update),
          'surfaceId': 'home',
        },
      };
    }
    return message;
  }

  /// Drops the question card that raised an action, so an answered question
  /// leaves the board at once instead of waiting for the agent to rewrite it.
  /// The file is untouched: the next board replaces what the app renders.
  void dismissAnsweredQuestion(String sourceComponentId) {
    final components = <String, Map<String, Object?>>{};
    for (final message in _messages) {
      for (final component in _componentsOf(message)) {
        final id = component['id'];
        if (id is String) components[id] = component;
      }
    }
    final parents = <String, String>{};
    for (final entry in components.entries) {
      for (final field in entry.value.keys) {
        // A component's own id is not a reference to itself: counting it made
        // a root-column action its own parent and looped forever.
        if (field == 'id') continue;
        final value = entry.value[field];
        if (value is String && components.containsKey(value)) {
          parents.putIfAbsent(value, () => entry.key);
        } else if (value is List) {
          for (final item in value) {
            if (item is String && components.containsKey(item)) {
              parents.putIfAbsent(item, () => entry.key);
            }
          }
        }
      }
    }
    String? card;
    final seen = <String>{};
    for (String? id = sourceComponentId;
        id != null && components.containsKey(id) && seen.add(id);
        id = parents[id]) {
      if (components[id]?['component'] == 'QuestionCard') {
        card = id;
        break;
      }
    }
    if (card == null) return;
    _messages = [
      for (final message in _messages) _without(message, card),
    ];
    _revision++;
    notifyListeners();
  }

  static Iterable<Map<String, Object?>> _componentsOf(
    Map<String, Object?> message,
  ) {
    final update = message['updateComponents'];
    final components = update is Map ? update['components'] : null;
    if (components is! List) return const [];
    return components
        .whereType<Map>()
        .map(Map<String, Object?>.from)
        .toList(growable: false);
  }

  /// One update envelope with [removed] gone and every reference to it gone.
  Map<String, Object?> _without(Map<String, Object?> message, String removed) {
    final update = message['updateComponents'];
    final components = update is Map ? update['components'] : null;
    if (update is! Map || components is! List) return message;
    final kept = <Object?>[];
    for (final entry in components) {
      if (entry is! Map) {
        kept.add(entry);
        continue;
      }
      final copy = Map<String, Object?>.from(entry);
      if (copy['id'] == removed) continue;
      for (final key in copy.keys.toList()) {
        final value = copy[key];
        if (value == removed) {
          copy.remove(key);
        } else if (value is List && value.contains(removed)) {
          copy[key] = [
            for (final item in value)
              if (item != removed) item,
          ];
        }
      }
      kept.add(copy);
    }
    return {
      ...message,
      'updateComponents': {
        ...Map<String, Object?>.from(update),
        'components': kept,
      },
    };
  }

  Future<void> clear() async {
    try {
      if (_file.existsSync()) _file.deleteSync();
    } on FileSystemException {
      // Already gone is the desired state.
    }
    _hash = null;
    _messages = const [];
    _error = null;
    _revision++;
    notifyListeners();
  }
}
