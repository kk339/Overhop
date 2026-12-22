import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:overhop_app/data/fake/scenarios.dart';
import 'package:overhop_app/domain/models.dart';
import 'package:overhop_app/ui/panes/device_profile.dart';
import 'package:overhop_app/ui/theme.dart';
import 'package:overhop_app/ui/widgets/device_row.dart';

import '../support/pump_app.dart';

/// A dialable peer for `initialPeer` — without one the conversation cannot be
/// opened, which is the shell tests' own requirement too.
PeerDevice _peer(String fingerprint,
        {required String alias, bool online = false}) =>
    PeerDevice(
      fingerprint: fingerprint,
      alias: alias,
      kind: DeviceKind.desktop,
      isOnline: online,
      lastPort: 53317,
    );

/// Mobile entry to the Device Detail & 4-Tab History page (`☰` in AppBar).
Finder _entry() =>
    find.byKey(const ValueKey<String>('phone-conversation-detail-button'));

/// 媒体与文件 (docs/18 §3.1): the way in, the filters, the media wall — and,
/// just as importantly, **what is deliberately not there**.
void main() {
  /// Opens the conversation, then the wall through the header's segment.
  Future<void> openProfile(WidgetTester tester) async {
    useSurfaceSize(tester, const Size(600, 800));
    // e16 carries 'Alice Laptop' plus a photo and a clip — the wall's first
    // filter is 图片, so an image must actually exist in the fixture.
    final FakeBackend backend = Scenarios.e16SelectionSync();
    addTearDown(backend.dispose);
    await pumpShell(
      tester,
      backend: backend,
      settle: true,
      initialPeer: _peer('AAAA1111', alias: 'Alice Laptop', online: true),
    );
    // The detail is open on mount, so the segment is directly reachable.
    expect(find.byType(DeviceRow), findsNothing);
  }

  testWidgets(
      'entry: mobile conversation uses ☰ button instead of second-row segment '
      'bar, with no tune icon', (WidgetTester tester) async {
    await openProfile(tester);

    final Finder entry = _entry();
    expect(entry, findsOneWidget, reason: '☰ is the mobile detail entry');
    expect(find.byIcon(Icons.tune), findsNothing,
        reason: 'the tune button is gone');
    expect(find.text('时间线'), findsNothing,
        reason: 'second-row segment bar is removed on mobile');
    expect(find.text('媒体与文件'), findsNothing,
        reason: 'second-row segment bar is removed on mobile');

    await tester.tap(entry);
    await tester.pumpAndSettle();
    expect(find.byType(DeviceMediaWall), findsOneWidget);
  });

  testWidgets(
      'wall: mobile Device Detail shows device alias header, 4 underline tabs, '
      'and day-grouped gallery', (WidgetTester tester) async {
    await openProfile(tester);
    await tester.tap(_entry());
    await tester.pumpAndSettle();

    // AppBar title is minimal/empty; the large bold peer alias leads the body.
    expect(
      find.descendant(
          of: find.byType(AppBar), matching: find.text('Alice Laptop')),
      findsNothing,
    );
    expect(
      find.descendant(
          of: find.byType(DeviceMediaWall), matching: find.text('Alice Laptop')),
      findsOneWidget,
    );

    // All four history tabs are present.
    for (final String label in <String>['图片', '视频', '文件', '文字']) {
      expect(find.text(label), findsOneWidget, reason: '$label filter missing');
    }

    // High-density gallery groups images by day with an item count header
    // (`今天` / `昨天` / `yyyy-MM-dd` + `N 项`).
    expect(
      find.byWidgetPredicate((Widget w) =>
          w is Text &&
          RegExp(r'^\d+ 项$').hasMatch(w.data ?? '')),
      findsWidgets,
      reason: 'each day group carries its item count header',
    );
  });

  testWidgets(
      '★ the controls we have no capability for are ABSENT, not dead '
      '(docs/18 §3.1 + §8.2)', (WidgetTester tester) async {
    await openProfile(tester);
    await tester.tap(_entry());
    await tester.pumpAndSettle();

    // §3.1 rules these out for stated reasons; two of them (消息通知 / 自动接收)
    // are marked "做" on the ground that "我们有对应能力" — a ground that does not
    // hold (SettingsController has only *global* settings; the store has no
    // per-device preference). Shipping a switch that changes nothing is the one
    // shape this round keeps refusing, so they are absent like the rest.
    for (final String absent in <String>[
      '消息通知',
      '自动接收',
      '跨设备复制粘贴',
      '清空消息记录',
    ]) {
      expect(find.text(absent), findsNothing,
          reason: '$absent has no backing capability — it must not be painted');
    }
  });

  testWidgets(
      'the broken state is drawn from the dangerBroken slot (docs/18 '
      '§1.1: that slot exists for exactly this)', (WidgetTester tester) async {
    // A source that is gone: the wall must show the white card + the centred
    // orange glyph, not a broken thumbnail.
    useSurfaceSize(tester, const Size(600, 800));
    final FakeBackend backend = Scenarios.e15ThumbnailFallback();
    addTearDown(backend.dispose);
    await pumpShell(
      tester,
      backend: backend,
      settle: true,
      initialPeer: _peer('E1500015', alias: 'Eve Laptop', online: true),
    );
    await tester.tap(_entry());
    await tester.pumpAndSettle();

    final Iterable<Icon> icons = tester
        .widgetList<Icon>(find.byType(Icon))
        .where((Icon icon) => icon.color == dangerBroken);
    expect(icons, isNotEmpty,
        reason:
            'a missing source paints the 损毁 glyph in the dangerBroken slot');
  });
}
