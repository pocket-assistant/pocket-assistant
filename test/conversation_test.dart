import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:pocketassistant/agent/agent_harness.dart';
import 'package:pocketassistant/agent/attachment.dart';
import 'package:pocketassistant/agent/conversation.dart';

const _attachment = Attachment(
  name: 'notes.pdf',
  localPath: '/tmp/notes.pdf',
  guestPath: '/workspace/.pocket/attachments/1-notes.pdf',
  kind: AttachmentKind.file,
  bytes: 12,
);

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

/// Records what Pi would have received; no model, no turn timing.
class _RecordingHarness implements AgentHarness {
  final List<String> prompts = [];
  int restarts = 0;

  @override
  Stream<AgentEvent> send(String text) async* {
    prompts.add(text);
    yield const AgentTextDelta('ok');
    yield const AgentSettled();
  }

  @override
  Future<void> restart() async => restarts++;

  @override
  Future<void> dispose() async {}
}

/// Holds its turn open until [release], so a busy conversation can be probed.
class _HeldHarness implements AgentHarness {
  final List<String> prompts = [];
  final Completer<void> _gate = Completer<void>();

  void release() => _gate.complete();

  @override
  Stream<AgentEvent> send(String text) async* {
    prompts.add(text);
    await _gate.future;
    yield const AgentSettled();
  }

  @override
  Future<void> restart() async {}

  @override
  Future<void> dispose() async {}
}

void main() {
  test(
    'retryLast keeps one user bubble and replaces the failed reply',
    () async {
      final harness = _FlakyHarness();
      final conversation = Conversation(harness);
      addTearDown(conversation.dispose);

      await conversation.send('hello', attachments: const [_attachment]);
      expect(conversation.error, 'network');
      expect(conversation.messages.length, 2);
      expect(conversation.messages.first.text, 'hello');
      expect(conversation.messages.last.text, 'That did not work.');

      await conversation.retryLast();

      expect(harness.prompts, hasLength(2));
      expect(
        harness.prompts.first,
        promptForTurn('hello', const [_attachment]),
      );
      expect(harness.prompts.last, harness.prompts.first);
      expect(conversation.error, isNull);
      expect(conversation.busy, isFalse);
      expect(conversation.messages.map((message) => message.role), [
        Role.you,
        Role.chief,
      ]);
      expect(conversation.messages.first.text, 'hello');
      expect(
        conversation.messages.first.attachments.single.guestPath,
        _attachment.guestPath,
      );
      expect(conversation.messages.last.text, 'recovered');
    },
  );


  test('an app post rides into the next prompt once, labelled', () async {
    final harness = _RecordingHarness();
    final conversation = Conversation(harness);
    addTearDown(conversation.dispose);

    conversation.post(
      'Leaving in 20 minutes.',
      source: MessageSource.proactive,
    );
    expect(conversation.messages.single.source, MessageSource.proactive);

    await conversation.send('what about that?');
    expect(
      harness.prompts.single,
      startsWith('The app posted this outside your turn'),
    );
    expect(
      harness.prompts.single,
      contains('[proactive] Leaving in 20 minutes.'),
    );
    expect(harness.prompts.single, endsWith('what about that?'));
    // A post is not a dirty Chat session: nothing restarts.
    expect(harness.restarts, 0);

    await conversation.send('and now?');
    expect(harness.prompts.last, 'and now?');
  });

  test('an improvement post rides into the next prompt as [improvement]', () async {
    final harness = _RecordingHarness();
    final conversation = Conversation(harness);
    addTearDown(conversation.dispose);

    conversation.post('Try the smaller fix.', source: MessageSource.improvement);

    await conversation.send('show me');
    expect(
      harness.prompts.single,
      contains('[improvement] Try the smaller fix.'),
    );
  });

  test('the improvement digest keeps recent tags and skips its own notices', () {
    final conversation = Conversation(_RecordingHarness());
    addTearDown(conversation.dispose);

    conversation.post('mine', source: MessageSource.improvement);
    conversation.post('proactive note', source: MessageSource.proactive);
    conversation.post('task note', source: MessageSource.task);
    conversation.post('review note', source: MessageSource.review);
    for (var i = 0; i < 9; i++) {
      conversation.post('note $i', source: MessageSource.chief);
    }

    final digest = conversation.improvementDigest();
    final lines = digest.split('\n');

    expect(lines, hasLength(12));
    expect(lines.first, '[proactive] proactive note');
    expect(lines[1], '[task] task note');
    expect(lines[2], '[review] review note');
    expect(lines.last, '[chief] note 8');
    expect(digest, isNot(contains('[improvement]')));
    expect(digest, isNot(contains('mine')));
  });

  test('the improvement digest caps each message and the total', () {
    final conversation = Conversation(_RecordingHarness());
    addTearDown(conversation.dispose);

    for (var i = 0; i < 15; i++) {
      conversation.post('x' * 500, source: MessageSource.chief);
    }
    final digest = conversation.improvementDigest();
    expect(digest.split('\n').first, startsWith('[chief] '));
    expect(digest.split('\n').first.length, lessThanOrEqualTo(410));
    expect(digest.length, lessThanOrEqualTo(4000));
  });

  test('a prompt that names the handoff does not repeat it', () async {
    final harness = _RecordingHarness();
    final conversation = Conversation(harness);
    addTearDown(conversation.dispose);

    conversation.post('Task t-123 finished: the build passes.', source: MessageSource.task);
    await conversation.send('what about t-123?');

    expect(harness.prompts.single, 'what about t-123?');
  });

  test('a retry while a turn is running does nothing', () async {
    final harness = _HeldHarness();
    final conversation = Conversation(harness);
    addTearDown(conversation.dispose);

    final turn = conversation.send('hello');
    expect(conversation.busy, isTrue);

    await conversation.retryLast();
    // The async* stream starts on listen; one event-loop turn lets it record.
    await Future<void>.delayed(Duration.zero);

    expect(harness.prompts, ['hello']);
    expect(conversation.messages.length, 2);
    expect(conversation.busy, isTrue);

    harness.release();
    await turn;
    expect(conversation.busy, isFalse);
  });

  test('retryLast with nothing to resend is a no-op', () async {
    final harness = _FlakyHarness();
    final conversation = Conversation(harness);
    addTearDown(conversation.dispose);

    await conversation.retryLast();

    expect(harness.prompts, isEmpty);
    expect(conversation.messages, isEmpty);
  });
}
