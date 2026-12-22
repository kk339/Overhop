/// 飞书对照表 第 3 行 —— **"几乎不用线"**：节与节靠**留白**，不靠 1px 分隔线。
///
/// 抄的是：**图1 左栏**（身份块 → 模块项 → 接收开关，之间只有留白，没有横线）。
///
/// 这一条**单变量**：只动导轨里的 [Divider]，别的一概不碰（形状/分栏/分页签都不在其中）。
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:lanlink_app/app_info.dart';
import 'package:lanlink_app/data/fake/scenarios.dart';
import 'package:lanlink_app/ui/shell/nav_rail.dart';

import '../support/pump_app.dart';

void main() {
  testWidgets('宽屏导轨：节与节靠留白，导轨内没有 Divider',
      (WidgetTester tester) async {
    useSurfaceSize(tester, const Size(1280, 800));
    final FakeBackend backend = Scenarios.e14NarrowFold();
    addTearDown(backend.dispose);
    await pumpShell(tester, backend: backend, settle: true);

    final Finder rail = find.byType(NavRail);
    expect(rail, findsOneWidget);

    // ① 不再用线。
    expect(
      find.descendant(of: rail, matching: find.byType(Divider)),
      findsNothing,
      reason: '飞书几乎不用线；节与节靠留白（对照表第 3 行）',
    );

    // ② 结构没被拆掉：顶部品牌行与接收开关都还在（改分隔方式不等于删内容）。
    //
    // ★ UI 拍板（品牌归品牌、身份归身份）：顶部那行从「设备身份头
    // （CircleAvatar + 设备名 + 短指纹）」换成了**品牌行**（logo 方块 + lanlink），
    // 所以这里原来数的 `CircleAvatar` 已经不在导轨里了 —— 断言的**判据**没变
    // （「这一节还在」），只是这一节的**长相**变了：品牌名 + 那个 logo 图标。
    expect(
      find.descendant(of: rail, matching: find.text(kAppName)),
      findsOneWidget,
      reason: '导轨顶部是品牌行：Overhop',
    );
    final Finder brandMark = find.descendant(
      of: rail,
      matching: find.byKey(const ValueKey<String>('nav-rail-brand-mark')),
    );
    expect(
      brandMark,
      findsOneWidget,
      reason: '品牌行左侧是 22×22 矢量 Overhop 品牌徽标（CustomPaint，不引入 Image 节点）',
    );
    expect(tester.widget<CustomPaint>(brandMark).size, const Size.square(22));
    expect(find.textContaining('接收已'), findsWidgets);
  });
}
