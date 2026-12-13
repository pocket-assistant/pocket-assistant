import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pocketassistant/tasks/task.dart';
import 'package:pocketassistant/tasks/task_store.dart';

void main() {
  late Directory data;

  setUp(() => data = Directory.systemTemp.createTempSync('task-store-'));
  tearDown(() => data.deleteSync(recursive: true));

  Task task(String id, {DateTime? at}) => Task(
    id: id,
    title: 'Title $id',
    goal: 'Goal $id',
    tools: const ['read', 'grep'],
    skills: const ['home-layout'],
    model: 'task-model',
    status: TaskStatus.blocked,
    result: 'A result',
    blockReason: 'A reason',
    createdAt: at ?? DateTime(2026, 12, 1),
    updatedAt: at ?? DateTime(2026, 12, 1),
    reviewed: true,
  );

  test('round-trips a task through the file', () async {
    final store = TaskStore(dataDir: data);
    await store.load();
    store.upsert(task('t-1'));

    final reloaded = TaskStore(dataDir: data);
    await reloaded.load();

    final restored = reloaded.byId('t-1')!;
    expect(restored.title, 'Title t-1');
    expect(restored.goal, 'Goal t-1');
    expect(restored.tools, ['read', 'grep']);
    expect(restored.skills, ['home-layout']);
    expect(restored.model, 'task-model');
    expect(restored.status, TaskStatus.blocked);
    expect(restored.result, 'A result');
    expect(restored.blockReason, 'A reason');
    expect(restored.reviewed, isTrue);
    expect(reloaded.list.single.id, 't-1');
  });

  test('caps the list at 100 and drops the oldest', () async {
    final store = TaskStore(dataDir: data);
    await store.load();
    for (var i = 0; i < 105; i++) {
      store.upsert(task('t-$i', at: DateTime(2026, 1, 1).add(Duration(minutes: i))));
    }

    expect(store.list, hasLength(TaskStore.maxTasks));
    expect(store.byId('t-0'), isNull);
    expect(store.byId('t-104'), isNotNull);

    final reloaded = TaskStore(dataDir: data);
    await reloaded.load();
    expect(reloaded.list, hasLength(TaskStore.maxTasks));
  });

  test('lists the newest task first', () async {
    final store = TaskStore(dataDir: data);
    await store.load();
    store.upsert(task('old', at: DateTime(2026, 1, 1)));
    store.upsert(task('new', at: DateTime(2026, 2, 1)));

    expect(store.list.map((entry) => entry.id), ['new', 'old']);
  });

  test('a corrupt file loads as empty instead of failing', () async {
    final file = File('${data.path}/workspace/.pocket/tasks.json');
    file.parent.createSync(recursive: true);
    file.writeAsStringSync('not json');

    final store = TaskStore(dataDir: data);
    await store.load();

    expect(store.list, isEmpty);
  });
}