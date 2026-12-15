import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:gpt_markdown/gpt_markdown.dart';

import '../agent/agent_harness.dart';
import '../agent/attachment.dart';
import '../agent/attachment_intake.dart';
import '../agent/background.dart';
import '../agent/chat_store.dart';
import '../agent/composer_picker.dart';
import '../agent/conversation.dart';
import '../agent/harness_factory.dart';
import '../agent/notifications.dart';
import '../approvals/approval_controller.dart';
import '../approvals/approval_gate.dart';
import '../connectors/agent_mcp.dart';
import '../connectors/connector_settings.dart';
import '../devtools/devtools_controller.dart';
import '../dictation/composer_recorder.dart';
import '../dictation/dictation_controller.dart';
import '../dictation/mic_control.dart';
import '../dictation/whisper_transcriber.dart';
import '../memory/memory_store.dart';
import '../proactive/day_context.dart';
import '../report/report_queue.dart';
import '../proactive/proactive_store.dart';
import '../settings/app_settings.dart';
import '../skills/skill_store.dart';
import '../theme/tokens.dart';
import '../widgets/update_banner.dart';
import '../widgets/approval_card.dart';
import '../widgets/chief_pill.dart';
import '../widgets/menu_button.dart';
import '../widgets/empty_state.dart';

/// One persistent session. A status line while the agent works, then the answer.
/// Tool calls never appear here — that is the design, not an oversight.
class ChatScreen extends StatefulWidget {
  const ChatScreen({
    required this.settings,
    this.onBeforeSend,
    this.onTurnEnded,
    this.connectors,
    this.harness,
    this.memory,
    this.skills,
    this.devtools,
    this.approvals,
    this.gate,
    this.dayStore,
    this.picker,
    this.dictation,
    super.key,
  });

  final AppSettings settings;

  /// Called before every turn; the shell uses it to stop a proactive run that
  /// would otherwise touch the same Pi session.
  final Future<void> Function()? onBeforeSend;

  /// Called once a turn is over and the gate is free; the shell uses it to
  /// start work the agent filed during the turn.
  final VoidCallback? onTurnEnded;
  final ConnectorSettings? connectors;
  final MemoryStore? memory;
  final SkillStore? skills;
  final DevToolsController? devtools;
  final ApprovalController? approvals;
  final ApprovalGate? gate;
  final ProactiveStore? dayStore;

  /// Injected by tests; the app uses the fake harness until the runtime ships.
  final AgentHarness? harness;

  /// Injected by tests so a composer test never opens a camera or the system
  /// file browser. The app builds a [DeviceComposerPicker] on first use.
  final ComposerPicker? picker;

  /// Injected by tests with a fake recorder and transcriber, so no test needs a
  /// microphone or the whisper model. The app builds the real one from the
  /// runtime layout.
  final Dictation? dictation;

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
  final FocusNode _inputFocus = FocusNode();
  final ScrollController _scroll = ScrollController();
  DateTime? _busySince;
  Timer? _ticker;
  ChatStore? _store;
  bool _restored = false;
  bool _mcpDirty = false;
  bool _mcpSyncing = false;

  /// Files chosen for the next turn. They are sent with it and then gone.
  final List<Attachment> _pending = [];
  ComposerPicker? _picker;
  bool _attaching = false;

