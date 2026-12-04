/// `PressScale` — the press-in feedback (HeroUI's 0.97, BoardUI's 220 ms).
///
/// The one assertion that matters most is the last one in the first test: **the
/// tap still fires**. The widget is mounted *inside* the `InkWell` it decorates,
/// so an implementation built on a `GestureDetector` would win the gesture arena
/// — being the innermost recognizer — and the row underneath would go dead. That
/// is the exact failure mode this file exists to prevent, so the test mounts the
/// real arrangement (an `InkWell` wrapping a `PressScale`) and counts the taps.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:lanlink_app/ui/widgets/press_scale.dart';

/// The scale actually being painted, read off the transform the implicit
/// animation drives (`ScaleTransition` → `Transform`).
///
/// `entry(0, 0)` — the x axis — and not `getMaxScaleOnAxis()`: the transition
/// leaves the **z** axis at 1, so the "max scale on any axis" is always 1 and a
/// shrunken row would read as untouched.
double _renderedScale(WidgetTester tester) {
  final Finder transform = find
      .descendant(
        of: find.byType(PressScale),
        matching: find.byType(Transform),
      )
      .first;
  return tester.widget<Transform>(transform).transform.entry(0, 0);
}

/// Mounts [child] full-screen-ish, so a gesture in the middle hits it.
Future<void> _pump(WidgetTester tester, Widget child) => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: Center(child: child)),
      ),
    );

/// Lets the press animation finish **while the pointer is still down**.
///
/// Three frames, and the middle one is not padding: an implicit animation's
/// ticker reports `elapsed == 0` on its **first** tick, so a single
/// `pump(200 ms)` starts the clock without moving it. The last frame is the one
/// that spends the 120 ms.
Future<void> _holdPressed(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 200));
  await tester.pump(const Duration(milliseconds: 200));
}

const Widget _block = SizedBox(width: 200, height: 120, child: Text('会话行'));

void main() {
  testWidgets(
      'press ⇒ 0.97 in 120 ms, release ⇒ 1.0 in 220 ms — and the InkWell tap '
      'still fires', (WidgetTester tester) async {
    int taps = 0;
    await _pump(
      tester,
      InkWell(
        onTap: () => taps += 1,
        child: const PressScale(child: _block),
      ),
    );

    // At rest nothing is scaled: the row looks exactly like it did before.
    expect(_renderedScale(tester), 1);

    final TestGesture gesture =
        await tester.startGesture(tester.getCenter(find.text('会话行')));
    await _holdPressed(tester);

    expect(
      tester.widget<AnimatedScale>(find.byType(AnimatedScale)).duration,
      PressScale.pressDuration,
      reason: 'a press must feel immediate — 120 ms, not the 220 ms release',
    );
    expect(_renderedScale(tester), closeTo(0.97, 0.0001));

    await gesture.up();
    await tester.pumpAndSettle();

    expect(
      tester.widget<AnimatedScale>(find.byType(AnimatedScale)).duration,
      PressScale.releaseDuration,
      reason: 'the release is the soft half — 220 ms',
    );
    expect(_renderedScale(tester), closeTo(1, 0.0001));

    // ★ The whole reason this widget uses a Listener instead of a GestureDetector.
    expect(taps, 1,
        reason: 'the wrapper must not swallow the tap of the row it decorates');
  });

  testWidgets('a cancelled pointer (the press turned into a drag) releases too',
      (WidgetTester tester) async {
    await _pump(tester, const PressScale(child: _block));

    final TestGesture gesture =
        await tester.startGesture(tester.getCenter(find.text('会话行')));
    await _holdPressed(tester);
    expect(_renderedScale(tester), closeTo(0.97, 0.0001));

    await gesture.cancel();
    await tester.pumpAndSettle();
    expect(_renderedScale(tester), closeTo(1, 0.0001),
        reason: 'a scroll must not leave a shrunken row behind');
  });

  testWidgets('enabled: false ⇒ no scale at all', (WidgetTester tester) async {
    await _pump(
      tester,
      const PressScale(enabled: false, child: _block),
    );

    final TestGesture gesture =
        await tester.startGesture(tester.getCenter(find.text('会话行')));
    await _holdPressed(tester);
    expect(_renderedScale(tester), 1, reason: 'an inert row must not react');

    await gesture.up();
    await tester.pumpAndSettle();
    expect(_renderedScale(tester), 1);
  });

  testWidgets('a row that becomes inert while held does not stay shrunk',
      (WidgetTester tester) async {
    await _pump(tester, const PressScale(child: _block));

    final TestGesture gesture =
        await tester.startGesture(tester.getCenter(find.text('会话行')));
    await _holdPressed(tester);
    expect(_renderedScale(tester), closeTo(0.97, 0.0001));

    await _pump(tester, const PressScale(enabled: false, child: _block));
    await tester.pumpAndSettle();
    expect(_renderedScale(tester), closeTo(1, 0.0001));

    await gesture.up();
    await tester.pumpAndSettle();
  });
}
