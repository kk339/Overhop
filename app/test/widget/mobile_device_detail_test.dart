/// Mobile conversation simplification & `☰` Device Detail / 4-Tab History tests.
///
/// Covers:
///  1. Immersive mobile conversation: hides `overhop-bottom-bar`, removes the
///     second-row `时间线 / 媒体与文件` segmented bar, shows `☰`
///     (`phone-conversation-detail-button`);
///  2. Mobile Device Detail & 4-Tab History (`图片 / 视频 / 文件 / 文字`):
///     unified scroll with device alias + online/IP meta, `多选消息`, `归档会话`,
///     and underline tabs;
///  3. `文字` tab: newest-first ordering, sender label (`本机` / peer alias),
///     search filtering, long-press `复制文字` + `转到消息`, and tap-to-reveal;
///  4. Step-by-step back navigation via both AppBar `←` and `PopScope` system
///     back (Device Detail → Timeline → Device List);
///  5. `多选消息` inside Device Detail returns to Timeline and activates
///     multi-select mode.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:overhop_app/data/fake/fake_backend.dart';
import 'package:overhop_app/domain/models.dart';
import 'package:overhop_app/ui/panes/conversation_thread.dart';
import 'package:overhop_app/ui/panes/device_profile.dart';
import 'package:overhop_app/ui/shell/shell_page.dart';
import 'package:overhop_app/ui/widgets/device_row.dart';

import '../support/pump_app.dart';

const String _convId = 'c-mobile-detail';

PeerDevice _alicePeer() => const PeerDevice(
      fingerprint: 'AAAA1111',
      alias: 'Alice MacBook',
      kind: DeviceKind.desktop,
      isOnline: true,
      lastIp: '192.168.1.42',
      lastPort: 53317,
    );

FakeBackend _seedBackend() {
  final FakeBackend backend = FakeBackend(
    mobile: true,
    devices: <PeerDevice>[_alicePeer()],
    online: <DiscoveredPeer>[
      DiscoveredPeer(
        fingerprint: 'AAAA1111',
        alias: 'Alice MacBook',
        kind: DeviceKind.desktop,
        address: '192.168.1.42',
        port: 53317,
        isOnline: true,
        lastSeen: fixedEpoch,
      ),
    ],
  );
  backend.repo.addConversation(
    id: _convId,
    deviceFingerprint: 'AAAA1111',
    createdAt: fixedEpoch,
    lastMessageAt: fixedEpoch.add(const Duration(minutes: 5)),
  );
  backend.repo.addMessage(
    id: 'm-txt-old',
    conversationId: _convId,
    direction: MessageDirection.incoming,
    status: MessageStatus.done,
    kind: MessageKind.text,
    textBody: '第一条收到的文字消息',
    createdAt: fixedEpoch,
    updatedAt: fixedEpoch,
  );
  backend.repo.addMessage(
    id: 'm-txt-new',
    conversationId: _convId,
    direction: MessageDirection.outgoing,
    status: MessageStatus.done,
    kind: MessageKind.text,
    textBody: '第二条发出的文字消息',
    createdAt: fixedEpoch.add(const Duration(minutes: 2)),
    updatedAt: fixedEpoch.add(const Duration(minutes: 2)),
  );
  backend.repo.addMessage(
    id: 'm-photo',
    conversationId: _convId,
    direction: MessageDirection.incoming,
    status: MessageStatus.done,
    kind: MessageKind.file,
    createdAt: fixedEpoch.add(const Duration(minutes: 3)),
    updatedAt: fixedEpoch.add(const Duration(minutes: 3)),
    files: const <FileAttachment>[
      FileAttachment(
        id: 'f-photo',
        messageId: 'm-photo',
        fileName: 'sunset.png',
        size: 4096,
        sha256: 'AA',
        mime: 'image/png',
        localPath: '/received/sunset.png',
      ),
    ],
  );
  return backend;
}

