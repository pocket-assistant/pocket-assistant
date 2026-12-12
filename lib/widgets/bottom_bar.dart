import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../theme/tokens.dart';

/// Three tabs, one orange oval, one active colour. The bar is the only
/// navigation the app has; everything else lives behind the hamburger.
///
/// A horizontal swipe anywhere on the bar moves one tab, so the bar and the
/// pages below it answer the same gesture.
class BottomBar extends StatelessWidget {
  const BottomBar({required this.index, required this.onChanged, super.key});

  final int index;
  final ValueChanged<int> onChanged;

  static const _tabs = [
    (asset: 'assets/figma/tab-home.svg', label: 'Home'),
    (asset: 'assets/figma/tab-chat.svg', label: 'Chat'),
    (asset: 'assets/figma/tab-tasks.svg', label: 'Tasks'),
  ];

  static const _height = 76.0;
  static const _ovalTop = 10.0;
  static const _ovalHeight = 56.0;
  static const _ovalInset = 6.0;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onHorizontalDragEnd: (details) {
        final velocity = details.primaryVelocity ?? 0;
        if (velocity < -180 && index < _tabs.length - 1) {
          onChanged(index + 1);
        } else if (velocity > 180 && index > 0) {
          onChanged(index - 1);
        }
      },
      child: Container(
        height: _height,
        margin: const EdgeInsets.fromLTRB(16, 0, 16, 24),
        decoration: BoxDecoration(
          color: Pd.surface,
          borderRadius: BorderRadius.circular(38),
          border: Border.all(color: Pd.hairline),
          boxShadow: const [
            BoxShadow(
              color: Color(0x1A1C1A17),
              blurRadius: 12,
              offset: Offset(0, 3),
            ),
          ],
        ),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final tabWidth = constraints.maxWidth / _tabs.length;
            return Stack(
              fit: StackFit.expand,
              children: [
                AnimatedPositioned(
                  duration: const Duration(milliseconds: 220),
                  curve: Curves.easeOutCubic,
                  top: _ovalTop,
                  height: _ovalHeight,
                  left: tabWidth * index + _ovalInset,
                  width: tabWidth - _ovalInset * 2,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: Pd.accent,
                      borderRadius: BorderRadius.circular(_ovalHeight / 2),
                    ),
                  ),
                ),
                Row(
                  children: [
                    for (var i = 0; i < _tabs.length; i++)
                      Expanded(
                        child: InkWell(
                          borderRadius: BorderRadius.circular(38),
                          onTap: () => onChanged(i),
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              SvgPicture.asset(
                                _tabs[i].asset,
                                width: 24,
                                height: 24,
                                colorFilter: ColorFilter.mode(
                                  i == index ? Pd.surface : Pd.muted,
                                  BlendMode.srcIn,
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                _tabs[i].label,
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: i == index
                                      ? FontWeight.w500
                                      : FontWeight.w400,
                                  color: i == index ? Pd.surface : Pd.muted,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
