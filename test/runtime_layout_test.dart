import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pocketassistant/runtime/proot_runtime.dart';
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
        () => RuntimePins.fromJsonString(
            '{"pi":{"version":"1","url":"u"},"rootfs":{"url":"u","sha256":"x"}}'),
        throwsFormatException,
      );
    });
  });

  group('layout', () {
    late Directory tmp;
    setUp(() async => tmp = await Directory.systemTemp.createTemp('runtime'));
    tearDown(() => tmp.deleteSync(recursive: true));

    test('an empty directory is not ready and names everything missing', () {
      final layout = RuntimeLayout(directory: tmp);
      expect(layout.isReady, isFalse);
      expect(layout.missing, ['proot', 'proot loader', 'libtalloc', 'rootfs', 'pi']);
    });

    test('pi lives inside the rootfs, and proot is not alone', () {
      final layout = RuntimeLayout(directory: tmp);
      expect(layout.pi, endsWith('/rootfs/usr/local/bin/pi'));
      expect(layout.loader, endsWith('/libexec/proot/loader'));
      expect(layout.talloc, endsWith('/lib/libtalloc.so.2'));
    });

    test('readiness needs every artefact, not just proot and the rootfs', () {
      final layout = RuntimeLayout(directory: tmp);
      File(layout.proot).writeAsStringSync('');
      File(layout.rootfsShell).parent.createSync(recursive: true);
      File(layout.rootfsShell).writeAsStringSync('');
      expect(layout.missing, ['proot loader', 'libtalloc', 'pi']);
      expect(layout.isReady, isFalse);
    });

    test('installing pi without a rootfs fails loudly', () async {
      final installer = PiInstaller(RuntimeLayout(directory: tmp));
      final fake = File('${tmp.path}/pi')..writeAsStringSync('not a binary');
      await expectLater(installer.install(fake), throwsStateError);
    });
  });

  group('proot', () {
    test('argv binds the device files systems and fakes uid 0', () {
      final runtime = ProotRuntime(RuntimeLayout(directory: Directory('/r')));
      expect(runtime.piArgs.take(11), [
        '-0', '-r', '/r/rootfs', '-b', '/dev', '-b', '/proc', '-b', '/sys', '-w', '/root',
      ]);
      expect(runtime.piArgs.sublist(11), ['/usr/local/bin/pi', '--mode', 'rpc', '--no-session']);
    });

    test('the environment points proot at its loader and libtalloc', () {
      final runtime = ProotRuntime(RuntimeLayout(directory: Directory('/r')));
      expect(runtime.environment['PROOT_LOADER'], '/r/libexec/proot/loader');
      expect(runtime.environment['LD_LIBRARY_PATH'], '/r/lib');
      expect(runtime.environment['PROOT_TMP_DIR'], '/r/tmp');
    });

    test('starting pi without a runtime says what is missing', () {
      final runtime = ProotRuntime(RuntimeLayout(directory: Directory('/definitely/not/here')));
      expect(runtime.startPi, throwsStateError);
    });
  });
}
