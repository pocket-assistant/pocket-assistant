import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:gpt_markdown/gpt_markdown.dart';

import '../agent/agent_harness.dart';
import '../agent/background.dart';
import '../agent/chat_store.dart';
import '../agent/conversation.dart';
import '../agent/harness_factory.dart';
import '../agent/notifications.dart';
import '../connectors/agent_mcp.dart';
import '../connectors/connector_settings.dart';
import '../memory/memory_store.dart';
import '../proactive/day_context.dart';
import '../proactive/proactive_store.dart';
import '../settings/app_settings.dart';
import '../skills/skill_store.dart';
import '../theme/tokens.dart';
import '../widgets/chief_pill.dart';
import '../widgets/empty_state.dart';

/// One persistent session. A status line while the agent works, then the answer.
/// Tool calls never appear here — that is the design, not an oversight.
class ChatScreen extends StatefulWidget {
  const ChatScreen({
    required this.settings,
    this.connectors,
    this.harness,
    this.memory,
    this.skills,
    this.dayStore,
    super.key,
  });

  final AppSettings settings;
  final ConnectorSettings? connectors;
  final MemoryStore? memory;
  final SkillStore? skills;
  final ProactiveStore? dayStore;

  /// Injected by tests; the app uses the fake harness until the runtime ships.
  final AgentHarness? harness;

  @override
  State<ChatScreen> createState() => ChatScreenState();
}