  /// Null until the runtime layout resolves, or when this build has no
  /// microphone at all; the composer then has no mic button.
  DictationController? _dictation;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.settings.addListener(_onSettingsChanged);
    widget.connectors?.addListener(_onConnectorsChanged);
    widget.devtools?.addListener(_onDevToolsChanged);
    _start();
    _startDictation();
  }

  @override
  void didUpdateWidget(covariant ChatScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    final settingsChanged = !identical(oldWidget.settings, widget.settings);
    final harnessChanged = !identical(oldWidget.harness, widget.harness);
    final connectorsChanged = !identical(
      oldWidget.connectors,
      widget.connectors,
    );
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
    if (!identical(oldWidget.devtools, widget.devtools)) {
      oldWidget.devtools?.removeListener(_onDevToolsChanged);
      widget.devtools?.addListener(_onDevToolsChanged);
      _resolvedSignature = null;
    }
    if (!identical(oldWidget.picker, widget.picker)) _picker = widget.picker;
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

  void _onDevToolsChanged() => _resolveIfChanged();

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
        '|${gitAccess ? (widget.connectors?.gitRevision ?? 0) : 0}'
        '|${widget.devtools?.settings.revision ?? 0}';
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
      gate: widget.gate,
      devtools: widget.devtools?.settings.enabled ?? false,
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
      final stored = store.load();
      conversation.restore(stored);
      final keep = {
        for (final message in stored)
          for (final attachment in message.attachments) attachment.localPath,
      };
      unawaited(
        AttachmentIntake(
          workspace: Directory('${widget.settings.dataDir.path}/workspace'),
        ).prune(keep: keep),
      );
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
        _scroll.animateTo(
          _scroll.position.maxScrollExtent,
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOut,
        );
      }
    });
  }

  /// True while a user turn is in flight. Proactive work yields to it.
  bool get busy => _conversation?.busy ?? false;

  /// Drops composer focus, so closing the drawer cannot hand it back and raise
  /// the keyboard again after the user dismissed it.
  void unfocusComposer() => _inputFocus.unfocus();

  /// The Home bridge. A card action becomes a visible user turn, so the agent
  /// answers in Chat with the user watching instead of acting silently.
  Future<void> ask(String prompt) async {
    final trimmed = prompt.trim();
    if (trimmed.isEmpty) return;
    if (!mounted) return;
    // A Home action must not pick up files the user staged for a different
    // message.
    setState(_pending.clear);
    _input.text = trimmed;
    await _send();
  }

  /// Built once: the picker holds a plugin instance and an intake directory.
  ComposerPicker get _composerPicker => _picker ??=
      widget.picker ??
      DeviceComposerPicker(
        intake: AttachmentIntake(
          // Must be the workspace the guest mounts at /workspace, or Pi cannot
          // open what was attached.
          workspace: Directory('${widget.settings.dataDir.path}/workspace'),
        ),
      );

  void _startDictation() {
    final injected = widget.dictation;
    if (injected != null) {
      _dictation = _buildDictation(injected);
      return;
    }
    unawaited(_deviceDictation());
  }

  /// The real seam needs the runtime layout, which is a platform lookup. Until
  /// it resolves, and in a build without storage, there is no mic button.
  Future<void> _deviceDictation() async {
    try {
      final layout = await currentRuntimeLayout();
      if (!mounted) return;
      setState(() {
        _dictation = _buildDictation(
          Dictation(
            recorder: DeviceComposerRecorder(),
            transcriber: WhisperTranscriber(layout),
          ),
        );
      });
    } catch (e) {
      debugPrint('dictation: unavailable: $e');
    }
  }

  DictationController _buildDictation(Dictation dictation) =>
      DictationController(
        dictation: dictation,
        // Inside the workspace, because the guest transcribes it from there.
        directory:
            '${widget.settings.dataDir.path}/workspace/.pocket/dictation',
        onTranscript: _insertTranscript,
        onNote: _note,
      );

  /// The transcript is inserted, never sent: it is text the user still edits.
  void _insertTranscript(String text) {
    if (!mounted) return;
    final existing = _input.text.trimRight();
    final joined = existing.isEmpty ? text : '$existing $text';
    _input.value = TextEditingValue(
      text: joined,
      selection: TextSelection.collapsed(offset: joined.length),
    );
    _inputFocus.requestFocus();
    setState(() {});
  }

  void _note(String message) {
    if (!mounted) return;
    ScaffoldMessenger.maybeOf(context)
        ?.showSnackBar(SnackBar(content: Text(message)));
  }

  void _openAttachmentSheet() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Pd.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(Pd.radiusSheet),
        ),
      ),
      builder: (sheet) => SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 10),
            _SheetAction(
              key: const Key('attach-camera'),
              icon: Icons.photo_camera_outlined,
              label: 'Take photo',
              onTap: () {
                Navigator.of(sheet).pop();
                unawaited(_attachOne(_composerPicker.takePhoto));
              },
            ),
            _SheetAction(
              key: const Key('attach-library'),
              icon: Icons.photo_library_outlined,
              label: 'Photo library',
              onTap: () {
                Navigator.of(sheet).pop();
                unawaited(_attachOne(_composerPicker.pickPhoto));
              },
            ),
            _SheetAction(
              key: const Key('attach-files'),
              icon: Icons.attach_file,
              label: 'Choose file',
              onTap: () {
                Navigator.of(sheet).pop();
                unawaited(_attachAll(_composerPicker.pickFiles));
              },
            ),
            const SizedBox(height: 10),
          ],
        ),
      ),
    );
  }

  Future<void> _attachOne(Future<Attachment?> Function() pick) =>
      _attachAll(() async {
        final one = await pick();
        return one == null ? const <Attachment>[] : <Attachment>[one];
      });

  Future<void> _attachAll(Future<List<Attachment>> Function() pick) async {
    if (_attaching) return;
    _attaching = true;
    if (mounted) setState(() {});
    try {
      final picked = await pick();
      if (!mounted) return;
      final error = _composerPicker.lastError;
      if (picked.isEmpty) {
        if (error != null) {
          ScaffoldMessenger.maybeOf(context)
              ?.showSnackBar(SnackBar(content: Text(error)));
        }
        return;
      }
      var total = _pending.fold<int>(
        0,
        (sum, attachment) => sum + attachment.bytes,
      );
      final accepted = <Attachment>[];
      for (final attachment in picked) {
        if (_pending.length + accepted.length >= AttachmentIntake.maxCount ||
            total + attachment.bytes > AttachmentIntake.maxTurnBytes) {
          // The file is already copied; do not keep an orphan we refused.
          try {
            File(attachment.localPath).deleteSync();
          } on FileSystemException {
            // It was never accepted, so losing it is fine.
          }
          continue;
        }
        accepted.add(attachment);
        total += attachment.bytes;
      }
      if (!mounted) return;
      if (accepted.isEmpty) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          SnackBar(
            content: Text(
              error ?? 'Attach up to 10 files and 50 MB per message.',
            ),
          ),
        );
        return;
      }
      setState(() => _pending.addAll(accepted));
      if (accepted.length < picked.length || error != null) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          SnackBar(
            content: Text(
              error ??
                  'Some files were skipped; 10 files and 50 MB per message.',
            ),
          ),
        );
      }
    } catch (_) {
      // A cancelled pick is normal; a failed copy is one snackbar, not a crash.
      if (mounted) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          const SnackBar(content: Text('That file could not be attached.')),
        );
      }
    } finally {
      _attaching = false;
      if (mounted) setState(() {});
    }
  }

  /// A message the app posted outside a turn: proactive, task or review. The
  /// source is kept so Chief can tell it apart from something the user typed.
  void post(String text, {MessageSource source = MessageSource.proactive}) =>
      _conversation?.post(text, source: source);

  /// A compact recent transcript for the improvement profile. Empty until the
  /// conversation exists.
  String improvementDigest() => _conversation?.improvementDigest() ?? '';

  /// Runs after the bubble is on screen: the slow parts of a turn.
  Future<void> _prepareTurn() async {
    final dayStore = widget.dayStore;
    final day = dayStore == null
        ? Future<void>.value()
        : writeDaySnapshot(
            dataDir: widget.settings.dataDir,
            city: dayStore.city,
            fahrenheit: dayStore.fahrenheit,
          );
    final memory = widget.memory;
    if (memory != null) await memory.drainInbox();
    if (!mounted) return;
    if (_mcpDirty) await _syncMcp();
    await day;
  }

  Future<void> _send() async {
    final conversation = _conversation;
    if (conversation == null || conversation.busy || _attaching) return;
    final text = _input.text;
    final attachments = List<Attachment>.of(_pending);
    if (text.trim().isEmpty && attachments.isEmpty) return;
    _input.clear();
    // Remove only what this turn sends; a pick that lands during the await
    // stays staged for the next message.
    setState(() {
      for (final attachment in attachments) {
        _pending.remove(attachment);
      }
    });
    await _runTurn(
      conversation,
      () => conversation.send(
        text,
        attachments: attachments,
        prepare: _prepareTurn,
      ),
    );
  }

  /// Resend the last user turn after a failure. The composer is left alone: the
  /// retry re-uses the message already in the transcript.
  Future<void> _retry() async {
    final conversation = _conversation;
    if (conversation == null || conversation.busy || _attaching) return;
    await _runTurn(
      conversation,
      () => conversation.retryLast(prepare: _prepareTurn),
    );
  }

  /// The lifecycle around one turn, shared by a fresh send and a retry.
  Future<void> _runTurn(
    Conversation conversation,
    Future<void> Function() start,
  ) async {
    _busySince = DateTime.now();
    _ticker?.cancel();
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
    setState(() {});
    unawaited(BackgroundWork.start());
    unawaited(requestNotificationPermission());

    try {
      // A background run shares this session; stop it before a live turn.
      await widget.onBeforeSend?.call();
      if (!mounted) return;
      await _resolveIfChanged();
      if (!mounted) return;
      // MCP sessions are short-lived and Pi reads them once per process, so a long
      // conversation would otherwise lose its tools silently.
      final mcp = _mcp;
      if (mcp != null && await mcp.refreshIfNeeded()) {
        await conversation.restart();
      }
      final turn = start();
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
      final memory = widget.memory;
      if (memory != null) unawaited(memory.drainInbox());
      unawaited(_drainReports());
      if (_mcpDirty) unawaited(_syncMcp());
      widget.onTurnEnded?.call();
      if (mounted) setState(() => _busySince = null);
    }
  }

  /// Files anything the agent queued with report_bug, then says what happened.
  Future<void> _drainReports() async {
    final drain = await drainReportQueue(widget.settings.dataDir);
    if (!mounted) return;
    final filed = drain.filed;
    final message = filed.isNotEmpty
        ? (filed.length == 1
              ? 'Bug report filed as #${filed.single}.'
              : '${filed.length} bug reports filed.')
        : drain.pending > 0
        ? 'Bug report saved; it files once GitHub is reachable and signed in.'
        : null;
    if (message == null) return;
    ScaffoldMessenger.maybeOf(context)
        ?.showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  void dispose() {
    _ticker?.cancel();
    final conversation = _conversation;
    if (conversation != null) _store?.save(conversation.messages);
    widget.settings.removeListener(_onSettingsChanged);
    widget.connectors?.removeListener(_onConnectorsChanged);
    widget.devtools?.removeListener(_onDevToolsChanged);
    WidgetsBinding.instance.removeObserver(this);
    _conversation?.removeListener(_onChanged);
    _conversation?.dispose();
    unawaited(_mcp?.dispose());
    _dictation?.dispose();
    _input.dispose();
    _inputFocus.dispose();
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
                    itemCount:
                        messages.length + (conversation.status == null ? 0 : 1),
                    itemBuilder: (context, i) {
                      if (i < messages.length) {
                        return _Bubble(message: messages[i]);
                      }
                      return _StatusLine(
                        label: conversation.status!,
                        since: _busySince,
                      );
                    },
                  ),
          ),
          if (widget.approvals != null)
            ApprovalCard(controller: widget.approvals!),
          if (conversation.error != null)
            _ErrorNote(
              message: conversation.error!,
              onRetry:
                  conversation.busy ||
                      !messages.any((message) => message.role == Role.you)
                  ? null
                  : _retry,
            ),
          if (_harnessNote != null && !_harnessNote!.startsWith('pi ·'))
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 0, 24, 4),
              child: Text(
                _harnessNote!,
                style: const TextStyle(fontSize: 10, color: Pd.faint),
              ),
            ),
          const ComposerUpdatePill(),
          _Composer(
            controller: _input,
            onSend: _send,
            busy: conversation.busy || _attaching,
            attachments: _pending,
            onRemove: (attachment) =>
                setState(() => _pending.remove(attachment)),
            onAttach: _openAttachmentSheet,
            dictation: _dictation,
            focusNode: _inputFocus,
          ),
        ],
      ),
    );
  }
}

