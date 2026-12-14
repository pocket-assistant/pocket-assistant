import 'dart:async';

import 'package:flutter/foundation.dart';

import '../proactive/proactive_gate.dart';
import 'agent_harness.dart';
import 'attachment.dart';

enum Role { you, chief }

class ChatMessage {
  ChatMessage({
    required this.role,
    required this.text,
    this.attachments = const [],
    this.streaming = false,
  });

  final Role role;
  String text;

  /// Files the user attached to this turn. Always empty for Chief: the agent
  /// answers in text, and the transcript shows what was sent, not what came back.
  final List<Attachment> attachments;

  bool streaming;
}

/// One persistent session. Owns the transcript, the in-flight turn, and the one
/// status line the design allows.
class Conversation extends ChangeNotifier {
  Conversation(this._harness);

  AgentHarness _harness;
  final List<ChatMessage> _messages = [];
  StreamSubscription<AgentEvent>? _sub;
  Completer<void>? _turnDone;
  ChatMessage? _reply;
  String? _status;
  String? _error;
  bool _busy = false;
  bool _chatHeld = false;

  List<ChatMessage> get messages => List.unmodifiable(_messages);
  String? get status => _status;
  String? get error => _error;
  bool get busy => _busy;
  bool get isEmpty => _messages.isEmpty;

  /// Paint a restored transcript before the first turn. Ignored while busy so
  /// a background restore cannot overwrite a live conversation.
  void restore(List<ChatMessage> messages) {
    if (messages.isEmpty || _busy) return;
    _messages
      ..clear()
      ..addAll(messages);
    notifyListeners();
  }

  /// Swap the harness under a live session. The transcript belongs to the user,
  /// so a Settings change must not throw it away.
  void replaceHarness(AgentHarness harness) {
    if (identical(harness, _harness)) return;
    _stopTurn();
    unawaited(_harness.dispose());
    _harness = harness;
    _error = null;
    notifyListeners();
  }

  Future<void> send(
    String text, {
    List<Attachment> attachments = const [],
    Future<void> Function()? prepare,
  }) async {
    final trimmed = text.trim();
    // An attachment on its own is a complete turn: the agent can open the file
    // and the transcript still has something to show.
    if ((trimmed.isEmpty && attachments.isEmpty) || _busy) return;
    await _turn(trimmed, attachments, echo: true, prepare: prepare);
  }

  /// Resend the last user turn after a failure. The user's bubble is already in
  /// the transcript, so only its failed reply is replaced.
  Future<void> retryLast({Future<void> Function()? prepare}) async {
    if (_busy) return;
    final last = _messages.lastIndexWhere(
      (message) => message.role == Role.you,
    );
    if (last < 0) return;
    final message = _messages[last];
    // A failed turn leaves a Chief bubble with the fallback line; drop it so the
    // retry's fresh bubble takes its place and the order stays you → Chief.
    if (last < _messages.length - 1 && _messages.last.role == Role.chief) {
      _messages.removeLast();
    }
    await _turn(
      message.text,
      message.attachments,
      echo: false,
      prepare: prepare,
    );
  }

  /// The body of one turn. [echo] adds the user's bubble; a retry skips it
  /// because the original one is still there.
  Future<void> _turn(
    String text,
    List<Attachment> attachments, {
    required bool echo,
    Future<void> Function()? prepare,
  }) async {
    if (_busy) return;
    _busy = true;
    _chatHeld = true;
    ProactiveGate.startChat();
    _error = null;
    if (echo) {
      _messages.add(
        ChatMessage(role: Role.you, text: text, attachments: attachments),
      );
    }
    final reply = ChatMessage(role: Role.chief, text: '', streaming: true);
    _messages.add(reply);
    _reply = reply;
    _status = 'Preparing…';
    notifyListeners();

    final completer = Completer<void>();
    _turnDone = completer;
    try {
      // The bubble is already on screen; the slow prep (day snapshot, MCP,
      // harness) runs behind it instead of in front.
      await prepare?.call();
    } catch (e) {
      _error = e.toString();
      _finish(reply, completer);
      return completer.future;
    }
    try {
      _sub = _harness.send(promptForTurn(text, attachments)).listen(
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
    } catch (e) {
      _error = e.toString();
      _finish(reply, completer);
      notifyListeners();
    }
    return completer.future;
  }

  /// A message the agent chose to send outside a turn (right now: a proactive
  /// run). It never interrupts a live turn.
  void post(String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty || _busy) return;
    _messages.add(ChatMessage(role: Role.chief, text: trimmed));
    notifyListeners();
  }

  void _finish(ChatMessage reply, Completer<void> completer) {
    reply.streaming = false;
    if (reply.text.trim().isEmpty) {
      reply.text = _error == null ? 'No answer came back.' : 'That did not work.';
    }
    _status = null;
    _busy = false;
    if (_chatHeld) {
      _chatHeld = false;
      ProactiveGate.endChat();
    }
    _reply = null;
    if (identical(_turnDone, completer)) _turnDone = null;
    _sub?.cancel();
    _sub = null;
    if (!completer.isCompleted) completer.complete();
  }

  /// Cancel the in-flight turn, if any, and let its send future finish. Used
  /// when the harness is replaced or the conversation is disposed.
  void _stopTurn() {
    _sub?.cancel();
    _sub = null;
    final reply = _reply;
    _reply = null;
    if (reply != null) {
      reply.streaming = false;
      if (reply.text.trim().isEmpty) reply.text = 'Stopped.';
    }
    _status = null;
    _busy = false;
    if (_chatHeld) {
      _chatHeld = false;
      ProactiveGate.endChat();
    }
    final turn = _turnDone;
    _turnDone = null;
    if (turn != null && !turn.isCompleted) turn.complete();
  }

  /// Restart the underlying process. The transcript is the app's, not the process's,
  /// and Pi resumes its own session from disk, so nothing is lost.
  Future<void> restart() => _harness.restart();

  @override
  void dispose() {
    _stopTurn();
    unawaited(_harness.dispose());
    super.dispose();
  }
}
