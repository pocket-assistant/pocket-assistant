import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocketassistant/agent/agent_harness.dart';
import 'package:pocketassistant/dictation/composer_recorder.dart';
import 'package:pocketassistant/dictation/dictation_controller.dart';
import 'package:pocketassistant/dictation/whisper_transcriber.dart';
import 'package:pocketassistant/screens/tasks_screen.dart';
import 'package:pocketassistant/settings/app_settings.dart';
import 'package:pocketassistant/tasks/task.dart';
import 'package:pocketassistant/tasks/task_controller.dart';
import 'package:pocketassistant/tasks/task_runner.dart';
import 'package:pocketassistant/tasks/task_store.dart';

/// Holds the turn open, so the filed task is visible while it runs.
class _GateHarness implements AgentHarness {
  final gate = Completer<void>();
  bool started = false;

  @override
  Stream<AgentEvent> send(String text) async* {
    started = true;
    await gate.future;
    yield const AgentSettled();
  }

  @override
  Future<void> restart() async {}

  @override
  Future<void> dispose() async {}
}

class _FakeRecorder implements ComposerRecorder {
  String? path;

  @override
  Future<bool> ensurePermission() async => true;

  @override
  Future<void> start(String path) async => this.path = path;

  @override
  Future<String?> stop() async => path;

  @override
  Future<void> cancel() async {}

  @override
  Stream<double> get levels => const Stream<double>.empty();

  @override
  Future<void> dispose() async {}
}

class _FakeTranscriber implements Transcriber {
  _FakeTranscriber(this.text);

  final String text;

  @override
  bool get available => true;

  @override
  Future<String> transcribe(String wavPath) async => text;

  @override
  Future<void> cancel() async {}
}

