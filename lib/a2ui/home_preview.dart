import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import '../theme/tokens.dart';
import 'home_controller.dart';
import 'surface_host.dart';

/// Captures the Home board as a PNG the agent can inspect.
///
/// The boundary lives in HomeScreen, not in a headless renderer: the real
/// layout, text wrapping and surface padding are what the user sees, so the
/// preview is the actual dashboard rather than a second approximation.
class HomePreviewController {
  final GlobalKey boundaryKey = GlobalKey();

  Future<Uint8List?> capture() async {
    final object = boundaryKey.currentContext?.findRenderObject();
    if (object is! RenderRepaintBoundary || object.size.isEmpty) return null;
    try {
      final image = await object.toImage(pixelRatio: 2);
      try {
        final data = await image.toByteData(format: ui.ImageByteFormat.png);
        return data?.buffer.asUint8List();
      } finally {
        image.dispose();
      }
    } catch (_) {
      // Offstage Home has no painted layer; the next visible frame captures.
      return null;
    }
  }

  Future<void> write(Directory dataDir) async {
    final bytes = await capture();
    if (bytes == null || bytes.isEmpty) return;
    try {
      final file = File('${dataDir.path}/workspace/.pocket/home.png');
      await file.parent.create(recursive: true);
      final temp = File('${file.path}.tmp');
      await temp.writeAsBytes(bytes, flush: true);
      await temp.rename(file.path);
    } catch (_) {
      // A preview is a design aid, not a reason to fail a turn.
    }
  }
}

/// A second, always-painted copy of the board used only for screenshots.
///
/// IndexedStack keeps Home offstage when Chat is open, so the real Home has no
/// painted layer to capture. This copy sits behind the opaque tab stack at 1%
/// opacity, keeps the same width, padding and safe area, and gives the agent a
/// fresh image after every HomeController change.
class HomePreviewSurface extends StatelessWidget {
  const HomePreviewSurface({required this.controller, required this.preview, super.key});

  final HomeController controller;
  final HomePreviewController preview;

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      key: preview.boundaryKey,
      child: ColoredBox(
        color: Pd.canvas,
        child: SafeArea(
          bottom: false,
          child: ListenableBuilder(
            listenable: controller,
            builder: (context, _) => Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
              child: SingleChildScrollView(
                child: SurfaceHost(
                  key: ValueKey(controller.revision),
                  surfaceId: 'home',
                  messages: controller.messages,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
