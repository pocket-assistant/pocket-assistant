import 'dart:io';

import 'attachment.dart';

/// Copies a picked file into the agent's workspace so the guest can open it.
///
/// Only files under the workspace bind mount are visible to Pi
/// (`RuntimeLayout.workspace` is mounted at `/workspace`), and a picker's own
/// cache path is outside that mount and can be purged by the OS at any time.
/// So intake copies rather than references.
class AttachmentIntake {
  AttachmentIntake({required this.workspace});

  /// Host path of the workspace the guest mounts at [guestRoot].
  final Directory workspace;

  /// The guest's mount point for [workspace].
  static const guestRoot = '/workspace';

  /// A phone cannot usefully push more than this through one turn, and a
  /// silent multi-hundred-megabyte copy is worse than a refusal.
  static const maxBytes = 25 * 1024 * 1024;

  static const _imageExtensions = {
    'jpg',
    'jpeg',
    'png',
    'gif',
    'webp',
    'heic',
    'heif',
    'bmp',
  };

  Directory get directory => Directory('${workspace.path}/.pocket/attachments');

  /// Copy [source] into the workspace, or return null when it is missing,
  /// empty, too large, or unreadable. The caller decides what to say.
  Attachment? take(File source, {String? displayName}) {
    try {
      if (!source.existsSync()) return null;
      final bytes = source.lengthSync();
      if (bytes <= 0 || bytes > maxBytes) return null;

      final original = (displayName == null || displayName.trim().isEmpty)
          ? _basename(source.path)
          : displayName.trim();
      final safe = _sanitise(original);
      directory.createSync(recursive: true);

      final stamp = DateTime.now().microsecondsSinceEpoch;
      final name = '$stamp-$safe';
      final copy = File('${directory.path}/$name');
      source.copySync(copy.path);

      return Attachment(
        name: original,
        localPath: copy.path,
        guestPath: '$guestRoot/.pocket/attachments/$name',
        kind: _kindOf(safe),
        bytes: bytes,
      );
    } catch (_) {
      // A failed copy is one missing attachment, not a broken composer.
      return null;
    }
  }

  static String _basename(String path) {
    // Both separators, because a picked name can arrive from either platform.
    final cut = path.lastIndexOf(RegExp(r'[/\\]'));
    return cut >= 0 ? path.substring(cut + 1) : path;
  }

  /// Keeps a name readable and safe on both filesystems, and short enough that
  /// the stamp plus the name stays well under the 255-byte limit.
  static String _sanitise(String name) {
    final cleaned = name.replaceAll(RegExp(r'[^A-Za-z0-9._-]+'), '_');
    final trimmed = cleaned.replaceAll(RegExp(r'^[._]+'), '');
    if (trimmed.isEmpty) return 'file';
    return trimmed.length <= 80 ? trimmed : trimmed.substring(trimmed.length - 80);
  }

  static AttachmentKind _kindOf(String name) {
    final dot = name.lastIndexOf('.');
    if (dot < 0 || dot == name.length - 1) return AttachmentKind.file;
    final extension = name.substring(dot + 1).toLowerCase();
    return _imageExtensions.contains(extension)
        ? AttachmentKind.image
        : AttachmentKind.file;
  }
}
