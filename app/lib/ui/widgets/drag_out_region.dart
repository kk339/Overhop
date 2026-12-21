/// Reusable Windows OLE drag-out gesture wrapper with hover affordance.
///
/// Extracted from `message_bubble.dart` so conversation bubbles, recent files,
/// and the media & files wall share the exact same pan-slop threshold
/// ([kDragOutRegionSlop]), once-per-press guard, and grab cursor cue.
///
/// Layering (M4 §8.1): `ui/**` imports only `package:flutter/**` and sibling
/// `ui/**`; never `dart:io` / `lanlink_core` / `lanlink_store`.
library;

import 'package:flutter/material.dart';

import '../theme.dart';

/// Logical-pixel movement threshold from pointer down before a drag starts.
const double kDragOutRegionSlop = 12;

/// Wraps [child] with a mouse-grab cursor, hover state, and a once-per-press
/// pan detector that invokes [onStart] after moving [kDragOutRegionSlop] px.
///
/// When [onStart] is `null`, builds [builder] with `hovered = false` and adds
/// no gesture recognizer at all.
class DragOutRegion extends StatefulWidget {
  /// Creates a drag-out wrapper.
  const DragOutRegion({
    super.key,
    required this.onStart,
    required this.builder,
  });

  /// Called once when the pointer moves past [kDragOutRegionSlop], or `null`
  /// when dragging is not supported / unavailable.
  final VoidCallback? onStart;

  /// Builds the child given the current pointer [hovered] state.
  final Widget Function(BuildContext context, bool hovered) builder;

  @override
  State<DragOutRegion> createState() => _DragOutRegionState();
}

class _DragOutRegionState extends State<DragOutRegion> {
  Offset? _pressOrigin;
  bool _started = false;
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final VoidCallback? onStart = widget.onStart;
    if (onStart == null) {
      return widget.builder(context, false);
    }
    return MouseRegion(
      cursor: _started ? SystemMouseCursors.grabbing : SystemMouseCursors.grab,
      onEnter: (_) {
        if (!_hovered) {
          setState(() => _hovered = true);
        }
      },
      onExit: (_) {
        if (_hovered) {
          setState(() => _hovered = false);
        }
      },
      child: GestureDetector(
        onPanDown: (DragDownDetails details) {
          _pressOrigin = details.globalPosition;
          _started = false;
        },
        onPanStart: (DragStartDetails details) =>
            _maybeStart(details.globalPosition, onStart),
        onPanUpdate: (DragUpdateDetails details) =>
            _maybeStart(details.globalPosition, onStart),
        onPanEnd: (DragEndDetails _) => _reset(),
        onPanCancel: _reset,
        child: widget.builder(context, _hovered),
      ),
    );
  }

  void _maybeStart(Offset globalPosition, VoidCallback onStart) {
    final Offset? origin = _pressOrigin;
    if (origin == null || _started) {
      return;
    }
    if ((globalPosition - origin).distance < kDragOutRegionSlop) {
      return;
    }
    _started = true;
    onStart();
  }

  void _reset() {
    _pressOrigin = null;
    if (_started && mounted) {
      setState(() => _started = false);
    } else {
      _started = false;
    }
  }
}

/// Subtle desktop hover badge signalling that a file can be dragged out to the
/// OS desktop, Explorer, or another application.
class DragOutGripBadge extends StatelessWidget {
  /// Creates a drag-out grip pill.
  const DragOutGripBadge({
    super.key,
    this.visible = true,
    this.label = '可拖出',
  });

  /// Controls opacity without shifting layout.
  final bool visible;

  /// Short label shown beside the drag-indicator icon.
  final String label;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final bool reduced = MediaQuery.disableAnimationsOf(context);
    return IgnorePointer(
      child: AnimatedOpacity(
        opacity: visible ? 1.0 : 0.0,
        duration: reduced ? Duration.zero : kMotionFast,
        curve: kSpringSoft,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
          decoration: ShapeDecoration(
            color: cardSurface(theme).withValues(alpha: 0.94),
            shape: overhopSquircleShape(
              7,
              side: BorderSide(color: dividerColor(theme), width: 1),
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(
                Icons.drag_indicator_rounded,
                size: 12,
                color: theme.colorScheme.onSurfaceVariant,
              ),
              const SizedBox(width: 2),
              Text(
                label,
                style: theme.textTheme.labelSmall?.copyWith(
                  fontSize: 10.5,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
