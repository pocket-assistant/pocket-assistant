// Data types shared by the approval store, policy, reviewer, controller and gate.

enum ApprovalDecision { allow, allowAlways, deny }

enum PolicyAction { allow, ask, block }

class PolicyResult {
  const PolicyResult(this.action, {this.reason, this.ruleId});

  final PolicyAction action;
  final String? reason;
  final String? ruleId;
}

/// The first path-like argument of a write/edit call.
String? approvalCallPath(Map<String, Object?> args) {
  for (final key in const ['path', 'file_path', 'file', 'target']) {
    final value = args[key];
    if (value is String && value.trim().isNotEmpty) return value.trim();
  }
  return null;
}

/// The command of a bash call. Some callers pass it as a plain string.
String approvalCallCommand(Map<String, Object?> args) {
  final value = args['command'];
  if (value is String) return value;
  for (final entry in args.entries) {
    if (entry.value is String) return entry.value as String;
  }
  return '';
}

class ApprovalCall {
  const ApprovalCall({
    required this.origin,
    required this.tool,
    required this.args,
    this.callId = '',
    this.parentId,
    this.code,
    this.devtoolsWrites = false,
    this.allowedMcpServers = const {},
  });

  final String origin;
  final String tool;
  final Map<String, Object?> args;
  final String callId;
  final String? parentId;
  final String? code;
  final bool devtoolsWrites;
  final Set<String> allowedMcpServers;

  String? get taskId => origin.startsWith('task:') ? origin.substring(5) : null;
}

class ApprovalRule {
  const ApprovalRule({
    required this.id,
    required this.tool,
    required this.scope,
    required this.label,
  });

  final String id;
  final String tool;
  final String scope;
  final String label;

  static int _nextId = 0;

  bool matches(String tool, Map<String, Object?> args) {
    if (this.tool != tool) return false;
    if (scope.isEmpty || scope == '*') return true;
    if (scope.startsWith('path:')) {
      return approvalCallPath(args) == scope.substring(5);
    }
    if (scope.startsWith('command:')) {
      return approvalCallCommand(args) == scope.substring(8);
    }
    return scope == approvalCallPath(args) || scope == approvalCallCommand(args);
  }

  Map<String, Object?> toJson() => {
    'id': id,
    'tool': tool,
    'scope': scope,
    'label': label,
  };

  static ApprovalRule? fromJson(Map<String, Object?> json) {
    final id = json['id'];
    final tool = json['tool'];
    final scope = json['scope'];
    final label = json['label'];
    if (id is! String || id.isEmpty) return null;
    if (tool is! String || tool.isEmpty) return null;
    if (scope is! String) return null;
    if (label is! String) return null;
    return ApprovalRule(id: id, tool: tool, scope: scope, label: label);
  }

  static ApprovalRule? suggest(String tool, Map<String, Object?> args) {
    if (tool.isEmpty) return null;
    final id = 'r-${DateTime.now().microsecondsSinceEpoch}-${_nextId++}';
    if (tool == 'write' || tool == 'edit') {
      final path = approvalCallPath(args);
      if (path != null) {
        return ApprovalRule(
          id: id,
          tool: tool,
          scope: 'path:$path',
          label: 'Allow $tool to $path',
        );
      }
    }
    if (tool == 'bash') {
      final command = approvalCallCommand(args);
      if (command.isNotEmpty) {
        final short = command.length <= 60
            ? command
            : '${command.substring(0, 59)}…';
        return ApprovalRule(
          id: id,
          tool: tool,
          scope: 'command:$command',
          label: 'Allow bash: $short',
        );
      }
    }
    return ApprovalRule(
      id: id,
      tool: tool,
      scope: '*',
      label: 'Allow $tool',
    );
  }
}

class ApprovalRequest {
  const ApprovalRequest({
    required this.id,
    required this.origin,
    required this.tool,
    required this.argsPreview,
    this.scriptExcerpt,
    this.reason,
    this.ruleId,
    this.suggestedRule,
    this.createdAt,
  });

  final String id;
  final String origin;
  final String tool;
  final String argsPreview;
  final String? scriptExcerpt;
  final String? reason;
  final String? ruleId;
  final ApprovalRule? suggestedRule;
  final DateTime? createdAt;

  String? get taskId => origin.startsWith('task:') ? origin.substring(5) : null;
}

enum ReviewerVerdict { safe, unsafe, unsure }

class ReviewerResult {
  const ReviewerResult(this.verdict, {this.reason});

  final ReviewerVerdict verdict;
  final String? reason;
}
