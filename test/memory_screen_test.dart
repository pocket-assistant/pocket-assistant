import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocketassistant/memory/memory_store.dart';
import 'package:pocketassistant/screens/memory_screen.dart';
import 'package:pocketassistant/theme/tokens.dart';

void main() {
  late Directory data;
  late MemoryStore memory;

  setUp(() async {
    data = Directory.systemTemp.createTempSync('memory-screen-');
    memory = MemoryStore(dataDir: data);
    await memory.load();
  });
  tearDown(() => data.deleteSync(recursive: true));

  Widget screen() => MaterialApp(theme: buildTheme(), home: MemoryScreen(memory: memory));

  testWidgets('shows remembered facts with their source and groups', (tester) async {
    memory.add('Lives in Austin, TX');
    memory.add('Pocket Assistant — Android', kind: MemoryKind.project);

    await tester.pumpWidget(screen());
    await tester.pumpAndSettle();

    expect(find.text('ABOUT YOU · 1'), findsOneWidget);
    expect(find.text('PROJECTS · 1'), findsOneWidget);
    expect(find.text('Lives in Austin, TX'), findsOneWidget);
    expect(find.textContaining('from Settings'), findsWidgets);
  });

  testWidgets('search filters the list and the toggle persists', (tester) async {
    memory.add('Lives in Austin, TX');
    memory.add('Prefers aisle seats');

    await tester.pumpWidget(screen());
    await tester.pumpAndSettle();

    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();
    expect(memory.rememberAcrossChats, isFalse);

    await tester.enterText(find.byType(TextField), 'aisle');
    await tester.pump();
    expect(find.text('Prefers aisle seats'), findsOneWidget);
    expect(find.text('Lives in Austin, TX'), findsNothing);
  });

  testWidgets('editing a row updates it and forgetting everything asks first', (tester) async {
    memory.add('Lives in Austin, TX');

    await tester.pumpWidget(screen());
    await tester.pumpAndSettle();

    await tester.tap(find.text('Lives in Austin, TX'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, 'Lives in Denver, CO');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(memory.entries.single.text, 'Lives in Denver, CO');

    await tester.tap(find.text('Forget everything'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Forget'));
    await tester.pumpAndSettle();

    expect(memory.entries, isEmpty);
    expect(find.text('Nothing remembered yet.'), findsOneWidget);
  });
}
