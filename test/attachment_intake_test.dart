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

  test('a picked file is copied into the workspace and named for the guest', () async {
    final source = File('${workspace.path}/DCIM/IMG 0042.PNG')
      ..createSync(recursive: true)
      ..writeAsBytesSync(List<int>.filled(64, 7));

    final attachment = await intake.take(source, displayName: 'IMG 0042.PNG');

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

  test('a name that would be unsafe on either filesystem is sanitised', () async {
    final source = File('${workspace.path}/weird')..writeAsBytesSync([1, 2, 3]);
    final taken = await intake.take(source, displayName: '../../etc/pa ss wd?.txt');

    expect(taken, isNotNull);
    expect(taken!.guestPath, isNot(contains('..')));
    expect(taken.guestPath, endsWith('-pa_ss_wd_.txt'));
    expect(taken.kind, AttachmentKind.file);
  });

  test('two picks with the same name get distinct copies', () async {
    final source = File('${workspace.path}/same.txt')..writeAsStringSync('x');
    final first = await intake.take(source, displayName: 'same.txt');
    final second = await intake.take(source, displayName: 'same.txt');

    expect(first, isNotNull);
    expect(second, isNotNull);
    expect(first!.localPath, isNot(second!.localPath));
    expect(File(first.localPath).existsSync(), isTrue);
    expect(File(second.localPath).existsSync(), isTrue);
  });

  test('prune removes old unreferenced files and keeps referenced ones', () async {
    final keep = File('${intake.directory.path}/keep.png')
      ..createSync(recursive: true)
      ..writeAsBytesSync([1]);
    final old = File('${intake.directory.path}/old.png')
      ..createSync(recursive: true)
      ..writeAsBytesSync([1]);
    final young = File('${intake.directory.path}/young.png')
      ..createSync(recursive: true)
      ..writeAsBytesSync([1]);
    final oldAt = DateTime.now().subtract(const Duration(days: 2));
    keep.setLastModifiedSync(oldAt);
    old.setLastModifiedSync(oldAt);

    await intake.prune(keep: {keep.path});

    expect(keep.existsSync(), isTrue);
    expect(old.existsSync(), isFalse);
    expect(young.existsSync(), isTrue);
  });

  test('an empty, missing or oversized pick is refused rather than copied', () async {
    expect(await intake.take(File('${workspace.path}/nope.png')), isNull);

    final empty = File('${workspace.path}/empty.txt')..writeAsBytesSync([]);
    expect(await intake.take(empty), isNull);

    final huge = File('${workspace.path}/huge.bin');
    huge.writeAsBytesSync(List<int>.filled(AttachmentIntake.maxBytes + 1, 0));
    expect(await intake.take(huge), isNull);
    expect(intake.lastError, contains('25 MB'));
    // Nothing was copied for any of them.
    expect(
      intake.directory.existsSync() ? intake.directory.listSync() : const <FileSystemEntity>[],
      isEmpty,
    );
  });

  test('the prompt puts the words first and one path per attachment', () {
    final attachment = Attachment(
      name: 'a.png',
      localPath: '/host/a.png',
      guestPath: '/workspace/.pocket/attachments/1-a.png',
      kind: AttachmentKind.image,
      bytes: 1,
    );

    final prompt = promptForTurn('look at this', [attachment]);
    expect(prompt, startsWith('look at this\n'));
    expect(prompt, contains('Attached files (open them with the read tool):'));
    expect(prompt, contains('- /workspace/.pocket/attachments/1-a.png'));
    expect(promptForTurn('  ', [attachment]), contains('/workspace/.pocket/attachments/1-a.png'));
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
