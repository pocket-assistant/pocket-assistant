import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../app_version.dart';
import 'github_report.dart';

typedef IssueFiler = Future<int> Function(BugReport report);

/// The outcome of one drain: issues filed now, and drafts still waiting.
class ReportDrain {
  const ReportDrain({this.filed = const [], this.pending = 0});

  final List<int> filed;
  final int pending;
}

/// Files the bug reports the agent queued in the guest.
///
/// The guest never holds the GitHub token: `report_bug` appends a draft and the
/// app files it with the token in the Keystore. A failed file keeps the draft,
/// so a signed-out or offline app does not lose the report.
Future<ReportDrain> drainReportQueue(
  Directory dataDir, {
  IssueFiler? filer,
}) async {
  final file = File('${dataDir.path}/workspace/.pocket/report-inbox.jsonl');
  if (!file.existsSync()) return const ReportDrain();

  final write = filer ?? await _storedTokenFiler();
  final drafts = <Map<String, String>>[];
  try {
    for (final line in await file.readAsLines()) {
      final draft = _parse(line);
      if (draft != null) drafts.add(draft);
    }
  } catch (e) {
    debugPrint('report: could not read inbox: $e');
    return const ReportDrain();
  }
  if (write == null) return ReportDrain(pending: drafts.length);

  final filed = <int>[];
  while (drafts.isNotEmpty) {
    try {
      filed.add(await write(_report(drafts.first)));
      drafts.removeAt(0);
    } catch (e) {
      debugPrint('report: could not file: $e');
      break;
    }
  }

  try {
    if (drafts.isEmpty) {
      await file.delete();
    } else {
      await file.writeAsString('${drafts.map(jsonEncode).join('\n')}\n');
    }
  } catch (e) {
    debugPrint('report: could not trim inbox: $e');
  }
  return ReportDrain(filed: filed, pending: drafts.length);
}

/// Strips the shapes a credential takes before a report leaves the device.
@visibleForTesting
String redactReport(String text) {
  var out = text.replaceAllMapped(
    RegExp(r'(bearer\s+)[A-Za-z0-9._~+/=-]{12,}', caseSensitive: false),
    (match) => '${match[1]}[redacted]',
  );
  for (final pattern in [
    RegExp(r'gh[pousr]_[A-Za-z0-9]{20,}'),
    RegExp(r'github_pat_[A-Za-z0-9_]{20,}'),
    RegExp(r'sk-[A-Za-z0-9_-]{16,}'),
  ]) {
    out = out.replaceAll(pattern, '[redacted]');
  }
  return out;
}

Future<IssueFiler?> _storedTokenFiler() async {
  final token = await storedGithubToken();
  if (token == null || token.isEmpty) return null;
  return (report) => createGithubIssue(token: token, report: report);
}

BugReport _report(Map<String, String> draft) {
  final logcat = draft['logcat'] ?? '';
  return BugReport(
    summary: redactReport(draft['title'] ?? ''),
    steps: redactReport(draft['body'] ?? ''),
    expected: '',
    actual: logcat.isEmpty ? '' : '```\n${redactReport(logcat)}\n```',
    version: appVersion,
    device: Platform.operatingSystemVersion,
  );
}

Map<String, String>? _parse(String line) {
  if (line.trim().isEmpty) return null;
  try {
    final decoded = jsonDecode(line);
    if (decoded is! Map) return null;
    final draft = {
      'title': '${decoded['title'] ?? ''}'.trim(),
      'body': '${decoded['body'] ?? ''}'.trim(),
      'logcat': '${decoded['logcat'] ?? ''}'.trim(),
    };
    return draft['title']!.isEmpty && draft['body']!.isEmpty ? null : draft;
  } catch (_) {
    return null;
  }
}
