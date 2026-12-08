import 'dart:io';

import 'runtime_layout.dart';

/// The on-device runtime: PRoot, a glibc rootfs, and Pi inside it.
///
/// No virtual machine and no hypervisor. PRoot is a ptrace-based path
/// translator, which is why it runs on a stock Samsung phone where an AVF guest
/// cannot.
class ProotRuntime {
  ProotRuntime(this.layout);

  final RuntimeLayout layout;

  static const fetchRuntimeScript = 'tool/fetch_runtime.sh';

  /// PRoot cannot find its own loader or libtalloc by itself on Android: the
  /// paths baked into the termux build point at a prefix that does not exist in
  /// our app. These are not optional and their absence is not self-explanatory.
  Map<String, String> get environment => {
        'PROOT_LOADER': layout.loader,
        'LD_LIBRARY_PATH': layout.nativeLibraryDir,
        'PROOT_TMP_DIR': layout.tmpDir,
        'HOME': '/root',
        // inherited from the app, which uses Android's own PATH; the guest needs
        // its own or every command inside fails with "not found"
        'PATH': '/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin',
      };

  /// `-0` fakes uid 0 inside; `-b` binds the device files Android apps expect;
  /// `-w` sets the working directory so Pi does not inherit ours.
  List<String> wrap(List<String> command) => [
        '-0',
        '-r',
        layout.rootfs,
        '-b',
        '/dev',
        '-b',
        '/proc',
        '-b',
        '/sys',
        '-w',
        '/root',
        ...command,
      ];

  /// Pi in RPC mode with no session file: one persistent process, and no
  /// history on disk that the guest could rewrite.
  List<String> get piArgs => wrap(['/usr/local/bin/pi', '--mode', 'rpc', '--no-session']);

  Future<Process> startPi() {
    if (!layout.isReady) {
      throw StateError(
        'Runtime is incomplete at ${layout.dataDir.path}: missing ${layout.missing.join(", ")}. '
        'Run $fetchRuntimeScript and tool/bundle_runtime.sh, then reinstall the app.',
      );
    }
    Directory(layout.tmpDir).createSync(recursive: true);
    return Process.start(
      layout.proot,
      piArgs,
      workingDirectory: layout.dataDir.path,
      environment: environment,
    );
  }
}
