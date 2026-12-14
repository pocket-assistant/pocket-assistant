/// The read-only tools a task subagent may use, with the one line the Review
/// model reads. This list mirrors `readOnlyNames` in
/// `lib/agent/harness_factory.dart`: a name missing here is dropped from the
/// review, and a name missing there is dropped by `buildPiArgs`.
const taskToolCatalog = <String, String>{
  'read': 'Read a file from the workspace',
  'grep': 'Search file contents',
  'find': 'Find files by name',
  'ls': 'List a directory',
  'codemode': 'Run a script to reach the extension tools',
  'render_home': 'Replace the Home board',
  'read_day': 'Read the calendar and weather snapshot',
  'preview_home': 'Look at the rendered Home',
  'read_docs': 'Read the app handbook',
  'read_changelog': 'Read the release notes',
  'post_to_chat': 'Post one short line to Chat',
};
