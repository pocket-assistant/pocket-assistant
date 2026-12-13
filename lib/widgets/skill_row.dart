import 'package:flutter/material.dart';

import '../skills/skill_store.dart';
import '../theme/tokens.dart';

/// One skill in the Skills and Browse lists. The tint and icon are part of the
/// design's visual grouping, not semantic.
class SkillRow extends StatelessWidget {
  const SkillRow({
    required this.skill,
    required this.enabled,
    required this.onChanged,
    this.locked = false,
    this.onTap,
    super.key,
  });

  final Skill skill;
  final bool enabled;
  final ValueChanged<bool> onChanged;

  /// Built-in skills are part of the design contract, not a preference.
  final bool locked;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final badge = _badge(skill.icon);
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
        child: Row(
          children: [
            Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(
                color: badge.background,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Icon(badge.icon, size: 20, color: badge.foreground),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(skill.name, style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w500)),
                  const SizedBox(height: 2),
                  Text(
                    skill.description,
                    maxLines: skill.bundled ? null : 3,
                    overflow: skill.bundled ? TextOverflow.clip : TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 11, height: 1.35, color: Pd.muted),
                  ),
                ],
              ),
            ),
            if (locked)
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 12),
                child: Icon(Icons.lock_outline, size: 16, color: Pd.faint),
              )
            else
              Switch(
                value: enabled,
                onChanged: onChanged,
                thumbColor: const WidgetStatePropertyAll(Colors.white),
                trackColor: WidgetStateProperty.resolveWith(
                  (states) => states.contains(WidgetState.selected) ? Pd.accent : Pd.sand,
                ),
                trackOutlineColor: const WidgetStatePropertyAll(Colors.transparent),
              ),
          ],
        ),
      ),
    );
  }

  static ({IconData icon, Color background, Color foreground}) _badge(String key) {
    return switch (key) {
      'flight' => (icon: Icons.flight_takeoff, background: Pd.liveSoft, foreground: Pd.liveGreen),
      'code' => (icon: Icons.code, background: Pd.mcpSoft, foreground: Pd.mcpViolet),
      'receipt' => (icon: Icons.receipt_long, background: Pd.sand, foreground: Pd.stuckAmber),
      'calendar' => (icon: Icons.event, background: Pd.accentSoft, foreground: Pd.accentInk),
      'mail' => (icon: Icons.mail_outline, background: Pd.liveSoft, foreground: Pd.liveGreen),
      'search' => (icon: Icons.search, background: Pd.mcpSoft, foreground: Pd.mcpViolet),
      'review' => (icon: Icons.rate_review, background: Pd.sand, foreground: Pd.stuckAmber),
      'spark' => (icon: Icons.auto_awesome, background: Pd.accentSoft, foreground: Pd.accentInk),
      _ => (icon: Icons.bolt, background: Pd.accentSoft, foreground: Pd.accentInk),
    };
  }
}
