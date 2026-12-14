import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pocketassistant/dictation/whisper_transcriber.dart';
import 'package:pocketassistant/runtime/runtime_layout.dart';

/// A 16 kHz mono 16-bit WAV, the shape DeviceComposerRecorder writes. A square
/// wave at [amplitude] stands in for speech; 0 is a muted microphone.
Uint8List wav({
  int milliseconds = 1000,
  int amplitude = 8000,
  int sampleRate = 16000,
}) {
  final frames = sampleRate * milliseconds ~/ 1000;
  final bytes = ByteData(44 + frames * 2);
  void tag(int at, String id) {
    for (var i = 0; i < 4; i++) {
      bytes.setUint8(at + i, id.codeUnitAt(i));
    }
  }

  tag(0, 'RIFF');
  bytes.setUint32(4, 36 + frames * 2, Endian.little);
  tag(8, 'WAVE');
  tag(12, 'fmt ');
  bytes.setUint32(16, 16, Endian.little);
  bytes.setUint16(20, 1, Endian.little);
  bytes.setUint16(22, 1, Endian.little);
  bytes.setUint32(24, sampleRate, Endian.little);
  bytes.setUint32(28, sampleRate * 2, Endian.little);
  bytes.setUint16(32, 2, Endian.little);
  bytes.setUint16(34, 16, Endian.little);
  tag(36, 'data');
  bytes.setUint32(40, frames * 2, Endian.little);
  for (var i = 0; i < frames; i++) {
    bytes.setInt16(
      44 + i * 2,
      i.isEven ? amplitude : -amplitude,
      Endian.little,
    );
  }
  return bytes.buffer.asUint8List();
}

