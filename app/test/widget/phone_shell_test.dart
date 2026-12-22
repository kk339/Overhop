/// Widget tests for the narrow-window **phone shell** (M5 spec §3.1–§3.4).
///
/// These mount the real [ShellPage] at a phone width (`< 760`) via `pumpShell`,
/// so they exercise the whole shell: the top bar (title + rescan + receive
/// toggle), the **three-tab** bottom navigation, the 文件 tab's `最近文件 /
/// 已归档` segment and the detail-reset on a tab tap.
///
/// Behavioural assertions only: the widget under test is driven through the
/// public shell state and the assertions read what the user sees.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:lanlink_app/app_info.dart';
import 'package:lanlink_app/data/fake/scenarios.dart';
import 'package:lanlink_app/domain/models.dart';
import 'package:lanlink_app/domain/qr_scanner.dart';
import 'package:lanlink_app/ui/panes/archived_list.dart';
import 'package:lanlink_app/ui/panes/conversation_thread.dart';
import 'package:lanlink_app/ui/shell/list_pane.dart';
import 'package:lanlink_app/ui/shell/nav_rail.dart';
import 'package:lanlink_app/ui/shell/phone_tabs.dart';
import 'package:lanlink_app/ui/shell/shell_module.dart';
import 'package:lanlink_app/ui/shell/shell_page.dart';
import 'package:lanlink_app/ui/widgets/device_row.dart';
import 'package:lanlink_app/ui/widgets/overhop_widgets.dart';

import '../support/pump_app.dart';

/// Minimal supported QR scanner stub for verifying the home AppBar `[扫一扫] [+]`.
class _SupportedQrScanner implements QrScannerPort {
  const _SupportedQrScanner();

  @override
  bool get isSupported => true;

  @override
  Future<QrScanResult> scan() async => const QrScanResult.canceled();
}

/// The shell-owned `PopScope` inside [ShellPage].
PopScope<dynamic> _shellPopScope(WidgetTester tester) =>
    tester.widget<PopScope<dynamic>>(
      find.descendant(
        of: find.byType(ShellPage),
        matching: find.byWidgetPredicate((Widget w) => w is PopScope),
      ),
    );

/// A dialable peer for `initialPeer`.
PeerDevice _peer(String fingerprint,
        {required String alias, bool online = false}) =>
    PeerDevice(
      fingerprint: fingerprint,
      alias: alias,
      kind: DeviceKind.desktop,
      isOnline: online,
      lastPort: 53317,
    );

/// The Overhop bottom bar (0.2.66): a **custom** 60 dp bar, not Material's
/// `NavigationBar`, so the tests address it by the key it publishes.
Finder _bottomBar() => find.byKey(const ValueKey<String>('overhop-bottom-bar'));

/// The three destinations' **semantics** labels, in order.
///
/// The bar draws no text at all (icon-only), so the labels only exist in the
/// semantics tree — which is exactly the property these tests care about: the
/// affordance is still *nameable*.
List<String> _tabLabels(WidgetTester tester) => <String>[
      for (final Semantics node in tester.widgetList<Semantics>(
        find.descendant(of: _bottomBar(), matching: find.byType(Semantics)),
      ))
        if (node.properties.label != null) node.properties.label!,
    ];

/// Which destination is highlighted, as an index into [PhoneTab.values].
///
/// Filtered to the **named** nodes: an `Icon` publishes an unlabelled
/// `Semantics` of its own, so the raw widget list alternates
/// destination / icon / destination …
int _selectedIndex(WidgetTester tester) {
  final List<Semantics> nodes = tester
      .widgetList<Semantics>(
        find.descendant(of: _bottomBar(), matching: find.byType(Semantics)),
      )
      .where((Semantics n) => n.properties.label != null)
      .toList(growable: false);
  return nodes.indexWhere((Semantics n) => n.properties.selected == true);
}

