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

  testWidgets('tasks render under their sections', (tester) async {
    store.upsert(task('t-1', 'Audit the repo', TaskStatus.todo));
    store.upsert(task('t-2', 'Read CI logs', TaskStatus.running));
    store.upsert(task('t-3', 'Check dependencies', TaskStatus.done));

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TasksScreen(controller: controller, onAsk: (_) {}),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('TODO · 1'), findsOneWidget);
    expect(find.text('RUNNING · 1'), findsOneWidget);
    expect(find.text('FINISHED · 1'), findsOneWidget);
    expect(find.text('Audit the repo'), findsOneWidget);
    expect(find.text('Read CI logs'), findsOneWidget);
    expect(find.text('Check dependencies'), findsOneWidget);
  });

  testWidgets('the empty state still shows with no tasks', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TasksScreen(controller: controller, onAsk: (_) {}),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('No tasks yet'), findsOneWidget);
  });
}