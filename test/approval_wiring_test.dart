import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocketassistant/agent/fake_harness.dart';
import 'package:pocketassistant/app.dart';
import 'package:pocketassistant/approvals/approval_controller.dart';
import 'package:pocketassistant/approvals/approval_types.dart';
import 'package:pocketassistant/approvals/permission_store.dart';
import 'package:pocketassistant/screens/chat_screen.dart';
import 'package:pocketassistant/screens/settings_screen.dart';
import 'package:pocketassistant/settings/app_settings.dart';
import 'package:pocketassistant/theme/tokens.dart';
import 'package:pocketassistant/widgets/app_drawer.dart';

/// The shell starts real background work, so pumpAndSettle would wait on a run
/// a widget test cannot finish. Pump a fixed span of frames instead, and take
/// the tree down before the test ends so no timer outlives it.
Future<void> settleShell(WidgetTester tester) async {
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 300));
  });
  await tester.pump();
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

ApprovalRequest _request(String id) => ApprovalRequest(
  id: id,
  origin: 'task:t-1',
  tool: 'bash',
  argsPreview: 'rm -rf build',
  suggestedRule: ApprovalRule.suggest('bash', const {
    'command': 'rm -rf build',
  }),
);

void main() {
  testWidgets(
    'Chat shows the approval card above the composer and Allow resolves it',
    (tester) async {
      final data = Directory.systemTemp.createTempSync('approval-wiring-chat-');
      final rules = PermissionStore(dataDir: data);
      await rules.load();
      final approvals = ApprovalController(rules: rules);
      addTearDown(() {
        approvals.dispose();
        rules.dispose();
        data.deleteSync(recursive: true);
      });

      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(),
          home: Scaffold(
            body: ChatScreen(
              settings: AppSettings(dataDir: data),
              harness: FakeHarness(),
              approvals: approvals,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final decision = approvals.ask(_request('a-1'));
      await tester.pump();

      final card = find.byKey(const Key('approval-card'));
      expect(card, findsOneWidget);
      expect(find.text('Approval needed'), findsOneWidget);
      expect(
        tester.getTopLeft(card).dy,
        lessThan(tester.getTopLeft(find.byType(TextField)).dy),
      );

      await tester.tap(find.byKey(const Key('approval-allow')));
      await tester.pump();
      expect(await decision, ApprovalDecision.allow);
      expect(card, findsNothing);
    },
  );

  testWidgets(
    'Settings opens Permissions, shows the rule and updates the count',
    (tester) async {
      final data = Directory.systemTemp.createTempSync(
        'approval-wiring-settings-',
      );
      final rules = PermissionStore(dataDir: data);
      await rules.load();
      addTearDown(() {
        rules.dispose();
        data.deleteSync(recursive: true);
      });
      const rule = ApprovalRule(
        id: 'r-1',
        tool: 'write',
        scope: 'path:/workspace/a.txt',
        label: 'Allow write to /workspace/a.txt',
      );
      await rules.add(rule);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(),
          home: SettingsScreen(
            settings: AppSettings(dataDir: data),
            permissions: rules,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('1 remembered'), findsOneWidget);
      await tester.tap(find.text('Permissions'));
      await tester.pumpAndSettle();

      expect(find.text(rule.label), findsOneWidget);
      await tester.tap(find.byKey(const Key('permission-delete-r-1')));
      await tester.pumpAndSettle();
      expect(rules.rules, isEmpty);
      expect(find.text('No remembered permissions'), findsOneWidget);

      Navigator.of(tester.element(find.text('No remembered permissions')))
          .pop();
      await tester.pumpAndSettle();
      expect(find.text('none'), findsOneWidget);
    },
  );

  testWidgets('the app shell passes approvals, gate and permissions down', (
    tester,
  ) async {
    final data = Directory.systemTemp.createTempSync('approval-wiring-shell-');
    addTearDown(() => data.deleteSync(recursive: true));
    await tester.pumpWidget(
      PocketAssistantApp(settingsOverride: AppSettings(dataDir: data)),
    );
    await settleShell(tester);

    final chat = tester.widget<ChatScreen>(
      find.byType(ChatScreen, skipOffstage: false),
    );
    expect(chat.approvals, isNotNull);
    expect(chat.gate, isNotNull);

    await tester.tap(find.byTooltip('Menu'));
    await settleShell(tester);
    final drawer = tester.widget<AppDrawer>(find.byType(AppDrawer));
    expect(drawer.permissions, isNotNull);
  });
}
