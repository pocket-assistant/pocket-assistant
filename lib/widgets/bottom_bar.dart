import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../theme/tokens.dart';

/// Three tabs, one accent capsule, one active colour. The bar is the only
/// navigation the app has; everything else lives behind the hamburger.
///
/// The capsule is liquid: it stretches along its travel and a softer glow
/// trails behind it, so a tab change reads as one object moving rather than two
/// states swapping. A horizontal swipe anywhere on the bar moves one tab.
class BottomBar extends StatefulWidget {
  const BottomBar({required this.index, required this.onChanged, super.key});

  final int index;
  final ValueChanged<int> onChanged;

  @override
  State<BottomBar> createState() => _BottomBarState();
}

class _BottomBarState extends State<BottomBar> with SingleTickerProviderStateMixin {
  static const _tabs = [
    (asset: 'assets/figma/tab-home.svg', label: 'Home'),
    (asset: 'assets/figma/tab-chat.svg', label: 'Chat'),
    (asset: 'assets/figma/tab-tasks.svg', label: 'Tasks'),
  ];

  static const _height = 76.0;
  static const _capsuleTop = 10.0;
  static const _capsuleHeight = 56.0;
  static const _capsuleInset = 6.0;
  static const _travel = Duration(milliseconds: 340);

  late final AnimationController _move = AnimationController(
    vsync: this,
    duration: _travel,
    value: 1,
  );
  int _from = 0;

  @override
  void didUpdateWidget(BottomBar old) {
    super.didUpdateWidget(old);
    if (old.index == widget.index) return;
    _from = old.index;
    _move.forward(from: 0);
  }

  @override
  void dispose() {
    _move.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onHorizontalDragEnd: (details) {
        final velocity = details.primaryVelocity ?? 0;
        if (velocity < -180 && widget.index < _tabs.length - 1) {
          widget.onChanged(widget.index + 1);
        } else if (velocity > 180 && widget.index > 0) {
          widget.onChanged(widget.index - 1);
        }
      },
      child: Container(
        height: _height,
        margin: const EdgeInsets.fromLTRB(16, 0, 16, 24),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(38),
          // Glass on cream: a translucent white body, a lit top edge and a
          // soft drop, so the bar reads as a pane rather than a card.
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              Colors.white.withValues(alpha: 0.94),
              Colors.white.withValues(alpha: 0.72),
            ],
          ),
          border: Border.all(color: Colors.white.withValues(alpha: 0.75)),
          boxShadow: const [
            BoxShadow(
              color: Color(0x141C1A17),
              blurRadius: 24,
              offset: Offset(0, 10),
            ),
          ],
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(38),
          child: Stack(
            fit: StackFit.expand,
            children: [
              // The sheen that makes the pane look curved.
              const DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.center,
                    colors: [Color(0x8CFFFFFF), Color(0x00FFFFFF)],
                  ),
                ),
              ),
              LayoutBuilder(
                builder: (context, constraints) {
                  final tabWidth = constraints.maxWidth / _tabs.length;
                  return AnimatedBuilder(
                    animation: _move,
                    builder: (context, _) {
                      final eased = Curves.easeOutCubic.transform(_move.value);
                      final glided = Curves.easeInOutCubic.transform(_move.value);
                      final fromLeft = tabWidth * _from + _capsuleInset;
                      final toLeft = tabWidth * widget.index + _capsuleInset;
                      final travel = (toLeft - fromLeft).abs();
                      // Stretch in the middle of the move, settle at both ends.
                      final stretch = travel == 0
                          ? 0.0
                          : math.sin(math.pi * _move.value) *
                              (travel * 0.16).clamp(0.0, 16.0);
                      final left = fromLeft + (toLeft - fromLeft) * eased - stretch / 2;
                      final glowLeft =
                          fromLeft + (toLeft - fromLeft) * glided - stretch / 2;
                      final width = tabWidth - _capsuleInset * 2 + stretch;
                      return Stack(
                        children: [
                          // The trail: the same capsule, wider, softer, behind.
                          Positioned(
                            top: _capsuleTop + 2,
                            height: _capsuleHeight - 4,
                            left: glowLeft,
                            width: width,
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                color: Pd.accent.withValues(alpha: 0.22),
                                borderRadius: BorderRadius.circular(_capsuleHeight),
                              ),
                            ),
                          ),
                          Positioned(
                            top: _capsuleTop,
                            height: _capsuleHeight,
                            left: left,
                            width: width,
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(_capsuleHeight),
                                gradient: const LinearGradient(
                                  begin: Alignment.topLeft,
                                  end: Alignment.bottomRight,
                                  colors: [Color(0xFFD06C48), Pd.accent],
                                ),
                                boxShadow: [
                                  BoxShadow(
                                    color: Pd.accent.withValues(alpha: 0.28),
                                    blurRadius: 12,
                                    offset: const Offset(0, 5),
                                  ),
                                ],
                              ),
                              child: const DecoratedBox(
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.all(
                                    Radius.circular(_capsuleHeight),
                                  ),
                                  gradient: LinearGradient(
                                    begin: Alignment.topCenter,
                                    end: Alignment.center,
                                    colors: [Color(0x59FFFFFF), Color(0x00FFFFFF)],
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ],
                      );
                    },
                  );
                },
              ),
              Row(
                children: [
                  for (var i = 0; i < _tabs.length; i++)
                    Expanded(
                      child: InkWell(
                        borderRadius: BorderRadius.circular(38),
                        onTap: () => widget.onChanged(i),
                        child: _Tab(
                          asset: _tabs[i].asset,
                          label: _tabs[i].label,
                          active: i == widget.index,
                        ),
                      ),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Tab extends StatelessWidget {
  const _Tab({required this.asset, required this.label, required this.active});

  final String asset;
  final String label;
  final bool active;

  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<double>(
      tween: Tween(end: active ? 1 : 0),
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOut,
      builder: (context, value, _) {
        final ink = Color.lerp(Pd.muted, Pd.surface, value)!;
        return Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            AnimatedScale(
              scale: 1 + value * 0.05,
              duration: const Duration(milliseconds: 220),
              curve: Curves.easeOut,
              child: SvgPicture.asset(
                asset,
                width: 24,
                height: 24,
                colorFilter: ColorFilter.mode(ink, BlendMode.srcIn),
              ),
            ),
            const SizedBox(height: 4),
            Text(
              label,
              style: TextStyle(
                fontSize: 12,
                fontWeight: active ? FontWeight.w500 : FontWeight.w400,
                color: ink,
              ),
            ),
          ],
        );
      },
    );
  }
}