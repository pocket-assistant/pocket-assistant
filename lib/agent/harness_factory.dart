import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../app_version.dart';
import '../audit/call_audit.dart';
import '../memory/memory_store.dart';
import '../perf/perf_log.dart';
import '../runtime/credential_proxy.dart';
import '../connectors/agent_mcp.dart';
import '../connectors/github_access.dart';
import '../connectors/github_proxy.dart';
import '../runtime/pi_config.dart';
import '../runtime/pi_context.dart';
import '../runtime/provider_proxy.dart';
import '../skills/skill_store.dart';
import '../runtime/proot_runtime.dart';
import '../runtime/runtime_installer.dart';
import '../runtime/runtime_layout.dart';
import '../update/release_history.dart';
import '../connectors/connector_settings.dart';
import '../settings/app_settings.dart';
import 'agent_harness.dart';
import 'fake_harness.dart';
import 'rpc_harness.dart';

/// The environment variable each provider expects its key in. Pi reads these
/// itself, which is why the key goes through the environment and not argv: argv
/// is world-readable inside the guest.
const _keyEnvironment = <String, String>{
  'opencode-go': 'OPENCODE_API_KEY',
  'opencode': 'OPENCODE_API_KEY',
  'anthropic': 'ANTHROPIC_API_KEY',
  'openai': 'OPENAI_API_KEY',
  'google': 'GEMINI_API_KEY',
  'openrouter': 'OPENROUTER_API_KEY',
  'radius': 'RADIUS_API_KEY',
};

/// The one sentence Chat shows when Pi is never started because there is no key.
const missingKeyMessage = 'Add an API key in Settings';

/// The environment Pi needs for one provider. Providers with a base URL go through
/// the loopback proxy and get its placeholder; providers Pi talks to directly need
/// the real key in the environment, because there is no proxy for them.
Map<String, String> providerEnvironment({
  required String providerId,
  required String key,
  required bool proxied,
  String placeholder = '',
}) {
  final envName = _keyEnvironment[providerId];
  if (envName == null || key.isEmpty) return const {};
  return {envName: proxied ? placeholder : key};
}

class HarnessChoice {
  const HarnessChoice(this.harness, {required this.real, required this.reason});

  final AgentHarness harness;
  final bool real;
  final String reason;
}

/// Fails a turn before Pi is launched. A missing key is a Settings problem, and
/// saying so is more useful than a runtime that exits on its first request.
class MissingKeyHarness implements AgentHarness {
  const MissingKeyHarness([this.message = missingKeyMessage]);

  final String message;

  @override
  Stream<AgentEvent> send(String text) async* {
    yield AgentFailed(message);
  }

  @override
  Future<void> restart() async {}

  @override
  Future<void> dispose() async {}
}

/// The tools a read-only run may use. A task's planned list is filtered against
/// this set, so a subagent cannot be widened into bash or edits by asking.
const readOnlyToolNames = {
  'read',
  'grep',
  'find',
  'ls',
  'codemode',
  'render_home',
  'read_day',
  'preview_home',
  'read_docs',
  'read_changelog',
  'post_to_chat',
};

