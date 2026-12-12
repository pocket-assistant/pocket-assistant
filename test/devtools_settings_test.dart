import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pocketassistant/devtools/devtools_settings.dart';

void main() {
  test('detection fills an empty host but never a typed one', () async {
    final dir = await Directory.systemTemp.createTemp('devtools-manual');
    addTearDown(() => dir.delete(recursive: true));
    final settings = DevToolsSettings(dataDir: dir);

    await settings.setHost('100.64.0.9');
    expect(settings.hostManual, isTrue);
    await settings.setHost('100.64.1.1', manual: false);
    expect(settings.host, '100.64.0.9');

    final reloaded = DevToolsSettings(dataDir: dir);
    await reloaded.load();
    expect(reloaded.host, '100.64.0.9');
    expect(reloaded.hostManual, isTrue);
    await reloaded.setHost('100.64.2.2', manual: false);
    expect(reloaded.host, '100.64.0.9');
  });

  test('a detected host is replaced when the tailnet moves', () async {
    final dir = await Directory.systemTemp.createTemp('devtools-auto');
    addTearDown(() => dir.delete(recursive: true));
    final settings = DevToolsSettings(dataDir: dir);

    await settings.setHost('100.64.3.3', manual: false);
    expect(settings.host, '100.64.3.3');
    expect(settings.hostManual, isFalse);
    await settings.setHost('100.64.4.4', manual: false);
    expect(settings.host, '100.64.4.4');
  });
}
