import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pocketassistant/settings/app_settings.dart';
import 'package:pocketassistant/settings/model_catalog.dart';
import 'package:pocketassistant/update/release_channel.dart';

void main() {
  group('provider catalog', () {
    test('OpenCode Go is the default and can fetch its models', () {
      final go = providerCatalog.firstWhere((p) => p.id == 'opencode-go');
      expect(go.label, 'OpenCode Go');
      expect(go.baseUrl, 'https://opencode.ai/inference/go/openai/v1');
      expect(go.canFetchModels, isTrue);
    });

    test('no hardcoded model list for providers that can fetch', () {
      for (final p in providerCatalog.where((p) => p.canFetchModels)) {
        expect(p.models, isEmpty, reason: p.id);
      }
    });
  });

  test('a saved provider that no longer exists falls back to the default', () async {
    final dir = Directory.systemTemp.createTempSync('settings-migrate-');
    File('${dir.path}/provider.json').writeAsStringSync(jsonEncode({
      'providerId': 'custom',
      'model': 'some-model',
      'baseUrl': 'https://example.com/v1',
    }));

    final settings = AppSettings(dataDir: dir);
    await settings.load();

    expect(settings.providerId, 'opencode-go');
    expect(settings.model, isEmpty);
    expect(settings.baseUrl, isNull);
    dir.deleteSync(recursive: true);
  });

  group('model parsing', () {
    test('keeps every entry the endpoint returns', () {
      final raw = jsonDecode(
        '{"object":"list","data":[{"id":"deepseek-v4.1-flash","name":"DeepSeek V4.1 Flash"},{"id":"big-pickle","name":"Big Pickle"}]}',
      ) as Map<String, Object?>;
      final list = (raw['data'] as List).whereType<Map<String, Object?>>();
      final models = list.map(ModelInfo.fromJson).toList();
      expect(models.map((m) => m.id), ['deepseek-v4.1-flash', 'big-pickle']);
      expect(models.first.name, 'DeepSeek V4.1 Flash');
    });
  });

  group('settings', () {
    test('a fresh install has no model until one is fetched', () async {
      final dir = await Directory.systemTemp.createTemp('settings');
      addTearDown(() => dir.deleteSync(recursive: true));
      final settings = AppSettings(dataDir: dir);
      await settings.load();
      expect(settings.providerId, 'opencode-go');
      expect(settings.model, isEmpty);
      expect(settings.models, isEmpty);
    });

    test('the release channel survives a reload', () async {
      final dir = await Directory.systemTemp.createTemp('settings-channel');
      addTearDown(() => dir.deleteSync(recursive: true));
      final settings = AppSettings(dataDir: dir);
      await settings.load();
      expect(settings.releaseChannel, ReleaseChannel.stable);

      await settings.setReleaseChannel(ReleaseChannel.canary);
      final reloaded = AppSettings(dataDir: dir);
      await reloaded.load();
      expect(reloaded.releaseChannel, ReleaseChannel.canary);
    });

    test('selecting a provider sets its default and clears a stale list', () async {
      final dir = await Directory.systemTemp.createTemp('settings2');
      addTearDown(() => dir.deleteSync(recursive: true));
      final settings = AppSettings(dataDir: dir);
      await settings.load();
      await settings.selectProvider(
          providerCatalog.firstWhere((p) => p.id == 'openai'));
      expect(settings.providerId, 'openai');
      expect(settings.model, 'gpt-5.4');
      expect(settings.models, isEmpty);
    });
  });
}
