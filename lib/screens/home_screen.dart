import 'package:flutter/material.dart';

import '../a2ui/home_messages.dart';
import '../a2ui/surface_host.dart';
import '../settings/app_settings.dart';
import '../theme/tokens.dart';
import '../widgets/empty_state.dart';
import '../widgets/menu_button.dart';

/// Home is composed by the agent. This screen renders whatever is on the
/// surface, and says something calm when the surface is empty.
class HomeScreen extends StatelessWidget {
  const HomeScreen({required this.settings, super.key});

  final AppSettings settings;

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      bottom: false,
      child: Column(
        children: [
          ScreenMenu(settings: settings),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
              children: [
                Center(
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: Pd.surface,
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(color: Pd.hairline),
                    ),
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _LiveDot(),
                        SizedBox(width: 7),
                        Text(
                          'Chief',
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 24),
                SurfaceHost(
                  surfaceId: 'home',
                  messages: homeSurfaceMessages,
                  onAction: (_) {},
                ),
                const SizedBox(height: 24),
                const SizedBox(
                  height: 320,
                  child: EmptyState(
                    icon: Icons.auto_awesome_outlined,
                    title: 'Nothing needs you',
                    body: 'Chief sets things here when they turn up. The conversation lives in Chat.',
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _LiveDot extends StatelessWidget {
  const _LiveDot();

  @override
  Widget build(BuildContext context) => Container(
    width: 7,
    height: 7,
    decoration: const BoxDecoration(
      color: Pd.liveGreen,
      shape: BoxShape.circle,
    ),
  );
}