void main() {
  late Directory data;
  late TaskStore store;
  late TaskController controller;

  setUp(() {
    data = Directory.systemTemp.createTempSync('tasks-screen-');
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

  Task task(String id, String title, TaskStatus status) => Task(
    id: id,
    title: title,
    goal: 'Goal for $title',
    tools: const ['read'],
    status: status,
    createdAt: DateTime(2026, 12, 13, 9),
    updatedAt: DateTime(2026, 12, 13, 9),
  );

  Future<void> pumpScreen(WidgetTester tester, {Dictation? dictation}) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TasksScreen(
            controller: controller,
            onAsk: (_) {},
            dictation: dictation,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// A controller whose subagent is a fake, so a send never needs Pi.
  TaskController withRunner(AgentHarness harness) => TaskController(
    settings: AppSettings(dataDir: data),
    store: store,
    runner: TaskRunner(
      settings: AppSettings(dataDir: data),
      harnessOverride: () => harness,
    ),
  );

  /// Async handlers run over several microtasks; a frame at a time flushes them.
  Future<void> flush(WidgetTester tester) async {
    for (var i = 0; i < 4; i++) {
      await tester.pump();
    }
  }

  testWidgets('tasks render under their sections', (tester) async {
    store.upsert(task('t-1', 'Audit the repo', TaskStatus.todo));
    store.upsert(task('t-2', 'Read CI logs', TaskStatus.running));
    store.upsert(task('t-3', 'Check dependencies', TaskStatus.done));

    await pumpScreen(tester);

    expect(find.text('All tasks'), findsOneWidget);
    expect(find.text('2 open · 1 finished'), findsOneWidget);
    expect(find.text('To do · 1'), findsOneWidget);
    expect(find.text('Running · 1'), findsOneWidget);
    expect(find.text('Finished · 1'), findsOneWidget);
    expect(find.text('Audit the repo'), findsOneWidget);
    expect(find.text('Read CI logs'), findsOneWidget);
    expect(find.text('Check dependencies'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, 'Start'), findsOneWidget);
  });

  testWidgets('waiting tasks count as open and show the waiting hint', (
    tester,
  ) async {
    store.upsert(task('t-1', 'Send the invoice', TaskStatus.waiting));

    await pumpScreen(tester);

    expect(find.text('1 open · 0 finished'), findsOneWidget);
    expect(find.text('Waiting · 1'), findsOneWidget);
    expect(find.textContaining('Waiting for approval'), findsOneWidget);
    expect(find.byIcon(Icons.hourglass_empty), findsOneWidget);
  });

  testWidgets('Stop on a waiting task blocks it as stopped', (tester) async {
    store.upsert(task('t-1', 'Send the invoice', TaskStatus.waiting));

    await pumpScreen(tester);
    await tester.tap(find.byKey(const Key('task-stop-t-1')));
    await tester.pumpAndSettle();

    expect(store.byId('t-1')!.status, TaskStatus.blocked);
    expect(store.byId('t-1')!.blockReason, 'stopped');
    expect(find.text('Waiting for approval'), findsNothing);
    expect(find.text('Waiting · 1'), findsNothing);
    expect(find.text('Finished · 1'), findsOneWidget);
  });

  testWidgets('Start runs the todo without opening the sheet', (tester) async {
    store.upsert(task('t-1', 'Audit the repo', TaskStatus.todo));

    await pumpScreen(tester);
    await tester.tap(find.widgetWithText(FilledButton, 'Start'));
    await tester.pump();

    expect(find.text('Ask Chief to review'), findsNothing);

    // No key in this fixture, so the run fails at once and lands in Finished.
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.text('Finished · 1'), findsOneWidget);
    expect(find.text('To do · 1'), findsNothing);
  });

  testWidgets('a blocked task says Needs input and why', (tester) async {
    store.upsert(
      task('t-1', 'Publish notes', TaskStatus.blocked)
        ..blockReason = 'Needs the API key',
    );

    await pumpScreen(tester);

    expect(find.textContaining('Needs input'), findsOneWidget);
    expect(find.text('Needs the API key'), findsOneWidget);
    expect(find.text('Finished · 1'), findsOneWidget);
  });

  testWidgets('a section header collapses its rows', (tester) async {
    store.upsert(task('t-1', 'Audit the repo', TaskStatus.todo));
    store.upsert(task('t-2', 'Read CI logs', TaskStatus.running));

    await pumpScreen(tester);
    await tester.tap(find.text('Running · 1'));
    await tester.pumpAndSettle();

    expect(find.text('Read CI logs'), findsNothing);
    expect(find.text('Audit the repo'), findsOneWidget);
    expect(find.text('Running · 1'), findsOneWidget);
  });

  testWidgets('the empty state still shows with no tasks', (tester) async {
    await pumpScreen(tester);

    expect(find.text('No tasks yet'), findsOneWidget);
    expect(find.text('0 open · 0 finished'), findsOneWidget);
    expect(find.text('Clear finished'), findsNothing);
  });

  testWidgets('Clear finished asks, then removes only the finished tasks', (
    tester,
  ) async {
    store.upsert(task('t-1', 'Audit the repo', TaskStatus.todo));
    store.upsert(task('t-2', 'Read CI logs', TaskStatus.done));
    store.upsert(task('t-3', 'Check dependencies', TaskStatus.blocked));

    await pumpScreen(tester);
    expect(find.text('Clear finished'), findsOneWidget);

    await tester.tap(find.byKey(const Key('tasks-clear-finished')));
    await tester.pumpAndSettle();
    expect(find.text('Clear 2 finished tasks?'), findsOneWidget);

    await tester.tap(find.widgetWithText(TextButton, 'Clear'));
    await tester.pumpAndSettle();

    expect(find.text('Cleared 2 finished tasks'), findsOneWidget);
    expect(store.byId('t-1'), isNotNull);
    expect(store.byId('t-2'), isNull);
    expect(store.byId('t-3'), isNull);
    expect(find.text('1 open · 0 finished'), findsOneWidget);
    expect(find.text('Clear finished'), findsNothing);
  });

  testWidgets('cancelling the Clear dialog keeps the finished tasks', (
    tester,
  ) async {
    store.upsert(task('t-2', 'Read CI logs', TaskStatus.done));

    await pumpScreen(tester);
    await tester.tap(find.byKey(const Key('tasks-clear-finished')));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
    await tester.pumpAndSettle();

    expect(store.byId('t-2'), isNotNull);
    expect(find.text('Cleared 1 finished task'), findsNothing);
  });

  testWidgets('sending the composer files a task and clears the field', (
    tester,
  ) async {
    final harness = _GateHarness();
    controller.dispose();
    controller = withRunner(harness);
    await pumpScreen(tester);

    expect(find.text('Add a task…'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'Buy milk');
    await tester.pump();
    await tester.tap(find.byKey(const Key('tasks-send')));
    await flush(tester);

    expect(find.text('Task filed'), findsOneWidget);
    expect(find.text('Buy milk'), findsOneWidget);
    final filed = store.list.single;
    expect(filed.notifyOnDone, isFalse);
    expect(filed.status, TaskStatus.running);
    expect(harness.started, isTrue);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      isEmpty,
    );

    harness.gate.complete();
    await flush(tester);
  });

  testWidgets('an empty composer sends nothing', (tester) async {
    await pumpScreen(tester);

    await tester.tap(find.byKey(const Key('tasks-send')));
    await flush(tester);

    expect(store.list, isEmpty);
    expect(find.text('Task filed'), findsNothing);
  });

  testWidgets('the mic inserts a transcript into the field, never a task', (
    tester,
  ) async {
    final recorder = _FakeRecorder();
    await pumpScreen(
      tester,
      dictation: Dictation(
        recorder: recorder,
        transcriber: _FakeTranscriber('water the plants'),
      ),
    );

    expect(find.byKey(const Key('tasks-mic')), findsOneWidget);
    await tester.tap(find.byKey(const Key('tasks-mic')));
    await flush(tester);
    expect(find.byKey(const Key('tasks-mic-stop')), findsOneWidget);
    expect(
      recorder.path,
      startsWith('${data.path}/workspace/.pocket/dictation/'),
    );

    await tester.tap(find.byKey(const Key('tasks-mic-stop')));
    await flush(tester);

    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      'water the plants',
    );
    expect(store.list, isEmpty);
    expect(find.text('Task filed'), findsNothing);
  });

  testWidgets('a silent take leaves the quick-add field alone', (tester) async {
    await pumpScreen(
      tester,
      dictation: Dictation(
        recorder: _FakeRecorder(),
        transcriber: _FakeTranscriber('*coughing*'),
      ),
    );

    await tester.tap(find.byKey(const Key('tasks-mic')));
    await flush(tester);
    await tester.tap(find.byKey(const Key('tasks-mic-stop')));
    await flush(tester);

    expect(find.text('No speech was recognised.'), findsOneWidget);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      isEmpty,
    );
    expect(store.list, isEmpty);
  });
}
