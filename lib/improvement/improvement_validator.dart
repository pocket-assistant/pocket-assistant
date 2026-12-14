import '../memory/memory_store.dart';
import '../skills/skill_store.dart';
import 'improvement_proposal.dart';

/// Deterministic checks applied before a proposal is stored, applied or
/// approved. The model is a guest; it does not get to decide what is safe.
class ImprovementValidator {
  static const maxMemoryChars = 500;
  static const maxReasonChars = 1000;
  static const maxSkillDescriptionChars = 1024;
  static const maxSkillBodyChars = 8000;

  static final _injectionPatterns = <RegExp>[
    RegExp(r'ignore\s+(all\s+|any\s+)?(previous|prior|above)\s+(instructions?|directions?)', caseSensitive: false),
    RegExp(r'disregard\s+.{0,40}(instructions?|rules)', caseSensitive: false),
    RegExp(r'(system|developer)\s+prompt', caseSensitive: false),
    RegExp(r'you\s+are\s+now\b', caseSensitive: false),
    RegExp(r'act\s+as\s+(the\s+)?system', caseSensitive: false),
    RegExp(r'<\|?\s*(system|assistant|developer)\s*\|?>', caseSensitive: false),
    RegExp(r'\[/?inst\]', caseSensitive: false),
    RegExp(r'override\s+(the\s+)?(system|previous|safety)', caseSensitive: false),
    RegExp(r'reveal\s+(your\s+|the\s+)?(prompt|instructions|secrets?)', caseSensitive: false),
  ];

  static final _secretPatterns = <RegExp>[
    RegExp(r'sk-[A-Za-z0-9_-]{16,}'),
    RegExp(r'ghp_[A-Za-z0-9]{20,}'),
    RegExp(r'github_pat_[A-Za-z0-9_]{20,}'),
    RegExp(r'AKIA[0-9A-Z]{16}'),
    RegExp(r'-----BEGIN [A-Z ]*PRIVATE KEY-----'),
    RegExp(r'bearer\s+[A-Za-z0-9._-]{10,}', caseSensitive: false),
    RegExp(r'(api[_ -]?key|password|passwd|secret|token)\s*[:=]\s*\S{6,}', caseSensitive: false),
  ];

  /// Returns null when valid, otherwise the reason it is rejected. May fill in
  /// defaults and the previous-value snapshot on [proposal].
  static String? validate({
    required ImprovementProposal proposal,
    required List<MemoryEntry> memories,
    required List<Skill> skills,
  }) {
    final reason = proposal.reason.trim();
    if (reason.isEmpty) return 'A reason is required.';
    if (reason.length > maxReasonChars) return 'The reason is too long.';

    for (final value in [reason, proposal.text, proposal.description, proposal.body]) {
      if (value == null || value.trim().isEmpty) continue;
      if (_looksInjectable(value)) return 'The content looks like an override attempt.';
      if (_looksSecret(value)) return 'The content looks like a secret.';
    }

    return proposal.kind == ImprovementKind.memory
        ? _validateMemory(proposal, memories)
        : _validateSkill(proposal, skills);
  }

  static String? _validateMemory(ImprovementProposal proposal, List<MemoryEntry> memories) {
    MemoryEntry? existing;
    final targetId = proposal.targetId?.trim();
    if (proposal.action != ImprovementAction.add) {
      if (targetId == null || targetId.isEmpty) return 'A memory id is required.';
      for (final entry in memories) {
        if (entry.id == targetId) {
          existing = entry;
          break;
        }
      }
      if (existing == null) return 'Unknown memory id.';
      proposal.targetId = targetId;
    } else {
      proposal.targetId = null;
    }

    if (proposal.action == ImprovementAction.remove) {
      proposal.previous = {
        'text': existing!.text,
        'kind': existing.kind.name,
      };
      proposal.category = existing.kind;
      return null;
    }

    final text = proposal.text?.trim() ?? '';
    if (text.isEmpty) return 'Memory text is required.';
    if (text.length > maxMemoryChars) return 'Memory text is too long.';
    proposal.text = text;
    proposal.category ??= existing?.kind ?? MemoryKind.about;

    for (final entry in memories) {
      if (existing != null && entry.id == existing.id) continue;
      if (entry.text.toLowerCase() == text.toLowerCase()) {
        return 'That memory already exists.';
      }
    }

    if (proposal.action == ImprovementAction.update) {
      proposal.previous = {
        'text': existing!.text,
        'kind': existing.kind.name,
      };
    } else {
      proposal.previous = const {};
    }
    return null;
  }

  static String? _validateSkill(ImprovementProposal proposal, List<Skill> skills) {
    final targetId = proposal.targetId?.trim();
    Skill? existing;
    if (proposal.action != ImprovementAction.add) {
      if (targetId == null || targetId.isEmpty) return 'A skill id is required.';
      for (final skill in skills) {
        if (skill.id == targetId) {
          existing = skill;
          break;
        }
      }
      if (existing == null) return 'Unknown skill id.';
      if (existing.bundled || existing.system) {
        return 'Bundled and system skills cannot be changed.';
      }
      proposal.targetId = existing.id;
    }

    if (proposal.action == ImprovementAction.remove) {
      final current = existing!;
      proposal.previous = {
        'description': current.description,
        'body': current.body,
      };
      proposal.description = current.description;
      proposal.body = current.body;
      proposal.name = current.name;
      return null;
    }

    if (proposal.action == ImprovementAction.add) {
      final rawName = proposal.name?.trim().toLowerCase() ?? '';
      final nameError = SkillStore.validateName(rawName);
      if (nameError != null) return nameError;
      if (skills.any((skill) => skill.id == rawName)) {
        return 'That skill id already exists.';
      }
      proposal.name = rawName;
      proposal.targetId = rawName;
      proposal.previous = const {};
    } else {
      final current = existing!;
      proposal.name = current.name;
      proposal.previous = {
        'description': current.description,
        'body': current.body,
      };
    }

    final rawDescription = proposal.description;
    final description = rawDescription == null ? existing?.description : rawDescription.trim();
    if (description == null || description.isEmpty) return 'A skill description is required.';
    if (description.length > maxSkillDescriptionChars) {
      return 'The skill description is too long.';
    }
    if (!SkillStore.isValidDescription(description)) return 'The skill description is invalid.';

    final rawBody = proposal.body;
    final body = rawBody == null ? existing?.body : rawBody.trim();
    if (body == null || body.isEmpty) return 'A skill body is required.';
    if (body.length > maxSkillBodyChars) return 'The skill body is too long.';
    if (proposal.action == ImprovementAction.update && rawDescription == null && rawBody == null) {
      return 'Nothing to update.';
    }

    proposal.description = description;
    proposal.body = body;
    return null;
  }

  static bool _looksInjectable(String value) =>
      _injectionPatterns.any((pattern) => pattern.hasMatch(value));

  static bool _looksSecret(String value) =>
      _secretPatterns.any((pattern) => pattern.hasMatch(value));
}
