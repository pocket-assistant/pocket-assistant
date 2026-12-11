import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

/// A loopback reverse proxy for one MCP server.
///
/// The guest has historically reached providers and GitHub through app-owned
/// proxies; MCP was the one external call it made directly. When that failed,
/// both Nango servers vanished and nothing could diagnose it. Pi now talks to
/// this proxy, and the app adds the session token and makes the upstream call.
class McpProxy {
  McpProxy({required this.target, required this.token});

  final Uri target;
  final String token;

  static const _connectTimeout = Duration(seconds: 10);
  static const _headerTimeout = Duration(seconds: 20);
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

  HttpServer? _server;

  bool get isRunning => _server != null;

  /// The URL Pi is given. It preserves the target path so the MCP client uses
  /// the same endpoint shape as Nango returns.
  String get url {
    final server = _server;
    if (server == null) throw StateError('MCP proxy is not running');
    final path = target.path.isEmpty ? '/' : target.path;
    final query = target.hasQuery ? '?${target.query}' : '';
    return 'http://127.0.0.1:${server.port}$path$query';
  }

  Future<void> start() async {
    if (_server != null) return;
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server!.listen(_handle, onError: (_) {});
  }

  Future<void> stop() async {
    await _server?.close(force: true);
    _server = null;
  }

  Future<void> _handle(HttpRequest request) async {
    final client = HttpClient()..connectionTimeout = _connectTimeout;
    var started = false;
    try {
      final upstream = await client
          .openUrl(request.method, target)
          .timeout(_connectTimeout);
      request.headers.forEach((name, values) {
        if (_hopByHop.contains(name.toLowerCase())) return;
        for (final value in values) {
          upstream.headers.add(name, value);
        }
      });
      upstream.headers
        ..set(HttpHeaders.authorizationHeader, 'Bearer $token')
        ..set(HttpHeaders.connectionHeader, 'close');

      final body = await request.fold<List<int>>(<int>[], (all, chunk) => all..addAll(chunk));
      if (body.isNotEmpty) {
        upstream.contentLength = body.length;
        upstream.add(body);
      }

      final response = await upstream.close().timeout(_headerTimeout);
      request.response.statusCode = response.statusCode;
      started = true;
      response.headers.forEach((name, values) {
        final lower = name.toLowerCase();
        if (lower == 'transfer-encoding' ||
            lower == 'content-length' ||
            lower == 'connection') {
          return;
        }
        for (final value in values) {
          request.response.headers.add(name, value);
        }
      });
      await request.response.addStream(response);
      await request.response.close();
    } catch (e) {
      debugPrint('mcp proxy: $e');
      if (!started) {
        request.response.statusCode = HttpStatus.badGateway;
        request.response.headers.contentType = ContentType.json;
        request.response.write(jsonEncode({
          'error': {'type': 'mcp_proxy', 'message': '$e'},
        }));
      }
      try {
        await request.response.close();
      } on Object {
        // The guest may already be gone.
      }
    } finally {
      client.close(force: true);
    }
  }
}
