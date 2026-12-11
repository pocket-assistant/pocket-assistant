import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pocketassistant/connectors/agent_mcp.dart';
import 'package:pocketassistant/connectors/connector_settings.dart';
import 'package:pocketassistant/connectors/nango_client.dart';
import 'package:pocketassistant/runtime/runtime_layout.dart';

/// A Nango that already has one GitHub connection.
class _FakeApi implements NangoApi {
  @override
  Future<void> validateKey() async {}

  @override
  Future<List<NangoConnection>> connections({int limit = 200}) async => const [
        NangoConnection(id: 'gh-1', providerConfigKey: 'github'),
        NangoConnection(id: 'gh-2', providerConfigKey: 'github'),
        NangoConnection(id: 'sl-1', providerConfigKey: 'slack'),
      ];

  @override
  Future<List<String>> integrationTools(String integrationKey, {int limit = 100}) async =>
      integrationKey == 'github' ? ['list_issues', 'create_issue', 'list_prs'] : ['send_message'];

  @override
  Future<String> connectionToken(String integration, String connectionId, {bool forceRefresh = false}) async =>
      'token-$connectionId';

  @override
  Future<NangoAgentSession> createAgentSession({
    required String integration,
    required String connectionId,
    List<String> pinnedTools = const [],
  }) async =>
      NangoAgentSession(
        sessionToken: 'tok-$integration',
        mcpUrl: 'https://api.nango.dev/session/$integration/mcp',
        expiresAt: DateTime.now().add(const Duration(minutes: 10)),
      );

  @override
  Future<List<NangoCatalogProvider>> catalog({String? search, int limit = 50, int page = 0}) async => const [];

  @override
  Future<void> ensureIntegration(String provider, {bool nangoManaged = false}) async {}

  @override
  Future<NangoConnectSession> createConnectSession({
    required String endUserId,
    Map<String, String> tags = const {},
    List<String>? allowedIntegrations,
  }) async => NangoConnectSession(expiresAt: DateTime.now());

  @override
  void close() {}
}

/// One GitHub connection whose session expiry can be moved between writes.
class _ExpiringApi extends _FakeApi {
  DateTime expiry = DateTime.now().add(const Duration(minutes: 1));

  @override
  Future<List<NangoConnection>> connections({int limit = 200}) async =>
      const [NangoConnection(id: 'gh-1', providerConfigKey: 'github')];

  @override
  Future<NangoAgentSession> createAgentSession({
    required String integration,
    required String connectionId,
    List<String> pinnedTools = const [],
  }) async => NangoAgentSession(
        sessionToken: 't',
        mcpUrl: 'u',
        expiresAt: expiry,
      );
}

/// The Keystore has no plugin under flutter_test; the key has to come from somewhere.
class _MemSecrets implements SecretStore {
  _MemSecrets(this.value);
  final String value;
  @override
  Future<String?> read(String key) async => value;
  @override
  Future<void> write(String key, String value) async {}
  @override
  Future<void> delete(String key) async {}
}

void main() {
  late Directory data;
  late RuntimeLayout layout;

  setUp(() async {
    data = await Directory.systemTemp.createTemp('agent-mcp');
    Directory('${data.path}/rootfs').createSync(recursive: true);
    layout = RuntimeLayout(dataDir: data, nativeLibraryDir: '/libs');
  });
  tearDown(() => data.deleteSync(recursive: true));

  test('one server per integration, named after it, with its tools pinned', () async {
    final settings = ConnectorSettings(
      dataDir: data,
      secrets: _MemSecrets('nango-key'),
      clientFactory: (baseUrl, apiKey) => _FakeApi(),
    );
    await settings.load();

    final written = await AgentMcp(
      settings: settings,
      layout: layout,
      probe: (_, _) async => true,
    ).write();
    expect(written, 3);

    final config = jsonDecode(File('${data.path}/rootfs/root/.pi/agent/mcp.json').readAsStringSync()) as Map;
    final servers = config['mcpServers'] as Map;
    expect(servers.keys, containsAll(['github', 'github-2', 'slack']));
    expect((servers['github'] as Map)['url'], contains('github'));
    expect(((servers['github'] as Map)['headers'] as Map)['Authorization'], 'Bearer tok-github');
  });

  test('two connections to one integration make two servers', () async {
    final settings = ConnectorSettings(
      dataDir: data,
      secrets: _MemSecrets('nango-key'),
      clientFactory: (baseUrl, apiKey) => _FakeApi(),
    );
    await settings.load();

    await AgentMcp(
      settings: settings,
      layout: layout,
      probe: (_, _) async => true,
    ).write();
    final config = jsonDecode(File('${data.path}/rootfs/root/.pi/agent/mcp.json').readAsStringSync()) as Map;
    final servers = config['mcpServers'] as Map;
    expect(servers.keys, hasLength(3));
    expect(servers.keys, contains('github-2'));
  });

  test('a refresh records the new expiry so it does not restart again', () async {
    final api = _ExpiringApi();
    final settings = ConnectorSettings(
      dataDir: data,
      secrets: _MemSecrets('nango-key'),
      clientFactory: (baseUrl, apiKey) => api,
    );
    await settings.load();
    final mcp = AgentMcp(
      settings: settings,
      layout: layout,
      probe: (_, _) async => true,
    );

    await mcp.write();
    api.expiry = DateTime.now().add(const Duration(minutes: 60));

    expect(await mcp.refreshIfNeeded(), isTrue);
    expect(await mcp.refreshIfNeeded(), isFalse);
  });

  test('an identical config is not rewritten, so Pi is not reloaded', () async {
    final settings = ConnectorSettings(
      dataDir: data,
      secrets: _MemSecrets('nango-key'),
      clientFactory: (baseUrl, apiKey) => _FakeApi(),
    );
    await settings.load();
    final mcp = AgentMcp(
      settings: settings,
      layout: layout,
      probe: (_, _) async => true,
    );

    await mcp.write();
    expect(mcp.changed, isTrue);
    await mcp.write();
    expect(mcp.changed, isFalse);
  });

  test('mcp urls are resolved and localhost is refused', () {
    expect(
      AgentMcp.normalizeMcpUrl('/mcp', baseUrl: 'https://api.nango.dev'),
      'https://api.nango.dev/mcp',
    );
    expect(
      AgentMcp.normalizeMcpUrl('https://mcp.nango.dev/x'),
      'https://mcp.nango.dev/x',
    );
    expect(AgentMcp.normalizeMcpUrl('http://localhost:3000/mcp'), isNull);
    expect(AgentMcp.normalizeMcpUrl('http://127.0.0.1:3000/mcp'), isNull);
    expect(AgentMcp.normalizeMcpUrl('ftp://example.com/mcp'), isNull);
  });

  test('an unreachable server is not written to Pi', () async {
    final settings = ConnectorSettings(
      dataDir: data,
      secrets: _MemSecrets('nango-key'),
      clientFactory: (baseUrl, apiKey) => _FakeApi(),
    );
    await settings.load();

    final written = await AgentMcp(
      settings: settings,
      layout: layout,
      probe: (_, _) async => false,
    ).write();

    expect(written, 0);
    expect(File('${data.path}/rootfs/root/.pi/agent/mcp.json').existsSync(), isFalse);
  });
}
