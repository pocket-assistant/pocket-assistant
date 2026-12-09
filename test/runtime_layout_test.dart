import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pocketassistant/runtime/proot_runtime.dart';
import 'package:pocketassistant/runtime/runtime_layout.dart';

RuntimeLayout layoutAt(Directory data, {String libs = '/libs'}) =>
    RuntimeLayout(dataDir: data, nativeLibraryDir: libs);

void main() {
  test('pins parse and reject a missing checksum', () {
    final pins = RuntimePins.fromJsonString(
      File('runtime/pins.json').readAsStringSync(),
    );
    expect(pins.piSha256, hasLength(64));
    expect(
      () => RuntimePins.fromJsonString(
        '{"pi":{"version":"1","url":"u"},"rootfs":{"url":"u","sha256":"x"}}',
      ),
      throwsFormatException,
    );
  });

  group('layout', () {
    late Directory data;
    setUp(() async => data = await Directory.systemTemp.createTemp('runtime'));
    tearDown(() => data.deleteSync(recursive: true));

    test('programs live in nativeLibraryDir, data in app storage', () {
      final l = layoutAt(data);
      expect(l.proot, '/libs/libproot.so');
      expect(l.loader, '/libs/libproot-loader.so');
      expect(l.talloc, '/libs/libtalloc.so');
      expect(l.shmem, '/libs/libandroid-shmem.so');
      expect(l.rootfs, endsWith('/rootfs'));
      expect(l.pi, endsWith('/rootfs/usr/local/bin/pi'));
    });

    test('nothing installed names all six artefacts', () {
      final l = layoutAt(data);
      expect(l.isReady, isFalse);
      expect(l.missing, [
        'proot',
        'proot loader',
        'libtalloc',
        'libandroid-shmem',
        'rootfs',
        'pi',
      ]);
    });

    test('a rootfs and proot are not enough', () {
      final libs = Directory("${data.path}/libs")..createSync();
      final l = layoutAt(data, libs: libs.path);
      File(l.proot).writeAsStringSync('');
      File(l.rootfsShell).parent.createSync(recursive: true);
      File(l.rootfsShell).writeAsStringSync('');
      File(l.pi).parent.createSync(recursive: true);
      File(l.pi).writeAsStringSync('');
      expect(l.missing, ['proot loader', 'libtalloc', 'libandroid-shmem']);
      expect(l.isReady, isFalse);
    });
  });

  group('proot', () {
    final runtime = ProotRuntime(
      layoutAt(Directory('/data/app'), libs: '/libs'),
    );

    test('argv binds the filesystems and fakes uid 0', () {
      expect(runtime.piArgs.take(13), [
        '-0',
        '-r',
        '/data/app/rootfs',
        '-b',
        '/dev',
        '-b',
        '/proc',
        '-b',
        '/sys',
        '-b',
        '/data/app/workspace:/workspace',
        '-w',
        '/workspace',
      ]);
      expect(runtime.piArgs.sublist(13), [
        '/usr/local/bin/pi',
        '--mode',
        'rpc',
        '--session-dir',
        '/workspace/.pi/sessions',
        '--session-id',
        'pocket',
      ]);
    });

    test('environment points proot at its loader, libs and tmp', () {
      expect(runtime.environment['PROOT_LOADER'], '/libs/libproot-loader.so');
      expect(runtime.environment['LD_LIBRARY_PATH'], '/libs');
      expect(runtime.environment['PROOT_TMP_DIR'], '/data/app/tmp');
    });

    test('starting pi without a runtime says what is missing', () {
      expect(runtime.startPi, throwsStateError);
    });
  });
}