class ChatScreenState extends State<ChatScreen> with WidgetsBindingObserver {
  Conversation? _conversation;
  AgentMcp? _mcp;
  String? _harnessNote;
  String? _resolvedSignature;
  int _resolveToken = 0;
  final TextEditingController _input = TextEditingController();
  final ScrollController _scroll = ScrollController();
  DateTime? _busySince;
  Timer? _ticker;
  ChatStore? _store;
  bool _restored = false;
  bool _mcpDirty = false;
  bool _mcpSyncing = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.settings.addListener(_onSettingsChanged);
    widget.connectors?.addListener(_onConnectorsChanged);
    _start();
  }

  @override
  void didUpdateWidget(covariant ChatScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    final settingsChanged = !identical(oldWidget.settings, widget.settings);
    final harnessChanged = !identical(oldWidget.harness, widget.harness);
    final connectorsChanged = !identical(oldWidget.connectors, widget.connectors);
    if (settingsChanged) {
      oldWidget.settings.removeListener(_onSettingsChanged);
      widget.settings.addListener(_onSettingsChanged);
    }
    if (connectorsChanged) {
      oldWidget.connectors?.removeListener(_onConnectorsChanged);
      widget.connectors?.addListener(_onConnectorsChanged);
      _mcpDirty = true;
      unawaited(_syncMcp());
    }
    if (harnessChanged) {
      final old = _conversation;
      if (old != null) {
        old.removeListener(_onChanged);
        old.dispose();
        _conversation = null;
      }
    }
    if (settingsChanged || harnessChanged) {
      _resolvedSignature = null;
      _start();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // The runtime is installed outside Settings' ChangeNotifier, so coming back
    // to the app is the other moment its readiness can have changed.
    if (state == AppLifecycleState.resumed) _resolveIfChanged();
  }

  void _onSettingsChanged() => _resolveIfChanged();

  void _onConnectorsChanged() {
    _mcpDirty = true;
    unawaited(_syncMcp());
  }

  /// Rebuild only when the things that decide the harness changed. Fetching a
  /// model list, for instance, must not restart the session.
  Future<void> _resolveIfChanged() async {
    if (widget.harness != null) return;
    final token = ++_resolveToken;
    final signature = await _harnessSignature();
    if (!mounted || token != _resolveToken) return;
    if (signature == _resolvedSignature && _conversation != null) return;
    await _start(token: token, signature: signature);
  }

  Future<String> _harnessSignature() async {
    final ready = await runtimeInstalled();
    final settings = widget.settings;
    final gitAccess = widget.connectors?.gitAccess ?? false;
    return '${settings.providerId}|${settings.model}|${settings.hasKey}|$ready'
        '|${widget.memory?.revision ?? 0}|${widget.skills?.revision ?? 0}'
        '|$gitAccess'
        '|${gitAccess ? (widget.connectors?.gitRevision ?? 0) : 0}';
  }

  Future<void> _start({int? token, String? signature}) async {
    final resolution = token ?? ++_resolveToken;
    final injected = widget.harness;
    if (injected != null) {
      if (_conversation == null) _attach(Conversation(injected));
      return;
    }

    final resolvedSignature = signature ?? await _harnessSignature();
    if (!mounted || resolution != _resolveToken) return;

    final connectors = widget.connectors;
    final mcp = connectors == null ? null : await buildMcp(connectors);
    final previousMcp = _mcp;
    _mcp = mcp;
    unawaited(previousMcp?.dispose());
    // Pi reads mcp.json at startup. Write it before launch, never after, or the
    // MCP layer reloads mid-session and the toolset collapses.
    if (mcp != null) {
      await mcp.write();
      if (!mounted || resolution != _resolveToken) return;
    }
    final choice = await buildHarness(
      widget.settings,
      memory: widget.memory,
      skills: widget.skills,
      connectors: widget.connectors,
    );
    if (!mounted || resolution != _resolveToken) {
      await choice.harness.dispose();
      return;
    }

    _resolvedSignature = resolvedSignature;
    _harnessNote = choice.reason;
    final current = _conversation;
    if (current == null) {
      _attach(Conversation(choice.harness));
    } else {
      current.replaceHarness(choice.harness);
      setState(() {});
    }
  }

  /// A connector was added or removed while Chat was open. Rewrite mcp.json and
  /// restart Pi once, before the next turn, so the new tools are actually
  /// registered. While a turn is running, defer to its finally block.
  Future<void> _syncMcp() async {
    if (widget.harness != null || _mcpSyncing) return;
    final conversation = _conversation;
    if (conversation != null && conversation.busy) return;
    final connectors = widget.connectors;
    if (connectors == null) return;
    _mcpSyncing = true;
    try {
      final mcp = _mcp ?? await buildMcp(connectors);
      _mcp = mcp;
      if (mcp == null) return;
      await mcp.write();
      if (!mounted) return;
      _mcpDirty = false;
      if (mcp.changed) {
        final current = _conversation;
        if (current != null && !current.busy) await current.restart();
      }
    } finally {
      _mcpSyncing = false;
    }
    if (_mcpDirty && !(conversation?.busy ?? false)) unawaited(_syncMcp());
  }

  void _attach(Conversation conversation) {
    _conversation = conversation;
    conversation.addListener(_onChanged);
    if (!_restored) {
      _restored = true;
      final store = ChatStore(widget.settings.dataDir);
      _store = store;
      conversation.restore(store.load());
    }
    setState(() {});
  }

  void _onChanged() {
    if (!mounted) return;
    setState(() {});
    // Saving here would rewrite the whole transcript for every streamed token.
    // _send saves once when the turn starts and once when it settles.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) {
        _scroll.animateTo(_scroll.position.maxScrollExtent,
            duration: const Duration(milliseconds: 180), curve: Curves.easeOut);
      }
    });
  }

  /// True while a user turn is in flight. Proactive work yields to it.
  bool get busy => _conversation?.busy ?? false;

  /// The Home bridge. A card action becomes a visible user turn, so the agent
  /// answers in Chat with the user watching instead of acting silently.
  Future<void> ask(String prompt) async {
    final trimmed = prompt.trim();
    if (trimmed.isEmpty) return;
    _input.text = trimmed;
    await _send();
  }

  Future<void> _send() async {
    // Facts the agent remembered last turn are in the inbox; the next process
    // must read the regenerated AGENTS.md. _resolveIfChanged restarts only when
    // a store revision actually moved.
    final memory = widget.memory;
    if (memory != null) {
      await memory.drainInbox();
      if (!mounted) return;
    }
    // Chat gets the same day the proactive loop sees. The guest's read_day tool
    // reads this file, so it must exist before the turn starts. A standalone
    // ChatScreen (tests) has no day store and skips the snapshot.
    final dayStore = widget.dayStore;
    if (dayStore != null) {
      await writeDaySnapshot(
        dataDir: widget.settings.dataDir,
        city: dayStore.city,
        fahrenheit: dayStore.fahrenheit,
      );
      if (!mounted) return;
    }
    if (_mcpDirty) await _syncMcp();
    if (!mounted) return;
    await _resolveIfChanged();
    if (!mounted) return;
    final conversation = _conversation;
    if (conversation == null) return;
    final text = _input.text;
    if (text.trim().isEmpty) return;
    _input.clear();
    _busySince = DateTime.now();
    _ticker?.cancel();
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
    setState(() {});
    unawaited(BackgroundWork.start());
    unawaited(requestNotificationPermission());

    try {
      // MCP sessions are short-lived and Pi reads them once per process, so a long
      // conversation would otherwise lose its tools silently.
      final mcp = _mcp;
      if (mcp != null && await mcp.refreshIfNeeded()) {
        await conversation.restart();
      }
      final turn = conversation.send(text);
      // The user's line is in the transcript now; keep it even if the process dies.
      _store?.save(conversation.messages);
      await turn;
    } finally {
      unawaited(BackgroundWork.stop());
      _ticker?.cancel();
      _ticker = null;
      _store?.save(conversation.messages);
      // Make a fact the agent just remembered visible in the Memory screen now;
      // the next turn restarts Pi so it is in the regenerated AGENTS.md.
      if (memory != null) unawaited(memory.drainInbox());
      if (_mcpDirty) unawaited(_syncMcp());
      if (mounted) setState(() => _busySince = null);
    }
  }

  @override
  void dispose() {
    _ticker?.cancel();
    final conversation = _conversation;
    if (conversation != null) _store?.save(conversation.messages);
    widget.settings.removeListener(_onSettingsChanged);
    widget.connectors?.removeListener(_onConnectorsChanged);
    WidgetsBinding.instance.removeObserver(this);
    _conversation?.removeListener(_onChanged);
    _conversation?.dispose();
    unawaited(_mcp?.dispose());
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final conversation = _conversation;
    if (conversation == null) {
      // Harness still resolving: show the screen the user will get, not a spinner.
      return SafeArea(
        bottom: false,
        child: Column(
          children: [
            _ChatHeader(),
            const Expanded(
              child: SingleChildScrollView(
                padding: EdgeInsets.fromLTRB(16, 24, 16, 24),
                child: EmptyState(
                  icon: Icons.chat_bubble_outline,
                  title: 'Nothing said yet',
                  body: 'One session, kept open. Say something, or ask Chief for a card on Home.',
                ),
              ),
            ),
          ],
        ),
      );
    }
    final messages = conversation.messages;
    return SafeArea(
      bottom: false,
      child: Column(
        children: [
          _ChatHeader(),
          Expanded(
            child: messages.isEmpty
                ? const SingleChildScrollView(
                    padding: EdgeInsets.fromLTRB(16, 24, 16, 24),
                    child: EmptyState(
                      icon: Icons.chat_bubble_outline,
                      title: 'Nothing said yet',
                      body: 'One session, kept open. Say something, or ask Chief for a card on Home.',
                    ),
                  )
                : ListView.builder(
                    controller: _scroll,
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                    itemCount: messages.length + (conversation.status == null ? 0 : 1),
                    itemBuilder: (context, i) {
                      if (i < messages.length) return _Bubble(message: messages[i]);
                      return _StatusLine(label: conversation.status!, since: _busySince);
                    },
                  ),
          ),
          if (conversation.error != null)
            _ErrorNote(message: conversation.error!),
          if (_harnessNote != null && !_harnessNote!.startsWith('pi ·'))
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

class _ErrorNote extends StatelessWidget {
  const _ErrorNote({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.error_outline, size: 14, color: Pd.stuckAmber),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              style: const TextStyle(fontSize: 11.5, height: 1.35, color: Pd.stuckAmber),
            ),
          ),
        ],
      ),
    );
  }
}

