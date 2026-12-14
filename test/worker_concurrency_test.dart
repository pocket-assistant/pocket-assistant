import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:pocketassistant/agent/agent_harness.dart';
import 'package:pocketassistant/agent/conversation.dart';
import 'package:pocketassistant/agent/pi_worker.dart';
import 'package:pocketassistant/agent/worker_pool.dart';
import 'package:pocketassistant/settings/app_settings.dart';
import 'package:pocketassistant/tasks/task.dart';
import 'package:pocketassistant/tasks/task_controller.dart';
import 'package:pocketassistant/tasks/task_runner.dart';
import 'package:pocketassistant/tasks/task_store.dart';

class _ScriptedWorker implements AgentWorker {
  _ScriptedWorker(this.taskFile, this.script);

  @override
  final String taskFile;
  final Future<void> Function(
    String text,
    String origin,
    _ScriptedWorker worker,
  )
  script;

  @override
  Stream<AgentEvent> run(String text, {required String origin}) async* {
    await script(text, origin, this);
    yield const AgentSettled();
  }

  @override
  Future<void> abort() async {}

  @override
  Future<void> dispose() async {}
}

class _HeldHarness implements AgentHarness {
  final gate = Completer<void>();

  @override
  Stream<AgentEvent> send(String text) async* {
    await gate.future;
    yield const AgentSettled();
  }

  @override
  Future<void> restart() async {}

  @override
  Future<void> dispose() async {}
}

