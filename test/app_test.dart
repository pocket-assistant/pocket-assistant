import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pocketassistant/settings/app_settings.dart';
import 'package:pocketassistant/app.dart';

void main() {
  testWidgets('the shell shows three tabs and starts on Home', (tester) async {
    await tester.pumpWidget(PocketAssistantApp(settingsOverride: AppSettings(dataDir: Directory.systemTemp)));
    await tester.pumpAndSettle();

    expect(find.text('Home'), findsOneWidget);
    expect(find.text('Chat'), findsOneWidget);
    expect(find.text('Tasks'), findsOneWidget);
    expect(find.text('Chief'), findsOneWidget);
  });

  testWidgets('the agent-built surface renders and the empty state explains it', (tester) async {
    await tester.pumpWidget(PocketAssistantApp(settingsOverride: AppSettings(dataDir: Directory.systemTemp)));
    await tester.pumpAndSettle();

    expect(find.text('Good morning, Riley'), findsOneWidget);
    expect(find.text('Nothing needs you'), findsOneWidget);
  });

  testWidgets('switching tabs shows the chat and tasks empty states', (tester) async {
    await tester.pumpWidget(PocketAssistantApp(settingsOverride: AppSettings(dataDir: Directory.systemTemp)));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Chat'));
    await tester.pumpAndSettle();
    expect(find.text('Nothing said yet'), findsOneWidget);

    await tester.tap(find.text('Tasks'));
    await tester.pumpAndSettle();
    expect(find.text('No tasks yet'), findsOneWidget);
  });
}
