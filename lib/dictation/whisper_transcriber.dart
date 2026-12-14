import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../runtime/proot_runtime.dart';
import '../runtime/runtime_layout.dart';

/// A dictation failure whose message is written for the user, shown as is.
class DictationException implements Exception {
  const DictationException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// The longest take worth waiting for. Past two minutes the round trip stops
/// being a faster way to compose a message.
const dictationMaxClip = Duration(seconds: 120);

/// Below this a take is a fumbled tap, not speech.
const dictationMinClip = Duration(milliseconds: 400);

/// whisper's tags for everything that is not a word: `[BLANK_AUDIO]`,
/// `[SILENCE]`, `[Music]`, `[Applause]`, `(silence)`, `*coughing*`.
final _soundTag = RegExp(r'\[[^\]]*\]|\([^)]*\)|\*[^*\n]+\*');

/// What a tag can be left with once it is gone: whitespace, or the full stop
/// whisper puts after `[BLANK_AUDIO]`.
final _tagRemainder = RegExp(r'''[\s.,!?;:…\-–—'"]+''');

/// A transcript made only of tags is a silent take that found no words, so it
/// reads as empty; a tag beside real words is left exactly as whisper wrote it.
String speechOnly(String transcript) =>
    transcript.replaceAll(_soundTag, '').replaceAll(_tagRemainder, '').isEmpty
    ? ''
    : transcript;

/// Turns a recorded WAV into text without leaving the phone.
abstract interface class Transcriber {
  /// False when the runtime does not carry whisper, so dictation can say so
  /// instead of recording audio nothing can read.
  bool get available;

  /// Transcribes [wavPath], deleting the WAV and its transcript on the way out,
  /// success or failure. [wavPath] must be inside the runtime workspace.
  Future<String> transcribe(String wavPath);

  /// Kills a run in flight; the pending [transcribe] then throws.
  Future<void> cancel();
}

/// whisper.cpp's CLI inside the PRoot guest.
///
/// The model is loaded per run: a persistent process would be faster, but it
/// would also hold ~60 MB of RAM in a phone that is running Pi at the same time.
class WhisperTranscriber implements Transcriber {
  WhisperTranscriber(
    this.layout, {
    this.timeout = const Duration(minutes: 3),
    @visibleForTesting List<String> Function(List<String> guestArgs)? command,
  }) : _command =
           command ??
           ((args) => [layout.proot, ...ProotRuntime(layout).wrap(args)]);

  /// Host paths, for the readiness check; the guest sees the same files under
  /// [guestCli] and [guestModel].
  final RuntimeLayout layout;

  /// A two-minute clip at four threads should take well under a minute. This is
  /// the point where the phone is hot and something has gone wrong.
  final Duration timeout;

  final List<String> Function(List<String> guestArgs) _command;

  Process? _process;

  static const guestCli = '/usr/local/bin/whisper-cli';
  static const guestModel = '/usr/local/lib/whisper/ggml-base.en-q5_1.bin';
  static const guestCpuBackend = '/usr/local/lib/whisper/libggml-cpu.so';

  /// Quiet enough to be an unplugged or muted microphone rather than a whisper.
  static const _silence = 0.002;

  @override
  bool get available => layout.hasWhisper;

  @override
  Future<String> transcribe(String wavPath) async {
    final stem = wavPath.endsWith('.wav')
        ? wavPath.substring(0, wavPath.length - 4)
        : wavPath;
    final transcript = File('$stem.txt');
    try {
      if (!available) {
        throw const DictationException(
          'Dictation needs the runtime. Install it in Settings › About › Runtime.',
        );
      }
      _inspect(wavPath);
      return await _run(wavPath, stem, transcript);
    } finally {
      for (final file in [File(wavPath), transcript]) {
        try {
          if (file.existsSync()) file.deleteSync();
        } on FileSystemException {
          // A take that cannot be deleted must not hide the transcript.
        }
      }
    }
  }

  @override
  Future<void> cancel() async {
    _process?.kill();
    _process = null;
  }

