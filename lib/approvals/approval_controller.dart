import 'dart:async';

import 'package:flutter/foundation.dart';

import 'approval_types.dart';
import 'permission_store.dart';

class _PendingEntry {
  _PendingEntry(this.request) : completer = Completer<ApprovalDecision>();

  final ApprovalRequest request;
  final Completer<ApprovalDecision> completer;
}

/// The queue of calls waiting for the user's decision.
class ApprovalController extends ChangeNotifier {
  ApprovalController({
    required this.rules,
    this.onPending,
    this.onResolved,
  });

  final PermissionStore rules;
  void Function(ApprovalRequest request)? onPending;
  void Function(String id)? onResolved;

  final List<_PendingEntry> _entries = [];
  bool _disposed = false;
  static int _fallbackSeq = 0;

  List<ApprovalRequest> get pending =>
      List.unmodifiable(_entries.map((entry) => entry.request));

  ApprovalRequest? get current =>
      _entries.isEmpty ? null : _entries.first.request;

  ApprovalRequest? byId(String id) {
    for (final entry in _entries) {
      if (entry.request.id == id) return entry.request;
    }
    return null;
  }

  Future<ApprovalDecision> ask(ApprovalRequest request) {
    if (_disposed) return Future.value(ApprovalDecision.deny);
    final entry = _PendingEntry(request);
    _entries.add(entry);
    _notify();
    onPending?.call(request);
    return entry.completer.future;
  }

  bool allow(String id) {
    final entry = _take(id);
    if (entry == null) return false;
    _notify();
    if (!entry.completer.isCompleted) {
      entry.completer.complete(ApprovalDecision.allow);
    }
    onResolved?.call(id);
    return true;
  }

  Future<bool> alwaysAllow(String id) async {
    final entry = _take(id);
    if (entry == null) return false;
    _notify();
    final rule =
        entry.request.suggestedRule ?? _fallbackRule(entry.request);
    try {
      await rules.add(rule);
    } catch (e) {
      debugPrint('approvals: could not save rule: $e');
    }
    if (!entry.completer.isCompleted) {
      entry.completer.complete(ApprovalDecision.allowAlways);
    }
    onResolved?.call(id);
    return true;
  }

  bool cancelIds(Iterable<String> ids) {
    final wanted = ids.toSet();
    return cancelWhere((request) => wanted.contains(request.id));
  }

  bool cancelForTask(String taskId) =>
      cancelWhere((request) => request.taskId == taskId);

  bool cancelOrigin(String origin) =>
      cancelWhere((request) => request.origin == origin);

  bool cancelWhere(bool Function(ApprovalRequest request) test) {
    final removed = <_PendingEntry>[];
    _entries.removeWhere((entry) {
      if (!test(entry.request)) return false;
      removed.add(entry);
      return true;
    });
    if (removed.isEmpty) return false;
    _notify();
    for (final entry in removed) {
      if (!entry.completer.isCompleted) {
        entry.completer.complete(ApprovalDecision.deny);
      }
      onResolved?.call(entry.request.id);
    }
    return true;
  }

  void clear() {
    cancelWhere((_) => true);
  }

  bool hasPendingForTask(String taskId) =>
      _entries.any((entry) => entry.request.taskId == taskId);

  bool hasPendingForOrigin(String origin) =>
      _entries.any((entry) => entry.request.origin == origin);

  _PendingEntry? _take(String id) {
    for (var i = 0; i < _entries.length; i++) {
      if (_entries[i].request.id == id) return _entries.removeAt(i);
    }
    return null;
  }

  ApprovalRule _fallbackRule(ApprovalRequest request) => ApprovalRule(
    id: 'r-${DateTime.now().microsecondsSinceEpoch}-${_fallbackSeq++}',
    tool: request.tool,
    scope: '*',
    label: 'Allow ${request.tool}',
  );

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    final entries = List<_PendingEntry>.from(_entries);
    _entries.clear();
    for (final entry in entries) {
      if (!entry.completer.isCompleted) {
        entry.completer.complete(ApprovalDecision.deny);
      }
      onResolved?.call(entry.request.id);
    }
    super.dispose();
  }
}
