/// **The Windows runner's minimum window size** (`docs/21-剩余工作.md` §2.7 P3).
///
/// The note on P3 says the three-pane shell can be dragged narrow enough that a
/// `RenderFlex` overflows by 3.4 px. Changing the layout to fix that is the
/// wrong move — the layout is right at every width it is *meant* to serve; what
/// is wrong is that Windows lets the window reach a width the layout was never
/// designed for. So the fix lives in the runner: `windows/runner/win32_window.cpp`
/// answers `WM_GETMINMAXINFO` with a `ptMinTrackSize` of **784 x 480** logical
/// pixels (`kMinimumContentWidth` / `kMinimumContentHeight`).
///
/// **Where those two numbers come from** (measured, not chosen — the whole
/// sweep is described in the comment above the constants):
///
/// * width — no client width overflows at all (swept 1280 → 704 in 1 px steps on
///   the real window, and 1400 → 380 in widget tests across 13 states, DPR
///   1.25–2.0 and text scale 1.15–1.5). What the width has is a **design floor**:
///   below `kNarrowBreakpoint` (760) the shell stops being three panes and
///   becomes the two-level phone shell. 760 + 24 = 784 (already a multiple of 8).
/// * height — a real boundary: **194** is the shortest client height that lays
///   out clean, **193** overflows the rail by exactly **1.00 px**.
///   ★ **Overhop（0.2.65）把这条边界从 316 拉低到 194** —— 左栏换成 Overhop 之后
///   （更紧凑的导航项、脚部接收开关从「图标 + 说明」收成一行 = 68 → 44 dp 级别，
///   间隙也重排了）整条 rail 矮了 122 px。**这是改进**：同样高度下能多装 122 px
///   的内容，溢出更晚出现。实测 188..193 的溢出量是 6/5/4/3/2/1 px 的等差，
///   194 起为 `null`，所以 193/194 这条边界仍然是"**恰好差 1 px**"的那一对，
///   与旧基线同性质、只是位置变了。
///   旧的 316 来自 Telegram 配色那一版；同样地，316 + 24 = 340，而 344 会是
///   8 对齐的裸地板 —— 但**出货的 480 保留**：它的理由已经不是"防溢出"
///   （那件事现在 140 就做到了），而是设计下限（会话区只看得到 ~1.5 个气泡）。
///   ★ UI 复核又把边界从 132 挪到 **140**（三栏顶栏 58 → 64），见
///   [kMeasuredCleanHeight] 的注释。
///
/// This file is the Dart half of that contract: the numbers are read **out of
/// the C++ source** (so drifts are caught even before a window is shown), and
/// the layout is then mounted **at exactly those numbers** to prove nothing
/// overflows there.
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:overhop_app/domain/models.dart';
import 'package:overhop_app/ui/panes/conversation_thread.dart';
import 'package:overhop_app/ui/shell/detail_pane.dart';
import 'package:overhop_app/ui/shell/list_pane.dart';
import 'package:overhop_app/ui/shell/nav_rail.dart';
import 'package:overhop_app/ui/shell/shell_module.dart';
import 'package:overhop_app/ui/theme.dart';

import '../support/fakes.dart';
import '../support/pump_app.dart';

/// The runner source the minimum lives in, relative to the package root.
const String _runnerSource = 'windows/runner/win32_window.cpp';

/// The measured height boundary: `140` lays out clean, `139` overflows the rail
/// by exactly `1.00 px` — the same "one pixel short" shape the old `316/315`
/// and `194/193` pairs had.
///
/// **★ 0.2.66 re-measured it (194 → 132).** The parity pass shortened every
/// fixed band in the shell: the middle pane's 48 px header plus its 16 px of "air
/// instead of a rule" became a header plus a 1 px rule, the rail's identity
/// head went 60 → 58, and the device row went back to its documented 56. The new
/// pair was measured by **bisection over the real shell** (132 clean, 131
/// `RenderFlex overflowed by 1.00 pixels on the bottom`, 130 by 2.00) — the same
/// method the 316 and 194 numbers used, not a guess.
///
/// **★ UI review re-measured it again (132 → 140).** The three pane headers went
/// 58 → 64 (`kPaneHeaderHeight`), so everything stacked under them in the rail
/// needs 6 px more; the extra 2 px came from the rest of the shell as it was
/// re-measured at the same time. Bisected again over the real shell: **140
/// clean, 139 overflows by exactly 1.00 px**, 138 by 2.00, 137 by 3.00 —
/// still one-pixel-short, only further down. This is the *height* half of the
/// 64 change: the header bought 6 px of breathing room and the rail's floor
/// moved with it, which is exactly what a fixed-band layout should do.
///
/// See the file header for why the *shipped* minimum stays at 480 regardless.
const double kMeasuredCleanHeight = 140;

/// The initial window is 1280 x 720 *physical*, i.e. 1264 x 681 of client area at
/// 96 dpi (measured with `GetClientRect` on the running runner). The minimum may
/// never exceed it, or the app could not open at its own initial size.
const Size kInitialClientArea = Size(1264, 681);

/// Reads `kMinimumContentWidth` / `kMinimumContentHeight` out of the runner.
({double width, double height}) readRunnerMinimum() {
  final File file = File(_runnerSource);
  expect(file.existsSync(), isTrue,
      reason: 'run this test from the package root ($_runnerSource missing)');
  final String source = file.readAsStringSync();

  double valueOf(String name) {
    final RegExpMatch? match =
        RegExp('constexpr int $name = (\\d+);').firstMatch(source);
    expect(match, isNotNull,
        reason: 'the runner must declare `constexpr int $name = <number>;`');
    return double.parse(match!.group(1)!);
  }

  return (width: valueOf('kMinimumContentWidth'),
      height: valueOf('kMinimumContentHeight'));
}

