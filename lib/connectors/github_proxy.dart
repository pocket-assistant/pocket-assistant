import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../runtime/runtime_layout.dart';
import 'connector_settings.dart';
import 'github_proxy_cert.dart';
import 'nango_client.dart';

typedef GitHubTokenProvider = Future<String> Function({bool forceRefresh});

enum _GitHubAuth { basic, token }

/// A loopback proxy that lets the guest use git and gh without holding the
/// GitHub token.
///
/// git is rewritten to the HTTP listener by a generated .gitconfig. gh is
/// pointed at the HTTPS listener with GH_HOST, so it believes it is talking to a
/// GitHub Enterprise instance. Both present a random per-launch token; the real
/// token is added only on the way upstream.
class GitHubProxy {
  GitHubProxy({
    required this.tokenProvider,
    Uri? gitUpstream,
    Uri? apiUpstream,
    Uri? uploadsUpstream,
    String? launchToken,
    HttpClient Function()? httpFactory,
    this.onDispose,
  })  : gitUpstream = gitUpstream ?? Uri.parse('https://github.com'),
        apiUpstream = apiUpstream ?? Uri.parse('https://api.github.com'),
        uploadsUpstream = uploadsUpstream ?? Uri.parse('https://uploads.github.com'),
        launchToken = launchToken ?? _newToken(),
        _httpFactory = httpFactory ?? HttpClient.new;

  static const _connectTimeout = Duration(seconds: 30);
  static const _headerTimeout = Duration(seconds: 60);
  static const _retryDelay = Duration(milliseconds: 400);
  static const _maxReplayBytes = 1024 * 1024;

  static const _hopByHop = {
    'authorization',
    'host',
    'content-length',
    'transfer-encoding',
    'connection',
    'keep-alive',
    'proxy-connection',
    'te',
    'trailer',
    'upgrade',
  };

  final GitHubTokenProvider tokenProvider;
  final Uri gitUpstream;
  final Uri apiUpstream;
  final Uri uploadsUpstream;
  final String launchToken;
  final HttpClient Function() _httpFactory;
  final Future<void> Function()? onDispose;

  HttpServer? _gitServer;
  HttpServer? _apiServer;
  String? _cachedToken;

  String? get _gitHost {
    final server = _gitServer;
    return server == null ? null : '127.0.0.1:${server.port}';
  }

  String get apiHost => '127.0.0.1:${_apiServer!.port}';

  /// The URL git is rewritten to; tests use it directly.
  String get gitBaseUrl => 'http://${_gitHost!}/github';

  int get gitPort => _gitServer!.port;

  static String _newToken() {
    final random = Random.secure();
    final bytes = List<int>.generate(24, (_) => random.nextInt(256));
    return base64UrlEncode(bytes);
  }

  /// Finds the first GitHub connection and starts a proxy for it. One account in
  /// v1; a null result means there is no connection or Nango could not be read.
  static Future<GitHubProxy?> forConnectors(
    ConnectorSettings settings,
    RuntimeLayout layout,
  ) async {
    final client = await settings.client();
    if (client == null) return null;
    GitHubProxy? proxy;
    try {
      final connections = await client.connections();
      NangoConnection? github;
      for (final connection in connections) {
        if (connection.providerConfigKey == 'github') {
          github = connection;
          break;
        }
      }
      if (github == null) {
        client.close();
        return null;
      }
      final connection = github;
      proxy = GitHubProxy(
        tokenProvider: ({bool forceRefresh = false}) => client.connectionToken(
          'github',
          connection.id,
          forceRefresh: forceRefresh,
        ),
        onDispose: () async => client.close(),
      );
      await proxy.start();
      proxy.install(layout);
      return proxy;
    } catch (e) {
      debugPrint('github proxy: could not start: $e');
      if (proxy == null) {
        client.close();
      } else {
        await proxy.stop();
      }
      return null;
    }
  }

  Future<void> start() async {
    if (_gitServer != null) return;
    _gitServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _gitServer!.listen(_handleGit, onError: (_) {});

    final context = SecurityContext()
      ..useCertificateChainBytes(utf8.encode(githubProxyCertificate))
      ..usePrivateKeyBytes(utf8.encode(githubProxyKey))
      ..setAlpnProtocols(['http/1.1'], true);
    _apiServer = await HttpServer.bindSecure(InternetAddress.loopbackIPv4, 0, context);
    _apiServer!.listen(_handleApi, onError: (_) {});
  }

