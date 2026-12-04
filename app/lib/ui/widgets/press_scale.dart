/// A press-in scale for "the whole block is tappable" surfaces.
///
/// The numbers come from two component libraries, not from taste: HeroUI scales
/// a pressed control to **0.97**, and BoardUI holds the pressed state for
/// **220 ms** before releasing. We split the two durations — 120 ms in (a press
/// must feel immediate), 220 ms out (the release is the soft half, and rushing
/// it reads as a twitch).
///
/// **Why a [Listener] and not a [GestureDetector].** The obvious implementation
/// is `GestureDetector(onTapDown:/onTapUp:/onTapCancel:)`, and it is wrong here.
/// A tap recognizer *joins the gesture arena*, and the innermost recognizer wins
/// it: this widget is deliberately mounted **inside** an existing `InkWell` /
/// `GestureDetector` (see the call sites), so its recognizer would beat the one
/// wrapping it and the button underneath would never fire `onTap` — the exact
/// "pressable but dead" failure this app keeps fixing (docs/19 §9.6).
///
/// A [Listener] receives the raw pointer events and **never enters the arena**,
/// so the down / up / cancel sequence is reported here *and* the original
/// control still owns the tap. Same three edges, no stolen gesture:
///
///  * down   → scale 0.97 over 120 ms;
///  * up     → back to 1.0 over 220 ms;
///  * cancel → same as up (a drag that turned into a scroll must not leave a
///    shrunken row behind).
///
/// The animation is an [AnimatedScale], i.e. an [ImplicitlyAnimatedWidget]: it
/// settles, it is never a repeating ticker, so `pumpAndSettle()` in a test
/// always resolves.
library;

import 'package:flutter/material.dart';

/// Shrinks [child] to 97% while a pointer is held down on it.
///
/// Purely visual: taps, long presses, secondary clicks and drags all keep
/// travelling to whatever is inside (or wrapped around) this widget.
class PressScale extends StatefulWidget {
  /// Wraps [child] in a press-driven scale.
  const PressScale({super.key, required this.child, this.enabled = true});

  /// The widget to scale.
  final Widget child;

  /// `false` disables both the scale **and** the pointer bookkeeping — used for
  /// a row that has no action (an inert row must not pretend to respond).
  final bool enabled;

  /// The settled pressed scale (HeroUI).
  static const double pressedScale = 0.97;

  /// How long a press takes to reach [pressedScale].
  static const Duration pressDuration = Duration(milliseconds: 120);

  /// How long the release takes to get back to 1.0 (BoardUI).
  static const Duration releaseDuration = Duration(milliseconds: 220);

  @override
  State<PressScale> createState() => _PressScaleState();
}

class _PressScaleState extends State<PressScale> {
  bool _pressed = false;

  void _setPressed(bool value) {
    if (!widget.enabled || _pressed == value) {
      return;
    }
    setState(() => _pressed = value);
  }

  @override
  void didUpdateWidget(PressScale oldWidget) {
    super.didUpdateWidget(oldWidget);
    // A row can become inert while it is held (a send starts, the list is
    // rebuilt). Leaving the shrink in place would be a stuck state.
    if (!widget.enabled && _pressed) {
      _pressed = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      // `translucent`, not `opaque`: this widget only *observes* the pointer.
      // Nothing is consumed, and a hit test that would have reached the child
      // still does.
      behavior: HitTestBehavior.translucent,
      onPointerDown: (_) => _setPressed(true),
      onPointerUp: (_) => _setPressed(false),
      onPointerCancel: (_) => _setPressed(false),
      child: AnimatedScale(
        scale: _pressed ? PressScale.pressedScale : 1,
        duration:
            _pressed ? PressScale.pressDuration : PressScale.releaseDuration,
        curve: Curves.easeOut,
        child: widget.child,
      ),
    );
  }
}
