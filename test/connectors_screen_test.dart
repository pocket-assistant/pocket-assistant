import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocketassistant/connectors/connector_settings.dart';
import 'package:pocketassistant/connectors/nango_client.dart';
import 'package:pocketassistant/screens/catalog_screen.dart';
import 'package:pocketassistant/screens/connectors_screen.dart';
import 'package:pocketassistant/theme/tokens.dart';

/// The one thing the screen needs from Nango, faked: a key that is accepted or
/// refused, and the connection list this test asked for.
class _FakeApi implements NangoApi {
  _FakeApi(this.apiKey, {this.rows = const []});

  final String apiKey;
  final List<NangoConnection> rows;

  @override
  Future<void> validateKey() async {
    if (!apiKey.startsWith('good')) throw NangoException(401, 'Invalid API key');
  }

  @override
  Future<List<NangoConnection>> connections({int limit = 200}) async => rows;

  @override
  Future<List<NangoCatalogProvider>> catalog({String? search, int limit = 50, int page = 0}) async => const [];

  @override
  Future<String> connectionToken(String integration, String connectionId, {bool forceRefresh = false}) async =>
      'token';

  @override
  Future<List<String>> integrationTools(String integrationKey, {int limit = 100}) async => const [];

  @override
  Future<void> ensureIntegration(String provider, {bool nangoManaged = false}) async {}

  @override
  Future<NangoAgentSession> createAgentSession({
    required String integration,
    required String connectionId,
    List<String> pinnedTools = const [],
  }) async =>
      throw UnimplementedError();

  @override
  Future<NangoConnectSession> createConnectSession({
    required String endUserId,
    Map<String, String> tags = const {},
    List<String>? allowedIntegrations,
  }) async =>
      throw UnimplementedError();

  @override
  void close() {}
}

/// A Nango that validates a key but cannot reach a socket when listing.
class _SocketApi implements NangoApi {
  @override
  Future<void> validateKey() async {}

  @override
  Future<List<NangoConnection>> connections({int limit = 200}) async =>
      throw const SocketException('offline');

  @override
  Future<List<NangoCatalogProvider>> catalog({String? search, int limit = 50, int page = 0}) async =>
      throw const SocketException('offline');

  @override
  Future<String> connectionToken(String integration, String connectionId, {bool forceRefresh = false}) async =>
      'token';

  @override
  Future<List<String>> integrationTools(String integrationKey, {int limit = 100}) async => const [];

  @override
  Future<void> ensureIntegration(String provider, {bool nangoManaged = false}) async {}

  @override
  Future<NangoAgentSession> createAgentSession({
    required String integration,
    required String connectionId,
    List<String> pinnedTools = const [],
  }) async =>
      throw UnimplementedError();

  @override
  Future<NangoConnectSession> createConnectSession({
    required String endUserId,
    Map<String, String> tags = const {},
    List<String>? allowedIntegrations,
  }) async =>
      throw UnimplementedError();

  @override
  void close() {}
}

