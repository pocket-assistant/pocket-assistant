/// Strips the shapes a credential takes before text leaves the device.
///
/// Shared by the bug-report queue and the call audit: anything the app writes
/// outside its own process may be pasted into an issue or a log.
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