  Future<void> stop() async {
    await _gitServer?.close(force: true);
    _gitServer = null;
    await _apiServer?.close(force: true);
    _apiServer = null;
    await onDispose?.call();
  }

  /// Environment Pi and its shell inherit. GH_HOST is an enterprise host, which
  /// is why gh uses GH_ENTERPRISE_TOKEN; both tokens here are the launch token.
  ///
  /// Only gh needs the certificate: git is rewritten to the plain-HTTP proxy in
  /// .gitconfig, so a CA there is both unnecessary and a trap — once the proxy
  /// is cleared the file is gone and every git command dies with "Problem with
  /// the SSL CA cert" instead of falling back to the system store.
  Map<String, String> get environment => {
        'GH_HOST': apiHost,
        'GH_ENTERPRISE_TOKEN': launchToken,
        'SSL_CERT_FILE': '/root/.pocket/gh-cert.pem',
      };

  String get gitConfig => '''
# pocket-assistant-git-proxy
[url "http://${_gitHost!}/github/"]
    insteadOf = https://github.com/
    insteadOf = git@github.com:
[http "http://${_gitHost!}/github/"]
    extraHeader = Authorization: Bearer $launchToken
[user]
    name = Pocket Assistant
    email = pocket-assistant@users.noreply.github.com
''';

  /// Writes the git config and the public certificate into the guest. The key
  /// stays in the app.
  void install(RuntimeLayout layout) {
    final pocket = Directory('${layout.rootfs}/root/.pocket')..createSync(recursive: true);
    File('${pocket.path}/gh-cert.pem').writeAsStringSync(githubProxyCertificate);
    File('${layout.rootfs}/root/.gitconfig').writeAsStringSync(gitConfig);
    Directory('${layout.rootfs}/root/.config/gh').createSync(recursive: true);
  }

  /// Removes only files this app wrote. A user's own git config is untouched.
  static void clear(RuntimeLayout layout) {
    final config = File('${layout.rootfs}/root/.gitconfig');
    if (config.existsSync() && config.readAsStringSync().contains('pocket-assistant-git-proxy')) {
      config.deleteSync();
    }
    final cert = File('${layout.rootfs}/root/.pocket/gh-cert.pem');
    if (cert.existsSync()) cert.deleteSync();
  }

  Future<void> _handleGit(HttpRequest request) async {
    if (request.headers.value(HttpHeaders.authorizationHeader) != 'Bearer $launchToken') {
      await _error(request, HttpStatus.unauthorized, 'proxy_auth', 'unauthorized');
      return;
    }
    if (!request.uri.path.startsWith('/github/')) {
      await _error(request, HttpStatus.notFound, 'path', 'unknown git path');
      return;
    }
    final target = _join(
      gitUpstream,
      request.uri.path.substring('/github'.length),
      request.uri.query,
    );
    await _forward(request, target, _GitHubAuth.basic);
  }

  Future<void> _handleApi(HttpRequest request) async {
    final header = request.headers.value(HttpHeaders.authorizationHeader) ?? '';
    if (header != 'token $launchToken' && header != 'Bearer $launchToken') {
      await _error(request, HttpStatus.unauthorized, 'proxy_auth', 'unauthorized');
      return;
    }
    final route = _apiRoute(request.uri.path, request.uri.query);
    await _forward(request, route.uri, route.auth);
  }

  ({Uri uri, _GitHubAuth auth}) _apiRoute(String path, String query) {
    if (path == '/api/v3/graphql') {
      return (uri: _join(apiUpstream, '/graphql', query), auth: _GitHubAuth.token);
    }
    if (path.startsWith('/api/v3')) {
      return (uri: _join(apiUpstream, path.substring('/api/v3'.length), query), auth: _GitHubAuth.token);
    }
    if (path == '/api/graphql') {
      return (uri: _join(apiUpstream, '/graphql', query), auth: _GitHubAuth.token);
    }
    if (path.startsWith('/api/uploads')) {
      return (uri: _join(uploadsUpstream, path.substring('/api/uploads'.length), query), auth: _GitHubAuth.token);
    }
    if (path.startsWith('/api/')) {
      return (uri: _join(apiUpstream, path.substring('/api'.length), query), auth: _GitHubAuth.token);
    }
    // gh's own git traffic uses the same host and port.
    return (uri: _join(gitUpstream, path, query), auth: _GitHubAuth.basic);
  }