void main() {
  late Directory data;
  late RuntimeLayout layout;
  late File take;
  late File log;
  late File env;

  setUp(() {
    data = Directory.systemTemp.createTempSync('whisper_transcriber_');
    layout = RuntimeLayout(
      dataDir: data,
      nativeLibraryDir: '${data.path}/libs',
    );
    // Ready: the app only checks that these two files exist; the CLI is never
    // executed from here because the command seam below replaces it.
    for (final file in [File(layout.whisper), File(layout.whisperModel)]) {
      file.parent.createSync(recursive: true);
      file.writeAsStringSync('');
    }
    take = File('${layout.workspace}/.pocket/dictation/take.wav');
    take.parent.createSync(recursive: true);
    log = File('${data.path}/argv.log');
    env = File('${data.path}/env.log');
  });

  tearDown(() => data.deleteSync(recursive: true));

  /// A whisper-cli stand-in: it sees the guest argv, and maps the guest output
  /// stem back to the host workspace the way PRoot's bind mount does.
  Future<WhisperTranscriber> transcriber(
    String body, {
    Duration timeout = const Duration(seconds: 5),
  }) async {
    final script = File('${data.path}/whisper-cli.sh');
    await script.writeAsString('''
#!/bin/sh
printf '%s\\n' "\$@" > '${log.path}'
printf '%s\\n' "\$GGML_BACKEND_PATH" > '${env.path}'
out=""
while [ \$# -gt 0 ]; do
  case "\$1" in
    -of) shift; out="\$1" ;;
  esac
  shift
done
host="${layout.workspace}\${out#/workspace}"
$body
''');
    await Process.run('chmod', ['+x', script.path]);
    return WhisperTranscriber(
      layout,
      timeout: timeout,
      command: (args) => [script.path, ...args.skip(1)],
    );
  }

  List<String> argv() => log.readAsLinesSync();

  Matcher refused(String message) => throwsA(
    isA<DictationException>().having(
      (e) => e.message,
      'message',
      contains(message),
    ),
  );

  test('a transcript of only sound tags is no speech', () {
    for (final tag in [
      '[BLANK_AUDIO]',
      '[SILENCE]',
      '[Music]',
      '[Applause]',
      '(silence)',
      '*coughing*',
      '*laughs*',
      '*sighs*',
      ' [BLANK_AUDIO] ',
      '[BLANK_AUDIO].',
      '(silence) [BLANK_AUDIO]',
      '*coughing* *sighs*',
    ]) {
      expect(speechOnly(tag), isEmpty, reason: tag);
    }
  });

  test('a tag beside real words is left as whisper wrote it', () {
    for (final text in [
      'hello there',
      'hello there [BLANK_AUDIO]',
      '[Music] play something',
      'ask (quietly) for a coffee',
      '2 * 3 * 4',
      'the laughing cow',
    ]) {
      expect(speechOnly(text), text, reason: text);
    }
  });

  test(
    'speaks to whisper-cli with guest paths and returns the transcript',
    () async {
      await take.writeAsBytes(wav());
      final whisper = await transcriber(
        "printf ' hello there. how are you?\\n' > \"\$host.txt\"",
      );

      expect(await whisper.transcribe(take.path), 'hello there. how are you?');

      expect(argv(), [
        '-m',
        '/usr/local/lib/whisper/ggml-base.en-q5_1.bin',
        '-f',
        '/workspace/.pocket/dictation/take.wav',
        '-otxt',
        '-nt',
        '-l',
        'en',
        '-t',
        '4',
        '-of',
        '/workspace/.pocket/dictation/take',
      ]);
      // ggml's backend loader does not scan lib/whisper on its own; without
      // this the CLI loads the model and then aborts on zero backends.
      expect(
        env.readAsStringSync().trim(),
        '/usr/local/lib/whisper/libggml-cpu.so',
      );
      // The take and its text are one-shot; nothing is kept in the workspace.
      expect(take.existsSync(), isFalse);
      expect(File('${take.path}.txt').existsSync(), isFalse);
    },
  );

  test('a failed run reports the CLI line and still cleans up', () async {
    await take.writeAsBytes(wav());
    final whisper = await transcriber('''
printf 'error: failed to load model from ...\\n' >&2
exit 1
''');

    await expectLater(
      whisper.transcribe(take.path),
      refused('failed to load model'),
    );
    expect(take.existsSync(), isFalse);
    expect(File('${take.path}.txt').existsSync(), isFalse);
  });

  test('a CLI that hangs is killed at the timeout', () async {
    await take.writeAsBytes(wav());
    final whisper = await transcriber(
      'sleep 2',
      timeout: const Duration(milliseconds: 300),
    );

    final started = DateTime.now();
    await expectLater(whisper.transcribe(take.path), refused('took too long'));
    expect(
      DateTime.now().difference(started),
      lessThan(const Duration(seconds: 5)),
    );
    expect(take.existsSync(), isFalse);
  });

  test('cancel kills the run in flight', () async {
    await take.writeAsBytes(wav());
    final marker = File('${data.path}/running');
    final whisper = await transcriber('''
: > '${marker.path}'
sleep 2
''');

    final result = whisper.transcribe(take.path);
    for (var i = 0; i < 200 && !marker.existsSync(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(marker.existsSync(), isTrue);

    await whisper.cancel();
    await expectLater(result, throwsA(isA<DictationException>()));
    expect(take.existsSync(), isFalse);
  });

  test('short and silent takes never start the CLI', () async {
    final whisper = await transcriber("printf 'never' > '${log.path}'");

    await take.writeAsBytes(wav(milliseconds: 100));
    await expectLater(whisper.transcribe(take.path), refused('too short'));
    expect(take.existsSync(), isFalse);

    await take.writeAsBytes(wav(amplitude: 0));
    await expectLater(whisper.transcribe(take.path), refused('No audio'));
    expect(take.existsSync(), isFalse);

    // A device that ignored the requested rate: whisper.cpp cannot resample.
    await take.writeAsBytes(wav(sampleRate: 48000));
    await expectLater(whisper.transcribe(take.path), refused('16 kHz'));
    expect(take.existsSync(), isFalse);

    expect(log.existsSync(), isFalse);
  });

  test('a take past the cap is refused before the CLI', () async {
    await take.writeAsBytes(wav(milliseconds: 121000));
    final whisper = await transcriber("printf 'never' > '${log.path}'");

    await expectLater(whisper.transcribe(take.path), refused('capped'));
    expect(take.existsSync(), isFalse);
    expect(log.existsSync(), isFalse);
  });

  test(
    'no whisper in the runtime refuses without starting a process',
    () async {
      File(layout.whisperModel).deleteSync();
      await take.writeAsBytes(wav());
      final whisper = await transcriber("printf 'never' > '${log.path}'");

      expect(whisper.available, isFalse);
      await expectLater(
        whisper.transcribe(take.path),
        refused('needs the runtime'),
      );
      expect(log.existsSync(), isFalse);
    },
  );
}
