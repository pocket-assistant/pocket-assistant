import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pocketassistant/agent/attachment.dart';
import 'package:pocketassistant/agent/chat_store.dart';
import 'package:pocketassistant/agent/conversation.dart';

void main() {
  test('transcript survives a save and a fresh load', () {
    final directory = Directory.systemTemp.createTempSync('pocket-store-');
    ChatStore(directory).save([
      ChatMessage(role: Role.you, text: 'hello'),
      ChatMessage(role: Role.chief, text: '**hi**'),
    ]);

    final loaded = ChatStore(directory).load();

    expect(loaded, hasLength(2));
    expect(loaded.first.role, Role.you);
    expect(loaded.first.text, 'hello');
    expect(loaded.last.role, Role.chief);
    expect(loaded.last.text, '**hi**');
    directory.deleteSync(recursive: true);
  });

  test('attachments in a transcript survive a save and a load', () {
    final directory = Directory.systemTemp.createTempSync('pocket-store-');
    const attachment = Attachment(
      name: 'shot.png',
      localPath: '/data/shot.png',
      guestPath: '/workspace/.pocket/attachments/1-shot.png',
      kind: AttachmentKind.image,
      bytes: 42,
    );
    ChatStore(directory).save([
      ChatMessage(role: Role.you, text: '', attachments: const [attachment]),
    ]);

    final loaded = ChatStore(directory).load();

    expect(loaded, hasLength(1));
    expect(loaded.single.text, isEmpty);
    expect(loaded.single.attachments, hasLength(1));
    expect(loaded.single.attachments.single.guestPath, attachment.guestPath);
    expect(loaded.single.attachments.single.kind, AttachmentKind.image);
    directory.deleteSync(recursive: true);
  });

  test('a transcript written before attachments existed still loads', () {
    final directory = Directory.systemTemp.createTempSync('pocket-store-');
    File('${directory.path}/chat.json').writeAsStringSync(
      '[{"role":"you","text":"hello"},{"role":"chief","text":"hi"}]',
    );

    final loaded = ChatStore(directory).load();

    expect(loaded, hasLength(2));
    expect(loaded.first.text, 'hello');
    expect(loaded.first.attachments, isEmpty);
    directory.deleteSync(recursive: true);
  });

  test('a message source survives a save and a load', () {
    final directory = Directory.systemTemp.createTempSync('pocket-store-');
    ChatStore(directory).save([
      ChatMessage(role: Role.chief, text: 'Leaving in 20.', source: MessageSource.proactive),
      ChatMessage(role: Role.chief, text: 'done', source: MessageSource.task),
      ChatMessage(role: Role.chief, text: 'checked', source: MessageSource.review),
      ChatMessage(role: Role.chief, text: 'try this', source: MessageSource.improvement),
      ChatMessage(role: Role.you, text: 'hello'),
      ChatMessage(role: Role.chief, text: 'hi'),
    ]);

    final loaded = ChatStore(directory).load();

    expect(loaded.map((message) => message.source), [
      MessageSource.proactive,
      MessageSource.task,
      MessageSource.review,
      MessageSource.improvement,
      MessageSource.you,
      MessageSource.chief,
    ]);
    directory.deleteSync(recursive: true);
  });

  test('a transcript written before sources existed defaults by role', () {
    final directory = Directory.systemTemp.createTempSync('pocket-store-');
    File('${directory.path}/chat.json').writeAsStringSync(
      '[{"role":"you","text":"hello"},{"role":"chief","text":"hi"}]',
    );

    final loaded = ChatStore(directory).load();

    expect(loaded.first.source, MessageSource.you);
    expect(loaded.last.source, MessageSource.chief);
    directory.deleteSync(recursive: true);
  });

  test('a very long transcript keeps only the newest messages', () {
    final directory = Directory.systemTemp.createTempSync('pocket-store-');
    ChatStore(directory).save([
      for (var i = 0; i < ChatStore.maxMessages + 30; i++)
        ChatMessage(role: Role.you, text: 'm$i'),
    ]);

    final loaded = ChatStore(directory).load();
    expect(loaded, hasLength(ChatStore.maxMessages));
    expect(loaded.first.text, 'm30');
    expect(loaded.last.text, 'm${ChatStore.maxMessages + 29}');
    directory.deleteSync(recursive: true);
  });

  test('a missing or corrupt file loads as an empty transcript', () {
    final directory = Directory.systemTemp.createTempSync('pocket-store-');
    expect(ChatStore(directory).load(), isEmpty);
    File('${directory.path}/chat.json').writeAsStringSync('not json');
    expect(ChatStore(directory).load(), isEmpty);
    directory.deleteSync(recursive: true);
  });
}
