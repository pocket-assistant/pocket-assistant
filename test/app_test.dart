import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocketassistant/app.dart';
import 'package:pocketassistant/app_version.dart';
import 'package:pocketassistant/screens/settings_screen.dart';
import 'package:pocketassistant/settings/app_settings.dart';
import 'package:pocketassistant/settings/model_catalog.dart';

AppSettings settings() =>
    AppSettings(dataDir: Directory.systemTemp.createTempSync('pocket-app-'));

/// The shell starts real background work, so pumpAndSettle would wait on a
/// run a widget test cannot finish. Pump a fixed span of frames instead, and
/// take the tree down before the test ends so no timer outlives it.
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

void main() {
  testWidgets('model sheet reports cached models and subsequent refresh errors', (tester) async {
    final app = settings()
      ..models = const [ModelInfo(id: 'a', name: 'Alpha'), ModelInfo(id: 'b', name: 'Beta')]
      ..modelsFetchedAt = DateTime(2025);
    await tester.pumpWidget(MaterialApp(home: SettingsScreen(settings: app)));
    await tester.pumpAndSettle();
    final valueEdge = tester.getTopRight(find.text('fetch models')).dx;
    expect(tester.getTopRight(find.text('not set').first).dx, valueEdge);
    expect(tester.getTopRight(find.text(appVersion)).dx, valueEdge);
    await tester.tap(find.text('Model'));
    await tester.pumpAndSettle();
    expect(find.text('2 models'), findsOneWidget);
    Navigator.of(tester.element(find.text('Alpha'))).pop();
    await tester.pumpAndSettle();
    app.lastFetchError = 'Refresh failed';
    await tester.tap(find.text('Model'));
    await tester.pumpAndSettle();
    expect(find.text('Refresh failed'), findsOneWidget);
    expect(find.text('Alpha'), findsOneWidget);
  });

  testWidgets('the shell shows three tabs and starts on Home', (tester) async {
    await tester.pumpWidget(PocketAssistantApp(settingsOverride: settings()));
    await settleShell(tester);

    expect(find.text('Home'), findsOneWidget);
    expect(find.text('Chat'), findsOneWidget);
    expect(find.text('Tasks'), findsOneWidget);
    expect(find.text('Chief'), findsOneWidget);
  });

  testWidgets('home no longer shows the placeholder copy', (tester) async {
    await tester.pumpWidget(PocketAssistantApp(settingsOverride: settings()));
    await settleShell(tester);

    expect(find.text('Good morning, Riley'), findsNothing);
    expect(find.text('Nothing needs you'), findsNothing);
  });

  testWidgets('the drawer still opens from the left edge', (tester) async {
    tester.view.physicalSize = const Size(384, 832);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(PocketAssistantApp(settingsOverride: settings()));
    await settleShell(tester);

    await tester.dragFrom(const Offset(2, 300), const Offset(280, 0));
    await settleShell(tester);

    expect(find.text('Memory'), findsOneWidget);
  });

  testWidgets('the hamburger opens the real drawer', (tester) async {
    await tester.pumpWidget(PocketAssistantApp(settingsOverride: settings()));
    await settleShell(tester);

    await tester.tap(find.byTooltip('Menu'));
    await settleShell(tester);

    expect(find.text('Memory'), findsOneWidget);
    expect(find.text('Skills'), findsOneWidget);
    expect(find.text('Proactivity'), findsOneWidget);
    expect(find.text('Connectors'), findsOneWidget);
    expect(find.text('Settings'), findsOneWidget);
    // Dead entries ("not built yet") are not in the drawer.
    expect(find.text('Schedules'), findsNothing);
    expect(find.text('About'), findsNothing);
  });

  testWidgets('closing the drawer does not raise the keyboard', (tester) async {
    tester.view.physicalSize = const Size(384, 832);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(PocketAssistantApp(settingsOverride: settings()));
    await settleShell(tester);

    await tester.tap(find.text('Chat'));
    await settleShell(tester);
    // The harness resolves off a real directory lookup, which the test's fake
    // clock cannot drive. Wait for the composer instead of assuming one tick;
    // a loaded suite can take longer than 100 ms.
    for (var i = 0; i < 40 && find.byType(TextField).evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
    }
    await settleShell(tester);

    await tester.tap(find.byType(TextField));
    await settleShell(tester);
    expect(tester.testTextInput.isVisible, isTrue);
    final composer = tester.widget<EditableText>(find.byType(EditableText));

    await tester.tap(find.text('Home'));
    await settleShell(tester);
    await tester.tap(find.byTooltip('Menu'));
    await settleShell(tester);
    expect(find.text('Memory'), findsOneWidget);

    // The scrim, to the right of the drawer.
    await tester.tapAt(const Offset(360, 400));
    await settleShell(tester);
    expect(find.text('Memory'), findsNothing);

    expect(tester.testTextInput.isVisible, isFalse);
    expect(composer.focusNode.hasFocus, isFalse);
  });

  testWidgets('closing the drawer leaves a dismissed keyboard hidden on Chat', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(384, 832);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(PocketAssistantApp(settingsOverride: settings()));
    await settleShell(tester);

    await tester.tap(find.text('Chat'));
    await settleShell(tester);
    for (var i = 0; i < 40 && find.byType(TextField).evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
    }
    await settleShell(tester);

    await tester.tap(find.byType(TextField));
    await settleShell(tester);
    expect(tester.testTextInput.isVisible, isTrue);
    final composer = tester.widget<EditableText>(find.byType(EditableText));

    // Back dismisses the keyboard, but the still-active Chat composer keeps focus.
    tester.testTextInput.hide();
    expect(tester.testTextInput.isVisible, isFalse);
    expect(composer.focusNode.hasFocus, isTrue);

    await tester.tap(find.byTooltip('Menu'));
    await settleShell(tester);
    expect(find.text('Memory'), findsOneWidget);

    // The scrim, to the right of the drawer.
    await tester.tapAt(const Offset(360, 400));
    await settleShell(tester);
    expect(find.text('Memory'), findsNothing);

    expect(tester.testTextInput.isVisible, isFalse);
    expect(composer.focusNode.hasFocus, isFalse);
  });

  testWidgets('chat does not overflow when the keyboard opens', (tester) async {
    tester.view.physicalSize = const Size(384, 832);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(PocketAssistantApp(settingsOverride: settings()));
    await settleShell(tester);
    final menu = tester.getCenter(find.byTooltip('Menu'));
    await tester.tap(find.text('Chat'));
    await settleShell(tester);
    expect(tester.getCenter(find.byTooltip('Menu')), menu);

    tester.view.viewInsets = const FakeViewPadding(bottom: 400);
    await settleShell(tester);
    expect(tester.getCenter(find.byTooltip('Menu')), menu);

    expect(tester.takeException(), isNull);
  });

  testWidgets('a horizontal swipe on the page or the bar moves one tab', (tester) async {
    await tester.pumpWidget(PocketAssistantApp(settingsOverride: settings()));
    await settleShell(tester);

    int? index() => tester.widget<TabStack>(find.byType(TabStack)).index;

    expect(index(), 0);
    await tester.fling(find.byType(TabStack), const Offset(-320, 0), 900);
    await settleShell(tester);
    expect(index(), 1);

    await tester.fling(find.text('Chat'), const Offset(-320, 0), 900);
    await settleShell(tester);
    expect(index(), 2);
  });

  testWidgets('switching tabs shows the chat and tasks empty states', (tester) async {
    await tester.pumpWidget(PocketAssistantApp(settingsOverride: settings()));
    await settleShell(tester);

    await tester.tap(find.text('Chat'));
    await settleShell(tester);
    expect(find.text('Nothing said yet'), findsOneWidget);

    await tester.tap(find.text('Tasks'));
    await settleShell(tester);
    expect(find.text('No tasks yet'), findsOneWidget);
  });
}
