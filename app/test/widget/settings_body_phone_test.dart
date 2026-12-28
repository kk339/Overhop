import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:overhop_app/app_info.dart';
import 'package:overhop_app/data/fake/scenarios.dart';
import 'package:overhop_app/domain/platform_ports.dart'
    show ViewInDownloadsOutcome;
import 'package:overhop_app/ui/panes/settings_body.dart';
import 'package:overhop_app/ui/shell/shell_module.dart';
import 'package:overhop_app/ui/theme.dart';
import 'package:overhop_app/ui/widgets/accept_toggle.dart';

import '../support/pump_app.dart';

/// The phone software-settings page, aligned with Flix (docs/18 §3.5).
///
/// Judgements only — no probing of private widgets: everything here reads the
/// rendered tree, which is what the user sees.
/// ★ **Overhop 基线（0.2.65）加了「外观」卡**（`AppearanceSettingsSection`：外观模式
/// + 主题强调色），整页比上一版高了一屏。手机设置页是 `ListView`，屏幕外的行
/// **根本不 build** —— `find.text('关于我们')` 因此从"找得到"变成"找不到"，
/// 但那一行**没有消失**，只是落到了折线以下。所以下面几条用例先滚过去再断言，
/// 判据本身（那一行在、版本挂在它上面、退出软件自成一卡）一条都没改。
Future<void> scrollTo(WidgetTester tester, Finder target) async {
  await tester.dragUntilVisible(
    target,
    find
        .descendant(of: find.byType(SettingsBody), matching: find.byType(Scrollable))
        .first,
    const Offset(0, -220),
  );
  await tester.pumpAndSettle();
}

