import 'package:flutter_test/flutter_test.dart';
import 'package:pocketassistant/update/release_channel.dart';

void main() {
  test('stable uses latest and canary uses the rolling prerelease', () {
    expect(ReleaseChannel.stable.versionUrl, contains('/releases/latest/download/'));
    expect(ReleaseChannel.stable.apkUrl, endsWith('/pocket-assistant.apk'));
    expect(ReleaseChannel.canary.versionUrl, contains('/releases/download/canary/'));
    expect(ReleaseChannel.canary.apkUrl, endsWith('/pocket-assistant.apk'));
    expect(ReleaseChannel.canary.notesUrl, contains('/releases/tags/canary'));
  });
}
