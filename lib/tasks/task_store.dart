import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'task.dart';

/// The task list the app owns. The guest reads it through the tasks extension
/// and writes only to the command file the controller drains.
///
/// Retention, applied on every write and on load, so the file cannot grow
/// without bound:
/// - the newest [maxFinished] finished tasks (done, blocked, failed) are kept;
///   older ones fall off the end;
/// - every result keeps its tail in [maxResult] characters;
/// - an open task (todo, running or waiting) is never dropped for age. Open
///   tasks are the user's own list, and it is bounded by how many there are,
///   not by history.
class TaskStore extends ChangeNotifier {
  TaskStore({required Directory dataDir}) : _directory = dataDir;

  /// History, not a log. Older finished tasks are dropped before the file is
  /// written; the newest [maxFinished] stay readable.
  static const maxFinished = 20;

  /// A result's tail, which is where a subagent's conclusion is.
  static const maxResult = 2000;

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
      // A file written before retention is bounded shrinks here, so a bloated
      // list from an older build does not stay bloated until the next write.
      if (_trim()) _save();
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

  /// Removes every task in [ids] and writes once. The caller decides what is
  /// safe to drop; the store only takes it out of the list.
  void removeAll(Iterable<String> ids) {
    final drop = ids.toSet();
    final before = _tasks.length;
    _tasks.removeWhere((task) => drop.contains(task.id));
    if (_tasks.length == before) return;
    _save();
    notifyListeners();
  }

  /// Applies retention and says whether anything changed, so a load can write
  /// the smaller list back. Newest first, which is the order the screen reads.
  bool _trim() {
    var changed = false;
    _tasks.sort((a, b) => b.createdAt.compareTo(a.createdAt));
    for (final task in _tasks) {
      final result = task.result;
      if (result != null && result.length > maxResult) {
        // Exactly [maxResult] with the marker, so the next trim is a no-op and
        // repeated saves cannot keep eating a character.
        task.result = '…${result.substring(result.length - maxResult + 1)}';
        changed = true;
      }
    }
    var finished = 0;
    for (var i = 0; i < _tasks.length;) {
      if (!_tasks[i].status.isFinished) {
        i++;
        continue;
      }
      finished++;
      if (finished > maxFinished) {
        _tasks.removeAt(i);
        changed = true;
        continue;
      }
      i++;
    }
    return changed;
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