void main() {
  Future<void> pumpPhoneSettings(WidgetTester tester) async {
    useSurfaceSize(tester, const Size(600, 800));
    final FakeBackend backend = Scenarios.e16SelectionSync();
    addTearDown(backend.dispose);
    backend.platform.setMobile(true);
    await pumpShell(
      tester,
      initialModule: ShellModule.settings,
      backend: backend,
      settle: true,
    );
  }

  testWidgets('grouped cards: 1px lines inside a group, air between groups',
      (WidgetTester tester) async {
    await pumpPhoneSettings(tester);

    // Inside a group the rows are divided by hairlines (docs/18 §2.1/§3.5).
    final Iterable<Divider> dividers = tester
        .widgetList<Divider>(find.byType(Divider))
        .where((Divider d) => d.thickness == 1);
    expect(dividers.length, greaterThanOrEqualTo(2),
        reason: 'the settings card is divided by 1px lines');

    // Between groups it is air, not a line.
    //
    // ★ Overhop（0.2.65）：量的是**相邻的两张卡** —— 「关于我们」和它下面的
    //   「退出软件」。上一版这里量的是 本机名称 → 关于我们，但新加的「外观」卡和
    //   「手动添加的设备」卡把这两行隔开了，它们已经不是相邻卡了（那条断言会变成
    //   "隔了两张卡当然有空气"的假通过）。判据本意没变：**两组之间是空气，不是线**。
    await scrollTo(tester, find.text('退出软件'));
    final Rect about = tester.getRect(find.text('关于我们'));
    final Rect exit = tester.getRect(find.text('退出软件'));
    expect(exit.top - about.bottom, greaterThanOrEqualTo(kCardGap),
        reason: '两张卡之间留 kCardGap 的空气；贴在一起说明卡片边界塌了');
    // …and the air is *air*: no divider is painted in the band between the two
    // cards (a 1px line is the **inside** of a card, docs/18 §2.1).
    for (final Element element in find.byType(Divider).evaluate()) {
      final RenderBox box = element.renderObject! as RenderBox;
      final Rect line = box.localToGlobal(Offset.zero) & box.size;
      expect(
        line.top >= exit.top || line.bottom <= about.bottom,
        isTrue,
        reason: '卡片之间的空气里不许夹一条分隔线（组内才是线）',
      );
    }
  });

  testWidgets(
      '「退出软件」 is its own card: centred red from the dangerAction SLOT, and '
      'no arrow (it performs, it does not navigate)',
      (WidgetTester tester) async {
    await pumpPhoneSettings(tester);
    await scrollTo(tester, find.text('退出软件'));

    final Text exit = tester.widget<Text>(find.text('退出软件'));
    expect(exit.style?.color, dangerAction,
        reason: 'the colour must come from the slot, never a hex written here');
    expect(exit.textAlign, TextAlign.center);

    // No chevron in that row: a › would promise navigation it does not do.
    final Finder exitRow = find
        .ancestor(of: find.text('退出软件'), matching: find.byType(ListTile))
        .first;
    expect(
      find.descendant(of: exitRow, matching: find.byIcon(Icons.chevron_right)),
      findsNothing,
    );
  });

  testWidgets(
      'the version rides on 「关于我们」, and there is NO 「检查更新」 row — a '
      'check we cannot perform must not get a look-tappable entry',
      (WidgetTester tester) async {
    await pumpPhoneSettings(tester);
    await scrollTo(tester, find.text('关于我们'));

    expect(find.text('关于我们'), findsOneWidget);
    expect(find.text('版本 $kAppVersion'), findsOneWidget);

    final Finder aboutRow = find
        .ancestor(of: find.text('关于我们'), matching: find.byType(ListTile))
        .first;
    final ListTile about = tester.widget<ListTile>(aboutRow);
    expect(about.onTap, isNotNull, reason: 'this row really opens a page');
    expect(
      find.descendant(of: aboutRow, matching: find.text('版本 $kAppVersion')),
      findsOneWidget,
      reason: 'the version is this row\'s value, not a separate entry',
    );

    expect(find.text('检查更新'), findsNothing,
        reason: 'no update server: that row could only ever be decorative');
  });

  testWidgets(
      '★ the receive switch is HERE and still switches — after the bottom row '
      'was removed this is the only place 接收模式 can be turned off',
      (WidgetTester tester) async {
    useSurfaceSize(tester, const Size(600, 800));
    final FakeBackend backend = Scenarios.e16SelectionSync();
    addTearDown(backend.dispose);
    backend.platform.setMobile(true);
    await pumpShell(
      tester,
      initialModule: ShellModule.settings,
      backend: backend,
      settle: true,
    );

    expect(find.byType(AcceptToggle), findsOneWidget);
    expect(find.text('接收模式'), findsOneWidget,
        reason: 'our name, not Flix\'s 自动接收 — different semantics');

    // 0.2.25: the app now starts receivable, so the first tap is the one that
    // turns receiving **off** — which is exactly the direction this test was
    // written for ("this is the only place 接收模式 can be turned off"). The
    // second tap proves it can be turned back on, so a switch stuck in one
    // position still fails here.
    expect(backend.transfer.accepting, isTrue);
    await tester.tap(find.byType(AcceptToggle));
    await tester.pumpAndSettle();
    expect(backend.transfer.accepting, isFalse,
        reason: 'if this stops working, receiving can never be turned off');

    await tester.tap(find.byType(AcceptToggle));
    await tester.pumpAndSettle();
    expect(backend.transfer.accepting, isTrue);
  });

  testWidgets(
      '④b (0.2.23 → 0.2.26): 文件保存位置 states where the files really go and '
      'now OPENS that folder — it still does not open an editor',
      (WidgetTester tester) async {
    // ─────────────────────────────────────────────────────────────────────────
    // ★ HISTORY — why this test exists at all, and why its assertions changed
    //   twice.
    //
    // It was written to catch "灰字有路径，只是点开空白": `SettingsController.load()`
    // runs from `shell_page.dart` when the shell starts, and on a phone the
    // initial module is the CONVERSATION list — so by the time 设置 is opened the
    // load has already been delivered, and `addListener` never replays it. The
    // field controllers therefore opened on `''` while the row above showed the
    // real path. Starting where the app starts (list), letting the load settle,
    // and only then tapping 设置 is the ordering in which that defect appears —
    // so that ordering is kept.
    //
    // **0.2.23** deleted the editor that bug lived in: on Android
    // `settings.saveDirectory` is only the receiver's temporary landing spot
    // (`/data/user/0/<pkg>/files/lanlink/received`) and the file is published to
    // `Download/lanlink` and deleted from it, so 「更改位置」 promised something the
    // app never did. The row became a plain statement.
    //
    // **0.2.26** made that statement tappable again — not as an editor, but as
    // "open the folder". The user's report («点了没反应，是故意为之还是bug呢»)
    // is the reason: a read-only row that *looks* like a destination reads as a
    // bug. So the assertions below changed from "nothing may happen" to "exactly
    // one thing happens: the folder opens", and the "no editor" half is kept.
    // ─────────────────────────────────────────────────────────────────────────
    useSurfaceSize(tester, const Size(600, 800));
    final FakeBackend backend = Scenarios.e16SelectionSync();
    addTearDown(backend.dispose);
    backend.platform.setMobile(true);
    // This page's row opens a folder, so the platform must offer the action (the
    // fake defaults to "this platform has none").
    backend.platform.setSupportsViewInDownloads(true);

    // Start on the app's real initial module (conversations), not on settings.
    await pumpShell(tester, backend: backend, settle: true);
    // Let the settings load finish *before* the page exists — the phone's order.
    await tester.pumpAndSettle();

    await tester.tap(find.byIcon(Icons.settings_outlined));
    await tester.pumpAndSettle();

    // 2A: Phone settings puts 「设置」 in the AppBar and omits the redundant
    // large 「软件设置」 headline in the body so the first card sits cleanly
    // right under the bar.
    final Widget? barTitle = tester.widget<AppBar>(find.byType(AppBar)).title;
    expect(
      barTitle is Text ? (barTitle).data : barTitle,
      '设置',
      reason: 'phone settings shows its title once in the AppBar',
    );
    expect(
      find.text('软件设置'),
      findsNothing,
      reason: 'duplicate large in-body headline is removed',
    );

    // The honest statement — the place the user can actually find — and the hint
    // that says what a tap will do.
    expect(find.text('文件保存位置'), findsOneWidget);
    expect(find.text('下载 / Overhop'), findsOneWidget);
    expect(find.text('点一下选择文件夹'), findsOneWidget);

    // No app-private path anywhere.
    final String current =
        (await backend.platform.loadSettings()).saveDirectory;
    expect(current, isNotEmpty, reason: 'the fixture has a real path');
    expect(find.textContaining('/data/user/0'), findsNothing);
    expect(find.text(current), findsNothing,
        reason: 'the private landing path is not the user destination');

    // ★ The tap: the folder is opened, and **no editor** appears (0.2.23's
    // decision stands — the directory cannot be changed on a phone).
    await tester.tap(find.text('文件保存位置'));
    await tester.pumpAndSettle();
    // 0.2.29: the row opens a small menu; opening the folder is one tap inside it.
    await tester.tap(find.text('打开文件夹'));
    await tester.pumpAndSettle();
    expect(backend.platform.openDownloadsFolderCalls, 1,
        reason: 'the tap must reach the platform — silence was the complaint');
    expect(find.byType(TextField), findsNothing,
        reason: 'the row is not an editor — nothing may open for editing');
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets(
      'the items we decided NOT to build are absent — not present-but-dead '
      '(docs/18 §8.2)', (WidgetTester tester) async {
    await pumpPhoneSettings(tester);

    for (final String label in <String>[
      '通用',
      '传输',
      '扩展功能',
      '捐赠',
      '推荐给朋友',
      '应用声明',
    ]) {
      expect(find.text(label), findsNothing,
          reason: '$label is deliberately not built; a dead row is worse');
    }
  });

  testWidgets(
      'iOS phone (isMobile && !supportsViewInDownloads): 文件保存位置 points to '
      'Files app, opens Documents folder on tap, and falls back to hint toast',
      (WidgetTester tester) async {
    useSurfaceSize(tester, const Size(600, 800));
    final FakeBackend backend = Scenarios.e16SelectionSync();
    addTearDown(backend.dispose);
    backend.platform.setMobile(true);
    backend.platform.setSupportsViewInDownloads(false);
    backend.platform.viewInDownloadsOutcome = ViewInDownloadsOutcome.opened;

    await pumpShell(
      tester,
      initialModule: ShellModule.settings,
      backend: backend,
      settle: true,
    );

    expect(find.text('文件保存位置'), findsOneWidget);
    expect(find.text('文件 / 我的 iPhone / Overhop'), findsOneWidget);
    expect(find.text('在系统「文件」App 中查看收到的文件'), findsOneWidget);
    expect(find.text('点一下选择文件夹'), findsNothing);
    expect(find.text('下载 / Overhop'), findsNothing);

    // Tapping invokes openDownloadsFolder directly (no Android picker sheet)
    // and stays silent on `opened`.
    await tester.tap(find.text('文件保存位置'));
    await tester.pumpAndSettle();
    expect(backend.platform.openDownloadsFolderCalls, 1);
    expect(find.text('选择文件夹'), findsNothing);
    expect(find.byType(SnackBar), findsNothing);

    // On `noApp` / `unsupported`, displays a helpful hint toast.
    backend.platform.viewInDownloadsOutcome = ViewInDownloadsOutcome.noApp;
    await tester.tap(find.text('文件保存位置'));
    await tester.pumpAndSettle();
    expect(backend.platform.openDownloadsFolderCalls, 2);
    expect(
      find.text('请在系统「文件」App → 我的 iPhone → Overhop 中查看'),
      findsOneWidget,
    );
  });
}
