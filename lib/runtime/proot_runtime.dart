import 'dart:io';

/// The on-device runtime: PRoot, an Alpine rootfs, and Pi inside it.
///
/// Nothing here is a virtual machine and nothing needs a hypervisor. PRoot is a
/// ptrace-based path translator, which is why it runs on a stock Samsung phone
/// where an AVF guest cannot.
///
/// **Not bundled yet.** tool/fetch_runtime.sh assembles proot and the minirootfs;
/// until that has run on the device, [isReady] is false and the app says so
/// rather than pretending.
class ProotRuntime {
  ProotRuntime({required this.directory});

  /// Where the extracted runtime lives, e.g. the app's support directory.
  final Directory directory;

  static const fetchRuntimeScript = 'tool/fetch_runtime.sh';

  String get prootPath => "${directory.path}/proot";
  String get rootfsPath => "${directory.path}/rootfs";

  bool get isReady {
    final proot = File(prootPath);
    final shell = File("$rootfsPath/bin/sh");
    return proot.existsSync() && shell.existsSync();
  }

  /// The argv PRoot needs to look like a root filesystem without being one.
  /// `-0` fakes uid 0 inside; `-b` binds the device files Android apps expect;
  /// `-w` sets the working directory so Pi does not inherit ours.
  List<String> wrap(List<String> command) => [
        '-0',
        '-r',
        rootfsPath,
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
    if (!isReady) {
      throw StateError('Runtime is not installed at ${directory.path}. Run $fetchRuntimeScript first.');
    }
    return Process.start(prootPath, piArgs, workingDirectory: directory.path);
  }
}