class _ErrorNote extends StatelessWidget {
  const _ErrorNote({required this.message, this.onRetry});

  final String message;

  /// Null when there is nothing to resend, or a turn already holds the session.
  final VoidCallback? onRetry;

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
              style: const TextStyle(
                fontSize: 11.5,
                height: 1.35,
                color: Pd.stuckAmber,
              ),
            ),
          ),
          if (onRetry != null)
            TextButton(
              key: const Key('chat-retry'),
              onPressed: onRetry,
              style: TextButton.styleFrom(
                minimumSize: Size.zero,
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: const Text(
                'Try again',
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  color: Pd.accent,
                ),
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
    if (compact) return const ScreenMenu();
    return SizedBox(
      height: 145,
      child: Stack(
        children: [
          const ScreenMenu(),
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
                    BoxShadow(
                      color: Color(0x1F1C1712),
                      blurRadius: 10,
                      offset: Offset(0, 2),
                    ),
                  ],
                ),
                child: ClipOval(
                  child: SvgPicture.asset(
                    'assets/figma/avatar.svg',
                    width: 68,
                    height: 68,
                  ),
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

  /// Long-press copies the words. Attachments are not copied: the transcript's
  /// copy is a thumbnail, not the file.
  void _copy(BuildContext context) {
    unawaited(Clipboard.setData(ClipboardData(text: message.text)));
    ScaffoldMessenger.maybeOf(context)
      ?..hideCurrentSnackBar()
      ..showSnackBar(const SnackBar(content: Text('Copied')));
  }

  @override
  Widget build(BuildContext context) {
    final mine = message.role == Role.you;
    final copyable = message.text.trim().isNotEmpty;
    // A handoff from the app says so in small type; the bubble itself is
    // unchanged.
    final sourceLabel = switch (message.source) {
      MessageSource.proactive => 'PROACTIVE',
      MessageSource.task => 'TASK',
      MessageSource.review => 'REVIEW',
      MessageSource.improvement => 'IMPROVEMENT',
      _ => null,
    };
    return Align(
      alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
      child: GestureDetector(
        onLongPress: copyable ? () => _copy(context) : null,
        child: Semantics(
          hint: copyable ? 'Copy message' : null,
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
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (sourceLabel != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: Text(
                      sourceLabel,
                      style: const TextStyle(
                        fontSize: 9.5,
                        fontWeight: FontWeight.w600,
                        letterSpacing: 0.6,
                        color: Pd.faint,
                      ),
                    ),
                  ),
                if (message.attachments.isNotEmpty) ...[
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final attachment in message.attachments)
                        _BubbleAttachment(attachment: attachment),
                    ],
                  ),
                  if (message.text.trim().isNotEmpty) const SizedBox(height: 8),
                ],
                // A turn can be attachments only; drawing an empty markdown block
                // under them would leave a stray gap.
                if (message.text.trim().isNotEmpty ||
                    message.attachments.isEmpty)
                  GptMarkdown(
                    message.text,
                    style: const TextStyle(
                      fontSize: 14,
                      height: 20 / 14,
                      color: Pd.ink,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// What a sent file looks like in the transcript: no x, no border, just the
/// picture or the file name the user chose.
class _BubbleAttachment extends StatelessWidget {
  const _BubbleAttachment({required this.attachment});

  final Attachment attachment;

  @override
  Widget build(BuildContext context) {
    if (attachment.isImage) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(10),
        child: Image.file(
          File(attachment.localPath),
          width: 120,
          height: 120,
          cacheWidth: 240,
          fit: BoxFit.cover,
          errorBuilder: (context, error, stack) => Container(
            width: 120,
            height: 120,
            color: Pd.surfaceTint,
            child: const Center(
              child: Icon(
                Icons.broken_image_outlined,
                size: 22,
                color: Pd.faint,
              ),
            ),
          ),
        ),
      );
    }
    return Container(
      constraints: const BoxConstraints(maxWidth: 200),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: Pd.surface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Pd.hairline),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(
            Icons.insert_drive_file_outlined,
            size: 16,
            color: Pd.muted,
          ),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              attachment.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 12.5, color: Pd.ink),
            ),
          ),
        ],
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
              fontSize: 15.5,
              fontWeight: FontWeight.w500,
              color: Pd.muted,
            ),
          ),
          if (elapsed != null) ...[
            const SizedBox(width: 9),
            Text(
              elapsed,
              style: const TextStyle(fontSize: 12, color: Pd.faint),
            ),
          ],
        ],
      ),
    );
  }
}

