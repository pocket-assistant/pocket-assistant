import 'dart:convert';
import 'dart:io';

import 'attachment.dart';
import 'conversation.dart';

/// The visible transcript, stored beside provider.json so an app update or a
/// process death does not erase what was said. Pi's own session (under the
/// persistent workspace) carries the model's memory; this is what the screen
/// paints on launch.
class ChatStore {
  ChatStore(this.directory);

  final Directory directory;

  File get _file => File('${directory.path}/chat.json');

  /// The transcript is display only (Pi's own session carries the model's
  /// memory), so the oldest lines can be dropped once it grows this long.
  static const maxMessages = 500;

  List<ChatMessage> load() {
    try {
      if (!_file.existsSync()) return const [];
      final raw = jsonDecode(_file.readAsStringSync());
      if (raw is! List) return const [];
      return raw.whereType<Map>().map((entry) {
        final role = entry['role'] == 'you' ? Role.you : Role.chief;
        final text = entry['text'];
        final attachments = entry['attachments'];
        // A transcript written before sources existed has no key; the role
        // alone restores it as you or Chief.
        MessageSource? source;
        for (final value in MessageSource.values) {
          if (value.name == entry['source']) source = value;
        }
        return ChatMessage(
          role: role,
          text: text is String ? text : '',
          source: source,
          // Transcripts written before attachments existed have no key; they
          // must keep loading exactly as they did.
          attachments: attachments is List
              ? attachments
                  .map(Attachment.fromJson)
                  .whereType<Attachment>()
                  .toList()
              : const [],
        );
      }).toList();
    } catch (_) {
      // A corrupt transcript is not worth refusing to start over.
      return const [];
    }
  }

  void save(List<ChatMessage> messages) {
    try {
      directory.createSync(recursive: true);
      final kept = messages.length > maxMessages
          ? messages.sublist(messages.length - maxMessages)
          : messages;
      final encoded = jsonEncode([
        for (final message in kept)
          {
            'role': message.role == Role.you ? 'you' : 'chief',
            'source': message.source.name,
            'text': message.text,
            if (message.attachments.isNotEmpty)
              'attachments': [
                for (final attachment in message.attachments) attachment.toJson(),
              ],
          },
      ]);
      final temp = File('${_file.path}.tmp');
      temp.writeAsStringSync(encoded);
      temp.renameSync(_file.path);
    } catch (_) {
      // Losing one save is better than crashing the chat.
    }
  }
}
