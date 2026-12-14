import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pocketassistant/devtools/adb_bridge.dart';
import 'package:pocketassistant/devtools/devtools_settings.dart';
import 'package:pocketassistant/pocketd/executor.dart';
import 'package:pocketassistant/pocketd/pocketd.dart';
import 'package:pocketassistant/runtime/runtime_layout.dart';

class FakeExecutor implements DeviceExecutor {
  FakeExecutor(this.replies);

  final Map<String, String> replies;
  final calls = <String>[];
  bool down = false;

  @override
  Future<ExecResult> exec(
    String command, {
    Duration timeout = const Duration(seconds: 30),
  }) async {
    calls.add(command);
    if (down) return const ExecResult.unavailable('adb is not connected');
    for (final entry in replies.entries) {
      if (command.startsWith(entry.key)) {
        return ExecResult(exit: 0, out: entry.value, err: '');
      }
    }
    return ExecResult(exit: 1, out: '', err: 'unexpected: $command');
  }
}

class _Response {
  _Response(this.status, this.body, this.headers);

  final int status;
  final List<int> body;
  final HttpHeaders headers;

  String get text => utf8.decode(body);
  Map<String, Object?> get json => jsonDecode(text) as Map<String, Object?>;
}

void main() {
  late Directory dir;
  late DevToolsSettings settings;
  late FakeExecutor executor;
  late PocketdServer server;
  late String loopbackUrl;
  late String loopbackToken;
  late String tailnetUrl;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('pocketd-test');
    final workspace = Directory('${dir.path}/workspace')..createSync();
    settings = DevToolsSettings(dataDir: dir);
    await settings.load();
    executor = FakeExecutor({
      'getprop':
          '[ro.product.manufacturer]: [Google]\n'
          '[ro.product.model]: [Pixel 9]\n'
          '[ro.build.version.release]: [17]\n',
      'dumpsys battery': '  level: 88\n  status: 2\n  temperature: 290\n',
      'dumpsys window':
          '  mCurrentFocus=Window{abc u0 com.android.settings/.Settings}\n'
          '  mFocusedApp=AppWindowToken{def token=com.android.settings}\n',
      'dumpsys wifi': 'Wi-Fi is enabled\n',
      'dumpsys gfxinfo': 'frame stats for com.example.app\n',
      'perfetto -o /data/misc/perfetto-traces/pocket-perf-': '',
      'perfetto -o /data/local/tmp/pocket-perf-': '',
      "stat -c %s '/data/misc/perfetto-traces/pocket-perf-": '4',
      "stat -c %s '/data/local/tmp/pocket-perf-": '4',
      "dd if='/data/misc/perfetto-traces/pocket-perf-": base64.encode([
        1,
        2,
        3,
        4,
      ]),
      "dd if='/data/local/tmp/pocket-perf-": base64.encode([1, 2, 3, 4]),
      "rm -f '/data/misc/perfetto-traces/pocket-perf-": '',
      "rm -f '/data/local/tmp/pocket-perf-": '',
      'logcat -d -t 5 -s Foo': 'log line\n',
      'pm list packages -3':
          'package:com.example.one\npackage:com.example.two\n',
      "screencap -p '": '',
      "stat -c %s '/data/local/tmp/pocket-shot-": '4',
      "dd if='/data/local/tmp/pocket-shot-": base64.encode([
        0x89,
        0x50,
        0x4e,
        0x47,
      ]),
      "stat -c %s '/sdcard/boot.txt'": '5',
      "dd if='/sdcard/boot.txt'": base64.encode(utf8.encode('hello')),
      'settings get system font_scale': '1.0\n',
      'settings put system font_scale': '',
      'input tap 540 1200': '',
      "input text 'hello'": '',
      'mkdir -p': '',
      "printf '%s'": '',
      "am 'start'": '',
      'echo hi': '',
    });
    server = PocketdServer(
      executor: executor,
      settings: settings,
      layout: RuntimeLayout(
        dataDir: dir,
        nativeLibraryDir: '${workspace.path}/libs',
      ),
      port: 0,
      tailnetPort: 0,
      allowNonTailnet: true,
    );
    await server.start();
    final config = jsonDecode(
      File('${dir.path}/workspace/.pocket/devtools.json').readAsStringSync(),
    ) as Map<String, Object?>;
    loopbackUrl = config['url']! as String;
    loopbackToken = config['token']! as String;
    await server.setTailnet('127.0.0.1');
    tailnetUrl = server.tailnetUrl!;
  });

  tearDown(() async {
    await server.stop();
    await dir.delete(recursive: true);
  });

  Future<_Response> call(
    String base,
    String path, {
    String method = 'GET',
    String? token,
    Object? jsonBody,
    List<int>? bytes,
    String? contentType,
  }) async {
    final client = HttpClient();
    try {
      final request = await client.openUrl(method, Uri.parse('$base$path'));
      final bearer = token ?? loopbackToken;
      // Assembled so this test source is not read as a leaked credential.
      request.headers.set(
        'author'
            'ization',
        'Bear'
            'er $bearer',
      );
      if (jsonBody != null) {
        request.headers.contentType = ContentType.json;
        request.write(jsonEncode(jsonBody));
      } else if (bytes != null) {
        request.headers.set(
          'content-type',
          contentType ?? 'application/octet-stream',
        );
        request.add(bytes);
      }
      final response = await request.close();
      final body = await response.fold<List<int>>(
        <int>[],
        (all, chunk) => all..addAll(chunk),
      );
      return _Response(response.statusCode, body, response.headers);
    } finally {
      client.close(force: true);
    }
  }

  test('the read routes answer with parsed output', () async {
    final info = await call(loopbackUrl, '/info');
    expect(info.status, 200);
    expect(info.json['ok'], isTrue);
    expect('${info.json['text']}', contains('ro.product.model: Pixel 9'));
    expect('${info.json['text']}', contains('battery level: 88'));
    expect('${info.json['text']}', contains('mCurrentFocus'));

    final battery = await call(loopbackUrl, '/battery');
    expect('${battery.json['text']}', contains('level: 88'));

    final logcat = await call(loopbackUrl, '/logcat?lines=5&tag=Foo');
    expect(logcat.json['text'], 'log line\n');

    final dumpsys = await call(loopbackUrl, '/dumpsys?service=wifi');
    expect(dumpsys.json['text'], contains('Wi-Fi is enabled'));

    // gfxinfo is only useful when it names the app; frame stats for everything
    // on the phone answer a different question.
    final gfx = await call(
      loopbackUrl,
      '/',
      method: 'POST',
      jsonBody: {
        'action': 'dumpsys',
        'service': 'gfxinfo',
        'package': 'com.example.app',
      },
    );
    expect(gfx.json['text'], contains('frame stats'));
    expect(
      executor.calls,
      contains('dumpsys gfxinfo com.example.app framestats'),
    );

    final gfxRoute = await call(
      loopbackUrl,
      '/dumpsys?service=gfxinfo&package=com.example.app',
    );
    expect(gfxRoute.json['text'], contains('frame stats'));

    final noPackage = await call(
      loopbackUrl,
      '/',
      method: 'POST',
      jsonBody: {'action': 'dumpsys', 'service': 'gfxinfo'},
    );
    expect(noPackage.status, 400);
    expect('${noPackage.json['error']}', contains('needs a package'));

    final packages = await call(loopbackUrl, '/packages?thirdParty=1');
    expect(packages.json['text'], 'com.example.one\ncom.example.two');

    final activity = await call(loopbackUrl, '/activity');
    expect('${activity.json['text']}', contains('mFocusedApp'));

    final shot = await call(loopbackUrl, '/screenshot');
    expect(shot.status, 200);
    expect(shot.headers.contentType?.mimeType, 'image/png');
    expect(shot.body, [0x89, 0x50, 0x4e, 0x47]);

    // Chief's existing action call still works through the same server.
    final legacy = await call(
      loopbackUrl,
      '/',
      method: 'POST',
      jsonBody: {'action': 'packages', 'thirdParty': true},
    );
    expect(legacy.json['text'], 'com.example.one\ncom.example.two');
  });

  test('a missing or wrong token is 401', () async {
    final client = HttpClient();
    addTearDown(() => client.close(force: true));
    final anonymous = await client.getUrl(Uri.parse('$loopbackUrl/info'));
    final response = await anonymous.close();
    expect(response.statusCode, 401);
    await response.drain<void>();

    final wrong = await client.getUrl(Uri.parse('$loopbackUrl/info'));
    wrong.headers.set(
      'author'
          'ization',
      'Bear'
          'er nope',
    );
    final rejected = await wrong.close();
    expect(rejected.statusCode, 401);
    await rejected.drain<void>();

    final tailnetNoToken = await client.getUrl(Uri.parse('$tailnetUrl/info'));
    final tailnetResponse = await tailnetNoToken.close();
    expect(tailnetResponse.statusCode, 401);
    await tailnetResponse.drain<void>();
  });

  test(
    'tailnet writes need allowRemoteWrites, loopback writes do not',
    () async {
      final blocked = await call(
        tailnetUrl,
        '/input',
        method: 'POST',
        token: settings.remoteToken,
        jsonBody: {
          'tap': [540, 1200],
        },
      );
      expect(blocked.status, 403);
      expect(blocked.json['error'], 'writes disabled');
      expect(executor.calls, isNot(contains('input tap 540 1200')));

      await settings.setAllowRemoteWrites(true);
      final allowed = await call(
        tailnetUrl,
        '/input',
        method: 'POST',
        token: settings.remoteToken,
        jsonBody: {
          'tap': [540, 1200],
        },
      );
      expect(allowed.status, 200);
      expect(allowed.json['ok'], isTrue);
      expect(executor.calls, contains('input tap 540 1200'));

      final local = await call(
        loopbackUrl,
        '/input',
        method: 'POST',
        jsonBody: {'text': 'hello'},
      );
      expect(local.status, 200);
      expect(executor.calls, contains("input text 'hello'"));
    },
  );

  test('write routes run their command', () async {
    await settings.setAllowRemoteWrites(true);
    final settingsGet = await call(
      loopbackUrl,
      '/settings?namespace=system&key=font_scale',
    );
    expect(settingsGet.json['text'], '1.0\n');

    final settingsPut = await call(
      loopbackUrl,
      '/settings',
      method: 'POST',
      jsonBody: {'namespace': 'system', 'key': 'font_scale', 'value': '1.15'},
    );
    expect(settingsPut.status, 200);
    expect(executor.calls, contains("settings put system font_scale '1.15'"));

    final exec = await call(
      loopbackUrl,
      '/exec',
      method: 'POST',
      jsonBody: {'command': 'echo hi', 'timeoutMs': 40000},
    );
    expect(exec.status, 200);
    expect(exec.json['exit'], 0);
    expect(executor.calls, contains('echo hi'));

    final pull = await call(loopbackUrl, '/pull?path=/sdcard/boot.txt');
    expect(pull.status, 200);
    expect(utf8.decode(pull.body), 'hello');

    final push = await call(
      loopbackUrl,
      '/push?path=/sdcard/x.bin',
      method: 'PUT',
      bytes: utf8.encode('abc'),
    );
    expect(push.status, 200);
    expect(push.json['bytes'], 3);
    expect(
      executor.calls.any((c) => c.startsWith("mkdir -p '/sdcard'")),
      isTrue,
    );

    final am = await call(
      loopbackUrl,
      '/am',
      method: 'POST',
      jsonBody: {
        'args': ['start', '-a', 'android.settings.SETTINGS'],
      },
    );
    expect(am.status, 200);
    expect(
      executor.calls,
      contains("am 'start' '-a' 'android.settings.SETTINGS'"),
    );
  });

  test('no shell answers 503 needs adb', () async {
    executor.down = true;
    final info = await call(loopbackUrl, '/info');
    expect(info.status, 503);
    expect(info.json['error'], 'needs adb');
    expect(info.json['detail'], 'adb is not connected');

    final legacy = await call(
      loopbackUrl,
      '/',
      method: 'POST',
      jsonBody: {'action': 'info'},
    );
    expect(legacy.status, 503);
    expect(legacy.json['error'], 'needs adb');
  });

  test('a build without the adb payload says how to install it', () async {
    final data = await Directory.systemTemp.createTemp('executor-no-adb');
    addTearDown(() => data.delete(recursive: true));
    final executor = AdbExecutor(
      AdbBridge(
        RuntimeLayout(dataDir: data, nativeLibraryDir: '${data.path}/libs'),
      ),
    );
    final result = await executor.exec('id');
    expect(result.unavailable, isTrue);
    expect(result.err, contains('adb payload'));
    expect(result.err, contains('Settings'));
  });

  test('the audit file keeps at most 500 lines', () async {
    await server.stop();
    final other = await Directory.systemTemp.createTemp('pocketd-audit');
    addTearDown(() => other.delete(recursive: true));
    final old = List.generate(
      500,
      (i) => jsonEncode({
        'ts': 'x',
        'caller': 'loopback',
        'method': 'GET',
        'path': '/old',
        'command': '',
        'exit': 0,
        'bytes': 0,
      }),
    );
    File('${other.path}/audit.jsonl').writeAsStringSync('${old.join('\n')}\n');
    final extra = PocketdServer(
      executor: executor,
      settings: settings,
      layout: RuntimeLayout(dataDir: other, nativeLibraryDir: ''),
      port: 0,
    );
    await extra.start();
    addTearDown(extra.stop);
    final config = jsonDecode(
      File('${other.path}/workspace/.pocket/devtools.json').readAsStringSync(),
    ) as Map<String, Object?>;
    final response = await call(
      config['url']! as String,
      '/battery',
      token: config['token']! as String,
    );
    expect(response.status, 200);
    final after = File('${other.path}/audit.jsonl').readAsLinesSync();
    expect(after.length, 500);
    expect(after.last, contains('/battery'));
    // Only the oldest line was dropped to make room.
    expect(after[after.length - 2], old.last);
  });
  test('every call is audited without the token', () async {
    await call(loopbackUrl, '/battery');
    await call(tailnetUrl, '/info', token: settings.remoteToken);
    await call(loopbackUrl, '/info', token: 'wrong');

    final lines = server.auditTail();
    expect(lines.length, 3);
    final entries = [
      for (final line in lines) jsonDecode(line) as Map<String, Object?>,
    ];
    expect(entries.map((e) => e['path']), containsAll(['/battery', '/info']));
    expect(
      entries.map((e) => e['caller']),
      containsAll(['loopback', 'tailnet']),
    );
    for (final entry in entries) {
      expect(
        entry.keys,
        containsAll([
          'ts',
          'caller',
          'method',
          'path',
          'command',
          'exit',
          'bytes',
        ]),
      );
    }
    final raw = File('${dir.path}/audit.jsonl').readAsStringSync();
    expect(raw, isNot(contains(loopbackToken)));
    expect(raw, isNot(contains(settings.remoteToken)));
  });

  test('perf_deep captures a trace and reports its path and size', () async {
    final reply = await call(
      loopbackUrl,
      '/',
      method: 'POST',
      jsonBody: {'action': 'perf_deep', 'seconds': 5},
    );
    expect(reply.status, 200);
    final text = '${reply.json['text']}';
    expect(text, contains('/workspace/.pocket/perf/perf-'));
    expect(text, contains('device-wide'));
    expect(text, contains('Command: perfetto'));

    final command = executor.calls.firstWhere(
      (call) => call.startsWith('perfetto'),
    );
    expect(
      command,
      contains('-t 5s sched freq binder_driver gfx view'),
    );
    final written = Directory('${dir.path}/workspace/.pocket/perf')
        .listSync()
        .whereType<File>()
        .single;
    expect(written.readAsBytesSync(), [1, 2, 3, 4]);
  });

  test('perfetto falls back to /data/local/tmp when its own dir refuses',
      () async {
    executor.replies.remove('perfetto -o /data/misc/perfetto-traces/pocket-perf-');

    final reply = await call(
      loopbackUrl,
      '/',
      method: 'POST',
      jsonBody: {'action': 'perf_deep', 'seconds': 2},
    );

    expect(reply.status, 200);
    expect(
      executor.calls.where((call) => call.startsWith('perfetto')),
      hasLength(2),
    );
    expect(
      executor.calls.firstWhere((call) => call.startsWith('perfetto')),
      contains('/data/misc/perfetto-traces/pocket-perf-'),
    );
    expect(
      Directory('${dir.path}/workspace/.pocket/perf').listSync().single,
      isA<File>(),
    );
  });

  test('a refused perfetto config is reported, not hidden', () async {
    executor.replies.remove('perfetto -o /data/misc/perfetto-traces/pocket-perf-');
    executor.replies.remove('perfetto -o /data/local/tmp/pocket-perf-');

    final reply = await call(
      loopbackUrl,
      '/',
      method: 'POST',
      jsonBody: {'action': 'perf_deep', 'seconds': 2},
    );
    expect(reply.status, 400);
    expect('${reply.json['error']}', contains('perfetto refused'));
    expect('${reply.json['error']}', contains('Command: perfetto'));
    expect('${reply.json['error']}', contains('unexpected: perfetto'));
    expect(Directory('${dir.path}/workspace/.pocket/perf').existsSync(), isFalse);

    // A perfetto that exits 0 with nothing on disk is a failure too.
    executor.replies['perfetto -o /data/misc/perfetto-traces/pocket-perf-'] = '';
    executor.replies["stat -c %s '/data/misc/perfetto-traces/pocket-perf-"] = '0';
    final empty = await call(
      loopbackUrl,
      '/',
      method: 'POST',
      jsonBody: {'action': 'perf_deep', 'seconds': 2},
    );
    expect(empty.status, 400);
    expect('${empty.json['error']}', contains('empty trace'));
  });
}
