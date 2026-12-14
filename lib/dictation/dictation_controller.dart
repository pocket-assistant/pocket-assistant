import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'composer_recorder.dart';
import 'whisper_transcriber.dart';

/// The composer's dictation seam: the recorder and the transcriber. Both are
/// interfaces, so a widget test never opens a microphone or runs a model.
class Dictation {
  Dictation({required this.recorder, required this.transcriber});

  final ComposerRecorder recorder;
  final Transcriber transcriber;
}

enum DictationPhase { idle, listening, transcribing }

/// One dictation, from microphone permission to text in the field.
///
/// It owns the state machine Chat renders, and the take file. The result is
/// handed to [onTranscript]; nothing here sends a message.
class DictationController extends ChangeNotifier {
  DictationController({
    required Dictation dictation,
    required this.directory,
    required this.onTranscript,
    required this.onNote,
  }) : _recorder = dictation.recorder,
       _transcriber = dictation.transcriber;

  final ComposerRecorder _recorder;
  final Transcriber _transcriber;

  /// Host side of the workspace: the guest only sees files under it, and the
  /// transcriber needs both views.
  final String directory;

  final void Function(String text) onTranscript;

  /// A refusal the user can act on, for one snackbar.
  final void Function(String message) onNote;

  DictationPhase _phase = DictationPhase.idle;
  Duration _elapsed = Duration.zero;
  DateTime? _since;
  Timer? _ticker;
  File? _take;

  /// Bumped by every start, cancel and dispose. A late result from an earlier
  /// take is dropped instead of landing in a newer field.
  int _run = 0;

  DictationPhase get phase => _phase;
  Duration get elapsed => _elapsed;

  /// Starts a take, refusing before the microphone opens when it cannot end well.
  Future<void> start() async {
    if (_phase != DictationPhase.idle) return;
    ++_run;
    if (!_transcriber.available) {
      onNote(
        'Dictation needs the runtime. Install it in Settings › About › Runtime.',
      );
      return;
    }
    var allowed = false;
    try {
      allowed = await _recorder.ensurePermission();
    } catch (e) {
      debugPrint('dictation: permission check failed: $e');
    }
    if (!allowed) {
      onNote('Microphone access is off for Pocket Assistant.');
      return;
    }

    final take = File(
      '$directory/take-${DateTime.now().millisecondsSinceEpoch}.wav',
    );
    try {
      take.parent.createSync(recursive: true);
      await _recorder.start(take.path);
    } catch (e) {
      debugPrint('dictation: start failed: $e');
      _discard(take);
      onNote('Recording could not start.');
      return;
    }
    _take = take;
    _phase = DictationPhase.listening;
    _since = DateTime.now();
    _elapsed = Duration.zero;
    _ticker = Timer.periodic(const Duration(seconds: 1), _tick);
    notifyListeners();
  }

  /// Ends the take and transcribes it. A no-op unless listening.
  Future<void> stop() async {
    if (_phase != DictationPhase.listening) return;
    final run = ++_run;
    // Transcribing from here on: a second tap on stop must not close the mic
    // twice while the first one is still in flight.
    _phase = DictationPhase.transcribing;
    _since = DateTime.now();
    _elapsed = Duration.zero;
    _ticker?.cancel();
    _ticker = Timer.periodic(const Duration(seconds: 1), _tick);
    notifyListeners();

    String? wav;
    try {
      wav = await _recorder.stop();
    } catch (e) {
      debugPrint('dictation: stop failed: $e');
    }
    // The mic was closed by a cancel while stop was in flight.
    if (run != _run) return;
    if (wav == null) {
      _discard(_take);
      onNote('Nothing was recorded.');
      _reset(run);
      return;
    }

    try {
      final text = speechOnly((await _transcriber.transcribe(wav)).trim());
      if (run != _run) return;
      if (text.isEmpty) {
        onNote('No speech was recognised.');
      } else {
        onTranscript(text);
      }
    } on DictationException catch (e) {
      if (run == _run) onNote(e.message);
    } catch (e) {
      debugPrint('dictation: transcribe failed: $e');
      if (run == _run) onNote('Transcription failed.');
    } finally {
      _reset(run);
    }
  }

  /// Throws the take away, recording or transcribing.
  Future<void> cancel() async {
    if (_phase == DictationPhase.idle) return;
    final was = _phase;
    ++_run;
    _ticker?.cancel();
    _ticker = null;
    _phase = DictationPhase.idle;
    _elapsed = Duration.zero;
    _since = null;
    notifyListeners();

    final take = _take;
    _take = null;
    try {
      if (was == DictationPhase.listening) await _recorder.cancel();
      if (was == DictationPhase.transcribing) await _transcriber.cancel();
    } catch (e) {
      debugPrint('dictation: cancel failed: $e');
    } finally {
      _discard(take);
    }
  }

  void _tick(Timer _) {
    final since = _since;
    if (since == null) return;
    _elapsed = DateTime.now().difference(since);
    // A full take is still transcribed: the user said something worth keeping,
    // and stopping here is kinder than a two-minute wait and a refusal.
    if (_phase == DictationPhase.listening && _elapsed >= dictationMaxClip) {
      unawaited(stop());
      return;
    }
    notifyListeners();
  }

  void _reset(int run) {
    if (run != _run) return;
    _ticker?.cancel();
    _ticker = null;
    _take = null;
    _phase = DictationPhase.idle;
    _elapsed = Duration.zero;
    _since = null;
    notifyListeners();
  }

  void _discard(File? take) {
    if (take == null) return;
    try {
      if (take.existsSync()) take.deleteSync();
    } on FileSystemException {
      // One take, already refused; not worth a second error.
    }
  }

  @override
  void dispose() {
    ++_run;
    _ticker?.cancel();
    // A screen that goes away mid-take must not leave the microphone open or a
    // stray WAV behind.
    unawaited(_recorder.cancel());
    unawaited(_recorder.dispose());
    _discard(_take);
    _take = null;
    super.dispose();
  }
}
