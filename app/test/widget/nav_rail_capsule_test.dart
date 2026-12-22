/// 飞书对照表 第 1 行 — 桌面左栏的**选中项是"内缩的圆角胶囊"**，不是"整条直角块"。
///
/// ★ 圆角值与内缩量都是**选定的，不是量到的** —— 详见 `kRadiusNavItem` 的注释：
/// 参考图实为 **1767×1068**（我先前写的"1080"是串了 Flix 手机那批图 ✗），而"±2px"
/// 是我对**缩略图**目测出来的，**从来不是误差棒** ✗。这条测试钉的是**我们的常量本身**
/// （防止它在无人注意时漂移），**它不代表"飞书实测值"**。
///
/// ★ **Overhop 基线（0.2.65）**：形状与内缩判据不变（仍然是"内缩的圆角胶囊"、
/// 两侧各 `kNavItemInset`），但两件事变了：
/// * 选中块的填充从 `kSelectionFill`（种子色 @10% 的浅叠）换成
///   `cardSurface(theme)` —— **实心高亮面 + 1px 发丝线**（浅色 `#FFFFFF` /
///   深色 `#262B36`）。Overhop 用"面 + 线"表达选中，不用色相。
/// * 装饰从 `BoxDecoration` 换成 `ShapeDecoration`，形状是
///   `overhopSquircleShape(kRadiusNavItem)` —— 连续曲率圆角，半径是
///   `kRadiusNavItem × kSquircleFactor`（12 × 1.45），不是裸的 12。
/// 所以断言从 `decoration.borderRadius` 挪到 `decoration.shape`，从
/// `decoration.color` 挪到新的面值 —— **判据本身（内缩 / 圆角 / 选中 vs 未选中）
/// 一条都没少**。
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:overhop_app/data/fake/scenarios.dart';
import 'package:overhop_app/ui/shell/nav_rail.dart';
import 'package:overhop_app/ui/shell/shell_module.dart';
import 'package:overhop_app/ui/theme.dart';

import '../support/pump_app.dart';

/// ★ 0.2.66（施工单 §2-D2）：选中块不再是"某一项自己的 AnimatedContainer"，
/// 而是四个等高等距入口**共用的一个滑块** —— `Stack` 里的
/// `AnimatedPositioned(top: index * 45.0)`。所以"选中胶囊"从此只有一个，它按
/// **位置**而不是按标签挂在某一项上，切模块时它整体上下滑动。
Finder get sliderOf => find.descendant(
      of: find.byType(NavRail),
      // The rail also owns the receive switch, whose *thumb* is an
      // `AnimatedPositioned` too — the slider is the one that is 42 tall (the
      // fixed module-entry height), so the height is the discriminator.
      matching: find.byWidgetPredicate(
        (Widget w) => w is AnimatedPositioned && w.height == 42,
      ),
    );

/// The squircle fill the slider paints.
ShapeDecoration sliderDecoration(WidgetTester tester) {
  final Finder box = find.descendant(
    of: sliderOf,
    matching: find.byType(DecoratedBox),
  );
  return tester.widget<DecoratedBox>(box).decoration as ShapeDecoration;
}

/// The squircle radius the capsule is actually built with.
///
/// `overhopSquircleShape(r)` = `ContinuousRectangleBorder(circular(r × 1.45))`,
/// so the *nominal* `kRadiusNavItem` and the *drawn* radius differ by
/// [kSquircleFactor]. Expressing it as the product keeps the assertion honest
/// about which number it is pinning.
BorderRadius drawnRadiusOf(ShapeDecoration decoration) {
  final ShapeBorder shape = decoration.shape;
  expect(shape, isA<ContinuousRectangleBorder>(),
      reason: 'Overhop 的圆角走连续曲率（overhopSquircleShape），不再是普通圆角矩形');
  return (shape as ContinuousRectangleBorder).borderRadius as BorderRadius;
}

