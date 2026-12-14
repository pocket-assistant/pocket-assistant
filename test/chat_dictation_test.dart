import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocketassistant/agent/agent_harness.dart';
import 'package:pocketassistant/dictation/composer_recorder.dart';
import 'package:pocketassistant/dictation/dictation_controller.dart';
import 'package:pocketassistant/dictation/whisper_transcriber.dart';
import 'package:pocketassistant/screens/chat_screen.dart';
import 'package:pocketassistant/settings/app_settings.dart';
import 'package:pocketassistant/theme/tokens.dart';

class _FakeRecorder implements ComposerRecorder {
  bool permission = true;
  String? path;
  bool cancelled = false;

  @override
  Future<bool> ensurePermission() async => permission;

  @override
  Future<void> start(String path) async => this.path = path;

  @override
  Future<String?> stop() async => path;

  @override
  Future<void> cancel() async => cancelled = true;

  @override
  Stream<double> get levels => const Stream<double>.empty();

  @override
  Future<void> dispose() async {}
}

class _FakeTranscriber implements Transcriber {
  _FakeTranscriber({this.text = 'hello there', this.whisper = true});

  final String text;
  bool whisper;
  bool cancelled = false;
  int calls = 0;

  /// Set to hold a transcription open, so the transcribing state is visible.
  Completer<void>? gate;

  @override
  bool get available => whisper;

  @override
  Future<String> transcribe(String wavPath) async {
    calls++;
    await gate?.future;
    if (cancelled) throw const DictationException('Cancelled.');
    return text;
  }

  @override
  Future<void> cancel() async => cancelled = true;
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

/// Holds the turn open so Chat is busy.
class _BusyHarness implements AgentHarness {
  final gate = Completer<void>();
  bool started = false;

  @override
  Stream<AgentEvent> send(String text) async* {
    started = true;
    await gate.future;
    yield const AgentSettled();
  }

  @override
  Future<void> restart() async {}

