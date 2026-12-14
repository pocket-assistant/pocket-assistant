import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pocketassistant/perf/perf_log.dart';

void main() {
  late Directory root;
  late Directory workspace;

  setUp(() {
    root = Directory.systemTemp.createTempSync('perf_log_test_');
    workspace = Directory('${root.path}/workspace')..createSync();
    PerfLog.enabled = true;
    PerfLog.attach(workspace);
  });

  tearDown(() {
    PerfLog.detach();
    PerfLog.enabled = false;
    root.deleteSync(recursive: true);
  });

  File log() => File('${workspace.path}/.pocket/perf.jsonl');

  test('a span is one JSONL row the guest can parse', () {
    PerfLog.span('build', 'context', ms: 42, meta: {'origin': 'chat'});
    PerfLog.flush();

    final row =
        jsonDecode(log().readAsLinesSync().single) as Map<String, Object?>;
    expect(row['layer'], 'build');
    expect(row['name'], 'context');
    expect(row['ms'], 42);
    expect((row['meta'] as Map<String, Object?>)['origin'], 'chat');
    expect(DateTime.parse(row['ts'] as String), isNotNull);
  });

  test('a span buffers its row until the flush', () {
    PerfLog.span('frame', 'frame', ms: 33);
    expect(log().existsSync(), isFalse);

    PerfLog.flush();
    expect(log().readAsLinesSync(), hasLength(1));
  });

  test('the log rotates instead of growing without bound', () {
    final original = PerfLog.maxBytes;
    PerfLog.maxBytes = 200;
    addTearDown(() => PerfLog.maxBytes = original);

    for (var i = 0; i < 6; i++) {
      PerfLog.span('turn', 'total', ms: i);
      PerfLog.flush();
    }

    final rotated = File('${workspace.path}/.pocket/perf.1.jsonl');
    expect(rotated.existsSync(), isTrue);
    expect(log().readAsLinesSync().length, lessThan(6));
  });

  test('a detached sink writes nothing', () {
    PerfLog.detach();
    PerfLog.span('turn', 'total', ms: 1);
    PerfLog.flush();
    expect(log().existsSync(), isFalse);
  });

  test('while disabled there is no directory and no row', () {
    PerfLog.detach();
    PerfLog.enabled = false;
    final other = Directory('${root.path}/off')..createSync();

    PerfLog.attach(other);
    PerfLog.span('turn', 'total', ms: 1);
    PerfLog.flush();

    expect(Directory('${other.path}/.pocket').existsSync(), isFalse);
  });
}
