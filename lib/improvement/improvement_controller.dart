import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../memory/memory_store.dart';
import '../settings/app_settings.dart';
import '../skills/skill_store.dart';
import '../tasks/task_store.dart';
import 'improvement_prompt.dart';
import 'improvement_proposal.dart';
import 'improvement_runner.dart';
import 'improvement_store.dart';
import 'improvement_validator.dart';

export 'improvement_prompt.dart';
export 'improvement_proposal.dart';
export 'improvement_runner.dart';
export 'improvement_store.dart';
export 'improvement_validator.dart';

final _chatSignal = RegExp(
  r'\b(remember|forget|actually|correction|wrong)\b',
  caseSensitive: false,
);

/// True when a Chat digest contains a deterministic signal worth an improvement
/// pass: a memory request or an explicit correction.
bool hasImprovementSignal(String digest) => _chatSignal.hasMatch(digest);

/// Owns the improvement loop: drains guest proposals, applies low-risk memory
/// changes, stages the rest for Chat approval, and carries out approve, reject
/// and undo commands.
class ImprovementController extends ChangeNotifier {
  ImprovementController({
    required this.settings,
    this.memory,
    this.skills,
    this.tasks,
    this.chatDigest,
    this.onPost,
    ImprovementRunner? runner,
    ImprovementStore? store,
  })  : store = store ?? ImprovementStore(dataDir: settings.dataDir),
        _runner =
            runner ??
            ImprovementRunner(
              settings: settings,
              memory: memory,
              skills: skills,
            ) {
    this.store.addListener(notifyListeners);
  }

  final AppSettings settings;
  final MemoryStore? memory;
  final SkillStore? skills;
  final TaskStore? tasks;
  final String Function()? chatDigest;
  final void Function(String text)? onPost;
  final ImprovementStore store;
  final ImprovementRunner _runner;

  /// One improvement turn per isolate at a time: Shell and a WorkManager
  /// callback share the isolate when the app is open.
  static bool _active = false;

  bool _running = false;
  bool _cancelled = false;
  String? _status;
  int _sequence = 0;

  bool get running => _running;
  String? get status => _status;

  File get _inbox =>
      File('${settings.dataDir.path}/workspace/.pocket/improvement-inbox.jsonl');
  File get _commands =>
      File('${settings.dataDir.path}/workspace/.pocket/improvement-commands.jsonl');

  @override
  void dispose() {
    store.removeListener(notifyListeners);
    super.dispose();
  }

  Future<void> load() async {
    await store.load();
    notifyListeners();
  }

  Future<void> cancel() async {
    _cancelled = true;
    await _runner.cancel();
  }

  Future<void> maybeRun({String trigger = 'scheduled'}) async {
    if (_running || _active) return;
    _running = true;
    _active = true;
    _cancelled = false;
    notifyListeners();
    try {
      await store.load();
      await _maybeRun(trigger);
    } finally {
      _running = false;
      _active = false;
      notifyListeners();
    }
  }

