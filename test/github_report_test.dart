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