void main() {
  late Directory data;
  late AppSettings settings;
  late TaskStore store;
  late File commands;

  setUp(() async {
    data = Directory.systemTemp.createTempSync('worker-concurrency-');
    settings = AppSettings(dataDir: data);
    commands = File('${data.path}/workspace/.pocket/task-commands.jsonl');
    store = TaskStore(dataDir: data);
    await store.load();
  });
  tearDown(() => data.deleteSync(recursive: true));

  Task task(
    String id, {
    TaskStatus status = TaskStatus.todo,
    bool reviewed = true,
    bool notifyOnDone = true,
  }) => Task(
    id: id,
    title: 'task $id',
    goal: 'do $id',
    tools: const ['read'],
    status: status,
    reviewed: reviewed,
    planned: true,
    notifyOnDone: notifyOnDone,
    createdAt: DateTime(2026, 12, 14, 9),
    updatedAt: DateTime(2026, 12, 14, 9),
  );

  String workerFile(int slot) =>
      '${data.path}/workspace/.pocket/task-worker-$slot.current';

  void appendDone(_ScriptedWorker worker) {
    final id = File(worker.taskFile).readAsStringSync();
    commands.parent.createSync(recursive: true);
    commands.writeAsStringSync(
      '${jsonEncode({'op': 'done', 'id': id, 'result': 'done by $id'})}\n',
      mode: FileMode.append,
    );
  }

  test('two tasks run at the same time and both finish', () async {
    store.upsert(task('t-1'));
    store.upsert(task('t-2', reviewed: false, notifyOnDone: false));
    var active = 0;
    var peak = 0;
    final both = Completer<void>();
    final release = Completer<void>();
    final pool = WorkerPool(
      capacity: 2,
      build: (slot) async =>
          _ScriptedWorker(workerFile(slot), (_, _, worker) async {
            active++;
            peak = max(peak, active);
            if (active == 2) both.complete();
            await release.future;
            appendDone(worker);
            active--;
          }),
    );
    addTearDown(pool.dispose);
    final controller = TaskController(
      settings: settings,
      store: store,
      workers: pool,
    );
    addTearDown(controller.dispose);

    final pumping = controller.pump();
    await both.future.timeout(const Duration(seconds: 5));
    expect(peak, 2);
    release.complete();
    await pumping;

    expect(store.byId('t-1')!.status, TaskStatus.done);
    expect(store.byId('t-2')!.status, TaskStatus.done);
    expect(peak, 2);
  });

  test('a task filed while another runs starts without waiting for it', () async {
    store.upsert(task('t-long', reviewed: false, notifyOnDone: false));
    final longStarted = Completer<void>();
    final release = Completer<void>();
    final second = Completer<void>();
    var longFinished = false;
    var secondStartedEarly = false;
    final pool = WorkerPool(
      capacity: 2,
      build: (slot) async => _ScriptedWorker(workerFile(slot), (_, origin, worker) async {
        if (origin == 'task:t-long') {
          longStarted.complete();
          await release.future;
          longFinished = true;
          return;
        }
        secondStartedEarly = !longFinished;
        appendDone(worker);
        if (origin == 'task:t-second') second.complete();
      }),
    );
    addTearDown(pool.dispose);
    final controller = TaskController(
      settings: settings,
      store: store,
      workers: pool,
    );
    addTearDown(controller.dispose);

    final pumping = controller.pump();
    await longStarted.future.timeout(const Duration(seconds: 5));

    // A Chat turn files this while the long task still holds its worker.
    store.upsert(task('t-second', reviewed: false, notifyOnDone: false));
    unawaited(controller.pump());

    await second.future.timeout(const Duration(seconds: 5));
    expect(secondStartedEarly, isTrue, reason: 'the long task was still held');
    expect(store.byId('t-long')!.status, TaskStatus.running);

    release.complete();
    await pumping;
    expect(store.byId('t-second')!.status, TaskStatus.done);
    // No complete_task from this fake, so the controller marks it failed.
    expect(store.byId('t-long')!.status, TaskStatus.failed);
  });

  test('a review runs while another task still runs', () async {
    store.upsert(task('t-done', status: TaskStatus.done, reviewed: false));
    store.upsert(task('t-run', reviewed: false, notifyOnDone: false));
    final origins = <String>[];
    final both = Completer<void>();
    final release = Completer<void>();
    final pool = WorkerPool(
      capacity: 2,
      build: (slot) async =>
          _ScriptedWorker(workerFile(slot), (_, origin, worker) async {
            origins.add(origin);
            if (origins.length == 2) both.complete();
            await release.future;
            if (origin.startsWith('task:')) appendDone(worker);
          }),
    );
    addTearDown(pool.dispose);
    final controller = TaskController(
      settings: settings,
      store: store,
      workers: pool,
    );
    addTearDown(controller.dispose);

    final pumping = controller.pump();
    await both.future.timeout(const Duration(seconds: 5));
    expect(origins, containsAll(['review', 'task:t-run']));
    release.complete();
    await pumping;

    expect(store.byId('t-run')!.status, TaskStatus.done);
    expect(store.byId('t-done')!.reviewed, isTrue);
  });

  test('strictTaskTools cold-starts a narrower task instead of using a worker', () async {
    final pool = WorkerPool(
      capacity: 2,
      build: (slot) async =>
          _ScriptedWorker(workerFile(slot), (_, _, _) async {}),
    );
    addTearDown(pool.dispose);

    final strict = TaskRunner(
      settings: settings,
      workers: pool,
      strictTaskTools: true,
    );
    final status = await strict.run(task('t-narrow'));

    // No harness in a test host: the cold start fails, but the point is that it
    // never borrowed a warm worker whose tool set is wider than the plan.
    expect(status, TaskStatus.failed);
    expect(pool.built, 0);

    final loose = TaskRunner(settings: settings, workers: pool);
    await loose.run(task('t-loose'));
    expect(pool.built, 1);
  });

  test('a Chat turn and a task run do not wait for each other', () async {
    final harness = _HeldHarness();
    final conversation = Conversation(harness);
    addTearDown(conversation.dispose);

    final turn = conversation.send('hello');
    expect(conversation.busy, isTrue);

    store.upsert(task('t-1'));
    final pool = WorkerPool(
      capacity: 2,
      build: (slot) async =>
          _ScriptedWorker(workerFile(slot), (_, _, worker) async {
            appendDone(worker);
          }),
    );
    addTearDown(pool.dispose);
    final controller = TaskController(
      settings: settings,
      store: store,
      workers: pool,
    );
    addTearDown(controller.dispose);

    await controller.pump();

    expect(store.byId('t-1')!.status, TaskStatus.done);
    expect(conversation.busy, isTrue, reason: 'the Chat turn was still held');

    harness.gate.complete();
    await turn;
    expect(conversation.busy, isFalse);
  });
}