  Future<void> _maybeRun(String trigger) async {
    final digest = _digest();
    if (trigger == 'chat') {
      if (!hasImprovementSignal(digest)) return;
    } else if (trigger == 'scheduled') {
      if (!store.isDue(DateTime.now())) return;
    } else if (trigger != 'manual') {
      return;
    }
    if (!settings.hasKey || reviewModelOrChat(settings).isEmpty) return;

    _status = 'Reviewing recent activity…';
    notifyListeners();
    final memories = memory != null && memory!.rememberAcrossChats
        ? memory!.entries
        : const <MemoryEntry>[];
    final customSkills = skills?.catalog
            .where((skill) => !skill.bundled && !skill.system)
            .toList(growable: false) ??
        const <Skill>[];
    final prompt = buildImprovementPrompt(
      trigger: trigger,
      memories: memories,
      customSkills: customSkills,
      recentTasks: tasks?.list ?? const [],
      chatDigest: digest,
      lastOutcome: store.lastOutcome,
    );
    String result;
    try {
      result = await _runner.run(prompt);
    } catch (e) {
      debugPrint('improvement: $e');
      result = 'failed';
    }
    if (_cancelled) {
      _status = 'Cancelled.';
      return;
    }

    final proposals = await drainInbox();
    final applied = proposals
        .where((proposal) => proposal.status == ImprovementStatus.applied)
        .toList(growable: false);
    final staged = proposals
        .where((proposal) => proposal.status == ImprovementStatus.pending)
        .toList(growable: false);
    if (onPost != null) {
      for (final proposal in applied) {
        onPost!(_message(proposal, applied: true));
      }
      for (final proposal in staged) {
        onPost!(_message(proposal, applied: false));
      }
      if (staged.isNotEmpty) store.markAnnounced(staged);
    }

    final outcome = switch (result) {
      'unavailable' => 'unavailable',
      'failed' => 'failed',
      _ when applied.isEmpty && staged.isEmpty => 'nothing',
      _ => '${applied.length} applied, ${staged.length} pending',
    };
    await store.recordRun(outcome: outcome);
    _status = switch (result) {
      'unavailable' => 'Add an API key and install the runtime to use improvements.',
      'failed' => 'The improvement run failed.',
      _ when applied.isEmpty && staged.isEmpty => 'No improvements proposed.',
      _ => '${applied.length} applied, ${staged.length} awaiting approval.',
    };
  }

  /// Claims and applies proposals appended to the guest inbox. Malformed lines
  /// cost one line, never the batch. Returns proposals created by this drain.
  Future<List<ImprovementProposal>> drainInbox() async {
    final lines = _claim(_inbox);
    if (lines.isEmpty) return const [];
    final created = <ImprovementProposal>[];
    for (final line in lines) {
      if (line.trim().isEmpty) continue;
      try {
        final decoded = jsonDecode(line);
        if (decoded is! Map) continue;
        final proposal = _ingest(Map<String, Object?>.from(decoded));
        if (proposal != null) created.add(proposal);
      } catch (_) {
        // One malformed line costs one proposal, not the batch.
      }
    }
    return created;
  }

  /// Claims and applies approval, rejection and undo commands from Chat.
  Future<void> drainCommands() async {
    await store.load();
    final lines = _claim(_commands);
    if (lines.isEmpty) return;
    for (final line in lines) {
      if (line.trim().isEmpty) continue;
      try {
        final decoded = jsonDecode(line);
        if (decoded is! Map) continue;
        final command = Map<String, Object?>.from(decoded);
        final id = command['id'];
        final decision = command['decision'];
        if (id is! String || decision is! String) continue;
        _applyCommand(id, decision);
      } catch (_) {
        // One malformed line costs one command, not the batch.
      }
    }
  }

  /// Posts every pending proposal not yet announced in Chat, once.
  Future<void> announcePending() async {
    final post = onPost;
    if (post == null) return;
    await store.load();
    final pending = store.unannouncedPending;
    if (pending.isEmpty) return;
    for (final proposal in pending) {
      post(_message(proposal, applied: false));
    }
    store.markAnnounced(pending);
  }

  ImprovementProposal? _ingest(Map<String, Object?> json) {
    final proposal = _fromLine(json);
    if (proposal == null) return null;
    if (proposal.isMemory && (memory == null || !memory!.rememberAcrossChats)) {
      proposal
        ..status = ImprovementStatus.rejected
        ..outcome = 'Memory is off.';
      store.upsert(proposal);
      return proposal;
    }
    final error = ImprovementValidator.validate(
      proposal: proposal,
      memories: memory?.entries ?? const [],
      skills: skills?.catalog ?? const [],
    );
    if (error != null) {
      proposal
        ..status = ImprovementStatus.rejected
        ..outcome = error;
      store.upsert(proposal);
      return proposal;
    }
    if (proposal.isMemory && proposal.action != ImprovementAction.remove) {
      final applyError = _applyMemory(proposal);
      if (applyError != null) {
        proposal
          ..status = ImprovementStatus.rejected
          ..outcome = applyError;
      } else {
        proposal
          ..status = ImprovementStatus.applied
          ..outcome = null;
      }
    } else {
      proposal.status = ImprovementStatus.pending;
    }
    store.upsert(proposal);
    return proposal;
  }