PeerDevice _peer() => const PeerDevice(
      fingerprint: 'CC01',
      alias: '小k',
      kind: DeviceKind.desktop,
      isOnline: true,
      lastPort: 53317,
    );

/// A backend with one conversation and three text messages — a *real*
/// conversation, because the three panes only mean anything with one open.
FakeBackend _seededBackend() {
  final FakeBackend backend = FakeBackend();
  backend.repo.addConversation(
    id: 'c-min',
    deviceFingerprint: 'CC01',
    createdAt: fixedEpoch,
    lastMessageAt: fixedEpoch,
  );
  for (int i = 0; i < 3; i++) {
    backend.repo.addMessage(
      id: 'm-$i',
      conversationId: 'c-min',
      direction: i.isEven ? MessageDirection.incoming : MessageDirection.outgoing,
      status: MessageStatus.done,
      kind: MessageKind.text,
      textBody: '第 $i 条消息，用来把三栏撑满之后仍然不溢出。',
      createdAt: fixedEpoch.add(Duration(minutes: i)),
      updatedAt: fixedEpoch.add(Duration(minutes: i)),
    );
  }
  return backend;
}

void main() {
  testWidgets(
      'at the runner minimum the three panes are all there and nothing '
      'overflows', (WidgetTester tester) async {
    final ({double width, double height}) minimum = readRunnerMinimum();
    useSurfaceSize(tester, Size(minimum.width, minimum.height));
    final FakeBackend backend = _seededBackend();
    addTearDown(backend.dispose);
    backend.platform.setMobile(false);
    await pumpShell(tester, backend: backend, settle: true, initialPeer: _peer());

    // 1. No RenderFlex overflow anywhere — an unconsumed overflow would fail this
    //    test on its own, and the explicit assertion names the size that broke.
    expect(tester.takeException(), isNull,
        reason: 'the window minimum must be a size the layout survives '
            '(${minimum.width} x ${minimum.height})');

    // 2. The three panes the P3 note is about are all mounted: rail, list,
    //    conversation.
    expect(find.byType(NavRail), findsOneWidget,
        reason: 'the navigation rail is the first column');
    expect(find.byType(ListPane), findsOneWidget,
        reason: 'the middle column');
    expect(find.byType(DetailPane), findsOneWidget,
        reason: 'the right column');
    expect(find.byType(ConversationThread), findsOneWidget,
        reason: 'the right column really is a conversation, not its empty state');

    // 3. And the conversation column still has a usable width: it takes what the
    //    collapsed rail (64), the two seams (8 + 8) and the compact list (280)
    //    leave over, which at 784 is 424 — above the design's kDetailMinWidth.
    final double detail = tester.getSize(find.byType(DetailPane)).width;
    expect(detail, minimum.width - kRailCollapsedWidth - 2 * kPaneSeam -
        kListWidthCompact);
    expect(detail, greaterThan(kDetailMinWidth),
        reason: 'a minimum that leaves the conversation narrower than the '
            'design floor is not a minimum, it is a squeeze');
  });

  testWidgets(
      'one pixel below the measured height boundary the rail still breaks',
      (WidgetTester tester) async {
    // A boundary pin, on purpose: it is the evidence the height number was
    // measured instead of guessed. ★ UI review（58 → 64）: the boundary moved
    // 132 → **140** (the rail's brand row is 6 px taller, and the shell was
    // re-bisected at the same time), so the *overflow* is now proved at 139
    // instead of 131. The shipped minimum is **not** evidence about this any
    // more — 480 is a design choice (the thread shows ~1.5 bubbles), not the
    // overflow floor. If this test ever goes green, the layout below 140 changed
    // again and the boundary must be re-measured.
    useSurfaceSize(tester, const Size(784, kMeasuredCleanHeight - 1));
    final FakeBackend backend = _seededBackend();
    addTearDown(backend.dispose);
    backend.platform.setMobile(false);
    await pumpShell(tester, backend: backend, settle: true, initialPeer: _peer());

    expect(tester.takeException(), isNotNull,
        reason: 'at ${kMeasuredCleanHeight - 1} the rail overflows by exactly '
            '1.00 px (measured 134..139 → 6/5/4/3/2/1 px); if this is now clean, '
            'the boundary moved again and kMeasuredCleanHeight must be '
            're-measured');
  });

  test('the runner minimum is 8-aligned, above the layout floor, and below the '
      'initial window', () {
    final ({double width, double height}) minimum = readRunnerMinimum();

    // The width floor: below this the shell is not three panes any more, so a
    // minimum smaller than it would let the window reach a layout the note is
    // not about.
    expect(minimum.width, greaterThanOrEqualTo(kNarrowBreakpoint),
        reason: 'below kNarrowBreakpoint the shell degrades to the two-level '
            'phone shell — there are no three panes left to protect');
    // The measured height floor.
    expect(minimum.height, greaterThan(kMeasuredCleanHeight),
        reason: 'the minimum must leave headroom above the measured boundary');
    // Deliberate 8 px grading, so the numbers look chosen and stay round.
    expect(minimum.width % 8, 0);
    expect(minimum.height % 8, 0);
    // …and a minimum larger than the initial window would be a bug of its own:
    // the app opens at 1264 x 681, so a bigger floor could not be honoured.
    expect(minimum.width, lessThan(kInitialClientArea.width));
    expect(minimum.height, lessThan(kInitialClientArea.height));
  });
}
