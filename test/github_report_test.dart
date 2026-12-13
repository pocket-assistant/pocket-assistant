import 'package:flutter_test/flutter_test.dart';
import 'package:pocketassistant/report/github_report.dart';

void main() {
  test('the report body carries the fields and the version', () {
    final report = BugReport(
      summary: 'Crash on send',
      steps: 'Tap send',
      expected: 'Sends',
      actual: 'Nothing',
      version: '0.11.3',
      device: 'Pixel 8a',
    );
    final body = report.markdown();
    expect(body, contains('Tap send'));
    expect(body, contains('Version: 0.11.3'));
    expect(body, contains('Pixel 8a'));
    expect(report.title, 'Crash on send');
  });

  test('the channel and the labels follow the version and the area', () {
    BugReport report(String version, {String area = 'app'}) => BugReport(
      summary: 's',
      steps: '',
      expected: '',
      actual: '',
      version: version,
      device: 'd',
      area: area,
    );

    expect(report('0.11.3').channel, 'stable');
    expect(report('0.11.3-pre+4').channel, 'pre-release');
    expect(report('0.11.3-pre+4', area: 'chat').labels, [
      'from-app',
      'bug',
      'pre-release',
      'area:chat',
    ]);
    expect(report('0.11.3').labels, contains('area:app'));
  });

  test('an area is sanitised, and an empty or unknown area becomes other', () {
    BugReport report(String area) => BugReport(
      summary: 's',
      steps: '',
      expected: '',
      actual: '',
      version: '0.11.3',
      device: 'd',
      area: area,
    );

    expect(report(' Preview! ').areaSlug, 'preview');
    expect(report('home--board').areaSlug, 'other');
    expect(report('').labels, contains('area:other'));
    expect(report('nonsense').labels, contains('area:other'));
  });

  test('the body carries the channel and the area', () {
    final body = BugReport(
      summary: 's',
      steps: '',
      expected: '',
      actual: '',
      version: '0.11.3-pre+4',
      device: 'Pixel 8a',
      area: 'preview',
    ).markdown();

    expect(body, contains('Channel: pre-release'));
    expect(body, contains('Area: preview'));
  });

  test('a device code is parsed', () {
    final code = DeviceCode.parse({
      'device_code': 'd',
      'user_code': 'ABCD-1234',
      'verification_uri': 'https://github.com/login/device',
      'expires_in': 900,
      'interval': 5,
    });
    expect(code.userCode, 'ABCD-1234');
    expect(code.interval, 5);
  });
}
