import 'package:flutter_test/flutter_test.dart';
import 'package:pocketassistant/proactive/proactive_gate.dart';

void main() {
  tearDown(() {
    // The gate is static; leave it closed for the next test.
    ProactiveGate.endProactive();
    while (ProactiveGate.chatBusy) {
      ProactiveGate.endChat();
    }
  });

  test('a second proactive run is refused while one is active', () {
    expect(ProactiveGate.tryStartProactive(), isTrue);
    expect(ProactiveGate.tryStartProactive(), isFalse);
    ProactiveGate.endProactive();
    expect(ProactiveGate.tryStartProactive(), isTrue);
  });

  test('an active chat turn blocks the background run', () {
    ProactiveGate.startChat();
    expect(ProactiveGate.tryStartProactive(), isFalse);
    ProactiveGate.endChat();
    expect(ProactiveGate.tryStartProactive(), isTrue);
  });
}