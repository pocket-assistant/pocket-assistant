import 'package:path_provider/path_provider.dart';

import '../runtime/proot_runtime.dart';
import '../runtime/runtime_installer.dart';
import '../runtime/runtime_layout.dart';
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

class HarnessChoice {
  const HarnessChoice(this.harness, {required this.real, required this.reason});

  final AgentHarness harness;
  final bool real;
  final String reason;
}

/// Pi's argv for one session. Tools are off on purpose: nothing is hooked up yet,
/// and a model that can run bash inside a fresh rootfs is a decision, not a default.
List<String> buildPiArgs(AppSettings settings) {
  final args = <String>[
    '--mode', 'rpc',
    '--no-session',
    '--no-tools',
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
Future<HarnessChoice> buildHarness(AppSettings settings) async {
  if (settings.model.isEmpty) {
    return HarnessChoice(FakeHarness(), real: false, reason: 'no model chosen yet');
  }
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

    final runtime = ProotRuntime(layout);
    final environment = Map<String, String>.from(runtime.environment);
    final key = await settings.readKey();
    final envName = _keyEnvironment[settings.providerId];
    if (key != null && key.isNotEmpty && envName != null) environment[envName] = key;

    return HarnessChoice(
      RpcHarness(
        executable: layout.proot,
        arguments: runtime.wrap(['/usr/local/bin/pi', ...buildPiArgs(settings)]),
        workingDirectory: layout.dataDir.path,
        environment: environment,
      ),
      real: true,
      reason: 'pi · \${settings.providerId} · \${settings.model}',
    );
  } catch (e) {
    return HarnessChoice(FakeHarness(), real: false, reason: 'runtime unavailable: \$e');
  }
}

Future<void> installRuntimeIfNeeded(void Function(String) onProgress) async {
  final directory = await getApplicationSupportDirectory();
  final nativeLibs = await const RuntimeChannel().nativeLibraryDir();
  final layout = RuntimeLayout(dataDir: directory, nativeLibraryDir: nativeLibs);
  await RuntimeInstaller(layout: layout, onProgress: onProgress).install();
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
