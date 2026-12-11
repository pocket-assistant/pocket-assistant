import 'dart:convert';
import 'dart:io';

import 'runtime_layout.dart';

/// Pi's configuration inside the guest.
///
/// Written on every launch rather than baked into the rootfs image: the image is a
/// downloaded artefact with a pinned checksum, and a setting that lives in it can
/// only be changed by shipping a new one.
class PiConfig {
  PiConfig(this.layout);

  final RuntimeLayout layout;

  Directory get _agentDir => Directory('${layout.rootfs}/root/.pi/agent');
  File get settingsFile => File('${_agentDir.path}/settings.json');
  File get modelsFile => File('${_agentDir.path}/models.json');

  /// `codemode.mode = only`: every tool is reached through a codemode script, so
  /// `tools.bash(...)` and friends are the only surface the model has. That is the
  /// point — one place where a call can be seen, and one place where the approval
  /// gate will have to sit.
  /// Pi reads `<agent-dir>/settings.json` and `<agent-dir>/models.json`, where the
  /// agent dir is `~/.pi/agent`. Writing them at `~/.pi` (which an earlier build
  /// did) is silent: Pi ignores both files, keeps its default base URL, and the
  /// placeholder key reaches the provider as a real one — a 401 that looks like a
  /// bad credential rather than a misplaced file.
  void ensureCodemodeOnly() {
    _removeStaleFiles();
    _agentDir.createSync(recursive: true);
    final existing = _read(settingsFile);
    existing['codemode'] = {
      ...(existing['codemode'] is Map ? Map<String, Object?>.from(existing['codemode'] as Map) : <String, Object?>{}),
      'mode': 'only',
    };
    settingsFile.writeAsStringSync(const JsonEncoder.withIndent('  ').convert(existing));
  }

  /// The raw models file before a short-lived harness rewrites the route.
  String? modelsSource() {
    try {
      return modelsFile.existsSync() ? modelsFile.readAsStringSync() : null;
    } catch (_) {
      return null;
    }
  }

  /// The base URL currently written for one provider, if any.
  String? providerBaseUrl(String providerId) {
    final providers = _read(modelsFile)['providers'];
    if (providers is! Map) return null;
    final entry = providers[providerId];
    if (entry is! Map) return null;
    final base = entry['baseUrl'];
    return base is String ? base : null;
  }

  void restoreModelsSource(String? source) {
    try {
      if (source == null) {
        if (modelsFile.existsSync()) modelsFile.deleteSync();
      } else {
        modelsFile.writeAsStringSync(source);
      }
    } catch (_) {
      // A failed restore leaves the next launch to write a fresh route.
    }
  }

  /// Restores only if no newer harness has claimed the provider in the
  /// meantime. A proactive run must not overwrite Chat's route after Chat has
  /// rebuilt.
  bool restoreModelsIfProvider(String providerId, String expected, String? source) {
    if (providerBaseUrl(providerId) != expected) return false;
    restoreModelsSource(source);
    return true;
  }

  /// Points one provider at a base URL (the loopback credential proxy).
  void routeProviderTo(String providerId, String baseUrl) {
    _agentDir.createSync(recursive: true);
    final existing = _read(modelsFile);
    final providers = existing['providers'] is Map
        ? Map<String, Object?>.from(existing['providers'] as Map)
        : <String, Object?>{};
    providers[providerId] = {
      ...(providers[providerId] is Map ? Map<String, Object?>.from(providers[providerId] as Map) : <String, Object?>{}),
      'baseUrl': baseUrl,
    };
    existing['providers'] = providers;
    modelsFile.writeAsStringSync(const JsonEncoder.withIndent('  ').convert(existing));
  }


  /// Files written by the earlier, wrong layout. Harmless to Pi, confusing to a
  /// human reading the rootfs and wondering which copy is live.
  void _removeStaleFiles() {
    for (final name in ['settings.json', 'models.json']) {
      final stale = File('${layout.rootfs}/root/.pi/$name');
      if (stale.existsSync()) stale.deleteSync();
    }
  }

  Map<String, Object?> _read(File file) {
    if (!file.existsSync()) return <String, Object?>{};
    try {
      final decoded = jsonDecode(file.readAsStringSync());
      if (decoded is Map<String, Object?>) return Map<String, Object?>.from(decoded);
    } on FormatException {
      // A corrupt config is ours to rewrite, not the user's to debug.
    }
    return <String, Object?>{};
  }
}
