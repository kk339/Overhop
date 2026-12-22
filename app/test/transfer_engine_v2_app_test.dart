import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:overhop_app/controllers/conversation_controller.dart';
import 'package:overhop_app/controllers/transfer_orchestrator.dart';
import 'package:overhop_app/data/fake/fake_backend.dart';
import 'package:overhop_app/domain/models.dart';
import 'package:overhop_app/domain/transfer_service.dart';
import 'package:overhop_app/ui/panes/conversation_thread.dart';

import 'support/pump_app.dart';

const String _peerFp = 'BB22CC33DD44EE55';
const String _convId = 'c-v2-engine';

PeerDevice _peer() => const PeerDevice(
      fingerprint: _peerFp,
      alias: 'Studio Desktop',
      kind: DeviceKind.desktop,
      isOnline: true,
      lastIp: '192.168.1.77',
      lastPort: 53317,
      conversationId: _convId,
    );

OutgoingFile _file(String id, {int size = 16384}) => OutgoingFile(
      id: id,
      fileName: '$id.bin',
      size: size,
      sha256: 'AA',
      localPath: '/src/$id.bin',
    );

FakeBackend _newBackend({bool mobile = false}) {
  final FakeBackend backend = FakeBackend(
    mobile: mobile,
    devices: <PeerDevice>[_peer()],
    online: <DiscoveredPeer>[
      DiscoveredPeer(
        fingerprint: _peerFp,
        alias: 'Studio Desktop',
        kind: DeviceKind.desktop,
        address: '192.168.1.77',
        port: 53317,
        isOnline: true,
        lastSeen: fixedEpoch,
      ),
    ],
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
  group('Transfer Engine v2 — orchestrator', () {
    test(
      'multi-file concurrency runs up to 3 workers, finishes session once, '
      'and marks message done',
      () async {
        final FakeBackend backend = _newBackend();
        final TransferOrchestrator orchestrator = TransferOrchestrator(
          repo: backend.repo,
          transfer: backend.transfer,
          clock: backend.clock,
        );
        addTearDown(() {
          orchestrator.dispose();
          backend.dispose();
        });

        int inFlight = 0;
        int peakInFlight = 0;
        final Map<String, Completer<void>> gates = <String, Completer<void>>{};
        final List<String> startedIds = <String>[];

        backend.transfer.onUpload = ({
          required PeerDevice peer,
          required PreparedUpload prepared,
          required OutgoingFile file,
          required int offset,
          void Function(int bytesSent)? onProgress,
        }) async {
          inFlight += 1;
          if (inFlight > peakInFlight) {
            peakInFlight = inFlight;
          }
          startedIds.add(file.id);
          final Completer<void> gate = Completer<void>();
          gates[file.id] = gate;
          try {
            await gate.future;
            onProgress?.call(file.size);
            return file.size;
          } finally {
            inFlight -= 1;
          }
        };

        final List<OutgoingFile> batch = <OutgoingFile>[
          for (int i = 1; i <= 6; i++) _file('f$i', size: 8192),
        ];

        final Future<SendOutcome> sending = orchestrator.send(
          peer: _peer(),
          files: batch,
        );
        await pumpEventQueue();

        expect(kMaxConcurrentFileUploads, 3);
        expect(inFlight, 3);
        expect(peakInFlight, 3);
        expect(startedIds, <String>['f1', 'f2', 'f3']);
        expect(backend.transfer.finishedSessions, isEmpty);

        // Release first wave one by one and verify the pool refills to 3.
        gates['f1']!.complete();
        await pumpEventQueue();
        expect(inFlight, 3);
        expect(peakInFlight, 3);
        expect(startedIds, <String>['f1', 'f2', 'f3', 'f4']);

        gates['f2']!.complete();
        gates['f3']!.complete();
        await pumpEventQueue();
        expect(inFlight, 3);
        expect(peakInFlight, 3);
        expect(startedIds, <String>['f1', 'f2', 'f3', 'f4', 'f5', 'f6']);

        // Finish remaining files.
        gates['f4']!.complete();
        gates['f5']!.complete();
        gates['f6']!.complete();

        final SendOutcome outcome = await sending;
        expect(outcome.delivered, isTrue);
        expect(peakInFlight, 3);
        expect(
          backend.transfer.finishedSessions,
          <String>[backend.transfer.preparedSessions.single],
        );

        final ChatMessage msg = backend.repo.history(_convId).single;
        expect(msg.status, MessageStatus.done);
        for (final OutgoingFile file in batch) {
          expect(backend.repo.transferOf(file.id)!.bytesDone, file.size);
        }
      },
    );

    test(
      'resume offset passes prepared receivedOffsets into upload and persists '
      'initial bytesDone immediately',
      () async {
        final FakeBackend backend = _newBackend();
        final TransferOrchestrator orchestrator = TransferOrchestrator(
          repo: backend.repo,
          transfer: backend.transfer,
          clock: backend.clock,
        );
        addTearDown(() {
          orchestrator.dispose();
          backend.dispose();
        });

        backend.transfer.setNextPreparedOffsets(const <String, int>{
          'f1': 4096,
        });
        final Completer<void> hold = Completer<void>();
        int? observedOffset;
        int? bytesDoneAtUploadStart;

        backend.transfer.onUpload = ({
          required PeerDevice peer,
          required PreparedUpload prepared,
          required OutgoingFile file,
          required int offset,
          void Function(int bytesSent)? onProgress,
        }) async {
          observedOffset = offset;
          bytesDoneAtUploadStart = backend.repo.transferOf(file.id)?.bytesDone;
          await hold.future;
          onProgress?.call(file.size);
          return file.size;
        };

        final Future<SendOutcome> sending = orchestrator.send(
          peer: _peer(),
          files: <OutgoingFile>[_file('f1', size: 16384)],
        );
        await pumpEventQueue();

        expect(observedOffset, 4096);
        expect(backend.transfer.uploadedOffsets['f1'], 4096);
        expect(bytesDoneAtUploadStart, 4096);

        hold.complete();
        final SendOutcome outcome = await sending;
        expect(outcome.delivered, isTrue);
        expect(backend.repo.transferOf('f1')!.bytesDone, 16384);
        expect(
          backend.transfer.finishedSessions,
          <String>[backend.transfer.preparedSessions.single],
        );
      },
    );

    test(
      'receiver cancel (409 PeerRejectedException) marks message rejected '
      '(not failed) and calls finishSession',
      () async {
        final FakeBackend backend = _newBackend();
        final TransferOrchestrator orchestrator = TransferOrchestrator(
          repo: backend.repo,
          transfer: backend.transfer,
          clock: backend.clock,
        );
        addTearDown(() {
          orchestrator.dispose();
          backend.dispose();
        });

        backend.transfer.failNextUpload(
          PeerRejectedException(409, '对方已取消接收'),
        );

        final SendOutcome outcome = await orchestrator.send(
          peer: _peer(),
          files: <OutgoingFile>[_file('f1', size: 16384)],
        );

        expect(outcome.rejected, isTrue);
        expect(outcome.canceled, isFalse);
        expect(outcome.error, '对方已取消接收');

        final ChatMessage msg = backend.repo.history(_convId).single;
        expect(msg.status, MessageStatus.rejected);
        expect(
          backend.transfer.finishedSessions,
          <String>[backend.transfer.preparedSessions.single],
        );
      },
    );

    test(
      'receiver cancel during multi-file upload aborts sibling workers, marks '
      'message rejected, and calls finishSession once',
      () async {
        final FakeBackend backend = _newBackend();
        final TransferOrchestrator orchestrator = TransferOrchestrator(
          repo: backend.repo,
          transfer: backend.transfer,
          clock: backend.clock,
        );
        addTearDown(() {
          orchestrator.dispose();
          backend.dispose();
        });

        final Completer<void> siblingHold = Completer<void>();
        backend.transfer.onUpload = ({
          required PeerDevice peer,
          required PreparedUpload prepared,
          required OutgoingFile file,
          required int offset,
          void Function(int bytesSent)? onProgress,
        }) async {
          if (file.id == 'f1') {
            throw PeerRejectedException(409, '对方已取消接收');
          }
          await siblingHold.future;
          throw const TransferCanceledException('aborted by peer rejection');
        };

        final Future<SendOutcome> sending = orchestrator.send(
          peer: _peer(),
          files: <OutgoingFile>[
            _file('f1'),
            _file('f2'),
            _file('f3'),
            _file('f4'),
          ],
        );
        await pumpEventQueue();
        expect(
          backend.transfer.cancelledSessions,
          <String>[backend.transfer.preparedSessions.single],
        );

        siblingHold.complete();
        final SendOutcome outcome = await sending;

        expect(outcome.rejected, isTrue);
        expect(outcome.error, '对方已取消接收');
        final ChatMessage msg = backend.repo.history(_convId).single;
        expect(msg.status, MessageStatus.rejected);
        expect(
          backend.transfer.finishedSessions,
          <String>[backend.transfer.preparedSessions.single],
        );
      },
    );
  });

  group('Transfer Engine v2 — receiver cancel UI', () {
    testWidgets(
      'ConversationThread shows 取消 during receiving, hides it during saving, '
      'and tapping 取消 invokes cancelInbound and removes the live bubble',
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

        final InboundTransfer receiving = InboundTransfer(
          sessionId: 'sess-rx-cancel',
          senderFingerprint: _peerFp,
          senderAlias: 'Studio Desktop',
          fileName: 'video.mp4',
          mimeType: 'video/mp4',
          bytesReceived: 25 * 1024 * 1024,
          totalBytes: 100 * 1024 * 1024,
          completedFiles: 0,
          totalFiles: 1,
          stage: InboundTransferStage.receiving,
          bytesPerSecond: 18 * 1024 * 1024,
          startedAt: fixedEpoch,
          updatedAt: fixedEpoch,
        );

        // 1. Receiving stage shows the live bubble and its 取消 button.
        backend.transfer.setInboundTransfers(<InboundTransfer>[receiving]);
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey<String>('inbound-sess-rx-cancel')),
          findsOneWidget,
        );
        expect(find.text('取消'), findsOneWidget);

        // 2. Saving stage hides the 取消 button (no dead cancel during save).
        backend.transfer.setInboundTransfers(<InboundTransfer>[
          receiving.copyWith(stage: InboundTransferStage.saving),
        ]);
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey<String>('inbound-sess-rx-cancel')),
          findsOneWidget,
        );
        expect(find.text('正在保存…'), findsWidgets);
        expect(find.text('取消'), findsNothing);

        // 3. Back to receiving: tapping 取消 calls cancelInbound and removes
        //    the live bubble immediately.
        backend.transfer.setInboundTransfers(<InboundTransfer>[receiving]);
        await tester.pumpAndSettle();
        expect(find.text('取消'), findsOneWidget);

        await tester.tap(find.text('取消'));
        await tester.pumpAndSettle();

        expect(
          backend.transfer.canceledInboundSessions,
          <String>['sess-rx-cancel'],
        );
        expect(
          find.byKey(const ValueKey<String>('inbound-sess-rx-cancel')),
          findsNothing,
        );
      },
    );
  });
}
