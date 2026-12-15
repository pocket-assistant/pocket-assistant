import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pocketassistant/approvals/approval_controller.dart';
import 'package:pocketassistant/approvals/approval_gate.dart';
import 'package:pocketassistant/approvals/approval_types.dart';
import 'package:pocketassistant/approvals/permission_store.dart';
import 'package:pocketassistant/settings/app_settings.dart';
import 'package:pocketassistant/tasks/task_model_client.dart';

class _Settings extends AppSettings {
  _Settings({required super.dataDir, this.key});

  String? key;

  @override
  Future<String?> readKey() async => key;
}

class _FakeClient implements ChatModelClient {
  _FakeClient();

  String? reply;
  final prompts = <String>[];

  @override
  Future<String?> complete({
    required String baseUrl,
    required String apiKey,
    required String model,
    required String prompt,
    required Duration timeout,
  }) async {
    prompts.add(prompt);
    return reply;
  }
}

class _CardWatcher {
  final _queue = <ApprovalRequest>[];
  final _waiters = <Completer<ApprovalRequest>>[];

  void onPending(ApprovalRequest request) {
    if (_waiters.isNotEmpty) {
      _waiters.removeAt(0).complete(request);
    } else {
      _queue.add(request);
    }
  }

  Future<ApprovalRequest> next() {
    if (_queue.isNotEmpty) return Future.value(_queue.removeAt(0));
    final completer = Completer<ApprovalRequest>();
    _waiters.add(completer);
    return completer.future;
  }
}

class _Response {
  _Response(this.status, this.body);

  final int status;
  final Map<String, Object?> body;
}

Future<_Response> _send(
  String baseUrl,
  String method,
  String path, {
  Object? body,
  HttpClient? client,
}) async {
  final own = client == null;
  final http = client ?? HttpClient();
  try {
    final request = await http.openUrl(method, Uri.parse('$baseUrl$path'));
    if (body != null) {
      request.headers.contentType = ContentType.json;
      request.write(body is String ? body : jsonEncode(body));
    }
    final response = await request.close();
    final text = await utf8.decoder.bind(response).join();
    final decoded = jsonDecode(text);
    return _Response(
      response.statusCode,
      Map<String, Object?>.from(decoded as Map),
    );
  } finally {
    if (own) http.close(force: true);
  }
}

Map<String, Object?> checkBody(
  GateSession session,
  String tool, {
  Object? args,
  String? code,
  String? call,
}) => {
  'token': session.token,
  'call': call ?? 'c-1',
  'parent': 'p-1',
  'tool': tool,
  'args': ?args,
  'code': ?code,
};

