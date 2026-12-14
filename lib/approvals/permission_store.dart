import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'approval_types.dart';

/// Remembered approval rules, persisted as a small JSON list.
class PermissionStore extends ChangeNotifier {
  PermissionStore({required Directory dataDir}) : _directory = dataDir;

  final Directory _directory;
  final List<ApprovalRule> _rules = [];

  File get _file => File('${_directory.path}/permissions.json');

  List<ApprovalRule> get rules => List.unmodifiable(_rules);

  Future<void> load() async {
    try {
      final file = _file;
      if (!file.existsSync()) return;
      final decoded = jsonDecode(file.readAsStringSync());
      if (decoded is! List) return;
      _rules
        ..clear()
        ..addAll(
          decoded
              .whereType<Map>()
              .map(
                (json) =>
                    ApprovalRule.fromJson(Map<String, Object?>.from(json)),
              )
              .whereType<ApprovalRule>(),
        );
      notifyListeners();
    } catch (e) {
      debugPrint('approvals: could not load: $e');
    }
  }

  /// The first remembered rule that matches this call.
  ApprovalRule? match(String tool, Map<String, Object?> args) {
    for (final rule in _rules) {
      if (rule.matches(tool, args)) return rule;
    }
    return null;
  }

  /// Adds or replaces the rule with the same tool and scope.
  Future<void> add(ApprovalRule rule) async {
    final index = _rules.indexWhere(
      (existing) => existing.tool == rule.tool && existing.scope == rule.scope,
    );
    if (index == -1) {
      _rules.add(rule);
    } else {
      _rules[index] = rule;
    }
    _save();
    notifyListeners();
  }

  Future<void> remove(String id) async {
    final before = _rules.length;
    _rules.removeWhere((rule) => rule.id == id);
    if (_rules.length == before) return;
    _save();
    notifyListeners();
  }

  void _save() {
    try {
      final file = _file;
      file.parent.createSync(recursive: true);
      final temp = File('${file.path}.tmp');
      temp.writeAsStringSync(
        const JsonEncoder.withIndent('  ').convert([
          for (final rule in _rules) rule.toJson(),
        ]),
      );
      temp.renameSync(file.path);
    } catch (e) {
      debugPrint('approvals: could not save: $e');
    }
  }
}
