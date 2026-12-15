import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pocketassistant/agent/agent_harness.dart';
import 'package:pocketassistant/agent/pi_worker.dart';
import 'package:pocketassistant/agent/worker_pool.dart';
import 'package:pocketassistant/approvals/approval_controller.dart';
import 'package:pocketassistant/approvals/approval_types.dart';
import 'package:pocketassistant/approvals/permission_store.dart';
import 'package:pocketassistant/settings/app_settings.dart';
import 'package:pocketassistant/tasks/task.dart';
import 'package:pocketassistant/tasks/task_controller.dart';
import 'package:pocketassistant/tasks/task_planner.dart';
import 'package:pocketassistant/tasks/task_runner.dart';
import 'package:pocketassistant/tasks/task_store.dart';

class _FakePlanner implements TaskPlanner {
  _FakePlanner([this.reply]);

  final Future<TaskPlan> Function(Task task, bool reviewTools)? reply;
  final calls = <({String id, bool reviewTools})>[];

  @override
  Future<TaskPlan> plan(Task task, {required bool reviewTools}) async {
    calls.add((id: task.id, reviewTools: reviewTools));
    final answer = reply;
    return answer == null ? const TaskPlan() : answer(task, reviewTools);
  }
}

class _DoneHarness implements AgentHarness {
  _DoneHarness(this.onSend);

  final Future<void> Function() onSend;

  @override
  Stream<AgentEvent> send(String text) async* {
    await onSend();
    yield const AgentSettled();
  }

  @override
  Future<void> restart() async {}

  @override
  Future<void> dispose() async {}
}

class _BlockedHarness implements AgentHarness {
  final started = Completer<void>();
  final release = Completer<void>();
  bool disposed = false;

  @override
  Stream<AgentEvent> send(String text) async* {
    started.complete();
    await release.future;
    yield const AgentSettled();
  }

  @override
  Future<void> restart() async {}

  @override
  Future<void> dispose() async {
    disposed = true;
  }
}

class _HangingWorker implements AgentWorker {
  @override
  final String taskFile = 'task-0';

  final started = Completer<void>();
  final finish = Completer<void>();
  var runs = 0;
  var aborts = 0;

  @override
  Stream<AgentEvent> run(String text, {required String origin}) async* {
    runs++;
    if (!started.isCompleted) started.complete();
    await finish.future;
    yield const AgentSettled();
  }

  @override
  Future<void> abort() async => aborts++;

  @override
  Future<void> dispose() async {}
}

