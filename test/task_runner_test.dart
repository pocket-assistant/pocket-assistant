import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pocketassistant/agent/agent_harness.dart';
import 'package:pocketassistant/approvals/approval_controller.dart';
import 'package:pocketassistant/approvals/approval_types.dart';
import 'package:pocketassistant/approvals/permission_store.dart';
import 'package:pocketassistant/settings/app_settings.dart';
import 'package:pocketassistant/tasks/task.dart';
import 'package:pocketassistant/tasks/task_controller.dart';
import 'package:pocketassistant/tasks/task_runner.dart';
import 'package:pocketassistant/tasks/task_store.dart';

/// Answers in one chunk and runs [onSend] first, which is where a test writes
/// the command the subagent would have written.
class _CommandHarness implements AgentHarness {
  _CommandHarness(this.onSend);

  final Future<void> Function() onSend;
  bool disposed = false;

  @override
  Stream<AgentEvent> send(String text) async* {
    await onSend();
    yield const AgentSettled();
  }

  @override
  Future<void> restart() async {}

  @override
  Future<void> dispose() async {
    disposed = true;
  }
}

void main() {
  late Directory data;
  late File current;
  late File commands;
  late AppSettings settings;

  setUp(() {
    data = Directory.systemTemp.createTempSync('task-runner-');
    current = File('${data.path}/workspace/.pocket/task-current');
    commands = File('${data.path}/workspace/.pocket/task-commands.jsonl');
    settings = AppSettings(dataDir: data);
  });
  tearDown(() => data.deleteSync(recursive: true));

  Task task(String id) => Task(
    id: id,
    title: 'Read the repo',
    goal: 'Summarise it',
    tools: const ['read'],
    createdAt: DateTime(2026, 12, 13, 9),
    updatedAt: DateTime(2026, 12, 13, 9),
  );

  Future<void> writeCommand(Map<String, Object?> command, {String? id}) async {
    final resolved = id ?? current.readAsStringSync();
    commands.parent.createSync(recursive: true);
    commands.writeAsStringSync('${jsonEncode({...command, 'id': resolved})}\n');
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

  test('writes the current task for the run and clears it after', () async {
    String? seen;
    final harness = _CommandHarness(() async {
      seen = current.readAsStringSync();
    });
    final runner = TaskRunner(
      settings: settings,
      harnessOverride: () => harness,
    );

    final status = await runner.run(task('t-1'));

    expect(seen, 't-1');
    expect(status, TaskStatus.running);
    expect(current.existsSync(), isFalse);
    expect(harness.disposed, isTrue);
  });

  test('complete_task ends the task done with its result', () async {
    final store = TaskStore(dataDir: data);
    await store.load();
    store.upsert(task('t-1'));
    final runner = TaskRunner(
      settings: settings,
      harnessOverride: () => _CommandHarness(
        () => writeCommand({'op': 'done', 'result': 'Read the repo.'}),
      ),
    );
    final controller = TaskController(
      settings: settings,
      store: store,
      runner: runner,
    );

    await controller.pump();

    final finished = store.byId('t-1')!;
    expect(finished.status, TaskStatus.done);
    expect(finished.result, 'Read the repo.');
    expect(finished.reviewed, isTrue);
    controller.dispose();
  });

  test('block_task ends the task blocked with its reason', () async {
    final store = TaskStore(dataDir: data);
    await store.load();
    store.upsert(task('t-1'));
    final runner = TaskRunner(
      settings: settings,
      harnessOverride: () => _CommandHarness(
        () => writeCommand({'op': 'blocked', 'reason': 'No CI access'}),
      ),
    );
    final controller = TaskController(
      settings: settings,
      store: store,
      runner: runner,
    );

    await controller.pump();

    final blocked = store.byId('t-1')!;
    expect(blocked.status, TaskStatus.blocked);
    expect(blocked.blockReason, 'No CI access');
    controller.dispose();
  });

  test('a start command runs a task that is already filed', () async {
    final store = TaskStore(dataDir: data);
    await store.load();
    store.upsert(task('t-1'));
    commands.parent.createSync(recursive: true);
    commands.writeAsStringSync('${jsonEncode({'op': 'start', 'id': 't-1'})}\n');
    final runner = TaskRunner(
      settings: settings,
      harnessOverride: () => _CommandHarness(
        () => writeCommand({'op': 'done', 'result': 'ok'}),
      ),
    );
    final controller = TaskController(
      settings: settings,
      store: store,
      runner: runner,
    );

    await controller.pump();

    expect(store.byId('t-1')!.status, TaskStatus.done);
    controller.dispose();
  });

  test('a done command lands while the turn is still running', () async {
    final store = TaskStore(dataDir: data);
    await store.load();
    store.upsert(task('t-1'));
    final started = Completer<void>();
    final release = Completer<void>();
    final runner = TaskRunner(
      settings: settings,
      harnessOverride: () => _CommandHarness(() async {
        started.complete();
        await release.future;
      }),
    );
    final controller = TaskController(
      settings: settings,
      store: store,
      runner: runner,
    );

    final pump = controller.pump();
    await started.future;
    await writeCommand({'op': 'done', 'result': 'Read the repo.'});

    // The turn is still blocked on the gate; only the drain timer can see it.
    final deadline = DateTime.now().add(const Duration(seconds: 5));
    while (store.byId('t-1')!.status != TaskStatus.done &&
        DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    expect(release.isCompleted, isFalse);
    expect(store.byId('t-1')!.status, TaskStatus.done);

    release.complete();
    await pump;

    final finished = store.byId('t-1')!;
    expect(finished.status, TaskStatus.done);
    expect(finished.result, 'Read the repo.');
    expect(finished.reviewed, isTrue);
    controller.dispose();
  });

  test('a task typed in Tasks runs unreviewed and posts nothing', () async {
    final store = TaskStore(dataDir: data);
    await store.load();
    final posts = <String>[];
    final runner = TaskRunner(
      settings: settings,
      harnessOverride: () => _CommandHarness(() async {
        await writeCommand({'op': 'done', 'result': 'Found it.'});
        // A subagent that ignores the brief must still not reach Chat.
        File('${data.path}/workspace/.pocket/chat-post.jsonl')
            .writeAsStringSync('${jsonEncode({'text': 'stray'})}\n');
      }),
    );
    final controller = TaskController(
      settings: settings,
      store: store,
      runner: runner,
      onPost: posts.add,
    );

    await controller.createFromUser('Buy milk\nfrom the corner shop');

    final filed = store.list.single;
    expect(filed.title, 'Buy milk');
    expect(filed.goal, 'Buy milk\nfrom the corner shop');
    expect(filed.notifyOnDone, isFalse);
    expect(filed.status, TaskStatus.done);
    expect(filed.result, 'Found it.');
    expect(filed.reviewed, isFalse);
    expect(posts, isEmpty);

    // A later pump must not pick it up for review, and the stray post is gone.
    await controller.pump();
    expect(store.byId(filed.id)!.reviewed, isFalse);
    expect(posts, isEmpty);
    expect(
      File('${data.path}/workspace/.pocket/chat-post.jsonl').existsSync(),
      isFalse,
    );
    controller.dispose();
  });

  test('the task brief says it is alone and must block on a missing fact', () {
    final text = buildTaskPrompt(task('t-1'));

    expect(text, contains('You do not see the chat history'));
    expect(text, contains('block_task(reason) naming it'));
    expect(text, contains('only when the app shows it'));
    expect(text, contains('complete_task(result)'));
  });

  test('a review runs in a session of its own', () {
    expect(reviewSessionId, 'pocket-review');
  });

  test('a turn does not time out while its approval is pending', () async {
    final approvals = await approvalQueue();
    final started = Completer<void>();
    final release = Completer<void>();
    late final Future<ApprovalDecision> decision;
    final harness = _CommandHarness(() async {
      // Ask before the turn blocks, so the 50 ms timeout can never fire in the
      // gap between the harness starting and the approval registering.
      decision = approvals.ask(approvalRequest('a-1', 't-1'));
      started.complete();
      await release.future;
    });
    final runner = TaskRunner(
      settings: settings,
      approvals: approvals,
      turnTimeout: const Duration(milliseconds: 50),
      harnessOverride: () => harness,
    );

    var settled = false;
    final running = runner.run(task('t-1'));
    unawaited(running.then((_) => settled = true));
    await started.future.timeout(const Duration(seconds: 5));

    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(settled, isFalse, reason: 'the timeout pauses while pending');
    expect(harness.disposed, isFalse);

    expect(approvals.allow('a-1'), isTrue);
    expect(await decision, ApprovalDecision.allow);
    release.complete();
    expect(await running, TaskStatus.running);
    expect(harness.disposed, isTrue);
  });

  test('a turn times out once no approval is pending', () async {
    final approvals = await approvalQueue();
    final started = Completer<void>();
    final release = Completer<void>();
    final harness = _CommandHarness(() async {
      started.complete();
      await release.future;
    });
    final runner = TaskRunner(
      settings: settings,
      approvals: approvals,
      turnTimeout: const Duration(milliseconds: 50),
      harnessOverride: () => harness,
    );

    final running = runner.run(task('t-1'));
    await started.future.timeout(const Duration(seconds: 5));
    final decision = approvals.ask(approvalRequest('a-1', 't-1'));
    expect(approvals.allow('a-1'), isTrue);
    expect(await decision, ApprovalDecision.allow);

    expect(
      await running.timeout(const Duration(seconds: 5)),
      TaskStatus.failed,
    );
    expect(harness.disposed, isTrue);
    release.complete();
    await Future<void>.delayed(Duration.zero);
  });

  test('a finished turn clears a pending approval for its task', () async {
    final approvals = await approvalQueue();
    final pending = approvals.ask(approvalRequest('a-1', 't-1'));
    final runner = TaskRunner(
      settings: settings,
      approvals: approvals,
      harnessOverride: () => _CommandHarness(() async {}),
    );

    expect(await runner.run(task('t-1')), TaskStatus.running);
    expect(approvals.hasPendingForTask('t-1'), isFalse);
    expect(await pending, ApprovalDecision.deny);
  });

  test('a turn that reports nothing fails the task', () async {
    final store = TaskStore(dataDir: data);
    await store.load();
    store.upsert(task('t-1'));
    final runner = TaskRunner(
      settings: settings,
      harnessOverride: () => _CommandHarness(() async {}),
    );
    final controller = TaskController(
      settings: settings,
      store: store,
      runner: runner,
    );

    await controller.pump();

    expect(store.byId('t-1')!.status, TaskStatus.failed);
    controller.dispose();
  });
}
