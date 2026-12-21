import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:lanlink_app/controllers/conversation_controller.dart';
import 'package:lanlink_app/controllers/transfer_orchestrator.dart';
import 'package:lanlink_app/data/fake/fake_backend.dart';
import 'package:lanlink_app/domain/models.dart';
import 'package:lanlink_app/domain/transfer_service.dart';
import 'package:lanlink_app/ui/panes/conversation_thread.dart';
import 'package:lanlink_app/ui/widgets/overhop_widgets.dart';

import '../support/pump_app.dart';

const String _peerFp = 'AA11BB22CC33DD44';
const String _convId = 'c-inbound-live';

PeerDevice _peer({bool online = true}) => PeerDevice(
      fingerprint: _peerFp,
      alias: 'MacBook Pro',
      kind: DeviceKind.desktop,
      isOnline: online,
      lastIp: '192.168.1.42',
      lastPort: 53317,
      conversationId: _convId,
    );

FakeBackend _newBackend({bool mobile = false, bool online = true}) {
  final FakeBackend backend = FakeBackend(
    mobile: mobile,
    devices: <PeerDevice>[_peer(online: online)],
    online: online
        ? <DiscoveredPeer>[
            DiscoveredPeer(
              fingerprint: _peerFp,
              alias: 'MacBook Pro',
              kind: DeviceKind.desktop,
              address: '192.168.1.42',
              port: 53317,
              isOnline: true,
              lastSeen: fixedEpoch,
            ),
          ]
        : const <DiscoveredPeer>[],
  );
  backend.repo.addConversation(
    id: _convId,
    deviceFingerprint: _peerFp,
    createdAt: fixedEpoch,
    lastMessageAt: fixedEpoch,
  );
  return backend;
}

