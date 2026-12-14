import 'dart:async';

import 'package:flutter/material.dart';

import '../approvals/approval_types.dart';
import '../approvals/permission_store.dart';
import '../theme/tokens.dart';
import '../widgets/empty_state.dart';

/// Lists the scoped Always allow rules and lets the user revoke one.
class PermissionsScreen extends StatelessWidget {
  const PermissionsScreen({required this.rules, super.key});

  final PermissionStore rules;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Pd.canvas,
      body: SafeArea(
        child: ListenableBuilder(
          listenable: rules,
          builder: (context, _) {
            final list = rules.rules;
            return Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(4, 8, 16, 12),
                  child: Row(
                    children: [
                      IconButton(
                        onPressed: () => Navigator.of(context).maybePop(),
                        icon: const Icon(Icons.chevron_left, color: Pd.ink),
                      ),
                      const Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Permissions',
                            style: TextStyle(
                              fontSize: 17,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                          Text(
                            'remembered approval rules',
                            style: TextStyle(
                              fontSize: 11.5,
                              color: Pd.muted,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1, color: Pd.hairline),
                Expanded(
                  child: list.isEmpty
                      ? const Padding(
                          padding: EdgeInsets.fromLTRB(16, 24, 16, 24),
                          child: EmptyState(
                            icon: Icons.key_outlined,
                            title: 'No remembered permissions',
                            body:
                                'When you pick Always allow on an approval card, the rule appears here. Delete one and Chief asks again next time.',
                          ),
                        )
                      : ListView(
                          padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
                          children: [
                            const Text(
                              'These rules let Chief skip the approval card for matching calls. Delete one and Chief asks again next time.',
                              style: TextStyle(
                                fontSize: 12.5,
                                height: 1.45,
                                color: Pd.muted,
                              ),
                            ),
                            const SizedBox(height: 16),
                            Container(
                              decoration: BoxDecoration(
                                color: Pd.surface,
                                borderRadius: BorderRadius.circular(14),
                                border: Border.all(color: Pd.hairline),
                              ),
                              child: Column(
                                children: [
                                  for (var i = 0; i < list.length; i++) ...[
                                    if (i > 0)
                                      const Divider(
                                        height: 1,
                                        indent: 14,
                                        endIndent: 14,
                                        color: Pd.hairline,
                                      ),
                                    _RuleRow(
                                      rule: list[i],
                                      onDelete: () => rules.remove(list[i].id),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ],
                        ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _RuleRow extends StatelessWidget {
  const _RuleRow({required this.rule, required this.onDelete});

  final ApprovalRule rule;
  final Future<void> Function() onDelete;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 8, 4, 8),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  rule.label,
                  style: const TextStyle(fontSize: 13.5, color: Pd.ink),
                ),
                const SizedBox(height: 2),
                Text(
                  '${rule.tool} · ${rule.scope}',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 11.5, color: Pd.muted),
                ),
              ],
            ),
          ),
          IconButton(
            key: Key('permission-delete-${rule.id}'),
            tooltip: 'Delete rule',
            onPressed: () => unawaited(onDelete()),
            icon: const Icon(Icons.delete_outline, size: 20, color: Pd.muted),
          ),
        ],
      ),
    );
  }
}
