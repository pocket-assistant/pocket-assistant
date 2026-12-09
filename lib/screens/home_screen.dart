import 'package:flutter/material.dart';

import '../settings/app_settings.dart';
import '../widgets/chief_pill.dart';
import '../widgets/menu_button.dart';

/// Home is composed by the agent. For now the header is the whole screen; the
/// design's Home content lands here next.
class HomeScreen extends StatelessWidget {
  const HomeScreen({required this.settings, super.key});

  final AppSettings settings;

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      bottom: false,
      child: Column(
        children: [
          ScreenMenu(settings: settings, center: const ChiefPill()),
          const Expanded(child: SizedBox.shrink()),
        ],
      ),
    );
  }
}
