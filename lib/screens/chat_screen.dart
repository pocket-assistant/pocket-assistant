import 'package:flutter/material.dart';

import '../widgets/empty_state.dart';

/// One persistent session. No tool cards: a status line while it works, then
/// the answer. This screen is the record, not the workbench.
class ChatScreen extends StatelessWidget {
  const ChatScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return const SafeArea(
      bottom: false,
      child: Padding(
        padding: EdgeInsets.fromLTRB(16, 24, 16, 24),
        child: EmptyState(
          icon: Icons.chat_bubble_outline,
          title: 'Nothing said yet',
          body: 'One session, kept open. Say something, or ask Chief for a card on Home.',
        ),
      ),
    );
  }
}
