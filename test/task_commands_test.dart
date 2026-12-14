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

  void seed(String id, TaskStatus status, {List<String> tools = const ['read']}) {
    store.upsert(
      Task(
        id: id,
        title: 'Title $id',
        goal: 'Goal $id',
        tools: tools,
        status: status,
        createdAt: DateTime(2026, 12, 13, 9),
        updatedAt: DateTime(2026, 12, 13, 9),
      ),
    );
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

  test('a claim left by an interrupted drain is not read again', () async {
    store.upsert(
      Task(
        id: 't-1',
        title: 'Read',
        goal: 'Read it',
        createdAt: DateTime(2026, 12, 13, 9),
        updatedAt: DateTime(2026, 12, 13, 9),
      ),
    );
    final stale = jsonEncode({'op': 'done', 'id': 't-1', 'result': 'stale'});
    final claim = File('${commands.path}.drain')
      ..parent.createSync(recursive: true)
      ..writeAsStringSync('$stale\n');

    expect(await controller.drain(), isFalse);
    expect(store.byId('t-1')!.status, TaskStatus.todo);

    // A fresh append takes the claim's place and is read.
    write([jsonEncode({'op': 'start', 'id': 't-1'})]);
    expect(await controller.drain(), isTrue);
    expect(store.byId('t-1')!.status, TaskStatus.running);
    expect(claim.existsSync(), isFalse);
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

  test('clear removes finished ids and leaves an open one', () async {
    seed('t-done', TaskStatus.done);
    seed('t-todo', TaskStatus.todo);
    write([
      jsonEncode({'op': 'clear', 'ids': ['t-done', 't-todo']}),
    ]);

    expect(await controller.drain(), isTrue);
    expect(store.byId('t-done'), isNull);
    expect(store.byId('t-todo'), isNotNull);
  });

  test('a clear with nothing finished changes nothing', () async {
    seed('t-run', TaskStatus.running);
    write([jsonEncode({'op': 'clear', 'ids': ['t-run']})]);

    expect(await controller.drain(), isFalse);
    expect(store.byId('t-run'), isNotNull);
  });

  test('delete removes a finished task and refuses a running one', () async {
    seed('t-done', TaskStatus.done);
    seed('t-run', TaskStatus.running);
    write([
      jsonEncode({'op': 'delete', 'id': 't-run'}),
      jsonEncode({'op': 'delete', 'id': 't-done'}),
    ]);

    expect(await controller.drain(), isTrue);
    expect(store.byId('t-run'), isNotNull);
    expect(store.byId('t-done'), isNull);
  });

  test('cancel stops a queued task with the same reason as cancel()', () async {
    seed('t-1', TaskStatus.todo);
    write([jsonEncode({'op': 'cancel', 'id': 't-1'})]);

    expect(await controller.drain(), isTrue);
    expect(store.byId('t-1')!.status, TaskStatus.blocked);
    expect(store.byId('t-1')!.blockReason, 'stopped');
  });

  test('retask files a runnable fresh task with the overrides', () async {
    seed('t-1', TaskStatus.done, tools: const ['read', 'grep']);
    write([
      jsonEncode({
        'op': 'retask',
        'id': 't-1',
        'newId': 't-2',
        'goal': 'Try it again',
        'tools': ['read'],
        'model': 'other-model',
      }),
    ]);

    expect(await controller.drain(), isTrue);
    final retasked = store.byId('t-2')!;
    expect(retasked.status, TaskStatus.todo);
    expect(retasked.goal, 'Try it again');
    expect(retasked.tools, ['read']);
    expect(retasked.model, 'other-model');
    expect(retasked.title, 'Title t-1');
    expect(retasked.planned, isFalse);
    expect(store.byId('t-1')!.status, TaskStatus.done);
  });

  test('retask refuses an open task and a duplicate id', () async {
    seed('t-1', TaskStatus.running);
    seed('t-2', TaskStatus.done);
    write([
      jsonEncode({'op': 'retask', 'id': 't-1', 'newId': 't-3'}),
      jsonEncode({'op': 'retask', 'id': 't-2', 'newId': 't-2'}),
    ]);

    expect(await controller.drain(), isFalse);
    expect(store.byId('t-3'), isNull);
    expect(store.byId('t-1')!.status, TaskStatus.running);
  });
}
