/// One agent turn at a time. Chat, the in-app proactive timer and the WorkManager
/// worker share one Flutter engine (and one Pi session), so a static gate is the
/// whole lock: when Chat is mid-turn the worker skips, and vice versa.
class ProactiveGate {
  ProactiveGate._();

  static bool _proactive = false;
  static int _chatTurns = 0;

  static bool get proactiveActive => _proactive;
  static bool get chatBusy => _chatTurns > 0;

  static bool tryStartProactive() {
    if (_proactive || chatBusy) return false;
    _proactive = true;
    return true;
  }

  static void endProactive() => _proactive = false;

  static void startChat() => _chatTurns++;

  static void endChat() {
    if (_chatTurns > 0) _chatTurns--;
  }
}