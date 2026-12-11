import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pocketassistant/skills/skill_store.dart';

void main() {
  late Directory data;

  setUp(() {
    data = Directory.systemTemp.createTempSync('skill-store-');
  });
  tearDown(() => data.deleteSync(recursive: true));

  test('the bundle starts with the default skills on', () async {
    final store = SkillStore(dataDir: data);
    await store.load();

    expect(store.catalog.length, greaterThanOrEqualTo(8));
    expect(store.enabledSkills.map((skill) => skill.id), containsAll([
      'morning-brief',
      'flight-finder',
      'code-review',
      'home-layout',
      'home-design',
      'home-question',
      'harness-guide',
    ]));
    expect(store.isEnabled('expense-report'), isFalse);
  });

  test('a toggle survives a reload', () async {
    final store = SkillStore(dataDir: data);
    await store.load();
    store.setEnabled('expense-report', true);
    store.setEnabled('morning-brief', false);

    final reloaded = SkillStore(dataDir: data);
    await reloaded.load();
    expect(reloaded.isEnabled('expense-report'), isTrue);
    expect(reloaded.isEnabled('morning-brief'), isFalse);
  });

  test('built-in design skills are always on and cannot be switched off', () async {
    final store = SkillStore(dataDir: data);
    await store.load();

    expect(store.isEnabled('home-layout'), isTrue);
    expect(store.isEnabled('home-design'), isTrue);
    expect(store.isEnabled('home-question'), isTrue);
    expect(store.isEnabled('harness-guide'), isTrue);

    store.setEnabled('home-design', false);
    expect(store.isEnabled('home-design'), isTrue);

    final reloaded = SkillStore(dataDir: data);
    await reloaded.load();
    expect(reloaded.isEnabled('home-design'), isTrue);
  });

  test('an older skills file still gets the built-in design skills', () async {
    File('${data.path}/skills.json').writeAsStringSync(jsonEncode({
      'enabled': ['morning-brief'],
      'custom': [],
    }));

    final store = SkillStore(dataDir: data);
    await store.load();
    expect(store.isEnabled('home-layout'), isTrue);
    expect(store.isEnabled('home-design'), isTrue);
  });

  test('a custom skill becomes enabled and writes valid frontmatter', () async {
    final store = SkillStore(dataDir: data);
    await store.load();
    final skill = store.addCustom(
      name: 'trip-planner',
      description: 'Plans a trip and compares routes. Use when the user asks to plan travel.',
      body: '# Trip planner\n\nCompare two routes.',
    );

    expect(skill, isNotNull);
    expect(skill!.name, 'Trip Planner');
    expect(store.isEnabled('trip-planner'), isTrue);
    expect(skill.markdown, contains('name: trip-planner'));
    expect(skill.markdown, contains('description: Plans a trip'));
    expect(skill.markdown, contains('# Trip planner'));

    final reloaded = SkillStore(dataDir: data);
    await reloaded.load();
    expect(reloaded.catalog.any((entry) => entry.id == 'trip-planner'), isTrue);
  });

  test('invalid names and descriptions are rejected', () async {
    final store = SkillStore(dataDir: data);
    await store.load();

    expect(SkillStore.validateName('Trip Planner'), isNotNull);
    expect(store.addCustom(name: 'Trip Planner', description: 'x', body: 'y'), isNull);
    expect(store.addCustom(name: 'valid-name', description: '', body: 'y'), isNull);
    expect(SkillStore.isValidDescription('x' * 1025), isFalse);
  });

  test('removing a custom skill also disables it', () async {
    final store = SkillStore(dataDir: data);
    await store.load();
    store.addCustom(name: 'trip-planner', description: 'Use for travel.', body: '# Do it');
    store.removeCustom('trip-planner');

    expect(store.catalog.any((skill) => skill.id == 'trip-planner'), isFalse);
    expect(store.isEnabled('trip-planner'), isFalse);
  });
}
