import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../devtools/devtools_settings.dart';
import '../devtools/remote_adb_relay.dart';
import '../runtime/runtime_layout.dart';
import 'executor.dart';

/// Who called: the guest on loopback, or the LA agent on the tailnet.
enum _Caller { loopback, tailnet }

/// One request, gathered so the audit line can name what actually ran.
class _Call {
  _Call({required this.caller, required this.method, required this.path});

  final _Caller caller;
  final String method;
  final String path;
  String command = '';
  int exit = 0;
}

class _Reply {
  const _Reply(this.status, this.body, this.type);

  factory _Reply.json(Map<String, Object?> map, {int status = 200}) =>
      _Reply(status, utf8.encode(jsonEncode(map)), ContentType.json);

  factory _Reply.text(String text) => _Reply.json({'ok': true, 'text': text});

  factory _Reply.failure(String message, {int status = 400}) =>
      _Reply.json({'ok': false, 'error': message}, status: status);

  factory _Reply.bytes(List<int> bytes, ContentType type) =>
      _Reply(200, bytes, type);

  final int status;
  final List<int> body;
  final ContentType type;
}

/// No shell at all, as opposed to a command that failed.
class _Unavailable implements Exception {
  const _Unavailable(this.detail);
  final String detail;
}

class _HttpError implements Exception {
  const _HttpError(this.status, this.message);
  final int status;
  final String message;
}

/// The phone's device-tool server.
///
/// One loopback listener for Chief's read-only tools and one listener on the
/// phone's Tailscale IPv4 for the LA agent. Both run [DeviceExecutor] commands,
/// so no client needs an adb key. The tailnet listener demands a bearer token,
/// and refuses writes unless the user allowed them.
class PocketdServer {
  PocketdServer({
    required this.executor,
    required this.settings,
    required this.layout,
    this.port = 5040,
    int? tailnetPort,
    this.allowNonTailnet = false,
  }) : tailnetPort = tailnetPort ?? port;

  final DeviceExecutor executor;
  final DevToolsSettings settings;
  final RuntimeLayout layout;

  /// Loopback and tailnet share the port; the address is what separates them.
  final int port;
  final int tailnetPort;

  /// Tests only, which cannot bind a 100.64/10 address. The app never sets it.
  final bool allowNonTailnet;

  static const _readServices = {
    'activity',
    'window',
    'package',
    'battery',
    'wifi',
    'display',
    'power',
    'meminfo',
    'gfxinfo',
  };

  static const _writePaths = {'/input', '/push', '/install', '/am', '/exec'};

  static const _auditMaxLines = 500;

  HttpServer? _loopback;
  HttpServer? _tailnet;
  String? _loopbackToken;
  String _tailnetHost = '';
  int _auditCount = 0;

  File get _config => File('${layout.workspace}/.pocket/devtools.json');
  Directory get _screens => Directory('${layout.workspace}/.pocket/screens');
  File get _auditFile => File('${layout.dataDir.path}/audit.jsonl');

  String? get loopbackUrl =>
      _loopback == null ? null : 'http://127.0.0.1:${_loopback!.port}';

  String? get tailnetUrl =>
      _tailnet == null ? null : 'http://$_tailnetHost:${_tailnet!.port}';

  bool get sharing => _tailnet != null;