void main() {
  late Directory data;
  late _Settings settings;
  late PermissionStore rules;
  late ApprovalController controller;
  late _FakeClient client;
  late GateSession session;
  late ApprovalGate gate;
  late _CardWatcher cards;

  setUp(() async {
    data = Directory.systemTemp.createTempSync('approval-gate-');
    settings = _Settings(dataDir: data, key: 'test-key')
      ..model = 'main-model'
      ..hasKey = true;
    rules = PermissionStore(dataDir: data);
    await rules.load();
    cards = _CardWatcher();
    controller = ApprovalController(rules: rules, onPending: cards.onPending);
    client = _FakeClient()..reply = 'unsure - review the call';
    gate = ApprovalGate(
      settings: settings,
      approvals: controller,
      rules: rules,
      modelClient: client,
      reviewerTimeout: const Duration(seconds: 2),
    );
    session = await gate.openSession(origin: 'task:t-1');
  });

  tearDown(() async {
    await gate.close();
    controller.dispose();
    data.deleteSync(recursive: true);
  });

  test('rejects auth, method, path and malformed requests', () async {
    expect(session.url, startsWith('http://127.0.0.1:'));
    expect(session.token, isNotEmpty);

    final unknown = await _send(
      session.url,
      'POST',
      '/check',
      body: {'token': 'not-a-token', 'tool': 'read', 'args': const {}},
    );
    expect(unknown.status, 403);
    expect(unknown.body['decision'], 'block');
    expect(unknown.body['remember'], isFalse);
    expect(unknown.body['reason'], isNotEmpty);

    final malformed = await _send(
      session.url,
      'POST',
      '/check',
      body: '{not json',
    );
    expect(malformed.status, 400);
    expect(malformed.body['decision'], 'block');

    final notObject = await _send(session.url, 'POST', '/check', body: '[]');
    expect(notObject.status, 400);
    expect(notObject.body['decision'], 'block');

    final noToken = await _send(
      session.url,
      'POST',
      '/check',
      body: {'tool': 'read'},
    );
    expect(noToken.status, 400);
    expect(noToken.body['decision'], 'block');

    final noTool = await _send(
      session.url,
      'POST',
      '/check',
      body: {'token': session.token},
    );
    expect(noTool.status, 400);
    expect(noTool.body['decision'], 'block');

    final badArgs = await _send(
      session.url,
      'POST',
      '/check',
      body: {
        'token': session.token,
        'tool': 'read',
        'args': '{bad',
      },
    );
    expect(badArgs.status, 400);
    expect(badArgs.body['decision'], 'block');

    final wrongPath = await _send(session.url, 'POST', '/other', body: '{}');
    expect(wrongPath.status, 404);
    expect(wrongPath.body['decision'], 'block');

    final wrongMethod = await _send(session.url, 'GET', '/check');
    expect(wrongMethod.status, 405);
    expect(wrongMethod.body['decision'], 'block');

    // The server is still alive and the valid call works.
    final ok = await _send(
      session.url,
      'POST',
      '/check',
      body: checkBody(session, 'read', args: const {'path': 'a'}),
    );
    expect(ok.status, 200);
    expect(ok.body.keys.toSet(), {'decision', 'reason', 'remember'});
    expect(ok.body['decision'], 'allow');
    expect(ok.body['remember'], isFalse);
  });

  test('chat is blocked from consequential calls while tasks can read', () async {
    final chat = await gate.openSession(origin: 'chat');
    final chatRead = await _send(
      chat.url,
      'POST',
      '/check',
      body: checkBody(chat, 'read', args: const {'path': 'a'}),
    );
    expect(chatRead.body['decision'], 'allow');

    final chatWrite = await _send(
      chat.url,
      'POST',
      '/check',
      body: checkBody(chat, 'write', args: const {'path': '/tmp/x'}),
    );
    expect(chatWrite.body['decision'], 'block');
    expect(chatWrite.body['remember'], isFalse);
    expect(chatWrite.body['reason'], contains('create_task'));

    final chatBash = await _send(
      chat.url,
      'POST',
      '/check',
      body: checkBody(chat, 'bash', args: const {'command': 'ls'}),
    );
    expect(chatBash.body['decision'], 'block');
    expect(chatBash.body['reason'], contains('create_task'));

    final taskWrite = await _send(
      session.url,
      'POST',
      '/check',
      body: checkBody(
        session,
        'write',
        args: jsonEncode({'path': 'lib/a.dart'}),
      ),
    );
    expect(taskWrite.body['decision'], 'allow');
    expect(controller.pending, isEmpty);
    expect(client.prompts, isEmpty);
  });

  test('task risky call creates a card and allow resolves it once', () async {
    final reply = _send(
      session.url,
      'POST',
      '/check',
      body: checkBody(
        session,
        'bash',
        args: const {'command': 'rm -rf build'},
        code: 'rm -rf build',
      ),
    );
    final request = await cards.next();

    expect(request.id, startsWith('a-'));
    expect(request.origin, 'task:t-1');
    expect(request.taskId, 't-1');
    expect(request.tool, 'bash');
    expect(request.argsPreview, contains('rm -rf build'));
    expect(request.scriptExcerpt, 'rm -rf build');
    expect(request.reason, contains('review the call'));
    expect(request.ruleId, 'bash-risky');
    expect(request.suggestedRule?.tool, 'bash');
    expect(request.suggestedRule?.scope, 'command:rm -rf build');
    expect(request.createdAt, isNotNull);
    expect(session.hasPending, isTrue);
    expect(controller.pending.single.id, request.id);
    expect(controller.current?.id, request.id);

    expect(controller.allow(request.id), isTrue);
    final response = await reply;
    expect(response.status, 200);
    expect(response.body['decision'], 'allow');
    expect(response.body['remember'], isFalse);
    expect(response.body['reason'], contains('bash command'));
    expect(session.hasPending, isFalse);
    expect(controller.pending, isEmpty);
  });

  test('alwaysAllow persists a remembered rule for future task sessions', () async {
    final first = _send(
      session.url,
      'POST',
      '/check',
      body: checkBody(session, 'bash', args: const {'command': 'rm -rf build'}),
    );
    final request = await cards.next();
    expect(await controller.alwaysAllow(request.id), isTrue);
    final response = await first;
    expect(response.body['decision'], 'allow');
    expect(response.body['remember'], isTrue);
    expect(rules.rules.single.id, request.suggestedRule!.id);

    final reloaded = PermissionStore(dataDir: data);
    await reloaded.load();
    expect(reloaded.match('bash', const {'command': 'rm -rf build'}), isNotNull);

    final promptsBefore = client.prompts.length;
    final nextTask = await gate.openSession(origin: 'task:t-2');
    final remembered = await _send(
      nextTask.url,
      'POST',
      '/check',
      body: checkBody(
        nextTask,
        'bash',
        args: const {'command': 'rm -rf build'},
      ),
    );
    expect(remembered.body['decision'], 'allow');
    expect(remembered.body['remember'], isFalse);
    expect(remembered.body['reason'], contains('Remembered rule'));
    expect(controller.pending, isEmpty);
    expect(client.prompts.length, promptsBefore);

    final chat = await gate.openSession(origin: 'chat');
    final blocked = await _send(
      chat.url,
      'POST',
      '/check',
      body: checkBody(chat, 'bash', args: const {'command': 'rm -rf build'}),
    );
    expect(blocked.body['decision'], 'block');
    expect(blocked.body['reason'], contains('create_task'));
  });

  test('deny, session cancellation and session close block pending cards', () async {
    final first = _send(
      session.url,
      'POST',
      '/check',
      body: checkBody(session, 'bash', args: const {'command': 'rm -rf a'}),
    );
    final firstRequest = await cards.next();
    expect(controller.cancelForTask('t-1'), isTrue);
    final firstResponse = await first;
    expect(firstResponse.body['decision'], 'block');
    expect(firstResponse.body['remember'], isFalse);
    expect(session.hasPending, isFalse);
    expect(controller.byId(firstRequest.id), isNull);

    final second = _send(
      session.url,
      'POST',
      '/check',
      body: checkBody(session, 'bash', args: const {'command': 'rm -rf b'}),
    );
    await cards.next();
    expect(session.hasPending, isTrue);
    session.cancelPending();
    final secondResponse = await second;
    expect(secondResponse.body['decision'], 'block');
    expect(session.hasPending, isFalse);
    expect(controller.pending, isEmpty);

    final third = _send(
      session.url,
      'POST',
      '/check',
      body: checkBody(session, 'bash', args: const {'command': 'rm -rf c'}),
    );
    await cards.next();
    session.close();
    final thirdResponse = await third;
    expect(thirdResponse.body['decision'], 'block');
    expect(session.hasPending, isFalse);

    final afterClose = await _send(
      session.url,
      'POST',
      '/check',
      body: checkBody(session, 'read', args: const {}),
    );
    expect(afterClose.status, 403);
    expect(afterClose.body['decision'], 'block');
  });

  test('reviewer safe and unsafe verdicts bypass the card', () async {
    client.reply = 'safe - it only touches the build dir';
    final allowed = await _send(
      session.url,
      'POST',
      '/check',
      body: checkBody(session, 'bash', args: const {'command': 'rm build'}),
    );
    expect(allowed.body['decision'], 'allow');
    expect(allowed.body['remember'], isFalse);
    expect(allowed.body['reason'], contains('build dir'));
    expect(controller.pending, isEmpty);
    expect(client.prompts, hasLength(1));

    client.reply = 'unsafe - wipes the home directory';
    final denied = await _send(
      session.url,
      'POST',
      '/check',
      body: checkBody(session, 'bash', args: const {'command': 'sudo rm /'}),
    );
    expect(denied.body['decision'], 'block');
    expect(denied.body['remember'], isFalse);
    expect(denied.body['reason'], contains('wipes the home'));
    expect(controller.pending, isEmpty);

    client.reply = 'unsure - needs a human';
    final asked = _send(
      session.url,
      'POST',
      '/check',
      body: checkBody(session, 'bash', args: const {'command': 'rm x'}),
    );
    final request = await cards.next();
    expect(request.reason, contains('needs a human'));
    controller.allow(request.id);
    final askedResponse = await asked;
    expect(askedResponse.body['decision'], 'allow');
  });

  test('missing key and unsupported provider fall back to a card', () async {
    settings.key = null;
    final noKey = _send(
      session.url,
      'POST',
      '/check',
      body: checkBody(session, 'bash', args: const {'command': 'rm x'}),
    );
    final noKeyRequest = await cards.next();
    expect(noKeyRequest.ruleId, 'bash-risky');
    expect(client.prompts, isEmpty);
    controller.allow(noKeyRequest.id);
    expect((await noKey).body['decision'], 'allow');

    settings
      ..key = 'test-key'
      ..providerId = 'anthropic';
    final provider = _send(
      session.url,
      'POST',
      '/check',
      body: checkBody(session, 'bash', args: const {'command': 'rm y'}),
    );
    final providerRequest = await cards.next();
    expect(providerRequest.tool, 'bash');
    expect(client.prompts, isEmpty);
    controller.cancelIds([providerRequest.id]);
    expect((await provider).body['decision'], 'block');
  });

  test('session flags reach policy for devtools and MCP calls', () async {
    final allowedSession = await gate.openSession(
      origin: 'task:t-flags',
      devtoolsWrites: true,
      allowedMcpServers: const {'github'},
    );
    final device = await _send(
      allowedSession.url,
      'POST',
      '/check',
      body: checkBody(allowedSession, 'input'),
    );
    expect(device.body['decision'], 'allow');

    final mcp = await _send(
      allowedSession.url,
      'POST',
      '/check',
      body: checkBody(allowedSession, 'github__search'),
    );
    expect(mcp.body['decision'], 'allow');

    final unlisted = _send(
      allowedSession.url,
      'POST',
      '/check',
      body: checkBody(allowedSession, 'slack__read'),
    );
    final unlistedRequest = await cards.next();
    expect(unlistedRequest.ruleId, 'mcp-unlisted');
    controller.cancelIds([unlistedRequest.id]);
    expect((await unlisted).body['decision'], 'block');

    final plain = await gate.openSession(origin: 'task:t-plain');
    final asked = _send(
      plain.url,
      'POST',
      '/check',
      body: checkBody(plain, 'input'),
    );
    final deviceRequest = await cards.next();
    expect(deviceRequest.ruleId, 'device-write');
    controller.cancelIds([deviceRequest.id]);
    expect((await asked).body['decision'], 'block');
  });

  test('previews are clipped and the task goal reaches the reviewer', () async {
    gate.goalFor = (origin) => origin == 'task:t-1' ? 'Finish the migration' : null;
    final longCommand = 'rm ${'x' * 1400}';
    final longCode = 'models.chat(${'y' * 1800})';
    final responseFuture = _send(
      session.url,
      'POST',
      '/check',
      body: checkBody(
        session,
        'bash',
        args: {'command': longCommand},
        code: longCode,
      ),
    );
    final request = await cards.next();
    expect(request.argsPreview.length, 1000);
    expect(request.argsPreview, endsWith('…'));
    expect(request.scriptExcerpt, isNotNull);
    expect(request.scriptExcerpt!.length, 1500);
    expect(request.scriptExcerpt, endsWith('…'));
    expect(client.prompts.single, contains('Finish the migration'));
    expect(client.prompts.single, contains('models.chat'));
    controller.cancelIds([request.id]);
    expect((await responseFuture).body['decision'], 'block');
  });

  test('sessions have unique tokens and a closed client cannot crash the gate', () async {
    final other = await gate.openSession(origin: 'task:t-2');
    expect(other.token, isNot(session.token));
    final otherRead = await _send(
      other.url,
      'POST',
      '/check',
      body: checkBody(other, 'read', args: const {}),
    );
    expect(otherRead.body['decision'], 'allow');

    // Start an unanswered card, drop the client connection, then resolve it.
    final transport = HttpClient();
    final aborted = _send(
      session.url,
      'POST',
      '/check',
      body: checkBody(session, 'bash', args: const {'command': 'rm z'}),
      client: transport,
    );
    final request = await cards.next();
    transport.close(force: true);
    controller.allow(request.id);
    try {
      await aborted;
    } catch (_) {
      // The client is gone; the gate handler must still swallow the write error.
    }

    final stillAlive = await _send(
      other.url,
      'POST',
      '/check',
      body: checkBody(other, 'read', args: const {}),
    );
    expect(stillAlive.body['decision'], 'allow');
  });

  test('gate close cancels pending sessions and stops accepting connections', () async {
    final responseFuture = _send(
      session.url,
      'POST',
      '/check',
      body: checkBody(session, 'bash', args: const {'command': 'rm q'}),
    );
    await cards.next();
    expect(session.hasPending, isTrue);

    await gate.close();
    expect(session.hasPending, isFalse);
    expect(controller.pending, isEmpty);
    try {
      await responseFuture;
    } catch (_) {
      // A force-closed server may drop the in-flight response.
    }
    await expectLater(
      _send(
        session.url,
        'POST',
        '/check',
        body: checkBody(session, 'read', args: const {}),
      ),
      throwsA(anything),
    );
    await gate.close();
  });
}
