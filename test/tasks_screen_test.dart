import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocketassistant/screens/tasks_screen.dart';
import 'package:pocketassistant/settings/app_settings.dart';
import 'package:pocketassistant/tasks/task.dart';
import 'package:pocketassistant/tasks/task_controller.dart';
import 'package:pocketassistant/tasks/task_store.dart';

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

  Future<void> pumpScreen(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TasksScreen(controller: controller, onAsk: (_) {}),
        ),
      ),
    );
    await tester.pumpAndSettle();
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
      task('t-1', 'Publish notes', TaskStatus.blocked)..blockReason = 'Needs the API key',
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
  });
}