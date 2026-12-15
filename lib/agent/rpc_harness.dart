import 'package:flutter/foundation.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../audit/call_audit.dart';
import '../perf/perf_log.dart';
import 'agent_harness.dart';

/// Speaks Pi's RPC mode: JSONL on stdin, JSONL events on stdout.
///
/// Only the records the UI needs are interpreted. Everything else is ignored on
/// purpose — a client that reacts to every event eventually renders tool calls,
/// and Chat is not allowed to show those.
class RpcHarness implements AgentHarness, RunOrigin {
  RpcHarness({
    required this.executable,
    required this.arguments,
    this.workingDirectory,
    this.environment,
    this.turnTimeout = const Duration(minutes: 15),
    this.audit,
    this.sessionId = 'pocket',
    this.origin = 'chat',
    this.freshSession = false,
    this.approvalPending,
  });

  /// Usually the proot binary; it launches Pi inside the Alpine rootfs.
  final String executable;
  final List<String> arguments;
  final String? workingDirectory;
  final Map<String, String>? environment;

  /// No single turn may outlive this while it is not waiting for approval. A
  /// dead process, or a prompt Pi never answered, must not leave Chat spinning
  /// forever.
  final Duration turnTimeout;

  /// True while the current turn is waiting on an approval card. The turn
  /// timeout is re-armed instead of failing while approval is pending.
  final bool Function()? approvalPending;

  /// Side channel for the call audit. Null keeps the old behaviour: tool events
  /// stay invisible to the app.
  final CallAudit? audit;

  /// The active Pi session. A warm worker replaces it per run, so this is read
  /// at the time a row is written rather than captured at construction.
  String sessionId;

  /// `chat`, `proactive`, `task:<id>` or `review`. Proactive and review share
  /// a Pi session, so the session id alone cannot tell them apart. A warm worker
  /// sets this before each run.
  String origin;

  /// Start a new session inside the live process before each prompt. This is
  /// what makes one warm read-only worker safe to reuse: no run inherits the
  /// previous run's messages.
  final bool freshSession;

  Process? _process;
  StreamSubscription<String>? _stdout;
  StreamController<Map<String, Object?>>? _turnRecords;
  final List<String> _pending = [];
  int _nextId = 1;

  String _buffer = '';

