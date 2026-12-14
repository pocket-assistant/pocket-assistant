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
    final usage = _UsageTap();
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
      final sent = await _send(request, target, _askForUsage(request.uri.path, body));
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
      // The provider's token counts ride on the body, so the stream is tapped
      // as it passes through: buffering it would make the turn look frozen.
      await request.response.addStream(
        sent.response.map((chunk) {
          usage.add(chunk);
          return chunk;
        }),
      );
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
          ...usage.counts(),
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

  /// OpenAI-compatible providers only report token counts in a stream when the
  /// request asks for the final usage event. Only a streaming chat completion
  /// is touched, and only to add the one field; every other body is forwarded
  /// byte for byte.
  static List<int> _askForUsage(String path, List<int> body) {
    if (body.isEmpty || !path.endsWith('/chat/completions')) return body;
    Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(body));
    } on FormatException {
      return body;
    }
    if (decoded is! Map<String, Object?> || decoded['stream'] != true) {
      return body;
    }
    final options = decoded['stream_options'];
    if (options is Map && options['include_usage'] == true) return body;
    final merged = <String, Object?>{
      if (options is Map)
        for (final entry in options.entries) '${entry.key}': entry.value,
      'include_usage': true,
    };
    decoded['stream_options'] = merged;
    return utf8.encode(jsonEncode(decoded));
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

/// Pulls the provider's token counts out of a response body as it is forwarded.
///
/// Only the tail is kept: a completion body is one JSON object and an SSE
/// stream puts `usage` in its final event, so the megabytes before it are not
/// worth holding. The prompt itself never leaves this buffer.
class _UsageTap {
  static const _maxBytes = 64 * 1024;
  final List<int> _tail = <int>[];

  void add(List<int> bytes) {
    _tail.addAll(bytes);
    if (_tail.length > _maxBytes) {
      _tail.removeRange(0, _tail.length - _maxBytes);
    }
  }

  /// `promptTokens`, `completionTokens` and `cachedTokens` when the provider
  /// sent a usage object; empty otherwise.
  Map<String, int> counts() {
    final usage = _usageObject(utf8.decode(_tail, allowMalformed: true));
    if (usage == null) return const {};
    int? number(Object? value) => value is num ? value.toInt() : null;
    final details = usage['prompt_tokens_details'];
    final prompt = number(usage['prompt_tokens']);
    final completion = number(usage['completion_tokens']);
    final cached =
        number(details is Map ? details['cached_tokens'] : null) ??
        number(usage['cached_tokens']);
    return {
      'promptTokens': ?prompt,
      'completionTokens': ?completion,
      'cachedTokens': ?cached,
    };
  }

  /// The last `"usage"` object in the text. Brace matching skips strings, so a
  /// nested `prompt_tokens_details` and any quote in the content stay intact.
  static Map<String, Object?>? _usageObject(String text) {
    final start = text.lastIndexOf('"usage"');
    if (start < 0) return null;
    var index = text.indexOf('{', start);
    if (index < 0) return null;
    final open = index;
    var depth = 0;
    var inString = false;
    var escaped = false;
    for (; index < text.length; index++) {
      final char = text[index];
      if (inString) {
        if (escaped) {
          escaped = false;
        } else if (char == r'\') {
          escaped = true;
        } else if (char == '"') {
          inString = false;
        }
      } else if (char == '"') {
        inString = true;
      } else if (char == '{') {
        depth++;
      } else if (char == '}') {
        depth--;
        if (depth == 0) {
          try {
            final decoded = jsonDecode(text.substring(open, index + 1));
            return decoded is Map
                ? decoded.map((key, value) => MapEntry('$key', value))
                : null;
          } on FormatException {
            return null;
          }
        }
      }
    }
    return null;
  }
}