/// Chat's own header: menu at the top left, the portrait centred, and the
/// name pill overlapping it. Fixed height so the thread always starts at 145.
class _ChatHeader extends StatelessWidget {
  const _ChatHeader();

  @override
  Widget build(BuildContext context) {
    // The keyboard can leave less height than the full portrait header. Drop to
    // the menu row so the composer and the thread never overflow.
    final compact = MediaQuery.viewInsetsOf(context).bottom > 0;
    if (compact) {
      return SizedBox(
        height: 56,
        child: Align(
          alignment: Alignment.centerLeft,
          child: Padding(
            padding: const EdgeInsets.only(left: 16),
            child: SizedBox(
              width: 40,
              height: 40,
              child: InkWell(
                borderRadius: BorderRadius.circular(20),
                onTap: () => Scaffold.of(context).openDrawer(),
                child: Center(
                  child: SvgPicture.asset('assets/figma/menu.svg', width: 24, height: 24),
                ),
              ),
            ),
          ),
        ),
      );
    }
    return SizedBox(
      height: 145,
      child: Stack(
        children: [
          Positioned(
            left: 16,
            top: 32,
            child: SizedBox(
              width: 40,
              height: 40,
              child: InkWell(
                borderRadius: BorderRadius.circular(20),
                onTap: () => Scaffold.of(context).openDrawer(),
                child: Center(
                  child: SvgPicture.asset('assets/figma/menu.svg', width: 24, height: 24),
                ),
              ),
            ),
          ),
          Positioned(
            top: 32,
            left: 0,
            right: 0,
            child: Center(
              child: Container(
                width: 68,
                height: 68,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: const Color(0xFFD9C4B4),
                  border: Border.all(color: Colors.white, width: 2),
                  boxShadow: const [
                    BoxShadow(color: Color(0x1F1C1712), blurRadius: 10, offset: Offset(0, 2)),
                  ],
                ),
                child: ClipOval(
                  child: SvgPicture.asset('assets/figma/avatar.svg', width: 68, height: 68),
                ),
              ),
            ),
          ),
          const Positioned(
            top: 85,
            left: 0,
            right: 0,
            child: Center(child: ChiefPill()),
          ),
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
        constraints: const BoxConstraints(maxWidth: 296),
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
        child: GptMarkdown(
          message.text,
          style: const TextStyle(fontSize: 14, height: 20 / 14, color: Pd.ink),
        ),
      ),
    );
  }
}

