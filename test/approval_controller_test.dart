import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pocketassistant/approvals/approval_controller.dart';
import 'package:pocketassistant/approvals/approval_types.dart';
import 'package:pocketassistant/approvals/permission_store.dart';

void main() {
  late Directory data;
  late PermissionStore rules;

  setUp(() async {
    data = Directory.systemTemp.createTempSync('approval-controller-');
    rules = PermissionStore(dataDir: data);
    await rules.load();
  });
  tearDown(() => data.deleteSync(recursive: true));

  ApprovalRequest request(
    String id, {
    String origin = 'task:t-1',
    String tool = 'bash',
    ApprovalRule? suggestedRule,
  }) => ApprovalRequest(
    id: id,
    origin: origin,
    tool: tool,
    argsPreview: '{}',
    reason: 'Risky',
    ruleId: 'bash-risky',
    suggestedRule: suggestedRule,
    createdAt: DateTime(2026, 12, 14),
  );

  test('asks queue FIFO and allow resolves only the selected request', () async {
    final pending = <String>[];
    final resolved = <String>[];
    final controller = ApprovalController(
      rules: rules,
      onPending: (request) => pending.add(request.id),
      onResolved: resolved.add,
    );
    addTearDown(controller.dispose);
    var notified = 0;
    controller.addListener(() => notified++);

    final first = controller.ask(request('a-1'));
    final second = controller.ask(request('a-2', origin: 'task:t-2'));
    expect(controller.pending.map((r) => r.id), ['a-1', 'a-2']);
    expect(controller.current?.id, 'a-1');
    expect(controller.byId('a-2')?.origin, 'task:t-2');
    expect(controller.hasPendingForTask('t-1'), isTrue);
    expect(controller.hasPendingForTask('t-9'), isFalse);
    expect(controller.hasPendingForOrigin('task:t-2'), isTrue);
    expect(pending, ['a-1', 'a-2']);
    expect(notified, 2);

    expect(controller.allow('missing'), isFalse);
    expect(controller.allow('a-1'), isTrue);
    expect(await first, ApprovalDecision.allow);
    expect(controller.pending.map((r) => r.id), ['a-2']);
    expect(controller.current?.id, 'a-2');
    expect(resolved, ['a-1']);
    expect(notified, 3);

    expect(controller.allow('a-1'), isFalse);
    expect(controller.allow('a-2'), isTrue);
    expect(await second, ApprovalDecision.allow);
    expect(controller.pending, isEmpty);
    expect(controller.current, isNull);
    expect(resolved, ['a-1', 'a-2']);
  });

  test('alwaysAllow saves the suggested rule and resolves allowAlways', () async {
    final rule = ApprovalRule.suggest('bash', const {'command': 'rm -rf x'})!;
    final controller = ApprovalController(rules: rules);
    addTearDown(controller.dispose);

    final future = controller.ask(
      request('a-1', suggestedRule: rule),
    );
    expect(controller.pending, hasLength(1));
    expect(await controller.alwaysAllow('a-1'), isTrue);
    expect(await future, ApprovalDecision.allowAlways);
    expect(rules.rules.single.id, rule.id);
    expect(rules.match('bash', const {'command': 'rm -rf x'})?.id, rule.id);

    final reloaded = PermissionStore(dataDir: data);
    await reloaded.load();
    expect(reloaded.rules.single.id, rule.id);
    expect(await controller.alwaysAllow('a-1'), isFalse);
  });

  test('alwaysAllow derives a wildcard rule when none was suggested', () async {
    final controller = ApprovalController(rules: rules);
    addTearDown(controller.dispose);

    final future = controller.ask(request('a-1', tool: 'input'));
    expect(await controller.alwaysAllow('a-1'), isTrue);
    expect(await future, ApprovalDecision.allowAlways);

    final saved = rules.rules.single;
    expect(saved.tool, 'input');
    expect(saved.scope, '*');
    expect(saved.id, isNotEmpty);
    expect(rules.match('input', const {'x': 1})?.id, saved.id);
  });

  test('cancel helpers deny their matching requests and return whether any', () async {
    final resolved = <String>[];
    final controller = ApprovalController(
      rules: rules,
      onResolved: resolved.add,
    );
    addTearDown(controller.dispose);

    final f1 = controller.ask(request('a-1', origin: 'task:t-1'));
    final f2 = controller.ask(request('a-2', origin: 'task:t-2'));
    final f3 = controller.ask(request('a-3', origin: 'chat'));
    final f4 = controller.ask(request('a-4', origin: 'proactive'));

    expect(controller.cancelIds(['a-2', 'missing']), isTrue);
    expect(controller.cancelIds(['missing']), isFalse);
    expect(await f2, ApprovalDecision.deny);
    expect(controller.cancelForTask('t-1'), isTrue);
    expect(await f1, ApprovalDecision.deny);
    expect(controller.cancelForTask('t-9'), isFalse);
    expect(controller.cancelOrigin('chat'), isTrue);
    expect(await f3, ApprovalDecision.deny);
    expect(controller.cancelWhere((r) => r.origin == 'proactive'), isTrue);
    expect(await f4, ApprovalDecision.deny);
    expect(controller.pending, isEmpty);
    expect(resolved, ['a-2', 'a-1', 'a-3', 'a-4']);
  });

  test('clear denies everything still waiting', () async {
    final controller = ApprovalController(rules: rules);
    addTearDown(controller.dispose);

    final first = controller.ask(request('a-1'));
    final second = controller.ask(request('a-2', origin: 'task:t-2'));
    controller.clear();
    expect(controller.pending, isEmpty);
    expect(await first, ApprovalDecision.deny);
    expect(await second, ApprovalDecision.deny);
  });

  test('dispose denies all waiting requests and after dispose asks deny', () async {
    final controller = ApprovalController(rules: rules);
    final first = controller.ask(request('a-1'));
    final second = controller.ask(request('a-2', origin: 'task:t-2'));
    controller.dispose();

    expect(await first, ApprovalDecision.deny);
    expect(await second, ApprovalDecision.deny);
    expect(await controller.ask(request('a-3')), ApprovalDecision.deny);
    // Disposing twice is harmless.
    controller.dispose();
  });

  testWidgets('ask waits indefinitely without a timeout timer', (tester) async {
    final controller = ApprovalController(rules: rules);
    addTearDown(controller.dispose);

    final future = controller.ask(request('a-1'));
    var settled = false;
    future.then((_) => settled = true);

    await tester.pump(const Duration(days: 30));
    expect(settled, isFalse);
    expect(controller.pending, hasLength(1));

    expect(controller.allow('a-1'), isTrue);
    await tester.pump();
    expect(settled, isTrue);
    expect(await future, ApprovalDecision.allow);
  });
}