/// Pi's argv for one session. The built-in tools run inside the PRoot rootfs,
/// and codemode lets the model call them from JavaScript. Pi does not ask before
/// a tool call, so the rootfs is the boundary.
List<String> buildPiArgs(
  AppSettings settings, {
  bool memoryTool = false,
  bool devtools = false,
  bool readOnly = false,
  String sessionId = 'pocket',
  List<String> extraTools = const [],
  List<String>? onlyTools,
  String? model,
  bool ephemeral = false,
}) {
  final deviceTools = devtools
      ? ',device_info,device_logcat,device_dumpsys,device_screenshot,device_packages,device_activity,perf_deep'
      : '';
  // Read-only runs get no shell, no edits and no file writes. Home, the day
  // snapshot and an explicit chat post are its only outputs, and it cannot
  // touch the device tools.
  //
  // A task names the tools it needs; only names in readOnlyToolNames survive,
  // so a main agent cannot widen a subagent into bash or edits by asking.
  final requested = onlyTools
      ?.where((name) => readOnlyToolNames.contains(name))
      .toList(growable: false);
  final base = readOnly
      ? (requested == null || requested.isEmpty
            ? readOnlyToolNames.toList(growable: false)
            : requested)
      : const [
          'read',
          'bash',
          'edit',
          'write',
          'grep',
          'find',
          'ls',
          'codemode',
          'render_home',
          'read_day',
          'preview_home',
          'read_docs',
          'read_changelog',
          'create_task',
          'start_task',
          'check_tasks',
          'clear_tasks',
          'delete_task',
          'cancel_task',
          'retask',
          'report_bug',
          'resolve_improvement',
        ];
  // Perf timings only exist while Developer Tools is on, so the report tool is
  // not in the allowlist of a normal run.
  final tools = [...base, if (devtools) 'perf_report'].join(',');
  // A task subagent adds only the two tools it needs to report back.
  final extra = extraTools.isEmpty ? '' : ',${extraTools.join(',')}';
  final args = <String>[
    '--mode', 'rpc',
    // A warm worker switches sessions with new_session per run; persisting
    // dozens of throwaway session files would only fill the workspace.
    if (ephemeral)
      '--no-session'
    else ...[
      '--session-dir',
      '/workspace/.pi/sessions',
      '--session-id',
      sessionId,
    ],
    // --tools is an allowlist. An extension tool that is not named here is
    // registered but disabled, so remember only appears when memory is on.
    '--tools',
    '$tools${memoryTool ? ',remember,recall' : ''}${readOnly ? '' : deviceTools}$extra',
    '--provider', settings.providerId,
  ];
  final chosenModel = model ?? settings.model;
  if (chosenModel.isNotEmpty) args.addAll(['--model', chosenModel]);
  return args;
}