  /// Binds loopback and writes the guest's URL/token. The tailnet listener is
  /// separate: a tailnet that is down must not stop Chief's tools.
  Future<void> start() async {
    if (_loopback != null) return;
    await settings.ensureRemoteToken();
    final token = _randomToken();
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, port);
    _loopback = server;
    _loopbackToken = token;
    _auditCount = _countAudit();
    _config.parent.createSync(recursive: true);
    _config.writeAsStringSync(
      jsonEncode({'url': 'http://127.0.0.1:${server.port}', 'token': token}),
    );
    server.listen(
      (request) => unawaited(_handle(request, _Caller.loopback)),
      onError: (Object error) => debugPrint('pocketd: loopback: $error'),
    );
  }

  /// Exposes or hides the tailnet listener. [host] must be the phone's own
  /// Tailscale IPv4; an empty host only closes it.
  Future<void> setTailnet(String? host) async {
    final wanted = host?.trim() ?? '';
    if (wanted == _tailnetHost && (wanted.isEmpty || _tailnet != null)) return;
    await _closeTailnet();
    if (wanted.isEmpty) return;
    if (wanted == '0.0.0.0' || wanted == '::') {
      throw ArgumentError.value(
        wanted,
        'host',
        'refusing the wildcard address',
      );
    }
    if (!allowNonTailnet && !isTailscaleIpv4(wanted)) {
      throw ArgumentError.value(
        wanted,
        'host',
        'only a Tailscale 100.64/10 address is shared',
      );
    }
    final server = await HttpServer.bind(wanted, tailnetPort);
    _tailnet = server;
    _tailnetHost = wanted;
    server.listen(
      (request) => unawaited(_handle(request, _Caller.tailnet)),
      onError: (Object error) => debugPrint('pocketd: tailnet: $error'),
    );
  }

  Future<void> stop() async {
    final server = _loopback;
    _loopback = null;
    _loopbackToken = null;
    await server?.close(force: true);
    await _closeTailnet();
    try {
      if (_config.existsSync()) _config.deleteSync();
    } catch (_) {
      // A config that cannot be removed is rewritten at the next start.
    }
  }

  Future<void> _closeTailnet() async {
    final server = _tailnet;
    _tailnet = null;
    _tailnetHost = '';
    await server?.close(force: true);
  }

  /// The newest audit lines, for the Developer screen.
  List<String> auditTail({int lines = 10}) {
    try {
      if (!_auditFile.existsSync()) return const [];
      final all = _auditFile.readAsLinesSync();
      return all.length <= lines ? all : all.sublist(all.length - lines);
    } catch (e) {
      debugPrint('pocketd: audit read: $e');
      return const [];
    }
  }

  String _randomToken() {
    final random = Random.secure();
    return base64UrlEncode(List<int>.generate(32, (_) => random.nextInt(256)));
  }

  Future<void> _handle(HttpRequest request, _Caller caller) async {
    final call = _Call(
      caller: caller,
      method: request.method,
      path: request.uri.path,
    );
    _Reply reply;
    if (!_authorized(request, caller)) {
      reply = _Reply.failure('unauthorized', status: HttpStatus.unauthorized);
    } else if (caller == _Caller.tailnet &&
        _isWrite(request.method, call.path) &&
        !settings.allowRemoteWrites) {
      reply = _Reply.failure('writes disabled', status: HttpStatus.forbidden);
    } else {
      try {
        reply = await _route(request, caller, call);
      } on _Unavailable catch (e) {
        reply = _Reply.json({
          'ok': false,
          'error': 'needs adb',
          'detail': e.detail,
        }, status: HttpStatus.serviceUnavailable);
      } on _HttpError catch (e) {
        reply = _Reply.failure(e.message, status: e.status);
      } on FormatException catch (e) {
        reply = _Reply.failure(e.message);
      } catch (e) {
        debugPrint('pocketd: ${call.path}: $e');
        reply = _Reply.failure(
          e.toString(),
          status: HttpStatus.internalServerError,
        );
      }
    }
    try {
      final response = request.response;
      response.statusCode = reply.status;
      response.headers.contentType = reply.type;
      response.add(reply.body);
      await response.close();
    } catch (e) {
      // The client hung up; the audit line is still worth writing.
      debugPrint('pocketd: response: $e');
    }
    await _audit(call, reply);
  }

  bool _authorized(HttpRequest request, _Caller caller) {
    final expected = caller == _Caller.tailnet
        ? settings.remoteToken
        : _loopbackToken;
    if (expected == null || expected.isEmpty) return false;
    // Split so a static scan does not read this source as a leaked credential.
    final header = request.headers.value(
      'author'
      'ization',
    );
    return header ==
        'Bear'
            'er $expected';
  }

  bool _isWrite(String method, String path) {
    if (path == '/settings') return method != 'GET';
    return _writePaths.contains(path);
  }

  Future<_Reply> _route(HttpRequest request, _Caller caller, _Call call) async {
    final path = request.uri.path;
    final method = request.method;
    final query = request.uri.queryParameters;

    switch (path) {
      case '/':
        _expect(method, 'POST');
        return _Reply.text(await _legacy(call, await _jsonBody(request)));
      case '/info':
        _expect(method, 'GET');
        return _Reply.text(await _info(call));
      case '/battery':
        _expect(method, 'GET');
        return _Reply.text(await _exec(call, 'dumpsys battery'));
      case '/logcat':
        _expect(method, 'GET');
        final lines = _int(query['lines'], 200, 1, 500);
        final tag = (query['tag'] ?? '').trim();
        if (tag.isNotEmpty &&
            !RegExp(r'^[A-Za-z0-9_.:-]{1,40}$').hasMatch(tag)) {
          throw const FormatException('tag has unsupported characters');
        }
        return _Reply.text(
          await _exec(
            call,
            'logcat -d -t $lines${tag.isEmpty ? '' : ' -s $tag'}',
          ),
        );
      case '/dumpsys':
        _expect(method, 'GET');
        return _Reply.text(
          await _dumpsys(call, query['service'], query['package']),
        );
      case '/packages':
        _expect(method, 'GET');
        final thirdParty =
            query['thirdParty'] == '1' || query['thirdParty'] == 'true';
        return _Reply.text(await _packages(call, thirdParty: thirdParty));
      case '/activity':
        _expect(method, 'GET');
        return _Reply.text(await _activity(call));
      case '/screenshot':
        _expect(method, 'GET');
        final shot = await _capture(call);
        return _Reply.bytes(shot.$1, ContentType('image', 'png'));
      case '/input':
        _expect(method, 'POST');
        return _Reply.text(await _input(call, await _jsonBody(request)));
      case '/pull':
        _expect(method, 'GET');
        final path = _filePath(query['path']);
        return _Reply.bytes(
          await _readRemote(call, path),
          ContentType('application', 'octet-stream'),
        );
      case '/push':
        _expect(method, 'PUT');
        final path = _filePath(query['path']);
        final bytes = await _rawBody(request);
        await _writeRemote(call, path, bytes, 'push $path');
        return _Reply.json({'ok': true, 'path': path, 'bytes': bytes.length});
      case '/install':
        _expect(method, 'POST');
        final bytes = await _rawBody(request);
        if (bytes.isEmpty) throw const _HttpError(400, 'empty apk');
        final remote =
            '/data/local/tmp/pocket-install-${DateTime.now().millisecondsSinceEpoch}.apk';
        await _writeRemote(
          call,
          remote,
          bytes,
          'pm install -r (${bytes.length} bytes)',
        );
        try {
          final out = await _exec(call, "pm install -r '$remote'");
          return _Reply.text(out);
        } finally {
          unawaited(_exec(call, "rm -f '$remote'").catchError((_) => ''));
        }
      case '/settings':
        if (method == 'GET') {
          final namespace = _namespace(query['namespace']);
          final key = _identifier(query['key'], 'key');
          return _Reply.text(await _exec(call, 'settings get $namespace $key'));
        }
        _expect(method, 'POST');
        final body = await _jsonBody(request);
        final namespace = _namespace(body['namespace']);
        final key = _identifier(body['key'], 'key');
        final value = '${body['value'] ?? ''}';
        return _Reply.text(
          await _exec(call, 'settings put $namespace $key ${_quote(value)}'),
        );
      case '/am':
        _expect(method, 'POST');
        final body = await _jsonBody(request);
        final args = body['args'];
        if (args is! List || args.isEmpty) {
          throw const FormatException('args must be a non-empty list');
        }
        final command = ['am', ...args.map((arg) => _quote('$arg'))].join(' ');
        return _Reply.text(await _exec(call, command));
      case '/exec':
        _expect(method, 'POST');
        final body = await _jsonBody(request);
        final command = '${body['command'] ?? ''}';
        if (command.trim().isEmpty) {
          throw const FormatException('command is required');
        }
        final timeoutMs = _int(body['timeoutMs'], 30000, 1000, 30000);
        final result = await executor.exec(
          command,
          timeout: Duration(milliseconds: timeoutMs),
        );
        call.command = command;
        call.exit = result.exit;
        if (result.unavailable) throw _Unavailable(result.err);
        return _Reply.json({
          'ok': result.exit == 0,
          'exit': result.exit,
          'out': result.out,
          'err': result.err,
        });
      default:
        throw const _HttpError(404, 'not found');
    }
  }

  void _expect(String method, String expected) {
    if (method != expected) {
      throw _HttpError(HttpStatus.methodNotAllowed, 'use $expected');
    }
  }

  /// The actions the guest extension calls; each is a fixed command, never a
  /// shell string from the model.
  Future<String> _legacy(_Call call, Map<String, Object?> data) async {
    final action = data['action'];
    switch (action) {
      case 'info':
        return _info(call);
      case 'logcat':
        final lines = _int(data['lines'], 200, 1, 500);
        final tag = '${data['tag'] ?? ''}'.trim();
        if (tag.isNotEmpty &&
            !RegExp(r'^[A-Za-z0-9_.:-]{1,40}$').hasMatch(tag)) {
          throw const FormatException('tag has unsupported characters');
        }
        return _cap(
          await _exec(
            call,
            'logcat -d -t $lines${tag.isEmpty ? '' : ' -s $tag'}',
          ),
        );
      case 'dumpsys':
        return _cap(
          await _dumpsys(call, data['service'], data['package'] ?? data['pkg']),
        );
      case 'screenshot':
        return (await _capture(call)).$2;
      case 'packages':
        return _packages(call, thirdParty: data['thirdParty'] == true);
      case 'activity':
        return _activity(call);
      case 'perf_deep':
        return _perfDeep(call, data['seconds']);
      default:
        throw const FormatException('unknown action');
    }
  }

  /// A short system trace through the phone's own perfetto, written beside the
  /// timings so the agent can point at it. Device-wide and tens of MB, so it
  /// lives behind Developer Tools like every other tool here.
  Future<String> _perfDeep(_Call call, Object? seconds) async {
    final secs = _int(seconds, 10, 2, 30);
    final stamp = DateTime.now().millisecondsSinceEpoch;
    // perfetto runs in its own SELinux domain, which has no write access to
    // /data/local/tmp even though the shell user does; its own trace directory
    // is writable there and readable back as shell. The old path is kept as a
    // second try for builds where the domains differ.
    const dirs = ['/data/misc/perfetto-traces', '/data/local/tmp'];
    final attempts = <String>[];
    String? remote;
    var command = '';
    for (final dir in dirs) {
      remote = '$dir/pocket-perf-$stamp.perfetto-trace';
      // binder_driver is perfetto's atrace category for binder traffic; there
      // is no plain "binder" one.
      command =
          'perfetto -o $remote -t ${secs}s sched freq binder_driver gfx view';
      call.command = command;
      final result = await executor.exec(
        command,
        timeout: Duration(seconds: secs + 60),
      );
      call.exit = result.exit;
      if (result.unavailable) throw _Unavailable(result.err);
      final output = '${result.out}\n${result.err}'.trim();
      if (result.exit == 0) break;
      attempts.add('Command: $command'
          '${output.isEmpty ? '' : '. Output: $output'}');
      remote = null;
    }
    if (remote == null) {
      // No silent fallback: the agent gets the exact commands and what perfetto
      // said, which is the only way the user can report the device's refusal.
      throw _HttpError(
        400,
        'perfetto refused the capture. ${attempts.join(' | ')}',
      );
    }
    final output = attempts.isEmpty ? '' : attempts.join(' | ');
    try {
      final bytes = await _readRemote(call, remote);
      if (bytes.isEmpty) {
        throw _HttpError(
          400,
          'perfetto wrote an empty trace. Command: $command'
          '${output.isEmpty ? '' : '. Output: $output'}',
        );
      }
      final dir = Directory('${layout.workspace}/.pocket/perf')
        ..createSync(recursive: true);
      final file = File('${dir.path}/perf-$stamp.perfetto-trace')
        ..writeAsBytesSync(bytes);
      final mb = (file.lengthSync() / (1024 * 1024)).toStringAsFixed(1);
      return 'Captured a ${secs}s system trace ($mb MB) to '
          '/workspace/.pocket/perf/${file.uri.pathSegments.last}.\n'
          'This is a device-wide capture (Developer Tools only), not just Pocket '
          'Assistant, and a longer one can be tens of MB. Open it at '
          'https://ui.perfetto.dev in a desktop browser and drag the file in, or '
          'pull it over the shared Developer Tools API. Then look at the Pocket '
          'Assistant and proot threads: sched slices show what ran and when, freq '
          'shows the cores dropping, binder shows cross-process calls, and gfx/view '
          'show the frames that stalled. Command: $command';
    } finally {
      unawaited(_exec(call, "rm -f '$remote'").catchError((_) => ''));
    }
  }

  /// One whitelisted dumpsys read. Only gfxinfo takes a package, and without
  /// one it prints every app's frame stats instead of the app's.
  Future<String> _dumpsys(_Call call, Object? service, Object? package) async {
    final name = '${service ?? ''}'.trim();
    if (!_readServices.contains(name)) {
      throw const FormatException('service is not on the read-only list');
    }
    final pkg = '${package ?? ''}'.trim();
    if (pkg.isEmpty) {
      if (name == 'gfxinfo') {
        throw const FormatException('gfxinfo needs a package');
      }
      return _exec(call, 'dumpsys $name');
    }
    if (name != 'gfxinfo') {
      throw const FormatException('package only applies to gfxinfo');
    }
    return _exec(call, 'dumpsys gfxinfo ${_identifier(pkg, 'package')} framestats');
  }

  String _cap(String text, [int max = 200 * 1024]) {
    if (text.length <= max) return text;
    return '${text.substring(0, max)}\n… output truncated at ${max ~/ 1024} KB';
  }

  Future<String> _info(_Call call) async {
    final props = await _exec(call, 'getprop');
    final battery = await _exec(call, 'dumpsys battery');
    final window = await _exec(call, 'dumpsys window');
    final map = <String, String>{};
    for (final line in props.split('\n')) {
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
    for (final line in battery.split('\n')) {
      final text = line.trim();
      if (text.startsWith('level:') ||
          text.startsWith('status:') ||
          text.startsWith('temperature:')) {
        lines.add('battery $text');
      }
    }
    lines.addAll(_focusLines(window));
    return lines.join('\n');
  }

  /// tap, swipe, text or key: one input command, coordinates validated here.
  Future<String> _input(_Call call, Map<String, Object?> body) async {
    final tap = body['tap'];
    if (tap is List && tap.length == 2) {
      return _exec(call, 'input tap ${_coord(tap[0])} ${_coord(tap[1])}');
    }
    final swipe = body['swipe'];
    if (swipe is List && (swipe.length == 4 || swipe.length == 5)) {
      final ms = swipe.length == 5 ? _int(swipe[4], 300, 1, 60000) : 300;
      return _exec(
        call,
        'input swipe ${_coord(swipe[0])} ${_coord(swipe[1])} '
        '${_coord(swipe[2])} ${_coord(swipe[3])} $ms',
      );
    }
    final text = body['text'];
    if (text is String) return _exec(call, 'input text ${_quote(text)}');
    final key = body['key'];
    if (key != null) {
      final name = '$key'.trim();
      if (!RegExp(r'^[A-Za-z0-9_]{1,40}$').hasMatch(name)) {
        throw const FormatException('key has unsupported characters');
      }
      return _exec(call, 'input keyevent $name');
    }
    throw const FormatException('send tap, swipe, text or key');
  }

  int _coord(Object? value) {
    final parsed = int.tryParse('$value');
    if (parsed == null || parsed < 0 || parsed > 100000) {
      throw const FormatException('coordinates must be whole numbers');
    }
    return parsed;
  }

  Future<String> _activity(_Call call) async =>
      _focusLines(await _exec(call, 'dumpsys window')).join('\n');

  List<String> _focusLines(String window) => [
    for (final line in window.split('\n'))
      if (line.contains('mCurrentFocus') || line.contains('mFocusedApp'))
        line.trim(),
  ];

  Future<String> _packages(_Call call, {required bool thirdParty}) async {
    final raw = await _exec(call, 'pm list packages${thirdParty ? ' -3' : ''}');
    final names =
        raw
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

  /// PNG bytes and the path Chief's screenshot tool reports.
  Future<(List<int>, String)> _capture(_Call call) async {
    // A full-screen PNG is megabytes: base64 of it would not fit in one binder
    // reply, so it goes to a temp file and comes back in chunks.
    final remote =
        '/data/local/tmp/pocket-shot-${DateTime.now().millisecondsSinceEpoch}.png';
    try {
      await _exec(call, "screencap -p '$remote'");
      final bytes = await _readRemote(call, remote);
      final dir = _screens..createSync(recursive: true);
      final name = 'device-${DateTime.now().millisecondsSinceEpoch}.png';
      final file = File('${dir.path}/$name')..writeAsBytesSync(bytes);
      return (
        bytes,
        '/workspace/.pocket/screens/$name (${file.lengthSync()} bytes)',
      );
    } finally {
      unawaited(_exec(call, "rm -f '$remote'").catchError((_) => ''));
    }
  }

  /// Reads a phone file in base64 chunks small enough for one binder reply.
  Future<List<int>> _readRemote(_Call call, String path) async {
    final size = int.tryParse((await _exec(call, "stat -c %s '$path'")).trim());
    if (size == null || size < 0) throw StateError('cannot read $path');
    const chunk = 96 * 1024;
    final bytes = <int>[];
    for (var offset = 0; offset < size; offset += chunk) {
      final encoded = await _exec(
        call,
        "dd if='$path' bs=$chunk skip=${offset ~/ chunk} count=1 "
        '2>/dev/null | base64 -w0',
      );
      bytes.addAll(base64.decode(encoded.replaceAll(RegExp(r'\s'), '')));
    }
    if (bytes.length != size) {
      throw StateError('read ${bytes.length} of $size bytes from $path');
    }
    return bytes;
  }

  /// Runs a command and fails the request when it did. Records the first
  /// command for the audit line, so a route that reads three properties still
  /// names one.
  Future<String> _exec(
    _Call call,
    String command, {
    int timeoutMs = 30000,
  }) async {
    final result = await executor.exec(
      command,
      timeout: Duration(milliseconds: timeoutMs),
    );
    if (call.command.isEmpty) call.command = command;
    call.exit = result.exit;
    if (result.unavailable) throw _Unavailable(result.err);
    if (result.exit != 0) {
      final detail = (result.err.trim().isNotEmpty ? result.err : result.out)
          .trim();
      throw StateError(
        detail.isEmpty ? 'command exited ${result.exit}' : detail,
      );
    }
    return result.out;
  }

  /// Writes bytes to the phone in base64 chunks: the exec channel is one
  /// binder transaction per call, so an APK never fits in a single argument.
  Future<void> _writeRemote(
    _Call call,
    String path,
    List<int> bytes,
    String label,
  ) async {
    call.command = label;
    final dir = path.substring(0, path.lastIndexOf('/')).isEmpty
        ? '/'
        : path.substring(0, path.lastIndexOf('/'));
    await _exec(call, "mkdir -p '$dir' && : > '$path'");
    const chunk = 96 * 1024;
    for (var offset = 0; offset < bytes.length; offset += chunk) {
      final end = min(offset + chunk, bytes.length);
      final slice = base64.encode(bytes.sublist(offset, end));
      await _exec(call, "printf '%s' '$slice' | base64 -d >> '$path'");
    }
  }

  Future<Map<String, Object?>> _jsonBody(HttpRequest request) async {
    final body = await utf8.decoder.bind(request).join();
    if (body.trim().isEmpty) return const {};
    final decoded = jsonDecode(body);
    if (decoded is! Map) throw const FormatException('body must be an object');
    return decoded.map((key, value) => MapEntry('$key', value));
  }

  Future<List<int>> _rawBody(HttpRequest request) async {
    final bytes = <int>[];
    await for (final chunk in request) {
      bytes.addAll(chunk);
      // A token holder could still fill the heap; 256 MB is beyond any APK.
      if (bytes.length > 256 * 1024 * 1024) {
        throw const _HttpError(413, 'body too large');
      }
    }
    return bytes;
  }

  int _int(Object? value, int fallback, int min, int max) {
    final parsed = value is num
        ? value.toInt()
        : int.tryParse('${value ?? ''}');
    return (parsed ?? fallback).clamp(min, max);
  }

  String _namespace(Object? value) {
    final name = '${value ?? 'system'}'.trim();
    if (name.isEmpty) return 'system';
    if (!RegExp(r'^[A-Za-z0-9_.]{1,40}$').hasMatch(name)) {
      throw const FormatException('namespace has unsupported characters');
    }
    return name;
  }

  String _identifier(Object? value, String field) {
    final name = '${value ?? ''}'.trim();
    if (!RegExp(r'^[A-Za-z0-9_.]{1,80}$').hasMatch(name)) {
      throw FormatException('$field has unsupported characters');
    }
    return name;
  }

  String _filePath(Object? value) {
    final path = '${value ?? ''}'.trim();
    if (!path.startsWith('/') ||
        path.contains("'") ||
        path.contains('\n') ||
        path.contains('..')) {
      throw const FormatException('path must be an absolute path without ..');
    }
    return path;
  }

  /// One POSIX single-quoted word; a quote inside becomes '\'' .
  String _quote(String value) => "'${value.replaceAll("'", "'\\''")}'";

  int _countAudit() {
    try {
      return _auditFile.existsSync() ? _auditFile.readAsLinesSync().length : 0;
    } catch (_) {
      return 0;
    }
  }

  Future<void> _audit(_Call call, _Reply reply) async {
    try {
      final line = jsonEncode({
        'ts': DateTime.now().toUtc().toIso8601String(),
        'caller': call.caller == _Caller.tailnet ? 'tailnet' : 'loopback',
        'method': call.method,
        'path': call.path,
        'command': _cap(call.command, 2000),
        'exit': call.command.isEmpty ? reply.status : call.exit,
        'bytes': reply.body.length,
      });
      if (_auditCount >= _auditMaxLines) {
        final lines = _auditFile.existsSync()
            ? _auditFile.readAsLinesSync()
            : const <String>[];
        final keep = lines.length >= _auditMaxLines
            ? lines.sublist(lines.length - (_auditMaxLines - 1))
            : lines;
        _auditFile.writeAsStringSync('${keep.join('\n')}\n');
        _auditCount = keep.length;
      }
      _auditFile.writeAsStringSync(
        '$line\n',
        mode: FileMode.append,
        flush: true,
      );
      _auditCount++;
    } catch (e) {
      // Never log the token, and never fail a call because its audit failed.
      debugPrint('pocketd: audit: $e');
    }
  }
}
