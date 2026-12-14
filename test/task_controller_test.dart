import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pocketassistant/agent/agent_harness.dart';
import 'package:pocketassistant/proactive/proactive_gate.dart';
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
    ProactiveGate.endProactive();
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
  }) => Task(
    id: id,
    title: title,
    goal: 'Make the build pass again',
    tools: tools,
    status: status,
    reviewed: reviewed,
    planned: planned,
    createdAt: DateTime(2026, 12, 14, 9),
    updatedAt: DateTime(2026, 12, 14, 9),
  );

  Future<void> writeDone() async {
    final id = current.readAsStringSync();
    commands.parent.createSync(recursive: true);
    commands.writeAsStringSync(
      '${jsonEncode({'op': 'done', 'id': id, 'result': 'ok'})}\n',
    );
  }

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
}
