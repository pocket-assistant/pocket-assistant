import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pocketassistant/perf/perf_log.dart';
import 'package:pocketassistant/runtime/credential_proxy.dart';

/// A stand-in provider that records what it was sent.
class _Upstream {
  _Upstream({this.reply = '{"ok":true}', this.contentType});

  final String reply;
  final ContentType? contentType;

  late HttpServer server;
  String? seenAuth;
  String? seenPath;
  String? seenBody;

  Future<void> start() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      seenAuth = request.headers.value(HttpHeaders.authorizationHeader);
      seenPath = request.uri.path;
      seenBody = await utf8.decodeStream(request);
      request.response.headers.contentType = contentType ?? ContentType.json;
      request.response.write(reply);
      await request.response.close();
    });
  }

  Uri get base => Uri.parse('http://127.0.0.1:${server.port}/v1');
  Future<void> stop() => server.close(force: true);
}

void main() {
  late _Upstream upstream;
  late Directory perfRoot;
  late Directory workspace;

  setUp(() async {
    upstream = _Upstream();
    await upstream.start();
    perfRoot = Directory.systemTemp.createTempSync('credential_proxy_perf_');
    workspace = Directory('${perfRoot.path}/workspace')..createSync();
    PerfLog.enabled = true;
    PerfLog.attach(workspace);
  });
  tearDown(() async {
    await upstream.stop();
    PerfLog.detach();
    PerfLog.enabled = false;
    perfRoot.deleteSync(recursive: true);
  });

  /// The row the proxy writes after a request; the span lands after the body
  /// is closed, hence the short wait.
  Future<Map<String, Object?>> modelRow() async {
    await Future<void>.delayed(const Duration(milliseconds: 50));
    PerfLog.flush();
    final rows = File(
      '${workspace.path}/.pocket/perf.jsonl',
    ).readAsLinesSync();
    return jsonDecode(rows.last) as Map<String, Object?>;
  }

  Future<String> post(
    CredentialProxy proxy,
    String path,
    String body,
  ) async {
    final client = HttpClient();
    try {
      final request = await client.postUrl(
        Uri.parse('${proxy.baseUrl}$path'),
      );
      request.headers.set(
        HttpHeaders.authorizationHeader,
        'Bearer ${proxy.placeholder}',
      );
      request.write(body);
      final response = await request.close();
      await response.drain<void>();
      return '${response.statusCode}';
    } finally {
      client.close(force: true);
    }
  }

  test('replaces the placeholder with the real key', () async {
    final proxy = CredentialProxy(upstreamBaseUrl: upstream.base, apiKey: 'sk-real');
    await proxy.start();
    addTearDown(proxy.stop);

    final client = HttpClient();
    final request = await client.postUrl(Uri.parse('${proxy.baseUrl}/chat/completions'));
    request.headers.set(HttpHeaders.authorizationHeader, 'Bearer ${proxy.placeholder}');
    request.write('{"hello":1}');
    final response = await request.close();
    await response.drain<void>();

    expect(upstream.seenAuth, 'Bearer sk-real');
    expect(upstream.seenPath, '/v1/chat/completions');
    expect(upstream.seenBody, '{"hello":1}');
    client.close(force: true);
  });

  test('maps the guest path onto the upstream base without doubling /v1', () {
    final proxy = CredentialProxy(
      upstreamBaseUrl: Uri.parse('https://opencode.ai/inference/go/openai/v1'),
      apiKey: 'k',
    );
    expect(
      proxy.targetFor('/v1/chat/completions', '').toString(),
      'https://opencode.ai/inference/go/openai/v1/chat/completions',
    );
    expect(
      proxy.targetFor('/models', 'a=1').toString(),
      'https://opencode.ai/inference/go/openai/v1/models?a=1',
    );
  });

  test('a dead upstream becomes a proxy error, not a hang', () async {
    final proxy = CredentialProxy(
      upstreamBaseUrl: Uri.parse('http://127.0.0.1:1/v1'),
      apiKey: 'k',
    );
    await proxy.start();
    addTearDown(proxy.stop);

    final client = HttpClient();
    final request = await client.getUrl(Uri.parse('${proxy.baseUrl}/models'));
    request.headers.set(HttpHeaders.authorizationHeader, 'Bearer ${proxy.placeholder}');
    final response = await request.close();
    final body = await utf8.decodeStream(response);

    expect(response.statusCode, HttpStatus.badGateway);
    expect(body, contains('proxy_error'));
    expect(body, contains('Check your network'));
    client.close(force: true);
  });

  test('rejects a request without the launch token', () async {
    final proxy = CredentialProxy(upstreamBaseUrl: upstream.base, apiKey: 'sk-real');
    await proxy.start();
    addTearDown(proxy.stop);

    final client = HttpClient();
    final request = await client.getUrl(Uri.parse('${proxy.baseUrl}/models'));
    final response = await request.close();
    final body = await utf8.decodeStream(response);

    expect(response.statusCode, HttpStatus.unauthorized);
    expect(body, contains('proxy_auth'));
    expect(upstream.seenAuth, isNull);
    client.close(force: true);
  });

  test('retries once when the provider drops the connection', () async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    var connections = 0;
    server.listen((socket) {
      connections++;
      if (connections == 1) {
        socket.destroy();
        return;
      }
      var request = '';
      socket.listen((chunk) {
        request += utf8.decode(chunk, allowMalformed: true);
        if (!request.contains('\r\n\r\n')) return;
        const body = '{"ok":true}';
        socket.write('HTTP/1.1 200 OK\r\n'
            'content-type: application/json\r\n'
            'content-length: ${body.length}\r\n'
            'connection: close\r\n\r\n'
            '$body');
        socket.close();
      });
    });
    addTearDown(server.close);

    final proxy = CredentialProxy(
      upstreamBaseUrl: Uri.parse('http://127.0.0.1:${server.port}/v1'),
      apiKey: 'k',
    );
    await proxy.start();
    addTearDown(proxy.stop);

    final client = HttpClient();
    final request = await client.getUrl(Uri.parse('${proxy.baseUrl}/models'));
    request.headers.set(HttpHeaders.authorizationHeader, 'Bearer ${proxy.placeholder}');
    final response = await request.close();
    final body = await utf8.decodeStream(response);

    expect(response.statusCode, HttpStatus.ok);
    expect(body, '{"ok":true}');
    expect(connections, 2);
    client.close(force: true);
  });

  test('streams an SSE response through without buffering it whole', () async {
    // Chat completions stream; a proxy that waits for the full body would make
    // every turn look frozen until the last token.
    final streaming = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    streaming.listen((request) async {
      request.response.headers.contentType = ContentType('text', 'event-stream');
      for (final chunk in ['data: one\n\n', 'data: two\n\n', 'data: [DONE]\n\n']) {
        request.response.write(chunk);
        await request.response.flush();
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      await request.response.close();
    });
    addTearDown(() => streaming.close(force: true));

    final proxy = CredentialProxy(
      upstreamBaseUrl: Uri.parse('http://127.0.0.1:${streaming.port}/v1'),
      apiKey: 'k',
    );
    await proxy.start();
    addTearDown(proxy.stop);

    final client = HttpClient();
    final request = await client.postUrl(Uri.parse('${proxy.baseUrl}/chat/completions'));
    request.headers.set(HttpHeaders.authorizationHeader, 'Bearer ${proxy.placeholder}');
    final response = await request.close();
    expect(response.headers.contentType?.mimeType, 'text/event-stream');

    final events = <String>[];
    await for (final line in response.transform(utf8.decoder).transform(const LineSplitter())) {
      if (line.startsWith('data:')) events.add(line);
    }
    expect(events, ['data: one', 'data: two', 'data: [DONE]']);
    client.close(force: true);
  });

  test('a streaming turn asks for usage and logs the token counts', () async {
    final streamed = _Upstream(
      contentType: ContentType('text', 'event-stream'),
      reply:
          'data: {"choices":[]}\n\n'
          'data: {"usage":{"prompt_tokens":120,"completion_tokens":8,'
          '"prompt_tokens_details":{"cached_tokens":96}}}\n\n'
          'data: [DONE]\n\n',
    );
    await streamed.start();
    addTearDown(streamed.stop);
    final proxy = CredentialProxy(upstreamBaseUrl: streamed.base, apiKey: 'k');
    await proxy.start();
    addTearDown(proxy.stop);

    final status = await post(
      proxy,
      '/chat/completions',
      '{"model":"m","stream":true,'
          '"messages":[{"role":"user","content":"Secret prompt"}]}',
    );
    expect(status, '200');

    // The provider only reports usage when the stream asks for the final event.
    final sent = jsonDecode(streamed.seenBody!) as Map<String, Object?>;
    expect(sent['stream_options'], {'include_usage': true});
    expect(sent['messages'], isNot(isEmpty));

    final meta = (await modelRow())['meta']! as Map<String, Object?>;
    expect(meta['status'], 200);
    expect(meta['promptTokens'], 120);
    expect(meta['completionTokens'], 8);
    expect(meta['cachedTokens'], 96);
    expect(meta['headersMs'], isNonNegative);
    // Prompt text never reaches the timings file.
    expect(
      File('${workspace.path}/.pocket/perf.jsonl').readAsStringSync(),
      isNot(contains('Secret prompt')),
    );
  });

  test('a JSON response is logged with usage and forwarded unchanged', () async {
    final json = _Upstream(
      reply: '{"ok":true,"usage":{"prompt_tokens":10,"completion_tokens":4}}',
    );
    await json.start();
    addTearDown(json.stop);
    final proxy = CredentialProxy(upstreamBaseUrl: json.base, apiKey: 'k');
    await proxy.start();
    addTearDown(proxy.stop);

    const body = '{"model":"m","messages":[]}';
    expect(await post(proxy, '/chat/completions', body), '200');
    // A non-streaming body is not rewritten.
    expect(json.seenBody, body);

    final meta = (await modelRow())['meta']! as Map<String, Object?>;
    expect(meta['promptTokens'], 10);
    expect(meta['completionTokens'], 4);
    expect(meta.containsKey('cachedTokens'), isFalse);
  });

  test('a response without usage logs no token fields', () async {
    final proxy = CredentialProxy(upstreamBaseUrl: upstream.base, apiKey: 'k');
    await proxy.start();
    addTearDown(proxy.stop);

    expect(await post(proxy, '/chat/completions', '{"stream":true}'), '200');

    final meta = (await modelRow())['meta']! as Map<String, Object?>;
    expect(meta['status'], 200);
    expect(meta.containsKey('promptTokens'), isFalse);
  });
}
