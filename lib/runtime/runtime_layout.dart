import 'dart:convert';
import 'dart:io';

/// The pinned artefacts the runtime is assembled from. See runtime/README.md.
class RuntimePins {
  RuntimePins({
    required this.piVersion,
    required this.piUrl,
    required this.piSha256,
    required this.rootfsUrl,
    required this.rootfsSha256,
  });

  final String piVersion;
  final String piUrl;
  final String piSha256;
  final String rootfsUrl;
  final String rootfsSha256;

  factory RuntimePins.fromJsonString(String source) {
    final decoded = jsonDecode(source);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('pins.json is not an object');
    }
    final pi = decoded['pi'];
    final rootfs = decoded['rootfs'];
    if (pi is! Map || rootfs is! Map) {
      throw const FormatException('pins.json is missing pi or rootfs');
    }
    String need(Map m, String key, String from) {
      final v = m[key];
      if (v is! String || v.isEmpty) {
        throw FormatException('$from is missing $key');
      }
      return v;
    }

    return RuntimePins(
      piVersion: need(pi, 'version', 'pi'),
      piUrl: need(pi, 'url', 'pi'),
      piSha256: need(pi, 'sha256', 'pi'),
      rootfsUrl: need(rootfs, 'url', 'rootfs'),
      rootfsSha256: need(rootfs, 'sha256', 'rootfs'),
    );
  }
}

/// Where each artefact lives, and what counts as installed.
///
/// Android splits this in two and the split is not negotiable: programs may only
/// be executed from `nativeLibraryDir` (so proot and its loaders ship as
/// `libproot*.so`), while the rootfs and Pi are copied into app storage on first
/// run. Pi inside the rootfs is executed by PRoot's loader, not by execve.
class RuntimeLayout {
  RuntimeLayout({required this.dataDir, required this.nativeLibraryDir});

  /// Writable storage: the extracted rootfs, PRoot's temp dir.
  final Directory dataDir;

  /// Where Android lets an app execute from; read from the platform on device.
  final String nativeLibraryDir;

  String get proot => '$nativeLibraryDir/libproot.so';
  String get loader => '$nativeLibraryDir/libproot-loader.so';
  String get talloc => '$nativeLibraryDir/libtalloc.so';
  String get shmem => '$nativeLibraryDir/libandroid-shmem.so';

  /// The host-side adb client shipped for Developer Tools. It is optional: a
  /// build without the payload simply has no developer bridge.
  String get adb => '$nativeLibraryDir/libadb.so';

  String get tmpDir => '${dataDir.path}/tmp';
  String get rootfs => '${dataDir.path}/rootfs';

  /// Persistent agent workspace, outside the disposable rootfs. Bind-mounted
  /// into the guest at /workspace so updates and runtime reinstalls keep files.
  String get workspace => '${dataDir.path}/workspace';
  String get sessions => '$workspace/.pi/sessions';

  /// The guest mount point the workspace bind covers.
  String get guestWorkspace => '$rootfs/workspace';
  String get pi => '$rootfs/usr/local/bin/pi';
  String get rootfsShell => '$rootfs/bin/sh';

  /// Dictation is an optional extra inside the same rootfs. An install that
  /// predates it keeps chatting; only dictation says it is not there.
  String get whisper => '$rootfs/usr/local/bin/whisper-cli';
  String get whisperModel =>
      '$rootfs/usr/local/lib/whisper/ggml-base.en-q5_1.bin';
  String get resolvConf => '$rootfs/etc/resolv.conf';

  bool get hasProot => File(proot).existsSync();
  bool get hasLoader => File(loader).existsSync();
  bool get hasTalloc => File(talloc).existsSync();

  /// proot's DT_NEEDED lists libandroid-shmem.so. Without it the linker stops
  /// before proot runs, so a missing copy is a missing runtime, not a warning.
  bool get hasShmem => File(shmem).existsSync();

  bool get hasAdb => File(adb).existsSync();
  bool get hasRootfs => File(rootfsShell).existsSync();
  bool get hasPi => File(pi).existsSync();
  bool get hasWhisper =>
      File(whisper).existsSync() && File(whisperModel).existsSync();

  bool get isReady =>
      hasProot && hasLoader && hasTalloc && hasShmem && hasRootfs && hasPi;

  List<String> get missing => [
    if (!hasProot) 'proot',
    if (!hasLoader) 'proot loader',
    if (!hasTalloc) 'libtalloc',
    if (!hasShmem) 'libandroid-shmem',
    if (!hasRootfs) 'rootfs',
    if (!hasPi) 'pi',
  ];
}
