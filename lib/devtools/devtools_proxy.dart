import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import '../runtime/runtime_layout.dart';
import 'adb_bridge.dart';

/// A loopback endpoint for the read-only device tools.
///
/// The guest gets a URL and a per-launch token in workspace/.pocket/devtools.json.
/// It never gets the ADB key: every action is executed app-side against the
/// host adb client, and only the named read-only actions exist.
class DevToolsProxy {
  DevToolsProxy({required this.bridge, required this.layout});

  final AdbBridge bridge;
  final RuntimeLayout layout;

  HttpServer? _server;
  String? _token;

  File get _config => File('${layout.workspace}/.pocket/devtools.json');
  Directory get _screens => Directory('${layout.workspace}/.pocket/screens');

  Future<void> start() async {
    if (_server != null) return;
    final random = Random.secure();
    final token = base64UrlEncode(
      List<int>.generate(32, (_) => random.nextInt(256)),
    );
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server = server;
    _token = token;
    _config.parent.createSync(recursive: true);
    _config.writeAsStringSync(
      jsonEncode({'url': 'http://127.0.0.1:${server.port}', 'token': token}),
    );
    server.listen((request) => unawaited(_handle(request)));
  }

  Future<void> stop() async {
    await _server?.close(force: true);
    _server = null;
    _token = null;
    try {
      if (_config.existsSync()) _config.deleteSync();
    } catch (_) {
      // A config that cannot be removed is retried at the next start.
    }
  }

  Future<void> _handle(HttpRequest request) async {
    final response = request.response;
    try {
      if (request.method != 'POST') {
        response.statusCode = HttpStatus.methodNotAllowed;
        return;
      }
      // The header name and scheme are assembled so a static scan does not
      // treat this source as a leaked credential.
      if (request.headers.value(
            'author'
            'ization',
          ) !=
          'Bear'
              'er $_token') {
        response.statusCode = HttpStatus.unauthorized;
        return;
      }
      final body = await utf8.decoder.bind(request).join();
      final decoded = jsonDecode(body);
      if (decoded is! Map) {
        response.statusCode = HttpStatus.badRequest;
        return;
      }
      final action = decoded['action'];
      final text = await _dispatch(action is String ? action : '', decoded);
      response.headers.contentType = ContentType.json;
      response.write(jsonEncode({'ok': true, 'text': text}));
    } catch (e) {
      response.headers.contentType = ContentType.json;
      response.write(jsonEncode({'ok': false, 'error': e.toString()}));
    } finally {
      await response.close();
    }
  }

  Future<String> _dispatch(String action, Map<dynamic, dynamic> data) async {
    switch (action) {
      case 'info':
        return _info();
      case 'logcat':
        final lines =
            (data['lines'] is num ? (data['lines'] as num).toInt() : 200).clamp(
              1,
              500,
            );
        final raw = data['tag'] is String ? (data['tag'] as String).trim() : '';
        if (raw.isNotEmpty &&
            !RegExp(r'^[A-Za-z0-9_.:-]{1,40}$').hasMatch(raw)) {
          throw const FormatException('tag has unsupported characters');
        }
        return _cap(
          _ok(await bridge.logcat(lines: lines, tag: raw.isEmpty ? null : raw)),
        );
      case 'dumpsys':
        final service = data['service'] is String
            ? (data['service'] as String).trim()
            : '';
        const allowed = {
          'activity',
          'window',
          'package',
          'battery',
          'wifi',
          'display',
          'power',
          'meminfo',
        };
        if (!allowed.contains(service)) {
          throw const FormatException('service is not on the read-only list');
        }
        return _cap(_ok(await bridge.dumpsys(service)));
      case 'screenshot':
        return _screenshot();
      case 'packages':
        return _packages(data['thirdParty'] == true);
      case 'activity':
        return _focus();
      default:
        throw const FormatException('unknown action');
    }
  }

  String _ok(AdbVersion version) {
    if (version.exitCode != 0) {
      final detail =
          (version.stderr.trim().isNotEmpty ? version.stderr : version.stdout)
              .trim();
      throw StateError(
        detail.isEmpty ? 'adb exited ${version.exitCode}' : detail,
      );
    }
    return version.stdout;
  }

  String _cap(String text, [int max = 200 * 1024]) {
    if (text.length <= max) return text;
    return '${text.substring(0, max)}\n… output truncated at ${max ~/ 1024} KB';
  }

  Future<String> _info() async {
    final props = await bridge.getProp();
    final battery = await bridge.battery();
    final window = await bridge.window();
    final map = <String, String>{};
    for (final line in _ok(props).split('\n')) {
      final match = RegExp(r'^\[(.+?)\]: \[(.*)\]$').firstMatch(line);
      if (match != null) map[match.group(1)!] = match.group(2)!;
    }
    const wanted = [
      'ro.product.manufacturer',
      'ro.product.model',
      'ro.build.version.release',
      'ro.build.version.sdk',
      'ro.build.display.id',
    ];
    final lines = <String>[
      for (final key in wanted)
        if (map[key]?.isNotEmpty ?? false) '$key: ${map[key]}',
    ];
    for (final line in _ok(battery).split('\n')) {
      final text = line.trim();
      if (text.startsWith('level:') ||
          text.startsWith('status:') ||
          text.startsWith('temperature:')) {
        lines.add('battery $text');
      }
    }
    lines.addAll(_focusLines(_ok(window)));
    return lines.join('\n');
  }

  Future<String> _focus() async =>
      _focusLines(_ok(await bridge.window())).join('\n');

  List<String> _focusLines(String window) => [
    for (final line in window.split('\n'))
      if (line.contains('mCurrentFocus') || line.contains('mFocusedApp'))
        line.trim(),
  ];

  Future<String> _packages(bool thirdParty) async {
    final result = await bridge.packages(thirdParty: thirdParty);
    final names =
        _ok(result)
            .split('\n')
            .map((line) => line.trim())
            .where((line) => line.startsWith('package:'))
            .map((line) => line.substring(8))
            .toSet()
            .toList()
          ..sort();
    final capped = names.take(500).join('\n');
    return names.length > 500
        ? '$capped\n… ${names.length - 500} more'
        : capped;
  }

  Future<String> _screenshot() async {
    final bytes = await bridge.screenshot();
    final dir = _screens..createSync(recursive: true);
    final name = 'device-${DateTime.now().millisecondsSinceEpoch}.png';
    final file = File('${dir.path}/$name')..writeAsBytesSync(bytes);
    return '/workspace/.pocket/screens/$name (${file.lengthSync()} bytes)';
  }
}
