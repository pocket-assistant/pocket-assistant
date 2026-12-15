/// Where a task sits between the agent filing it and the user reading the result.
enum TaskStatus {
  todo('Todo'),
  running('Running'),
  waiting('Waiting'),
  done('Done'),
  blocked('Blocked'),
  failed('Failed');

  const TaskStatus(this.label);

  /// What the Tasks screen shows. The names are for the file.
  final String label;

  /// Nothing is still using the task: it can be cleared, deleted or retasked.
  /// Todo, running and waiting are open and are never removed by a clear.
  bool get isFinished => switch (this) {
    TaskStatus.todo || TaskStatus.running || TaskStatus.waiting => false,
    TaskStatus.done || TaskStatus.blocked || TaskStatus.failed => true,
  };

  static TaskStatus byName(Object? name) => values.firstWhere(
    (status) => status.name == name,
    orElse: () => TaskStatus.todo,
  );
}

/// One piece of work the main agent handed to a subagent. The app owns this
/// record; the guest only appends commands the app applies.
class Task {
  Task({
    required this.id,
    required this.title,
    required this.goal,
    this.tools = const [],
    this.skills = const [],
    this.model,
    this.status = TaskStatus.todo,
    this.result,
    this.blockReason,
    required this.createdAt,
    required this.updatedAt,
    this.reviewed = false,
    this.notifyOnDone = true,
    this.planned = false,
  });

  final String id;
  String title;
  String goal;
  List<String> tools;
  List<String> skills;
  String? model;
  TaskStatus status;
  String? result;
  String? blockReason;
  final DateTime createdAt;
  DateTime updatedAt;

  /// The post-run review turn has happened (or could not run). Until then the
  /// controller keeps the task in its review queue.
  bool reviewed;

  /// A task filed by the agent is reviewed and may post to Chat. A task the
  /// user typed in Tasks is not: its result is read in the list.
  final bool notifyOnDone;

  /// The Task/Review model pass has run (or could not). Until then the title is
  /// only the agent's hint.
  bool planned;

  Task copyWith({
    String? title,
    String? goal,
    List<String>? tools,
    List<String>? skills,
    String? model,
    TaskStatus? status,
    String? result,
    String? blockReason,
    DateTime? updatedAt,
    bool? reviewed,
    bool? notifyOnDone,
    bool? planned,
  }) => Task(
    id: id,
    title: title ?? this.title,
    goal: goal ?? this.goal,
    tools: tools ?? this.tools,
    skills: skills ?? this.skills,
    model: model ?? this.model,
    status: status ?? this.status,
    result: result ?? this.result,
    blockReason: blockReason ?? this.blockReason,
    createdAt: createdAt,
    updatedAt: updatedAt ?? this.updatedAt,
    reviewed: reviewed ?? this.reviewed,
    notifyOnDone: notifyOnDone ?? this.notifyOnDone,
    planned: planned ?? this.planned,
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'title': title,
    'goal': goal,
    'tools': tools,
    'skills': skills,
    'model': model,
    'status': status.name,
    'result': result,
    'blockReason': blockReason,
    'createdAt': createdAt.toIso8601String(),
    'updatedAt': updatedAt.toIso8601String(),
    'reviewed': reviewed,
    'notifyOnDone': notifyOnDone,
    'planned': planned,
  };

  static Task? fromJson(Map<String, Object?> json) {
    final id = json['id'];
    final title = json['title'];
    if (id is! String || id.isEmpty || title is! String || title.trim().isEmpty) {
      return null;
    }
    final created = DateTime.tryParse((json['createdAt'] ?? '').toString()) ?? DateTime.now();
    return Task(
      id: id,
      title: title.trim(),
      goal: _text(json['goal']) ?? '',
      tools: _strings(json['tools']),
      skills: _strings(json['skills']),
      model: _text(json['model']),
      status: TaskStatus.byName(json['status']),
      result: _text(json['result']),
      blockReason: _text(json['blockReason']),
      createdAt: created,
      updatedAt: DateTime.tryParse((json['updatedAt'] ?? '').toString()) ?? created,
      reviewed: json['reviewed'] == true,
      notifyOnDone: json['notifyOnDone'] != false,
      // A file written before this field existed has not been model-planned.
      planned: json['planned'] == true,
    );
  }

  static String? _text(Object? raw) {
    if (raw is! String) return null;
    final trimmed = raw.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  static List<String> _strings(Object? raw) => raw is List
      ? raw
            .whereType<String>()
            .map((value) => value.trim())
            .where((value) => value.isNotEmpty)
            .toList(growable: false)
      : const [];
}
