import 'dart:async';
import 'dart:io';

import 'package:a2ui_core/a2ui_core.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart' show FrameTiming;
import 'package:path_provider/path_provider.dart';

import 'a2ui/home_controller.dart';
import 'agent/conversation.dart';
import 'approvals/approval_controller.dart';
import 'approvals/approval_gate.dart';
import 'approvals/approval_platform.dart';
import 'approvals/permission_store.dart';
import 'agent/harness_factory.dart';
import 'agent/pi_worker.dart';
import 'agent/worker_pool.dart';
import 'a2ui/home_preview.dart';
import 'background/background_improvement.dart';
import 'background/background_proactive.dart';
import 'improvement/improvement_controller.dart';
import 'memory/memory_store.dart';
import 'perf/perf_log.dart';
import 'proactive/proactive_controller.dart';
import 'screens/chat_screen.dart';
import 'screens/home_screen.dart';
import 'screens/tasks_screen.dart';
import 'connectors/connector_settings.dart';
import 'connectors/github_access.dart';
import 'devtools/devtools_controller.dart';
import 'devtools/devtools_settings.dart';
import 'settings/app_settings.dart';
import 'skills/skill_store.dart';
import 'tasks/task_controller.dart';
import 'theme/tokens.dart';
import 'update/release_channel.dart';
import 'update/release_notes.dart';
import 'update/updater.dart';
import 'widgets/app_drawer.dart';
import 'widgets/bottom_bar.dart';
import 'widgets/changelog_dialog.dart';
import 'widgets/update_banner.dart';

class PocketAssistantApp extends StatefulWidget {
  const PocketAssistantApp({this.settingsOverride, super.key});

  /// Injected by tests, which have no plugin host. The app never sets it.
  final AppSettings? settingsOverride;

  @override
  State<PocketAssistantApp> createState() => _PocketAssistantAppState();
}

