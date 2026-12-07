import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pocketassistant/runtime/runtime_layout.dart';

void main() {
  group('pins', () {
    test('reads the committed pins', () {
      final pins = RuntimePins.fromJsonString(File('runtime/pins.json').readAsStringSync());
      expect(pins.piVersion, isNotEmpty);
      expect(pins.piSha256, hasLength(64));
      expect(pins.rootfsSha256, hasLength(64));
    });

    test('refuses a pin file without a checksum', () {
      expect(
        () => RuntimePins.fromJsonString('{"pi":{"version":"1","url":"u"},"rootfs":{"url":"u","sha256":"x"}}'),
        throwsFormatException,
      );
    });
  });

  group('layout', () {
    late Directory tmp;
    setUp(() async => tmp = await Directory.systemTemp.createTemp('runtime'));
    tearDown(() async => tmp.deleteSync(recursive: true));

    test('is not ready on an empty directory and says what is missing', () {
      final layout = RuntimeLayout(directory: tmp);
      expect(layout.isReady, isFalse);
      expect(layout.missing, ['proot', 'rootfs', 'pi']);
    });

    test('pi lives inside the rootfs, not beside it', () {
      final layout = RuntimeLayout(directory: tmp);
      expect(layout.pi, endsWith('/rootfs/usr/local/bin/pi'));
      expect(layout.isReady, isFalse);
    });

    test('installing pi without a rootfs fails loudly', () async {
      final installer = PiInstaller(RuntimeLayout(directory: tmp));
      final fake = File("${tmp.path}/pi")..writeAsStringSync("not a binary");
      await expectLater(installer.install(fake), throwsStateError);
    });
  });
}
