import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

/// A tiny HTTP forward proxy for apt during the opt-in install.
///
/// The guest's DNS is the least reliable part of the phone's network setup, and
/// apt only needs the Ubuntu archive. Sending apt through the app means the
/// request is resolved and fetched by Android, the same path the rest of the app
/// already uses.
class AptProxy {
  AptProxy({this.mirror, HttpClient Function()? httpFactory})
      : _httpFactory = httpFactory ?? HttpClient.new;

  static const _allowedHosts = {
    'ports.ubuntu.com',
    'security.ubuntu.com',
    'archive.ubuntu.com',
  };

  final Uri? mirror;
  final HttpClient Function() _httpFactory;
  HttpServer? _server;

  String get host {
    final server = _server;
    if (server == null) throw StateError('apt proxy is not running');
    return '127.0.0.1:${server.port}';
  }

  int get port => _server!.port;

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
    HttpClient? client;
    var started = false;
    try {
      final target = _targetFor(request);
      if (target == null) {
        await _error(request, HttpStatus.forbidden, 'host not allowed');
        return;
      }
      final active = _httpFactory()
        ..connectionTimeout = const Duration(seconds: 20)
        ..autoUncompress = false;
      client = active;
      final upstream = await active.openUrl(request.method, target);
      request.headers.forEach((name, values) {
        final lower = name.toLowerCase();
        if (const {
          'proxy-connection',
          'connection',
          'host',
          'content-length',
          'transfer-encoding',
        }.contains(lower)) {
          return;
        }
        for (final value in values) {
          upstream.headers.add(name, value);
        }
      });
      if (request.method != 'GET' && request.method != 'HEAD' && request.contentLength > 0) {
        upstream.contentLength = request.contentLength;
        await upstream.addStream(request);
      }
      final response = await upstream.close().timeout(const Duration(seconds: 30));
      started = true;
      request.response.statusCode = response.statusCode;
      response.headers.forEach((name, values) {
        final lower = name.toLowerCase();
        if (lower == 'connection' || lower == 'transfer-encoding') {
          return;
        }
        for (final value in values) {
          request.response.headers.add(name, value);
        }
      });
      await request.response.addStream(response);
      await request.response.close();
    } catch (e) {
      debugPrint('apt proxy: $e');
      if (!started) {
        await _error(request, HttpStatus.badGateway, 'archive connection failed');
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

  Uri? _targetFor(HttpRequest request) {
    final absolute = request.uri.hasScheme && request.uri.host.isNotEmpty;
    final uri = absolute
        ? request.uri
        : Uri.parse('http://${request.headers.host ?? ''}${request.uri.path}'
            '${request.uri.hasQuery ? '?${request.uri.query}' : ''}');
    if (!_allowedHosts.contains(uri.host)) return null;
    final mirror = this.mirror;
    if (mirror == null) return uri;
    return mirror.replace(path: uri.path, query: uri.hasQuery ? uri.query : null);
  }

  static Future<void> _error(HttpRequest request, int status, String message) async {
    request.response.statusCode = status;
    request.response.headers.contentType = ContentType.text;
    request.response.write(message);
    await request.response.close();
  }
}
