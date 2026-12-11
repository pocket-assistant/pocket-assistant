import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pocketassistant/runtime/pi_config.dart';
import 'package:pocketassistant/runtime/provider_proxy.dart';
import 'package:pocketassistant/runtime/runtime_layout.dart';

void main() {
  late Directory data;
  late PiConfig config;

  setUp(() async {
    await ProviderProxy.reset();
    data = Directory.systemTemp.createTempSync('provider-proxy-');
    Directory('${data.path}/rootfs').createSync(recursive: true);
    config = PiConfig(RuntimeLayout(dataDir: data, nativeLibraryDir: '/libs'));
  });
  tearDown(() async {
    await ProviderProxy.reset();
    data.deleteSync(recursive: true);
  });

  test('Chat and proactive share one loopback proxy', () async {
    final upstream = Uri.parse('https://example.com/v1');
    final chat = await ProviderProxy.acquire(
      providerId: 'p',
      upstream: upstream,
      key: 'key',
      config: config,
    );
    final proactive = await ProviderProxy.acquire(
      providerId: 'p',
      upstream: upstream,
      key: 'key',
      config: config,
    );

    expect(identical(chat, proactive), isTrue);
    expect(config.providerBaseUrl('p'), chat.baseUrl);
    expect(chat.baseUrl, startsWith('http://127.0.0.1:'));
  });
}