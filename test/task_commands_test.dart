import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pocketassistant/settings/app_settings.dart';
import 'package:pocketassistant/tasks/task.dart';
import 'package:pocketassistant/tasks/task_controller.dart';
import 'package:pocketassistant/tasks/task_store.dart';

void main() {
  late Directory data;
  late File commands;
  late TaskStore store;
  late TaskController controller;

  setUp(() {
    data = Directory.systemTemp.createTempSync('task-commands-');
    commands = File('${data.path}/workspace/.pocket/task-commands.jsonl');
    store = TaskStore(dataDir: data);
    controller = TaskController(
      settings: AppSettings(dataDir: data),
      store: store,
    );
  });
  tearDown(() {
    controller.dispose();
    data.deleteSync(recursive: true);
  });

  void write(List<String> lines) {
    commands.parent.createSync(recursive: true);
    commands.writeAsStringSync(lines.join('\n'));
  }

  test('applies create, done and blocked', () async {
    write([
      jsonEncode({
        'op': 'create',
        'id': 't-1',
        'title': 'Read the repo',
        'goal': 'Summarise it',
        'tools': ['read'],
        'skills': ['home-layout'],
        'model': 'task-model',
      }),
      jsonEncode({
        'op': 'create',
        'id': 't-2',
        'title': 'Check CI',
        'goal': 'Report failures',
      }),
      jsonEncode({'op': 'done', 'id': 't-1', 'result': 'Done.'}),
      jsonEncode({'op': 'blocked', 'id': 't-2', 'reason': 'No access'}),
    ]);

    expect(await controller.drain(), isTrue);

    final done = store.byId('t-1')!;
    expect(done.status, TaskStatus.done);
    expect(done.result, 'Done.');
    expect(done.tools, ['read']);
    expect(done.skills, ['home-layout']);
    expect(done.model, 'task-model');
    expect(done.goal, 'Summarise it');

    final blocked = store.byId('t-2')!;
    expect(blocked.status, TaskStatus.blocked);
    expect(blocked.blockReason, 'No access');

    expect(commands.existsSync(), isFalse);
    expect(await controller.drain(), isFalse);
  });

  test('start moves a todo task to running', () async {
    write([
      jsonEncode({'op': 'create', 'id': 't-1', 'title': 'Read', 'goal': 'Read it'}),
      jsonEncode({'op': 'start', 'id': 't-1'}),
    ]);

    expect(await controller.drain(), isTrue);
    expect(store.byId('t-1')!.status, TaskStatus.running);
  });

  test('drops unknown ids and malformed lines without losing the rest', () async {
    write([
      'not json',
      jsonEncode({'op': 'start', 'id': 'missing'}),
      jsonEncode({'op': 'nonsense', 'id': 't-1'}),
      jsonEncode({'op': 'create', 'id': 't-1', 'title': 'Kept', 'goal': 'g'}),
    ]);

    expect(await controller.drain(), isTrue);
    expect(store.list, hasLength(1));
    expect(store.byId('t-1')!.title, 'Kept');
    expect(store.byId('t-1')!.status, TaskStatus.todo);
  });
}