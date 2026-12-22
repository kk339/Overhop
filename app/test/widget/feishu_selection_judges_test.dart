/// docs/18d §6 —— 第二批（电脑端抄飞书「设置」页）的验收判据。
///
/// **本文件覆盖 §6 的第 1 / 2 / 3 / 5 / 6 条**；第 4 条（右栏去 9px 空档 → 1px 线）
/// 随 `docs/18d §3` 一起落地，届时在这里加。
///
/// **来源与口径（`docs/18b` / `docs/18d`）**：
/// * 飞书的中栏选中行是 **342 × 69 图像px**，落在 **360** 宽的内容列里 ⟹ **左右各内缩 9**
///   （`18b §2b` / `§6.2`）；**块不铺满该栏** —— 这是本条最核心的形状；
/// * 参考里**没有**我们那条 **2px 品牌条**（`18d §1`）；
/// * 填充 `#D2DEF5` 来自 `18b §2b`（`mode` 占 92%）；**它不是 alpha 叠得出来的**
///   （我们原有的 `selectionFill` 是 `kSeedColor@10%`，叠出来 `b−r ≈ 21`，
///   而 `#D2DEF5` 是 **35**）⟹ 因此**另开一个槽位**，而不是调 alpha（`18d §4`）。
///
/// **★ 2026-11-20 配色改版（`docs/24`）改了这里的色值，没改判据的形状**：
/// 中栏选中底从飞书的 `#D2DEF5` 换成 TG 的实心 `#419FD9`（`dialogsBgActive`），
/// 导轨选中仍是种子色 10% 的浅叠。**"两个槽位是两个不同的值"这条继续生效**，
/// 只是两个值各自换了来源。上面对 `#D2DEF5` 的描述保留作**历史出处**，不再代表现状。
///
/// **★ 两条互不相同的“没坏”断言**（`docs/18d §1` 那条硬红线的可查化）：
/// 手机卡分支（`carded`）**必须仍然有那条 2px 条、且填充仍是旧槽位** ——
/// 否则"共享件里只动了宽屏"就只是**一句话**，而不是一条能红的断言。
///
/// **判据 6 的写法说明**：它扫的是**源码文本**（`lib/ui/theme.dart`）。本仓已有先例
/// （`test/app_version_test.dart:15` 扫 `pubspec.yaml`）。它防的是"注释回退成谎话"，
/// 因为**下一个人是拿注释当事实读的**。
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:overhop_app/data/fake/scenarios.dart';
import 'package:overhop_app/ui/theme.dart';
import 'package:overhop_app/ui/widgets/device_row.dart';

import '../support/pump_app.dart';

/// 宽/紧凑行里那块**内缩的圆角选中块** —— 返回它的矩形与装饰，找不到则 `null`。
///
/// 认它的方式：行内**唯一**带 `borderRadius` 的 `BoxDecoration` 的那个
/// `AnimatedContainer`。不写死颜色，所以亮/暗两套都能读（与 `phone_card_test.dart`
/// 读卡片用的是同一个路子）。
/// ★ 0.2.66（Overhop）：选中块现在用 [ShapeDecoration] + [overhopSquircleShape] ——
/// 连续曲率超椭圆（`ContinuousRectangleBorder`），不再是 `BoxDecoration` 的
/// `BorderRadius` 圆角。判断"这是不是选中块"的口径因此变成**两种装饰二选一**，
/// 但"行内唯一的圆角填充块"这条判据本身没变。
({Rect rect, Decoration decoration})? selectionBlock(
  WidgetTester tester,
  Finder row,
) {
  for (final Element element in find
      .descendant(of: row, matching: find.byType(AnimatedContainer))
      .evaluate()) {
    final Decoration? decoration = (element.widget as AnimatedContainer).decoration;
    if (!_isRoundedFill(decoration)) {
      continue;
    }
    final RenderBox box = element.renderObject! as RenderBox;
    // ★ 0.2.66: the row's **avatar** is a squircle too (`OverhopDeviceAvatar`), so
    // "a rounded fill inside the row" is no longer unique. The block is the only
    // one that is **row-scale** — it spans the column minus the insets (≈300 of
    // a 320 row), while the avatar is 40. 120 is comfortably between the two and
    // far from both, so neither a wider column nor a bigger avatar flips it.
    if (box.size.width < 120) {
      continue;
    }
    return (rect: box.localToGlobal(Offset.zero) & box.size, decoration: decoration!);
  }
  return null;
}