  ImprovementProposal? _fromLine(Map<String, Object?> json) {
    final kindName = json['kind'];
    final actionName = json['action'];
    ImprovementKind? kind;
    for (final value in ImprovementKind.values) {
      if (value.name == kindName) kind = value;
    }
    ImprovementAction? action;
    for (final value in ImprovementAction.values) {
      if (value.name == actionName) action = value;
    }
    if (kind == null || action == null) return null;
    String? stringOf(Object? value) {
      if (value is! String) return null;
      final trimmed = value.trim();
      return trimmed.isEmpty ? null : trimmed;
    }

    final at = DateTime.tryParse((json['at'] ?? '').toString()) ?? DateTime.now();
    return ImprovementProposal(
      id: _nextId(),
      kind: kind,
      action: action,
      reason: stringOf(json['reason']) ?? '',
      createdAt: at,
      targetId: stringOf(json['id']),
      text: stringOf(json['text']),
      category: memoryKindByName(json['category']),
      name: stringOf(json['name']),
      description: json['description'] is String ? (json['description'] as String).trim() : null,
      body: json['body'] is String ? (json['body'] as String).trim() : null,
    );
  }

  String _nextId() =>
      'imp-${DateTime.now().microsecondsSinceEpoch}-${_sequence++}';

  String? _applyMemory(ImprovementProposal proposal) {
    final store = memory;
    if (store == null) return 'Memory is unavailable.';
    if (!store.rememberAcrossChats) return 'Memory is off.';
    switch (proposal.action) {
      case ImprovementAction.add:
        final entry = store.add(
          proposal.text ?? '',
          kind: proposal.category ?? MemoryKind.about,
          source: MemorySource.improvement,
          at: proposal.createdAt,
        );
        if (entry == null) return 'Could not add the memory.';
        proposal.targetId = entry.id;
        return null;
      case ImprovementAction.update:
        if (proposal.targetId == null) return 'A memory id is required.';
        if (!store.entries.any((entry) => entry.id == proposal.targetId)) {
          return 'Unknown memory id.';
        }
        store.update(
          proposal.targetId!,
          text: proposal.text,
          kind: proposal.category,
        );
        return null;
      case ImprovementAction.remove:
        if (proposal.targetId == null) return 'A memory id is required.';
        store.remove(proposal.targetId!);
        return null;
    }
  }

  String? _applySkill(ImprovementProposal proposal) {
    final store = skills;
    if (store == null) return 'Skills are unavailable.';
    switch (proposal.action) {
      case ImprovementAction.add:
        final skill = store.addCustom(
          name: proposal.targetId ?? proposal.name ?? '',
          description: proposal.description ?? '',
          body: proposal.body ?? '',
        );
        if (skill == null) return 'Could not add the skill.';
        proposal.targetId = skill.id;
        return null;
      case ImprovementAction.update:
        final id = proposal.targetId;
        if (id == null) return 'A skill id is required.';
        store.updateCustom(
          id,
          description: proposal.description,
          body: proposal.body,
        );
        final updated = store.catalog.where((skill) => skill.id == id);
        if (updated.isEmpty ||
            updated.first.description != proposal.description ||
            updated.first.body != proposal.body) {
          return 'Could not update the skill.';
        }
        return null;
      case ImprovementAction.remove:
        final id = proposal.targetId;
        if (id == null) return 'A skill id is required.';
        store.removeCustom(id);
        if (store.catalog.any((skill) => skill.id == id)) {
          return 'Could not remove the skill.';
        }
        return null;
    }
  }

  String? _applyProposal(ImprovementProposal proposal) {
    final error = ImprovementValidator.validate(
      proposal: proposal,
      memories: memory?.entries ?? const [],
      skills: skills?.catalog ?? const [],
    );
    if (error != null) return error;
    final applyError = proposal.isMemory ? _applyMemory(proposal) : _applySkill(proposal);
    if (applyError != null) return applyError;
    proposal
      ..status = ImprovementStatus.applied
      ..outcome = null;
    return null;
  }

