import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pocketassistant/audit/call_audit.dart';

void main() {
  late Directory dir;
  late CallAudit audit;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('call-audit');
    audit = CallAudit(directory: dir);
  });

  tearDown(() => dir.deleteSync(recursive: true));

  File active() => File('${dir.path}/calls.jsonl');

  List<Map<String, Object?>> records([File? source]) {
    final file = source ?? active();
    if (!file.existsSync()) return const [];
    return file
        .readAsLinesSync()
        .where((line) => line.trim().isNotEmpty)
        .map((line) => jsonDecode(line) as Map<String, Object?>)
        .toList();
  }

  Map<String, Object?> start(
    String id,
    String tool, {
    Object? args,
    String? parent,
  }) => {
    'type': 'tool_execution_start',
    'toolCallId': id,
    'toolName': tool,
    'args': ?args,
    'parentToolCallId': ?parent,
  };

  Map<String, Object?> end(
    String id, {
    Object? result,
    bool isError = false,
    int? durationMs,
  }) => {
    'type': 'tool_execution_end',
    'toolCallId': id,
    'result': result,
    'isError': isError,
    'durationMs': ?durationMs,
  };

  void record(Map<String, Object?> event, {String turn = 'req-1'}) =>
      audit.record(event, session: 'pocket', origin: 'chat', turn: turn);

  test('a start and end pair writes one recorded call', () {
    record(start('c1', 'bash', args: {'command': 'ls -la'}));
    expect(records(), isEmpty, reason: 'a call is recorded when it ends');

    record(end('c1', result: 'total 0', durationMs: 812));

    final call = records().single;
    expect(call['tool'], 'bash');
    expect(call['args'], contains('ls -la'));
    expect(call['durationMs'], 812);
    expect(call['status'], 'ok');
    expect(call['call'], 'req-1/1');
    expect(call['parent'], isNull);
    expect(call['session'], 'pocket');
    expect(call['origin'], 'chat');
    expect(call['turn'], 'req-1');
    expect(DateTime.parse(call['ts'] as String).isUtc, isTrue);
  });

  test('an error ends the record without an event duration', () {
    record(start('c1', 'bash', args: {'command': 'nope'}));
    record(end('c1', result: 'permission denied', isError: true));

    final call = records().single;
    expect(call['status'], 'error');
    expect(call['result'], contains('permission denied'));
    expect(call['durationMs'], greaterThanOrEqualTo(0));
  });

  test('nested calls keep the outer call as parent and capture the script', () {
    record(
      start('outer', 'codemode', args: {'code': 'await tools.bash()'}),
      turn: 'req-2',
    );
    record(start('inner', 'bash', args: {'command': 'ls'}, parent: 'outer'),
        turn: 'req-2');
    record(end('inner', result: 'ok', durationMs: 5), turn: 'req-2');
    record(end('outer', result: {'calls': []}, durationMs: 9), turn: 'req-2');

    final all = records();
    expect(all, hasLength(2));

    final nested = all.first;
    expect(nested['tool'], 'bash');
    expect(nested['call'], 'req-2/2');
    expect(nested['parent'], 'req-2/1');
    expect(nested['code'], isNull);

    final outer = all.last;
    expect(outer['tool'], 'codemode');
    expect(outer['call'], 'req-2/1');
    expect(outer['parent'], isNull);
    expect(outer['code'], contains('tools.bash'));
  });

  test('credentials are redacted before the record is written', () {
    record(
      start(
        'c1',
        'bash',
        args: {
          'command':
              'curl -H "Authorization: Bearer abcdefghijklmnopqrstuvwxyz" '
                  'https://example.test/ghp_abcdefghijklmnopqrstuvwxyz',
        },
      ),
    );
    record(
      end('c1', result: 'key sk-abcdefghijklmnopqrstuvwxyz', durationMs: 1),
    );

    final call = records().single;
    final text = '${call['args']} ${call['result']}';
    expect(text, isNot(contains('abcdefghijklmnopqrstuvwxyz')));
    expect(text, contains('[redacted]'));
  });

  test('a credential in the script body is redacted too', () {
    record(
      start(
        'c1',
        'codemode',
        args: {'code': 'const key = "ghp_abcdefghijklmnopqrstuvwxyz";'},
      ),
    );
    record(end('c1', durationMs: 1));

    final call = records().single;
    expect(call['code'], isNot(contains('abcdefghijklmnopqrstuvwxyz')));
    expect(call['code'], contains('[redacted]'));
  });

  test('args, code and result are capped with a truncation marker', () {
    const marker = '…[truncated]';
    record(
      start(
        'c1',
        'codemode',
        args: {'code': 'x' * 20000, 'note': 'y' * 9000},
      ),
    );
    record(end('c1', result: 'z' * 9000, durationMs: 1));

    final call = records().single;
    expect((call['code'] as String).length, 8192 + marker.length);
    expect(call['code'], endsWith(marker));
    expect((call['args'] as String).length, 4096 + marker.length);
    expect((call['result'] as String).length, 4096 + marker.length);
  });

  test('the file rotates to one backup and only the newest records survive',
      () {
    final small = CallAudit(directory: dir, maxBytes: 400);
    for (var i = 0; i < 10; i++) {
      small.record(
        start('c$i', 'bash', args: {'command': 'echo $i'}),
        session: 'pocket',
        origin: 'chat',
        turn: 'req-4',
      );
      small.record(
        end('c$i', result: 'ok', durationMs: 1),
        session: 'pocket',
        origin: 'chat',
        turn: 'req-4',
      );
    }

    final backup = File('${dir.path}/calls.1.jsonl');
    expect(backup.existsSync(), isTrue);
    expect(
      dir
          .listSync()
          .whereType<File>()
          .map((file) => file.uri.pathSegments.last)
          .where((name) => name.startsWith('calls'))
          .toSet(),
      {'calls.jsonl', 'calls.1.jsonl'},
    );
    final newest = records().last;
    expect(newest['call'], 'req-4/10');
    expect(records().length + records(backup).length, lessThan(10));
  });

  test('tail keeps the newest lines and a missing file is empty', () {
    expect(audit.tail(), isEmpty);

    for (var i = 0; i < 3; i++) {
      record(start('c$i', 'read', args: {'path': '/workspace/$i'}));
      record(end('c$i', result: 'ok', durationMs: 1));
    }

    final tail = audit.tail(lines: 2);
    expect(tail, hasLength(2));
    expect(tail.first, contains('"call":"req-1/2"'));
    expect(tail.last, contains('"call":"req-1/3"'));
  });
}