/// pumpAndSettle never returns while an indeterminate spinner is on screen, and
/// the save button shows one.
Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 20; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  late Directory data;
  late ConnectorSettings permissive;
  late ConnectorSettings strict;
  late ConnectorSettings offline;
  late ConnectorSettings connected;

  // Settings are built and loaded in setUp, outside the fake-async zone a
  // testWidgets body runs in: awaiting real I/O or a platform channel inside the
  // body simply never completes, which looks like a hang and is not.
  setUp(() async {
    data = await Directory.systemTemp.createTemp('connectors');
    permissive = ConnectorSettings(dataDir: data, secrets: _MemorySecrets(), clientFactory: (baseUrl, apiKey) => _FakeApi(apiKey));
    strict = ConnectorSettings(
        dataDir: Directory('${data.path}/strict'),
        secrets: _MemorySecrets(),
        clientFactory: (baseUrl, apiKey) => _FakeApi(apiKey));
    offline = ConnectorSettings(
        dataDir: Directory('${data.path}/offline'),
        secrets: _MemorySecrets(),
        clientFactory: (baseUrl, apiKey) => _SocketApi());
    connected = ConnectorSettings(
        dataDir: Directory('${data.path}/connected'),
        secrets: _MemorySecrets(),
        clientFactory: (baseUrl, apiKey) => _FakeApi(apiKey, rows: const [
          NangoConnection(id: 'gh-1', providerConfigKey: 'github', tags: {'end_user_email': 'me@example.com'}),
          NangoConnection(id: 'tt-1', providerConfigKey: 'ticktick'),
        ]));
    await permissive.load();
    await strict.load();
    await offline.load();
    await offline.saveKey(key: 'good-key', url: 'https://nango.example.com');
    await connected.load();
    await connected.saveKey(key: 'good-key', url: 'https://nango.example.com');
  });
  tearDown(() => data.deleteSync(recursive: true));

  Widget screen(ConnectorSettings settings) => MaterialApp(
        theme: buildTheme(),
        home: ConnectorsScreen(settings: settings),
      );

  testWidgets('first run offers a key and hides the Nango URL until asked', (tester) async {
    await tester.pumpWidget(screen(permissive));
    await settle(tester);

    expect(find.text('not connected yet'), findsOneWidget);
    expect(find.text('https://api.nango.dev'), findsNothing);
    expect(find.text('Save and continue'), findsOneWidget);

    await tester.tap(find.text('Advanced'));
    await settle(tester);
    expect(find.text('https://api.nango.dev'), findsWidgets);
  });

  testWidgets('a rejected key is named, and nothing is stored', (tester) async {
    await tester.pumpWidget(screen(strict));
    await settle(tester);

    await tester.enterText(find.byType(TextField).first, 'bad-key');
    await tester.tap(find.text('Save and continue'));
    await settle(tester);

    expect(find.textContaining('Nango rejected that key'), findsOneWidget);
    expect(strict.hasKey, isFalse);
  });

  testWidgets('a socket failure shows an error instead of an endless spinner', (tester) async {
    await tester.pumpWidget(screen(offline));
    await settle(tester);

    expect(find.textContaining('Could not reach Nango'), findsOneWidget);
  });

  testWidgets('the catalog explains a socket failure too', (tester) async {
    await tester.pumpWidget(MaterialApp(
      theme: buildTheme(),
      home: CatalogScreen(settings: offline),
    ));
    await settle(tester);

    expect(find.textContaining('Could not reach Nango'), findsOneWidget);
  });

  testWidgets('a connected row opens its details, and the chevron does too', (tester) async {
    // A github connection makes the screen warm git access in the background,
    // which asks the platform for two paths that flutter_test does not provide.
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'), (_) async => data.path);
    messenger.setMockMethodCallHandler(
        const MethodChannel('pocketassistant/runtime'), (_) async => '${data.path}/libs');

    await tester.pumpWidget(screen(connected));
    await settle(tester);

    expect(find.text('github'), findsOneWidget);
    expect(find.text('gh-1'), findsNothing);

    await tester.tap(find.text('github'));
    await settle(tester);
    expect(find.text('gh-1'), findsOneWidget);

    // Back from the details returns to the list.
    await tester.tapAt(const Offset(400, 100));
    await settle(tester);
    expect(find.text('gh-1'), findsNothing);
    expect(find.text('github'), findsOneWidget);

    // The chevron is inside the same tappable area as the row.
    await tester.tap(find.byIcon(Icons.chevron_right).at(1));
    await settle(tester);
    expect(find.text('tt-1'), findsOneWidget);
  });

  testWidgets('an accepted key lands on the empty state with a catalog entry', (tester) async {
    await tester.pumpWidget(screen(strict));
    await settle(tester);

    await tester.enterText(find.byType(TextField).first, 'good-key');
    await tester.tap(find.text('Save and continue'));
    await settle(tester);

    expect(strict.hasKey, isTrue);
    expect(find.text('Nothing connected yet'), findsOneWidget);
    expect(find.text('Catalog'), findsOneWidget);
  });
}

/// The Keystore has no plugin under flutter_test, and a first-run flow that cannot
/// store a key cannot be tested at all without this.
class _MemorySecrets implements SecretStore {
  final Map<String, String> _values = {};

  @override
  Future<String?> read(String key) async => _values[key];

  @override
  Future<void> write(String key, String value) async => _values[key] = value;

  @override
  Future<void> delete(String key) async => _values.remove(key);
}