  Future<String> _run(String wavPath, String stem, File transcript) async {
    final guestWav = _guest(wavPath);
    final args = [
      guestCli,
      '-m',
      guestModel,
      '-f',
      guestWav,
      // Write the text beside the WAV and nothing else; -nt drops timestamps
      // because the composer wants the words, not a subtitle file.
      '-otxt',
      '-nt',
      '-l',
      'en',
      '-t',
      '4',
      '-of',
      _guest(stem),
    ];
    final command = _command(args);
    // PRoot binds the workspace into the guest, so its mount point and proot's
    // own temp dir have to exist before the first run.
    Directory(layout.tmpDir).createSync(recursive: true);
    Directory(layout.guestWorkspace).createSync(recursive: true);

    final Process process;
    try {
      process = await Process.start(
        command.first,
        command.skip(1).toList(),
        workingDirectory: layout.dataDir.path,
        environment: {
          ...ProotRuntime(layout).environment,
          // whisper-cli calls ggml_backend_load_all(), which only scans the
          // executable's directory and the working directory. The CPU backend
          // is in lib/whisper, and without it the model loads against zero
          // backends and initialization aborts.
          'GGML_BACKEND_PATH': guestCpuBackend,
        },
      );
    } on ProcessException catch (e) {
      throw DictationException('The runtime could not start: ${e.message}');
    }
    _process = process;

    // Both pipes must be read to the end: whisper writes its log to stderr, and
    // an unread pipe blocks the child before it can exit.
    final stderrText = process.stderr
        .transform(const Utf8Decoder(allowMalformed: true))
        .join();
    final stdoutDone = process.stdout.drain<void>();

    int code;
    try {
      code = await process.exitCode.timeout(timeout);
    } on TimeoutException {
      process.kill();
      throw const DictationException('Transcription took too long.');
    } finally {
      _process = null;
    }
    final errors = await stderrText;
    await stdoutDone;

    if (code != 0) {
      final tail = errors.trim().split('\n').last.trim();
      throw DictationException(
        tail.isEmpty
            ? 'Transcription failed (exit $code).'
            : 'Transcription failed: $tail',
      );
    }
    if (!transcript.existsSync()) {
      throw const DictationException('No speech was recognised.');
    }
    return transcript.readAsStringSync().trim();
  }

  /// The workspace is the one tree the guest and the app both see.
  String _guest(String hostPath) {
    final root = layout.workspace;
    if (!hostPath.startsWith('$root/')) {
      throw const DictationException('The recording is outside the workspace.');
    }
    return '/workspace${hostPath.substring(root.length)}';
  }

  /// Refuses audio before a model run: a missing, malformed, too short, too long
  /// or silent WAV would otherwise cost a process start and a model load to say
  /// the same thing.
  void _inspect(String path) {
    Uint8List bytes;
    try {
      bytes = File(path).readAsBytesSync();
    } on FileSystemException {
      throw const DictationException('The recording could not be read.');
    }
    if (bytes.length < 44 ||
        _tag(bytes, 0) != 'RIFF' ||
        _tag(bytes, 8) != 'WAVE') {
      throw const DictationException('The recording could not be read.');
    }

    var offset = 12;
    int? rate;
    int? dataStart;
    var dataSize = 0;
    var channels = 1;
    var bits = 16;
    while (offset + 8 <= bytes.length) {
      final id = _tag(bytes, offset);
      final size = ByteData.sublistView(
        bytes,
        offset + 4,
        offset + 8,
      ).getUint32(0, Endian.little);
      final body = offset + 8;
      if (id == 'fmt ' && size >= 16 && body + 16 <= bytes.length) {
        final format = ByteData.sublistView(bytes, body, body + 16);
        channels = format.getUint16(2, Endian.little);
        rate = format.getUint32(4, Endian.little);
        bits = format.getUint16(14, Endian.little);
      } else if (id == 'data') {
        dataStart = body;
        dataSize = size;
        break;
      }
      offset = body + size + (size.isOdd ? 1 : 0);
    }
    if (dataStart == null || rate == null || rate == 0 || channels == 0) {
      throw const DictationException('The recording could not be read.');
    }
    if (bits != 16) {
      throw const DictationException('The recording is not 16-bit audio.');
    }
    // whisper.cpp does not resample; a device that ignored the requested rate
    // would otherwise fail after loading the model.
    if (rate != 16000) {
      throw const DictationException('The recording is not 16 kHz audio.');
    }

    final length = math.min(dataSize, bytes.length - dataStart);
    final duration = Duration(
      microseconds: length * 1000000 ~/ (rate * channels * 2),
    );
    if (duration > dictationMaxClip) {
      throw const DictationException('Recordings are capped at two minutes.');
    }
    if (duration < dictationMinClip) {
      throw const DictationException('That was too short to transcribe.');
    }
    if (_peak(bytes, dataStart, length) < _silence) {
      throw const DictationException(
        'No audio was captured. Check the microphone and try again.',
      );
    }
  }

  static String _tag(Uint8List bytes, int offset) =>
      String.fromCharCodes(bytes, offset, offset + 4);

  /// Highest 16-bit sample, scaled to 0..1.
  static double _peak(Uint8List bytes, int start, int length) {
    var peak = 0;
    final end = start + length;
    for (var i = start; i + 1 < end; i += 2) {
      final raw = bytes[i] | (bytes[i + 1] << 8);
      final value = raw >= 0x8000 ? raw - 0x10000 : raw;
      final magnitude = value.abs();
      if (magnitude > peak) peak = magnitude;
    }
    return peak / 32768;
  }
}
