import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pocketassistant/agent/harness_factory.dart';
import 'package:pocketassistant/settings/app_settings.dart';
import 'package:pocketassistant/tasks/task.dart';
import 'package:pocketassistant/tasks/task_runner.dart';

void main() {
  late Directory dir;
  late AppSettings settings;

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('task-model-');
    settings = AppSettings(dataDir: dir);
    await settings.load();
  });
  tearDown(() => dir.deleteSync(recursive: true));

  Task task({String? model}) => Task(
    id: 't-1',
    title: 'Read the repo',
    goal: 'Summarise it',
    model: model,
    createdAt: DateTime(2026, 12, 13, 9),
    updatedAt: DateTime(2026, 12, 13, 9),
  );

  test('waiting is open and round-trips in JSON', () {
    expect(TaskStatus.waiting.label, 'Waiting');
    expect(TaskStatus.byName('waiting'), TaskStatus.waiting);
    expect(TaskStatus.byName('unknown'), TaskStatus.todo);

    for (final status in TaskStatus.values) {
      final open = status == TaskStatus.todo ||
          status == TaskStatus.running ||
          status == TaskStatus.waiting;
      expect(status.isFinished, !open, reason: status.name);
    }

    final created = task().copyWith(status: TaskStatus.waiting);
    expect(Task.fromJson(created.toJson())!.status, TaskStatus.waiting);
  });

  /// The model Pi is launched with, as buildPiArgs would pass it.
  String? launched(String? model) {
    final args = buildPiArgs(settings, readOnly: true, model: model);
    return args.contains('--model') ? args[args.indexOf('--model') + 1] : null;
  }

  test('the task model survives a reload', () async {
    // A fetching provider with no cached list drops guessed ids on load, so
    // save under a built-in provider the way a picked model would be saved.
    await settings.selectProvider(
      providerCatalog.firstWhere((p) => p.id == 'openai'),
    );
    await settings.selectTaskModel('fast-model');

    final reloaded = AppSettings(dataDir: dir);
    await reloaded.load();

    expect(reloaded.taskModel, 'fast-model');
    expect(reloaded.model, 'gpt-5.4');
  });

  test('a provider switch clears the old task model', () async {
    await settings.selectTaskModel('fast-model');

    await settings.selectProvider(
      providerCatalog.firstWhere((p) => p.id == 'openai'),
    );

    expect(settings.taskModel, isEmpty);
  });

  test('the review model survives a reload', () async {
    await settings.selectProvider(
      providerCatalog.firstWhere((p) => p.id == 'openai'),
    );
    await settings.selectReviewModel('review-model');

    final reloaded = AppSettings(dataDir: dir);
    await reloaded.load();

    expect(reloaded.reviewModel, 'review-model');
    expect(reloaded.model, 'gpt-5.4');
  });

  test('a provider switch clears the old review model', () async {
    await settings.selectReviewModel('review-model');

    await settings.selectProvider(
      providerCatalog.firstWhere((p) => p.id == 'openai'),
    );

    expect(settings.reviewModel, isEmpty);
  });

  test('notifyOnDone defaults true and survives a reload', () {
    final created = task();
    expect(created.notifyOnDone, isTrue);
    expect(Task.fromJson(created.toJson())!.notifyOnDone, isTrue);

    final quiet = created.copyWith(notifyOnDone: false);
    expect(quiet.notifyOnDone, isFalse);
    expect(Task.fromJson(quiet.toJson())!.notifyOnDone, isFalse);

    // A file written before the field existed means the old behavior.
    final older = created.toJson()..remove('notifyOnDone');
    expect(Task.fromJson(older)!.notifyOnDone, isTrue);
  });

  test('planned round-trips and old JSON defaults to false', () {
    final created = task();
    expect(created.planned, isFalse);
    expect(Task.fromJson(created.toJson())!.planned, isFalse);

    final planned = created.copyWith(planned: true);
    expect(Task.fromJson(planned.toJson())!.planned, isTrue);

    // A tasks.json written before the field existed is unplanned.
    final older = created.toJson()..remove('planned');
    expect(Task.fromJson(older)!.planned, isFalse);
  });

  test('task model beats the Task model, which beats the Chat model', () {
    settings
      ..model = 'chat-model'
      ..taskModel = 'fast-model';

    expect(launched(taskModelFor(task(model: 'per-task'), settings)), 'per-task');
    expect(launched(taskModelFor(task(model: ''), settings)), 'fast-model');
    expect(launched(taskModelFor(task(), settings)), 'fast-model');

    settings.taskModel = '';
    expect(taskModelFor(task(), settings), isNull);
    expect(launched(taskModelFor(task(), settings)), 'chat-model');
  });
}
