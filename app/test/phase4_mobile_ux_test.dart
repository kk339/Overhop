/// Phase 4 Mobile v0.3 experience tests:
///  * directional push transition between list and detail (clean unmount at rest);
///  * zero `ChoiceChip`s and zero second-row segmented bars in `PhoneShell` / `DetailPane`;
///  * 2-column nearby online device tiles with 36dp `快捷发送` button & bottom sheet;
///  * cross-tab opaque `LiveTransferPill` jumping straight to the active peer;
///  * top clipboard quick-send card on mobile.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:overhop_app/data/fake/scenarios.dart';
import 'package:overhop_app/domain/models.dart';
import 'package:overhop_app/ui/panes/conversation_thread.dart';
import 'package:overhop_app/ui/widgets/device_row.dart';
import 'package:overhop_app/ui/widgets/overhop_widgets.dart';

import 'support/pump_app.dart';

DiscoveredPeer _onlinePeer(String fp, String alias, {DeviceKind kind = DeviceKind.desktop}) =>
    DiscoveredPeer(
      fingerprint: fp,
      alias: alias,
      kind: kind,
      address: '192.168.1.10',
      port: 53317,
      isOnline: true,
      lastSeen: fixedEpoch,
    );

void main() {
  testWidgets(
      'mobile home renders 2-column nearby online tiles with 36dp 快捷发送 button '
      'and opens quick-send sheet', (WidgetTester tester) async {
    useSurfaceSize(tester, const Size(390, 844));
    final FakeBackend backend = FakeBackend(
      mobile: true,
      devices: <PeerDevice>[
        const PeerDevice(
          fingerprint: 'CCCC3333',
          alias: 'Carol Pad',
          kind: DeviceKind.mobile,
          isOnline: false,
          lastPort: 53317,
        ),
      ],
      online: <DiscoveredPeer>[
        _onlinePeer('AAAA1111', 'Alice PC'),
        _onlinePeer('BBBB2222', 'Bob Mac'),
      ],
    );
    addTearDown(backend.dispose);

    await pumpShell(tester, backend: backend, settle: true);

    final Finder aliceTile = find.widgetWithText(DeviceRow, 'Alice PC');
    final Finder bobTile = find.widgetWithText(DeviceRow, 'Bob Mac');
    expect(aliceTile, findsOneWidget);
    expect(bobTile, findsOneWidget);
    // Two online devices sit side-by-side on the same row.
    expect(
      tester.getTopLeft(aliceTile).dy,
      closeTo(tester.getTopLeft(bobTile).dy, 0.5),
    );
    expect(
      tester.getTopLeft(aliceTile).dx,
      lessThan(tester.getTopLeft(bobTile).dx),
    );

    final Finder quickBtn =
        find.byKey(const ValueKey<String>('quick-send-AAAA1111'));
    expect(quickBtn, findsOneWidget);
    expect(tester.getSize(quickBtn).height, closeTo(36, 0.5));

    await tester.tap(quickBtn);
    await tester.pumpAndSettle();
    expect(find.text('快捷发送给 Alice PC'), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('quick-send-file')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'PhoneShell and DetailPane have zero ChoiceChips and clean single-row top bars',
      (WidgetTester tester) async {
    useSurfaceSize(tester, const Size(390, 844));
    final FakeBackend backend = Scenarios.e16SelectionSync();
    backend.platform.setMobile(true);
    addTearDown(backend.dispose);

    await pumpShell(tester, backend: backend, settle: true);

    // 文件 tab shows '最近文件' title + archive action icon (no ChoiceChip or
    // second-row segmented bar).
    await tester.tap(find.byIcon(Icons.schedule_rounded));
    await tester.pumpAndSettle();
    expect(find.byType(ChoiceChip), findsNothing);
    expect(
      find.byWidgetPredicate((Widget w) => w is OverhopSegmented),
      findsNothing,
    );
    expect(find.text('最近文件'), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('phone-open-archived-button')),
      findsOneWidget,
    );
    expect(find.byTooltip('已归档'), findsOneWidget);

    // Return to 设备 and open Alice Laptop detail -> bottom bar hidden,
    // second-row 时间线/媒体与文件 strip removed, ☰ button opens Device Detail.
    await tester.tap(find.byIcon(Icons.chat_bubble_outline_rounded));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(DeviceRow, 'Alice Laptop'));
    await tester.pumpAndSettle();

    expect(find.byType(ConversationThread), findsOneWidget);
    expect(find.byType(ChoiceChip), findsNothing);
    expect(
      find.byKey(const ValueKey<String>('overhop-bottom-bar')),
      findsNothing,
    );
    expect(find.text('时间线'), findsNothing);
    expect(find.text('媒体与文件'), findsNothing);
    final Finder detailBtn =
        find.byKey(const ValueKey<String>('phone-conversation-detail-button'));
    expect(detailBtn, findsOneWidget);

    await tester.tap(detailBtn);
    await tester.pumpAndSettle();
    expect(find.byType(ChoiceChip), findsNothing);
    for (final String tab in <String>['图片', '视频', '文件', '文字']) {
      expect(find.text(tab), findsOneWidget);
    }
  });

  testWidgets(
      'cross-tab LiveTransferPill shows active transfer on 设置 tab and jumps '
      'straight to the peer thread on tap', (WidgetTester tester) async {
    useSurfaceSize(tester, const Size(390, 844));
    const PeerDevice alice = PeerDevice(
      fingerprint: 'AAAA1111',
      alias: 'Alice PC',
      kind: DeviceKind.desktop,
      isOnline: true,
      lastPort: 53317,
    );
    final FakeBackend backend = FakeBackend(
      mobile: true,
      online: <DiscoveredPeer>[_onlinePeer('AAAA1111', 'Alice PC')],
    );
    addTearDown(backend.dispose);

    await pumpShell(tester, backend: backend, settle: true);

    // Start an active transfer AFTER boot so startup cleanup does not mark it failed.
    final SendHandle handle = backend.repo.recordOutgoing(
      peer: alice,
      files: const <OutgoingFile>[
        OutgoingFile(
          id: 'f-live',
          fileName: 'movie.mp4',
          size: 1000,
          sha256: 'AA',
          localPath: '/tmp/movie.mp4',
        ),
      ],
    );
    backend.repo.setStatus(
      messageId: handle.messageId,
      from: MessageStatus.pending,
      to: MessageStatus.awaitingConfirm,
    );
    backend.repo.setStatus(
      messageId: handle.messageId,
      from: MessageStatus.awaitingConfirm,
      to: MessageStatus.transferring,
    );
    backend.repo.markTransferProgress(fileId: 'f-live', bytesDone: 500);
    await tester.pump();

    // Switch to 设置 tab: the LiveTransferPill stays visible across tabs.
    await tester.tap(find.byIcon(Icons.settings_outlined));
    await tester.pumpAndSettle();

    final Finder pill =
        find.byKey(const ValueKey<String>('phone-live-transfer-pill'));
    expect(pill, findsOneWidget);
    expect(find.textContaining('Alice PC'), findsOneWidget);
    expect(find.textContaining('50%'), findsOneWidget);

    // Tap pill -> jumps directly into Alice PC's conversation.
    await tester.tap(pill);
    await tester.pumpAndSettle();
    expect(find.byType(ConversationThread), findsOneWidget);
    // Pill hides once we are already on that peer's thread.
    expect(pill, findsNothing);

    // Cleanly finish the transfer before test teardown so the 1s poll stops.
    backend.repo.markSendSucceeded(messageId: handle.messageId);
    await tester.pumpAndSettle();
  });

  testWidgets('mobile top clipboard quick-send card sends clipboard text',
      (WidgetTester tester) async {
    useSurfaceSize(tester, const Size(390, 844));
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform,
            (MethodCall call) async {
      if (call.method == 'Clipboard.getData') {
        return <String, dynamic>{'text': 'https://lanlink.local/demo'};
      }
      return null;
    });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null);
    });

    final FakeBackend backend = FakeBackend(
      mobile: true,
      online: <DiscoveredPeer>[_onlinePeer('AAAA1111', 'Alice PC')],
    );
    addTearDown(backend.dispose);

    await pumpShell(tester, backend: backend, settle: true);

    expect(
      find.byKey(const ValueKey<String>('mobile-clipboard-quick-send')),
      findsOneWidget,
    );
    expect(find.textContaining('https://lanlink.local/demo'), findsOneWidget);

    await tester
        .tap(find.byKey(const ValueKey<String>('mobile-clipboard-send-btn')));
    await tester.pumpAndSettle();

    expect(find.byType(ConversationThread), findsOneWidget);
    expect(find.text('https://lanlink.local/demo'), findsOneWidget);
    // Drain transient notice timer cleanly.
    await tester.pump(const Duration(seconds: 3));
  });
}