  Uri _join(Uri base, String path, String query) {
    var suffix = path;
    if (!suffix.startsWith('/')) suffix = '/$suffix';
    return base.replace(
      path: '${base.path}$suffix',
      query: query.isEmpty ? null : query,
    );
  }

  Future<void> _forward(HttpRequest request, Uri target, _GitHubAuth auth) async {
    var started = false;
    HttpClient? client;
    try {
      List<int>? body;
      if (request.method != 'GET' &&
          request.method != 'HEAD' &&
          request.contentLength >= 0 &&
          request.contentLength <= _maxReplayBytes) {
        body = await request.fold<List<int>>(<int>[], (all, chunk) => all..addAll(chunk));
      }

      var token = await _token();
      for (var attempt = 0; attempt < 2; attempt++) {
        final active = _httpFactory()
          ..connectionTimeout = _connectTimeout
          ..autoUncompress = false;
        try {
          final upstream = await active.openUrl(request.method, target).timeout(_connectTimeout);
          _copyHeaders(request, upstream);
          _setAuth(upstream, auth, token);
          upstream.headers.set(HttpHeaders.connectionHeader, 'close');
          if (body != null) {
            upstream.contentLength = body.length;
            upstream.add(body);
          } else if (request.method == 'GET' || request.method == 'HEAD' || request.contentLength == 0) {
            upstream.contentLength = 0;
          } else if (request.contentLength >= 0) {
            upstream.contentLength = request.contentLength;
            await upstream.addStream(request);
          } else {
            await upstream.addStream(request);
          }

          final response = await upstream.close().timeout(_headerTimeout);
          final replayable = body != null || request.method == 'GET' || request.method == 'HEAD';
          if (response.statusCode == HttpStatus.unauthorized) {
            _cachedToken = null;
            if (attempt == 0 && replayable) {
              try {
                await response.drain<void>();
              } on Object {
                // The status is what matters; the body is discarded.
              }
              active.close(force: true);
              token = await _token(forceRefresh: true);
              continue;
            }
          }

          client = active;
          started = true;
          request.response.statusCode = response.statusCode;
          response.headers.forEach((name, values) {
            final lower = name.toLowerCase();
            if (lower == 'content-length' || lower == 'transfer-encoding' || lower == 'connection') {
              return;
            }
            for (final value in values) {
              request.response.headers.add(name, value);
            }
          });
          await request.response.addStream(response);
          await request.response.close();
          return;
        } on Object catch (e) {
          active.close(force: true);
          if (attempt == 1 || !_retryable(e) || (request.method != 'GET' && request.method != 'HEAD' && body == null)) {
            rethrow;
          }
          await Future<void>.delayed(_retryDelay);
        }
      }
    } catch (e) {
      debugPrint('github proxy: $e');
      if (!started) {
        await _error(request, HttpStatus.badGateway, 'proxy_error', 'GitHub connection failed. Try again.');
      } else {
        try {
          await request.response.close();
        } on Object {
          // Nothing left to tell.
        }
      }
    } finally {
      client?.close(force: true);
    }
  }

  Future<String> _token({bool forceRefresh = false}) async {
    if (!forceRefresh && _cachedToken != null) return _cachedToken!;
    final value = await tokenProvider(forceRefresh: forceRefresh);
    _cachedToken = value;
    return value;
  }

  void _copyHeaders(HttpRequest request, HttpClientRequest upstream) {
    request.headers.forEach((name, values) {
      if (_hopByHop.contains(name.toLowerCase())) return;
      for (final value in values) {
        upstream.headers.add(name, value);
      }
    });
  }

  void _setAuth(HttpClientRequest upstream, _GitHubAuth auth, String token) {
    upstream.headers.set(
      HttpHeaders.authorizationHeader,
      auth == _GitHubAuth.basic
          ? 'Basic ${base64Encode(utf8.encode('x-access-token:$token'))}'
          : 'token $token',
    );
  }

  static bool _retryable(Object error) =>
      error is SocketException ||
      error is HandshakeException ||
      error is HttpException ||
      error is TimeoutException;

  static Future<void> _error(HttpRequest request, int status, String type, String message) async {
    request.response.statusCode = status;
    request.response.headers.contentType = ContentType.json;
    request.response.write(jsonEncode({
      'error': {'type': type, 'message': message},
    }));
    await request.response.close();
  }
}
