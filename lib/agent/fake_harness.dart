import 'dart:async';

import 'agent_harness.dart';

/// A harness that answers without a model, for building the UI before the
/// runtime exists. It is not a stub that returns instantly: it takes time and
/// reports status the way the real one does, because the status line is the
/// part of Chat most likely to be wrong.
class FakeHarness implements AgentHarness {
  FakeHarness({this.chunkDelay = const Duration(milliseconds: 90)});

  final Duration chunkDelay;
  bool _disposed = false;

  static const _labels = ['Working…', 'Combobulating…', 'Reading the room…'];

  @override
  @override
  Stream<AgentEvent> send(String text) async* {
    if (_disposed) throw StateError('harness disposed');

    yield const AgentStatusChanged('Working…');

    final reply = _replyTo(text);
    final words = reply.split(' ');
    var chunk = '';
    for (var i = 0; i < words.length; i++) {
      await Future<void>.delayed(chunkDelay);
      if (_disposed) return;
      if (i == (words.length / 2).floor()) {
        yield AgentStatusChanged(_labels[1 + (text.length % 2)]);
      }
      chunk = chunk.isEmpty ? words[i] : '$chunk ${words[i]}';
      yield AgentTextDelta('$chunk ');
    }

    yield const AgentSettled();
  }

  String _replyTo(String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return 'Say something and I will pick it up.';
    return 'I heard you. This is the fake harness talking, so nothing left this phone — '
        'the words are mine, not a model\'s. Wiring Pi in is the next step.';
  }

  @override
  @override
  Future<void> restart() async {}

  @override
  Future<void> dispose() async {
    _disposed = true;
  }
}
