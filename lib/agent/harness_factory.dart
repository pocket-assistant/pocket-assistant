import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../memory/memory_store.dart';
import '../runtime/credential_proxy.dart';
import '../connectors/agent_mcp.dart';
import '../connectors/github_access.dart';
import '../connectors/github_proxy.dart';
import '../runtime/pi_config.dart';
import '../runtime/pi_context.dart';
import '../skills/skill_store.dart';
import '../runtime/proot_runtime.dart';
import '../runtime/runtime_installer.dart';
import '../runtime/runtime_layout.dart';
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

/// Pi's argv for one session. The built-in tools run inside the PRoot rootfs,
/// and codemode lets the model call them from JavaScript. Pi does not ask before
/// a tool call, so the rootfs is the boundary.
List<String> buildPiArgs(
  AppSettings settings, {
  bool memoryTool = false,
  String sessionId = 'pocket',
}) {
  final args = <String>[
    '--mode', 'rpc',
    '--session-dir', '/workspace/.pi/sessions',
    '--session-id', sessionId,
    // --tools is an allowlist. An extension tool that is not named here is
    // registered but disabled, so remember only appears when memory is on.
    '--tools',
    'read,bash,edit,write,grep,find,ls,codemode,render_home,read_day${memoryTool ? ',remember,recall' : ''}',
    '--provider', settings.providerId,
  ];
  if (settings.model.isNotEmpty) args.addAll(['--model', settings.model]);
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
  String sessionId = 'pocket',
  bool restoreProviderConfig = false,
}) async {
  // Credentials come before the runtime: launching Pi without a key only turns
  // a Settings omission into a process that fails later, less clearly.
  final envName = _keyEnvironment[settings.providerId];
  if (!settings.hasKey || envName == null) {
    return const HarnessChoice(MissingKeyHarness(), real: false, reason: missingKeyMessage);
  }

  if (settings.model.isEmpty) {
    return HarnessChoice(FakeHarness(), real: false, reason: 'no model chosen yet');
  }

  CredentialProxy? proxy;
  try {
    final directory = await getApplicationSupportDirectory();
    final nativeLibs = await const RuntimeChannel().nativeLibraryDir();
    final layout = RuntimeLayout(dataDir: directory, nativeLibraryDir: nativeLibs);

    if (!layout.isReady) {
      return HarnessChoice(
        FakeHarness(),
        real: false,
        reason: 'runtime not installed — Settings › About › Runtime',
      );
    }

    // The Home extension is written even when memory or skills are absent.
    PiContextWriter(layout).write(memory: memory, skills: skills);

    // The git/gh proxy must be listening before Pi starts: the generated
    // .gitconfig and GH_HOST point at its ports.
    GitHubProxy? git;
    if (connectors != null && connectors.gitAccess && GitHubAccess.installed(layout)) {
      git = await GitHubProxy.forConnectors(connectors, layout);
      if (git == null) GitHubProxy.clear(layout);
    } else {
      GitHubProxy.clear(layout);
    }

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
    final previousModels = config.modelsSource();
    var routed = false;
    if (upstream != null && envName != null && key != null && key.isNotEmpty) {
      proxy = CredentialProxy(
        upstreamBaseUrl: Uri.parse(upstream),
        apiKey: key,
      );
      await proxy.start();
      config.routeProviderTo(settings.providerId, proxy.baseUrl);
      routed = true;
    }
    if (key != null) {
      environment.addAll(providerEnvironment(
        providerId: settings.providerId,
        key: key,
        proxied: proxy != null,
        placeholder: proxy?.placeholder ?? '',
      ));
    }
    if (git != null) environment.addAll(git.environment);

    final harness = RpcHarness(
      executable: layout.proot,
      arguments: runtime.wrap([
        '/usr/local/bin/pi',
        ...buildPiArgs(
          settings,
          memoryTool: memory?.rememberAcrossChats ?? false,
          sessionId: sessionId,
        ),
      ]),
      workingDirectory: layout.dataDir.path,
      environment: environment,
    );

    AgentHarness managed = harness;
    void Function()? restoreProvider;
    final startedProxy = proxy;
    if (routed && restoreProviderConfig && startedProxy != null) {
      // A proactive harness is short-lived. Put Chat's route back when it ends,
      // unless Chat has already rebuilt and claimed the provider itself.
      restoreProvider = () => config.restoreModelsIfProvider(
            settings.providerId,
            startedProxy.baseUrl,
            previousModels,
          );
    }
    if (proxy != null) {
      managed = _ProxiedHarness(managed, proxy, onDispose: restoreProvider);
    }
    if (git != null) managed = _GitHubHarness(managed, git);

    return HarnessChoice(
      managed,
      real: true,
      reason: 'pi · ${settings.providerId} · ${settings.model}'
          '${proxy == null ? "" : " · key held by the app"}'
          '${git == null ? "" : " · git via app proxy"}',
    );
  } catch (e) {
    // A failure after start() would otherwise leave the key-serving endpoint
    // running until the app dies.
    await proxy?.stop();
    return HarnessChoice(FakeHarness(), real: false, reason: 'runtime unavailable: $e');
  }
}

/// Keeps the git/gh proxy alive for exactly as long as the harness that needs it.
class _GitHubHarness implements AgentHarness {
  _GitHubHarness(this._inner, this._proxy);

  final AgentHarness _inner;
  final GitHubProxy _proxy;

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

/// Keeps the proxy alive for exactly as long as the harness that needs it.
class _ProxiedHarness implements AgentHarness {
  _ProxiedHarness(this._inner, this._proxy, {this.onDispose});

  final AgentHarness _inner;
  final CredentialProxy _proxy;
  final void Function()? onDispose;

  @override
  Stream<AgentEvent> send(String text) => _inner.send(text);

  @override
  Future<void> restart() => _inner.restart();

  @override
  Future<void> dispose() async {
    await _inner.dispose();
    await _proxy.stop();
    onDispose?.call();
  }
}

Future<void> installRuntimeIfNeeded(void Function(String) onProgress) async {
  final directory = await getApplicationSupportDirectory();
  final nativeLibs = await const RuntimeChannel().nativeLibraryDir();
  final layout = RuntimeLayout(dataDir: directory, nativeLibraryDir: nativeLibs);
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
    return RuntimeLayout(dataDir: directory, nativeLibraryDir: nativeLibs).isReady;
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
    final layout = RuntimeLayout(dataDir: directory, nativeLibraryDir: nativeLibs);
    return AgentMcp(settings: connectors, layout: layout);
  } catch (e) {
    debugPrint('agent mcp: unavailable: $e');
    return null;
  }
}
