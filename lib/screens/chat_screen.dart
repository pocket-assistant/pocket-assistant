import 'package:flutter/material.dart';

import '../agent/agent_harness.dart';
import '../agent/conversation.dart';
import '../agent/harness_factory.dart';
import '../settings/app_settings.dart';
import '../theme/tokens.dart';
import '../widgets/empty_state.dart';

/// One persistent session. A status line while the agent works, then the answer.
/// Tool calls never appear here — that is the design, not an oversight.
class ChatScreen extends StatefulWidget {
  const ChatScreen({required this.settings, this.harness, super.key});

  final AppSettings settings;

  /// Injected by tests; the app uses the fake harness until the runtime ships.
  final AgentHarness? harness;

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> {
  Conversation? _conversation;
  String? _harnessNote;
  final TextEditingController _input = TextEditingController();
  final ScrollController _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    _start();
  }

  Future<void> _start() async {
    if (widget.harness != null) {
      _attach(Conversation(widget.harness!));
      return;
    }
    final choice = await buildHarness(widget.settings);
    if (!mounted) return;
    _harnessNote = choice.reason;
    _attach(Conversation(choice.harness));
  }

  void _attach(Conversation conversation) {
    _conversation = conversation;
    conversation.addListener(_onChanged);
    setState(() {});
  }

  void _onChanged() {
    if (!mounted) return;
    setState(() {});
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) {
        _scroll.animateTo(_scroll.position.maxScrollExtent,
            duration: const Duration(milliseconds: 180), curve: Curves.easeOut);
      }
    });
  }

  Future<void> _send() async {
    final conversation = _conversation;
    if (conversation == null) return;
    final text = _input.text;
    if (text.trim().isEmpty) return;
    _input.clear();
    await conversation.send(text);
  }

  @override
  void dispose() {
    _conversation?.removeListener(_onChanged);
    _conversation?.dispose();
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final conversation = _conversation;
    if (conversation == null) {
      // Harness still resolving: show the screen the user will get, not a spinner.
      return const Padding(
        padding: EdgeInsets.fromLTRB(16, 24, 16, 24),
        child: EmptyState(
          icon: Icons.chat_bubble_outline,
          title: 'Nothing said yet',
          body: 'One session, kept open. Say something, or ask Chief for a card on Home.',
        ),
      );
    }
    final messages = conversation.messages;
    return SafeArea(
      bottom: false,
      child: Column(
        children: [
          Expanded(
            child: messages.isEmpty
                ? const Padding(
                    padding: EdgeInsets.fromLTRB(16, 24, 16, 24),
                    child: EmptyState(
                      icon: Icons.chat_bubble_outline,
                      title: 'Nothing said yet',
                      body: 'One session, kept open. Say something, or ask Chief for a card on Home.',
                    ),
                  )
                : ListView.builder(
                    controller: _scroll,
                    padding: const EdgeInsets.fromLTRB(16, 24, 16, 8),
                    itemCount: messages.length + (conversation.status == null ? 0 : 1),
                    itemBuilder: (context, i) {
                      if (i < messages.length) return _Bubble(message: messages[i]);
                      return _StatusLine(label: conversation.status!);
                    },
                  ),
          ),
          if (_harnessNote != null && !_harnessNote!.startsWith('pi inside'))
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 0, 24, 4),
              child: Text(_harnessNote!, style: const TextStyle(fontSize: 10, color: Pd.faint)),
            ),
          _Composer(controller: _input, onSend: _send, busy: conversation.busy),
        ],
      ),
    );
  }
}

class _Bubble extends StatelessWidget {
  const _Bubble({required this.message});

  final ChatMessage message;

  @override
  Widget build(BuildContext context) {
    final mine = message.role == Role.you;
    return Align(
      alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        constraints: const BoxConstraints(maxWidth: 300),
        margin: const EdgeInsets.only(bottom: 12),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
          color: mine ? const Color(0xFFEDE4D6) : Pd.surfaceTint,
          borderRadius: BorderRadius.only(
            topLeft: const Radius.circular(18),
            topRight: const Radius.circular(18),
            bottomLeft: Radius.circular(mine ? 18 : 6),
            bottomRight: Radius.circular(mine ? 6 : 18),
          ),
          border: mine ? null : Border.all(color: Pd.hairline),
        ),
        child: Text(
          message.text,
          style: const TextStyle(fontSize: 14, height: 1.42, color: Pd.ink),
        ),
      ),
    );
  }
}

class _StatusLine extends StatelessWidget {
  const _StatusLine({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12, left: 4),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 8,
            height: 8,
            decoration: const BoxDecoration(color: Pd.liveGreen, shape: BoxShape.circle),
          ),
          const SizedBox(width: 9),
          Text(
            label,
            style: const TextStyle(
                fontSize: 15.5, fontWeight: FontWeight.w500, color: Pd.muted),
          ),
        ],
      ),
    );
  }
}

class _Composer extends StatelessWidget {
  const _Composer({required this.controller, required this.onSend, required this.busy});

  final TextEditingController controller;
  final Future<void> Function() onSend;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: Pd.surface,
        borderRadius: BorderRadius.circular(28),
        border: Border.all(color: Pd.hairline),
      ),
      child: Row(
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: const BoxDecoration(color: Pd.accentSoft, shape: BoxShape.circle),
            child: const Icon(Icons.add, size: 20, color: Pd.accent),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: TextField(
              controller: controller,
              textInputAction: TextInputAction.send,
              onSubmitted: (_) => onSend(),
              decoration: const InputDecoration(
                isCollapsed: true,
                border: InputBorder.none,
                hintText: 'Ask anything, or say what to build',
                hintStyle: TextStyle(fontSize: 14, color: Pd.muted),
              ),
              style: const TextStyle(fontSize: 14, color: Pd.ink),
            ),
          ),
          const SizedBox(width: 8),
          GestureDetector(
            onTap: busy ? null : onSend,
            child: Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: busy ? Pd.hairline : Pd.accent,
                shape: BoxShape.circle,
              ),
              child: const Icon(Icons.arrow_upward, size: 20, color: Colors.white),
            ),
          ),
        ],
      ),
    );
  }
}