class _StatusLine extends StatelessWidget {
  const _StatusLine({required this.label, this.since});

  final String label;
  final DateTime? since;

  String? get _elapsed {
    final start = since;
    if (start == null) return null;
    final seconds = DateTime.now().difference(start).inSeconds;
    return '${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final elapsed = _elapsed;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12, left: 4),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          SvgPicture.asset('assets/figma/pulse.svg', width: 8, height: 8),
          const SizedBox(width: 9),
          Text(
            label,
            style: const TextStyle(
                fontSize: 15.5, fontWeight: FontWeight.w500, color: Pd.muted),
          ),
          if (elapsed != null) ...[
            const SizedBox(width: 9),
            Text(elapsed, style: const TextStyle(fontSize: 12, color: Pd.faint)),
          ],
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
        boxShadow: const [
          BoxShadow(color: Color(0x1A1C1712), blurRadius: 5, offset: Offset(0, 2)),
        ],
      ),
      child: Row(
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: const BoxDecoration(color: Pd.accentSoft, shape: BoxShape.circle),
            child: SvgPicture.asset('assets/figma/plus.svg', width: 20, height: 20),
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
            key: const Key('chat-send'),
            onTap: busy ? null : onSend,
            child: Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: busy ? Pd.hairline : Pd.accent,
                shape: BoxShape.circle,
                boxShadow: const [
                  BoxShadow(color: Color(0x291C1712), blurRadius: 5, offset: Offset(0, 2)),
                ],
              ),
              child: SvgPicture.asset('assets/figma/send.svg', width: 20, height: 20),
            ),
          ),
        ],
      ),
    );
  }
}
