import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocketassistant/agent/agent_harness.dart';
import 'package:pocketassistant/agent/conversation.dart';
import 'package:pocketassistant/agent/fake_harness.dart';
import 'package:pocketassistant/screens/chat_screen.dart';
import 'package:pocketassistant/settings/app_settings.dart';
import 'package:pocketassistant/theme/tokens.dart';

Widget chat({Duration chunk = const Duration(milliseconds: 10), AgentHarness? harness}) => MaterialApp(
      theme: buildTheme(),
      home: Scaffold(
        body: ChatScreen(
          settings: AppSettings(
            dataDir: Directory.systemTemp.createTempSync('pocket-chat-'),
          ),
          harness: harness ?? FakeHarness(chunkDelay: chunk),
        ),
      ),
    );

class _FailingHarness implements AgentHarness {
  const _FailingHarness();

  @override
  Stream<AgentEvent> send(String text) async* {
    yield const AgentFailed('Add an API key in Settings');
  }

  @override
  Future<void> restart() async {}

  @override
  Future<void> dispose() async {}
}

/// pumpAndSettle returns while timers are still pending, so a turn is advanced
/// by pumping until the status line leaves — the only signal the UI owns.
Future<void> runTurn(WidgetTester tester) async {
  for (var i = 0; i < 200; i++) {
    if (find.text('Working…').evaluate().isEmpty &&
        find.text('Combobulating…').evaluate().isEmpty &&
        find.text('Reading the room…').evaluate().isEmpty) {
      return;
    }
    await tester.pump(const Duration(milliseconds: 20));
  }
  fail('the turn never settled');
}

void main() {
  test('a posted message lands in the transcript without a turn', () {
    final conversation = Conversation(FakeHarness());
    conversation.post('Leaving in 20 minutes.');
    expect(conversation.messages.single.text, 'Leaving in 20 minutes.');
    expect(conversation.messages.single.source, MessageSource.proactive);
    expect(conversation.busy, isFalse);
    addTearDown(conversation.dispose);
  });

  testWidgets('an app post is labelled in the transcript', (tester) async {
    final key = GlobalKey<ChatScreenState>();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(),
        home: Scaffold(
          body: ChatScreen(
            key: key,
            settings: AppSettings(
              dataDir: Directory.systemTemp.createTempSync('pocket-chat-'),
            ),
            harness: FakeHarness(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    key.currentState!.post('Leaving in 20.', source: MessageSource.proactive);
    await tester.pump();

    expect(find.text('PROACTIVE'), findsOneWidget);
    expect(
      find.textContaining('Leaving in 20.', findRichText: true),
      findsOneWidget,
    );
  });

  testWidgets('a turn shows your message, a status line, then the answer', (tester) async {
    await tester.pumpWidget(chat());
    await tester.pumpAndSettle();
    expect(find.text('Nothing said yet'), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'hello');
    await tester.pump();
    await tester.tap(find.byKey(const Key('chat-send')));
    await tester.pump();

    expect(find.text('hello', findRichText: true), findsOneWidget);
    expect(find.text('Working…'), findsOneWidget);

    await runTurn(tester);
    expect(find.text('Working…'), findsNothing);
    expect(find.textContaining('I heard you', findRichText: true), findsOneWidget);
  });

  testWidgets('the send button is inert while a turn is in flight', (tester) async {
    await tester.pumpWidget(chat());
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), 'one');
    await tester.pump();
    await tester.tap(find.byKey(const Key('chat-send')));
    await tester.pump();
    expect(find.text('Working…'), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'two');
    await tester.pump();
    await tester.tap(find.byKey(const Key('chat-send')));
    await tester.pump();
    expect(find.text('two', findRichText: true), findsOneWidget);
    expect(find.text('two', findRichText: true), findsOneWidget);

    await runTurn(tester);
    expect(find.text('Working…'), findsNothing);
  });

  testWidgets('an empty prompt does nothing', (tester) async {
    await tester.pumpWidget(chat());
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('chat-send')));
    await tester.pumpAndSettle();

    expect(find.text('Nothing said yet'), findsOneWidget);
  });

  testWidgets('a failed turn shows the harness error, not just no answer', (tester) async {
    await tester.pumpWidget(chat(harness: const _FailingHarness()));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), 'hello');
    await tester.pump();
    await tester.tap(find.byKey(const Key('chat-send')));
    await tester.pumpAndSettle();

    expect(find.text('Add an API key in Settings'), findsOneWidget);
    expect(find.text('No answer came back.'), findsNothing);
  });
}