void main() {
  testWidgets('宽屏左栏：选中项 = 内缩的圆角胶囊（不是整条直角块）', (WidgetTester tester) async {
    useSurfaceSize(tester, const Size(1280, 800));
    final FakeBackend backend = Scenarios.e14NarrowFold();
    addTearDown(backend.dispose);
    await pumpShell(tester, backend: backend, settle: true);

    final Rect railRect = tester.getRect(find.byType(NavRail));
    // The default module is 会话 (ShellModule.values.first) — slot 0.
    expect(sliderOf, findsOneWidget,
        reason: '一个滑块，不是四项各自一块');

    final ShapeDecoration decoration = sliderDecoration(tester);

    // ① 填充：Overhop 的实心高亮面（浅色 = cardSurface #FFFFFF），不是种子色浅叠。
    expect(decoration.color, const Color(0xFFFFFFFF),
        reason: 'selection = cardSurface(theme)：一块比 surfaceRail(#F3F4F7) 更亮的白面');
    // 选中时还有那 1px 发丝线 —— 白面落在浅灰导轨上，靠线读出边界。
    final OutlinedBorder shape = decoration.shape as OutlinedBorder;
    expect(shape.side.width, 1,
        reason: '选中项画 1px 发丝线（dividerColor）');
    expect(shape.side.color, kDividerColor);

    // ② 形状变：连续曲率圆角胶囊，半径 = kRadiusNavItem × kSquircleFactor。
    expect(drawnRadiusOf(decoration),
        BorderRadius.circular(kRadiusNavItem * kSquircleFactor));
    // 那个名义半径仍然钉在 12（判据本体，值漂了这条要一起改）。
    expect(kRadiusNavItem, 12);

    // ③ 内缩：不铺满整条 rail，两侧各留 kNavItemInset。
    final Rect r = tester.getRect(sliderOf);
    expect(r.width, lessThan(railRect.width));
    expect(r.left - railRect.left, closeTo(kNavItemInset, 0.6));
    expect(railRect.right - r.right, closeTo(kNavItemInset, 0.6));

    // ④ 高度与节距（施工单 §2-D2 的字面量）：每项固定 42、节距 45。
    expect(r.height, 42, reason: '每项固定高 42');
    expect(
      r.top - railRect.top > 0,
      isTrue,
    );

    // ⑤ 切到「设置」后，滑块**滑到第 4 项**（top = 3 × 45 + 1.5），且全程只有一个。
    await tester.tap(find.text(ShellModule.settings.label));
    await tester.pumpAndSettle();
    expect(sliderOf, findsOneWidget);
    final Rect moved = tester.getRect(sliderOf);
    expect(moved.top - r.top, closeTo(3 * 45.0, 0.01),
        reason: 'AnimatedPositioned(top: index * 45.0) —— 白卡顺滑下移三格');
    expect(moved.left, closeTo(r.left, 0.01));
  });

  testWidgets('未选中项仍然是透明的（形状改动不能顺带把别人也点亮）',
      (WidgetTester tester) async {
    useSurfaceSize(tester, const Size(1280, 800));
    final FakeBackend backend = Scenarios.e14NarrowFold();
    addTearDown(backend.dispose);
    await pumpShell(tester, backend: backend, settle: true);

    // The four entries themselves paint **nothing**: the only fill in the rail's
    // module list is the one slider (`DecoratedBox` under `AnimatedPositioned`).
    // If a row ever lit its own background again, this count would go up.
    expect(sliderOf, findsOneWidget);
    final List<DecoratedBox> fills = tester
        .widgetList<DecoratedBox>(
          find.descendant(
            of: find.byType(NavRail),
            matching: find.byType(DecoratedBox),
          ),
        )
        .where((DecoratedBox box) {
          final Decoration d = box.decoration;
          return d is ShapeDecoration &&
              d.shape is ContinuousRectangleBorder &&
              d.color != null &&
              d.color != Colors.transparent;
        })
        .toList(growable: false);
    expect(fills.length, 1,
        reason: '只有选中滑块画填充；未选中的三项必须是透明的');
  });
}