/// Decides what Chat is talking to.
///
/// If the runtime is installed and a model is chosen, this speaks to a real Pi
/// inside the rootfs. Otherwise it says exactly why not — a silent fallback to a
/// fake that looks real is the worst outcome available here.
Future<HarnessChoice> buildHarness(
  AppSettings settings, {
  MemoryStore? memory,
  SkillStore? skills,
  ConnectorSettings? connectors,
  bool devtools = false,
  bool readOnly = false,
  String sessionId = 'pocket',
  List<String> extraTools = const [],
  List<String>? onlyTools,
  String? model,
  String origin = 'chat',
  bool freshSession = false,
  bool ephemeral = false,
  String? taskFile,
}) async {
  // Credentials come before the runtime: launching Pi without a key only turns
  // a Settings omission into a process that fails later, less clearly.
  final envName = _keyEnvironment[settings.providerId];
  if (!settings.hasKey || envName == null) {
    return const HarnessChoice(
      MissingKeyHarness(),
      real: false,
      reason: missingKeyMessage,
    );
  }

  final chosenModel = model ?? settings.model;
  if (chosenModel.isEmpty) {
    return HarnessChoice(
      FakeHarness(),
      real: false,
      reason: 'no model chosen yet',
    );
  }

  CredentialProxy? proxy;
  try {
    final directory = await getApplicationSupportDirectory();
    final nativeLibs = await const RuntimeChannel().nativeLibraryDir();
    final layout = RuntimeLayout(
      dataDir: directory,
      nativeLibraryDir: nativeLibs,
    );
    // The guest reads these rows as .pocket/perf.jsonl; attach before the slow
    // parts so a build that fails still leaves its timings.
    PerfLog.attach(Directory(layout.workspace));
    final clock = Stopwatch()..start();
    final buildClock = Stopwatch()..start();

    if (!layout.isReady) {
      return HarnessChoice(
        FakeHarness(),
        real: false,
        reason: 'runtime not installed — Settings › About › Runtime',
      );
    }

    // The Home extension is written even when memory or skills are absent.
    PiContextWriter(layout)
        .write(memory: memory, skills: skills, devtools: devtools);
    PerfLog.span('build', 'context', ms: clock.elapsedMilliseconds);
    clock.reset();
    // The guest gets the same handbook that is hosted on GitHub Pages; the
    // read_docs tool reads it without depending on guest DNS.
    try {
      final docs = await rootBundle.loadString('assets/agent_docs.md');
      final docsFile = File('${layout.workspace}/.pocket/docs.md');
      await docsFile.parent.create(recursive: true);
      await docsFile.writeAsString(docs);
    } catch (e) {
      debugPrint('docs: could not copy handbook: $e');
    }
    PerfLog.span('build', 'docs', ms: clock.elapsedMilliseconds);
    clock.reset();
    // The agent answers "what changed" from the cached release history. A
    // timeout or an empty cache leaves the stub, never a blocked turn.
    try {
      await ensureChangelog(layout.dataDir, installedVersion: appVersion);
    } catch (e) {
      debugPrint('changelog: could not write history: $e');
    }
    PerfLog.span('build', 'changelog', ms: clock.elapsedMilliseconds);
    clock.reset();

    // The git/gh proxy must be listening before Pi starts: the generated
    // .gitconfig and GH_HOST point at its ports.
    GitHubProxy? git;
    if (connectors != null &&
        connectors.gitAccess &&
        GitHubAccess.installed(layout)) {
      git = await GitHubProxy.forConnectors(connectors, layout);
      if (git == null) GitHubProxy.clear(layout);
    } else {
      GitHubProxy.clear(layout);
    }
    PerfLog.span('build', 'git', ms: clock.elapsedMilliseconds);
    clock.reset();

    final runtime = ProotRuntime(layout);
    final key = await settings.readKey();
    final upstream = settings.provider.baseUrl;
    final envName = _keyEnvironment[settings.providerId];

    // The key stays here, in the app. Pi is pointed at a loopback proxy and given
    // a placeholder, so the guest never holds a usable credential — PRoot leaves
    // the guest on the phone's network stack, which makes 127.0.0.1 reachable.
    final config = PiConfig(layout);
    // Every tool is reached through a codemode script. Written before launch so a
    // reinstall of the rootfs cannot silently fall back to declared tools.
    config.ensureCodemodeOnly();

    final environment = Map<String, String>.from(runtime.environment);
    if (upstream != null && envName != null && key != null && key.isNotEmpty) {
      // One proxy for Chat and the proactive run. A second one would rewrite
      // the global models.json route and leave the first harness on a dead port.
      proxy = await ProviderProxy.acquire(
        providerId: settings.providerId,
        upstream: Uri.parse(upstream),
        key: key,
        config: config,
      );
    }
    PerfLog.span('build', 'proxy', ms: clock.elapsedMilliseconds);
    clock.reset();
    if (key != null) {
      environment.addAll(
        providerEnvironment(
          providerId: settings.providerId,
          key: key,
          proxied: proxy != null,
          placeholder: proxy?.placeholder ?? '',
        ),
      );
    }
    if (git != null) environment.addAll(git.environment);
    // The tasks extension reads this instead of one shared task-current file:
    // two warm workers must never complete each other's tasks.
    if (taskFile != null) {
      environment['POCKET_TASK_FILE'] = '/workspace/.pocket/$taskFile';
    }

    final harness = RpcHarness(
      executable: layout.proot,
      arguments: runtime.wrap([
        '/usr/local/bin/pi',
        ...buildPiArgs(
          settings,
          memoryTool: memory?.rememberAcrossChats ?? false,
          devtools: devtools,
          readOnly: readOnly,
          sessionId: sessionId,
          extraTools: extraTools,
          onlyTools: onlyTools,
          model: chosenModel,
          ephemeral: ephemeral,
        ),
      ]),
      workingDirectory: layout.dataDir.path,
      environment: environment,
      audit: CallAudit(directory: Directory('${layout.workspace}/.pocket')),
      sessionId: sessionId,
      origin: origin,
      freshSession: freshSession,
    );

    AgentHarness managed = harness;
    if (git != null) managed = _GitHubHarness(managed, git);

    PerfLog.span('build', 'total', ms: buildClock.elapsedMilliseconds);
    return HarnessChoice(
      managed,
      real: true,
      reason:
          'pi · ${settings.providerId} · $chosenModel'
          '${proxy == null ? "" : " · key held by the app"}'
          '${git == null ? "" : " · git via app proxy"}',
    );
  } catch (e) {
    // The shared proxy belongs to the app, not this harness; leave it alive.
    return HarnessChoice(
      FakeHarness(),
      real: false,
      reason: 'runtime unavailable: $e',
    );
  }
}

