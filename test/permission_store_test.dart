import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pocketassistant/approvals/approval_types.dart';
import 'package:pocketassistant/approvals/permission_store.dart';

void main() {
  late Directory data;

  setUp(() => data = Directory.systemTemp.createTempSync('permission-store-'));
  tearDown(() => data.deleteSync(recursive: true));

  ApprovalRule rule(String id, String tool, String scope) =>
      ApprovalRule(id: id, tool: tool, scope: scope, label: 'Allow $tool');

  test('loads an empty store when the file is missing', () async {
    final store = PermissionStore(dataDir: data);
    await store.load();
    expect(store.rules, isEmpty);
    expect(store.match('read', const {}), isNull);
  });

  test('add persists, matches and notifies listeners', () async {
    final store = PermissionStore(dataDir: data);
    var notified = 0;
    store.addListener(() => notified++);

    final first = rule('r-1', 'write', 'path:/workspace/a.txt');
    await store.add(first);

    expect(store.rules, [first]);
    expect(notified, 1);
    expect(store.match('write', const {'path': '/workspace/a.txt'})?.id, 'r-1');
    expect(store.match('write', const {'file_path': '/workspace/a.txt'})?.id, 'r-1');
    expect(store.match('write', const {'path': '/workspace/b.txt'}), isNull);
    expect(store.match('edit', const {'path': '/workspace/a.txt'}), isNull);

    final file = File('${data.path}/permissions.json');
    expect(file.existsSync(), isTrue);
    final reloaded = PermissionStore(dataDir: data);
    await reloaded.load();
    expect(reloaded.rules.single.id, 'r-1');
    expect(reloaded.rules.single.label, 'Allow write');
    expect(reloaded.match('write', const {'path': '/workspace/a.txt'})?.id, 'r-1');
  });

  test('matches wildcard, command and first rule order', () async {
    final store = PermissionStore(dataDir: data);
    await store.add(rule('r-any', 'bash', '*'));
    await store.add(rule('r-rm', 'bash', 'command:rm -rf build'));
    await store.add(rule('r-read', 'read', ''));

    expect(store.match('bash', const {'command': 'ls'})?.id, 'r-any');
    expect(store.match('bash', const {'command': 'rm -rf build'})?.id, 'r-any');
    expect(store.match('read', const {'path': 'a'})?.id, 'r-read');
    expect(store.match('other', const {}), isNull);
  });

  test('add replaces a rule with the same tool and scope', () async {
    final store = PermissionStore(dataDir: data);
    await store.add(rule('r-old', 'bash', 'command:ls'));
    await store.add(rule('r-other', 'bash', 'command:cat'));
    await store.add(rule('r-new', 'bash', 'command:ls'));

    expect(store.rules, hasLength(2));
    final byId = {for (final r in store.rules) r.id: r};
    expect(byId.containsKey('r-old'), isFalse);
    expect(byId['r-new'], isNotNull);
    expect(store.match('bash', const {'command': 'ls'})?.id, 'r-new');
  });

  test('remove persists and notifies only when something changed', () async {
    final store = PermissionStore(dataDir: data);
    await store.add(rule('r-1', 'write', '*'));
    await store.add(rule('r-2', 'bash', '*'));
    var notified = 0;
    store.addListener(() => notified++);

    await store.remove('r-1');
    expect(notified, 1);
    expect(store.rules.map((r) => r.id), ['r-2']);

    await store.remove('missing');
    expect(notified, 1);

    final reloaded = PermissionStore(dataDir: data);
    await reloaded.load();
    expect(reloaded.rules.map((r) => r.id), ['r-2']);
  });

  test('a malformed file is ignored and bad entries are skipped', () async {
    final file = File('${data.path}/permissions.json');

    file.writeAsStringSync('not json');
    final broken = PermissionStore(dataDir: data);
    await broken.load();
    expect(broken.rules, isEmpty);

    file.writeAsStringSync(jsonEncode({'rules': []}));
    final notList = PermissionStore(dataDir: data);
    await notList.load();
    expect(notList.rules, isEmpty);

    file.writeAsStringSync(
      jsonEncode([
        {'id': 'ok', 'tool': 'read', 'scope': '*', 'label': 'Allow read'},
        {'id': '', 'tool': 'read', 'scope': '*', 'label': 'bad'},
        {'id': 'bad', 'tool': 3},
        'nope',
      ]),
    );
    final mixed = PermissionStore(dataDir: data);
    await mixed.load();
    expect(mixed.rules.map((r) => r.id), ['ok']);
  });

  test('rule json round-trip and suggestions', () {
    final write = ApprovalRule.suggest('write', const {'path': '/tmp/a'})!;
    expect(write.tool, 'write');
    expect(write.scope, 'path:/tmp/a');
    expect(write.matches('write', const {'path': '/tmp/a'}), isTrue);
    expect(write.matches('write', const {'path': '/tmp/b'}), isFalse);

    final bash = ApprovalRule.suggest('bash', const {'command': 'rm -rf x'})!;
    expect(bash.tool, 'bash');
    expect(bash.scope, 'command:rm -rf x');
    expect(bash.matches('bash', const {'command': 'rm -rf x'}), isTrue);

    final wildcard = ApprovalRule.suggest('input', const {})!;
    expect(wildcard.scope, '*');
    expect(wildcard.matches('input', const {'x': 1}), isTrue);

    final restored = ApprovalRule.fromJson(write.toJson())!;
    expect(restored.id, write.id);
    expect(restored.tool, write.tool);
    expect(restored.scope, write.scope);
    expect(restored.label, write.label);
    expect(ApprovalRule.fromJson(const {'id': 'only'}), isNull);
    expect(ApprovalRule.suggest('', const {}), isNull);
  });
}
