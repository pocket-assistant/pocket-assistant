import 'dart:async';

import 'package:flutter/foundation.dart';

import 'agent_harness.dart';

enum Role { you, chief }

class ChatMessage {
  ChatMessage({required this.role, required this.text, this.streaming = false});

  final Role role;
  String text;
  bool streaming;
}

/// One persistent session. Owns the transcript, the in-flight turn, and the one
/// status line the design allows.
class Conversation extends ChangeNotifier {
  Conversation(this._harness);

  final AgentHarness _harness;
  final List<ChatMessage> _messages = [];
  StreamSubscription<AgentEvent>? _sub;
  String? _status;
  String? _error;
  bool _busy = false;

  List<ChatMessage> get messages => List.unmodifiable(_messages);
  String? get status => _status;
  String? get error => _error;
  bool get busy => _busy;
  bool get isEmpty => _messages.isEmpty;

  Future<void> send(String text) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty || _busy) return;

    _busy = true;
    _error = null;
    _messages.add(ChatMessage(role: Role.you, text: trimmed));
    final reply = ChatMessage(role: Role.chief, text: '', streaming: true);
    _messages.add(reply);
    notifyListeners();

    final completer = Completer<void>();
    _sub = _harness.send(trimmed).listen(
      (event) {
        switch (event) {
          case AgentStatusChanged(label: final label):
            _status = label;
          case AgentTextDelta(text: final delta):
            reply.text = delta;
          case AgentSettled():
            _finish(reply, completer);
          case AgentFailed(message: final message):
            _error = message;
            _finish(reply, completer);
        }
        notifyListeners();
      },
      onError: (Object e) {
        _error = e.toString();
        _finish(reply, completer);
        notifyListeners();
      },
      onDone: () {
        if (!completer.isCompleted) _finish(reply, completer);
      },
    );
    return completer.future;
  }

  void _finish(ChatMessage reply, Completer<void> completer) {
    reply.streaming = false;
    if (reply.text.trim().isEmpty) {
      reply.text = _error == null ? 'No answer came back.' : 'That did not work.';
    }
    _status = null;
    _busy = false;
    _sub?.cancel();
    _sub = null;
    if (!completer.isCompleted) completer.complete();
  }

  @override
  void dispose() {
    _sub?.cancel();
    _harness.dispose();
    super.dispose();
  }
}
