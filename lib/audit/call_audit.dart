import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../util/redact.dart';

/// Append-only, redacted record of every tool call Pi ran.
///
/// Fed from the RPC event stream, so the guest never writes it and cannot
/// rewrite history. One record per finished call: the start event opens a call
/// (its id pairs the end event) and the end event supplies status, duration and
/// result. Nested codemode calls share the outer call's id as `parent`.
class CallAudit {
  CallAudit({required Directory directory, this.maxBytes = 1024 * 1024})
    : _file = File('${directory.path}/calls.jsonl');

  final File _file;

  /// Rotate to `calls.1.jsonl` once the active file passes this. Two files max.
  final int maxBytes;

  static const _argsCap = 4096;
  static const _codeCap = 8192;
  static const _resultCap = 4096;
  static const _marker = '…[truncated]';

  final Map<String, _PendingCall> _pending = {};
  String? _turn;
  int _count = 0;

  /// Consumes one parsed Pi event. Events other than tool start/end are ignored.
  void record(
    Map<String, Object?> event, {
    required String session,
    required String origin,
    required String turn,
  }) {
    final type = event['type'];
    if (type != 'tool_execution_start' && type != 'tool_execution_end') return;
    if (_turn != turn) {
      // An unfinished call from the previous turn would otherwise swallow the
      // next call's result, because ids restart with the process.
      _pending.clear();
      _count = 0;
      _turn = turn;
    }
    if (type == 'tool_execution_start') {
      _start(event, turn);
    } else {
      _end(event, session: session, origin: origin, turn: turn);
    }
  }

  void _start(Map<String, Object?> event, String turn) {
    final id = '${event['toolCallId']}';
    if (id.isEmpty || id == 'null') return;
    final args = event['args'];
    final parentId = event['parentToolCallId'];
    final parent = parentId is String && parentId.isNotEmpty
        ? (_pending[parentId]?.call ?? parentId)
        : null;
    _pending[id] = _PendingCall(
      call: '$turn/${++_count}',
      parent: parent,
      tool: '${event['toolName'] ?? 'unknown'}',
      args: args,
      code: args is Map && args['code'] is String
          ? args['code'] as String
          : null,
    );
  }

  void _end(
    Map<String, Object?> event, {
    required String session,
    required String origin,
    required String turn,
  }) {
    final rawId = event['toolCallId'];
    // Pi's end event names the call. If a build ever omits it, pair with the
    // newest start so the record is not lost.
    final id = rawId is String && rawId.isNotEmpty
        ? rawId
        : (_pending.isEmpty ? null : _pending.keys.last);
    if (id == null) return;
    final call = _pending.remove(id);
    if (call == null) return;

    final duration = event['durationMs'];
    final line = <String, Object?>{
      'ts': DateTime.now().toUtc().toIso8601String(),
      'session': session,
      'origin': origin,
      'turn': turn,
      'call': call.call,
      'parent': call.parent,
      'tool': call.tool,
      'args': _text(call.args, _argsCap),
      'code': _text(call.code, _codeCap),
      'status': event['isError'] == true ? 'error' : 'ok',
      'durationMs': duration is int ? duration : _elapsed(call),
      'result': _text(event['result'], _resultCap),
    };
    _append(jsonEncode(line));
  }

  /// The newest [lines] raw JSONL records, oldest first. Missing file is empty.
  List<String> tail({int lines = 40}) {
    try {
      if (!_file.existsSync()) return const [];
      final all = _file.readAsLinesSync();
      if (all.length <= lines) return all;
      return all.sublist(all.length - lines);
    } catch (e) {
      debugPrint('audit: could not read calls: $e');
      return const [];
    }
  }

  void _append(String line) {
    try {
      final directory = _file.parent;
      if (!directory.existsSync()) directory.createSync(recursive: true);
      if (_file.existsSync() && _file.lengthSync() > maxBytes) {
        final backup = File('${directory.path}/calls.1.jsonl');
        if (backup.existsSync()) backup.deleteSync();
        _file.renameSync(backup.path);
      }
      _file.writeAsStringSync('$line\n', mode: FileMode.append, flush: true);
    } catch (e) {
      // A full disk must not fail the turn the audit describes.
      debugPrint('audit: could not write calls: $e');
    }
  }

  int _elapsed(_PendingCall call) =>
      DateTime.now().difference(call.startedAt).inMilliseconds;

  String? _cap(String? text, int max) {
    if (text == null) return null;
    return text.length <= max ? text : '${text.substring(0, max)}$_marker';
  }

  String? _text(Object? value, int max) {
    if (value == null) return null;
    final text = value is String ? value : jsonEncode(value);
    return _cap(redactReport(text), max);
  }
}

class _PendingCall {
  _PendingCall({
    required this.call,
    required this.parent,
    required this.tool,
    required this.args,
    required this.code,
  }) : startedAt = DateTime.now();

  final String call;
  final String? parent;
  final String tool;
  final Object? args;
  final String? code;
  final DateTime startedAt;
}