void main() {
  late Directory data;
  late AppSettings settings;
  late TaskStore store;
  late File current;
  late File commands;
  late TaskController controller;

  setUp(() async {
    data = Directory.systemTemp.createTempSync('task-controller-');
    settings = AppSettings(dataDir: data);
    current = File('${data.path}/workspace/.pocket/task-current');
    commands = File('${data.path}/workspace/.pocket/task-commands.jsonl');
    store = TaskStore(dataDir: data);
    await store.load();
  });
  tearDown(() {
    controller.dispose();
    data.deleteSync(recursive: true);
  });

  Task task(
    String id, {
    String title = 'fix it',
    TaskStatus status = TaskStatus.todo,
    List<String> tools = const ['read'],
    bool reviewed = true,
    bool planned = false,
    DateTime? at,
  }) => Task(
    id: id,
    title: title,
    goal: 'Make the build pass again',
    tools: tools,
    status: status,
    reviewed: reviewed,
    planned: planned,
    createdAt: at ?? DateTime(2026, 12, 14, 9),
    updatedAt: at ?? DateTime(2026, 12, 14, 9),
  );

  Future<void> writeDone() async {
    final id = current.readAsStringSync();
    commands.parent.createSync(recursive: true);
    commands.writeAsStringSync(
      '${jsonEncode({'op': 'done', 'id': id, 'result': 'ok'})}\n',
    );
  }

  Future<ApprovalController> approvalQueue() async {
    final rules = PermissionStore(dataDir: data);
    await rules.load();
    final approvals = ApprovalController(rules: rules);
    addTearDown(approvals.dispose);
    return approvals;
  }

  ApprovalRequest approvalRequest(String id, String taskId) => ApprovalRequest(
    id: id,
    origin: 'task:$taskId',
    tool: 'bash',
    argsPreview: '{}',
    reason: 'Risky command',
    createdAt: DateTime(2026, 12, 14),
  );

  TaskController withApprovals(
    ApprovalController approvals,
    AgentHarness harness,
  ) => TaskController(
    settings: settings,
    store: store,
    runner: TaskRunner(
      settings: settings,
      harnessOverride: () => harness,
      approvals: approvals,
    ),
    planner: _FakePlanner(),
    approvals: approvals,
  );

  TaskController withPlanner(_FakePlanner planner) {
    final runner = TaskRunner(
      settings: settings,
      harnessOverride: () => _DoneHarness(writeDone),
    );
    return TaskController(
      settings: settings,
      store: store,
      runner: runner,
      planner: planner,
    );
  }

  test('a review in flight is not scheduled again', () async {
    final worker = _HangingWorker();
    final pool = WorkerPool(capacity: 2, build: (_) async => worker);
    addTearDown(pool.dispose);
    store.upsert(task('t-1', status: TaskStatus.done, reviewed: false));

    controller = TaskController(
      settings: settings,
      store: store,
      runner: TaskRunner(
        settings: settings,
        harnessOverride: () => _DoneHarness(() async {}),
      ),
      planner: _FakePlanner(),
      workers: pool,
    );

    final first = controller.pump();
    await worker.started.future;
    expect(controller.store.byId('t-1')!.reviewed, isFalse);

    // A second pump must wait for the review, not refill the slot with the
    // review it already has: that refill returned a completed future, won
    // Future.any, and spun in microtasks until Android killed the app.
    var secondDone = false;
    final second = controller.pump().then((_) => secondDone = true);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(secondDone, isFalse, reason: 'the review is still running');
    expect(worker.runs, 1);

    worker.finish.complete();
    await first;
    await second;
    expect(worker.runs, 1);
    expect(controller.store.byId('t-1')!.reviewed, isTrue);
  });

  test('an agent task is renamed and tooled before it runs', () async {
    commands.parent.createSync(recursive: true);
    commands.writeAsStringSync(
      '${jsonEncode({
        'op': 'create',
        'id': 't-1',
        'title': 'fix it',
        'goal': 'Make the build pass again',
        'tools': ['read'],
      })}\n',
    );
    final planner = _FakePlanner(
      (_, _) async =>
          const TaskPlan(title: 'Fix the Build', tools: ['grep', 'read']),
    );
    controller = withPlanner(planner);

    await controller.pump();

    final planned = store.byId('t-1')!;
    expect(planned.title, 'Fix the Build');
    expect(planned.tools, ['grep', 'read']);
    expect(planned.planned, isTrue);
    expect(planned.status, TaskStatus.done);
    expect(planner.calls.single.reviewTools, isTrue);
  });

  test('a composer task is named before its run', () async {
    final planner = _FakePlanner(
      (_, _) async => const TaskPlan(title: 'Buy Groceries', tools: ['read']),
    );
    controller = withPlanner(planner);

    await controller.createFromUser('Buy milk\nfrom the corner shop');

    final filed = store.list.single;
    expect(filed.title, 'Buy Groceries');
    expect(filed.tools, ['read']);
    expect(filed.planned, isTrue);
    expect(filed.status, TaskStatus.done);
    expect(planner.calls.single.reviewTools, isTrue);
  });

  test('an old done task is named without asking for tools', () async {
    store.upsert(task('t-1', title: 'old hint', status: TaskStatus.done));
    final planner = _FakePlanner(
      (_, _) async => const TaskPlan(title: 'Old Finished Work'),
    );
    controller = withPlanner(planner);

    await controller.pump();

    final planned = store.byId('t-1')!;
    expect(planned.title, 'Old Finished Work');
    expect(planned.status, TaskStatus.done);
    expect(planned.planned, isTrue);
    expect(planner.calls.single.reviewTools, isFalse);
  });

  test('a task is planned once, not on every pump', () async {
    store.upsert(task('t-1', status: TaskStatus.done));
    final planner = _FakePlanner(
      (_, _) async => const TaskPlan(title: 'Done Thing'),
    );
    controller = withPlanner(planner);

    await controller.pump();
    await controller.pump();

    expect(planner.calls, hasLength(1));
    expect(store.byId('t-1')!.title, 'Done Thing');
  });

  test('a failed plan keeps the hint and the task still runs', () async {
    store.upsert(task('t-1'));
    final planner = _FakePlanner(
      (_, _) => Future.error(TimeoutException('slow')),
    );
    controller = withPlanner(planner);

    await controller.pump();

    final ran = store.byId('t-1')!;
    expect(ran.title, 'fix it');
    expect(ran.tools, ['read']);
    expect(ran.planned, isTrue);
    expect(ran.status, TaskStatus.done);
  });

  test('clearTasks reports what it removed and what it skipped', () {
    store.upsert(task('done', status: TaskStatus.done));
    store.upsert(task('blocked', status: TaskStatus.blocked));
    store.upsert(task('todo', status: TaskStatus.todo));
    store.upsert(task('running', status: TaskStatus.running));
    store.upsert(task('waiting', status: TaskStatus.waiting));
    controller = withPlanner(_FakePlanner());

    final result = controller.clearTasks();

    expect(result.removed, 2);
    expect(result.skipped, 3);
    expect(store.byId('done'), isNull);
    expect(store.byId('blocked'), isNull);
    expect(store.byId('todo'), isNotNull);
    expect(store.byId('running'), isNotNull);
    expect(store.byId('waiting'), isNotNull);
  });

  test('clearTasks honours status and olderThanDays', () {
    store.upsert(task('old', status: TaskStatus.done, at: DateTime(2026, 1, 1)));
    store.upsert(task('new', status: TaskStatus.done, at: DateTime(2026, 12, 14)));
    store.upsert(task('old-blocked', status: TaskStatus.blocked, at: DateTime(2026, 1, 1)));
    controller = withPlanner(_FakePlanner());

    final byAge = controller.clearTasks(olderThanDays: 7);
    expect(byAge.removed, 2);
    expect(store.byId('old'), isNull);
    expect(store.byId('old-blocked'), isNull);
    expect(store.byId('new'), isNotNull);

    final byStatus = controller.clearTasks(status: TaskStatus.blocked);
    expect(byStatus.removed, 0);
    expect(store.byId('new'), isNotNull);
  });

  test('deleteTask refuses running and waiting tasks, removes a finished one', () {
    store.upsert(task('running', status: TaskStatus.running));
    store.upsert(task('waiting', status: TaskStatus.waiting));
    store.upsert(task('done', status: TaskStatus.done));
    controller = withPlanner(_FakePlanner());

    expect(controller.deleteTask('running'), isFalse);
    expect(store.byId('running'), isNotNull);
    expect(controller.deleteTask('waiting'), isFalse);
    expect(store.byId('waiting'), isNotNull);
    expect(controller.deleteTask('done'), isTrue);
    expect(store.byId('done'), isNull);
  });

  test('the delete command refuses running and waiting tasks', () async {
    store.upsert(task('running', status: TaskStatus.running));
    store.upsert(task('waiting', status: TaskStatus.waiting));
    store.upsert(task('done', status: TaskStatus.done));
    commands.parent.createSync(recursive: true);
    commands.writeAsStringSync([
      jsonEncode({'op': 'delete', 'id': 'running'}),
      jsonEncode({'op': 'delete', 'id': 'waiting'}),
      jsonEncode({'op': 'delete', 'id': 'done'}),
    ].join('\n'));
    controller = withPlanner(_FakePlanner());

    expect(await controller.drain(), isTrue);
    expect(store.byId('running'), isNotNull);
    expect(store.byId('waiting'), isNotNull);
    expect(store.byId('done'), isNull);
  });

  test('a persisted waiting task fails as approval lost on load', () async {
    store.upsert(
      task(
        't-wait',
        status: TaskStatus.waiting,
        at: DateTime(2020, 1, 1),
      ),
    );
    controller = withPlanner(_FakePlanner());

    await controller.load();

    final failed = store.byId('t-wait')!;
    expect(failed.status, TaskStatus.failed);
    expect(failed.blockReason, 'approval lost');
    expect(failed.updatedAt.isAfter(DateTime(2020, 1, 1)), isTrue);

    final reloaded = TaskStore(dataDir: data);
    await reloaded.load();
    expect(reloaded.byId('t-wait')!.status, TaskStatus.failed);
    expect(reloaded.byId('t-wait')!.blockReason, 'approval lost');
  });

  test('a waiting task can be stopped, but never runs or is reviewed', () async {
    store.upsert(
      task('t-wait', status: TaskStatus.waiting, reviewed: false),
    );
    final planner = _FakePlanner();
    controller = withPlanner(planner);

    await controller.pump();
    await controller.start('t-wait');

    expect(store.byId('t-wait')!.status, TaskStatus.waiting);
    expect(store.byId('t-wait')!.reviewed, isFalse);

    expect(await controller.cancelTask('t-wait'), isTrue);
    expect(store.byId('t-wait')!.status, TaskStatus.blocked);
    expect(store.byId('t-wait')!.blockReason, 'stopped');
  });

  test(
    'a task waits while its approval is pending and runs again when allowed',
    () async {
      final approvals = await approvalQueue();
      final harness = _BlockedHarness();
      store.upsert(task('t-1', planned: true));
      controller = withApprovals(approvals, harness);

      final pumping = controller.pump();
      await harness.started.future.timeout(const Duration(seconds: 5));
      expect(store.byId('t-1')!.status, TaskStatus.running);

      final decision = approvals.ask(approvalRequest('a-1', 't-1'));
      expect(store.byId('t-1')!.status, TaskStatus.waiting);

      expect(approvals.allow('a-1'), isTrue);
      expect(await decision, ApprovalDecision.allow);
      expect(store.byId('t-1')!.status, TaskStatus.running);

      await writeDone();
      harness.release.complete();
      await pumping.timeout(const Duration(seconds: 5));

      expect(store.byId('t-1')!.status, TaskStatus.done);
      expect(approvals.pending, isEmpty);
    },
  );

  test('stopping a waiting task blocks it, denies the approval and aborts the turn', () async {
    final approvals = await approvalQueue();
    final harness = _BlockedHarness();
    store.upsert(task('t-1', planned: true));
    controller = withApprovals(approvals, harness);

    final pumping = controller.pump();
    await harness.started.future.timeout(const Duration(seconds: 5));
    final decision = approvals.ask(approvalRequest('a-1', 't-1'));
    expect(store.byId('t-1')!.status, TaskStatus.waiting);

    expect(await controller.cancelTask('t-1'), isTrue);
    expect(store.byId('t-1')!.status, TaskStatus.blocked);
    expect(store.byId('t-1')!.blockReason, 'stopped');
    expect(approvals.pending, isEmpty);
    expect(
      await decision.timeout(const Duration(seconds: 5)),
      ApprovalDecision.deny,
    );

    harness.release.complete();
    await pumping.timeout(const Duration(seconds: 5));
    expect(store.byId('t-1')!.status, TaskStatus.blocked);
    expect(harness.disposed, isTrue);
  });

  test(
    'cancel stops every running task and clears its pending approvals',
    () async {
      final approvals = await approvalQueue();
      final harness = _BlockedHarness();
      store.upsert(task('t-1', planned: true));
      controller = withApprovals(approvals, harness);

      final pumping = controller.pump();
      await harness.started.future.timeout(const Duration(seconds: 5));
      final decision = approvals.ask(approvalRequest('a-1', 't-1'));
      expect(store.byId('t-1')!.status, TaskStatus.waiting);

      await controller.cancel();
      expect(store.byId('t-1')!.status, TaskStatus.blocked);
      expect(store.byId('t-1')!.blockReason, 'stopped');
      expect(approvals.pending, isEmpty);
      expect(
        await decision.timeout(const Duration(seconds: 5)),
        ApprovalDecision.deny,
      );

      harness.release.complete();
      await pumping.timeout(const Duration(seconds: 5));
      expect(store.byId('t-1')!.status, TaskStatus.blocked);
      expect(harness.disposed, isTrue);
    },
  );

  test('cancelling one task leaves the other running', () async {
    final workers = <_HangingWorker>[];
    final pool = WorkerPool(
      capacity: 2,
      build: (_) async {
        final worker = _HangingWorker();
        workers.add(worker);
        return worker;
      },
    );
    addTearDown(pool.dispose);
    store.upsert(task('t-1'));
    store.upsert(task('t-2'));
    controller = TaskController(
      settings: settings,
      store: store,
      runner: TaskRunner(settings: settings, workers: pool),
      planner: _FakePlanner(),
      workers: pool,
    );

    final pumping = controller.pump();
    for (var i = 0; i < 200; i++) {
      if (workers.where((worker) => worker.runs > 0).length == 2) break;
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(workers, hasLength(2));
    expect(store.byId('t-1')!.status, TaskStatus.running);
    expect(store.byId('t-2')!.status, TaskStatus.running);

    expect(await controller.cancelTask('t-1'), isTrue);
    await Future<void>.delayed(const Duration(milliseconds: 20));

    expect(store.byId('t-1')!.status, TaskStatus.blocked);
    expect(store.byId('t-1')!.blockReason, 'stopped');
    expect(store.byId('t-2')!.status, TaskStatus.running);
    expect(workers.fold(0, (sum, worker) => sum + worker.aborts), 1);

    for (final worker in workers) {
      if (!worker.finish.isCompleted) worker.finish.complete();
    }
    await pumping.timeout(const Duration(seconds: 5));
  });
}
