import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'task.dart';

/// The task list the app owns. The guest reads it through the tasks extension
/// and writes only to the command file the controller drains.
class TaskStore extends ChangeNotifier {
  TaskStore({required Directory dataDir}) : _directory = dataDir;

  /// A list the user can still read. Anything older falls off the end.
  static const maxTasks = 100;

  final Directory _directory;
  final List<Task> _tasks = [];

  File get _file =>
      File('${_directory.path}/workspace/.pocket/tasks.json');

  /// Newest first, which is the order the Tasks screen reads.
  List<Task> get list {
    final sorted = [..._tasks]
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return List.unmodifiable(sorted);
  }

  Task? byId(String id) {
    for (final task in _tasks) {
      if (task.id == id) return task;
    }
    return null;
  }

  Future<void> load() async {
    try {
      final file = _file;
      if (!file.existsSync()) return;
      final decoded = jsonDecode(file.readAsStringSync());
      if (decoded is! List) return;
      _tasks
        ..clear()
        ..addAll(
          decoded
              .whereType<Map>()
              .map((json) => Task.fromJson(Map<String, Object?>.from(json)))
              .whereType<Task>(),
        );
      _trim();
    } catch (e) {
      debugPrint('tasks: could not load: $e');
    }
  }

  /// Adds or replaces one task and writes the whole list. The list is small and
  /// the write is atomic, so a crash costs the last change, not the file.
  void upsert(Task task) {
    final index = _tasks.indexWhere((existing) => existing.id == task.id);
    if (index == -1) {
      _tasks.add(task);
    } else {
      _tasks[index] = task;
    }
    _trim();
    _save();
    notifyListeners();
  }

  void _trim() {
    _tasks.sort((a, b) => b.createdAt.compareTo(a.createdAt));
    while (_tasks.length > maxTasks) {
      _tasks.removeLast();
    }
  }

  void _save() {
    try {
      final file = _file;
      file.parent.createSync(recursive: true);
      final temp = File('${file.path}.tmp');
      temp.writeAsStringSync(const JsonEncoder.withIndent('  ').convert([
        for (final task in _tasks) task.toJson(),
      ]));
      temp.renameSync(file.path);
    } catch (e) {
      debugPrint('tasks: could not save: $e');
    }
  }
}