  @override
  Stream<AgentEvent> send(String text) async* {
    // Each turn starts empty. Reusing the previous buffer makes turn two repeat
    // turn one, which reads as the model answering twice.
    _buffer = '';
    final runOrigin = origin;

    final turnClock = Stopwatch()..start();
    // Only a process this turn started is a cold start; a warm Pi's first record
    // is just the model answering.
    final cold = _process == null ? (Stopwatch()..start()) : null;

    Process process;
    try {
      process = await _ensureStarted();
    } on ProcessException catch (e) {
      yield AgentFailed('Pi could not start: ${e.message}');
      return;
    }

    if (freshSession) {
      final switched = await _beginSession(process);
      if (!switched) {
        _resetProcess(process);
        yield const AgentFailed('Pi could not start a fresh session.');
        return;
      }
    }

    final id = 'req-${_nextId++}';
    final turn = StreamController<Map<String, Object?>>();
    _turnRecords = turn;
    Timer? deadline;
    var settled = false;
    var sawRecord = false;
    var sawDelta = false;
    int? cpuBefore;

    try {
      final prompt = jsonEncode({'id': id, 'type': 'prompt', 'message': text});
      try {
        process.stdin.writeln(prompt);
        await process.stdin.flush().timeout(turnTimeout);
      } on TimeoutException {
        _resetProcess(process);
        yield const AgentFailed('Pi did not answer in time. Try again.');
        return;
      } catch (_) {
        // The old process may have exited between turns before its exit future
        // fired. Reset it and let the next send start a fresh one.
        _resetProcess(process);
        try {
          process = await _ensureStarted();
          process.stdin.writeln(prompt);
          await process.stdin.flush().timeout(turnTimeout);
        } on TimeoutException {
          _resetProcess(process);
          yield const AgentFailed('Pi did not answer in time. Try again.');
          return;
        } catch (_) {
          _resetProcess(process);
          yield const AgentFailed(
            'Pi is not running. Open Settings › About › Runtime and try again.',
          );
          return;
        }
      }

      // From here the wait is the model's, not the process start's.
      final waited = Stopwatch()..start();
      // /proc is only worth reading while timings are recorded.
      cpuBefore = PerfLog.enabled ? _cpuMs(process.pid) : null;
      yield const AgentStatusChanged('Working…');
      void armDeadline() {
        deadline = Timer(turnTimeout, () {
          if (turn.isClosed) return;
          // An approval card waits indefinitely, so the turn timeout suspends
          // while one is pending and starts a fresh interval once it clears.
          if (approvalPending?.call() == true) {
            armDeadline();
            return;
          }
          turn.addError(TimeoutException('turn timed out'));
        });
      }

      armDeadline();

      await for (final record in turn.stream) {
        if (!sawRecord) {
          sawRecord = true;
          final watch = cold;
          if (watch != null) {
            PerfLog.span(
              'harness',
              'cold_start',
              ms: watch.elapsedMilliseconds,
              meta: {'origin': runOrigin},
            );
          }
        }
        final type = record['type'];
        if (type == 'message_update') {
          final inner = record['assistantMessageEvent'];
          if (inner is Map && inner['type'] == 'text_delta') {
            final delta = inner['delta'];
            if (delta is String && delta.isNotEmpty) {
              if (!sawDelta) {
                sawDelta = true;
                PerfLog.span(
                  'model',
                  'first_token',
                  ms: waited.elapsedMilliseconds,
                  meta: {'origin': runOrigin},
                );
              }
              yield AgentTextDelta(_accumulate(delta));
            }
          }
        } else if (type == 'tool_execution_start') {
          _recordToolEvent(record, id, runOrigin);
          // Tools exist but never surface in Chat; the label is all the user sees.
          yield const AgentStatusChanged('Working…');
        } else if (type == 'tool_execution_end') {
          // Tool durations live in CallAudit's calls.jsonl; one source of truth.
          _recordToolEvent(record, id, runOrigin);
        } else if (type == 'response') {
          // A prompt that Pi refuses is answered with success:false, not with an
          // agent event. Waiting for agent_settled here would hang forever.
          if (record['success'] == false) {
            yield AgentFailed(_rejectionMessage(record));
            return;
          }
        } else if (type == 'message_end') {
          final message = record['message'];
          if (message is Map) {
            final stopReason = message['stopReason'];
            final errorMessage = message['errorMessage'];
            if (stopReason == 'aborted') {
              yield const AgentFailed(
                'The turn was aborted before an answer arrived.',
              );
              return;
            }
            if (stopReason == 'error' ||
                (errorMessage is String && errorMessage.isNotEmpty)) {
              yield AgentFailed(_messageError(stopReason, errorMessage));
              return;
            }
          }
        } else if (type == 'agent_settled') {
          settled = true;
          if (record['aborted'] == true) {
            yield const AgentFailed(
              'The turn was aborted before an answer arrived.',
            );
            return;
          }
          yield const AgentSettled();
          return;
        } else if (type == 'error') {
          yield AgentFailed((record['message'] ?? 'unknown error').toString());
          return;
        }
      }

      // stdout closed without agent_settled: the process died mid-turn.
      final exit = await _exitCode(process);
      _resetProcess(process);
      yield AgentFailed(_exitMessage(exit));
    } on TimeoutException {
      _resetProcess(process);
      yield const AgentFailed('Pi did not answer in time. Try again.');
    } catch (e) {
      _resetProcess(process);
      yield AgentFailed('Pi stopped: $e');
    } finally {
      deadline?.cancel();
      if (identical(_turnRecords, turn)) _turnRecords = null;
      await turn.close();
      _timeTurn(
        turnClock,
        runOrigin,
        settled: settled,
        cpuBefore: cpuBefore,
        process: process,
      );
    }
  }

  /// One row per turn plus the process tree's CPU delta. Two reads, not a
  /// sampler: coarse on purpose. It separates "CPU" from "waiting"; attributing
  /// time inside the turn needs the deep dive in docs/OPTIMIZE.md.
  void _timeTurn(
    Stopwatch clock,
    String origin, {
    required bool settled,
    int? cpuBefore,
    Process? process,
  }) {
    final cpuAfter = cpuBefore == null || process == null
        ? null
        : _cpuMs(process.pid);
    PerfLog.span(
      'turn',
      settled ? 'total' : 'aborted',
      ms: clock.elapsedMilliseconds,
      meta: {'origin': origin, 'session': sessionId},
    );
    if (cpuBefore != null && cpuAfter != null) {
      PerfLog.span(
        'proc',
        'cpu',
        ms: cpuAfter - cpuBefore,
        meta: {'origin': origin},
      );
    }
    // The report reads the file, so the turn that just ended must be on disk.
    PerfLog.flush();
  }

