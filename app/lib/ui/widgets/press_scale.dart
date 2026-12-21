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

import 'overhop_widgets.dart';

/// Shrinks [child] to 97% while a pointer is held down on it.
///
/// Delegates to the unified [OverhopPressScale] primitive while preserving the
/// `PressScale` type and timing constants verified by `press_scale_test.dart`.
class PressScale extends StatelessWidget {
  /// Wraps [child] in a press-driven scale.
  const PressScale({super.key, required this.child, this.enabled = true});

  /// The widget to scale.
  final Widget child;

  /// `false` disables both the scale **and** the pointer bookkeeping.
  final bool enabled;

  /// The settled pressed scale (HeroUI).
  static const double pressedScale = 0.97;

  /// How long a press takes to reach [pressedScale].
  static const Duration pressDuration = Duration(milliseconds: 120);

  /// How long the release takes to get back to 1.0 (BoardUI).
  static const Duration releaseDuration = Duration(milliseconds: 220);

  @override
  Widget build(BuildContext context) {
    return OverhopPressScale(
      enabled: enabled,
      pressedScale: pressedScale,
      pressDuration: pressDuration,
      releaseDuration: releaseDuration,
      child: child,
    );
  }
}
