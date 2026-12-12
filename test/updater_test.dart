import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocketassistant/update/updater.dart';

void main() {
  late HttpServer server;
  late Directory cache;
  late List<int> apkBytes;
  var releasedCode = 18;
  String? manifestSha;
  int? manifestSize;
  var rawManifest = '';

  setUp(() async {
    cache = await Directory.systemTemp.createTemp('updater-test');
    apkBytes = List<int>.generate(4096, (i) => i % 251);
    releasedCode = 18;
    manifestSha = null;
    manifestSize = null;
    rawManifest = '';
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      request.response.headers.contentType = ContentType.json;
      if (request.uri.path == '/version.json') {
        if (rawManifest.isNotEmpty) {
          request.response.write(rawManifest);
        } else {
          request.response.write(jsonEncode({
            'versionCode': releasedCode,
            'versionName': '0.4.0',
            'sha256': manifestSha ?? sha256.convert(apkBytes).toString(),
            'size': manifestSize ?? apkBytes.length,
          }));
        }
      } else if (request.uri.path == '/pocket-assistant.apk') {
        request.response.add(apkBytes);
      } else {
        request.response.statusCode = HttpStatus.notFound;
      }
      await request.response.close();
    });
  });

  tearDown(() async {
    await server.close(force: true);
    await cache.delete(recursive: true);
  });

  Updater build({
    int installed = 17,
    Future<String> Function({
      required File file,
      required String sha256,
      required int versionCode,
    })? install,
  }) {
    final updater = Updater(
      installedVersionCode: () async => installed,
      install: install ?? ({required file, required sha256, required versionCode}) async => 'started',
      openInstallSettings: () async {},
      cacheDirectory: () async => cache,
      manifestUrl: 'http://127.0.0.1:${server.port}/version.json',
      downloadUrl: 'http://127.0.0.1:${server.port}/pocket-assistant.apk',
    );
    addTearDown(updater.dispose);
    return updater;
  }

  test('offers a newer release, then installs only after verifying the bytes', () async {
    final installedVersions = <int>[];
    final expectedSha = sha256.convert(apkBytes).toString();
    final updater = build(
      install: ({required file, required sha256, required versionCode}) async {
        installedVersions.add(versionCode);
        expect(await file.readAsBytes(), apkBytes);
        expect(sha256, expectedSha);
        return 'started';
      },
    );

    expect(await updater.check(), isTrue);
    expect(updater.stage, UpdateStage.available);
    expect(updater.release?.versionName, '0.4.0');

    await updater.download();
    expect(updater.stage, UpdateStage.downloaded);
    expect(updater.progress, 1);

    expect(await updater.install(), 'started');
    expect(installedVersions, [18]);
    expect(updater.error, isNull);
  });

  test('ignores a release that is not newer than the installed build', () async {
    releasedCode = 17;
    final updater = build();
    expect(await updater.check(), isTrue);
    expect(updater.release, isNull);
    expect(updater.stage, UpdateStage.idle);
  });

  test('refuses a download whose checksum does not match the manifest', () async {
    manifestSha = sha256.convert(utf8.encode('something else')).toString();
    var installerCalled = false;
    final updater = build(
      install: ({required file, required sha256, required versionCode}) async {
        installerCalled = true;
        return 'started';
      },
    );

    expect(await updater.check(), isTrue);
    await updater.download();

    expect(updater.stage, UpdateStage.available);
    expect(updater.error, contains('checksum'));
    expect(installerCalled, isFalse);
    final leftovers = Directory('${cache.path}/updates').listSync();
    expect(leftovers, isEmpty);
  });

  test('refuses a download that is shorter than the manifest says', () async {
    manifestSize = apkBytes.length + 1;
    final updater = build();

    expect(await updater.check(), isTrue);
    await updater.download();

    expect(updater.stage, UpdateStage.available);
    expect(updater.error, contains('incomplete'));
  });

  test('a malformed manifest is ignored instead of offered', () async {
    rawManifest = '{"versionCode": 18}';
    final updater = build();
    expect(await updater.check(), isFalse);
    expect(updater.release, isNull);
    expect(updater.stage, UpdateStage.idle);
  });
}
