import 'package:record/record.dart';

/// Captures one dictation take.
///
/// An interface so a widget test never opens the microphone; Chat takes one in
/// its dictation seam.
abstract interface class ComposerRecorder {
  /// Asks for the microphone when it has not been granted yet.
  Future<bool> ensurePermission();

  /// Starts writing a 16 kHz mono 16-bit WAV to [path].
  Future<void> start(String path);

  /// Stops the take and returns the file written, or null when none was.
  Future<String?> stop();

  /// Stops and discards the take.
  Future<void> cancel();

  /// Input loudness in dBFS, for a level meter: negative, 0 is full scale.
  Stream<double> get levels;

  Future<void> dispose();
}

/// The real recorder. `record` writes the WAV itself, so whisper.cpp gets PCM
/// it can read without a decoder on the phone.
class DeviceComposerRecorder implements ComposerRecorder {
  DeviceComposerRecorder({AudioRecorder? recorder})
    : _recorder = recorder ?? AudioRecorder();

  final AudioRecorder _recorder;

  /// whisper.cpp only accepts 16 kHz mono 16-bit; anything else is refused by
  /// the transcriber before a model run.
  static const config = RecordConfig(
    encoder: AudioEncoder.wav,
    sampleRate: 16000,
    numChannels: 1,
  );

  @override
  Future<bool> ensurePermission() => _recorder.hasPermission();

  @override
  Future<void> start(String path) => _recorder.start(config, path: path);

  @override
  Future<String?> stop() => _recorder.stop();

  @override
  Future<void> cancel() => _recorder.cancel();

  @override
  Stream<double> get levels => _recorder
      .onAmplitudeChanged(const Duration(milliseconds: 250))
      .map((amplitude) => amplitude.current);

  @override
  Future<void> dispose() => _recorder.dispose();
}
