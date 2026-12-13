import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pocketassistant/connectors/agent_mcp.dart';
import 'package:pocketassistant/connectors/connector_settings.dart';
import 'package:pocketassistant/connectors/nango_client.dart';
import 'package:pocketassistant/runtime/runtime_layout.dart';

/// A Nango that already has one GitHub connection.
class _FakeApi implements NangoApi {
  /// Every tool Nango lists for GitHub: 53, reads first in its alphabet, the writes
  /// and the destructive tail after.
  static const githubTools = [
    // 13 get-, 12 list-, 3 search-: reads.
    'get-repository', 'get-issue', 'get-pull-request', 'get-user', 'get-team',
    'get-branch', 'get-commit', 'get-release', 'get-workflow', 'get-workflow-run',
    'get-file-contents', 'get-label', 'get-milestone',
    'list-issues', 'list-pull-requests', 'list-repositories', 'list-branches',
    'list-commits', 'list-releases', 'list-workflows', 'list-workflow-runs',
    'list-comments', 'list-labels', 'list-milestones', 'list-teams',
    'search-code', 'search-issues', 'search-repositories',
    // 13 writes, the ones a 25-tool cap dropped.
    'create-issue', 'create-pull-request', 'create-branch', 'create-release',
    'create-comment', 'create-repository',
    'update-issue', 'update-pull-request', 'update-branch', 'update-file',
    'add-labels', 'add-comment', 'post-comment',
    // 6 unclassified, 6 destructive.
    'fork-repository', 'merge-pull-request', 'close-issue', 'dismiss-review',
    'request-reviewers', 'assign-issue',
    'delete-branch', 'delete-file', 'delete-release', 'archive-repository',
    'transfer-issue', 'revoke-access',
  ];

  /// What each session was pinned with, by connection id.
  final Map<String, List<String>> pinnedByConnection = {};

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
      integrationKey == 'github' ? githubTools : ['send-message'];

  @override
  Future<String> connectionToken(String integration, String connectionId, {bool forceRefresh = false}) async =>
      'token-$connectionId';

  @override
  Future<NangoAgentSession> createAgentSession({
    required String integration,
    required String connectionId,
    List<String> pinnedTools = const [],
  }) async {
    pinnedByConnection[connectionId] = pinnedTools;
    return NangoAgentSession(
      sessionToken: 'tok-$integration',
      mcpUrl: 'https://api.nango.dev/session/$integration/mcp',
      expiresAt: DateTime.now().add(const Duration(minutes: 10)),
    );
  }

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

    final mcp = AgentMcp(
      settings: settings,
      layout: layout,
      probe: (_, _) async => true,
    );
    addTearDown(mcp.dispose);
    final written = await mcp.write();
    expect(written, 3);

    final config = jsonDecode(File('${data.path}/rootfs/root/.pi/agent/mcp.json').readAsStringSync()) as Map;
    final servers = config['mcpServers'] as Map;
    expect(servers.keys, containsAll(['github', 'github-2', 'slack']));
    expect((servers['github'] as Map)['url'], startsWith('http://127.0.0.1:'));
    expect((servers['github'] as Map).containsKey('headers'), isFalse);
  });


  test('every tool is pinned: 53, writes and searches included', () async {
    final api = _FakeApi();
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
    addTearDown(mcp.dispose);
    await mcp.write();

    final pinned = api.pinnedByConnection['gh-1']!;
    // A 25-tool cap pinned 13 get- and 12 list- names and nothing else.
    expect(pinned, hasLength(53));
    expect(pinned.toSet(), containsAll(_FakeApi.githubTools));
    expect(pinned, contains('create-issue'));
    expect(pinned, contains('search-code'));
    // Ranking still orders the list: reads, writes, unknown, destructive.
    expect(pinned.indexOf('search-code'), lessThan(pinned.indexOf('create-issue')));
    expect(pinned.indexOf('create-issue'), lessThan(pinned.indexOf('fork-repository')));
    expect(pinned.indexOf('fork-repository'), lessThan(pinned.indexOf('delete-file')));

    final config = jsonDecode(File('${data.path}/rootfs/root/.pi/agent/mcp.json').readAsStringSync()) as Map;
    final servers = config['mcpServers'] as Map;
    expect((servers['github'] as Map)['description'], 'github: 53 tools via Nango');
  });

  test('two connections to one integration make two servers', () async {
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
    addTearDown(mcp.dispose);
    await mcp.write();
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
    addTearDown(mcp.dispose);

    await mcp.write();
    api.expiry = DateTime.now().add(const Duration(minutes: 60));

    expect(await mcp.refreshIfNeeded(), isTrue);
    expect(await mcp.refreshIfNeeded(), isFalse);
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

    final mcp = AgentMcp(
      settings: settings,
      layout: layout,
      probe: (_, _) async => false,
    );
    addTearDown(mcp.dispose);
    final written = await mcp.write();

    expect(written, 0);
    expect(File('${data.path}/rootfs/root/.pi/agent/mcp.json').existsSync(), isFalse);
  });
}
