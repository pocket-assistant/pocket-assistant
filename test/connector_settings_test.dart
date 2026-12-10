import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pocketassistant/connectors/connector_settings.dart';
import 'package:pocketassistant/connectors/nango_client.dart';

class _MemorySecrets implements SecretStore {
  String? value;

  @override
  Future<String?> read(String key) async => value;

  @override
  Future<void> write(String key, String value) async => this.value = value;

  @override
  Future<void> delete(String key) async => value = null;
}

void main() {
  late Directory data;

  setUp(() async {
    data = await Directory.systemTemp.createTemp('connector-settings');
  });
  tearDown(() => data.deleteSync(recursive: true));

  test('refuses plain http to a non-loopback host before sending the key', () async {
    var validated = false;
    final settings = ConnectorSettings(
      dataDir: data,
      secrets: _MemorySecrets(),
      validator: (url, key) async => validated = true,
    );
    await settings.load();

    await expectLater(
      settings.saveKey(key: 'nango-key', url: 'http://example.com'),
      throwsA(isA<NangoException>()),
    );
    expect(validated, isFalse);
    expect(settings.hasKey, isFalse);
  });

  test('the git/gh opt-in survives a reload', () async {
    final settings = ConnectorSettings(
      dataDir: data,
      secrets: _MemorySecrets(),
      validator: (url, key) async {},
    );
    await settings.load();
    expect(settings.gitAccess, isFalse);
    settings.setGitAccess(true);

    final reloaded = ConnectorSettings(dataDir: data, secrets: _MemorySecrets());
    await reloaded.load();
    expect(reloaded.gitAccess, isTrue);
  });

  test('accepts https and loopback http, and rejects credentials in the URL', () async {
    final calls = <String>[];
    final settings = ConnectorSettings(
      dataDir: data,
      secrets: _MemorySecrets(),
      validator: (url, key) async => calls.add(url),
    );
    await settings.load();

    await settings.saveKey(key: 'k1', url: 'https://nango.example.com');
    await settings.saveKey(key: 'k2', url: 'http://127.0.0.1:8000');
    expect(calls, ['https://nango.example.com', 'http://127.0.0.1:8000']);

    await expectLater(
      settings.saveKey(key: 'k3', url: 'https://user:pass@example.com'),
      throwsA(isA<NangoException>()),
    );
    expect(calls, hasLength(2));
  });
}
