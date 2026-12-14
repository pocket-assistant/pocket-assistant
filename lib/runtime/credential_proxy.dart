import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../perf/perf_log.dart';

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

  static const _connectTimeout = Duration(seconds: 30);
  static const _headerTimeout = Duration(seconds: 60);
  static const _retryDelay = Duration(milliseconds: 400);
  static const _attempts = 2;

  /// Hop-by-hop headers describe the connection, not the request; forwarding
  /// them lets the guest's transfer encoding leak into the provider request.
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

  /// e.g. https://opencode.ai/inference/go/openai/v1
  final Uri upstreamBaseUrl;
  final String apiKey;

  /// What Pi is given instead of the key; the value is irrelevant, its presence
  /// is what makes Pi treat the provider as authenticated.
  final String placeholder;

  HttpServer? _server;

  int get port {
    final server = _server;
    if (server == null) throw StateError('proxy is not running');
    return server.port;
  }

  /// The base URL Pi should use: `http://127.0.0.1:<port>/v1`.
  String get baseUrl => 'http://127.0.0.1:$port/v1';

  Future<void> start() async {
    if (_server != null) return;
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server!.listen(_handle, onError: (_) {});
  }

  Future<void> stop() async {
    await _server?.close(force: true);
    _server = null;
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
    var started = false;
    HttpClient? client;
    // The only place the app sees the model request itself. This clocks time to
    // response headers, which is earlier than the first token; rpc_harness
    // measures the delta the user actually waits for.
    final clock = Stopwatch()..start();
    int? headersMs;
    int? status;
    try {
      if (request.headers.value(HttpHeaders.authorizationHeader) != 'Bearer $placeholder') {
        status = HttpStatus.unauthorized;
        request.response.statusCode = HttpStatus.unauthorized;
        request.response.headers.contentType = ContentType.json;
        request.response.write(jsonEncode({
          'error': {'type': 'proxy_auth', 'message': 'unauthorized'},
        }));
        await request.response.close();
        return;
      }

      final target = targetFor(request.uri.path, request.uri.query);
      final body = await request.fold<List<int>>(<int>[], (all, chunk) => all..addAll(chunk));
      final sent = await _send(request, target, body);
      client = sent.client;

      request.response.statusCode = sent.response.statusCode;
      status = sent.response.statusCode;
      headersMs = clock.elapsedMilliseconds;
      started = true;
      sent.response.headers.forEach((name, values) {
        final lower = name.toLowerCase();
        if (lower == 'transfer-encoding' || lower == 'content-length' || lower == 'connection') {
          return;
        }
        for (final value in values) {
          request.response.headers.add(name, value);
        }
      });
      await request.response.addStream(sent.response);
      await request.response.close();
    } catch (e) {
      // A provider connection can fail before the first byte; retry once with a
      // fresh connection, then say something a person can act on. BoringSSL's
      // BAD_RECORD_MAC on mobile networks is exactly this case.
      debugPrint('credential proxy: $e');
      if (!started) {
        request.response.statusCode = HttpStatus.badGateway;
        request.response.headers.contentType = ContentType.json;
        request.response.write(jsonEncode({
          'error': {'type': 'proxy_error', 'message': _messageFor(e)},
        }));
      }
      try {
        await request.response.close();
      } on Object {
        // The guest may already be gone; there is nobody left to tell.
      }
    } finally {
      client?.close(force: true);
      PerfLog.span(
        'model',
        'request',
        ms: clock.elapsedMilliseconds,
        meta: {
          'path': request.uri.path,
          'status': status ?? 0,
          'headersMs': headersMs ?? -1,
        },
      );
    }
  }

  /// A connection per attempt. Keep-alive reuse would make one corrupted TLS
  /// session poison every later turn; chat requests are infrequent enough that
  /// a new connection costs nothing noticeable.
  Future<({HttpClient client, HttpClientResponse response})> _send(
    HttpRequest request,
    Uri target,
    List<int> body,
  ) async {
    Object? last;
    for (var attempt = 0; attempt < _attempts; attempt++) {
      final client = HttpClient()..connectionTimeout = _connectTimeout;
      try {
        final upstream = await client.openUrl(request.method, target).timeout(_connectTimeout);
        _copyHeaders(request, upstream);
        upstream.headers.set(HttpHeaders.authorizationHeader, 'Bearer $apiKey');
        upstream.headers.set(HttpHeaders.connectionHeader, 'close');
        if (body.isNotEmpty) {
          upstream.contentLength = body.length;
          upstream.add(body);
        }

        final response = await upstream.close().timeout(_headerTimeout);
        if (attempt < _attempts - 1 && _transientStatus(response.statusCode)) {
          try {
            await response.drain<void>();
          } on Object {
            // The status is what matters; the body is being thrown away.
          }
          client.close(force: true);
          await Future<void>.delayed(_retryDelay);
          continue;
        }
        return (client: client, response: response);
      } on Object catch (e) {
        last = e;
        client.close(force: true);
        if (attempt == _attempts - 1 || !_retryable(e)) rethrow;
        await Future<void>.delayed(_retryDelay);
      }
    }
    throw last!;
  }

  void _copyHeaders(HttpRequest request, HttpClientRequest upstream) {
    request.headers.forEach((name, values) {
      if (_hopByHop.contains(name.toLowerCase())) return;
      for (final value in values) {
        upstream.headers.add(name, value);
      }
    });
  }

  static bool _retryable(Object error) =>
      error is SocketException ||
      error is HandshakeException ||
      error is HttpException ||
      error is TimeoutException;

  static bool _transientStatus(int status) =>
      status == HttpStatus.badGateway ||
      status == HttpStatus.serviceUnavailable ||
      status == HttpStatus.gatewayTimeout;

  static String _messageFor(Object error) {
    if (error is TimeoutException) {
      return 'The provider took too long to answer. Try again.';
    }
    if (error is HandshakeException) {
      return 'The secure connection to the provider failed. Check your network and try again.';
    }
    if (error is SocketException) {
      return 'Could not reach the provider. Check your network and try again.';
    }
    return 'The provider connection failed. Check your network and try again.';
  }
}
