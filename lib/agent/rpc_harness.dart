import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'agent_harness.dart';

/// Speaks Pi's RPC mode: JSONL on stdin, JSONL events on stdout.
///
/// Only the records the UI needs are interpreted. Everything else is ignored on
/// purpose — a client that reacts to every event eventually renders tool calls,
/// and Chat is not allowed to show those.
class RpcHarness implements AgentHarness {
  RpcHarness({
    required this.executable,
    required this.arguments,
    this.workingDirectory,
    this.environment,
  });

  /// Usually the proot binary; it launches Pi inside the Alpine rootfs.
  final String executable;
  final List<String> arguments;
  final String? workingDirectory;
  final Map<String, String>? environment;

  Process? _process;
  final List<String> _pending = [];
  int _nextId = 1;
  bool _streaming = false;

  @override
  Stream<AgentEvent> send(String text) async* {
    final process = await _ensureStarted();

    final id = 'req-${_nextId++}';
    process.stdin.writeln(jsonEncode({'id': id, 'type': 'prompt', 'message': text}));
    await process.stdin.flush();

    yield const AgentStatusChanged('Working…');
    _streaming = true;

    await for (final record in _records(process)) {
      final type = record['type'];
      if (type == 'message_update') {
        final inner = record['assistantMessageEvent'];
        if (inner is Map && inner['type'] == 'text_delta') {
          final delta = inner['delta'];
          if (delta is String && delta.isNotEmpty) {
            yield AgentTextDelta(_accumulate(delta));
          }
        }
      } else if (type == 'tool_execution_start') {
        // Tools exist but never surface in Chat; the label is all the user sees.
        yield const AgentStatusChanged('Working…');
      } else if (type == 'agent_settled') {
        _streaming = false;
        yield const AgentSettled();
        return;
      } else if (type == 'error') {
        yield AgentFailed((record['message'] ?? 'unknown error').toString());
        _streaming = false;
        return;
      }
    }

    if (!_streaming) return;
    yield const AgentSettled();
  }

  String _buffer = '';
  String _accumulate(String delta) {
    _buffer += delta;
    return _buffer;
  }

  Stream<Map<String, Object?>> _records(Process process) async* {
    await for (final line in process.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())) {
      if (line.trim().isEmpty) continue;
      try {
        final decoded = jsonDecode(line);
        if (decoded is Map<String, Object?>) yield decoded;
      } on FormatException {
        // stderr carries diagnostics; a non-JSON line on stdout is not fatal.
        continue;
      }
    }
  }

  Future<Process> _ensureStarted() async {
    final existing = _process;
    if (existing != null) return existing;
    _buffer = '';
    final process = await Process.start(
      executable,
      arguments,
      workingDirectory: workingDirectory,
      environment: environment,
    );
    process.stderr.transform(utf8.decoder).listen(_pending.add);
    _process = process;
    return process;
  }

  /// Diagnostics Pi wrote to stderr. Exposed for the runtime screen, not Chat.
  List<String> get diagnostics => List.unmodifiable(_pending);

  @override
  Future<void> dispose() async {
    _process?.kill();
    _process = null;
  }
}
