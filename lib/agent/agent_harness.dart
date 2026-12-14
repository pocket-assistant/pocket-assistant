/// One turn's worth of activity, as the UI needs it.
///
/// Chat shows a status line while the agent works and the finished message when
/// it stops — never the tool calls in between. So the harness surface is
/// deliberately narrow: a status label, streaming text, and a settled signal.
sealed class AgentEvent {
  const AgentEvent();
}

/// The agent is working. [label] is what the status line says right now.
class AgentStatusChanged extends AgentEvent {
  const AgentStatusChanged(this.label);
  final String label;
}

/// A chunk of the assistant's answer, already decoded.
class AgentTextDelta extends AgentEvent {
  const AgentTextDelta(this.text);
  final String text;
}

/// The turn is over. Nothing more will arrive until the next prompt.
class AgentSettled extends AgentEvent {
  const AgentSettled();
}

class AgentFailed extends AgentEvent {
  const AgentFailed(this.message);
  final String message;
}

/// A harness that can label its next run. Audit rows and perf spans use the
/// label, so a warm worker reports the task that used it rather than the
/// process that served it.
abstract interface class RunOrigin {
  set origin(String value);
}

/// What the app needs from a running Pi, and nothing else.
abstract interface class AgentHarness {
  /// Start a turn. [text] is the user's message, verbatim.
  Stream<AgentEvent> send(String text);

  /// Drop the running process so the next [send] starts a fresh one. Used when the
  /// configuration on disk changed and the process would not see it otherwise.
  Future<void> restart();

  /// Release any process or socket. Safe to call twice.
  Future<void> dispose();
}
