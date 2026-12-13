import 'dart:async';
import 'dart:convert';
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
  static const pixelRatio = 2.0;

  /// A boundary that is still painting, or a captured frame of the wrong size,
  /// gets a few frames before the capture gives up rather than writing a
  /// frozen or half-painted board.
  static const _attempts = 3;

  final GlobalKey boundaryKey = GlobalKey();

  Uint8List? _lastBytes;
  int _lastRevision = -1;
  Future<void>? _writing;

  Future<Uint8List?> capture() async => (await _shot())?.bytes;

  /// Writes `home.png` plus a meta sidecar. A requested capture always writes
  /// both so the guest's handshake completes; an ordinary capture of identical
  /// bytes writes nothing, which keeps the PNG's mtime honest.
  ///
  /// Writes are queued: an ordinary capture that started just before a request
  /// must land first, or its old frame and empty id would overwrite the answer
  /// the guest is polling for.
  Future<bool> write(
    Directory dataDir, {
    required int revision,
    String? requestId,
  }) {
    Future<bool> run() =>
        _write(dataDir, revision: revision, requestId: requestId);
    final previous = _writing;
    final done = previous == null ? run() : previous.then((_) => run());
    final chain = done.then<void>((_) {}, onError: (Object _) {});
    _writing = chain;
    chain.whenComplete(() {
      if (identical(_writing, chain)) _writing = null;
    });
    return done;
  }

  Future<bool> _write(
    Directory dataDir, {
    required int revision,
    String? requestId,
  }) async {
    final first = await _shot();
    if (first == null) return false;
    var shot = first;
    // A board the controller just loaded can still be one frame behind; a
    // request must not answer with the previous board.
    if (requestId != null && revision != _lastRevision && _same(shot.bytes)) {
      for (var retry = 0; retry < 2; retry++) {
        await nextFrame();
        final again = await _shot();
        if (again == null) break;
        shot = again;
        if (!_same(shot.bytes)) break;
      }
    }
    final changed = !_same(shot.bytes);
    _lastBytes = shot.bytes;
    _lastRevision = revision;
    if (!changed && requestId == null) return false;
    try {
      final pocket = Directory('${dataDir.path}/workspace/.pocket');
      await pocket.create(recursive: true);
      await _replace(File('${pocket.path}/home.png'), shot.bytes);
      await _replace(
        File('${pocket.path}/home.png.meta.json'),
        utf8.encode(jsonEncode({
          'id': requestId,
          'capturedAt': DateTime.now().toUtc().toIso8601String(),
          'revision': revision,
          'width': shot.width,
          'height': shot.height,
        })),
      );
      return true;
    } catch (_) {
      // A preview is a design aid, not a reason to fail a turn.
      return false;
    }
  }

  Future<_Shot?> _shot() async {
    for (var attempt = 0; attempt < _attempts; attempt++) {
      final boundary = _paintedBoundary();
      if (boundary != null) {
        try {
          final image = await boundary.toImage(pixelRatio: pixelRatio);
          try {
            if (_fullSize(image, boundary.size)) {
              final data = await image.toByteData(format: ui.ImageByteFormat.png);
              if (data != null) {
                return _Shot(
                  data.buffer.asUint8List(),
                  image.width,
                  image.height,
                );
              }
            }
          } finally {
            image.dispose();
          }
        } catch (_) {
          // Offstage Home has no painted layer; the next visible frame captures.
        }
      }
      await nextFrame();
    }
    return null;
  }

  RenderRepaintBoundary? _paintedBoundary() {
    final object = boundaryKey.currentContext?.findRenderObject();
    if (object is! RenderRepaintBoundary) return null;
    if (!object.attached || object.size.isEmpty || object.debugNeedsPaint) {
      return null;
    }
    return object;
  }

  /// A mismatched image is a capture of a half-laid-out or half-painted frame.
  static bool _fullSize(ui.Image image, Size size) =>
      (image.width - size.width * pixelRatio).abs() < 1.5 &&
      (image.height - size.height * pixelRatio).abs() < 1.5;

  bool _same(Uint8List bytes) {
    final previous = _lastBytes;
    if (previous == null || previous.length != bytes.length) return false;
    for (var i = 0; i < bytes.length; i++) {
      if (previous[i] != bytes[i]) return false;
    }
    return true;
  }

  static Future<void> _replace(File file, List<int> bytes) async {
    final temp = File('${file.path}.tmp');
    await temp.writeAsBytes(bytes, flush: true);
    await temp.rename(file.path);
  }
}

/// A second, always-painted copy of the board used only for screenshots.
///
/// IndexedStack keeps Home offstage when Chat is open, so the real Home has no
/// painted layer to capture. This copy sits behind the opaque tab stack at 1%
/// opacity, keeps the same width, padding and safe area, and gives the agent a
/// fresh image after every HomeController change.
class HomePreviewSurface extends StatelessWidget {
  const HomePreviewSurface({
    required this.controller,
    required this.preview,
    super.key,
  });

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

class _Shot {
  const _Shot(this.bytes, this.width, this.height);

  final Uint8List bytes;
  final int width;
  final int height;
}

/// Waits for the next painted frame, bounded so a paused app cannot wedge a
/// request forever. 150 ms is far longer than one frame on a device.
Future<void> nextFrame() => WidgetsBinding.instance.endOfFrame.timeout(
  const Duration(milliseconds: 150),
  onTimeout: () {},
);

/// Answers the guest's on-demand preview request.
///
/// `preview_home` writes `preview-request.json`, so a preview taken right
/// after `render_home` does not race the app's 2-second poll: the request
/// forces a load, waits for the board to paint, and returns the capture with
/// the request id in `home.png.meta.json`.
class HomePreviewRequest {
  HomePreviewRequest({
    required this.preview,
    required this.home,
    required this.dataDir,
  });

  static const interval = Duration(milliseconds: 250);

  final HomePreviewController preview;
  final HomeController home;
  final Directory dataDir;

  Timer? _timer;
  String? _pending;
  String? _answered;
  String? _tried;
  int _tries = 0;

  /// While a request is being answered, ordinary captures stay out of the way
  /// so they cannot write a PNG without the meta the guest is waiting for.
  bool get busy => _pending != null;

  void start() {
    _timer ??= Timer.periodic(interval, (_) => unawaited(check()));
  }

  Future<void> check() async {
    if (_pending != null) return;
    final id = _requestId();
    if (id == null || id == _answered) return;
    if (id != _tried) {
      _tried = id;
      _tries = 0;
    }
    // Two attempts cover a slow first frame; a paused app must not capture in
    // a loop while the request file still holds the id.
    if (_tries >= 2) return;
    _tries++;
    await _answer(id);
  }

  String? _requestId() {
    try {
      final file = File(
        '${dataDir.path}/workspace/.pocket/preview-request.json',
      );
      if (!file.existsSync()) return null;
      final decoded = jsonDecode(file.readAsStringSync());
      final id = decoded is Map ? decoded['id'] : null;
      return id is String && id.isNotEmpty ? id : null;
    } catch (_) {
      // A half-written request is retried on the next tick.
      return null;
    }
  }

  Future<void> _answer(String id) async {
    _pending = id;
    try {
      // The request means the board may be newer than the last poll.
      await home.load();
      await nextFrame();
      if (await preview.write(dataDir, revision: home.revision, requestId: id)) {
        _answered = id;
      }
    } finally {
      _pending = null;
    }
  }

  void dispose() {
    _timer?.cancel();
    _timer = null;
  }
}
