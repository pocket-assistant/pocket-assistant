import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';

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

  /// Per-message budget across all attachments.
  static const maxTurnBytes = 50 * 1024 * 1024;

  /// More chips than this stop being a composer.
  static const maxCount = 10;

  /// Why the last [take] returned null, for the composer's snackbar.
  String? lastError;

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
  Future<Attachment?> take(File source, {String? displayName}) async {
    lastError = null;
    try {
      if (!source.existsSync()) {
        lastError = 'That file could not be found.';
        return null;
      }
      final bytes = source.lengthSync();
      if (bytes <= 0) {
        lastError = 'That file is empty.';
        return null;
      }
      if (bytes > maxBytes) {
        lastError = 'Files must be 25 MB or smaller.';
        return null;
      }

      final original = _basename(
        (displayName == null || displayName.trim().isEmpty)
            ? source.path
            : displayName.trim(),
      );
      final safe = _sanitise(original);
      directory.createSync(recursive: true);

      var stamp = DateTime.now().microsecondsSinceEpoch;
      var copy = File('${directory.path}/$stamp-$safe');
      while (copy.existsSync()) {
        stamp++;
        copy = File('${directory.path}/$stamp-$safe');
      }
      // Off the UI thread: a 25 MB copy is visible if it blocks.
      await source.copy(copy.path);

      var local = copy;
      var size = bytes;
      var guestName = copy.uri.pathSegments.last;
      if (_kindOf(safe) == AttachmentKind.image) {
        // Pi reads images with a small size budget and the guest has no image
        // tooling, so shrink here. A failed decode keeps the original.
        final shrunk = await shrinkImage(await local.readAsBytes());
        if (shrunk != null) {
          final png = File('${directory.path}/$stamp-image.png')
            ..writeAsBytesSync(shrunk);
          local.deleteSync();
          local = png;
          size = shrunk.length;
          guestName = png.uri.pathSegments.last;
        }
      }

      return Attachment(
        name: original,
        localPath: local.path,
        guestPath: '$guestRoot/.pocket/attachments/$guestName',
        kind: _kindOf(safe),
        bytes: size,
      );
    } catch (_) {
      // A failed copy is one missing attachment, not a broken composer.
      lastError = 'That file could not be attached.';
      return null;
    }
  }

  /// Deletes old files the current transcript no longer references. Files in
  /// [keep] stay even if they are old, so an image in a kept bubble never
  /// disappears; a day's grace protects a pick the transcript has not saved yet.
  Future<void> prune({
    required Set<String> keep,
    Duration minAge = const Duration(days: 1),
  }) async {
    final dir = directory;
    if (!dir.existsSync()) return;
    final cutoff = DateTime.now().subtract(minAge);
    for (final entity in dir.listSync()) {
      if (entity is! File || keep.contains(entity.path)) continue;
      try {
        if (entity.statSync().modified.isBefore(cutoff)) entity.deleteSync();
      } catch (_) {
        // A file in use is one orphan to retry later.
      }
    }
  }

  /// Re-encodes an image as a PNG no larger than [maxBytes], stepping the
  /// longest side down until it fits. Null means "leave the original alone".
  @visibleForTesting
  static Future<List<int>?> shrinkImage(
    List<int> bytes, {
    int maxBytes = 200 * 1024,
  }) async {
    ui.Image? image;
    try {
      final codec = await ui.instantiateImageCodec(Uint8List.fromList(bytes));
      image = (await codec.getNextFrame()).image;
      for (final side in const [512, 384, 256, 192]) {
        final longest = image.width > image.height ? image.width : image.height;
        final scale = side / longest;
        final width = (image.width * scale).round().clamp(1, side);
        final height = (image.height * scale).round().clamp(1, side);
        final recorder = ui.PictureRecorder();
        ui.Canvas(recorder).drawImageRect(
          image,
          ui.Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
          ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
          ui.Paint()..filterQuality = ui.FilterQuality.medium,
        );
        final scaled = await recorder.endRecording().toImage(width, height);
        final data = await scaled.toByteData(format: ui.ImageByteFormat.png);
        scaled.dispose();
        if (data != null && data.lengthInBytes <= maxBytes) {
          return data.buffer.asUint8List();
        }
      }
    } catch (e) {
      debugPrint('intake: could not shrink image: $e');
    } finally {
      image?.dispose();
    }
    return null;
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
