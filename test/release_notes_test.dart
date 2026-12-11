import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pocketassistant/update/release_notes.dart';

const _notes = ReleaseNotes(
  version: '0.8.0',
  title: 'Pocket Assistant 0.8.0',
  body: '## Home\n\n- Faster refresh.',
);

void main() {
  late Directory data;

  setUp(() => data = Directory.systemTemp.createTempSync('changelog-'));
  tearDown(() => data.deleteSync(recursive: true));

  test('the first run of a version shows its notes once', () async {
    final store = ReleaseNotesStore(
      dataDir: data,
      version: '0.8.0',
      fetch: (version) async => _notes,
    );

    expect(await store.takeUnseen(), _notes);
    expect(await store.takeUnseen(), isNull);
    expect(
      File('${data.path}/changelog.json').readAsStringSync(),
      contains('0.8.0'),
    );
  });

  test('a failed fetch is retried on the next launch', () async {
    var calls = 0;
    final store = ReleaseNotesStore(
      dataDir: data,
      version: '0.8.0',
      fetch: (version) async {
        calls++;
        return calls == 1 ? null : _notes;
      },
    );

    expect(await store.takeUnseen(), isNull);
    expect(await store.takeUnseen(), _notes);
    expect(calls, 2);
  });
}