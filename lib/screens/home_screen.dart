import 'package:a2ui_core/a2ui_core.dart';
import 'package:flutter/material.dart';

import '../a2ui/home_controller.dart';
import '../a2ui/home_preview.dart';
import '../a2ui/surface_host.dart';
import '../proactive/proactive_controller.dart';
import '../theme/tokens.dart';
import '../widgets/chief_pill.dart';
import '../widgets/menu_button.dart';

/// Home is the agent's board. The app supplies the frame, the catalog and the
/// action bridge; every card on it was composed by Chief.
class HomeScreen extends StatelessWidget {
  const HomeScreen({
    this.home,
    this.proactive,
    this.preview,
    this.onAction,
    this.onAsk,
    super.key,
  });

  final HomeController? home;
  final ProactiveController? proactive;
  final HomePreviewController? preview;
  final void Function(A2uiRendererAction action)? onAction;
  final VoidCallback? onAsk;

  @override
  Widget build(BuildContext context) {
    final controller = home;
    return SafeArea(
      bottom: false,
      child: Column(
        children: [
          const ScreenMenu(center: ChiefPill()),
          Expanded(
            child: controller == null
                ? _EmptyHome(onAsk: onAsk)
                : ListenableBuilder(
                    listenable: Listenable.merge([controller, ?proactive]),
                    builder: (context, _) => _Body(
                      controller: controller,
                      busy: proactive?.running ?? false,
                      preview: preview,
                      onAction: onAction,
                      onAsk: onAsk,
                    ),
                  ),
          ),
        ],
      ),
    );
  }
}

class _Body extends StatelessWidget {
  const _Body({
    required this.controller,
    this.busy = false,
    this.preview,
    this.onAction,
    this.onAsk,
  });

  final HomeController controller;
  final bool busy;
  final HomePreviewController? preview;
  final void Function(A2uiRendererAction action)? onAction;
  final VoidCallback? onAsk;

  @override
  Widget build(BuildContext context) {
    if (controller.messages.isEmpty) {
      return _EmptyHome(onAsk: onAsk, error: controller.error, busy: busy);
    }
    final board = AnimatedSwitcher(
      duration: const Duration(milliseconds: 220),
      child: SurfaceHost(
        // A new board replaces the whole processor; replaying createSurface
        // into a live surface is not an update.
        key: ValueKey(controller.revision),
        surfaceId: 'home',
        messages: controller.messages,
        onAction: onAction,
      ),
    );
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
      child: preview == null
          ? board
          : RepaintBoundary(key: preview!.boundaryKey, child: board),
    );
  }
}

class _EmptyHome extends StatelessWidget {
  const _EmptyHome({this.onAsk, this.error, this.busy = false});

  final VoidCallback? onAsk;
  final String? error;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            formatHomeDate(now),
            style: const TextStyle(fontSize: 11, height: 1.35, color: Pd.muted),
          ),
          const SizedBox(height: 14),
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: Pd.surface,
              borderRadius: BorderRadius.circular(Pd.radiusCard),
              border: Border.all(color: Pd.hairline),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  busy
                      ? 'CHIEF IS COMPOSING YOUR DAY'
                      : error == null
                          ? 'NOTHING NEEDS YOU YET'
                          : 'HOME IS UNAVAILABLE',
                  style: const TextStyle(
                    fontSize: 9.5,
                    letterSpacing: .9,
                    fontWeight: FontWeight.w500,
                    color: Pd.faint,
                  ),
                ),
                const SizedBox(height: 10),
                Text(
                  busy
                      ? 'Reading the calendar, weather and what it remembers.'
                      : error ?? 'Chief will build this page when something is worth your attention.',
                  style: const TextStyle(fontSize: 13.5, height: 1.4, color: Pd.ink),
                ),
                if (busy) ...[
                  const SizedBox(height: 14),
                  const LinearProgressIndicator(
                    minHeight: 2,
                    backgroundColor: Pd.sand,
                    color: Pd.accent,
                  ),
                ] else ...[
                  const SizedBox(height: 14),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: FilledButton(
                      onPressed: onAsk,
                      style: FilledButton.styleFrom(
                        backgroundColor: Pd.accent,
                        foregroundColor: Colors.white,
                      ),
                      child: const Text('Ask Chief'),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

const _weekdays = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];
const _months = [
  'January', 'February', 'March', 'April', 'May', 'June',
  'July', 'August', 'September', 'October', 'November', 'December',
];

String formatHomeDate(DateTime now) =>
    '${_weekdays[now.weekday - 1]}, ${now.day} ${_months[now.month - 1]}';
