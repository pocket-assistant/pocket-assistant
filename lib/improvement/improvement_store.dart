import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'improvement_proposal.dart';

/// App-support history for the improvement loop: the last run and a bounded
/// list of proposals, including pending ones awaiting Chat approval.
class ImprovementStore extends ChangeNotifier {
  ImprovementStore({required this.dataDir});

  static const _fileName = 'improvement.json';
  static const maxProposals = 50;
  static const runInterval = Duration(hours: 24);

  final Directory dataDir;
  final List<ImprovementProposal> _proposals = [];

  DateTime? lastRunAt;
  String? lastOutcome;

  List<ImprovementProposal> get proposals => List.unmodifiable(_proposals);
  List<ImprovementProposal> get pending =>
      _proposals.where((proposal) => proposal.isPending).toList(growable: false);
  List<ImprovementProposal> get unannouncedPending => _proposals
      .where((proposal) => proposal.isPending && !proposal.announced)
      .toList(growable: false);

  File get _file => File('${dataDir.path}/$_fileName');

  ImprovementProposal? byId(String id) {
    for (final proposal in _proposals) {
      if (proposal.id == id) return proposal;
    }
    return null;
  }

  bool isDue(DateTime now) {
    final last = lastRunAt;
    return last == null || now.difference(last) >= runInterval;
  }

  Future<void> load() async {
    try {
      final file = _file;
      if (!file.existsSync()) return;
      final decoded = jsonDecode(file.readAsStringSync());
      if (decoded is! Map) return;
      lastRunAt = DateTime.tryParse((decoded['lastRunAt'] ?? '').toString());
      lastOutcome = decoded['lastOutcome'] as String?;
      final raw = decoded['proposals'];
      if (raw is List) {
        _proposals
          ..clear()
          ..addAll(raw
              .whereType<Map>()
              .map((json) => ImprovementProposal.fromJson(Map<String, Object?>.from(json)))
              .whereType<ImprovementProposal>());
        _trim();
      }
    } catch (e) {
      debugPrint('improvement: could not load: $e');
    }
    notifyListeners();
  }

  /// Adds or replaces one proposal and writes the store. Newest first.
  void upsert(ImprovementProposal proposal) {
    final index = _proposals.indexWhere((existing) => existing.id == proposal.id);
    if (index == -1) {
      _proposals.insert(0, proposal);
    } else {
      _proposals[index] = proposal;
    }
    _trim();
    _save();
    notifyListeners();
  }

  void markAnnounced(Iterable<ImprovementProposal> proposals) {
    var changed = false;
    for (final proposal in proposals) {
      if (!proposal.announced) {
        proposal.announced = true;
        changed = true;
      }
    }
    if (!changed) return;
    _save();
    notifyListeners();
  }

  Future<void> recordRun({required String outcome, DateTime? at}) async {
    lastRunAt = at ?? DateTime.now();
    lastOutcome = outcome;
    notifyListeners();
    await _saveAsync();
  }

  void _trim() {
    if (_proposals.length <= maxProposals) return;
    _proposals.sort((a, b) => b.createdAt.compareTo(a.createdAt));
    _proposals.removeRange(maxProposals, _proposals.length);
  }

  void _save() {
    try {
      dataDir.createSync(recursive: true);
      final temp = File('${_file.path}.tmp');
      temp.writeAsStringSync(jsonEncode(_toJson()));
      temp.renameSync(_file.path);
    } catch (e) {
      debugPrint('improvement: could not save: $e');
    }
  }

  Future<void> _saveAsync() async => _save();

  Map<String, Object?> _toJson() => {
        if (lastRunAt != null) 'lastRunAt': lastRunAt!.toIso8601String(),
        if (lastOutcome != null) 'lastOutcome': lastOutcome,
        'proposals': [for (final proposal in _proposals) proposal.toJson()],
      };
}
