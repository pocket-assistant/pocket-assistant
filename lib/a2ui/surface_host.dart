import 'package:a2ui_core/a2ui_core.dart';
import 'package:a2ui_flutter/a2ui_flutter.dart';
import 'package:a2ui_flutter/basic_catalog.dart';
import 'package:flutter/widgets.dart';

/// Owns one A2UI surface and renders whatever the agent has put on it.
///
/// The agent speaks A2UI envelopes; this widget is the only place that knows how
/// to apply them. Nothing here decides what a surface contains — that is the
/// agent's job, and this stays dumb on purpose.
class SurfaceHost extends StatefulWidget {
  const SurfaceHost({
    required this.surfaceId,
    this.messages = const [],
    this.onAction,
    super.key,
  });

  final String surfaceId;

  /// Envelopes to apply on mount, in order. Later updates go through [SurfaceHostState.apply].
  final List<Map<String, Object?>> messages;

  /// Renderer-side actions (button presses and the like) go back to the agent.
  final void Function(A2uiRendererAction action)? onAction;

  @override
  State<SurfaceHost> createState() => SurfaceHostState();
}

class SurfaceHostState extends State<SurfaceHost> {
  late final MessageProcessor<ComponentImplementation> _processor;
  final List<Subscription> _subscriptions = [];

  @override
  void initState() {
    super.initState();
    _processor = MessageProcessor<ComponentImplementation>(
      catalogs: [basicCatalog()],
      defaultVersion: A2uiProtocolVersion.v1_0,
      onAction: widget.onAction,
    );
    _subscriptions.add(_processor.model.onSurfaceCreated.subscribe((_) => _changed()));
    _subscriptions.add(_processor.model.onSurfaceDeleted.subscribe((_) => _changed()));
    apply(widget.messages);
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  /// Apply envelopes from the agent. Safe to call for a surface that does not exist yet.
  void apply(List<Map<String, Object?>> messages) {
    if (messages.isEmpty) return;
    _processor.processMessages(messages);
    _changed();
  }

  SurfaceModel<ComponentImplementation>? get surface =>
      _processor.model.getSurface(widget.surfaceId);

  @override
  void dispose() {
    for (final sub in _subscriptions) {
      sub.unsubscribe();
    }
    _processor.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = surface;
    if (s == null) return const SizedBox.shrink();
    return A2uiSurface(surface: s);
  }
}
