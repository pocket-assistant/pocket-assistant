import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pocketassistant/settings/app_settings.dart';
import 'package:pocketassistant/app.dart';

AppSettings settings() =>
    AppSettings(dataDir: Directory.systemTemp.createTempSync('pocket-app-'));

void main() {
  testWidgets('the shell shows three tabs and starts on Home', (tester) async {
    await tester.pumpWidget(PocketAssistantApp(settingsOverride: settings()));
    await tester.pumpAndSettle();

    expect(find.text('Home'), findsOneWidget);
    expect(find.text('Chat'), findsOneWidget);
    expect(find.text('Tasks'), findsOneWidget);
    expect(find.text('Chief'), findsOneWidget);
  });

  testWidgets('home no longer shows the placeholder copy', (tester) async {
    await tester.pumpWidget(PocketAssistantApp(settingsOverride: settings()));
    await tester.pumpAndSettle();

    expect(find.text('Good morning, Riley'), findsNothing);
    expect(find.text('Nothing needs you'), findsNothing);
  });

  testWidgets('switching tabs shows the chat and tasks empty states', (tester) async {
    await tester.pumpWidget(PocketAssistantApp(settingsOverride: settings()));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Chat'));
    await tester.pumpAndSettle();
    expect(find.text('Nothing said yet'), findsOneWidget);

    await tester.tap(find.text('Tasks'));
    await tester.pumpAndSettle();
    expect(find.text('No tasks yet'), findsOneWidget);
  });
}
