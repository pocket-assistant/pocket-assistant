import 'package:flutter/material.dart';

import '../theme/tokens.dart';

/// Three tabs, one pill, one active colour. The bar is the only navigation the
/// app has; everything else lives behind the hamburger.
class BottomBar extends StatelessWidget {
  const BottomBar({required this.index, required this.onChanged, super.key});

  final int index;
  final ValueChanged<int> onChanged;

  static const _tabs = [
    (icon: Icons.home_outlined, active: Icons.home_rounded, label: 'Home'),
    (icon: Icons.chat_bubble_outline, active: Icons.chat_bubble, label: 'Chat'),
    (icon: Icons.checklist_outlined, active: Icons.checklist_rounded, label: 'Tasks'),
  ];

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 76,
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 24),
      decoration: BoxDecoration(
        color: Pd.surface,
        borderRadius: BorderRadius.circular(38),
        border: Border.all(color: Pd.hairline),
        boxShadow: const [
          BoxShadow(color: Color(0x1A1C1A17), blurRadius: 12, offset: Offset(0, 3)),
        ],
      ),
      child: Row(
        children: [
          for (var i = 0; i < _tabs.length; i++)
            Expanded(
              child: InkWell(
                borderRadius: BorderRadius.circular(38),
                onTap: () => onChanged(i),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(
                      i == index ? _tabs[i].active : _tabs[i].icon,
                      size: 24,
                      color: i == index ? Pd.accent : Pd.muted,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      _tabs[i].label,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: i == index ? FontWeight.w500 : FontWeight.w400,
                        color: i == index ? Pd.accent : Pd.muted,
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}
