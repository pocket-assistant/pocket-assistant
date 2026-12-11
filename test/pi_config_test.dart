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

  // Pi reads <agent-dir>/settings.json and <agent-dir>/models.json, where the
  // agent dir is ~/.pi/agent. Writing them at ~/.pi is silent: Pi ignores both,
  // keeps its default base URL, and the placeholder key reaches the provider —
  // a 401 that reads as 'invalid credential' rather than 'misplaced file'.
  test('config lands in the agent dir Pi actually reads', () {
    config.ensureCodemodeOnly();
    config.routeProviderTo('opencode-go', 'http://127.0.0.1:1/v1');

    expect(config.settingsFile.path, endsWith('/root/.pi/agent/settings.json'));
    expect(config.modelsFile.path, endsWith('/root/.pi/agent/models.json'));
    expect(File('${data.path}/rootfs/root/.pi/settings.json').existsSync(), isFalse);
    expect(File('${data.path}/rootfs/root/.pi/models.json').existsSync(), isFalse);
  });

  test('a stale file from the old layout is removed', () {
    final stale = File('${data.path}/rootfs/root/.pi/models.json');
    stale.parent.createSync(recursive: true);
    stale.writeAsStringSync('{}');

    config.ensureCodemodeOnly();

    expect(stale.existsSync(), isFalse);
  });

  test('codemode is set to only, in the agent dir', () {
    config.ensureCodemodeOnly();
    final written = jsonDecode(config.settingsFile.readAsStringSync()) as Map;
    expect((written['codemode'] as Map)['mode'], 'only');
  });

  test('a short-lived harness restores the route it replaced, unless Chat rebuilt', () {
    config.routeProviderTo('opencode-go', 'http://127.0.0.1:1/v1');
    final previous = config.modelsSource();

    config.routeProviderTo('opencode-go', 'http://127.0.0.1:2/v1');

    // A newer harness already claimed the provider: leave it alone.
    expect(
      config.restoreModelsIfProvider('opencode-go', 'http://127.0.0.1:1/v1', previous),
      isFalse,
    );
    expect(config.providerBaseUrl('opencode-go'), 'http://127.0.0.1:2/v1');

    // The route still belongs to the short-lived harness: put Chat's back.
    expect(
      config.restoreModelsIfProvider('opencode-go', 'http://127.0.0.1:2/v1', previous),
      isTrue,
    );
    expect(config.providerBaseUrl('opencode-go'), 'http://127.0.0.1:1/v1');
  });
}
