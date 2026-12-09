import 'dart:io';

import 'package:flutter/material.dart';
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

  testWidgets('the hamburger opens the real drawer', (tester) async {
    await tester.pumpWidget(PocketAssistantApp(settingsOverride: settings()));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Menu'));
    await tester.pumpAndSettle();

    expect(find.text('Memory'), findsOneWidget);
    expect(find.text('Skills'), findsOneWidget);
    expect(find.text('Schedules'), findsOneWidget);
    expect(find.text('Connectors'), findsOneWidget);
    expect(find.text('Settings'), findsOneWidget);
    expect(find.text('About'), findsOneWidget);
  });

  testWidgets('chat does not overflow when the keyboard opens', (tester) async {
    tester.view.physicalSize = const Size(384, 832);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(PocketAssistantApp(settingsOverride: settings()));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Chat'));
    await tester.pumpAndSettle();

    tester.view.viewInsets = const FakeViewPadding(bottom: 400);
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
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
