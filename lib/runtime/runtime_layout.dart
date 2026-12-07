import 'dart:convert';
import 'dart:io';

/// The pinned artefacts the runtime is assembled from, and the layout the app
/// expects. See runtime/README.md for why the rootfs is Ubuntu and why Pi is
/// bundled rather than downloaded.
class RuntimePins {
  RuntimePins({required this.piVersion, required this.piUrl, required this.piSha256, required this.rootfsUrl, required this.rootfsSha256});

  final String piVersion;
  final String piUrl;
  final String piSha256;
  final String rootfsUrl;
  final String rootfsSha256;

  /// Reads runtime/pins.json. Throws rather than falling back to a default: a
  /// runtime built from an unpinned binary is the one thing this file exists to
  /// prevent.
  factory RuntimePins.fromJsonString(String source) {
    final decoded = jsonDecode(source);
    if (decoded is! Map<String, dynamic>) throw const FormatException('pins.json is not an object');
    final pi = decoded['pi'];
    final rootfs = decoded['rootfs'];
    if (pi is! Map || rootfs is! Map) throw const FormatException('pins.json is missing pi or rootfs');
    String need(Map m, String key, String from) {
      final v = m[key];
      if (v is! String || v.isEmpty) throw FormatException("$from is missing $key");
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

/// Where each artefact goes. Kept apart from [RuntimePins] so the layout can be
/// tested without any binary existing.
class RuntimeLayout {
  RuntimeLayout({required this.directory});

  final Directory directory;

  String get proot => "${directory.path}/proot";
  String get rootfs => "${directory.path}/rootfs";
  String get pi => "$rootfs/usr/local/bin/pi";
  String get rootfsShell => "$rootfs/bin/sh";

  bool get hasProot => File(proot).existsSync();
  bool get hasRootfs => File(rootfsShell).existsSync();
  bool get hasPi => File(pi).existsSync();

  bool get isReady => hasProot && hasRootfs && hasPi;

  /// What is missing, in the order it would be installed.
  List<String> get missing => [
        if (!hasProot) 'proot',
        if (!hasRootfs) 'rootfs',
        if (!hasPi) 'pi',
      ];
}

/// Installs the Pi binary into an already-extracted rootfs and makes it
/// executable. Separate from fetching so the fetch script's work is verifiable:
/// this is the step that decides whether `pi --mode rpc` can start at all.
class PiInstaller {
  PiInstaller(this.layout);

  final RuntimeLayout layout;

  Future<void> install(File binary) async {
    if (!layout.hasRootfs) {
      throw StateError("Extract the rootfs before installing Pi: ${layout.rootfs}");
    }
    final target = Directory(layout.pi).parent;
    if (!target.existsSync()) target.createSync(recursive: true);
    await binary.copy(layout.pi);
    final chmod = await Process.run('chmod', ['755', layout.pi]);
    if (chmod.exitCode != 0) {
      throw StateError("Could not make Pi executable: ${chmod.stderr}");
    }
  }
}