  bool _undo(ImprovementProposal proposal) {
    if (!proposal.isMemory || proposal.status != ImprovementStatus.applied) {
      return false;
    }
    final memoryStore = memory;
    if (memoryStore == null) return false;
    switch (proposal.action) {
      case ImprovementAction.add:
        if (proposal.targetId != null) memoryStore.remove(proposal.targetId!);
        break;
      case ImprovementAction.update:
        final id = proposal.targetId;
        final text = proposal.previous['text'];
        if (id == null || text is! String) return false;
        if (!memoryStore.entries.any((entry) => entry.id == id)) return false;
        memoryStore.update(
          id,
          text: text,
          kind: memoryKindByName(proposal.previous['kind']),
        );
        break;
      case ImprovementAction.remove:
        final text = proposal.previous['text'];
        if (text is! String) return false;
        final restored = memoryStore.add(
          text,
          kind: memoryKindByName(proposal.previous['kind']) ?? MemoryKind.about,
          source: MemorySource.improvement,
        );
        if (restored == null) {
          final exists = memoryStore.entries
              .any((entry) => entry.text.toLowerCase() == text.trim().toLowerCase());
          if (!exists) return false;
        }
        break;
    }
    proposal
      ..status = ImprovementStatus.undone
      ..outcome = null;
    store.upsert(proposal);
    return true;
  }

  void _applyCommand(String id, String decision) {
    final proposal = store.byId(id);
    if (proposal == null) return;
    switch (decision) {
      case 'approve':
        if (!proposal.isPending) return;
        final error = _applyProposal(proposal);
        if (error != null) {
          proposal
            ..status = ImprovementStatus.rejected
            ..outcome = error;
        }
        store.upsert(proposal);
        break;
      case 'reject':
        if (!proposal.isPending) return;
        proposal.status = ImprovementStatus.rejected;
        store.upsert(proposal);
        break;
      case 'undo':
        if (proposal.status != ImprovementStatus.applied) return;
        _undo(proposal);
        break;
    }
  }

  String _digest() {
    try {
      return chatDigest?.call() ?? '';
    } catch (_) {
      return '';
    }
  }

  List<String> _claim(File file) {
    if (!file.existsSync()) return const [];
    final claimed = File('${file.path}.drain');
    try {
      file.renameSync(claimed.path);
    } on FileSystemException {
      return const [];
    }
    try {
      return claimed.readAsLinesSync();
    } on FileSystemException catch (e) {
      debugPrint('improvement: could not read drain: $e');
      return const [];
    } finally {
      try {
        if (claimed.existsSync()) claimed.deleteSync();
      } on FileSystemException catch (_) {
        // A leftover drain file is overwritten by the next claim.
      }
    }
  }

  String _message(ImprovementProposal proposal, {required bool applied}) {
    final prefix = applied ? 'Improvement applied' : 'Improvement needs approval';
    return '$prefix (${proposal.id}): ${_changeSummary(proposal)}';
  }

  String _changeSummary(ImprovementProposal proposal) {
    switch (proposal.kind) {
      case ImprovementKind.memory:
        final oldText = _clip(proposal.previous['text']?.toString() ?? '');
        final newText = _clip(proposal.text ?? '');
        switch (proposal.action) {
          case ImprovementAction.add:
            return 'memory add "$newText"';
          case ImprovementAction.update:
            return 'memory update ${proposal.targetId}: "$oldText" → "$newText"';
          case ImprovementAction.remove:
            return 'memory remove ${proposal.targetId}: "$oldText"';
        }
      case ImprovementKind.skill:
        final oldDescription = _clip(proposal.previous['description']?.toString() ?? '');
        final newDescription = _clip(proposal.description ?? '');
        switch (proposal.action) {
          case ImprovementAction.add:
            return 'skill add ${proposal.targetId}: $newDescription';
          case ImprovementAction.update:
            return oldDescription == newDescription
                ? 'skill update ${proposal.targetId}: body changed'
                : 'skill update ${proposal.targetId}: "$oldDescription" → "$newDescription"';
          case ImprovementAction.remove:
            return 'skill remove ${proposal.targetId}: $oldDescription';
        }
    }
  }

  String _clip(String value) {
    final clean = value.replaceAll(RegExp(r'\s+'), ' ').trim();
    return clean.length <= 120 ? clean : '${clean.substring(0, 119)}…';
  }
}
