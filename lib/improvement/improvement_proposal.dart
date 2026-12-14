import '../memory/memory_store.dart';

enum ImprovementKind { memory, skill }

enum ImprovementAction { add, update, remove }

enum ImprovementStatus { pending, applied, rejected, undone }

T _enumByName<T extends Enum>(List<T> values, Object? name, T fallback) {
  for (final value in values) {
    if (value.name == name) return value;
  }
  return fallback;
}

MemoryKind? memoryKindByName(Object? name) {
  for (final kind in MemoryKind.values) {
    if (kind.name == name) return kind;
  }
  return null;
}

/// One proposed change to app memory or a custom skill. The guest only files a
/// draft; the app validates it, applies memory edits directly and stages the
/// rest for approval.
class ImprovementProposal {
  ImprovementProposal({
    required this.id,
    required this.kind,
    required this.action,
    required this.reason,
    required this.createdAt,
    this.status = ImprovementStatus.pending,
    this.targetId,
    this.text,
    this.category,
    this.name,
    this.description,
    this.body,
    Map<String, Object?>? previous,
    this.outcome,
    this.announced = false,
  }) : previous = previous ?? {};

  final String id;
  final ImprovementKind kind;
  final ImprovementAction action;
  final String reason;
  final DateTime createdAt;

  ImprovementStatus status;

  /// Existing memory or skill id for update/remove, or the created id after add.
  String? targetId;
  String? text;
  MemoryKind? category;
  String? name;
  String? description;
  String? body;

  /// Snapshot of the target before the change, used for diffs and undo.
  Map<String, Object?> previous;

  /// Rejection reason or apply/undo note.
  String? outcome;

  /// Whether the pending proposal was already posted to Chat.
  bool announced;

  bool get isMemory => kind == ImprovementKind.memory;
  bool get isPending => status == ImprovementStatus.pending;

  Map<String, Object?> toJson() => {
        'id': id,
        'kind': kind.name,
        'action': action.name,
        'status': status.name,
        'reason': reason,
        'createdAt': createdAt.toIso8601String(),
        if (targetId != null) 'targetId': targetId,
        if (text != null) 'text': text,
        if (category != null) 'category': category!.name,
        if (name != null) 'name': name,
        if (description != null) 'description': description,
        if (body != null) 'body': body,
        if (previous.isNotEmpty) 'previous': previous,
        if (outcome != null) 'outcome': outcome,
        'announced': announced,
      };

  static ImprovementProposal? fromJson(Map<String, Object?> json) {
    final id = json['id'];
    final kindName = json['kind'];
    final actionName = json['action'];
    if (id is! String || id.isEmpty || kindName is! String || actionName is! String) {
      return null;
    }
    final kind = _enumByNameOrNull(ImprovementKind.values, kindName);
    final action = _enumByNameOrNull(ImprovementAction.values, actionName);
    if (kind == null || action == null) return null;
    final previousRaw = json['previous'];
    return ImprovementProposal(
      id: id,
      kind: kind,
      action: action,
      reason: (json['reason'] as String?) ?? '',
      createdAt: DateTime.tryParse((json['createdAt'] ?? '').toString()) ?? DateTime.now(),
      status: _enumByName(ImprovementStatus.values, json['status'], ImprovementStatus.pending),
      targetId: json['targetId'] is String ? json['targetId'] as String : null,
      text: json['text'] is String ? json['text'] as String : null,
      category: memoryKindByName(json['category']),
      name: json['name'] is String ? json['name'] as String : null,
      description: json['description'] is String ? json['description'] as String : null,
      body: json['body'] is String ? json['body'] as String : null,
      previous: previousRaw is Map ? Map<String, Object?>.from(previousRaw) : null,
      outcome: json['outcome'] is String ? json['outcome'] as String : null,
      announced: json['announced'] == true,
    );
  }

  static T? _enumByNameOrNull<T extends Enum>(List<T> values, Object? name) {
    for (final value in values) {
      if (value.name == name) return value;
    }
    return null;
  }
}