class _PocketAssistantAppState extends State<PocketAssistantApp>
    with WidgetsBindingObserver {
  AppSettings? _settings;
  ConnectorSettings? _connectors;
  MemoryStore? _memory;
  SkillStore? _skills;
  Updater? _updater;
  DevToolsController? _devtools;
  bool _observing = false;
  bool _recordingFrames = false;
  Directory? _dataDir;
  String? _storageError;
  final _navigatorKey = GlobalKey<NavigatorState>();

  @override
  void initState() {
    super.initState();
    final override = widget.settingsOverride;
    if (override != null) {
      _settings = override;
    } else {
      _observing = true;
      WidgetsBinding.instance.addObserver(this);
      _load();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _updater?.check();
      unawaited(_devtools?.ensureConnected() ?? Future<void>.value());
    }
  }

  /// Developer Tools owns the perf sink: turning it on attaches the log and the
  /// frame timings callback, turning it off removes both and drops the rows.
  /// A normal build never records a frame.
  void _applyDevTools() {
    final on = _devtools?.settings.enabled ?? false;
    PerfLog.enabled = on;
    final directory = _dataDir;
    if (on && directory != null) {
      PerfLog.attach(Directory('${directory.path}/workspace'));
      if (!_recordingFrames) {
        _recordingFrames = true;
        WidgetsBinding.instance.addTimingsCallback(_recordFrames);
      }
      return;
    }
    if (_recordingFrames) {
      _recordingFrames = false;
      WidgetsBinding.instance.removeTimingsCallback(_recordFrames);
    }
    PerfLog.detach();
  }

  /// Slow frames only: at 60 fps recording every frame buries the turn data.
  /// `PerfLog.span` buffers the row; the write happens on its timer.
  void _recordFrames(List<FrameTiming> timings) {
    for (final timing in timings) {
      final total = timing.totalSpan.inMilliseconds;
      if (total < 24) continue;
      PerfLog.span(
        'frame',
        'frame',
        ms: total,
        meta: {
          'buildMs': timing.buildDuration.inMilliseconds,
          'rasterMs': timing.rasterDuration.inMilliseconds,
        },
      );
    }
  }

  @override
  void dispose() {
    if (_recordingFrames) {
      WidgetsBinding.instance.removeTimingsCallback(_recordFrames);
    }
    _devtools?.settings.removeListener(_applyDevTools);
    if (_observing) WidgetsBinding.instance.removeObserver(this);
    _updater?.dispose();
    _devtools?.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    debugPrint('startup: load');
    Directory directory;
    try {
      directory = await getApplicationSupportDirectory().timeout(
        const Duration(seconds: 10),
      );
    } catch (e) {
      // Falling back to systemTemp looks healthy but silently loses every setting
      // and the transcript on the next launch. Say so instead.
      debugPrint('storage unavailable: $e');
      if (mounted) {
        setState(
          () => _storageError = 'Pocket Assistant cannot open its storage, so settings and chat cannot be saved.',
        );
      }
      return;
    }
    debugPrint('startup: directory $directory');
    _dataDir = directory;
    final connectors = ConnectorSettings(dataDir: directory);
    try {
      await connectors.load();
    } catch (_) {
      // Connectors are optional; a store that will not open must not blank the app.
    }
    final settings = AppSettings(dataDir: directory);
    try {
      await settings.load();
    } catch (_) {
      // A settings store that cannot be read must not blank the app.
    }
    final memory = MemoryStore(dataDir: directory);
    await memory.load();
    final skills = SkillStore(dataDir: directory);
    await skills.load();
    DevToolsController? devtools;
    if (devToolsBuild || kDebugMode) {
      devtools = DevToolsController(
        settings: DevToolsSettings(dataDir: directory),
      );
      await devtools.load();
      devtools.settings.addListener(_applyDevTools);
    }
    _devtools = devtools;
    // Perf recording starts only if Developer Tools was left on; the frame
    // callback is never installed at launch otherwise.
    _applyDevTools();
    if (mounted) {
      debugPrint('startup: shell');
      setState(() {
        _settings = settings;
        _connectors = connectors;
        _memory = memory;
        _skills = skills;
      });
      // The binaries are harmless without the opt-in; pre-installing them in the
      // background is what makes the switch instant later.
      unawaited(GitHubAccess.warm(connectors));
      // Never let the updater stand between launch and the first frame. The
      // debug package has a different application id and signature, so a
      // release APK would never install over it; do not offer one there.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || kDebugMode) return;
        try {
          final updater = Updater(channel: settings.releaseChannel);
          setState(() => _updater = updater);
          unawaited(updater.check());
        } catch (e) {
          debugPrint('startup: updater failed: $e');
        }
      });
    }
    unawaited(_showChangelog(directory, settings.releaseChannel));
  }

  /// One GitHub release body per installed version, shown after the shell is
  /// laid out so it cannot delay startup.
  Future<void> _showChangelog(
    Directory directory,
    ReleaseChannel channel,
  ) async {
    final notes = await ReleaseNotesStore(
      dataDir: directory,
      channel: channel,
    ).takeUnseen();
    if (notes == null || !mounted) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final context = _navigatorKey.currentContext;
      if (context == null) return;
      unawaited(
        showDialog<void>(
          context: context,
          builder: (_) => ChangelogDialog(notes: notes),
        ),
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final settings = _settings;
    final app = MaterialApp(
      title: 'Pocket Assistant',
      navigatorKey: _navigatorKey,
      theme: buildTheme(),
      debugShowCheckedModeBanner: false,
      home: _storageError != null
          ? _StorageError(message: _storageError!, onRetry: _load)
          : settings == null
          ? const Scaffold(backgroundColor: Pd.canvas, body: SizedBox.shrink())
          : Shell(
              settings: settings,
              connectors: _connectors,
              memory: _memory,
              skills: _skills,
              devtools: _devtools,
            ),
    );
    final updater = _updater;
    return updater == null ? app : UpdateScope(updater: updater, child: app);
  }
}

/// Shown when the app support directory cannot be opened. Retrying is cheaper
/// than pretending to work and losing the data later.
class _StorageError extends StatelessWidget {
  const _StorageError({required this.message, required this.onRetry});

