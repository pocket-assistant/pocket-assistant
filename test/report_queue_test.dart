import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pocketassistant/report/github_report.dart';
import 'package:pocketassistant/report/report_queue.dart';

void main() {
  late Directory dir;
  late File inbox;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('report-queue');
    inbox = File('${dir.path}/workspace/.pocket/report-inbox.jsonl')
      ..parent.createSync(recursive: true);
  });

  tearDown(() => dir.deleteSync(recursive: true));

  test('a queued report is filed, redacted, and the inbox is cleared', () async {
    inbox.writeAsStringSync(
      '${jsonEncode({'title': 'Crash on send', 'body': 'Tap send; Bearer abcdefghijklmnopqrstuvwxyz', 'logcat': 'E/flutter: ghp_abcdefghijklmnopqrstuvwxyz'})}\n',
    );

    final reports = <BugReport>[];
    final drain = await drainReportQueue(
      dir,
      filer: (report) async {
        reports.add(report);
        return 42;
      },
    );

    expect(drain.filed, [42]);
    expect(drain.pending, 0);
    expect(inbox.existsSync(), isFalse);
    expect(reports.single.title, 'Crash on send');
    expect(reports.single.steps, isNot(contains('abcdefghijklmnop')));
    expect(reports.single.actual, isNot(contains('ghp_')));
  });

  test('a draft area reaches the filer, and a missing one is app', () async {
    inbox.writeAsStringSync(
      '${jsonEncode({'title': 'Home is blank', 'body': 'b', 'area': 'preview'})}\n'
      '${jsonEncode({'title': 'Settings stuck', 'body': 'b'})}\n',
    );

    final reports = <BugReport>[];
    final drain = await drainReportQueue(
      dir,
      filer: (report) async {
        reports.add(report);
        return reports.length;
      },
    );

    expect(drain.filed, [1, 2]);
    expect(reports.first.area, 'preview');
    expect(reports.first.labels, contains('area:preview'));
    expect(reports.last.area, 'app');
    expect(reports.last.labels, contains('area:app'));
  });

  test('a failed file keeps the draft for the next turn', () async {
    inbox.writeAsStringSync('${jsonEncode({'title': 'x', 'body': 'y'})}\n');
    final drain = await drainReportQueue(
      dir,
      filer: (_) async => throw const HttpException('offline'),
    );

    expect(drain.filed, isEmpty);
    expect(drain.pending, 1);
    expect(inbox.existsSync(), isTrue);
  });

  test('without a token the draft waits instead of being dropped', () async {
    inbox.writeAsStringSync('${jsonEncode({'title': 'x', 'body': 'y'})}\n');
    final drain = await drainReportQueue(dir);

    expect(drain.filed, isEmpty);
    expect(drain.pending, 1);
    expect(inbox.existsSync(), isTrue);
  });
}