  @override
  Future<void> dispose() async {}
}

Widget _chat({
  AgentHarness? harness,
  Dictation? dictation,
  Directory? dataDir,
}) => MaterialApp(
  theme: buildTheme(),
  home: Scaffold(
    body: ChatScreen(
      settings: AppSettings(
        dataDir:
            dataDir ?? Directory.systemTemp.createTempSync('pocket-dictation-'),
      ),
      harness: harness ?? _RecordingHarness(),
      dictation: dictation,
    ),
  ),
);

/// Async handlers in Chat run over several microtasks; a frame at a time flushes
/// them. No duration, so the dictation ticker never fires.
Future<void> _flush(WidgetTester tester) async {
  for (var i = 0; i < 4; i++) {
    await tester.pump();
  }
}

void main() {
  testWidgets('mic, stop, then the transcript is editable text, not a turn', (
    tester,
  ) async {
    final harness = _RecordingHarness();
    final recorder = _FakeRecorder();
    final transcriber = _FakeTranscriber();
    final dataDir = Directory.systemTemp.createTempSync('pocket-dictation-');
    await tester.pumpWidget(
      _chat(
        harness: harness,
        dataDir: dataDir,
        dictation: Dictation(recorder: recorder, transcriber: transcriber),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('chat-mic')), findsOneWidget);
    await tester.tap(find.byKey(const Key('chat-mic')));
    await _flush(tester);

    expect(find.byKey(const Key('chat-mic-stop')), findsOneWidget);
    // The take must be inside the workspace the guest mounts at /workspace.
    expect(
      recorder.path,
      startsWith('${dataDir.path}/workspace/.pocket/dictation/'),
    );
    expect(recorder.path, endsWith('.wav'));

    await tester.tap(find.byKey(const Key('chat-mic-stop')));
    await _flush(tester);

    expect(find.text('hello there'), findsOneWidget);
    expect(harness.prompts, isEmpty);
    // The field has text, so the idle mic gives way to Send.
    expect(find.byKey(const Key('chat-mic')), findsNothing);

    await tester.tap(find.byKey(const Key('chat-send')));
    await tester.pumpAndSettle();
    expect(harness.prompts.single, contains('hello there'));
  });

  testWidgets('a denied microphone is one snackbar and no recording', (
    tester,
  ) async {
    final recorder = _FakeRecorder()..permission = false;
    final transcriber = _FakeTranscriber();
    await tester.pumpWidget(
      _chat(
        dictation: Dictation(recorder: recorder, transcriber: transcriber),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('chat-mic')));
    await _flush(tester);

    expect(
      find.text('Microphone access is off for Pocket Assistant.'),
      findsOneWidget,
    );
    expect(find.byKey(const Key('chat-mic-stop')), findsNothing);
    expect(recorder.path, isNull);
    expect(transcriber.calls, 0);
  });

  testWidgets('no whisper in the runtime says so before recording', (
    tester,
  ) async {
    final recorder = _FakeRecorder();
    await tester.pumpWidget(
      _chat(
        dictation: Dictation(
          recorder: recorder,
          transcriber: _FakeTranscriber(whisper: false),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('chat-mic')));
    await _flush(tester);

    expect(
      find.text(
        'Dictation needs the runtime. Install it in Settings › About › Runtime.',
      ),
      findsOneWidget,
    );
    expect(recorder.path, isNull);
  });

  testWidgets('an empty transcript leaves the field alone', (tester) async {
    final transcriber = _FakeTranscriber(text: '   ');
    await tester.pumpWidget(
      _chat(
        dictation: Dictation(
          recorder: _FakeRecorder(),
          transcriber: transcriber,
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('chat-mic')));
    await _flush(tester);
    await tester.tap(find.byKey(const Key('chat-mic-stop')));
    await _flush(tester);

    expect(find.text('No speech was recognised.'), findsOneWidget);
    expect(find.byKey(const Key('chat-mic')), findsOneWidget);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      isEmpty,
    );
  });

  testWidgets('whisper sound tags alone leave the field alone', (tester) async {
    for (final tag in ['[BLANK_AUDIO]', '(silence)', '*coughing*']) {
      // A fresh tree per tag: the previous snackbar covers the mic.
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      await tester.pumpWidget(
        _chat(
          dictation: Dictation(
            recorder: _FakeRecorder(),
            transcriber: _FakeTranscriber(text: tag),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('chat-mic')));
      await _flush(tester);
      await tester.tap(find.byKey(const Key('chat-mic-stop')));
      await _flush(tester);

      expect(
        find.text('No speech was recognised.'),
        findsOneWidget,
        reason: tag,
      );
      expect(find.byKey(const Key('chat-mic')), findsOneWidget, reason: tag);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        isEmpty,
        reason: tag,
      );
    }
  });

  testWidgets('a sound tag beside real words still lands in the field', (
    tester,
  ) async {
    await tester.pumpWidget(
      _chat(
        dictation: Dictation(
          recorder: _FakeRecorder(),
          transcriber: _FakeTranscriber(text: 'book a table [BLANK_AUDIO]'),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('chat-mic')));
    await _flush(tester);
    await tester.tap(find.byKey(const Key('chat-mic-stop')));
    await _flush(tester);

    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      'book a table [BLANK_AUDIO]',
    );
    expect(find.text('No speech was recognised.'), findsNothing);
  });

  testWidgets('cancel while transcribing drops the take', (tester) async {
    final transcriber = _FakeTranscriber()..gate = Completer<void>();
    await tester.pumpWidget(
      _chat(
        dictation: Dictation(
          recorder: _FakeRecorder(),
          transcriber: transcriber,
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('chat-mic')));
    await _flush(tester);
    await tester.tap(find.byKey(const Key('chat-mic-stop')));
    await _flush(tester);

    expect(find.byKey(const Key('chat-mic-cancel')), findsOneWidget);
    await tester.tap(find.byKey(const Key('chat-mic-cancel')));
    await _flush(tester);

    expect(transcriber.cancelled, isTrue);
    expect(find.text('hello there'), findsNothing);
    expect(find.byKey(const Key('chat-mic')), findsOneWidget);
    transcriber.gate!.complete();
    await _flush(tester);
  });

  testWidgets('the mic is hidden while there is text or a turn', (
    tester,
  ) async {
    final harness = _BusyHarness();
    await tester.pumpWidget(
      _chat(
        harness: harness,
        dictation: Dictation(
          recorder: _FakeRecorder(),
          transcriber: _FakeTranscriber(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), 'typing');
    await tester.pump();
    expect(find.byKey(const Key('chat-mic')), findsNothing);

    await tester.tap(find.byKey(const Key('chat-send')));
    await _flush(tester);
    // The field is empty again, but the turn owns the composer.
    expect(harness.started, isTrue);
    expect(find.byKey(const Key('chat-mic')), findsNothing);

    harness.gate.complete();
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('chat-mic')), findsOneWidget);
  });
}
