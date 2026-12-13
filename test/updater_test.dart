import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocketassistant/update/release_channel.dart';
import 'package:pocketassistant/update/updater.dart';

void main() {
  late HttpServer server;
  late Directory cache;
  late List<int> apkBytes;
  var releasedCode = 18;
  String? manifestSha;
  int? manifestSize;
  var rawManifest = '';
  var releases = <Map<String, Object?>>[];
  var manifestHits = 0;
  var releasesHits = 0;

  setUp(() async {
    cache = await Directory.systemTemp.createTemp('updater-test');
    apkBytes = List<int>.generate(4096, (i) => i % 251);
    releasedCode = 18;
    manifestSha = null;
    manifestSize = null;
    rawManifest = '';
    releases = [];
    manifestHits = 0;
    releasesHits = 0;
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      final path = request.uri.path;
      request.response.headers.contentType = ContentType.json;
      if (path == '/releases') {
        releasesHits++;
        request.response.write(jsonEncode(releases));
      } else if (path.endsWith('/version.json')) {
        manifestHits++;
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
      } else if (path.endsWith('/pocket-assistant.apk')) {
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
    ReleaseChannel channel = ReleaseChannel.stable,
    Future<String> Function({
      required File file,
      required String sha256,
      required int versionCode,
    })? install,
  }) {
    final base = 'http://127.0.0.1:${server.port}';
    // Canary must resolve its tag, so it gets no fixed asset URLs.
    final fixed = channel == ReleaseChannel.stable;
    final updater = Updater(
      installedVersionCode: () async => installed,
      install: install ?? ({required file, required sha256, required versionCode}) async => 'started',
      openInstallSettings: () async {},
      cacheDirectory: () async => cache,
      channel: channel,
      manifestUrl: fixed ? '$base/version.json' : null,
      downloadUrl: fixed ? '$base/pocket-assistant.apk' : null,
      releasesApiUrl: '$base/releases?per_page=10',
      releaseAssetBase: '$base/releases/download',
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

  test('two checks at once share one manifest request', () async {
    final updater = build();
    final first = updater.check();
    final second = updater.check();
    expect(await first, isTrue);
    expect(await second, isTrue);
    expect(manifestHits, 1);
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

  test('canary installs from the newest prerelease tag', () async {
    releases = [
      {'tag_name': 'v0.5.0', 'prerelease': false},
      {'tag_name': 'v0.5.0-pre+2', 'prerelease': true},
      {'tag_name': 'v0.5.0-pre+1', 'prerelease': true},
    ];
    releasedCode = 19;
    final installedVersions = <int>[];
    final updater = build(
      channel: ReleaseChannel.canary,
      install: ({required file, required sha256, required versionCode}) async {
        installedVersions.add(versionCode);
        expect(await file.readAsBytes(), apkBytes);
        return 'started';
      },
    );

    expect(await updater.check(), isTrue);
    expect(updater.release?.versionCode, 19);
    expect(updater.versionUrl, endsWith('/releases/download/v0.5.0-pre+2/version.json'));
    expect(updater.apkUrl, endsWith('/releases/download/v0.5.0-pre+2/pocket-assistant.apk'));

    await updater.download();
    expect(updater.stage, UpdateStage.downloaded);

    expect(await updater.install(), 'started');
    expect(installedVersions, [19]);
  });

  test('the newest prerelease is by publication, not tag order', () async {
    releases = [
      {
        'tag_name': 'v0.5.0-pre+9',
        'prerelease': true,
        'published_at': '2026-12-13T12:00:00Z',
      },
      {
        'tag_name': 'v0.5.0-pre+10',
        'prerelease': true,
        'published_at': '2026-12-13T15:00:00Z',
      },
    ];
    releasedCode = 20;
    final updater = build(channel: ReleaseChannel.canary);
    expect(await updater.check(), isTrue);
    expect(updater.release?.versionCode, 20);
  });

  test('a runtime payload release is not mistaken for an app build', () async {
    releases = [
      {
        'tag_name': 'v0.5.0-pre+2',
        'prerelease': true,
        'published_at': '2026-12-13T10:00:00Z',
      },
      {
        'tag_name': 'runtime-0123456789ab',
        'prerelease': true,
        'published_at': '2026-12-13T12:00:00Z',
      },
    ];
    releasedCode = 21;
    final updater = build(channel: ReleaseChannel.canary);

    expect(await updater.check(), isTrue);
    expect(
      updater.versionUrl,
      endsWith('/releases/download/v0.5.0-pre+2/version.json'),
    );
  });

  test('every canary check re-resolves the tag', () async {
    releases = [
      {
        'tag_name': 'v0.5.0-pre+1',
        'prerelease': true,
        'published_at': '2026-12-13T12:00:00Z',
      },
    ];
    final updater = build(channel: ReleaseChannel.canary);
    await updater.check();
    await updater.check();
    // A cached tag hid releases published after launch.
    expect(releasesHits, 2);
  });

  test('canary stays quiet when there is no prerelease', () async {
    releases = [
      {'tag_name': 'v0.5.0', 'prerelease': false},
    ];
    final updater = build(channel: ReleaseChannel.canary);

    expect(await updater.check(), isFalse);
    expect(updater.release, isNull);
    expect(updater.stage, UpdateStage.idle);
  });

  test('a malformed manifest is ignored instead of offered', () async {
    rawManifest = '{"versionCode": 18}';
    final updater = build();
    expect(await updater.check(), isFalse);
    expect(updater.release, isNull);
    expect(updater.stage, UpdateStage.idle);
  });
}