void main() {
  testWidgets(
      'ConversationThread renders live incoming bubble with progress, speed, '
      'and transitions cleanly to persisted done message',
      (WidgetTester tester) async {
    useSurfaceSize(tester, const Size(900, 700));
    final FakeBackend backend = _newBackend();
    final TransferOrchestrator orchestrator = TransferOrchestrator(
      repo: backend.repo,
      transfer: backend.transfer,
      clock: backend.clock,
    );
    final ConversationController controller = ConversationController(
      repo: backend.repo,
      orchestrator: orchestrator,
      platform: backend.platform,
      ids: backend.ids,
      clock: backend.clock,
      conversationId: _convId,
    );
    addTearDown(() {
      controller.dispose();
      orchestrator.dispose();
    });
    await controller.load();

    await pumpApp(
      tester,
      Scaffold(
        body: ConversationThread(
          controller: controller,
          peer: _peer(),
        ),
      ),
      backend: backend,
      settle: true,
    );

    const int totalBytes = 100 * 1024 * 1024;
    const int receivedBytes = 40 * 1024 * 1024;
    backend.transfer.setInboundTransfers(<InboundTransfer>[
      InboundTransfer(
        sessionId: 'sess-single',
        senderFingerprint: _peerFp,
        senderAlias: 'MacBook Pro',
        fileName: 'archive.zip',
        mimeType: 'application/zip',
        bytesReceived: receivedBytes,
        totalBytes: totalBytes,
        completedFiles: 0,
        totalFiles: 1,
        stage: InboundTransferStage.receiving,
        bytesPerSecond: 24.8 * 1024 * 1024,
        startedAt: fixedEpoch,
        updatedAt: fixedEpoch,
      ),
    ]);
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey<String>('inbound-sess-single')),
        findsOneWidget);
    expect(find.text('正在接收'), findsWidgets);
    expect(find.text('archive.zip'), findsOneWidget);
    expect(find.text('40%'), findsOneWidget);
    expect(find.text('40 MB / 100 MB'), findsOneWidget);
    expect(find.text('24.8 MB/s'), findsOneWidget);
    expect(find.byType(OverhopTransferProgressBar), findsOneWidget);

    // Move to verifying stage.
    backend.transfer.setInboundTransfers(<InboundTransfer>[
      InboundTransfer(
        sessionId: 'sess-single',
        senderFingerprint: _peerFp,
        senderAlias: 'MacBook Pro',
        fileName: 'archive.zip',
        mimeType: 'application/zip',
        bytesReceived: totalBytes,
        totalBytes: totalBytes,
        completedFiles: 0,
        totalFiles: 1,
        stage: InboundTransferStage.verifying,
        bytesPerSecond: 0,
        startedAt: fixedEpoch,
        updatedAt: fixedEpoch,
      ),
    ]);
    await tester.pumpAndSettle();
    expect(find.text('正在校验…'), findsWidgets);

    // Atomic handoff: emit persisted received message, then clear transient.
    backend.transfer.emitReceived(
      ReceivedTransfer(
        file: const IncomingFile(
          fileId: 'f-done-1',
          fileName: 'archive.zip',
          size: totalBytes,
          sha256: 'DEADBEEF',
          savedPath: '/fake/received/archive.zip',
        ),
        sender: DiscoveredPeer(
          fingerprint: _peerFp,
          alias: 'MacBook Pro',
          kind: DeviceKind.desktop,
          address: '192.168.1.42',
          port: 53317,
          isOnline: true,
          lastSeen: fixedEpoch,
        ),
        sessionId: 'sess-single',
      ),
    );
    backend.transfer.clearInboundTransfers();
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey<String>('inbound-sess-single')),
        findsNothing);
    expect(find.text('正在接收'), findsNothing);
    expect(find.text('已接收'), findsOneWidget);
    expect(find.text('archive.zip'), findsOneWidget);
  });

  testWidgets(
      'ConversationThread renders unknown-size indeterminate bar and '
      'multi-file/folder batch ordinal + saving stage',
      (WidgetTester tester) async {
    useSurfaceSize(tester, const Size(900, 700));
    final FakeBackend backend = _newBackend();
    final TransferOrchestrator orchestrator = TransferOrchestrator(
      repo: backend.repo,
      transfer: backend.transfer,
      clock: backend.clock,
    );
    final ConversationController controller = ConversationController(
      repo: backend.repo,
      orchestrator: orchestrator,
      platform: backend.platform,
      ids: backend.ids,
      clock: backend.clock,
      conversationId: _convId,
    );
    addTearDown(() {
      controller.dispose();
      orchestrator.dispose();
    });
    await controller.load();

    await pumpApp(
      tester,
      Scaffold(
        body: ConversationThread(
          controller: controller,
          peer: _peer(),
        ),
      ),
      backend: backend,
      settle: true,
    );

    // 1. Unknown total size: bounded indeterminate bar + 已接收 X MB.
    backend.transfer.setInboundTransfers(<InboundTransfer>[
      InboundTransfer(
        sessionId: 'sess-unknown',
        senderFingerprint: _peerFp,
        senderAlias: 'MacBook Pro',
        fileName: 'stream.bin',
        bytesReceived: 12 * 1024 * 1024,
        totalBytes: -1,
        completedFiles: 0,
        totalFiles: 1,
        stage: InboundTransferStage.receiving,
        bytesPerSecond: 10 * 1024 * 1024,
        startedAt: fixedEpoch,
        updatedAt: fixedEpoch,
      ),
    ]);
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey<String>('inbound-indeterminate-bar')),
        findsOneWidget);
    expect(find.text('已接收 12 MB'), findsOneWidget);

    // 2. Folder batch showing ordinal 2/5 and saving stage.
    backend.transfer.setInboundTransfers(<InboundTransfer>[
      InboundTransfer(
        sessionId: 'sess-folder',
        senderFingerprint: _peerFp,
        senderAlias: 'MacBook Pro',
        fileName: 'clip.mp4',
        mimeType: 'video/mp4',
        bytesReceived: 50 * 1024 * 1024,
        totalBytes: 100 * 1024 * 1024,
        completedFiles: 1,
        totalFiles: 5,
        stage: InboundTransferStage.saving,
        bytesPerSecond: 0,
        startedAt: fixedEpoch,
        updatedAt: fixedEpoch,
        folderName: '素材',
      ),
    ]);
    await tester.pumpAndSettle();

    expect(find.text('文件夹「素材」· 第 2/5 个'), findsOneWidget);
    expect(find.text('正在保存…'), findsWidgets);
    expect(find.text('50%'), findsOneWidget);
  });

  testWidgets('PhoneShell top live pill displays inbound receiving progress',
      (WidgetTester tester) async {
    useSurfaceSize(tester, const Size(420, 840));
    final FakeBackend backend = _newBackend(mobile: true);

    await pumpShell(
      tester,
      backend: backend,
      settle: true,
    );

    backend.transfer.setInboundTransfers(<InboundTransfer>[
      InboundTransfer(
        sessionId: 'sess-phone',
        senderFingerprint: _peerFp,
        senderAlias: 'MacBook Pro',
        fileName: 'demo.mov',
        bytesReceived: 65 * 1024 * 1024,
        totalBytes: 100 * 1024 * 1024,
        completedFiles: 0,
        totalFiles: 1,
        stage: InboundTransferStage.receiving,
        bytesPerSecond: 15 * 1024 * 1024,
        startedAt: fixedEpoch,
        updatedAt: fixedEpoch,
      ),
    ]);
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey<String>('phone-live-transfer-pill')),
        findsOneWidget);
    expect(find.text('正在接收来自 MacBook Pro · 65%'), findsOneWidget);

    // Transition to saving stage.
    backend.transfer.setInboundTransfers(<InboundTransfer>[
      InboundTransfer(
        sessionId: 'sess-phone',
        senderFingerprint: _peerFp,
        senderAlias: 'MacBook Pro',
        fileName: 'demo.mov',
        bytesReceived: 100 * 1024 * 1024,
        totalBytes: 100 * 1024 * 1024,
        completedFiles: 1,
        totalFiles: 1,
        stage: InboundTransferStage.saving,
        bytesPerSecond: 0,
        startedAt: fixedEpoch,
        updatedAt: fixedEpoch,
      ),
    ]);
    await tester.pumpAndSettle();
    expect(find.text('正在保存来自 MacBook Pro 的文件'), findsOneWidget);

    // Tapping the pill navigates straight into that peer's conversation.
    await tester
        .tap(find.byKey(const ValueKey<String>('phone-live-transfer-pill')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey<String>('inbound-sess-phone')),
        findsOneWidget);
  });

  testWidgets(
      'ListPane desktop device row and DetailPane header show live inbound '
      'receiving status', (WidgetTester tester) async {
    useSurfaceSize(tester, const Size(1280, 800));
    final FakeBackend backend = _newBackend(online: false);

    await pumpShell(
      tester,
      backend: backend,
      initialPeer: _peer(online: false),
      settle: true,
    );

    // Initially offline peer shows 离线 in DetailPane header and no progress badge.
    expect(find.byKey(const ValueKey<String>('device-row-progress-$_peerFp')),
        findsNothing);
    expect(find.text('离线'), findsWidgets);

    backend.transfer.setInboundTransfers(<InboundTransfer>[
      InboundTransfer(
        sessionId: 'sess-desktop',
        senderFingerprint: _peerFp,
        senderAlias: 'MacBook Pro',
        fileName: 'bundle.tar',
        bytesReceived: 72 * 1024 * 1024,
        totalBytes: 100 * 1024 * 1024,
        completedFiles: 0,
        totalFiles: 1,
        stage: InboundTransferStage.receiving,
        bytesPerSecond: 30 * 1024 * 1024,
        startedAt: fixedEpoch,
        updatedAt: fixedEpoch,
      ),
    ]);
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey<String>('device-row-progress-$_peerFp')),
        findsOneWidget);
    expect(find.text('接收中 72%'), findsOneWidget);
    // DetailPane header overrides 离线 -> 传输中 while receiving.
    expect(find.text('传输中'), findsOneWidget);

    backend.transfer.clearInboundTransfers();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey<String>('device-row-progress-$_peerFp')),
        findsNothing);
  });
}
