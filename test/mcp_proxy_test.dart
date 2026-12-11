import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pocketassistant/connectors/mcp_proxy.dart';

void main() {
  test('forwards an MCP request and replaces the guest token', () async {
    final target = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    String? authorization;
    String? body;
    target.listen((request) async {
      authorization = request.headers.value(HttpHeaders.authorizationHeader);
      body = await utf8.decodeStream(request);
      request.response.write('ok');
      await request.response.close();
    });
    final proxy = McpProxy(
      target: Uri.parse('http://127.0.0.1:${target.port}/mcp'),
      token: 'nango-session-token',
    );
    addTearDown(() async {
      await proxy.stop();
      await target.close(force: true);
    });
    await proxy.start();

    final client = HttpClient();
    addTearDown(() => client.close(force: true));
    final request = await client.postUrl(Uri.parse(proxy.url));
    request.headers.set(HttpHeaders.authorizationHeader, 'Bearer guest-token');
    request.write('{"jsonrpc":"2.0"}');
    final response = await request.close();
    final text = await utf8.decodeStream(response);

    expect(text, 'ok');
    expect(authorization, 'Bearer nango-session-token');
    expect(body, contains('jsonrpc'));
  });
}