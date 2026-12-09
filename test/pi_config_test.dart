import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pocketassistant/runtime/pi_config.dart';
import 'package:pocketassistant/runtime/runtime_layout.dart';

void main() {
  late Directory data;
  late PiConfig config;

  setUp(() async {
    data = await Directory.systemTemp.createTemp('pi-config');
    Directory('${data.path}/rootfs').createSync(recursive: true);
    config = PiConfig(RuntimeLayout(dataDir: data, nativeLibraryDir: '/libs'));
  });
  tearDown(() => data.deleteSync(recursive: true));

  test('codemode is set to only', () {
    config.ensureCodemodeOnly();
    final written = jsonDecode(config.settingsFile.readAsStringSync()) as Map;
    expect((written['codemode'] as Map)['mode'], 'only');
  });

  test('existing settings are preserved', () {
    config.settingsFile.parent.createSync(recursive: true);
    config.settingsFile.writeAsStringSync(
      jsonEncode({'notices': {'cacheMisses': true}, 'codemode': {'inlineBudget': 1200}}),
    );
    config.ensureCodemodeOnly();
    final written = jsonDecode(config.settingsFile.readAsStringSync()) as Map;
    expect((written['notices'] as Map)['cacheMisses'], true);
    expect((written['codemode'] as Map)['inlineBudget'], 1200);
    expect((written['codemode'] as Map)['mode'], 'only');
  });

  test('a provider is routed at the proxy without losing other providers', () {
    config.modelsFile.parent.createSync(recursive: true);
    config.modelsFile.writeAsStringSync(
      jsonEncode({'providers': {'anthropic': {'baseUrl': 'https://x/v1'}}}),
    );
    config.routeProviderTo('opencode-go', 'http://127.0.0.1:9/v1');
    final written = jsonDecode(config.modelsFile.readAsStringSync()) as Map;
    final providers = written['providers'] as Map;
    expect((providers['opencode-go'] as Map)['baseUrl'], 'http://127.0.0.1:9/v1');
    expect((providers['anthropic'] as Map)['baseUrl'], 'https://x/v1');
  });

  test('a corrupt config is rewritten rather than fatal', () {
    config.settingsFile.parent.createSync(recursive: true);
    config.settingsFile.writeAsStringSync('{ not json');
    config.ensureCodemodeOnly();
    final written = jsonDecode(config.settingsFile.readAsStringSync()) as Map;
    expect((written['codemode'] as Map)['mode'], 'only');
  });
}