Finder _anyPopScope() => find.byWidgetPredicate(
      (Widget w) => w is PopScope,
      description: 'PopScope (any type argument)',
    );

PopScope _shellPopScope(WidgetTester tester) => tester.widget<PopScope>(
      find.descendant(of: find.byType(ShellPage), matching: _anyPopScope()),
    );

void main() {
  testWidgets(
      'mobile conversation hides bottom bar, drops second-row segment strip, '
      'and shows ☰ detail button', (WidgetTester tester) async {
    useSurfaceSize(tester, const Size(390, 844));
    final FakeBackend backend = _seedBackend();
    addTearDown(backend.dispose);

    await pumpShell(tester, backend: backend, settle: true);
    expect(
      find.byKey(const ValueKey<String>('overhop-bottom-bar')),
      findsOneWidget,
    );

    await tester.tap(find.widgetWithText(DeviceRow, 'Alice MacBook'));
    await tester.pumpAndSettle();

    expect(find.byType(ConversationThread), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('overhop-bottom-bar')),
      findsNothing,
      reason: 'bottom nav bar is hidden on mobile detail screens',
    );
    expect(find.text('时间线'), findsNothing);
    expect(find.text('媒体与文件'), findsNothing);
    expect(
      find.byKey(const ValueKey<String>('phone-conversation-detail-button')),
      findsOneWidget,
    );
    expect(find.byTooltip('更多'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'tapping ☰ opens Device Detail with alias/IP, real actions, 4 underline '
      'tabs, and working 文字 history (search, copy, tap-to-reveal)',
      (WidgetTester tester) async {
    useSurfaceSize(tester, const Size(390, 844));
    String? copiedText;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform,
            (MethodCall call) async {
      if (call.method == 'Clipboard.setData') {
        final Map<Object?, Object?> args =
            call.arguments as Map<Object?, Object?>;
        copiedText = args['text'] as String?;
      }
      return null;
    });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null);
    });

    final FakeBackend backend = _seedBackend();
    addTearDown(backend.dispose);

    await pumpShell(
      tester,
      backend: backend,
      settle: true,
      initialPeer: _alicePeer(),
    );

    await tester.tap(
      find.byKey(const ValueKey<String>('phone-conversation-detail-button')),
    );
    await tester.pumpAndSettle();

    expect(find.byType(DeviceMediaWall), findsOneWidget);
    expect(find.byTooltip('返回会话'), findsOneWidget);
    // Minimal clean AppBar on Device Detail: no peer title in AppBar, no actions.
    final AppBar detailBar = tester.widget<AppBar>(find.byType(AppBar));
    expect(detailBar.actions, isEmpty);
    expect(
      find.descendant(
        of: find.byType(AppBar),
        matching: find.text('Alice MacBook'),
      ),
      findsNothing,
    );

    // Header + meta + real actions + 4 underline tabs inside DeviceMediaWall.
    expect(find.text('Alice MacBook'), findsOneWidget);
    expect(find.text('在线 · 192.168.1.42'), findsOneWidget);
    expect(find.text('多选消息'), findsOneWidget);
    expect(find.text('归档会话'), findsOneWidget);
    for (final String tab in <String>['图片', '视频', '文件', '文字']) {
      expect(find.text(tab), findsOneWidget);
    }

    // Switch to 文字 tab.
    await tester.tap(find.text('文字'));
    await tester.pumpAndSettle();

    final Finder newer = find.text('第二条发出的文字消息');
    final Finder older = find.text('第一条收到的文字消息');
    expect(newer, findsOneWidget);
    expect(older, findsOneWidget);
    expect(find.text('本机'), findsOneWidget);
    // Newest-first ordering.
    expect(
      tester.getTopLeft(newer).dy,
      lessThan(tester.getTopLeft(older).dy),
    );

    // Inline search filters text records.
    await tester.enterText(
      find.byKey(const ValueKey<String>('media-wall-search')),
      '第一条',
    );
    await tester.pumpAndSettle();
    expect(older, findsOneWidget);
    expect(newer, findsNothing);

    // Clear search and test long-press → 复制文字.
    await tester.tap(find.byTooltip('清空'));
    await tester.pumpAndSettle();
    await tester.longPress(newer);
    await tester.pumpAndSettle();
    expect(find.text('复制文字'), findsOneWidget);
    expect(find.text('转到消息'), findsOneWidget);
    await tester.tap(find.text('复制文字'));
    await tester.pumpAndSettle();
    expect(copiedText, '第二条发出的文字消息');
    await tester.pump(const Duration(seconds: 3));

    // Tapping a text item jumps directly back to Timeline!
    await tester.tap(older);
    await tester.pumpAndSettle();
    expect(find.byType(DeviceMediaWall), findsNothing);
    expect(find.byType(ConversationThread), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'AppBar ← and Android system back step cleanly: Device Detail → Timeline '
      '→ Device List', (WidgetTester tester) async {
    useSurfaceSize(tester, const Size(390, 844));
    final FakeBackend backend = _seedBackend();
    addTearDown(backend.dispose);

    await pumpShell(tester, backend: backend, settle: true);
    await tester.tap(find.widgetWithText(DeviceRow, 'Alice MacBook'));
    await tester.pumpAndSettle();

    // 1. Open Device Detail, then tap AppBar ← (返回会话) → returns to Timeline.
    await tester.tap(
      find.byKey(const ValueKey<String>('phone-conversation-detail-button')),
    );
    await tester.pumpAndSettle();
    expect(find.byType(DeviceMediaWall), findsOneWidget);

    await tester.tap(find.byTooltip('返回会话'));
    await tester.pumpAndSettle();
    expect(find.byType(ConversationThread), findsOneWidget);
    expect(find.byType(DeviceMediaWall), findsNothing);

    // 2. Open Device Detail again, then test system back (PopScope) twice:
    //    first pop → Timeline; second pop → Device List + bottom bar returns.
    await tester.tap(
      find.byKey(const ValueKey<String>('phone-conversation-detail-button')),
    );
    await tester.pumpAndSettle();
    expect(find.byType(DeviceMediaWall), findsOneWidget);

    final PopScope scope1 = _shellPopScope(tester);
    expect(scope1.canPop, isFalse);
    scope1.onPopInvokedWithResult?.call(false, null);
    await tester.pumpAndSettle();
    expect(find.byType(ConversationThread), findsOneWidget);
    expect(find.byType(DeviceMediaWall), findsNothing);

    final PopScope scope2 = _shellPopScope(tester);
    expect(scope2.canPop, isFalse);
    scope2.onPopInvokedWithResult?.call(false, null);
    await tester.pumpAndSettle();
    expect(find.byType(ConversationThread), findsNothing);
    expect(find.byType(DeviceRow), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('overhop-bottom-bar')),
      findsOneWidget,
    );
  });

  testWidgets(
      'tapping 多选消息 in Device Detail returns to Timeline and activates '
      'multi-select mode', (WidgetTester tester) async {
    useSurfaceSize(tester, const Size(390, 844));
    final FakeBackend backend = _seedBackend();
    addTearDown(backend.dispose);

    await pumpShell(
      tester,
      backend: backend,
      settle: true,
      initialPeer: _alicePeer(),
    );

    await tester.tap(
      find.byKey(const ValueKey<String>('phone-conversation-detail-button')),
    );
    await tester.pumpAndSettle();
    expect(find.byType(DeviceMediaWall), findsOneWidget);

    await tester.tap(
      find.byKey(const ValueKey<String>('device-detail-multi-select')),
    );
    await tester.pumpAndSettle();

    expect(find.byType(DeviceMediaWall), findsNothing);
    expect(find.byType(ConversationThread), findsOneWidget);
    expect(find.text('已选 0 条'), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('select-ring-m-txt-old')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });
}
