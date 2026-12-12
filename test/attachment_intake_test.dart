import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pocketassistant/agent/attachment.dart';
import 'package:pocketassistant/agent/attachment_intake.dart';

void main() {
  late Directory workspace;
  late AttachmentIntake intake;

  setUp(() {
    workspace = Directory.systemTemp.createTempSync('pocket-intake-');
    intake = AttachmentIntake(workspace: workspace);
  });

  tearDown(() => workspace.deleteSync(recursive: true));

  test('a picked file is copied into the workspace and named for the guest', () {
    final source = File('${workspace.path}/DCIM/IMG 0042.PNG')
      ..createSync(recursive: true)
      ..writeAsBytesSync(List<int>.filled(64, 7));

    final attachment = intake.take(source, displayName: 'IMG 0042.PNG');

    expect(attachment, isNotNull);
    final taken = attachment!;
    expect(taken.kind, AttachmentKind.image);
    expect(taken.bytes, 64);
    expect(taken.name, 'IMG 0042.PNG');
    expect(taken.guestPath, startsWith('/workspace/.pocket/attachments/'));
    expect(taken.guestPath, endsWith('-IMG_0042.PNG'));
    expect(File(taken.localPath).existsSync(), isTrue);
    expect(File(taken.localPath).lengthSync(), 64);

    // The guest path and the app copy are the same file under the mount.
    expect(
      taken.localPath,
      '${intake.directory.path}/${taken.guestPath.split('/').last}',
    );
  });

  test('a name that would be unsafe on either filesystem is sanitised', () {
    final source = File('${workspace.path}/weird')..writeAsBytesSync([1, 2, 3]);
    final taken = intake.take(source, displayName: '../../etc/pa ss wd?.txt');

    expect(taken, isNotNull);
    expect(taken!.guestPath, isNot(contains('..')));
    expect(taken.guestPath, endsWith('-ss_wd_.txt'));
    expect(taken.kind, AttachmentKind.file);
  });

  test('an empty, missing or oversized pick is refused rather than copied', () {
    expect(intake.take(File('${workspace.path}/nope.png')), isNull);

    final empty = File('${workspace.path}/empty.txt')..writeAsBytesSync([]);
    expect(intake.take(empty), isNull);

    final huge = File('${workspace.path}/huge.bin');
    huge.writeAsBytesSync(List<int>.filled(AttachmentIntake.maxBytes + 1, 0));
    expect(intake.take(huge), isNull);
    // Nothing was copied for any of them.
    expect(
      intake.directory.existsSync() ? intake.directory.listSync() : const <FileSystemEntity>[],
      isEmpty,
    );
  });

  test('the prompt puts the words first and one @ path per attachment', () {
    final attachment = Attachment(
      name: 'a.png',
      localPath: '/host/a.png',
      guestPath: '/workspace/.pocket/attachments/1-a.png',
      kind: AttachmentKind.image,
      bytes: 1,
    );

    expect(promptForTurn('look at this', [attachment]), 'look at this\n\n@/workspace/.pocket/attachments/1-a.png');
    expect(promptForTurn('  ', [attachment]), '@/workspace/.pocket/attachments/1-a.png');
    expect(promptForTurn('hello', const []), 'hello');
  });

  test('an attachment survives a json round trip, and junk does not', () {
    const attachment = Attachment(
      name: 'a.png',
      localPath: '/host/a.png',
      guestPath: '/workspace/.pocket/attachments/1-a.png',
      kind: AttachmentKind.image,
      bytes: 12,
    );

    final restored = Attachment.fromJson(attachment.toJson());
    expect(restored, isNotNull);
    expect(restored!.guestPath, attachment.guestPath);
    expect(restored.kind, AttachmentKind.image);
    expect(restored.bytes, 12);

    expect(Attachment.fromJson(null), isNull);
    expect(Attachment.fromJson('nope'), isNull);
    expect(Attachment.fromJson({'name': 'only'}), isNull);
  });
}
