import 'dart:async';
import 'dart:convert';

import '../settings/app_settings.dart';
import 'task.dart';
import 'task_model_client.dart';
import 'task_tools.dart';

/// What the Task and Review models add before a task runs. A null field means
/// the call failed or was unavailable, so the hint it would replace is kept.
class TaskPlan {
  const TaskPlan({this.title, this.tools});

  final String? title;
  final List<String>? tools;
}

abstract class TaskPlanner {
  /// Names the task, and when [reviewTools] is set also chooses its tools.
  /// A failure returns an empty plan; it never blocks the task.
  Future<TaskPlan> plan(Task task, {required bool reviewTools});
}

/// The real planner: two short OpenAI-compatible calls made by the app, in
/// parallel, with the stored key. It never starts Pi.
class DeviceTaskPlanner implements TaskPlanner {
  DeviceTaskPlanner(
    this.settings, {
    ChatModelClient? client,
    this.apiKey,
    this.timeout = const Duration(seconds: 8),
  }) : _client = client ?? OpenAiCompatibleClient();

  final AppSettings settings;
  final ChatModelClient _client;

  /// Overrides the Keystore read. Tests use it; the app leaves it null.
  final String? apiKey;
  final Duration timeout;

  @override
  Future<TaskPlan> plan(Task task, {required bool reviewTools}) async {
    final baseUrl = openAiBaseUrl(settings);
    final key = await _key();
    if (baseUrl == null || key == null) return const TaskPlan();

    final nameModel = settings.taskModel.isEmpty
        ? settings.model
        : settings.taskModel;
    final reviewModel = settings.reviewModel.isEmpty
        ? settings.model
        : settings.reviewModel;

    final title = nameModel.isEmpty
        ? Future<String?>.value()
        : _ask(
            buildTaskTitlePrompt(task),
            model: nameModel,
            baseUrl: baseUrl,
            key: key,
          );
    final tools = !reviewTools || reviewModel.isEmpty
        ? Future<String?>.value()
        : _ask(
            buildTaskToolsPrompt(task),
            model: reviewModel,
            baseUrl: baseUrl,
            key: key,
          );
    // Both calls are already in flight; a failed one resolves to null.
    final replies = await Future.wait([title, tools]);
    return TaskPlan(
      title: sanitizeTaskTitle(replies[0]),
      tools: parseTaskTools(replies[1], notifyOnDone: task.notifyOnDone),
    );
  }

  Future<String?> _key() async {
    if (apiKey != null) return apiKey;
    if (!settings.hasKey) return null;
    try {
      return await settings.readKey();
    } catch (_) {
      return null;
    }
  }

  Future<String?> _ask(
    String prompt, {
    required String model,
    required String baseUrl,
    required String key,
  }) async {
    try {
      return await _client
          .complete(
            baseUrl: baseUrl,
            apiKey: key,
            model: model,
            prompt: prompt,
            timeout: timeout,
          )
          .timeout(timeout);
    } catch (_) {
      return null;
    }
  }
}

/// The title hint and the goal, nothing else: the naming call has no guest
/// context and no transcript.
String buildTaskTitlePrompt(Task task) =>
    'Name this task in 2 to 6 words, Title Case. '
    'No quotes, no period, no explanation.\n'
    'Title hint: ${task.title}\n'
    'Goal: ${task.goal}';

/// The Review model sees the task and every tool it could grant.
String buildTaskToolsPrompt(Task task) {
  final catalog = taskToolCatalog.entries
      .map((tool) => '- ${tool.key}: ${tool.value}')
      .join('\n');
  return 'Choose the tools this task needs.\n'
      'Task: ${task.title}\n'
      'Goal: ${task.goal}\n\n'
      'Available tools:\n$catalog\n\n'
      'Writer tools (bash, edit, write) make changes and may require the user\'s approval.\n'
      'Reply with JSON only, like {"tools":["read","grep"]}. '
      'Use only names from the list; never invent a tool.';
}

/// One line, no wrapping quotes or markdown, at most 60 characters.
String? sanitizeTaskTitle(String? raw) {
  if (raw == null) return null;
  var line = raw.split('\n').first.trim();
  line = line.replaceAll(RegExp(r'''^["'`*#]+|["'`*.]+$'''), '').trim();
  line = line.replaceAll(RegExp(r'\s+'), ' ');
  if (line.isEmpty) return null;
  return line.length <= 60 ? line : line.substring(0, 60).trimRight();
}

/// Keeps only catalog names, drops `post_to_chat` when the task must stay quiet,
/// and returns null when nothing survives so the current tools are kept.
List<String>? parseTaskTools(String? raw, {required bool notifyOnDone}) {
  if (raw == null) return null;
  Object? decoded;
  try {
    decoded = jsonDecode(raw);
  } on FormatException {
    final start = raw.indexOf('{');
    final end = raw.lastIndexOf('}');
    if (start < 0 || end <= start) return null;
    try {
      decoded = jsonDecode(raw.substring(start, end + 1));
    } on FormatException {
      return null;
    }
  }
  final list = decoded is Map ? decoded['tools'] : decoded;
  if (list is! List) return null;
  final tools = <String>[];
  for (final name in list.whereType<String>()) {
    final trimmed = name.trim();
    if (!taskToolCatalog.containsKey(trimmed)) continue;
    if (!notifyOnDone && trimmed == 'post_to_chat') continue;
    if (!tools.contains(trimmed)) tools.add(trimmed);
  }
  return tools.isEmpty ? null : tools;
}
