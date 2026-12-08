import 'package:path_provider/path_provider.dart';

import '../runtime/proot_runtime.dart';
import '../runtime/runtime_installer.dart';
import '../runtime/runtime_layout.dart';
import 'agent_harness.dart';
import 'fake_harness.dart';
import 'rpc_harness.dart';

/// Decides what Chat is talking to.
///
/// If the bundled runtime is installed, the app speaks to a real Pi inside PRoot.
/// If it is not — no jniLibs on a clean clone, an extraction that failed, a build
/// without the payload — Chat falls back to the fake harness and says so. A
/// silent fallback to a fake that looks real would be the single worst outcome
/// here, so the choice is explicit and reported.
class HarnessChoice {
  const HarnessChoice(this.harness, {required this.real, required this.reason});

  final AgentHarness harness;
  final bool real;
  final String reason;
}

Future<HarnessChoice> buildHarness() async {
  try {
    final directory = await getApplicationSupportDirectory();
    final nativeLibs = await const RuntimeChannel().nativeLibraryDir();
    final layout = RuntimeLayout(dataDir: directory, nativeLibraryDir: nativeLibs);

    if (!layout.isReady) {
      return HarnessChoice(
        FakeHarness(),
        real: false,
        reason: 'runtime incomplete: missing ${layout.missing.join(", ")}',
      );
    }

    final runtime = ProotRuntime(layout);
    return HarnessChoice(
      RpcHarness(
        executable: layout.proot,
        arguments: runtime.piArgs,
        workingDirectory: layout.dataDir.path,
        environment: runtime.environment,
      ),
      real: true,
      reason: 'pi inside PRoot at ${layout.rootfs}',
    );
  } catch (e) {
    return HarnessChoice(FakeHarness(), real: false, reason: 'runtime unavailable: $e');
  }
}

/// Downloads the bundled runtime if it is missing. Slow (146 MB of assets to copy
/// and extract), so it is never called on a path the user is waiting on.
Future<void> installRuntimeIfNeeded(void Function(String) onProgress) async {
  final directory = await getApplicationSupportDirectory();
  final nativeLibs = await const RuntimeChannel().nativeLibraryDir();
  final layout = RuntimeLayout(dataDir: directory, nativeLibraryDir: nativeLibs);
  await RuntimeInstaller(layout: layout, onProgress: onProgress).install();
}

/// Whether the bundled runtime is present right now. Used by Settings to tell the
/// truth about the Runtime row instead of always claiming it is installed.
Future<bool> runtimeInstalled() async {
  try {
    final directory = await getApplicationSupportDirectory();
    final nativeLibs = await const RuntimeChannel().nativeLibraryDir();
    return RuntimeLayout(dataDir: directory, nativeLibraryDir: nativeLibs).isReady;
  } catch (_) {
    return false;
  }
}
