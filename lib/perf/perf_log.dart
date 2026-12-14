import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

/// Append-only timing log the agent reads as `.pocket/perf.jsonl`.
///
/// One row per span: `{ts, layer, name, ms, meta}`. The report is computed in
/// the guest (`perf_report`), so this side is a writer with no query code. The
/// app owns the file; the guest only reads it.
///
/// Everything here is off unless Developer Tools is enabled: no file, no rows,
/// no timer. Rows are buffered so the frame timings callback never writes to
/// disk on the UI thread.
class PerfLog {
  PerfLog._();

  /// Set by the app from the Developer Tools switch. Off in a normal build.
  static bool enabled = false;

  /// How long buffered rows wait for the timer before [flush].
  static const flushDelay = Duration(seconds: 2);

  /// Tests set this small enough to force a rotation.
  static int maxBytes = 1024 * 1024;

  static Directory? _dir;
  static final List<String> _pending = [];
  static Timer? _timer;

  /// Points the sink at a workspace. Called when Developer Tools turns on and on
  /// every harness build; the path is stable, so calling it twice is harmless.
  /// Does not create `.pocket` while disabled.
  static void attach(Directory workspace) {
    if (!enabled) return;
    try {
      final dir = Directory('${workspace.path}/.pocket');
      dir.createSync(recursive: true);
      _dir = dir;
    } catch (e) {
      debugPrint('perf: cannot attach: $e');
    }
  }

  /// A detached sink writes nothing, which is also the state while Developer
  /// Tools is off. Drops buffered rows.
  static void detach() {
    _dir = null;
    _timer?.cancel();
    _timer = null;
    _pending.clear();
  }

  static void span(
    String layer,
    String name, {
    required int ms,
    Map<String, Object?> meta = const {},
  }) {
    if (!enabled || _dir == null) return;
    _pending.add(
      jsonEncode({
        'ts': DateTime.now().toUtc().toIso8601String(),
        'layer': layer,
        'name': name,
        'ms': ms,
        if (meta.isNotEmpty) 'meta': meta,
      }),
    );
    _timer ??= Timer(flushDelay, flush);
  }

  /// Writes the buffered rows. Runs on [span]'s timer and at turn end, so the
  /// turn that just finished is on disk when `perf_report` reads the file.
  static void flush() {
    _timer?.cancel();
    _timer = null;
    final dir = _dir;
    if (dir == null || _pending.isEmpty) return;
    final rows = _pending.join('\n');
    _pending.clear();
    try {
      final file = File('${dir.path}/perf.jsonl');
      if (file.existsSync() && file.lengthSync() > maxBytes) {
        file.renameSync('${dir.path}/perf.1.jsonl');
      }
      file.writeAsStringSync('$rows\n', mode: FileMode.append);
    } catch (e) {
      // Timings are diagnostics; a full disk must not fail a turn.
      debugPrint('perf: $e');
    }
  }
}
