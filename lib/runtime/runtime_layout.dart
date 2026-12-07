import 'dart:convert';
import 'dart:io';

/// The pinned artefacts the runtime is assembled from. See runtime/README.md for
/// why the rootfs is Ubuntu and why Pi is bundled rather than downloaded.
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

  /// Reads runtime/pins.json. Throws rather than defaulting: a runtime built from
  /// an unpinned binary is the one thing this file exists to prevent.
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
      if (v is! String || v.isEmpty) throw FormatException('$from is missing $key');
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

/// Where each artefact goes, and what counts as installed.
///
/// PRoot is not one file: it needs its loader and libtalloc beside it, and Pi
/// lives inside the rootfs rather than next to it. Getting any of those wrong
/// fails at exec time with an error that says nothing useful, so readiness is
/// checked here rather than discovered on the device.
class RuntimeLayout {
  RuntimeLayout({required this.directory});

  final Directory directory;

  String get proot => '${directory.path}/proot';
  String get loader => '${directory.path}/libexec/proot/loader';
  String get libDir => '${directory.path}/lib';
  String get talloc => '$libDir/libtalloc.so.2';
  String get tmpDir => '${directory.path}/tmp';
  String get rootfs => '${directory.path}/rootfs';
  String get pi => '$rootfs/usr/local/bin/pi';
  String get rootfsShell => '$rootfs/bin/sh';

  bool get hasProot => File(proot).existsSync();
  bool get hasLoader => File(loader).existsSync();
  bool get hasTalloc => File(talloc).existsSync();
  bool get hasRootfs => File(rootfsShell).existsSync();
  bool get hasPi => File(pi).existsSync();

  bool get isReady => hasProot && hasLoader && hasTalloc && hasRootfs && hasPi;

  /// What is missing, in install order.
  List<String> get missing => [
        if (!hasProot) 'proot',
        if (!hasLoader) 'proot loader',
        if (!hasTalloc) 'libtalloc',
        if (!hasRootfs) 'rootfs',
        if (!hasPi) 'pi',
      ];
}

/// Installs the Pi binary into an extracted rootfs and makes it executable.
class PiInstaller {
  PiInstaller(this.layout);

  final RuntimeLayout layout;

  Future<void> install(File binary) async {
    if (!layout.hasRootfs) {
      throw StateError('Extract the rootfs before installing Pi: ${layout.rootfs}');
    }
    final target = Directory(layout.pi).parent;
    if (!target.existsSync()) target.createSync(recursive: true);
    await binary.copy(layout.pi);
    final chmod = await Process.run('chmod', ['755', layout.pi]);
    if (chmod.exitCode != 0) {
      throw StateError('Could not make Pi executable: ${chmod.stderr}');
    }
  }
}
