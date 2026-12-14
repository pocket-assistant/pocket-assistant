import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pocketassistant/agent/agent_harness.dart';
import 'package:pocketassistant/agent/rpc_harness.dart';
import 'package:pocketassistant/audit/call_audit.dart';
import 'package:pocketassistant/perf/perf_log.dart';

Future<RpcHarness> fakePi(
  String body, {
  Duration turnTimeout = const Duration(seconds: 5),
  CallAudit? audit,
  String origin = 'chat',
  String sessionId = 'pocket',
  bool freshSession = false,
  bool Function()? approvalPending,
  void Function(Directory directory)? onDirectory,
}) async {
  final directory = await Directory.systemTemp.createTemp('rpc_harness_test_');
  onDirectory?.call(directory);
  final file = File('${directory.path}/pi.sh');
  await file.writeAsString('#!/bin/sh\n$body\n');
  await Process.run('chmod', ['+x', file.path]);
  final harness = RpcHarness(
    executable: file.path,
    arguments: const [],
    turnTimeout: turnTimeout,
    audit: audit,
    origin: origin,
    sessionId: sessionId,
    freshSession: freshSession,
    approvalPending: approvalPending,
  );
  addTearDown(() async {
    await harness.dispose();
    await directory.delete(recursive: true);
  });
  return harness;
}

String textOf(List<AgentEvent> events) {
  var text = '';
  for (final event in events) {
    if (event is AgentTextDelta) text = event.text;
  }
  return text;
}

String failureOf(List<AgentEvent> events) =>
    events.whereType<AgentFailed>().single.message;

