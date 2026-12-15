import 'dart:async';

import 'package:flutter/material.dart';

import '../approvals/approval_controller.dart';
import '../theme/tokens.dart';

/// The app-owned approval card that sits above the Chat composer.
class ApprovalCard extends StatelessWidget {
  const ApprovalCard({required this.controller, super.key});

  final ApprovalController controller;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final request = controller.current;
        if (request == null) return const SizedBox.shrink();
        final waiting = controller.pending.length;
        final script = request.scriptExcerpt;
        final reason = request.reason;
        return Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 6),
          child: Container(
            key: const Key('approval-card'),
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 8),
            decoration: BoxDecoration(
              color: Pd.surface,
              borderRadius: BorderRadius.circular(Pd.radiusCard),
              border: Border.all(color: Pd.hairline),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Icon(
                      Icons.shield_outlined,
                      size: 15,
                      color: Pd.accentInk,
                    ),
                    const SizedBox(width: 6),
                    const Expanded(
                      child: Text(
                        'Approval needed',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w500,
                          color: Pd.accentInk,
                        ),
                      ),
                    ),
                    if (waiting > 1)
                      Text(
                        '1 of $waiting waiting',
                        style: const TextStyle(fontSize: 11, color: Pd.muted),
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  request.tool,
                  style: const TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w500,
                    color: Pd.ink,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  request.argsPreview,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 12,
                    height: 1.4,
                    color: Pd.muted,
                  ),
                ),
                if (script != null && script.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: Pd.surfaceTint,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: Pd.hairline),
                    ),
                    child: Text(
                      script,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 11,
                        height: 1.45,
                        fontFamily: 'monospace',
                        color: Pd.ink,
                      ),
                    ),
                  ),
                ],
                if (reason != null && reason.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Text(
                    reason,
                    style: const TextStyle(
                      fontSize: 12,
                      height: 1.4,
                      color: Pd.accentInk,
                    ),
                  ),
                ],
                const SizedBox(height: 4),
                Wrap(
                  alignment: WrapAlignment.end,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 4,
                  children: [
                    TextButton(
                      key: const Key('approval-deny'),
                      onPressed: () => controller.cancelIds([request.id]),
                      child: const Text(
                        'Deny',
                        style: TextStyle(fontSize: 12.5, color: Pd.ink),
                      ),
                    ),
                    TextButton(
                      key: const Key('approval-always'),
                      onPressed: () =>
                          unawaited(controller.alwaysAllow(request.id)),
                      child: const Text(
                        'Always allow',
                        style: TextStyle(fontSize: 12.5, color: Pd.accentInk),
                      ),
                    ),
                    FilledButton(
                      key: const Key('approval-allow'),
                      style: FilledButton.styleFrom(
                        backgroundColor: Pd.accent,
                        visualDensity: VisualDensity.compact,
                      ),
                      onPressed: () => controller.allow(request.id),
                      child: const Text(
                        'Allow',
                        style: TextStyle(fontSize: 12.5),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