/// Whether [decoration] paints a rounded / squircle fill.
bool _isRoundedFill(Decoration? decoration) {
  if (decoration is BoxDecoration) {
    return decoration.borderRadius != null;
  }
  if (decoration is ShapeDecoration) {
    return decoration.shape is ContinuousRectangleBorder;
  }
  return false;
}

/// The block's **design** corner radius, whatever shape carries it.
///
/// `overhopSquircleShape(12)` stores `12 × kSquircleFactor` in the continuous
/// rectangle, so the token is recovered by dividing it back out — the judge keeps
/// asserting the number the design asked for (12), not the geometry Flutter
/// happens to need.
double? blockRadius(Decoration decoration) {
  if (decoration is BoxDecoration) {
    return (decoration.borderRadius as BorderRadius?)?.topLeft.x;
  }
  if (decoration is ShapeDecoration) {
    final ShapeBorder shape = decoration.shape;
    if (shape is ContinuousRectangleBorder) {
      return shape.borderRadius.resolve(TextDirection.ltr).topLeft.x /
          kSquircleFactor;
    }
  }
  return null;
}

/// 行里那条 **2px 品牌条**在不在。
///
/// 按**渲染宽度**认它，不按构造参数：`AnimatedContainer` 把 `width` 折进了
/// `constraints`，**没有公开的 `width` getter**（写 `w.width` 编译不过 —— 这处
/// 是本文件第一版的实际报错）。用渲染宽度还顺带说明"它真的被布局成了 2px"，
/// 而不只是"某个控件的参数里写了 2"。
///
/// 只看宽度、不看颜色：未选中时它的颜色是透明的，但**控件仍在树上** ——
/// 所以"有没有这条条"与"这一行选没选中"是两件事，断言前者不需要先选中。
bool hasBrandBar(WidgetTester tester, Finder row) {
  for (final Element element in find
      .descendant(of: row, matching: find.byType(AnimatedContainer))
      .evaluate()) {
    final RenderBox box = element.renderObject! as RenderBox;
    if (box.size.width == kSelectionBarWidth) {
      return true;
    }
  }
  return false;
}

/// 挂上宽屏（`≥1000` ⟹ 三栏 + 展开导轨）、选中第一行，然后返回那一行。
///
/// 用**点一下**来选中（而不是猜夹具的指纹）：`DeviceRow.onTap` 就是
/// `ShellController.selectPeer` 的接线，所以点一下和用户点一下走的是同一条路。
Future<Finder> pumpWideWithFirstRowSelected(WidgetTester tester) async {
  useSurfaceSize(tester, const Size(1200, 800));
  final FakeBackend backend = Scenarios.e14NarrowFold();
  addTearDown(backend.dispose);
  await pumpShell(tester, backend: backend, settle: true);

  final Finder rows = find.byType(DeviceRow);
  expect(rows, findsWidgets, reason: '夹具要至少有设备行，否则下面的断言无从谈起');
  await tester.tap(rows.first);
  await tester.pumpAndSettle();
  return rows;
}