void main() {
  test(
    'two turns share one stdout and do not repeat the first answer',
    () async {
      final harness = await fakePi(r'''
while IFS= read -r line; do
  printf '%s\n' '{"type":"message_update","assistantMessageEvent":{"type":"text_delta","delta":"hello"}}'
  printf '%s\n' '{"type":"agent_settled","aborted":false}'
done
''');

      final first = await harness.send('one').toList();
      final second = await harness.send('two').toList();

      expect(textOf(first), 'hello');
      expect(textOf(second), 'hello');
      expect(first.whereType<AgentFailed>(), isEmpty);
      expect(second.whereType<AgentFailed>(), isEmpty);
    },
  );

  test('a rejected prompt response fails the turn with its error', () async {
    final harness = await fakePi(r'''
read -r line
printf '%s\n' '{"type":"response","command":"prompt","success":false,"error":"No API key accepted"}'
''');

    final events = await harness.send('hello').toList();

    expect(failureOf(events), contains('No API key accepted'));
  });

  test('message_end with an error surfaces errorMessage', () async {
    final harness = await fakePi(r'''
read -r line
printf '%s\n' '{"type":"message_end","message":{"role":"assistant","stopReason":"error","errorMessage":"invalid api key"}}'
''');

    final events = await harness.send('hello').toList();

    expect(failureOf(events), contains('invalid api key'));
  });

  test('agent_settled aborted fails instead of settling', () async {
    final harness = await fakePi(r'''
read -r line
printf '%s\n' '{"type":"agent_settled","aborted":true}'
''');

    final events = await harness.send('hello').toList();

    expect(failureOf(events), contains('aborted'));
    expect(events.whereType<AgentSettled>(), isEmpty);
  });

  test('process exit mid-turn fails with the exit code', () async {
    final harness = await fakePi(r'''
read -r line
printf '%s\n' '{"type":"message_update","assistantMessageEvent":{"type":"text_delta","delta":"half"}}'
exit 7
''');

    final events = await harness.send('hello').toList();

    expect(textOf(events), 'half');
    expect(failureOf(events), contains('exited'));
    expect(failureOf(events), contains('7'));
  });

  test('a process that died mid-turn is replaced on the next turn', () async {
    final harness = await fakePi(r'''
marker="$0.marker"
read -r line
if [ ! -f "$marker" ]; then
  : > "$marker"
  printf '%s
' '{"type":"message_update","assistantMessageEvent":{"type":"text_delta","delta":"half"}}'
  exit 7
fi
printf '%s
' '{"type":"message_update","assistantMessageEvent":{"type":"text_delta","delta":"whole"}}'
printf '%s
' '{"type":"agent_settled","aborted":false}'
''');

    final first = await harness.send('one').toList();
    expect(failureOf(first), contains('exited'));

    final second = await harness.send('two').toList();
    expect(textOf(second), 'whole');
    expect(second.whereType<AgentFailed>(), isEmpty);
  });

  test('a turn that never settles times out and resets the process', () async {
    final harness = await fakePi(r'''
read -r line
read -r again
''', turnTimeout: const Duration(milliseconds: 100));

    final events = await harness.send('hello').toList();

    expect(failureOf(events), contains('did not answer'));
  });

  test(
    'a turn waiting on approval suspends the timeout until it settles',
    () async {
      final settled = Completer<void>();
      late File trigger;
      var probes = 0;
      final harness = await fakePi(
        r'''
read -r line
while [ ! -f "$0.go" ]; do sleep 0.02; done
printf '%s
' '{"type":"message_update","assistantMessageEvent":{"type":"text_delta","delta":"approved"}}'
printf '%s
' '{"type":"agent_settled","aborted":false}'
''',
        turnTimeout: const Duration(milliseconds: 80),
        onDirectory: (directory) =>
            trigger = File('${directory.path}/pi.sh.go'),
        approvalPending: () {
          probes++;
          if (probes >= 2 && !settled.isCompleted) settled.complete();
          return true;
        },
      );

      final result = harness.send('hello').toList();
      await settled.future.timeout(const Duration(seconds: 2));
      trigger.writeAsStringSync('go');
      final events = await result;

      expect(probes, greaterThanOrEqualTo(2));
      expect(textOf(events), 'approved');
      expect(events.whereType<AgentFailed>(), isEmpty);
      expect(events.whereType<AgentSettled>(), hasLength(1));
    },
  );

  test('a turn with no pending approval times out', () async {
    var probes = 0;
    final harness = await fakePi(
      r'''
read -r line
read -r again
''',
      turnTimeout: const Duration(milliseconds: 80),
      approvalPending: () {
        probes++;
        return false;
      },
    );

    final events = await harness.send('hello').toList();

    expect(failureOf(events), contains('did not answer'));
    expect(probes, greaterThan(0));
  });

  test('the default turn timeout leaves room for real tool work', () async {
    final harness = RpcHarness(executable: 'pi', arguments: const []);
    expect(harness.turnTimeout, const Duration(minutes: 15));
    await harness.dispose();
  });

  test(
    'a fresh-session worker switches sessions and keeps the process',
    () async {
      final directory = Directory.systemTemp.createTempSync('rpc_session_');
      addTearDown(() => directory.deleteSync(recursive: true));
      final audit = CallAudit(directory: directory);
      final harness = await fakePi(
        r'''
while IFS= read -r line; do
  id=$(printf '%s' "$line" | sed 's/.*"id":"\([^"]*\)".*/\1/')
  case "$line" in
    *'"type":"new_session"'*)
      printf '{"id":"%s","type":"response","command":"new_session","success":true,"data":{"cancelled":false}}\n' "$id"
      ;;
    *'"type":"get_state"'*)
      printf '{"id":"%s","type":"response","command":"get_state","success":true,"data":{"sessionId":"s-42"}}\n' "$id"
      ;;
    *'"type":"prompt"'*)
      printf '%s\n' '{"type":"tool_execution_start","toolCallId":"c1","toolName":"read","args":{}}'
      printf '%s\n' '{"type":"tool_execution_end","toolCallId":"c1","result":"ok","isError":false,"durationMs":2}'
      printf '%s\n' '{"type":"agent_settled","aborted":false}'
      ;;
  esac
done
''',
        audit: audit,
        freshSession: true,
      );

      harness.origin = 'task:t-9';
      final first = await harness.send('one').toList();

      expect(first.whereType<AgentFailed>(), isEmpty);
      expect(first.whereType<AgentSettled>(), hasLength(1));
      // get_state names the session new_session created, not the launch id.
      expect(harness.sessionId, 's-42');
      final row = jsonDecode(audit.tail().single) as Map<String, Object?>;
      expect(row['session'], 's-42');
      expect(row['origin'], 'task:t-9');

      harness.origin = 'review';
      final second = await harness.send('two').toList();
      expect(second.whereType<AgentSettled>(), hasLength(1));
      expect(
        jsonDecode(audit.tail().last)['origin'],
        'review',
        reason: 'a warm worker relabels each run',
      );
    },
  );

  test(
    'a refused new_session fails the run instead of reusing context',
    () async {
      final harness = await fakePi(r'''
read -r line
id=$(printf '%s' "$line" | sed 's/.*"id":"\([^"]*\)".*/\1/')
printf '{"id":"%s","type":"response","command":"new_session","success":false,"error":"cancelled"}\n' "$id"
''', freshSession: true);

      final events = await harness.send('go').toList();

      expect(failureOf(events), contains('fresh session'));
      expect(harness.sessionId, 'pocket');
    },
  );

  test('tool events become audit records with origin and parent', () async {
    final directory = Directory.systemTemp.createTempSync('rpc_audit_');
    addTearDown(() => directory.deleteSync(recursive: true));
    final audit = CallAudit(directory: directory);
    final harness = await fakePi(
      r'''
read -r line
printf '%s
' '{"type":"tool_execution_start","toolCallId":"c1","toolName":"codemode","args":{"code":"await tools.read()"}}'
printf '%s
' '{"type":"tool_execution_start","toolCallId":"c2","toolName":"read","parentToolCallId":"c1","args":{"path":"/workspace/a"}}'
printf '%s
' '{"type":"tool_execution_end","toolCallId":"c2","result":"hello","isError":false,"durationMs":5}'
printf '%s
' '{"type":"tool_execution_end","toolCallId":"c1","result":{"ok":true},"isError":false,"durationMs":9}'
printf '%s
' '{"type":"agent_settled","aborted":false}'
''',
      audit: audit,
      origin: 'task:t-1',
      sessionId: 'task-t-1',
    );

    final events = await harness.send('go').toList();

    expect(events.whereType<AgentSettled>(), hasLength(1));
    expect(events.whereType<AgentFailed>(), isEmpty);
    final records = audit
        .tail()
        .map((line) => jsonDecode(line) as Map<String, Object?>)
        .toList();
    expect(records, hasLength(2));

    final nested = records.first;
    expect(nested['tool'], 'read');
    expect(nested['call'], 'req-1/2');
    expect(nested['parent'], 'req-1/1');
    expect(nested['session'], 'task-t-1');
    expect(nested['origin'], 'task:t-1');
    expect(nested['turn'], 'req-1');
    expect(nested['durationMs'], 5);

    final outer = records.last;
    expect(outer['tool'], 'codemode');
    expect(outer['call'], 'req-1/1');
    expect(outer['parent'], isNull);
    expect(outer['code'], contains('tools.read'));
    expect(outer['durationMs'], 9);
  });

  test('stderr diagnostics keep only the last fifty lines', () async {
    final harness = await fakePi(r'''
while IFS= read -r line; do
  i=0
  while [ $i -lt 60 ]; do
    echo "warning $i" >&2
    i=$((i+1))
  done
  printf '%s
' '{"type":"agent_settled","aborted":false}'
done
''');

    final events = await harness.send('hello').toList();
    for (var i = 0; i < 30 && harness.diagnostics.length < 50; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }

    expect(events.whereType<AgentFailed>(), isEmpty);
    expect(harness.diagnostics, hasLength(50));
    expect(harness.diagnostics.last, 'warning 59');
  });

  test('a settled turn leaves the timings the agent reads', () async {
    final workspace = Directory.systemTemp.createTempSync('rpc_perf_');
    PerfLog.enabled = true;
    PerfLog.attach(workspace);
    addTearDown(() {
      PerfLog.detach();
      PerfLog.enabled = false;
      workspace.deleteSync(recursive: true);
    });
    final harness = await fakePi(r'''
read -r line
printf '%s
' '{"type":"message_update","assistantMessageEvent":{"type":"text_delta","delta":"hi"}}'
printf '%s
' '{"type":"tool_execution_start","toolCallId":"c1","toolName":"read","args":{}}'
printf '%s
' '{"type":"tool_execution_end","toolCallId":"c1","result":"ok","isError":false,"durationMs":7}'
printf '%s
' '{"type":"agent_settled","aborted":false}'
''');

    await harness.send('go').toList();

    final rows = File('${workspace.path}/.pocket/perf.jsonl')
        .readAsLinesSync()
        .map((line) => jsonDecode(line) as Map<String, Object?>)
        .toList();
    final names = rows.map((row) => '${row['layer']}/${row['name']}').toList();
    expect(
      names,
      containsAll(['harness/cold_start', 'model/first_token', 'turn/total']),
    );
    // Tool durations stay in calls.jsonl; perf.jsonl must not repeat them.
    expect(names.where((name) => name.startsWith('tool/')), isEmpty);
  });

  test('with timings off a turn writes nothing', () async {
    final workspace = Directory.systemTemp.createTempSync('rpc_perf_off_');
    PerfLog.detach();
    PerfLog.enabled = false;
    addTearDown(() => workspace.deleteSync(recursive: true));
    // Even an explicit attach must not make the directory while disabled.
    PerfLog.attach(workspace);
    final harness = await fakePi(r'''
read -r line
printf '%s
' '{"type":"agent_settled","aborted":false}'
''');

    await harness.send('go').toList();

    expect(Directory('${workspace.path}/.pocket').existsSync(), isFalse);
  });

  test('/proc stat parsing handles a comm with spaces and parens', () {
    final parsed = parseProcStat(
      '1234 (pi (worker) x) S 1 1234 1234 0 -1 4194560 1234 0 0 0 41 17 0 0 20 0 1 0 999 123456789 1234 18446744073709551615',
    );
    expect(parsed, isNotNull);
    expect(parsed!.ppid, 1);
    expect(parsed.ticks, 58);
    expect(parseProcStat('not a stat line'), isNull);
    expect(parseProcStat('1 (x) S 0'), isNull);
  });
}
