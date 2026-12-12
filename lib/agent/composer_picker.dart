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
}

/// The real pickers. Every result goes through [AttachmentIntake], so what the
/// agent sees is always a file inside the workspace.
class DeviceComposerPicker implements ComposerPicker {
  DeviceComposerPicker({required AttachmentIntake intake, ImagePicker? images})
      : _intake = intake,
        _images = images ?? ImagePicker();

  final AttachmentIntake _intake;
  final ImagePicker _images;

  @override
  Future<Attachment?> takePhoto() => _one(ImageSource.camera);

  @override
  Future<Attachment?> pickPhoto() => _one(ImageSource.gallery);

  Future<Attachment?> _one(ImageSource source) async {
    final picked = await _images.pickImage(source: source);
    if (picked == null) return null;
    return _intake.take(File(picked.path), displayName: picked.name);
  }

  @override
  Future<List<Attachment>> pickFiles() async {
    final result = await FilePicker.platform.pickFiles(allowMultiple: true);
    final picked = <Attachment>[];
    if (result == null) return picked;
    for (final file in result.files) {
      final path = file.path;
      // Bytes-only results only happen on the web, which this app does not ship.
      if (path == null) continue;
      final attachment = _intake.take(File(path), displayName: file.name);
      if (attachment != null) picked.add(attachment);
    }
    return picked;
  }
}
