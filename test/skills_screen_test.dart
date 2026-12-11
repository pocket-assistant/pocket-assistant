import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocketassistant/screens/skills_screen.dart';
import 'package:pocketassistant/skills/skill_store.dart';
import 'package:pocketassistant/theme/tokens.dart';

void main() {
  late Directory data;
  late SkillStore skills;

  setUp(() async {
    data = Directory.systemTemp.createTempSync('skills-screen-');
    skills = SkillStore(dataDir: data);
    await skills.load();
  });
  tearDown(() => data.deleteSync(recursive: true));

  Widget screen() => MaterialApp(theme: buildTheme(), home: SkillsScreen(skills: skills));

  testWidgets('shows the on and off sections and toggles a skill', (tester) async {
    tester.view.physicalSize = const Size(420, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(screen());
    await tester.pumpAndSettle();

    expect(find.text('BUILT IN · 3'), findsOneWidget);
    expect(find.text('ON · 3'), findsOneWidget);
    expect(find.text('OFF · 5'), findsOneWidget);
    expect(find.text('Morning brief'), findsOneWidget);
    expect(find.text('Expense report'), findsOneWidget);

    await tester.tap(find.byType(Switch).first);
    await tester.pumpAndSettle();
    expect(skills.isEnabled('morning-brief'), isFalse);
    expect(find.text('ON · 2'), findsOneWidget);
    expect(find.text('OFF · 6'), findsOneWidget);
  });

  testWidgets('creates a custom skill from the plus button', (tester) async {
    await tester.pumpWidget(screen());
    await tester.pumpAndSettle();

    await tester.tap(find.byIcon(Icons.add));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).at(0), 'trip-planner');
    await tester.enterText(find.byType(TextField).at(1), 'Plans a trip. Use for travel.');
    await tester.enterText(find.byType(TextField).at(2), '# Compare two routes.');
    await tester.tap(find.text('Add'));
    await tester.pumpAndSettle();

    expect(skills.catalog.any((skill) => skill.id == 'trip-planner'), isTrue);
    expect(find.text('Trip Planner'), findsOneWidget);
  });

  testWidgets('browse opens the full catalogue', (tester) async {
    await tester.pumpWidget(screen());
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(find.text('Browse skills'), 300);
    await tester.tap(find.text('Browse skills'));
    await tester.pumpAndSettle();

    expect(find.byType(BrowseSkillsScreen), findsOneWidget);
    expect(find.text('ALL · ${skills.catalog.length}'), findsOneWidget);
  });
}
