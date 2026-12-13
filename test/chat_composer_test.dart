import 'dart:io';

import 'package:flutter/material.dart';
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

class _FakePicker implements ComposerPicker {
  _FakePicker({this.single, this.files = const []});

  final Attachment? single;
  final List<Attachment> files;

  @override
  Future<Attachment?> takePhoto() async => single;

  @override
  Future<Attachment?> pickPhoto() async => single;

  @override
  Future<List<Attachment>> pickFiles() async => files;

  @override
  String? get lastError => null;
}

class _RecordingHarness implements AgentHarness {
  final List<String> prompts = [];

  @override
  Stream<AgentEvent> send(String text) async* {
    prompts.add(text);
    yield const AgentTextDelta('done');
    yield const AgentSettled();
  }

  @override
  Future<void> restart() async {}

  @override
  Future<void> dispose() async {}
}

Widget _chat({AgentHarness? harness, ComposerPicker? picker}) => MaterialApp(
      theme: buildTheme(),
      home: Scaffold(
        body: ChatScreen(
          settings: AppSettings(
            dataDir: Directory.systemTemp.createTempSync('pocket-composer-'),
          ),
          harness: harness ?? _RecordingHarness(),
          picker: picker ?? _FakePicker(single: _attachment, files: const [_attachment]),
        ),
      ),
    );

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 200; i++) {
    if (find.text('Working…').evaluate().isEmpty) break;
    await tester.pump(const Duration(milliseconds: 20));
  }
}

void main() {
  testWidgets('return inserts a line instead of sending', (tester) async {
    final harness = _RecordingHarness();
    await tester.pumpWidget(_chat(harness: harness));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), 'first line');
    await tester.testTextInput.receiveAction(TextInputAction.newline);
    await tester.pumpAndSettle();

    expect(harness.prompts, isEmpty);
    expect(find.text('Nothing said yet'), findsOneWidget);
  });

  testWidgets('the field grows past one line', (tester) async {
    await tester.pumpWidget(_chat());
    await tester.pumpAndSettle();

    final before = tester.getSize(find.byType(TextField)).height;
    final center = tester.getCenter(find.byType(TextField)).dy;
    expect(tester.getCenter(find.byKey(const Key('chat-attach'))).dy, center);
    expect(tester.getCenter(find.byKey(const Key('chat-send'))).dy, center);
    await tester.enterText(find.byType(TextField), 'one\ntwo\nthree');
    await tester.pumpAndSettle();
    final after = tester.getSize(find.byType(TextField)).height;

    expect(after, greaterThan(before));
  });

  testWidgets('the plus button offers camera, library and files', (tester) async {
    await tester.pumpWidget(_chat());
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('chat-attach')));
    await tester.pumpAndSettle();

    expect(find.text('Take photo'), findsOneWidget);
    expect(find.text('Photo library'), findsOneWidget);
    expect(find.text('Choose file'), findsOneWidget);
  });

  testWidgets('a picked file becomes a chip and reaches the agent', (tester) async {
    final harness = _RecordingHarness();
    await tester.pumpWidget(_chat(harness: harness));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('chat-attach')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('attach-files')));
    await tester.pumpAndSettle();

    expect(
      find.byKey(const Key(
        'attachment-remove-/workspace/.pocket/attachments/1-notes.pdf',
      )),
      findsOneWidget,
    );

    // An attachment on its own is a complete turn.
    await tester.tap(find.byKey(const Key('chat-send')));
    await _settle(tester);
    await tester.pumpAndSettle();

    expect(harness.prompts, hasLength(1));
    expect(harness.prompts.single, contains('/workspace/.pocket/attachments/1-notes.pdf'));
    expect(harness.prompts.single, contains('Attached files'));
  });

  testWidgets('removing a chip means it is never sent', (tester) async {
    final harness = _RecordingHarness();
    await tester.pumpWidget(_chat(harness: harness));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('chat-attach')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('attach-files')));
    await tester.pumpAndSettle();

    final removeKey = const Key(
      'attachment-remove-/workspace/.pocket/attachments/1-notes.pdf',
    );
    await tester.tap(find.byKey(removeKey));
    await tester.pumpAndSettle();

    expect(find.byKey(removeKey), findsNothing);

    await tester.tap(find.byKey(const Key('chat-send')));
    await tester.pumpAndSettle();
    expect(harness.prompts, isEmpty);
  });
}
