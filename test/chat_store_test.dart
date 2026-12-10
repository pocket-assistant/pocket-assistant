import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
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
