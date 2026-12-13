import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocketassistant/runtime/runtime_installer.dart';
import 'package:pocketassistant/runtime/runtime_layout.dart';

const _channel = MethodChannel('test/runtime');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory data;
  late Directory libs;
  late Directory payload;
  late Directory rootfsSrc;
  late Directory archiveDir;
  late File archive;
  late HttpServer server;
  late HttpClient client;

  var bundled = false;
  var downloads = 0;
  var serverStatus = HttpStatus.ok;
  String? manifest;
  final copied = <String>[];
  final lines = <String>[];
  final progress = <List<int>>[];

  setUp(() async {
    // flutter_test installs an HttpClient that answers every request with 400.
    // This file serves the payload from a loopback server, so it needs the real
    // one.
    HttpOverrides.global = null;
    data = Directory.systemTemp.createTempSync('runtime_install');
    libs = Directory.systemTemp.createTempSync('runtime_libs');
    payload = Directory.systemTemp.createTempSync('runtime_payload');
    rootfsSrc = Directory.systemTemp.createTempSync('runtime_rootfs');
    archiveDir = Directory.systemTemp.createTempSync('runtime_archive');
    bundled = false;
    downloads = 0;
    serverStatus = HttpStatus.ok;
    manifest = null;
    copied.clear();
    lines.clear();
    progress.clear();

    // The payload tool/bundle_runtime.sh writes into assets/runtime: a gzipped
    // rootfs and pi beside it.
    for (final name in [
      'libproot.so',
      'libproot-loader.so',
      'libtalloc.so',
      'libandroid-shmem.so',
    ]) {
      File('${libs.path}/$name').writeAsStringSync('');
    }
    final rootfs = rootfsSrc;
    File('${rootfs.path}/bin/sh')
      ..createSync(recursive: true)
      ..writeAsStringSync('#!/bin/sh\n');
    Directory('${rootfs.path}/usr/local/bin').createSync(recursive: true);
    final rootfsTar = await Process.run(
      'tar',
      ['-czf', '${payload.path}/rootfs.bin', '-C', rootfs.path, '.'],
    );
    expect(rootfsTar.exitCode, 0, reason: '${rootfsTar.stderr}');
    File('${payload.path}/pi').writeAsStringSync('pi-binary');

    archive = File('${archiveDir.path}/runtime.tar.gz');
    final packed = await Process.run(
      'tar',
      ['-czf', archive.path, '-C', payload.path, '.'],
    );
    expect(packed.exitCode, 0, reason: '${packed.stderr}');

    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      downloads++;
      request.response.statusCode = serverStatus;
      if (serverStatus == HttpStatus.ok) {
        request.response.add(await archive.readAsBytes());
      }
      await request.response.close();
    });
    client = HttpClient();

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, (call) async {
          switch (call.method) {
            case 'hasAssetDirectory':
              return bundled;
            case 'readAsset':
              return manifest;
            case 'copyAsset':
              final args = call.arguments as Map;
              final asset = args['asset'] as String;
              final destination = args['destination'] as String;
              copied.add(asset);
              await File(
                '${payload.path}/${asset.split('/').last}',
              ).copy(destination);
              return File(destination).lengthSync();
            case 'dnsServers':
              return ['1.1.1.1'];
            default:
              return null;
          }
        });
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, null);
    client.close(force: true);
    await server.close(force: true);
    data.deleteSync(recursive: true);
    libs.deleteSync(recursive: true);
    payload.deleteSync(recursive: true);
    rootfsSrc.deleteSync(recursive: true);
    archiveDir.deleteSync(recursive: true);
  });

  RuntimeLayout layout() =>
      RuntimeLayout(dataDir: data, nativeLibraryDir: libs.path);

  RuntimeInstaller installer() => RuntimeInstaller(
    layout: layout(),
    channel: const RuntimeChannel(_channel),
    http: client,
    onProgress: lines.add,
    onDownloadProgress: (received, total) => progress.add([received, total]),
    verifyAfterInstall: false,
  );

  String manifestFor({String? sha, int? size, String pins = 'ffffffffffff'}) =>
      jsonEncode({
        'url': 'http://127.0.0.1:${server.port}/runtime.tar.gz',
        'sha256': sha ?? sha256.convert(archive.readAsBytesSync()).toString(),
        'size': size ?? archive.lengthSync(),
        'pins': pins,
      });

  List<File> filesIn(Directory dir) =>
      dir.listSync().whereType<File>().toList();

  test('downloads, verifies and extracts the published payload', () async {
    manifest = manifestFor();
    await installer().install();

    expect(layout().isReady, isTrue);
    expect(layout().missing, isEmpty);
    expect(File(layout().pi).readAsStringSync(), 'pi-binary');
    expect(File('${layout().rootfs}/bin/sh').existsSync(), isTrue);
    expect(File(layout().resolvConf).readAsStringSync(), contains('1.1.1.1'));
    expect(downloads, 1);
    expect(progress.last, [archive.lengthSync(), archive.lengthSync()]);
    // Staging is emptied by renames, not left to grow into a second copy.
    expect(Directory(layout().tmpDir).listSync(), isEmpty);
    // The verified archive is kept for a reinstall.
    expect(
      File('${data.path}/runtime-${sha256.convert(archive.readAsBytesSync())}.tar.gz').existsSync(),
      isTrue,
    );
    expect(lines.first, contains('Downloading'));
  });

  test('a second install reuses the verified archive', () async {
    manifest = manifestFor();
    final again = installer();
    await again.install();
    await again.install(force: true);

    expect(downloads, 1);
    expect(layout().isReady, isTrue);
    expect(File(layout().pi).readAsStringSync(), 'pi-binary');
  });

  test('a new payload replaces the cached archive', () async {
    manifest = manifestFor();
    final again = installer();
    await again.install();

    File('${payload.path}/pi').writeAsStringSync('pi-binary-2');
    final repacked = await Process.run('tar', [
      '-czf',
      archive.path,
      '-C',
      payload.path,
      '.',
    ]);
    expect(repacked.exitCode, 0);
    manifest = manifestFor();
    await again.install(force: true);

    expect(downloads, 2);
    // One archive (the new one) plus the installed manifest; the old archive is
    // dead weight once its payload is extracted.
    expect(
      filesIn(data).where((f) => f.path.endsWith('.tar.gz')),
      hasLength(1),
    );
    expect(
      File('${data.path}/runtime-${sha256.convert(archive.readAsBytesSync())}.tar.gz').existsSync(),
      isTrue,
    );
    expect(File(layout().pi).readAsStringSync(), 'pi-binary-2');
  });

  test('an install with the same pins is not repeated', () async {
    manifest = manifestFor();
    final again = installer();
    await again.install();

    expect(again.installedPins, 'ffffffffffff');
    expect(await again.needsUpdate(), isFalse);

    await again.install();
    expect(downloads, 1);
  });

  test('different pins install over the runtime without force', () async {
    manifest = manifestFor();
    final again = installer();
    await again.install();

    // A new runtime/pins.json is a new payload: a rebuilt tar with new bytes.
    File('${payload.path}/pi').writeAsStringSync('pi-whisper');
    final repacked = await Process.run('tar', [
      '-czf',
      archive.path,
      '-C',
      payload.path,
      '.',
    ]);
    expect(repacked.exitCode, 0);
    manifest = manifestFor(pins: 'eeeeeeeeeeee');

    expect(await again.needsUpdate(), isTrue);
    await again.install();

    expect(downloads, 2);
    expect(File(layout().pi).readAsStringSync(), 'pi-whisper');
    expect(again.installedPins, 'eeeeeeeeeeee');
    expect(await again.needsUpdate(), isFalse);
  });

  test('an install from before the record updates once', () async {
    manifest = manifestFor();
    await installer().install();
    File('${data.path}/runtime-installed.json').deleteSync();

    final again = installer();
    expect(again.installedPins, isNull);
    expect(await again.needsUpdate(), isTrue);

    await again.install();
    // The verified archive from that install is still cached, so the reinstall
    // is local; what matters is that it happened at all.
    expect(downloads, 1);
    expect(again.installedPins, 'ffffffffffff');
    expect(await again.needsUpdate(), isFalse);
  });

  test('a build with bundled assets never reports an update', () async {
    bundled = true;
    manifest = manifestFor(pins: 'eeeeeeeeeeee');
    final again = installer();
    await again.install();

    expect(await again.needsUpdate(), isFalse);
    expect(again.installedPins, isNull);
    expect(File(again.installedManifestPath).existsSync(), isFalse);
  });

  test('a failed request says so and leaves nothing behind', () async {
    serverStatus = HttpStatus.notFound;
    manifest = manifestFor();

    await expectLater(
      installer().install(),
      throwsA(
        isA<RuntimeDownloadException>().having(
          (e) => e.message,
          'message',
          allOf(contains('Could not download the runtime'), contains('404')),
        ),
      ),
    );
    expect(filesIn(data), isEmpty);
  });

  test('a checksum mismatch deletes the download and stops', () async {
    manifest = manifestFor(sha: '0' * 64);

    await expectLater(
      installer().install(),
      throwsA(
        isA<RuntimeDownloadException>().having(
          (e) => e.message,
          'message',
          contains('did not match its checksum'),
        ),
      ),
    );

    expect(filesIn(data), isEmpty);
    expect(Directory(layout().rootfs).existsSync(), isFalse);
  });

  test('a short download is rejected before extraction', () async {
    manifest = manifestFor(size: archive.lengthSync() + 4096);

    await expectLater(
      installer().install(),
      throwsA(
        isA<RuntimeDownloadException>().having(
          (e) => e.message,
          'message',
          contains('incomplete'),
        ),
      ),
    );
    expect(filesIn(data), isEmpty);
  });

  test('bundled assets win over the manifest and download nothing', () async {
    bundled = true;
    // Deliberately unusable: the bundled path must not even read it.
    manifest = 'not json';

    await installer().install();

    expect(layout().isReady, isTrue);
    expect(downloads, 0);
    expect(copied, ['runtime/rootfs.bin', 'runtime/pi']);
  });

  test('a build without a payload says so instead of downloading', () async {
    manifest = null;

    await expectLater(
      installer().install(),
      throwsA(
        isA<RuntimeDownloadException>().having(
          (e) => e.message,
          'message',
          contains('no runtime payload'),
        ),
      ),
    );
    expect(downloads, 0);
  });

  test('RuntimeManifest rejects a manifest without a checksum', () {
    expect(
      () => RuntimeManifest.fromJsonString('{"url":"https://x/r.tar.gz"}'),
      throwsFormatException,
    );
    expect(
      () => RuntimeManifest.fromJsonString(
        '{"url":"https://x/r.tar.gz","sha256":"${'a' * 64}","size":0,"pins":"p"}',
      ),
      throwsFormatException,
    );
    final ok = RuntimeManifest.fromJsonString(manifestFor());
    expect(ok.size, archive.lengthSync());
    expect(ok.pins, 'ffffffffffff');
  });
}