import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pocketassistant/agent/agent_harness.dart';
import 'package:pocketassistant/proactive/proactive_gate.dart';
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
    ProactiveGate.endProactive();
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