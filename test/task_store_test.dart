import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pocketassistant/tasks/task.dart';
import 'package:pocketassistant/tasks/task_store.dart';

void main() {
  late Directory data;

  setUp(() => data = Directory.systemTemp.createTempSync('task-store-'));
  tearDown(() => data.deleteSync(recursive: true));

  Task task(
    String id, {
    DateTime? at,
    TaskStatus status = TaskStatus.blocked,
    String? result = 'A result',
  }) => Task(
    id: id,
    title: 'Title $id',
    goal: 'Goal $id',
    tools: const ['read', 'grep'],
    skills: const ['home-layout'],
    model: 'task-model',
    status: status,
    result: result,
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

  test('keeps the newest finished tasks and never drops an open one', () async {
    final store = TaskStore(dataDir: data);
    await store.load();
    for (var i = 0; i < 30; i++) {
      store.upsert(task('t-$i', at: DateTime(2026, 1, 1).add(Duration(minutes: i))));
    }
    // Open work is the user's own list, not history: retention leaves it.
    store.upsert(task('todo', status: TaskStatus.todo, at: DateTime(2025, 1, 1)));
    store.upsert(task('run', status: TaskStatus.running, at: DateTime(2025, 1, 2)));
    store.upsert(task('wait', status: TaskStatus.waiting, at: DateTime(2025, 1, 3)));

    expect(store.list.where((entry) => entry.status.isFinished), hasLength(TaskStore.maxFinished));
    expect(store.byId('t-9'), isNull);
    expect(store.byId('t-10'), isNotNull);
    expect(store.byId('todo'), isNotNull);
    expect(store.byId('run'), isNotNull);
    expect(store.byId('wait'), isNotNull);

    final reloaded = TaskStore(dataDir: data);
    await reloaded.load();
    expect(
      reloaded.list.where((entry) => entry.status.isFinished),
      hasLength(TaskStore.maxFinished),
    );
    expect(reloaded.byId('todo'), isNotNull);
    expect(reloaded.byId('wait')!.status, TaskStatus.waiting);
  });

  test('a waiting task round-trips as open', () async {
    final store = TaskStore(dataDir: data);
    await store.load();
    store.upsert(task('wait', status: TaskStatus.waiting, at: DateTime(2026, 12, 1)));

    final reloaded = TaskStore(dataDir: data);
    await reloaded.load();

    final restored = reloaded.byId('wait')!;
    expect(restored.status, TaskStatus.waiting);
    expect(restored.status.isFinished, isFalse);
  });

  test('keeps the tail of a long result inside the cap', () async {
    final store = TaskStore(dataDir: data);
    await store.load();
    store.upsert(task('t-1', result: "${'A'.padRight(3000, 'A')}the answer"));

    final stored = store.byId('t-1')!.result!;
    expect(stored, startsWith('…'));
    expect(stored, endsWith('the answer'));
    expect(stored, hasLength(TaskStore.maxResult));

    // Saving the clipped result again must not clip the marker itself.
    store.upsert(task('t-1', result: stored));
    expect(store.byId('t-1')!.result, stored);

    final reloaded = TaskStore(dataDir: data);
    await reloaded.load();
    expect(reloaded.byId('t-1')!.result, stored);
  });

  test('removes the listed tasks and keeps the rest', () async {
    final store = TaskStore(dataDir: data);
    await store.load();
    store.upsert(task('keep'));
    store.upsert(task('drop'));

    store.removeAll(['drop']);

    expect(store.list.map((entry) => entry.id), ['keep']);
    final reloaded = TaskStore(dataDir: data);
    await reloaded.load();
    expect(reloaded.byId('drop'), isNull);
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