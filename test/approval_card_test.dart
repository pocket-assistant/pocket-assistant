import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocketassistant/approvals/approval_controller.dart';
import 'package:pocketassistant/approvals/approval_types.dart';
import 'package:pocketassistant/approvals/permission_store.dart';
import 'package:pocketassistant/theme/tokens.dart';
import 'package:pocketassistant/widgets/approval_card.dart';

void main() {
  late Directory data;
  late PermissionStore rules;

  setUp(() async {
    data = Directory.systemTemp.createTempSync('approval-card-');
    rules = PermissionStore(dataDir: data);
    await rules.load();
  });

  tearDown(() {
    rules.dispose();
    data.deleteSync(recursive: true);
  });

  testWidgets('shows the queue, allows one, and remembers the last', (
    tester,
  ) async {
    final controller = ApprovalController(rules: rules);
    addTearDown(controller.dispose);

    final first = controller.ask(
      ApprovalRequest(
        id: 'a-1',
        origin: 'task:t-1',
        tool: 'write',
        argsPreview: '{"path":"/workspace/a.txt"}',
        scriptExcerpt: 'print("hello")\nprint("world")',
        reason: 'Writes outside workspace',
        suggestedRule: ApprovalRule.suggest('write', const {
          'path': '/workspace/a.txt',
        }),
      ),
    );
    final second = controller.ask(
      ApprovalRequest(
        id: 'a-2',
        origin: 'task:t-1',
        tool: 'bash',
        argsPreview: 'rm -rf build',
        reason: 'Deletes build output',
        suggestedRule: ApprovalRule.suggest('bash', const {
          'command': 'rm -rf build',
        }),
      ),
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(),
        home: Scaffold(body: ApprovalCard(controller: controller)),
      ),
    );
    await tester.pump();

    expect(find.byKey(const Key('approval-card')), findsOneWidget);
    expect(find.text('Approval needed'), findsOneWidget);
    expect(find.text('1 of 2 waiting'), findsOneWidget);
    expect(find.text('write'), findsOneWidget);
    expect(find.text('{"path":"/workspace/a.txt"}'), findsOneWidget);
    expect(find.textContaining('print("hello")'), findsOneWidget);
    expect(find.text('Writes outside workspace'), findsOneWidget);
    expect(find.byKey(const Key('approval-allow')), findsOneWidget);
    expect(find.byKey(const Key('approval-always')), findsOneWidget);
    expect(find.byKey(const Key('approval-deny')), findsOneWidget);

    await tester.tap(find.byKey(const Key('approval-allow')));
    await tester.pump();
    expect(await first, ApprovalDecision.allow);
    expect(find.text('bash'), findsOneWidget);
    expect(find.text('rm -rf build'), findsOneWidget);
    expect(find.text('Deletes build output'), findsOneWidget);
    expect(find.text('1 of 2 waiting'), findsNothing);

    await tester.tap(find.byKey(const Key('approval-always')));
    await tester.pumpAndSettle();
    expect(await second, ApprovalDecision.allowAlways);
    expect(find.byKey(const Key('approval-card')), findsNothing);
    expect(rules.rules, hasLength(1));
    expect(rules.rules.single.tool, 'bash');
    expect(rules.rules.single.scope, 'command:rm -rf build');
  });

  testWidgets('shows Deny, Allow and Always allow, and Deny resolves deny', (
    tester,
  ) async {
    final resolved = <String>[];
    final controller = ApprovalController(
      rules: rules,
      onResolved: resolved.add,
    );
    addTearDown(controller.dispose);
    final future = controller.ask(
      ApprovalRequest(
        id: 'a-deny',
        origin: 'task:t-1',
        tool: 'bash',
        argsPreview: 'rm -rf build',
        reason: 'Deletes build output',
      ),
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(),
        home: Scaffold(body: ApprovalCard(controller: controller)),
      ),
    );
    await tester.pump();

    expect(find.byKey(const Key('approval-deny')), findsOneWidget);
    expect(find.text('Deny'), findsOneWidget);
    expect(find.byKey(const Key('approval-allow')), findsOneWidget);
    expect(find.text('Allow'), findsOneWidget);
    expect(find.byKey(const Key('approval-always')), findsOneWidget);
    expect(find.text('Always allow'), findsOneWidget);

    await tester.tap(find.byKey(const Key('approval-deny')));
    await tester.pump();
    expect(await future, ApprovalDecision.deny);
    expect(resolved, ['a-deny']);
    expect(find.byKey(const Key('approval-card')), findsNothing);
  });

  testWidgets('denying one of two queued requests shows the next', (
    tester,
  ) async {
    final resolved = <String>[];
    final controller = ApprovalController(
      rules: rules,
      onResolved: resolved.add,
    );
    addTearDown(controller.dispose);
    final first = controller.ask(
      ApprovalRequest(
        id: 'a-1',
        origin: 'task:t-1',
        tool: 'write',
        argsPreview: '{"path":"/workspace/a.txt"}',
      ),
    );
    final second = controller.ask(
      ApprovalRequest(
        id: 'a-2',
        origin: 'task:t-1',
        tool: 'bash',
        argsPreview: 'rm -rf build',
      ),
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(),
        home: Scaffold(body: ApprovalCard(controller: controller)),
      ),
    );
    await tester.pump();

    expect(find.text('1 of 2 waiting'), findsOneWidget);
    await tester.tap(find.byKey(const Key('approval-deny')));
    await tester.pump();
    expect(await first, ApprovalDecision.deny);
    expect(resolved, ['a-1']);
    expect(find.byKey(const Key('approval-card')), findsOneWidget);
    expect(find.text('bash'), findsOneWidget);
    expect(find.text('rm -rf build'), findsOneWidget);
    expect(find.text('1 of 2 waiting'), findsNothing);

    controller.allow('a-2');
    expect(await second, ApprovalDecision.allow);
  });

  testWidgets('fits a narrow width without overflowing', (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final controller = ApprovalController(rules: rules);
    addTearDown(controller.dispose);
    final future = controller.ask(
      ApprovalRequest(
        id: 'a-long',
        origin: 'task:t-1',
        tool: 'bash',
        argsPreview: 'a very long command line that should wrap or clip',
        scriptExcerpt: 'line one\nline two\nline three\nline four',
        reason: 'A long reviewer reason that still has to fit the card width',
      ),
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(),
        home: Scaffold(body: ApprovalCard(controller: controller)),
      ),
    );
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(find.byKey(const Key('approval-card')), findsOneWidget);
    expect(find.byKey(const Key('approval-deny')), findsOneWidget);
    expect(find.byKey(const Key('approval-allow')), findsOneWidget);
    expect(find.byKey(const Key('approval-always')), findsOneWidget);
    controller.allow('a-long');
    expect(await future, ApprovalDecision.allow);
  });
}