  /// Starts an empty session in the live process. `new_session` is Pi 1.8's RPC
  /// command for it; `get_state` supplies the id the new session got, which is
  /// what audit and perf rows must name.
  Future<bool> _beginSession(Process process) async {
    final switched = await _request(process, 'new_session');
    if (switched == null || switched['success'] != true) return false;
    final data = switched['data'];
    if (data is Map && data['cancelled'] == true) return false;
    final state = await _request(process, 'get_state');
    if (state == null || state['success'] != true) return false;
    final info = state['data'];
    final id = info is Map ? info['sessionId'] : null;
    if (id is String && id.isNotEmpty) sessionId = id;
    return true;
  }

  /// One RPC command and its response. Records that arrive while no turn is
  /// running have nowhere else to go, so this owns the stdout route briefly.
  Future<Map<String, Object?>?> _request(Process process, String type) async {
    final id = 'session-${_nextId++}';
    final records = StreamController<Map<String, Object?>>();
    final response = Completer<Map<String, Object?>?>();
    final subscription = records.stream.listen(
      (record) {
        if (record['type'] == 'response' &&
            record['id'] == id &&
            !response.isCompleted) {
          response.complete(record);
        }
      },
      onError: (Object error, StackTrace stack) {
        if (!response.isCompleted) response.completeError(error, stack);
      },
      onDone: () {
        // The process exited while the command was in flight.
        if (!response.isCompleted) response.complete(null);
      },
    );
    final previous = _turnRecords;
    _turnRecords = records;
    try {
      process.stdin.writeln(jsonEncode({'id': id, 'type': type}));
      await process.stdin.flush();
      return await response.future.timeout(const Duration(seconds: 30));
    } on TimeoutException {
      return null;
    } catch (_) {
      return null;
    } finally {
      await subscription.cancel();
      if (identical(_turnRecords, records)) _turnRecords = previous;
      await records.close();
    }
  }

  /// The audit never fails a turn: a broken sink is logged and forgotten.
  void _recordToolEvent(
    Map<String, Object?> record,
    String turn,
    String origin,
  ) {
    final audit = this.audit;
    if (audit == null) return;
    try {
      audit.record(record, session: sessionId, origin: origin, turn: turn);
    } catch (e) {
      debugPrint('audit: could not record call: $e');
    }
  }

  String _accumulate(String delta) {
    _buffer += delta;
    return _buffer;
  }

  /// stdout is single-subscription: listening once per turn throws on turn two.
  /// The stream lives as long as the process, and [send] takes records from it
  /// through a fresh controller per turn.
  void _listenTo(Process process) {
    _stdout = process.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(
          _onLine,
          onError: (Object error, StackTrace stack) =>
              _turnRecords?.addError(error, stack),
          onDone: () => _turnRecords?.close(),
        );
  }

  void _onLine(String line) {
    if (line.trim().isEmpty) return;
    try {
      final decoded = jsonDecode(line);
      if (decoded is Map<String, Object?>) _turnRecords?.add(decoded);
    } on FormatException {
      // stderr carries diagnostics; a non-JSON line on stdout is not fatal.
      return;
    }
  }

  Future<Process> _ensureStarted() async {
    final existing = _process;
    if (existing != null) return existing;
    final process = await Process.start(
      executable,
      arguments,
      workingDirectory: workingDirectory,
      environment: environment,
    );
    _pending.clear();
    process.stderr
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen((line) {
          _pending.add(line);
          // Only the tail is ever shown with an error; a long session must not keep
          // every warning it ever printed.
          if (_pending.length > 50) _pending.removeAt(0);
          // Pi writes diagnostics to stderr and protocol records to stdout; without this
          // an MCP server that fails to connect is invisible on the device.
          debugPrint('pi: $line');
        });
    _listenTo(process);
    process.exitCode.then((_) {
      if (identical(_process, process)) _process = null;
    });
    _process = process;
    return process;
  }