  final String message;
  final Future<void> Function() onRetry;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Pd.canvas,
      body: SafeArea(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(32),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(
                  Icons.sd_card_alert_outlined,
                  size: 32,
                  color: Pd.stuckAmber,
                ),
                const SizedBox(height: 14),
                Text(
                  message,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 13,
                    height: 1.45,
                    color: Pd.ink,
                  ),
                ),
                const SizedBox(height: 16),
                FilledButton(
                  style: FilledButton.styleFrom(backgroundColor: Pd.accent),
                  onPressed: onRetry,
                  child: const Text('Retry'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Three tabs, one session, one agent-built surface.
class Shell extends StatefulWidget {
  const Shell({
    required this.settings,
    required this.connectors,
    this.memory,
    this.skills,
    this.devtools,
    super.key,
  });

  final AppSettings settings;
  final ConnectorSettings? connectors;
  final MemoryStore? memory;
  final SkillStore? skills;
  final DevToolsController? devtools;

  @override
  State<Shell> createState() => _ShellState();
}

class _ShellState extends State<Shell> with WidgetsBindingObserver {
  int _index = 0;
  final _chatKey = GlobalKey<ChatScreenState>();
  late final HomeController _home;
  late final HomePreviewController _preview;
  late final HomePreviewRequest _previewRequest;
  late final ProactiveController _proactive;
  late final TaskController _tasks;
  late final ImprovementController _improvement;
  late final WorkerPool _workers;
  late final PermissionStore _permissions;
  late final ApprovalController _approvals;
  late final ApprovalGate _gate;
  Timer? _timer;
  Timer? _homeTicker;
  Timer? _taskTicker;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _permissions = PermissionStore(dataDir: widget.settings.dataDir);
    unawaited(_permissions.load());
    _approvals = ApprovalController(
      rules: _permissions,
      onPending: (request) => unawaited(ApprovalPlatform.notify(request)),
      onResolved: (id) => unawaited(ApprovalPlatform.cancel(id)),
    );
    _gate = ApprovalGate(
      settings: widget.settings,
      approvals: _approvals,
      rules: _permissions,
    );
    ApprovalPlatform.setHandler(_onApprovalTap);
    unawaited(
      ApprovalPlatform.takePending().then((id) {
        if (id != null && mounted) _onApprovalTap(id);
      }),
    );
    _home = HomeController(dataDir: widget.settings.dataDir);
    _preview = HomePreviewController();
    _previewRequest = HomePreviewRequest(
      preview: _preview,
      home: _home,
      dataDir: widget.settings.dataDir,
    )..start();
    _home.addListener(_captureHome);
    unawaited(_home.load());
    // The warm read-only workers tasks, reviews and proactive runs share. Chat
    // builds its own harness and never waits on this pool.
    _workers = WorkerPool(build: _buildWorker);
    _proactive = ProactiveController(
      settings: widget.settings,
      home: _home,
      memory: widget.memory,
      skills: widget.skills,
      workers: _workers,
      gate: _gate,
      onPost: (text) =>
          _chatKey.currentState?.post(text, source: MessageSource.proactive),
    );
    unawaited(
      _proactive.load().then((_) {
        if (mounted) unawaited(_proactive.maybeRun());
      }),
    );
    _tasks = TaskController(
      settings: widget.settings,
      memory: widget.memory,
      skills: widget.skills,
      workers: _workers,
      approvals: _approvals,
      gate: _gate,
      devtools: widget.devtools?.settings.enabled ?? false,
      devtoolsWrites: widget.devtools?.settings.allowRemoteWrites ?? false,
      onPost: (text) =>
          _chatKey.currentState?.post(text, source: MessageSource.task),
    );
    _gate.goalFor = (origin) {
      if (!origin.startsWith('task:')) return null;
      return _tasks.store.byId(origin.substring(5))?.goal;
    };
    unawaited(_tasks.load().then((_) => _tasks.pump()));
    _improvement = ImprovementController(
      settings: widget.settings,
      memory: widget.memory,
      skills: widget.skills,
      tasks: _tasks.store,
      chatDigest: () => _chatKey.currentState?.improvementDigest() ?? '',
      onPost: (text) => _chatKey.currentState?.post(
        text,
        source: MessageSource.improvement,
      ),
    );
    unawaited(
      _improvement.load().then((_) {
        if (mounted) _onResumeImprovement();
      }),
    );
    // The in-app tick is the fallback: WorkManager wakes a closed app, and the
    // store's interval and off hours decide whether either one runs.
    _timer = Timer.periodic(
      const Duration(minutes: 15),
      (_) => unawaited(_proactive.maybeRun()),
    );
    // Chat can write Home without a tab switch. Poll the file cheaply so the
    // board and the agent's preview update in the same session.
    _homeTicker = Timer.periodic(
      const Duration(seconds: 2),
      (_) => unawaited(_home.reloadIfChanged()),
    );
    // Tasks advance while the tab is open; a hidden tab waits for resume or a
    // Chat turn instead of polling in the background.
    _taskTicker = Timer.periodic(const Duration(seconds: 30), (_) {
      if (_index == 2) unawaited(_tasks.pump());
    });
  }

  Future<void> _afterTurnImprovement() async {
    await _improvement.drainCommands();
    await _improvement.maybeRun(trigger: 'chat');
  }

  /// Chat and any pending notice need a built tree before they can run.
  void _onResumeImprovement() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(_improvement.maybeRun(trigger: 'scheduled'));
      unawaited(_improvement.drainCommands());
      unawaited(_improvement.announcePending());
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    unawaited(_home.load());
    unawaited(_proactive.maybeRun());
    unawaited(_tasks.pump());
    _onResumeImprovement();
  }

  /// After the board paints, leave the agent a PNG of exactly what the user
  /// sees. Offstage Home has no painted layer; the next visible frame writes it.
  /// A pending `preview_home` request captures on its own and owns the meta
  /// file until it answers, so this one stands down.
  void _captureHome() {
    if (_previewRequest.busy) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _previewRequest.busy) return;
      unawaited(
        _preview.write(widget.settings.dataDir, revision: _home.revision),
      );
    });
  }

  /// One warm read-only worker. It keeps the fixed read-only allowlist plus
  /// complete_task/block_task, and starts a fresh session per run, so the pool
  /// can hand it to a task, a review or a proactive run without context leaks.
  Future<AgentWorker?> _buildWorker(int slot) async {
    final file = 'task-worker-$slot.current';
    // No connectors: background work never had git/gh, and a second
    // GitHubProxy would fight Chat over .gitconfig and the listener ports.
    final choice = await buildHarness(
      widget.settings,
      memory: widget.memory,
      skills: widget.skills,
      readOnly: true,
      freshSession: true,
      ephemeral: true,
      extraTools: const ['complete_task', 'block_task'],
      taskFile: file,
      origin: 'worker',
      allowWrites: true,
      allowTasks: true,
      gate: _gate,
      devtools: widget.devtools?.settings.enabled ?? false,
      devtoolsWrites: widget.devtools?.settings.allowRemoteWrites ?? false,
    );
    if (!choice.real) {
      await choice.harness.dispose();
      return null;
    }
    return WarmPiWorker(
      choice.harness,
      taskFile: '${widget.settings.dataDir.path}/workspace/.pocket/$file',
    );
  }

  @override
  void dispose() {
    ApprovalPlatform.clearHandler();
    _timer?.cancel();
    _homeTicker?.cancel();
    _taskTicker?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    _previewRequest.dispose();
    _home.removeListener(_captureHome);
    _home.dispose();
    _proactive.dispose();
    _improvement.dispose();
    _tasks.dispose();
    unawaited(_workers.dispose());
    _approvals.dispose();
    _permissions.dispose();
    unawaited(_gate.close());
    super.dispose();
  }

  /// A Home action is a visible Chat turn. Dismiss is the one exception: it
  /// clears the board and snoozes the loop without waking the model.
  Future<void> _onHomeAction(A2uiRendererAction action) async {
    if (action.name == 'dismiss_home') {
      await _home.clear();
      await _proactive.dismiss();
      return;
    }
    // An answered question leaves the board at once; the agent's next board
    // replaces the rest.
    _home.dismissAnsweredQuestion(action.sourceComponentId);
    final raw = action.context['prompt'];
    final value = action.context['value'];
    final prompt = raw is String && raw.trim().isNotEmpty
        ? raw.trim()
        : 'From Home: ${action.name}${value == null ? '' : ' ($value)'}';
    setState(() => _index = 1);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _chatKey.currentState?.ask(prompt);
    });
  }

  void _openChat() => _select(1);

  /// A notification tap opens Chat; an approval that expired while the app was
  /// away says so instead of doing nothing.
  void _onApprovalTap(String id) {
    if (!mounted) return;
    _select(1);
    if (_approvals.byId(id) == null) {
      ScaffoldMessenger.maybeOf(
        context,
      )?.showSnackBar(const SnackBar(content: Text('That approval expired.')));
    }
  }

  double _dragDx = 0;

  void _select(int index) {
    final next = index.clamp(0, 2).toInt();
    if (next == _index) return;
    setState(() => _index = next);
    // The agent may have written a new board or filed work while Chat was open.
    if (next == 0) unawaited(_home.load());
    if (next == 2) unawaited(_tasks.pump());
  }

  /// A flick, or a long drag, moves one tab. The distance check keeps a slow
  /// swipe working when the finger stops before it lifts.
  void _swipeEnd(DragEndDetails details) {
    final velocity = details.primaryVelocity ?? 0;
    final int delta;
    if (velocity.abs() > 200) {
      delta = velocity < 0 ? 1 : -1;
    } else if (_dragDx.abs() > 80) {
      delta = _dragDx < 0 ? 1 : -1;
    } else {
      delta = 0;
    }
    _dragDx = 0;
    if (delta != 0) _select(_index + delta);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      // A drawer takes focus without dropping the composer from the route's
      // focus history, so closing hands the field back and raises the keyboard
      // the user just dismissed. Drop the composer while it still owns focus,
      // and the closed drawer's history with it.
      onDrawerChanged: (open) {
        _chatKey.currentState?.unfocusComposer();
        if (!open) FocusScope.of(context).unfocus();
      },
      drawer: AppDrawer(
        settings: widget.settings,
        connectors: widget.connectors,
        memory: widget.memory,
        skills: widget.skills,
        devtools: widget.devtools,
        permissions: _permissions,
        proactive: _proactive,
        home: _home,
      ),
      body: Stack(
        children: [
          Positioned.fill(
            child: IgnorePointer(
              child: Opacity(
                opacity: 0.01,
                child: HomePreviewSurface(controller: _home, preview: _preview),
              ),
            ),
          ),
          Positioned.fill(
            child: ColoredBox(
              color: Pd.canvas,
              child: Column(
                children: [
                  Expanded(
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onHorizontalDragStart: (_) => _dragDx = 0,
                      onHorizontalDragUpdate: (details) =>
                          _dragDx += details.delta.dx,
                      onHorizontalDragEnd: _swipeEnd,
                      child: TabStack(
                        index: _index,
                        children: [
                          HomeScreen(
                            home: _home,
                            proactive: _proactive,
                            onAction: _onHomeAction,
                            onAsk: _openChat,
                          ),
                          ChatScreen(
                            key: _chatKey,
                            settings: widget.settings,
                            onBeforeSend: () async {
                              await _proactive.cancel();
                              await _improvement.cancel();
                              await BackgroundProactive.cancel();
                              await BackgroundImprovement.cancel();
                            },
                            connectors: widget.connectors,
                            memory: widget.memory,
                            skills: widget.skills,
                            devtools: widget.devtools,
                            approvals: _approvals,
                            gate: _gate,
                            dayStore: _proactive.store,
                            onTurnEnded: () {
                              unawaited(_tasks.pump());
                              unawaited(_afterTurnImprovement());
                            },
                          ),
                          TasksScreen(
                            controller: _tasks,
                            onAsk: (prompt) {
                              setState(() => _index = 1);
                              WidgetsBinding.instance.addPostFrameCallback((_) {
                                _chatKey.currentState?.ask(prompt);
                              });
                            },
                          ),
                        ],
                      ),
                    ),
                  ),
                  // Chat and Tasks carry the pill above their composer.
                  if (_index == 0) const UpdateBanner(),
                  BottomBar(index: _index, onChanged: _select),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// The three tabs, all kept alive, with a short cross-slide between them.
///
/// An IndexedStack swaps instantly; this keeps the same liveness (state
/// survives) but lets the leaving and arriving pages share the frame for
/// 280 ms, so a tab change reads as movement instead of a cut.
class TabStack extends StatefulWidget {
  const TabStack({required this.index, required this.children, super.key});

  final int index;
  final List<Widget> children;

  @override
  State<TabStack> createState() => _TabStackState();
}

class _TabStackState extends State<TabStack>
    with SingleTickerProviderStateMixin {
  late final AnimationController _slide = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 280),
    value: 1,
  );
  int _from = 0;
  int _direction = 1;

  @override
  void didUpdateWidget(TabStack old) {
    super.didUpdateWidget(old);
    if (old.index == widget.index) return;
    _from = old.index;
    _direction = widget.index > old.index ? 1 : -1;
    _slide.forward(from: 0);
  }

  @override
  void dispose() {
    _slide.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    // The arriving page paints last so it is on top of the one leaving.
    final order = [
      for (var i = 0; i < widget.children.length; i++)
        if (i != widget.index) i,
      widget.index,
    ];
    return AnimatedBuilder(
      animation: _slide,
      builder: (context, _) {
        final t = Curves.easeOutCubic.transform(_slide.value);
        return Stack(
          fit: StackFit.expand,
          children: [for (final i in order) _page(i, width, t)],
        );
      },
    );
  }

  Widget _page(int i, double width, double t) {
    final active = i == widget.index;
    final leaving = !active && i == _from && _slide.value < 1;
    final opacity = active ? t : (leaving ? 1 - t : 0.0);
    final dx = active
        ? width * 0.06 * _direction * (1 - t)
        : (leaving ? -width * 0.06 * _direction * t : 0.0);
    // Offstage and IgnorePointer do not exclude focus, so an inactive tab would
    // otherwise stay a legal target for focus restoration.
    return ExcludeFocus(
      excluding: !active,
      child: Offstage(
        offstage: !active && !leaving,
        child: IgnorePointer(
          ignoring: !active,
          child: Opacity(
            opacity: opacity.clamp(0.0, 1.0),
            child: Transform.translate(
              offset: Offset(dx, 0),
              child: widget.children[i],
            ),
          ),
        ),
      ),
    );
  }
}
