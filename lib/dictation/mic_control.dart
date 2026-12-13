import 'dart:async';

import 'package:flutter/material.dart';

import '../theme/tokens.dart';
import 'dictation_controller.dart';

/// The composer's dictation button, shared by Chat and Tasks. Idle: a mic.
/// Listening: elapsed and stop. Transcribing: elapsed and cancel. It never
/// sends anything.
class MicControl extends StatelessWidget {
  const MicControl({
    required this.dictation,
    required this.idleHidden,
    this.prefix = 'chat',
    super.key,
  });

  final DictationController dictation;

  /// Text in the field or a running turn hides the idle mic.
  final bool idleHidden;

  /// The test keys are `<prefix>-mic`, `<prefix>-mic-stop` and
  /// `<prefix>-mic-cancel`.
  final String prefix;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: dictation,
      builder: (context, _) {
        final phase = dictation.phase;
        if (phase == DictationPhase.idle) {
          if (idleHidden) return const SizedBox.shrink();
          return Padding(
            padding: const EdgeInsets.only(right: 8),
            child: Semantics(
              button: true,
              label: 'Dictate',
              child: GestureDetector(
                key: Key('$prefix-mic'),
                onTap: () => unawaited(dictation.start()),
                child: Container(
                  width: 36,
                  height: 36,
                  decoration: const BoxDecoration(
                    color: Pd.accentSoft,
                    shape: BoxShape.circle,
                  ),
                  child: const Icon(Icons.mic_none, size: 20, color: Pd.ink),
                ),
              ),
            ),
          );
        }
        final transcribing = phase == DictationPhase.transcribing;
        return Padding(
          padding: const EdgeInsets.only(right: 8),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                _clock(dictation.elapsed),
                style: const TextStyle(fontSize: 12, color: Pd.muted),
              ),
              const SizedBox(width: 6),
              Semantics(
                button: true,
                label: transcribing ? 'Cancel transcription' : 'Stop dictation',
                child: GestureDetector(
                  key: Key('$prefix-mic-${transcribing ? 'cancel' : 'stop'}'),
                  onTap: () => unawaited(
                    transcribing ? dictation.cancel() : dictation.stop(),
                  ),
                  child: Container(
                    width: 36,
                    height: 36,
                    decoration: const BoxDecoration(
                      color: Pd.accentSoft,
                      shape: BoxShape.circle,
                    ),
                    child: Icon(
                      transcribing ? Icons.close : Icons.stop,
                      size: 18,
                      color: transcribing ? Pd.muted : Pd.accentInk,
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  static String _clock(Duration elapsed) {
    final seconds = elapsed.inSeconds;
    return '${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')}';
  }
}
