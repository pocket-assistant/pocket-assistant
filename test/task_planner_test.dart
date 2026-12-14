import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pocketassistant/settings/app_settings.dart';
import 'package:pocketassistant/tasks/task.dart';
import 'package:pocketassistant/tasks/task_model_client.dart';
import 'package:pocketassistant/tasks/task_planner.dart';
import 'package:pocketassistant/tasks/task_tools.dart';

class _FakeClient implements ChatModelClient {
  _FakeClient(this.reply);

  final Future<String?> Function(String prompt) reply;
  final calls = <String>[];
  final models = <String>[];

  @override
  Future<String?> complete({
    required String baseUrl,
    required String apiKey,
    required String model,
    required String prompt,
    required Duration timeout,
  }) {
    calls.add(prompt);
    models.add(model);
    return reply(prompt);
  }
}

void main() {
  late Directory dir;
  late AppSettings settings;

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('task-planner-');
    settings = AppSettings(dataDir: dir)
      ..model = 'chat-model'
      ..hasKey = true;
  });
  tearDown(() => dir.deleteSync(recursive: true));

  Task task({String title = 'fix it', List<String> tools = const ['read']}) =>
      Task(
        id: 't-1',
        title: title,
        goal: 'Make the build pass again',
        tools: tools,
        createdAt: DateTime(2026, 12, 14, 9),
        updatedAt: DateTime(2026, 12, 14, 9),
      );

  DeviceTaskPlanner planner(_FakeClient client) =>
      DeviceTaskPlanner(settings, client: client, apiKey: 'key');

  test('the catalog mirrors the task tool names, read-only plus writers', () {
    expect(taskToolCatalog.keys, [
      'read',
      'grep',
      'find',
      'ls',
      'bash',
      'edit',
      'write',
      'codemode',
      'render_home',
      'read_day',
      'preview_home',
      'read_docs',
      'read_changelog',
      'post_to_chat',
    ]);
  });

  test('names with the Task model and reviews with the Review model', () async {
    settings
      ..taskModel = 'fast-model'
      ..reviewModel = 'review-model';
    final client = _FakeClient((prompt) async {
      if (prompt.contains('JSON')) {
        return '{"tools":["read","bash","post_to_chat","complete_task"]}';
      }
      return 'Fix the Build';
    });

    final plan = await planner(client).plan(task(), reviewTools: true);

    expect(plan.title, 'Fix the Build');
    expect(plan.tools, ['read', 'bash', 'post_to_chat']);
    expect(client.calls, hasLength(2));
    expect(client.models, ['fast-model', 'review-model']);
    final naming = client.calls.first;
    expect(naming, contains('2 to 6 words'));
    expect(naming, contains('Make the build pass again'));
    final review = client.calls.last;
    expect(review, contains('Choose the tools this task needs'));
    expect(review, contains('Available tools:'));
    expect(review, contains('- read:'));
    expect(review, contains('- bash:'));
    expect(review, contains('- edit:'));
    expect(review, contains('- write:'));
    expect(review, contains('may require the user\'s approval'));
    expect(review, contains('{"tools"'));
  });

  test('a quiet task never gets post_to_chat', () async {
    final client = _FakeClient(
      (_) async => '{"tools":["read","post_to_chat","grep"]}',
    );

    final plan = await planner(client)
        .plan(task().copyWith(notifyOnDone: false), reviewTools: true);

    expect(plan.tools, ['read', 'grep']);
  });

  test('an empty review model falls back to the Chat model', () async {
    settings.reviewModel = '';
    final client = _FakeClient((prompt) async {
      return prompt.contains('JSON') ? '{"tools":["complete_task"]}' : 'A Title';
    });

    final plan = await planner(client).plan(task(), reviewTools: true);

    expect(plan.title, 'A Title');
    expect(plan.tools, isNull);
    expect(client.models, ['chat-model', 'chat-model']);
  });

  test('without a review the tools are left alone', () async {
    final client = _FakeClient((_) async => 'Some Title');

    final plan = await planner(client).plan(task(), reviewTools: false);

    expect(plan.title, 'Some Title');
    expect(plan.tools, isNull);
    expect(client.calls, hasLength(1));
  });

  test('a bad or empty reply leaves the fallback', () async {
    final bad = _FakeClient((prompt) async {
      return prompt.contains('JSON') ? 'not json' : '   ';
    });

    final plan = await planner(bad).plan(task(), reviewTools: true);

    expect(plan.title, isNull);
    expect(plan.tools, isNull);
  });

  test('a timeout leaves the fallback for both', () async {
    final client = _FakeClient((_) => Future.error(TimeoutException('slow')));

    final plan = await planner(client).plan(task(), reviewTools: true);

    expect(plan.title, isNull);
    expect(plan.tools, isNull);
  });

  test('an unsupported provider makes no call', () async {
    settings.providerId = 'anthropic';
    final client = _FakeClient((_) async => 'unused');

    final plan = await planner(client).plan(task(), reviewTools: true);

    expect(plan.title, isNull);
    expect(plan.tools, isNull);
    expect(client.calls, isEmpty);
  });

  test('without a key nothing is called', () async {
    settings.hasKey = false;
    final client = _FakeClient((_) async => 'unused');

    final plan = await DeviceTaskPlanner(
      settings,
      client: client,
    ).plan(task(), reviewTools: true);

    expect(plan.title, isNull);
    expect(plan.tools, isNull);
    expect(client.calls, isEmpty);
  });

  test('the title is one clean line of at most 60 characters', () {
    expect(
      sanitizeTaskTitle('  "**Plan the trip**."\nand more'),
      'Plan the trip',
    );
    expect(sanitizeTaskTitle('\n  '), isNull);
    expect(sanitizeTaskTitle(null), isNull);
    expect(sanitizeTaskTitle('a' * 80), hasLength(60));
  });

  test('tools keep only catalog names, deduplicated', () {
    expect(
      parseTaskTools(
        '{"tools":["read","read","bash","post_to_chat","complete_task"]}',
        notifyOnDone: true,
      ),
      ['read', 'bash', 'post_to_chat'],
    );
    expect(parseTaskTools('{"tools":["complete_task"]}', notifyOnDone: true), isNull);
  });
}
