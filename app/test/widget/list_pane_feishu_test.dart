/// 中栏顶栏的三条几何判据（`list_pane.dart`）。
///
/// **★ 0.2.66（Overhop 像素对齐，施工单 §2-B）把这三条的方向改了，判据本身留下**：
/// 上一版照飞书"几乎不用线"，把标题下的线换成留白、把标题做到 20、把搜索框做成
/// 无描边的填充块。Overhop 原型反过来：三栏顶栏**齐平并各收一条 1px 发丝线**（58 → **64**，UI 复核放宽），
/// 标题收到与右栏设备名同级的 15/w600，搜索框收成 36 高、12 超椭圆、有 1px 描边。
/// 所以这里断言的仍然是**能红的字面值**，只是字面值换成了新规格。
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:lanlink_app/data/fake/scenarios.dart';
import 'package:lanlink_app/ui/shell/list_pane.dart';
import 'package:lanlink_app/ui/shell/shell_module.dart';
import 'package:lanlink_app/ui/theme.dart';

import '../support/pump_app.dart';

Future<void> pumpDesktop(WidgetTester tester) async {
  useSurfaceSize(tester, const Size(1280, 800));
  final FakeBackend backend = Scenarios.e14NarrowFold();
  addTearDown(backend.dispose);
  // The **app's** theme: every value below (`surfaceContainer`, the hairline) is
  // one of our tokens, and `MaterialApp`'s default seed would resolve them to
  // Material's lilacs instead.
  await pumpShell(
    tester,
    backend: backend,
    settle: true,
    theme: buildLightTheme(),
  );
}

void main() {
  testWidgets('② 中栏模块标题下是一条 1px 发丝线，且正好落在 64 的顶栏底边',
      (WidgetTester tester) async {
    await pumpDesktop(tester);
    final Finder line = find.descendant(
      of: find.byType(ListPane),
      matching: find.byType(Divider),
    );
    expect(line, findsOneWidget,
        reason: '施工单 §2-B：中栏与右栏各收一条贯通细线，三栏顶栏因此齐平');

    final Divider divider = tester.widget<Divider>(line);
    expect(divider.height, 1, reason: '一丝，不是一段间距');
    expect(divider.thickness, 1);
    expect(divider.color, kDividerColor, reason: 'dividerColor(light) = #E6E8EE');

    final Rect pane = tester.getRect(find.byType(ListPane));
    expect(
      tester.getRect(line).top,
      moreOrLessEquals(pane.top + kPaneHeaderHeight, epsilon: 0.01),
      reason: '顶栏严格 64（kPaneHeaderHeight）—— 左品牌头/中模块头/右会话头同高',
    );
  });

  testWidgets('④ 中栏标题 = 15 / w600 / letterSpacing -0.2（与右栏设备名同级）',
      (WidgetTester tester) async {
    await pumpDesktop(tester);
    // 该标签在导轨里也有一份 ⟹ 必须限定在 ListPane 内。
    final Text title = tester.widget<Text>(
      find.descendant(
        of: find.byType(ListPane),
        matching: find.text(ShellModule.conversations.label),
      ),
    );
    expect(title.style?.fontSize, 15,
        reason: '施工单 §2-B：从 20 收敛到 15，与右栏设备名同一视觉层级');
    expect(title.style?.fontWeight, FontWeight.w600);
    expect(title.style?.letterSpacing, -0.2,
        reason: '中文字面收紧 0.2，标题不再"浮在空气里"');
  });

  testWidgets('⑦ 搜索框：36 高、12 超椭圆、surfaceContainer + 1px 描边、提示 13',
      (WidgetTester tester) async {
    await pumpDesktop(tester);
    final Finder fieldFinder = find.descendant(
      of: find.byType(ListPane),
      matching: find.byType(TextField),
    );
    final TextField field = tester.widget<TextField>(fieldFinder);
    final InputDecoration decoration = field.decoration!;

    // The field itself paints nothing: the container below owns the fill and the
    // hairline, so there is exactly one of each (`filled: false` + no border).
    expect(decoration.border, InputBorder.none);
    expect(decoration.filled, isFalse,
        reason: '填充由外层 DecoratedBox 提供，避免两层叠加');
    expect(decoration.hintStyle?.fontSize, 13, reason: '施工单 §2-B：提示文字 13');

    expect(tester.getRect(fieldFinder).height, 36,
        reason: '施工单 §2-B：搜索框固定 36 高');

    final ShapeDecoration surface = tester
        .widget<DecoratedBox>(
          find
              .ancestor(
                of: fieldFinder,
                matching: find.byType(DecoratedBox),
              )
              .first,
        )
        .decoration as ShapeDecoration;
    expect(surface.color, const Color(0xFFF6F7FA),
        reason: 'colorScheme.surfaceContainer（light）= #F6F7FA');
    final ShapeBorder shape = surface.shape;
    expect(shape, isA<ContinuousRectangleBorder>(),
        reason: 'overhopSquircleShape(12) —— 连续曲率超椭圆，不是 BorderRadius 圆角');
    expect((shape as ContinuousRectangleBorder).side.width, 1,
        reason: '1px dividerColor 描边');
  });
}
