import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocketassistant/agent/agent_harness.dart';
import 'package:pocketassistant/agent/attachment.dart';
import 'package:pocketassistant/agent/composer_picker.dart';
import 'package:pocketassistant/screens/chat_screen.dart';
import 'package:pocketassistant/settings/app_settings.dart';
import 'package:pocketassistant/theme/tokens.dart';

const _attachment = Attachment(
  name: 'notes.pdf',
  localPath: '/tmp/notes.pdf',
  guestPath: '/workspace/.pocket/attachments/1-notes.pdf',
  kind: AttachmentKind.file,
  bytes: 12,
);

class _ReplyHarness implements AgentHarness {
  @override
  Stream<AgentEvent> send(String text) async* {
    yield const AgentTextDelta('the answer');
    yield const AgentSettled();
  }

  @override
  Future<void> restart() async {}

  @override
  Future<void> dispose() async {}
}

/// Fails the first turn, then answers every later one.
class _FlakyHarness implements AgentHarness {
  final List<String> prompts = [];

  @override
  Stream<AgentEvent> send(String text) async* {
    prompts.add(text);
    if (prompts.length == 1) {
      yield const AgentFailed('network');
      return;
    }
    yield const AgentTextDelta('recovered');
    yield const AgentSettled();
  }

  @override
  Future<void> restart() async {}

  @override
  Future<void> dispose() async {}
}

class _FakePicker implements ComposerPicker {
  @override
  Future<Attachment?> takePhoto() async => null;

  @override
  Future<Attachment?> pickPhoto() async => null;

  @override
  Future<List<Attachment>> pickFiles() async => const [_attachment];

  @override
  String? get lastError => null;
}

Widget _chat({AgentHarness? harness, ComposerPicker? picker}) => MaterialApp(
  theme: buildTheme(),
  home: Scaffold(
    body: ChatScreen(
      settings: AppSettings(
        dataDir: Directory.systemTemp.createTempSync('pocket-copy-'),
      ),
      harness: harness ?? _ReplyHarness(),
      picker: picker,
    ),
  ),
);

/// Records what the app puts on the clipboard.
List<String> _watchClipboard(WidgetTester tester) {
  final copied = <String>[];
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    SystemChannels.platform,
    (call) async {
      if (call.method == 'Clipboard.setData') {
        copied.add((call.arguments as Map)['text'] as String);
      }
      return null;
    },
  );
  addTearDown(
    () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      null,
    ),
  );
  return copied;
}

Future<void> _sendText(WidgetTester tester, String text) async {
  await tester.enterText(find.byType(TextField), text);
  await tester.pump();
  await tester.tap(find.byKey(const Key('chat-send')));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('long-press copies a user message', (tester) async {
    final copied = _watchClipboard(tester);
    await tester.pumpWidget(_chat());
    await tester.pumpAndSettle();
    await _sendText(tester, 'copy me');

    await tester.longPress(find.text('copy me', findRichText: true));
    await tester.pumpAndSettle();

    expect(copied, ['copy me']);
    expect(find.text('Copied'), findsOneWidget);
  });

  testWidgets('long-press copies a Chief reply', (tester) async {
    final copied = _watchClipboard(tester);
    await tester.pumpWidget(_chat());
    await tester.pumpAndSettle();
    await _sendText(tester, 'hello');

    await tester.longPress(find.text('the answer', findRichText: true));
    await tester.pumpAndSettle();

    expect(copied, ['the answer']);
    expect(find.text('Copied'), findsOneWidget);
  });

  testWidgets('an attachment-only turn has nothing to copy', (tester) async {
    final copied = _watchClipboard(tester);
    await tester.pumpWidget(_chat(picker: _FakePicker()));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('chat-attach')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('attach-files')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('chat-send')));
    await tester.pumpAndSettle();

    await tester.longPress(find.text('notes.pdf'));
    await tester.pumpAndSettle();

    expect(copied, isEmpty);
    expect(find.text('Copied'), findsNothing);
  });

  testWidgets('try again resends the last turn without a second bubble', (
    tester,
  ) async {
    final harness = _FlakyHarness();
    await tester.pumpWidget(_chat(harness: harness));
    await tester.pumpAndSettle();
    await _sendText(tester, 'hello');

    expect(find.text('network'), findsOneWidget);
    expect(find.text('That did not work.'), findsOneWidget);

    await tester.tap(find.byKey(const Key('chat-retry')));
    await tester.pumpAndSettle();

    expect(find.text('network'), findsNothing);
    expect(find.text('That did not work.'), findsNothing);
    expect(find.text('recovered'), findsOneWidget);
    expect(harness.prompts, ['hello', 'hello']);
    expect(find.text('hello', findRichText: true), findsOneWidget);
  });
}
