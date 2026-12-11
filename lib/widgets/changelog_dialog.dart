import 'package:flutter/material.dart';
import 'package:gpt_markdown/gpt_markdown.dart';

import '../theme/tokens.dart';
import '../update/release_notes.dart';

/// The release notes, rendered from the GitHub release body. Shown once after
/// the installed version changes; never on every launch.
class ChangelogDialog extends StatelessWidget {
  const ChangelogDialog({required this.notes, super.key});

  final ReleaseNotes notes;

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: Pd.canvas,
      insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 48),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.72),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 20, 20, 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    "What's new",
                    style: TextStyle(fontSize: 20, fontWeight: FontWeight.w500, color: Pd.ink),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    notes.title,
                    style: const TextStyle(fontSize: 12, color: Pd.muted),
                  ),
                ],
              ),
            ),
            const Divider(height: 1, color: Pd.hairline),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(20, 14, 20, 18),
                child: GptMarkdown(
                  notes.body,
                  style: const TextStyle(fontSize: 13, height: 1.5, color: Pd.ink),
                ),
              ),
            ),
            const Divider(height: 1, color: Pd.hairline),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
              child: Align(
                alignment: Alignment.centerRight,
                child: FilledButton(
                  onPressed: () => Navigator.of(context).maybePop(),
                  style: FilledButton.styleFrom(
                    backgroundColor: Pd.accent,
                    foregroundColor: Colors.white,
                  ),
                  child: const Text('Got it'),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}