/// One file the user attached to a turn.
///
/// Pi's RPC prompt is a plain string, so an attachment never travels as bytes:
/// the pick is copied into the agent's workspace and the prompt names the path
/// Pi can open. [localPath] is the app's copy, for thumbnails; [guestPath] is
/// the same file as the guest sees it.
enum AttachmentKind { image, file }

class Attachment {
  const Attachment({
    required this.name,
    required this.localPath,
    required this.guestPath,
    required this.kind,
    required this.bytes,
  });

  /// The original file name, for display only.
  final String name;

  /// Host path of the app's copy, used to draw a thumbnail.
  final String localPath;

  /// Absolute path inside the guest, e.g. `/workspace/.pocket/attachments/…`.
  final String guestPath;

  final AttachmentKind kind;

  /// Size of the copy, in bytes.
  final int bytes;

  bool get isImage => kind == AttachmentKind.image;

  Map<String, Object?> toJson() => {
        'name': name,
        'localPath': localPath,
        'guestPath': guestPath,
        'kind': kind.name,
        'bytes': bytes,
      };

  /// Tolerates anything: a transcript written by an older build has no
  /// attachments key at all, and one bad entry must not lose the rest.
  static Attachment? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final name = raw['name'];
    final localPath = raw['localPath'];
    final guestPath = raw['guestPath'];
    if (name is! String ||
        localPath is! String ||
        guestPath is! String ||
        name.isEmpty ||
        localPath.isEmpty ||
        guestPath.isEmpty) {
      return null;
    }
    final bytes = raw['bytes'];
    return Attachment(
      name: name,
      localPath: localPath,
      guestPath: guestPath,
      kind: raw['kind'] == AttachmentKind.image.name
          ? AttachmentKind.image
          : AttachmentKind.file,
      bytes: bytes is int ? bytes : 0,
    );
  }

  @override
  String toString() => 'Attachment($name, $guestPath)';
}

/// The prompt Pi actually receives for one user turn.
///
/// Pi resolves `@path` references to file contents, and its `read` tool opens
/// images, so the bare path still works if the reference is not expanded. The
/// user's own words stay first and unmodified; paths follow on their own lines.
String promptForTurn(String text, List<Attachment> attachments) {
  final body = text.trim();
  if (attachments.isEmpty) return body;
  // Do not use @path here: Pi may inline the referenced file, and an image can
  // be tens of megabytes. A path plus an instruction lets the read tool decide.
  final refs = [
    for (final attachment in attachments) '- ${attachment.guestPath}',
  ];
  return [
    if (body.isNotEmpty) body,
    'Attached files (open them with the read tool):',
    ...refs,
  ].join('\n');
}
