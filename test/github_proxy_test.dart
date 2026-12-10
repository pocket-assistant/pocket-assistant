import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pocketassistant/connectors/github_proxy.dart';
import 'package:pocketassistant/connectors/github_proxy_cert.dart';
import 'package:pocketassistant/runtime/runtime_layout.dart';

/// A small upstream that records what the proxy sent it.
class _Upstream {
  late HttpServer server;
  final requests = <({String method, String path, String query, String? auth})>[];
  Future<void> Function(HttpRequest request)? handler;

  Future<void> start() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      final body = await utf8.decodeStream(request);
      requests.add((
        method: request.method,
        path: request.uri.path,
        query: request.uri.query,
        auth: request.headers.value(HttpHeaders.authorizationHeader),
      ));
      if (handler != null) {
        await handler!(request);
      } else {
        request.response.headers.contentType = ContentType.json;
        request.response.write(body.isEmpty ? '{"ok":true}' : body);
        await request.response.close();
      }
    });
  }

  Uri get base => Uri.parse('http://127.0.0.1:${server.port}');
  Future<void> stop() => server.close(force: true);
}

void main() {
  late _Upstream git;
  late _Upstream api;
  late GitHubProxy proxy;

  setUp(() async {
    git = _Upstream();
    api = _Upstream();
    await git.start();
    await api.start();
    proxy = GitHubProxy(
      tokenProvider: ({bool forceRefresh = false}) async => 'real-token',
      gitUpstream: git.base,
      apiUpstream: api.base,
      uploadsUpstream: api.base,
    );
    await proxy.start();
  });
  tearDown(() async {
    await proxy.stop();
    await git.stop();
    await api.stop();
  });

  test('git is rewritten, authenticated with Basic, and streamed back', () async {
    final client = HttpClient();
    final request = await client.getUrl(
      Uri.parse('${proxy.gitBaseUrl}/owner/repo.git/info/refs?service=git-upload-pack'),
    );
    request.headers.set(HttpHeaders.authorizationHeader, 'Bearer ${proxy.launchToken}');
    final response = await request.close();
    final body = await utf8.decodeStream(response);

    expect(response.statusCode, HttpStatus.ok);
    expect(body, '{"ok":true}');
    expect(git.requests.single.path, '/owner/repo.git/info/refs');
    expect(git.requests.single.query, 'service=git-upload-pack');
    final expected = 'Basic ${base64Encode(utf8.encode('x-access-token:real-token'))}';
    expect(git.requests.single.auth, expected);
    client.close(force: true);
  });

  test('git without the launch token is rejected before the upstream', () async {
    final client = HttpClient();
    final request = await client.getUrl(Uri.parse('${proxy.gitBaseUrl}/owner/repo.git/info/refs'));
    final response = await request.close();
    await response.drain<void>();

    expect(response.statusCode, HttpStatus.unauthorized);
    expect(git.requests, isEmpty);
    client.close(force: true);
  });

  test('gh paths map to the API and replace the launch token', () async {
    final context = SecurityContext()
      ..setTrustedCertificatesBytes(utf8.encode(githubProxyCertificate));
    final client = HttpClient(context: context);
    final request = await client.getUrl(Uri.parse('https://${proxy.apiHost}/api/v3/user'));
    request.headers.set(HttpHeaders.authorizationHeader, 'token ${proxy.launchToken}');
    final response = await request.close();
    final body = await utf8.decodeStream(response);

    expect(response.statusCode, HttpStatus.ok);
    expect(body, '{"ok":true}');
    expect(api.requests.single.path, '/user');
    expect(api.requests.single.auth, 'token real-token');
    client.close(force: true);
  });

  test('a 401 refreshes the token and retries once', () async {
    api.handler = (request) async {
      final auth = request.headers.value(HttpHeaders.authorizationHeader);
      if (auth == 'token old') {
        request.response.statusCode = HttpStatus.unauthorized;
        request.response.write('{"message":"expired"}');
      } else {
        request.response.headers.contentType = ContentType.json;
        request.response.write('{"login":"new"}');
      }
      await request.response.close();
    };
    var calls = 0;
    final fresh = GitHubProxy(
      tokenProvider: ({bool forceRefresh = false}) async {
        calls++;
        return forceRefresh ? 'new' : 'old';
      },
      gitUpstream: git.base,
      apiUpstream: api.base,
    );
    await fresh.start();
    addTearDown(fresh.stop);

    final context = SecurityContext()
      ..setTrustedCertificatesBytes(utf8.encode(githubProxyCertificate));
    final client = HttpClient(context: context);
    final request = await client.getUrl(Uri.parse('https://${fresh.apiHost}/api/v3/user'));
    request.headers.set(HttpHeaders.authorizationHeader, 'token ${fresh.launchToken}');
    final response = await request.close();
    final body = await utf8.decodeStream(response);

    expect(response.statusCode, HttpStatus.ok);
    expect(body, '{"login":"new"}');
    expect(api.requests.last.auth, 'token new');
    expect(calls, 2);
    client.close(force: true);
  });

  test('installs a git config and environment that carry only the launch token', () {
    final layoutDir = Directory.systemTemp.createTempSync('github-proxy-');
    addTearDown(() => layoutDir.deleteSync(recursive: true));
    Directory('${layoutDir.path}/rootfs').createSync(recursive: true);
    final layout = RuntimeLayout(dataDir: layoutDir, nativeLibraryDir: '/libs');

    proxy.install(layout);

    final config = File('${layout.rootfs}/root/.gitconfig').readAsStringSync();
    expect(config, contains('insteadOf = https://github.com/'));
    expect(config, contains(proxy.gitBaseUrl));
    expect(config, contains('Bearer ${proxy.launchToken}'));
    expect(config, isNot(contains('real-token')));
    expect(File('${layout.rootfs}/root/.pocket/gh-cert.pem').existsSync(), isTrue);
    expect(proxy.environment['GH_HOST'], proxy.apiHost);
    expect(proxy.environment['GH_ENTERPRISE_TOKEN'], proxy.launchToken);
    expect(proxy.environment['SSL_CERT_FILE'], '/root/.pocket/gh-cert.pem');
  });
}
