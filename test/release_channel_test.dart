import 'package:flutter_test/flutter_test.dart';
import 'package:pocketassistant/update/release_channel.dart';

void main() {
  test('stable uses latest and canary resolves the releases list', () {
    expect(ReleaseChannel.stable.versionUrl, contains('/releases/latest/download/'));
    expect(ReleaseChannel.stable.apkUrl, endsWith('/pocket-assistant.apk'));
    expect(ReleaseChannel.stable.releasesApi, isNull);
    expect(ReleaseChannel.canary.versionUrl, isNull);
    expect(ReleaseChannel.canary.apkUrl, isNull);
    expect(ReleaseChannel.canary.releasesApi, contains('/releases?per_page=10'));
  });

  test('notes are fetched by the release tag', () {
    expect(
      ReleaseChannel.canary.notesUrlFor('0.11.2-pre+1'),
      'https://api.github.com/repos/pocket-assistant/pocket-assistant/releases/tags/v0.11.2-pre+1',
    );
    expect(
      ReleaseChannel.stable.notesUrlFor('0.11.2'),
      'https://api.github.com/repos/pocket-assistant/pocket-assistant/releases/tags/v0.11.2',
    );
  });
}
