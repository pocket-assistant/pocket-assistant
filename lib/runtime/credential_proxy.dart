import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

/// An HTTP proxy on loopback that holds the provider key.
///
/// The guest runs with the phone's network stack (PRoot binds nothing away), so
/// `127.0.0.1` is reachable from inside the rootfs. That is the whole trick: Pi
/// is pointed at this proxy instead of the provider, is given a placeholder key,
/// and every request leaves with the real `Authorization` header added here.
///
/// The model's environment therefore never contains a usable credential, and a
/// prompt-injected `env` prints nothing worth stealing.
class CredentialProxy {
  CredentialProxy({
    required this.upstreamBaseUrl,
    required this.apiKey,
    String? placeholder,
  }) : placeholder = placeholder ?? _newToken();

  /// The launch token Pi must present. It is written into the guest environment,
  /// so another app on the phone cannot call the proxy even if it finds the port.
  static String _newToken() {
    final random = Random.secure();
    final bytes = List<int>.generate(24, (_) => random.nextInt(256));
    return base64UrlEncode(bytes);
  }

  /// e.g. https://opencode.ai/inference/go/openai/v1
  final Uri upstreamBaseUrl;
  final String apiKey;

  /// What Pi is given instead of the key; the value is irrelevant, its presence
  /// is what makes Pi treat the provider as authenticated.
  final String placeholder;

  HttpServer? _server;
  final HttpClient _client = HttpClient();

  int get port {
    final server = _server;
    if (server == null) throw StateError('proxy is not running');
    return server.port;
  }

  /// The base URL Pi should use: ``http://127.0.0.1:<port>/v1``.
  String get baseUrl => 'http://127.0.0.1:$port/v1';

  Future<void> start() async {
    if (_server != null) return;
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server!.listen(_handle, onError: (_) {});
  }

  Future<void> stop() async {
    await _server?.close(force: true);
    _server = null;
    _client.close(force: true);
  }

  /// Maps an incoming path onto the upstream base. Pi calls
  /// `/v1/chat/completions`; the upstream base already ends in `/v1`.
  Uri targetFor(String path, String query) {
    final basePath = upstreamBaseUrl.path.replaceAll(RegExp(r'/+$'), '');
    var suffix = path;
    if (suffix.startsWith('/v1')) suffix = suffix.substring(3);
    if (!suffix.startsWith('/')) suffix = '/$suffix';
    return upstreamBaseUrl.replace(
      path: '$basePath$suffix',
      query: query.isEmpty ? null : query,
    );
  }

  Future<void> _handle(HttpRequest request) async {
    try {
      if (request.headers.value(HttpHeaders.authorizationHeader) != 'Bearer $placeholder') {
        request.response.statusCode = HttpStatus.unauthorized;
        request.response.headers.contentType = ContentType.json;
        request.response.write(jsonEncode({
          'error': {'type': 'proxy_auth', 'message': 'unauthorized'},
        }));
        await request.response.close();
        return;
      }
      final target = targetFor(request.uri.path, request.uri.query);
      final upstream = await _client.openUrl(request.method, target);

      // Copy everything except the hop-by-hop header this proxy owns.
      request.headers.forEach((name, values) {
        final lower = name.toLowerCase();
        if (lower == 'authorization' || lower == 'host' || lower == 'content-length') return;
        for (final value in values) {
          upstream.headers.add(name, value);
        }
      });
      upstream.headers.set(HttpHeaders.authorizationHeader, 'Bearer $apiKey');

      final body = await request.fold<List<int>>(<int>[], (all, chunk) => all..addAll(chunk));
      if (body.isNotEmpty) upstream.add(body);

      final response = await upstream.close();
      request.response.statusCode = response.statusCode;
      response.headers.forEach((name, values) {
        final lower = name.toLowerCase();
        if (lower == 'transfer-encoding' || lower == 'content-length' || lower == 'connection') return;
        for (final value in values) {
          request.response.headers.add(name, value);
        }
      });
      await request.response.addStream(response);
      await request.response.close();
    } catch (e) {
      // The guest sees a proxy failure, not a provider failure; say which.
      final message = jsonEncode({
        'error': {
          'type': 'proxy_error',
          'message': e.toString(),
        },
      });
      request.response.statusCode = HttpStatus.badGateway;
      request.response.headers.contentType = ContentType.json;
      request.response.write(message);
      await request.response.close();
    }
  }
}