/// Keeps the git/gh proxy alive for exactly as long as the harness that needs it.
class _GitHubHarness implements AgentHarness, RunOrigin {
  _GitHubHarness(this._inner, this._proxy);

  final AgentHarness _inner;
  final GitHubProxy _proxy;

  @override
  set origin(String value) {
    final inner = _inner;
    if (inner is RunOrigin) (inner as RunOrigin).origin = value;
  }

  @override
  Stream<AgentEvent> send(String text) => _inner.send(text);

  @override
  Future<void> restart() => _inner.restart();

  @override
  Future<void> dispose() async {
    await _inner.dispose();
    await _proxy.stop();
  }
}

Future<void> installRuntimeIfNeeded(void Function(String) onProgress) async {
  final directory = await getApplicationSupportDirectory();
  final nativeLibs = await const RuntimeChannel().nativeLibraryDir();
  final layout = RuntimeLayout(
    dataDir: directory,
    nativeLibraryDir: nativeLibs,
  );
  await RuntimeInstaller(layout: layout, onProgress: onProgress).install();
}

/// The layout the screens need when they act outside a harness build.
Future<RuntimeLayout> currentRuntimeLayout() async {
  final directory = await getApplicationSupportDirectory();
  final nativeLibs = await const RuntimeChannel().nativeLibraryDir();
  return RuntimeLayout(dataDir: directory, nativeLibraryDir: nativeLibs);
}

Future<bool> runtimeInstalled() async {
  try {
    final directory = await getApplicationSupportDirectory();
    final nativeLibs = await const RuntimeChannel().nativeLibraryDir();
    return RuntimeLayout(
      dataDir: directory,
      nativeLibraryDir: nativeLibs,
    ).isReady;
  } catch (_) {
    return false;
  }
}

/// True when an installed runtime is older than the payload this build ships a
/// manifest for, so Settings can offer to install it again.
Future<bool> runtimeUpdateAvailable() async {
  try {
    final directory = await getApplicationSupportDirectory();
    final nativeLibs = await const RuntimeChannel().nativeLibraryDir();
    return await RuntimeInstaller(
      layout: RuntimeLayout(dataDir: directory, nativeLibraryDir: nativeLibs),
    ).needsUpdate();
  } catch (_) {
    return false;
  }
}

/// The MCP writer for this session, or null when there is no Nango key. Chat owns
/// it so it can re-mint before a turn: Pi reads mcp.json once per process, so a
/// refreshed file only reaches the model after the process restarts.
Future<AgentMcp?> buildMcp(ConnectorSettings connectors) async {
  if (!connectors.hasKey) return null;
  try {
    final directory = await getApplicationSupportDirectory();
    final nativeLibs = await const RuntimeChannel().nativeLibraryDir();
    final layout = RuntimeLayout(
      dataDir: directory,
      nativeLibraryDir: nativeLibs,
    );
    return AgentMcp(settings: connectors, layout: layout);
  } catch (e) {
    debugPrint('agent mcp: unavailable: $e');
    return null;
  }
}
