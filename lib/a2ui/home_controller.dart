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

  List<Map<String, Object?>> get messages => _messages;
  int get revision => _revision;
  bool get isEmpty => _messages.isEmpty;
  String? get error => _error;

  File get _file => File('${_directory.path}/workspace/.pocket/home.json');

  Future<void> load() async {
    try {
      final file = _file;
      if (!file.existsSync()) {
        _messages = const [];
        _error = null;
        _revision++;
        notifyListeners();
        return;
      }
      if (file.lengthSync() > maxBytes) {
        _error = 'Home surface is too large';
        notifyListeners();
        return;
      }
      final decoded = jsonDecode(file.readAsStringSync());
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
        if (update is! Map) return false;
        final components = update['components'];
        return components is List && components.isNotEmpty;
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
    } catch (e) {
      _error = 'Home surface could not be read';
      debugPrint('home: $e');
      notifyListeners();
    }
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

  Future<void> clear() async {
    try {
      if (_file.existsSync()) _file.deleteSync();
    } on FileSystemException {
      // Already gone is the desired state.
    }
    _messages = const [];
    _error = null;
    _revision++;
    notifyListeners();
  }
}