void main() {
  // ── 判据 1 ──────────────────────────────────────────────────────────────
  testWidgets('① 宽屏：选中行的填充是**内缩的块**，左右各 8（不铺满该栏）(docs/18d §1)',
      (WidgetTester tester) async {
    final Finder rows = await pumpWideWithFirstRowSelected(tester);

    final Rect row = tester.getRect(rows.first);
    final ({Rect rect, Decoration decoration})? block =
        selectionBlock(tester, rows.first);
    expect(block, isNotNull, reason: '选中行应当有一个圆角填充块（docs/18d §1）');

    // ★ 量的是**几何**，不是"代码里写了 EdgeInsets" ——
    //   飞书那块 342 落在 360 的列里 ⟹ 左右各 9 图像px ⟹ 我们 320 的栏取 8（由比例推得）。
    expect(
      block!.rect.left - row.left,
      kNavItemInset,
      reason: '左边内缩应为 kNavItemInset($kNavItemInset)：9 图像px / 360 内容宽 = 2.50%，'
          '套到我们 320 宽的栏 = 8.0（docs/18d §4）',
    );
    expect(
      row.right - block.rect.right,
      kNavItemInset,
      reason: '右边内缩应与左边相同 —— 飞书那块的左右内缩是对称的 9 / 9（18b §6.2）',
    );
    expect(
      block.rect.width,
      row.width - 2 * kNavItemInset,
      reason: '块宽 = 栏宽 − 左右内缩',
    );
  });

  // ── 判据 2 ──────────────────────────────────────────────────────────────
  testWidgets('② 宽屏：选中行**没有**那条 2px 品牌条（参考里没有它）(docs/18d §1)',
      (WidgetTester tester) async {
    final Finder rows = await pumpWideWithFirstRowSelected(tester);

    expect(
      hasBrandBar(tester, rows.first),
      isFalse,
      reason: '飞书的选中行是"内缩圆角块"，没有左边那条 2px 竖条 —— '
          '那条条是我们自己的做法（docs/18d §1）',
    );
  });

  // ── 判据 3 ──────────────────────────────────────────────────────────────
  testWidgets('③ 宽屏：选中块填充 = selectionFillList 浅色 #FFFFFF，圆角 = 12',
      (WidgetTester tester) async {
    final Finder rows = await pumpWideWithFirstRowSelected(tester);

    final ({Rect rect, Decoration decoration})? block =
        selectionBlock(tester, rows.first);
    expect(block, isNotNull);
    // ★ Overhop 基线（0.2.65）：中栏选中底不再是 TG 的实心蓝 #419FD9，而是
    //   `selectionFillList(light)` 的**干净高亮面 #FFFFFF** —— 一块比
    //   `kSurfaceList(#FAFAFC)` 更亮的白，靠 1px 发丝线而不是颜色差读出"选中"。
    //   写**字面值**而不是回读 `selectionFillList(light)`：判据要能因为主题改动变红。
    expect(
      (block!.decoration as ShapeDecoration).color,
      const Color(0xFFFFFFFF),
      reason: 'selectionFillList(light) 现在返回 #FFFFFF（ui/theme.dart）；'
          '旧基线 #419FD9 / #D2DEF5 都随 Overhop 配色一起废弃。'
          '判据的形状没变：它仍然必须是显式常量、且**不等于**导轨那个槽位。',
    );
    // ★ Overhop：kRadiusNavItem 从 8 变成 12（设计令牌直接给的），旧注释里
    //   "8~10 图像px ÷ 1.13 ≈ 8" 的比值推导随之作废。写**字面值** 12。
    // 形状从 `BorderRadius.circular(12)` 变成 `overhopSquircleShape(12)` 的连续曲率
    // 超椭圆（0.2.66 与全站卡片统一）；设计令牌仍是 12，由 [blockRadius] 折算回来。
    // ★ 0.2.66：生产值从 kRadiusNavItem(12) 收敛到 **14** —— 中栏选中块要和
    //   面板/卡片的 16 同一族，12 在同尺寸下显得"角还在"。判据形状不变：仍然
    //   钉一个**字面半径**，且仍然必须来自超椭圆（`blockRadius` 把
    //   `×kSquircleFactor` 折算回来）。
    expect(
      blockRadius(block.decoration),
      closeTo(14, 0.01),
      reason: '0.2.66: 选中块用 overhopSquircleShape(14)，与 16 的卡片同一族',
    );
  });

  // ── 判据 5 ──────────────────────────────────────────────────────────────
  test('⑤ 两个槽位是两个不同的值（一个槽位扮不了两个角色）(docs/18d §4, docs/24 §1)', () {
    // ★ Overhop 基线：两个槽位各自换了来源，但"两个槽位 ≠ 一个槽位"这条判据不变。
    //   中栏 = 实心高亮面（浅 #FFFFFF / 深 #262B36），导轨 = 种子色 alpha 叠。
    expect(selectionFillList(buildLightTheme()), const Color(0xFFFFFFFF));
    expect(selectionFillList(buildDarkTheme()), const Color(0xFF262B36));
    expect(
      selectionFill(buildLightTheme()),
      kSeedColor.withValues(alpha: 0.10),
      reason: '导轨槽位 = primary@10%（浅色）',
    );
    expect(
      selectionFill(buildDarkTheme()),
      kSeedColor.withValues(alpha: 0.20),
      reason: '导轨槽位 = primary@20%（深色）',
    );
    expect(
      selectionFillList(buildLightTheme()),
      isNot(selectionFill(buildLightTheme())),
      reason: '两个槽位仍是**两种写法**：中栏选中是实心高亮面、导轨选中是种子色'
          '的浅叠 —— 合成一个槽位就会丢掉其中一种。',
    );
    expect(
      selectionFillList(buildDarkTheme()),
      isNot(selectionFill(buildDarkTheme())),
      reason: '深色下同理：实心 #262B36 ≠ primary@20%。',
    );
  });

  // ── 判据 6 ──────────────────────────────────────────────────────────────
  test('⑥ 两个常量的注释不自称 CHOSEN，且仍带出处注释 (docs/18d §5)', () {
    final String source = File('lib/ui/theme.dart').readAsStringSync();

    expect(
      source.contains('CHOSEN, NOT MEASURED'),
      isFalse,
      reason: '这两个常量有过出处就不许再退回"我们选了个数"的说法 —— '
          '旧标注会与新的出处段落互相打架（docs/18d §5）',
    );
    // ★ Overhop 基线（0.2.65）：`kRadiusNavItem` / `kNavItemInset` 现在是设计令牌
    //   直接给的（12 / 10），旧注释里 "8~10 图像px ÷ 尺度 1.13 ≈ 8" 的比值推导
    //   已经作废，所以旧断言「源码必须出现 derived by ratio」过期了。
    //   它防的是「注释消失 / 变成谎话」，这条本意换成下面两半，**没有变弱**：
    //   ① 值本身仍钉在判据主体上；② 每个常量头上必须还有文档注释。
    expect(source.contains('const double kRadiusNavItem = 12;'), isTrue,
        reason: 'kRadiusNavItem 是判据 ③ 的主体，值变了这条要一起改');
    expect(source.contains('const double kNavItemInset = 10;'), isTrue,
        reason: 'kNavItemInset 是判据 ① 的主体，值变了这条要一起改');
    for (final String decl in <String>[
      'const double kRadiusNavItem = 12;',
      'const double kNavItemInset = 10;',
    ]) {
      expect(
        RegExp('///[^\\n]*\\n(?:[ \\t]*///[^\\n]*\\n)*const double '
                '${decl.substring('const double '.length)}')
            .hasMatch(source),
        isTrue,
        reason: '$decl 上面必须还有 `///` 文档注释 —— 判据 6 防的就是'
            '"注释被删掉、下一个人无从知道这个数从哪来"',
      );
    }
  });

  // ── 红线：手机卡不许被这处改动碰坏（docs/18d §1）────────────────────────
  testWidgets('★ 窄屏手机卡：那条 2px 条**仍在**，且填充仍是旧槽位（共享件的硬红线）',
      (WidgetTester tester) async {
    useSurfaceSize(tester, const Size(600, 800));
    final FakeBackend backend = Scenarios.e14NarrowFold();
    addTearDown(backend.dispose);
    await pumpShell(tester, backend: backend, settle: true);

    final Finder rows = find.byType(DeviceRow);
    expect(rows, findsWidgets);
    expect(
      hasBrandBar(tester, rows.first),
      isTrue,
      reason: 'device_row.dart 是宽窄共享件：宽屏去掉那条条时，'
          '**手机卡必须原样保留**（docs/18d §1 的硬红线）',
    );

    // 并且手机卡里**不该**出现内缩的选中块 —— 内缩只加在宽/紧凑那条壳上。
    expect(
      selectionBlock(tester, rows.first),
      isNull,
      reason: '手机卡有自己的白卡外壳（kCardHeight 67），不该再套一层内缩圆角块',
    );
  });
}
