import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pocketassistant/runtime/credential_proxy.dart';

/// A stand-in provider that records what it was sent.
class _Upstream {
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
      request.response.headers.contentType = ContentType.json;
      request.response.write('{"ok":true}');
      await request.response.close();
    });
  }

  Uri get base => Uri.parse('http://127.0.0.1:${server.port}/v1');
  Future<void> stop() => server.close(force: true);
}

void main() {
  late _Upstream upstream;

  setUp(() async {
    upstream = _Upstream();
    await upstream.start();
  });
  tearDown(() => upstream.stop());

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
}