class _Composer extends StatefulWidget {
  const _Composer({
    required this.controller,
    required this.onSend,
    required this.busy,
    required this.attachments,
    required this.onRemove,
    required this.onAttach,
    required this.dictation,
    required this.focusNode,
  });

  final TextEditingController controller;
  final Future<void> Function() onSend;
  final bool busy;
  final List<Attachment> attachments;
  final void Function(Attachment attachment) onRemove;
  final VoidCallback onAttach;
  final DictationController? dictation;
  final FocusNode focusNode;

  @override
  State<_Composer> createState() => _ComposerState();
}

class _ComposerState extends State<_Composer>
    with SingleTickerProviderStateMixin {
  late final AnimationController _bounce = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 220),
  );
  late final Animation<double> _scale = TweenSequence<double>([
    TweenSequenceItem(tween: Tween(begin: 1, end: 0.86), weight: 25),
    TweenSequenceItem(tween: Tween(begin: 0.86, end: 1.06), weight: 45),
    TweenSequenceItem(tween: Tween(begin: 1.06, end: 1), weight: 30),
  ]).animate(CurvedAnimation(parent: _bounce, curve: Curves.easeOut));

  @override
  void dispose() {
    _bounce.dispose();
    super.dispose();
  }

  void _tapSend() {
    _bounce.forward(from: 0);
    unawaited(widget.onSend());
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    final busy = widget.busy;
    final attachments = widget.attachments;
    final onRemove = widget.onRemove;
    final onAttach = widget.onAttach;
    final dictation = widget.dictation;
    // The field is the only thing that decides whether Send is live, and it
    // changes without the screen rebuilding, so watch it directly.
    return ValueListenableBuilder<TextEditingValue>(
      valueListenable: controller,
      builder: (context, value, _) {
        final canSend =
            !busy && (value.text.trim().isNotEmpty || attachments.isNotEmpty);
        return Container(
          margin: const EdgeInsets.fromLTRB(16, 8, 16, 8),
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            color: Pd.surface,
            borderRadius: BorderRadius.circular(28),
            border: Border.all(color: Pd.hairline),
            boxShadow: const [
              BoxShadow(
                color: Color(0x1A1C1712),
                blurRadius: 5,
                offset: Offset(0, 2),
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (attachments.isNotEmpty)
                SizedBox(
                  height: 76,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    itemCount: attachments.length,
                    separatorBuilder: (context, index) =>
                        const SizedBox(width: 8),
                    itemBuilder: (context, index) => _AttachmentChip(
                      attachment: attachments[index],
                      onRemove: busy
                          ? null
                          : () => onRemove(attachments[index]),
                    ),
                  ),
                ),
              Row(
                children: [
                  Semantics(
                    button: true,
                    label: 'Attach a file',
                    child: GestureDetector(
                      key: const Key('chat-attach'),
                      onTap: busy ? null : onAttach,
                      child: Container(
                        width: 36,
                        height: 36,
                        decoration: const BoxDecoration(
                          color: Pd.accentSoft,
                          shape: BoxShape.circle,
                        ),
                        child: SvgPicture.asset(
                          'assets/figma/plus.svg',
                          width: 20,
                          height: 20,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: ConstrainedBox(
                      // Six lines is about as tall as the thread can spare; past
                      // that the field scrolls instead of eating the screen.
                      constraints: const BoxConstraints(maxHeight: 132),
                      child: TextField(
                        controller: controller,
                        focusNode: widget.focusNode,
                        minLines: 1,
                        maxLines: 6,
                        keyboardType: TextInputType.multiline,
                        // Return inserts a line break; the button is the only send.
                        textInputAction: TextInputAction.newline,
                        decoration: const InputDecoration(
                          isCollapsed: true,
                          border: InputBorder.none,
                          hintText: 'Ask anything, or say what to build',
                          hintStyle: TextStyle(fontSize: 14, color: Pd.muted),
                        ),
                        style: const TextStyle(
                          fontSize: 14,
                          height: 20 / 14,
                          color: Pd.ink,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  if (dictation != null)
                    MicControl(
                      dictation: dictation,
                      // The idle mic gives way to text or to a running turn; a
                      // take in flight keeps its stop button either way.
                      idleHidden: busy || value.text.trim().isNotEmpty,
                    ),
                  Semantics(
                    button: true,
                    label: 'Send',
                    child: GestureDetector(
                      key: const Key('chat-send'),
                      onTap: canSend ? _tapSend : null,
                      child: ScaleTransition(
                        scale: _scale,
                        child: Container(
                          width: 40,
                          height: 40,
                          decoration: BoxDecoration(
                            color: canSend ? Pd.accent : Pd.hairline,
                            shape: BoxShape.circle,
                            boxShadow: const [
                              BoxShadow(
                                color: Color(0x291C1712),
                                blurRadius: 5,
                                offset: Offset(0, 2),
                              ),
                            ],
                          ),
                          child: SvgPicture.asset(
                            'assets/figma/send.svg',
                            width: 20,
                            height: 20,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }
}

/// One pending file: a thumbnail for an image, an icon for anything else, and
/// an x that only exists while the turn is still the user's to edit.
class _AttachmentChip extends StatelessWidget {
  const _AttachmentChip({required this.attachment, required this.onRemove});

  final Attachment attachment;
  final VoidCallback? onRemove;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 72,
      height: 72,
      child: Stack(
        children: [
          Positioned(
            left: 0,
            top: 0,
            child: Container(
              width: 64,
              height: 64,
              clipBehavior: Clip.antiAlias,
              decoration: BoxDecoration(
                color: Pd.surfaceTint,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: Pd.hairline),
              ),
              child: attachment.isImage
                  ? Image.file(
                      File(attachment.localPath),
                      cacheWidth: 128,
                      fit: BoxFit.cover,
                      errorBuilder: (context, error, stack) => const Center(
                        child: Icon(
                          Icons.broken_image_outlined,
                          size: 20,
                          color: Pd.faint,
                        ),
                      ),
                    )
                  : const Center(
                      child: Icon(
                        Icons.insert_drive_file_outlined,
                        size: 22,
                        color: Pd.muted,
                      ),
                    ),
            ),
          ),
          Positioned(
            top: 0,
            right: 0,
            child: GestureDetector(
              key: Key('attachment-remove-${attachment.guestPath}'),
              onTap: onRemove,
              child: Container(
                width: 20,
                height: 20,
                decoration: const BoxDecoration(
                  color: Pd.ink,
                  shape: BoxShape.circle,
                ),
                child: const Icon(Icons.close, size: 12, color: Pd.surface),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// One row of the attachment sheet. A plain ListTile cannot carry the key the
/// tests look for without leaking into the theme, so this is the whole row.
class _SheetAction extends StatelessWidget {
  const _SheetAction({
    required this.icon,
    required this.label,
    required this.onTap,
    super.key,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
        child: Row(
          children: [
            Icon(icon, size: 20, color: Pd.muted),
            const SizedBox(width: 14),
            Text(label, style: const TextStyle(fontSize: 15, color: Pd.ink)),
          ],
        ),
      ),
    );
  }
}
