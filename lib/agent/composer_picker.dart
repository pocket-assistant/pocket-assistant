import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:image_picker/image_picker.dart';

import 'attachment.dart';
import 'attachment_intake.dart';

/// Supplies the composer's attachments.
///
/// An interface so a widget test never starts a camera or the system file
/// browser; the screen takes one in its constructor.
abstract interface class ComposerPicker {
  Future<Attachment?> takePhoto();
  Future<Attachment?> pickPhoto();
  Future<List<Attachment>> pickFiles();

  /// Why the last pick produced nothing, or null for a normal cancel.
  String? get lastError;
}

/// The real pickers. Every result goes through [AttachmentIntake], so what the
/// agent sees is always a file inside the workspace.
class DeviceComposerPicker implements ComposerPicker {
  DeviceComposerPicker({required this.intake, ImagePicker? images})
      : _images = images ?? ImagePicker();

  final AttachmentIntake intake;
  final ImagePicker _images;

  @override
  String? get lastError => intake.lastError;

  @override
  Future<Attachment?> takePhoto() => _one(ImageSource.camera);

  @override
  Future<Attachment?> pickPhoto() => _one(ImageSource.gallery);

  Future<Attachment?> _one(ImageSource source) async {
    intake.lastError = null;
    final picked = await _images.pickImage(source: source);
    if (picked == null) return null;
    return intake.take(File(picked.path), displayName: picked.name);
  }

  @override
  Future<List<Attachment>> pickFiles() async {
    intake.lastError = null;
    final files = await FilePicker.pickFiles();
    final picked = <Attachment>[];
    var total = 0;
    var skipped = false;
    for (final file in files) {
      if (picked.length >= AttachmentIntake.maxCount) {
        intake.lastError = 'Attach up to 10 files per message.';
        skipped = true;
        break;
      }
      final path = file.path;
      // Bytes-only results only happen on the web, which this app does not ship.
      if (path == null) {
        skipped = true;
        continue;
      }
      final length = File(path).lengthSync();
      if (length > 0 && total + length > AttachmentIntake.maxTurnBytes) {
        intake.lastError = 'Attach up to 50 MB per message.';
        skipped = true;
        continue;
      }
      final attachment = await intake.take(File(path), displayName: file.name);
      if (attachment == null) {
        skipped = true;
      } else {
        picked.add(attachment);
        total += attachment.bytes;
      }
    }
    if (skipped && intake.lastError == null) {
      intake.lastError = 'Some files were skipped; 10 files and 50 MB per message.';
    }
    return picked;
  }
}