void main() {
  testWidgets(
      'narrow: the bottom bar has exactly three destinations (设备/文件/设置) '
      'and the left rail is gone', (WidgetTester tester) async {
    useSurfaceSize(tester, const Size(600, 800));
    final FakeBackend backend = Scenarios.e16SelectionSync();
    addTearDown(backend.dispose);

    await pumpShell(tester, backend: backend, settle: true);

    expect(_bottomBar(), findsOneWidget);
    expect(_tabLabels(tester), <String>['设备', '文件', '设置']);

    // Default tab = 设备 → the conversations list is up.
    expect(_selectedIndex(tester), PhoneTab.devices.index);
    expect(find.byType(DeviceRow), findsWidgets);

    // The collapsed (64px) rail is replaced by the bottom bar on a phone.
    expect(find.byType(NavRail), findsNothing);
  });

  testWidgets(
      'narrow: the bottom bar is ICON-ONLY — the labels are gone from the render '
      'tree, but survive as semantics (docs/18 §2.3)',
      (WidgetTester tester) async {
    useSurfaceSize(tester, const Size(600, 800));
    final FakeBackend backend = Scenarios.e16SelectionSync();
    addTearDown(backend.dispose);

    await pumpShell(tester, backend: backend, settle: true);

    // 1) The bar draws **no text at all** — 0.2.66 replaced the Material bar
    //    (which kept its labels and faded them) with a custom icon-only bar, so
    //    the honest observable is now `findsNothing`, not "opacity is 0".
    expect(
      find.descendant(of: _bottomBar(), matching: find.byType(Text)),
      findsNothing,
      reason: 'the destinations are icons only',
    );

    // 2) Accessibility is not lost: each destination is still named, and the
    //    selected one says so.
    expect(_tabLabels(tester), <String>['设备', '文件', '设置']);
    expect(_selectedIndex(tester), PhoneTab.devices.index);

    // 4) …while the three icons (the only remaining affordance) are present.
    expect(find.byIcon(Icons.chat_bubble_outline_rounded), findsOneWidget); // 设备
    expect(find.byIcon(Icons.schedule_rounded), findsOneWidget); // 文件
    expect(find.byIcon(Icons.settings_outlined), findsOneWidget); // 设置
  });

  testWidgets(
      'narrow: the bottom bar is ONE bar — the receive status row above it is '
      'gone (docs/18, "照 Flix")', (WidgetTester tester) async {
    useSurfaceSize(tester, const Size(600, 800));
    final FakeBackend backend = Scenarios.e16SelectionSync();
    addTearDown(backend.dispose);

    await pumpShell(tester, backend: backend, settle: true);

    // 1) The row itself is gone — checked by its *copy*, since the widget type
    //    no longer exists at all. (RED before the change.)
    expect(find.text('接收已关闭'), findsNothing);
    expect(find.text('可被接收'), findsNothing);

    // 2) Nothing sits between the pane and the tabs: the pane's bottom edge **is**
    //    the nav bar's top edge. Asserting only "the nav bar still exists" would
    //    be green before the change too — this is the assertion that can actually
    //    tell the two trees apart.
    final Rect nav = tester.getRect(_bottomBar());
    final Rect pane = tester.getRect(find.byType(ListPane));
    expect(pane.bottom, moreOrLessEquals(nav.top, epsilon: 0.5),
        reason: 'no second horizontal bar between the pane and the tabs');

    // 3) Still exactly three tabs — the fix must not take a tab with it.
    expect(_tabLabels(tester).length, 3);
  });

  testWidgets(
      'narrow: the receive switch still has a home — the SETTINGS page — and it '
      'still toggles (it is the only place 接收模式 can be turned off)',
      (WidgetTester tester) async {
    useSurfaceSize(tester, const Size(600, 800));
    final FakeBackend backend = Scenarios.e16SelectionSync();
    addTearDown(backend.dispose);

    await pumpShell(tester, backend: backend, settle: true);

    await tester.tap(find.byIcon(Icons.settings_outlined));
    await tester.pumpAndSettle();

    // ★ 0.2.67 — this page is 设置 at a **narrow desktop window** (the fake's
    // `mobile` defaults to false), where the desktop body now draws the overhop
    // 「接收模式」 row instead of `AcceptToggle`. The judgement is unchanged —
    // exactly one switch, and it drives the single settings entry — so only the
    // widget type it is read from moved (the same re-point 0.2.65 did for
    // `SwitchListTile` → `OverhopSwitch`).
    final Finder toggle = find.byType(OverhopSwitch);
    expect(toggle, findsOneWidget,
        reason: 'removing the bottom row must not remove the only control');
    final bool before = tester.widget<OverhopSwitch>(toggle).value;
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(tester.widget<OverhopSwitch>(toggle).value, !before);
  });

  testWidgets(
      '2: the receive switch lives in 设置 (the bottom row is gone, docs/18) and '
      'still writes through the single settings entry (B8)',
      (WidgetTester tester) async {
    useSurfaceSize(tester, const Size(600, 800));
    final FakeBackend backend = Scenarios.e16SelectionSync();
    addTearDown(backend.dispose);

    await pumpShell(tester, backend: backend, settle: true);

    // The shell no longer carries the receive row, so neither of its two copies
    // is painted here (docs/18 "照 Flix": one bottom bar).
    expect(find.text('接收已关闭'), findsNothing);
    expect(find.text('可被接收'), findsNothing);

    // The switch itself still writes through `SettingsController.setAccepting`
    // and persists — the B8 property this test has always guarded. Only its host
    // moved (bottom row → 设置), so the assertion is re-pointed, not dropped.
    await tester.tap(find.byIcon(Icons.settings_outlined));
    await tester.pumpAndSettle();
    // 0.2.25: the receiver starts ON, so this taps it off — the direction the
    // settings page exists for. ★ 0.2.67: the switch is the desktop 设置 row's
    // `OverhopSwitch` (see the re-point note in the test above).
    expect(backend.transfer.accepting, isTrue);
    await tester.tap(find.byType(OverhopSwitch));
    await tester.pumpAndSettle();
    expect(backend.transfer.accepting, isFalse);
    expect((await backend.platform.loadSettings()).acceptByDefault, isFalse);
  });

  testWidgets(
      'narrow: conversation detail hides the bottom bar; returning to list '
      'restores bottom-tab navigation', (WidgetTester tester) async {
    useSurfaceSize(tester, const Size(600, 800));
    final FakeBackend backend = Scenarios.e16SelectionSync();
    addTearDown(backend.dispose);

    await pumpShell(
      tester,
      backend: backend,
      settle: true,
      initialPeer: _peer('AAAA1111', alias: 'Alice Laptop', online: true),
    );

    // The detail is open on mount and the bottom bar is hidden for immersion.
    expect(find.byType(ConversationThread), findsOneWidget);
    expect(_bottomBar(), findsNothing);

    // Return to list → bottom bar reappears.
    await tester.tap(find.byTooltip('返回列表'));
    await tester.pumpAndSettle();
    expect(find.byType(DeviceRow), findsWidgets);
    expect(_bottomBar(), findsOneWidget);

    // Tap 设置 → the settings body shows; the conversation detail is gone.
    await tester.tap(find.byIcon(Icons.settings_outlined));
    await tester.pumpAndSettle();
    expect(find.byType(ConversationThread), findsNothing);
    expect(find.text('接收模式'), findsOneWidget);

    // Back to 设备 → the conversation LIST (not the stale detail).
    await tester.tap(find.byIcon(Icons.chat_bubble_outline_rounded));
    await tester.pumpAndSettle();
    expect(find.byType(DeviceRow), findsWidgets);
    expect(find.byType(ConversationThread), findsNothing);
  });

  testWidgets(
      'narrow: the 文件 tab shows 最近文件 title + archive icon (no second-row '
      'segmented bar), switches to 已归档 with ← back and system back, and '
      '已归档 is never a fourth bottom tab', (WidgetTester tester) async {
    useSurfaceSize(tester, const Size(600, 800));
    // e5 carries an archived (old) thread, so the archive list has content.
    final FakeBackend backend = Scenarios.e5PeerReinstalled();
    addTearDown(backend.dispose);

    await pumpShell(tester, backend: backend, settle: true);

    // Switch to the 文件 tab.
    await tester.tap(find.byIcon(Icons.schedule_rounded));
    await tester.pumpAndSettle();

    // AppBar shows '最近文件', no second-row segmented bar, and archive button.
    final Finder bar = find.byType(AppBar);
    expect(find.descendant(of: bar, matching: find.text('最近文件')), findsOneWidget);
    expect(find.byType(OverhopSegmented<ShellModule>), findsNothing);
    expect(
      find.byKey(const ValueKey<String>('phone-open-archived-button')),
      findsOneWidget,
    );
    expect(find.byTooltip('已归档'), findsOneWidget);
    expect(find.byType(ArchivedList), findsNothing);
    expect(_shellPopScope(tester).canPop, isTrue);

    // Tapping archive icon enters 已归档 with ← back and no archive action.
    await tester.tap(
      find.byKey(const ValueKey<String>('phone-open-archived-button')),
    );
    await tester.pumpAndSettle();
    expect(find.byType(ArchivedList), findsOneWidget);
    expect(find.descendant(of: bar, matching: find.text('已归档')), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('phone-archived-back-button')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('phone-open-archived-button')),
      findsNothing,
    );

    // Still exactly three tabs — 已归档 shares the 文件 highlight.
    expect(_tabLabels(tester).length, 3);
    expect(_selectedIndex(tester), PhoneTab.files.index);

    // Tapping ← returns cleanly to 最近文件.
    await tester.tap(
      find.byKey(const ValueKey<String>('phone-archived-back-button')),
    );
    await tester.pumpAndSettle();
    expect(find.byType(ArchivedList), findsNothing);
    expect(find.descendant(of: bar, matching: find.text('最近文件')), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('phone-open-archived-button')),
      findsOneWidget,
    );

    // Re-enter 已归档 and verify system back (PopScope) steps back to 最近文件.
    await tester.tap(
      find.byKey(const ValueKey<String>('phone-open-archived-button')),
    );
    await tester.pumpAndSettle();
    final PopScope<dynamic> archivedScope = _shellPopScope(tester);
    expect(archivedScope.canPop, isFalse);
    archivedScope.onPopInvokedWithResult!(false, null);
    await tester.pumpAndSettle();
    expect(find.byType(ArchivedList), findsNothing);
    expect(find.descendant(of: bar, matching: find.text('最近文件')), findsOneWidget);
    expect(_shellPopScope(tester).canPop, isTrue);
  });

  testWidgets(
      'narrow: the top-bar title is the peer alias while a conversation is '
      'open (W3)', (WidgetTester tester) async {
    useSurfaceSize(tester, const Size(600, 800));
    final FakeBackend backend = Scenarios.e16SelectionSync();
    addTearDown(backend.dispose);

    await pumpShell(
      tester,
      backend: backend,
      settle: true,
      initialPeer: _peer('AAAA1111', alias: 'Alice Laptop', online: true),
    );

    // Assert the AppBar title carries the peer alias with no brand mark.
    expect(
      find.descendant(
        of: find.byType(AppBar),
        matching: find.text('Alice Laptop'),
      ),
      findsOneWidget,
    );

    // 0.2.9: and the detail bar carries **no brand mark** — the list bar does
    // (see the brand test below), the conversation bar must not, or the peer
    // looks like a child of the product. `home_brand_test.dart` guards the same
    // property from the brand side; this is the shell's own copy of the rule.
    expect(
      find.descendant(
        of: find.byType(AppBar),
        matching: find.byType(Image),
      ),
      findsNothing,
      reason: 'a conversation is not branded',
    );
  });

  testWidgets(
      '0.2.9: the conversation LIST bar title is the BRAND (mark + product '
      'name), not the tab label and not an empty bar',
      (WidgetTester tester) async {
    // The bar used to be textless on this page (the brand row under it carried
    // the name). The row is gone, so the bar must now carry the brand — the
    // assertion can tell the three states apart: empty (old), tab label 设备
    // (the generic rule), brand (correct).
    useSurfaceSize(tester, const Size(600, 800));
    final FakeBackend backend = Scenarios.e16SelectionSync();
    addTearDown(backend.dispose);

    await pumpShell(tester, backend: backend, settle: true);

    final Finder bar = find.byType(AppBar);
    expect(
      find.descendant(of: bar, matching: find.text(kAppName)),
      findsOneWidget,
      reason: 'the product name is the list bar title',
    );
    expect(
      find.descendant(of: bar, matching: find.byType(Image)),
      findsOneWidget,
      reason: 'the brand mark sits beside it',
    );
    // The generic rule (module label) must NOT be what the bar says here — a bar
    // reading 设备 over a list of devices was the duplicate-title defect.
    expect(find.descendant(of: bar, matching: find.text('设备')), findsNothing);
  });

  testWidgets(
      '2/3: the conversations + menu exposes 筛选设备, 重新扫描 and 手动填写 IP 连接; '
      'the search field stays collapsed until revealed',
      (WidgetTester tester) async {
    useSurfaceSize(tester, const Size(600, 800));
    final FakeBackend backend = Scenarios.e16SelectionSync();
    addTearDown(backend.dispose);

    await pumpShell(tester, backend: backend, settle: true);

    // The search field is collapsed on a phone.
    expect(find.byType(TextField), findsNothing);

    await tester.tap(find.byTooltip('更多操作'));
    await tester.pumpAndSettle();
    expect(find.text('筛选设备'), findsOneWidget);
    expect(find.text('搜索设备'), findsNothing,
        reason: 'the ambiguous word must be gone, not merely re-described');
    expect(find.text('重新扫描'), findsOneWidget);
    expect(find.text('手动填写 IP 连接'), findsOneWidget);

    // 筛选设备 reveals the field.
    await tester.tap(find.text('筛选设备'));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsOneWidget);

    // Another module has no home action menu.
    await tester.tap(find.byIcon(Icons.settings_outlined));
    await tester.pumpAndSettle();
    expect(find.byTooltip('更多操作'), findsNothing);
    expect(find.byTooltip('更多'), findsNothing);
  });

  testWidgets(
      'phone home AppBar shows crisp [扫一扫] [+] actions with no redundant '
      'rescan or more_vert button', (WidgetTester tester) async {
    useSurfaceSize(tester, const Size(600, 800));
    final FakeBackend backend = Scenarios.e16SelectionSync();
    addTearDown(backend.dispose);
    await pumpShell(
      tester,
      backend: backend,
      qrScanner: const _SupportedQrScanner(),
      settle: true,
    );

    final Finder barButtons = find.descendant(
      of: find.byType(AppBar),
      matching: find.byType(IconButton),
    );
    expect(barButtons, findsNWidgets(2));
    expect(
      find.byKey(const ValueKey<String>('phone-scan-qr-button')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('phone-home-menu-button')),
      findsOneWidget,
    );
    expect(find.byIcon(Icons.add_rounded), findsOneWidget);
    expect(find.byTooltip('更多操作'), findsOneWidget);

    // No redundant rescan button or legacy more_vert / 添加其他设备 button.
    expect(find.byIcon(Icons.swap_vert_rounded), findsNothing);
    expect(find.byTooltip('重新扫描'), findsNothing);
    expect(find.byIcon(Icons.more_vert), findsNothing);
    expect(find.byTooltip('更多'), findsNothing);
    expect(find.byTooltip('添加其他设备'), findsNothing);
  });

  testWidgets(
      'B: the phone conversation header is slim — no avatar, and the name is '
      'NOT repeated (only in the top bar)', (WidgetTester tester) async {
    useSurfaceSize(tester, const Size(600, 800));
    final FakeBackend backend = Scenarios.e16SelectionSync();
    // A real phone reports `isMobile == true`. Declaring it matters from
    // 2026-10-17: the **desktop** message bubble draws a round avatar outside an
    // incoming bubble (docs/19 §8-⑥) while the phone one does not — so a fixture
    // left at `false` would be asserting against the desktop tree, not a phone.
    backend.platform.setMobile(true);
    addTearDown(backend.dispose);

    await pumpShell(tester, backend: backend, settle: true);
    await tester.tap(find.widgetWithText(DeviceRow, 'Alice Laptop'));
    await tester.pumpAndSettle();
    expect(find.byType(ConversationThread), findsOneWidget);

    // The name appears exactly once — the top-bar title (the header no longer
    // repeats it), and the avatar block is gone.
    expect(find.text('Alice Laptop'), findsOneWidget);
    expect(find.byType(CircleAvatar), findsNothing);

    // ★ The conversation page is now ONE row (docs/18 §2.4): the status line is
    // gone entirely, so neither word is painted here.
    // (Intermediate state, on purpose: the 在线/离线 fact has no home on the
    // conversation page any more — it moves to the home device row in the next
    // stage (§5 / S6). This test therefore drops the old assertion rather than
    // moving it somewhere it does not exist yet; §7.5 lists this file as a
    // legitimate update for exactly this reason.)
    expect(find.text('在线'), findsNothing);
    expect(find.text('离线'), findsNothing);

    // The minimal conversation AppBar carries ☰ (Device Detail), replacing
    // the old ⋮ overflow menu and second-row segment bar.
    expect(find.byTooltip('更多'), findsNothing);
    expect(
      find.byKey(const ValueKey<String>('phone-conversation-detail-button')),
      findsOneWidget,
    );
    expect(_bottomBar(), findsNothing);
    expect(find.text('时间线'), findsNothing);
    expect(find.text('媒体与文件'), findsNothing);

    // The bar itself is one clean row: ← + name/dot + ☰.
    final AppBar bar = tester.widget<AppBar>(find.byType(AppBar));
    expect(bar.leading, isNotNull);
    expect(bar.actions, isNotEmpty);
  });

  testWidgets(
      'B3: tapping ☰ opens Device Detail with 多选消息 / 归档会话 — and no 查看指纹',
      (WidgetTester tester) async {
    useSurfaceSize(tester, const Size(600, 800));
    final FakeBackend backend = Scenarios.e16SelectionSync();
    addTearDown(backend.dispose);

    await pumpShell(tester, backend: backend, settle: true);
    await tester.tap(find.widgetWithText(DeviceRow, 'Alice Laptop'));
    await tester.pumpAndSettle();

    await tester.tap(
      find.byKey(const ValueKey<String>('phone-conversation-detail-button')),
    );
    await tester.pumpAndSettle();
    expect(find.text('归档会话'), findsOneWidget);
    expect(find.text('多选消息'), findsOneWidget);
    expect(find.text('查看指纹'), findsNothing);
  });

  testWidgets(
      '0.2.10: archiving a conversation from Device Detail lands on the LIST — '
      'not on the detail\'s desktop placeholder — and restores the brand bar',
      (WidgetTester tester) async {
    useSurfaceSize(tester, const Size(600, 800));
    final FakeBackend backend = Scenarios.e16SelectionSync();
    addTearDown(backend.dispose);

    await pumpShell(tester, backend: backend, settle: true);
    await tester.tap(find.widgetWithText(DeviceRow, 'Alice Laptop'));
    await tester.pumpAndSettle();
    expect(find.byType(ConversationThread), findsOneWidget);

    await tester.tap(
      find.byKey(const ValueKey<String>('phone-conversation-detail-button')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('归档会话'));
    await tester.pumpAndSettle();

    // 1) The list is back (not the detail branch) and bottom bar returns.
    expect(find.byType(ListPane), findsOneWidget,
        reason: 'archive returns to the conversation list');
    expect(find.byType(ConversationThread), findsNothing);
    expect(_bottomBar(), findsOneWidget);

    // 2) The desktop placeholder never appears on a phone.
    expect(find.text('左侧选一台设备开始'), findsNothing,
        reason: 'that copy talks about a left pane the phone does not have');

    // 3) The bar is the brand again (not the module label 设备).
    final Finder brand = find.descendant(
      of: find.byType(AppBar),
      matching: find.text(kAppName),
    );
    expect(brand, findsOneWidget, reason: 'back to the brand title');
    expect(find.descendant(of: find.byType(AppBar), matching: find.text('设备')),
        findsNothing,
        reason: 'the module label must not become a fallback title');
  });
}
