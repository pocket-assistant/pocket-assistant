import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pocketassistant/tasks/task_model_client.dart';

void main() {
  late HttpServer server;

  setUp(() async {
    // flutter_test blocks real HTTP with an HttpClient that answers 400.
    HttpOverrides.global = null;
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  });
  tearDown(() async {
    await server.close(force: true);
  });

  String baseUrl() => 'http://${server.address.host}:${server.port}/v1';

  Future<String?> call(
    OpenAiCompatibleClient client, {
    Duration timeout = const Duration(seconds: 2),
  }) => client.complete(
    baseUrl: baseUrl(),
    apiKey: 'test-key',
    model: 'fast-model',
    prompt: 'Name this task',
    timeout: timeout,
  );

  test('posts a chat completion and reads the first message', () async {
    String? path;
    String? auth;
    Map<String, Object?>? body;
    server.listen((request) async {
      path = request.uri.path;
      auth = request.headers.value(HttpHeaders.authorizationHeader);
      body = jsonDecode(
        await utf8.decoder.bind(request).join(),
      ) as Map<String, Object?>;
      request.response.headers.contentType = ContentType.json;
      request.response.write(
        jsonEncode({
          'choices': [
            {
              'message': {'content': '  Plan the Trip  '},
            },
          ],
        }),
      );
      await request.response.close();
    });

    final answer = await call(OpenAiCompatibleClient());

    expect(answer, 'Plan the Trip');
    expect(path, '/v1/chat/completions');
    expect(auth, 'Bearer test-key');
    expect(body!['model'], 'fast-model');
    expect(body!['stream'], isFalse);
  });

  test('a non-200 answer is null', () async {
    server.listen((request) async {
      request.response.statusCode = HttpStatus.unauthorized;
      await request.response.close();
    });

    expect(await call(OpenAiCompatibleClient()), isNull);
  });

  test('empty content is null', () async {
    server.listen((request) async {
      request.response.headers.contentType = ContentType.json;
      request.response.write(
        jsonEncode({
          'choices': [
            {
              'message': {'content': '   '},
            },
          ],
        }),
      );
      await request.response.close();
    });

    expect(await call(OpenAiCompatibleClient()), isNull);
  });

  test('a hanging server times out to null', () async {
    server.listen((request) async {
      // No response and no close: the client's timeout is the only way out.
      await request.response.done;
    });

    expect(
      await call(
        OpenAiCompatibleClient(),
        timeout: const Duration(milliseconds: 150),
      ),
      isNull,
    );
  });
}
