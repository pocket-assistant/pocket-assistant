import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pocketassistant/memory/memory_store.dart';

void main() {
  late Directory data;

  setUp(() {
    data = Directory.systemTemp.createTempSync('memory-store-');
  });
  tearDown(() => data.deleteSync(recursive: true));

  test('adds, persists and groups facts for the prompt', () async {
    final store = MemoryStore(dataDir: data);
    await store.load();
    store.add('Lives in Austin, TX', kind: MemoryKind.about);
    store.add('Pocket Assistant — Android, Flutter', kind: MemoryKind.project);

    final reloaded = MemoryStore(dataDir: data);
    await reloaded.load();

    expect(reloaded.entries, hasLength(2));
    final prompt = reloaded.promptMarkdown()!;
    expect(prompt, contains('## About the user'));
    expect(prompt, contains('- Lives in Austin, TX'));
    expect(prompt, contains('## Projects'));
    expect(prompt, contains('tools.remember'));
  });

  test('turning memory off keeps the entries but stops injecting them', () async {
    final store = MemoryStore(dataDir: data);
    await store.load();
    store.add('Lives in Austin, TX');
    store.setRememberAcrossChats(false);

    expect(store.promptMarkdown(), isNull);
    expect(store.entries, hasLength(1));

    final reloaded = MemoryStore(dataDir: data);
    await reloaded.load();
    expect(reloaded.rememberAcrossChats, isFalse);
    expect(reloaded.entries, hasLength(1));
  });

  test('the same fact is not stored twice', () async {
    final store = MemoryStore(dataDir: data);
    await store.load();
    expect(store.add('Lives in Austin, TX'), isNotNull);
    expect(store.add('  lives in austin, tx '), isNull);
    expect(store.entries, hasLength(1));
  });

  test('drains the extension inbox and skips malformed lines', () async {
    final store = MemoryStore(dataDir: data);
    await store.load();
    final inbox = File('${data.path}/workspace/.pocket/memory-inbox.jsonl');
    inbox.parent.createSync(recursive: true);
    inbox.writeAsStringSync([
      jsonEncode({'text': 'Prefers aisle seats', 'category': 'about', 'at': '2026-12-09T10:00:00Z'}),
      'not json',
      jsonEncode({'text': 'Pocket Assistant', 'category': 'project'}),
      jsonEncode({'text': '   '}),
    ].join('\n'));

    expect(await store.drainInbox(), 2);
    expect(store.entries, hasLength(2));
    expect(store.entries.first.source, MemorySource.chat);
    expect(store.entries.last.kind, MemoryKind.project);
    expect(inbox.existsSync(), isFalse);
  });

  test('forget everything clears the list and the prompt', () async {
    final store = MemoryStore(dataDir: data);
    await store.load();
    store.add('Lives in Austin, TX');
    store.forgetEverything();

    expect(store.entries, isEmpty);
    expect(store.promptMarkdown(), isNull);
  });

  test('a corrupt file loads as empty instead of failing', () async {
    File('${data.path}/memory.json').writeAsStringSync('not json');
    final store = MemoryStore(dataDir: data);
    await store.load();
    expect(store.entries, isEmpty);
    expect(store.rememberAcrossChats, isTrue);
  });
}
