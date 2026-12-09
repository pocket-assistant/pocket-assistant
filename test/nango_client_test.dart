import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pocketassistant/connectors/nango_client.dart';

/// A stand-in Nango that records what it was asked.
class _FakeNango {
  late HttpServer server;
  String? seenAuth;
  String? seenPath;
  Map<String, String> seenQuery = const {};
  String? seenBody;
  int status = 200;
  Object? response;

  Future<void> start() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      seenAuth = request.headers.value(HttpHeaders.authorizationHeader);
      seenPath = request.uri.path;
      seenQuery = request.uri.queryParameters;
      final body = await utf8.decodeStream(request);
      seenBody = body.isEmpty ? null : body;
      request.response.statusCode = status;
      request.response.headers.contentType = ContentType.json;
      request.response.write(jsonEncode(response ?? const {}));
      await request.response.close();
    });
  }

  String get baseUrl => 'http://127.0.0.1:${server.port}';
  Future<void> stop() => server.close(force: true);
}

void main() {
  late _FakeNango nango;

  setUp(() async {
    nango = _FakeNango();
    await nango.start();
  });
  tearDown(() => nango.stop());

  NangoClient client({String? baseUrl}) =>
      NangoClient(baseUrl: baseUrl ?? nango.baseUrl, apiKey: 'nango-secret');

  group('validateKey', () {
    test('asks /connections and sends the key as a bearer token', () async {
      nango.response = {'connections': []};
      await client().validateKey();
      expect(nango.seenPath, '/connections');
      expect(nango.seenAuth, 'Bearer nango-secret');
      expect(nango.seenQuery['limit'], '1');
    });

    test('a 401 is an auth failure the screen can name', () async {
      nango.status = 401;
      nango.response = {'message': 'Invalid API key'};
      await expectLater(
        client().validateKey(),
        throwsA(isA<NangoException>()
            .having((e) => e.isAuthFailure, 'isAuthFailure', isTrue)
            .having((e) => e.message, 'message', contains('Invalid API key'))),
      );
    });

    test('a self-hosted base URL with a trailing slash still resolves', () async {
      nango.response = {'connections': []};
      await client(baseUrl: '${nango.baseUrl}/nango/').validateKey();
      expect(nango.seenPath, '/nango/connections');
    });
  });

  test('connections parse into integrations, not raw ids', () async {
    nango.response = {
      'connections': [
        {'id': 3516992, 'connection_id': 'gh-1', 'provider_config_key': 'github', 'created': '2026-12-01T10:00:00Z', 'tags': {'device': 'abc'}},
        {'id': 'sl-1', 'provider_config_key': 'slack'},
      ],
    };
    final list = await client().connections();
    expect(list, hasLength(2));
    expect(list.first.integration, 'github');
    // the internal row id must not be mistaken for the connection id
    expect(list.first.id, 'gh-1');
    expect(list.first.tags['device'], 'abc');
    expect(list.last.createdAt, isNull);
  });

  test('an agent session scopes the tenant by tag', () async {
    nango.response = {
      'data': {
        'session_id': 's1',
        'session_token': 'nango_agent_session_x',
        'mcp_url': 'https://api.nango.dev/session/s1/mcp',
        'expires_at': '2099-01-01T00:00:00Z',
      },
    };
    final session = await client().createAgentSession(
      integration: 'github',
      connectionId: 'gh-1',
      pinnedTools: ['list_issues'],
    );

    final sent = jsonDecode(nango.seenBody!) as Map;
    expect((sent['tenant'] as Map)['connections'], isNotNull);
    final pinned = ((((sent['tenant'] as Map)['connections'] as Map)['pinned'] as List).first) as Map;
    expect(pinned['integration_id'], 'github');
    expect(pinned['connection_id'], 'gh-1');
    expect(sent['toolset'], {'github': '*'});
    expect(sent['pinned_tools'], {'github': ['list_issues']});
    expect(session.mcpUrl, 'https://api.nango.dev/session/s1/mcp');
    expect(session.isExpired, isFalse);
  });

  test('a session in the past reads as expired', () async {
    nango.response = {
      'data': {
        'session_id': 's1',
        'session_token': 't',
        'mcp_url': 'u',
        'expires_at': '2020-01-01T00:00:00Z',
      },
    };
    final session = await client().createAgentSession(integration: 'github', connectionId: 'gh-1');
    expect(session.isExpired, isTrue);
  });

  test('a failed managed patch never deletes the integration', () async {
    final paths = <String>[];
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      paths.add('${request.method} ${request.uri.path}');
      await utf8.decodeStream(request);
      request.response.headers.contentType = ContentType.json;
      if (request.method == 'POST' && request.uri.path == '/integrations') {
        request.response.statusCode = 409;
        request.response.write('{"message":"already exists"}');
      } else {
        request.response.statusCode = 400;
        request.response.write('{"message":"cannot patch"}');
      }
      await request.response.close();
    });
    addTearDown(() => server.close(force: true));

    final c = NangoClient(baseUrl: 'http://127.0.0.1:${server.port}', apiKey: 'k');
    addTearDown(c.close);

    await expectLater(
      c.ensureIntegration('github', nangoManaged: true),
      throwsA(isA<NangoException>()),
    );
    expect(paths.where((path) => path.startsWith('DELETE')), isEmpty);
  });

  test('a silent Nango times out instead of hanging forever', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((_) {
      // Accept the request and never answer.
    });
    addTearDown(() => server.close(force: true));

    final c = NangoClient(
      baseUrl: 'http://127.0.0.1:${server.port}',
      apiKey: 'k',
      timeout: const Duration(milliseconds: 50),
    );
    addTearDown(c.close);

    await expectLater(c.validateKey(), throwsA(isA<TimeoutException>()));
  });

  test('a connect session returns the link the user opens', () async {
    nango.response = {
      'data': {
        'token': 'connect-token',
        'connect_link': 'https://app.nango.dev/connect?token=connect-token',
        'expires_at': '2099-01-01T00:00:00Z',
      },
    };
    final session = await client().createConnectSession(
      endUserId: "device-1",
      tags: {'device': 'abc'},
      allowedIntegrations: ['github'],
    );

    final sent = jsonDecode(nango.seenBody!) as Map;
    expect(sent['allowed_integrations'], ['github']);
    expect((sent['end_user'] as Map)['id'], 'device-1');
    expect(sent['tags'], {'device': 'abc'});
    expect(session.connectLink, contains('connect?token='));
  });
}
