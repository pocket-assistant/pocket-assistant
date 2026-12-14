import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocketassistant/approvals/approval_types.dart';
import 'package:pocketassistant/approvals/permission_store.dart';
import 'package:pocketassistant/screens/permissions_screen.dart';
import 'package:pocketassistant/theme/tokens.dart';

void main() {
  late Directory data;
  late PermissionStore rules;

  setUp(() async {
    data = Directory.systemTemp.createTempSync('permissions-screen-');
    rules = PermissionStore(dataDir: data);
    await rules.load();
  });

  tearDown(() {
    rules.dispose();
    data.deleteSync(recursive: true);
  });

  testWidgets('lists remembered rules and revokes them until empty', (
    tester,
  ) async {
    const first = ApprovalRule(
      id: 'r-1',
      tool: 'write',
      scope: 'path:/workspace/a.txt',
      label: 'Allow write to /workspace/a.txt',
    );
    const second = ApprovalRule(
      id: 'r-2',
      tool: 'bash',
      scope: 'command:rm -rf build',
      label: 'Allow bash: rm -rf build',
    );
    await rules.add(first);
    await rules.add(second);

    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(),
        home: PermissionsScreen(rules: rules),
      ),
    );
    await tester.pump();

    expect(find.text('Permissions'), findsOneWidget);
    expect(find.text(first.label), findsOneWidget);
    expect(find.text('write · path:/workspace/a.txt'), findsOneWidget);
    expect(find.text(second.label), findsOneWidget);
    expect(find.text('bash · command:rm -rf build'), findsOneWidget);

    await tester.tap(find.byKey(const Key('permission-delete-r-1')));
    await tester.pumpAndSettle();
    expect(rules.rules.map((rule) => rule.id), ['r-2']);
    expect(find.text(first.label), findsNothing);
    expect(find.text(second.label), findsOneWidget);

    await tester.tap(find.byKey(const Key('permission-delete-r-2')));
    await tester.pumpAndSettle();
    expect(rules.rules, isEmpty);
    expect(find.text('No remembered permissions'), findsOneWidget);
  });
}
