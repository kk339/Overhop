/// The **desktop** path to the 关于 content — and its shape since 0.2.74.
///
/// **History, because it is the point.** Until 0.2.24 `AboutPage` was reachable
/// only from the phone body: `lib/ui/shell/list_pane.dart` mounts the same
/// `SettingsBody` for `ShellModule.settings` on every layout, but
/// `SettingsBody` branches on `context.deps.platform.isMobile`
/// (`settings_body.dart` → `_phoneBody` / the one-column desktop branch) and the
/// 关于 row lived **only** in `_phoneBody`; the desktop rendered 名称 / 保存位置 /
/// 接收模式 and stopped. `AboutPage` had no second reference anywhere in `lib/`,
/// and the Windows runner registers no menu entry, so on a desktop build the page
/// could not be opened at all. That assumption ("the same body is mounted,
/// therefore the desktop has it") is exactly what this file was written to test —
/// and it was false.
///
/// **0.2.24–0.2.73** the desktop's entry was a 「关于我们」 row at the bottom of
/// the 传输与网络 card, and it `push`ed `AboutPage` over the shell — **all three
/// columns covered**, which the user rejected (「直接把三栏全部盖住实在是有点
/// 奇怪」). **Since 0.2.74** 关于 is the middle column's third card and the
/// **right pane renders the body in place**; nothing is pushed, so the rail and
/// the settings columns stay where they are.
///
/// Direction 1 below is therefore still a real walk — **launch → rail 「设置」 →
/// 关于 card → content in the right pane**, never `initialModule`, because taking
/// that shortcut is what would have hidden the missing entry in the first place —
/// plus the new assertion that **no page was pushed**.
///
/// Direction 2 keeps the phone honest at the same time: the same shell with a
/// phone platform still opens the full page, so a desktop fix cannot quietly
/// become a phone regression.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:lanlink_app/app_info.dart';
import 'package:lanlink_app/ui/about_page.dart';
import 'package:lanlink_app/ui/shell/shell_module.dart';

import '../support/fakes.dart';
import '../support/pump_app.dart';

void main() {
  testWidgets(
      '★ DESKTOP: launch → rail 「设置」 → 「关于」 card really renders the About '
      'content in the right pane, with no page pushed over the columns',
      (WidgetTester tester) async {
    // Wide enough for `ShellLayout.wide`, so the rail draws its labels (a
    // collapsed rail has no 「设置」 text to tap) — and tall enough that the
    // third entry card is inside the entry column's viewport.
    useSurfaceSize(tester, const Size(1400, 1000));
    final FakeBackend backend = FakeBackend();
    addTearDown(backend.dispose);
    // `mobile` stays false: this is the desktop build.

    // 1) Start where the app starts: the conversations module.
    await pumpShell(tester, backend: backend, settle: true);
    expect(find.byType(AboutPage), findsNothing);
    expect(find.byType(AboutBody), findsNothing);

    // 2) The rail lists every module; 「设置」 is one of them (NavRail iterates
    //    `ShellModule.values`).
    expect(find.text(ShellModule.settings.label), findsOneWidget,
        reason: 'the wide rail shows labels, so 设置 is a visible target');
    await tester.tap(find.text(ShellModule.settings.label));
    await tester.pumpAndSettle();

    // 3) The desktop settings pane is up …
    expect(find.text('本机名称'), findsOneWidget);
    expect(find.text('保存位置'), findsOneWidget);

    // 4) ★ …and it carries the 关于 card, with the version as its subtitle.
    final Finder aboutCard =
        find.byKey(const ValueKey<String>('settings-entry-about'));
    expect(aboutCard, findsOneWidget,
        reason: 'without this card the desktop cannot reach 关于 at all');
    expect(
      find.descendant(of: aboutCard, matching: find.text('版本 $kAppVersion')),
      findsOneWidget,
      reason: 'the version is `kAppVersion`, one constant, both layouts',
    );

    // 5) ★ Tapping it renders the content **in place**: the shell is still
    //    there (rail + entry column), i.e. no route covered the window, and the
    //    body is the same one the phone's page draws.
    await tester.tap(aboutCard);
    await tester.pumpAndSettle();

    expect(find.byType(AboutPage), findsNothing,
        reason: 'the full-page push is what 0.2.74 removed — it covered the '
            'three columns');
    expect(find.byType(AboutBody), findsOneWidget);
    expect(find.text(ShellModule.settings.label), findsOneWidget,
        reason: 'the rail is still mounted: the window was never covered');
    expect(find.byKey(const ValueKey<String>('settings-entry-transfer')),
        findsOneWidget,
        reason: 'the entry column is still mounted too');

    // Two facts only the content itself can satisfy. `findsOneWidget` for the
    // slogan — the head shows 「版本 …」, so the body is the only place it is
    // painted.
    expect(find.text(AboutBody.slogan), findsOneWidget);
    expect(find.text('© 2026 lanlink'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      '★ the SAME shell with a phone platform still opens 关于我们 → AboutPage — '
      'the desktop entry did not change the phone',
      (WidgetTester tester) async {
    // A tall surface: `_phoneBody` is a Flix-style page and the About card is the
    // third group, below the fold of a default 800×600 window.
    useSurfaceSize(tester, const Size(600, 1200));
    final FakeBackend backend = FakeBackend();
    addTearDown(backend.dispose);
    backend.platform.setMobile(true);

    await pumpShell(
      tester,
      initialModule: ShellModule.settings,
      backend: backend,
      settle: true,
    );

    final Finder aboutRow = find.text('关于我们');
    expect(aboutRow, findsOneWidget);
    expect(find.text('版本 $kAppVersion'), findsOneWidget);

    await tester.tap(aboutRow);
    await tester.pumpAndSettle();
    expect(find.byType(AboutPage), findsOneWidget);
    expect(find.text(AboutBody.slogan), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      '★ DESKTOP, narrow window: no right pane to render 关于 in, so the single '
      'column keeps a 关于我们 row that opens the page — 关于 stays reachable on '
      'every desktop shape', (WidgetTester tester) async {
    // 600×800 on a **desktop** platform lands in the narrow shell: one column,
    // no detail pane. `SettingsBody` cannot hand `AboutBody` to a right column
    // there, so that layout keeps the row (and its pushed page) — the failure
    // this guards is 关于 becoming unreachable exactly where the three-card
    // column is not drawn.
    useSurfaceSize(tester, const Size(600, 800));
    final FakeBackend backend = FakeBackend();
    addTearDown(backend.dispose);
    // `mobile` stays false.

    await pumpShell(
      tester,
      initialModule: ShellModule.settings,
      backend: backend,
      settle: true,
    );

    final Finder aboutRow = find.text('关于我们');
    expect(aboutRow, findsOneWidget,
        reason:
            'the narrow desktop layout has no right pane, so it needs a door');
    expect(find.text('版本 $kAppVersion'), findsOneWidget);

    await tester.tap(aboutRow);
    await tester.pumpAndSettle();
    expect(find.byType(AboutPage), findsOneWidget);
    expect(find.byType(AboutBody), findsOneWidget);
    expect(find.text('© 2026 lanlink'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