  void _resetProcess(Process process) {
    if (identical(_process, process)) {
      _process = null;
      _stdout?.cancel();
      _stdout = null;
    }
    process.kill();
  }

  Future<int?> _exitCode(Process process) async {
    try {
      return await process.exitCode.timeout(const Duration(seconds: 1));
    } on TimeoutException {
      return null;
    }
  }

  String _rejectionMessage(Map<String, Object?> record) {
    final error = record['error'];
    if (error is String && error.trim().isNotEmpty) {
      return 'Pi rejected the prompt: ${error.trim()}';
    }
    return 'Pi rejected the prompt.';
  }

  String _messageError(Object? stopReason, Object? errorMessage) {
    if (errorMessage is String && errorMessage.trim().isNotEmpty) {
      return 'Pi stopped: ${errorMessage.trim()}';
    }
    return 'Pi stopped with an error (${stopReason ?? 'error'}).';
  }

  String _exitMessage(int? code) {
    final head = code == null
        ? 'Pi exited before answering'
        : 'Pi exited before answering (code $code)';
    final tail = _diagnosticsTail;
    return tail.isEmpty ? head : '$head. $tail';
  }

  String get _diagnosticsTail {
    final text = _pending.join().trim();
    if (text.isEmpty) return '';
    final lines = const LineSplitter().convert(text);
    final tail = lines.length <= 3
        ? text
        : lines.sublist(lines.length - 3).join(' ');
    return tail.length <= 400 ? tail : tail.substring(tail.length - 400);
  }

  /// Diagnostics Pi wrote to stderr. Exposed for the runtime screen, not Chat.
  List<String> get diagnostics => List.unmodifiable(_pending);

  @override
  Future<void> restart() async {
    _process?.kill();
    _process = null;
  }

  @override
  Future<void> dispose() async {
    final turn = _turnRecords;
    _turnRecords = null;
    await turn?.close();
    await _stdout?.cancel();
    _stdout = null;
    final process = _process;
    _process = null;
    process?.kill();
  }
}

/// The parent pid and total CPU ticks of one `/proc/<pid>/stat` line, or null
/// when the line is short or malformed. The comm field may contain spaces and
/// parentheses, so every field is counted from the last `)`.
({int ppid, int ticks})? parseProcStat(String stat) {
  final close = stat.lastIndexOf(')');
  if (close < 0) return null;
  final fields = stat.substring(close + 2).split(' ');
  if (fields.length < 13) return null;
  final ppid = int.tryParse(fields[1]);
  final utime = int.tryParse(fields[11]);
  final stime = int.tryParse(fields[12]);
  if (ppid == null || utime == null || stime == null) return null;
  return (ppid: ppid, ticks: utime + stime);
}

/// Total CPU time of [pid] and its descendants, in milliseconds. Null when
/// /proc cannot be read, which is the normal case for a process that exited,
/// and null without a /proc scan at all while timings are off.
///
/// PRoot is the tracer, so its own time is part of the number; that is the
/// overhead this runtime should be judged on.
int? _cpuMs(int pid) {
  if (!PerfLog.enabled) return null;
  try {
    final children = <int, List<int>>{};
    final ticks = <int, int>{};
    for (final entry in Directory('/proc').listSync()) {
      final path = entry.path;
      final id = int.tryParse(path.substring(path.lastIndexOf('/') + 1));
      if (id == null) continue;
      String stat;
      try {
        stat = File('$path/stat').readAsStringSync();
      } catch (_) {
        // Another app's process, or one that exited mid-scan.
        continue;
      }
      final parsed = parseProcStat(stat);
      if (parsed == null) continue;
      ticks[id] = parsed.ticks;
      children.putIfAbsent(parsed.ppid, () => []).add(id);
    }
    var total = 0;
    final queue = [pid];
    final seen = <int>{};
    while (queue.isNotEmpty) {
      final id = queue.removeLast();
      if (!seen.add(id)) continue;
      total += ticks[id] ?? 0;
      queue.addAll(children[id] ?? const []);
    }
    // USER_HZ is 100 on Android; Dart has no sysconf, so a tick is 10 ms.
    return total * 10;
  } catch (_) {
    return null;
  }
}
