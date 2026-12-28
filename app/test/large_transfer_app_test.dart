/// Regression tests for the `app/` half of Overhop's large-file & large-batch
/// transfer upgrade (40 GiB / 100 GiB single-file & 2,000-file folder sends).
library;

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:overhop_core/overhop_core.dart' as core;

import 'package:overhop_app/controllers/conversation_controller.dart';
import 'package:overhop_app/controllers/transfer_orchestrator.dart';
import 'package:overhop_app/data/real/mappers.dart';
import 'package:overhop_app/domain/folder_send.dart';
import 'package:overhop_app/domain/models.dart';
import 'package:overhop_app/domain/transfer_service.dart';

import 'support/fakes.dart';

const int _mib = 1024 * 1024;
const int _gib = 1024 * _mib;

PeerDevice _peer({String fingerprint = 'AAAA1111'}) => PeerDevice(
      fingerprint: fingerprint,
      alias: 'Studio Peer',
      kind: DeviceKind.desktop,
      isOnline: true,
      lastIp: '192.168.1.20',
      lastPort: 53317,
    );

OutgoingFile _outgoing(String id, {required int size}) => OutgoingFile(
      id: id,
      fileName: '$id.bin',
      size: size,
      sha256: '',
      localPath: '/src/$id.bin',
    );

class _ManualTimer implements Timer {
  bool _active = true;

  @override
  int get tick => 0;

  @override
  bool get isActive => _active;

  @override
  void cancel() => _active = false;
}

class _ManualClockwork {
  final List<({_ManualTimer timer, void Function(Timer) callback})> _timers =
      <({_ManualTimer timer, void Function(Timer) callback})>[];

  Timer factory(Duration interval, void Function(Timer) callback) {
    final _ManualTimer timer = _ManualTimer();
    _timers.add((timer: timer, callback: callback));
    return timer;
  }

  int get liveTimers => _timers.where((t) => t.timer.isActive).length;

  void pulse() {
    for (final ({_ManualTimer timer, void Function(Timer) callback}) entry
        in List<({_ManualTimer timer, void Function(Timer) callback})>.of(
            _timers)) {
      if (entry.timer.isActive) {
        entry.callback(entry.timer);
      }
    }
  }
}

void main() {
  group('Instant start — pre-hash skip policy', () {
    late FakeBackend backend;
    late TransferOrchestrator orchestrator;
    late ConversationController controller;
    late String conversationId;

    setUp(() {
      backend = FakeBackend(
        devices: <PeerDevice>[_peer()],
        online: <DiscoveredPeer>[
          DiscoveredPeer(
            fingerprint: 'AAAA1111',
            alias: 'Studio Peer',
            kind: DeviceKind.desktop,
            address: '192.168.1.20',
            port: 53317,
            isOnline: true,
            lastSeen: fixedEpoch,
          ),
        ],
      );
      conversationId = backend.repo
          .addConversation(id: 'c-large', deviceFingerprint: 'AAAA1111')
          .id;
      orchestrator = TransferOrchestrator(
        repo: backend.repo,
        transfer: backend.transfer,
        clock: backend.clock,
      );
      controller = ConversationController(
        repo: backend.repo,
        orchestrator: orchestrator,
        platform: backend.platform,
        ids: backend.ids,
        clock: backend.clock,
        conversationId: conversationId,
      );
    });

    tearDown(() {
      controller.dispose();
      orchestrator.dispose();
      backend.dispose();
    });

    test('single file > 256 MiB (40 GiB) skips sha256Hex and records empty hash',
        () async {
      await controller.load();
      const String path = '/footage/master_40g.mov';
      backend.platform.setLength(path, 40 * _gib);
      backend.platform.setSha256(path, 'SHOULD_NOT_BE_CALLED');

      final SendOutcome? outcome = await controller.sendPaths(
        peer: _peer(),
        paths: <String>[path],
      );

      expect(outcome?.delivered, isTrue);
      expect(backend.platform.sha256Calls, 0);
      expect(backend.transfer.lastPreparedFiles, hasLength(1));
      expect(backend.transfer.lastPreparedFiles.single.sha256, '');
      expect(backend.transfer.lastPreparedFiles.single.size, 40 * _gib);

      final ChatMessage msg = backend.repo.history(conversationId).single;
      final FileAttachment stored = backend.repo.filesOf(msg.id).single;
      expect(stored.sha256, '');

      // On the wire, empty sha256 maps cleanly to null (not '').
      final core.FileMetadata wire =
          fileMetadataFromOutgoing(backend.transfer.lastPreparedFiles.single);
      expect(wire.sha256, isNull);
    });

    test('multi-file batch > 512 MiB (4 × 200 MiB = 800 MiB) skips sha256Hex',
        () async {
      await controller.load();
      final List<String> paths = <String>[
        for (int i = 0; i < 4; i++) '/batch/clip_$i.mp4',
      ];
      for (final String path in paths) {
        backend.platform.setLength(path, 200 * _mib);
      }

      final SendOutcome? outcome = await controller.sendPaths(
        peer: _peer(),
        paths: paths,
      );

      expect(outcome?.delivered, isTrue);
      expect(backend.platform.sha256Calls, 0);
      expect(backend.transfer.lastPreparedFiles, hasLength(4));
      for (final OutgoingFile file in backend.transfer.lastPreparedFiles) {
        expect(file.sha256, '');
        expect(fileMetadataFromOutgoing(file).sha256, isNull);
      }
    });

    test(
        'large 200-file folder totaling 40 GiB skips sha256Hex across every file',
        () async {
      await controller.load();
      final List<String> paths = <String>[
        for (int i = 0; i < 200; i++) '/shoot/raw_$i.dng',
      ];
      final List<String> relPaths = <String>[
        for (int i = 0; i < 200; i++) 'raw_$i.dng',
      ];
      for (final String path in paths) {
        backend.platform.setLength(path, 200 * _mib);
      }

      final SendOutcome? outcome = await controller.sendPaths(
        peer: _peer(),
        paths: paths,
        relativePaths: relPaths,
        folderName: 'shoot',
      );

      expect(outcome?.delivered, isTrue);
      expect(backend.platform.sha256Calls, 0);
      expect(backend.transfer.lastPreparedFiles, hasLength(200));
      expect(backend.transfer.lastPreparedFolder,
          const FolderRef(name: 'shoot', count: 200));
    });

    test('normal small file (10 MiB) still calls sha256Hex and sends full hash',
        () async {
      await controller.load();
      const String path = '/docs/report.pdf';
      const String expectedHash =
          'ABCDEF0123456789ABCDEF0123456789ABCDEF0123456789ABCDEF0123456789';
      backend.platform.setLength(path, 10 * _mib);
      backend.platform.setSha256(path, expectedHash);

      final SendOutcome? outcome = await controller.sendPaths(
        peer: _peer(),
        paths: <String>[path],
      );

      expect(outcome?.delivered, isTrue);
      expect(backend.platform.sha256Calls, 1);
      expect(backend.transfer.lastPreparedFiles.single.sha256, expectedHash);
      expect(
        fileMetadataFromOutgoing(backend.transfer.lastPreparedFiles.single)
            .sha256,
        expectedHash,
      );
    });

    test('pickAndSend shares the same instant-start pre-hash policy', () async {
      await controller.load();
      const String path = '/picked/archive_100g.tar';
      backend.platform.setLength(path, 100 * _gib);
      backend.platform.setPickResult(FileKind.any, <String>[path]);

      final SendOutcome? outcome = await controller.pickAndSend(
        peer: _peer(),
        kind: FileKind.any,
      );

      expect(outcome?.delivered, isTrue);
      expect(backend.platform.sha256Calls, 0);
      expect(backend.transfer.lastPreparedFiles.single.sha256, '');
    });
  });

  group('TransferOrchestrator — finalizing grace timeout', () {
    late FakeBackend backend;
    late _ManualClockwork clockwork;
    late TransferOrchestrator orchestrator;
    late String conversationId;

    setUp(() {
      backend = FakeBackend(
        devices: <PeerDevice>[_peer()],
        online: <DiscoveredPeer>[
          DiscoveredPeer(
            fingerprint: 'AAAA1111',
            alias: 'Studio Peer',
            kind: DeviceKind.desktop,
            address: '192.168.1.20',
            port: 53317,
            isOnline: true,
            lastSeen: fixedEpoch,
          ),
        ],
      );
      conversationId = backend.repo
          .addConversation(id: 'c-fin', deviceFingerprint: 'AAAA1111')
          .id;
      clockwork = _ManualClockwork();
      orchestrator = TransferOrchestrator(
        repo: backend.repo,
        transfer: backend.transfer,
        clock: backend.clock,
        stallTimeout: kStallTimeout,
        finalizingTimeout: kFinalizingTimeout,
        periodicTimer: clockwork.factory,
      );
    });

    tearDown(() {
      orchestrator.dispose();
      backend.dispose();
    });

    ChatMessage onlyMessage() => backend.repo.history(conversationId).single;

    test(
        'post-100% finalizing wait survives well past 30s stallTimeout (90s) '
        'and succeeds when receiver responds', () async {
      final Completer<void> serverFinish = Completer<void>();
      backend.transfer.onUpload = ({
        required PeerDevice peer,
        required PreparedUpload prepared,
        required OutgoingFile file,
        required int offset,
        void Function(int bytesSent)? onProgress,
      }) async {
        // Stream to 100% then wait for receiver disk flush / export.
        onProgress?.call(file.size ~/ 2);
        onProgress?.call(file.size);
        await serverFinish.future;
        return file.size;
      };

      final Future<SendOutcome> sending = orchestrator.send(
        peer: _peer(),
        files: <OutgoingFile>[_outgoing('big', size: 100 * _mib)],
      );
      await pumpEventQueue();
      expect(onlyMessage().status, MessageStatus.transferring);

      // Advance well past the 30s streaming stallTimeout (90s, then 5 min).
      backend.clock.advance(const Duration(seconds: 90));
      clockwork.pulse();
      await pumpEventQueue();
      expect(onlyMessage().status, MessageStatus.transferring);
      expect(backend.transfer.cancels, isEmpty);

      backend.clock.advance(const Duration(minutes: 4));
      clockwork.pulse();
      await pumpEventQueue();
      expect(onlyMessage().status, MessageStatus.transferring);
      expect(backend.transfer.cancels, isEmpty);

      // Receiver finishes finalizing and sends 200 OK.
      serverFinish.complete();
      final SendOutcome outcome = await sending;
      await pumpEventQueue();

      expect(outcome.delivered, isTrue);
      expect(onlyMessage().status, MessageStatus.done);
      expect(backend.transfer.cancels, isEmpty);
      expect(clockwork.liveTimers, 0);
    });

    test('mid-stream stall (bytesSent < file.size) still trips at 30s',
        () async {
      final Completer<void> stuck = Completer<void>();
      backend.transfer.onUpload = ({
        required PeerDevice peer,
        required PreparedUpload prepared,
        required OutgoingFile file,
        required int offset,
        void Function(int bytesSent)? onProgress,
      }) async {
        onProgress?.call(file.size ~/ 2);
        await stuck.future;
        return file.size;
      };

      final Future<SendOutcome> sending = orchestrator.send(
        peer: _peer(),
        files: <OutgoingFile>[_outgoing('mid', size: 100 * _mib)],
      );
      await pumpEventQueue();

      backend.clock.advance(const Duration(seconds: 29));
      clockwork.pulse();
      await pumpEventQueue();
      expect(onlyMessage().status, MessageStatus.transferring);

      backend.clock.advance(const Duration(seconds: 1));
      clockwork.pulse();
      await pumpEventQueue();

      expect(onlyMessage().status, MessageStatus.failed);
      expect(backend.repo.transferOf('mid')!.error, kStalledError);
      expect(backend.transfer.cancels, hasLength(1));
      expect(clockwork.liveTimers, 0);

      stuck.completeError(const TransferCanceledException('aborted'));
      final SendOutcome outcome = await sending;
      expect(outcome.ok, isFalse);
      expect(outcome.error, kStalledError);
    });

    test('extreme hang at 100% past finalizingTimeout still fails cleanly',
        () async {
      final Completer<void> hungForever = Completer<void>();
      backend.transfer.onUpload = ({
        required PeerDevice peer,
        required PreparedUpload prepared,
        required OutgoingFile file,
        required int offset,
        void Function(int bytesSent)? onProgress,
      }) async {
        onProgress?.call(file.size);
        await hungForever.future;
        return file.size;
      };

      final Future<SendOutcome> sending = orchestrator.send(
        peer: _peer(),
        files: <OutgoingFile>[_outgoing('hung', size: 100 * _mib)],
      );
      await pumpEventQueue();

      // Just before finalizingTimeout (9m59s): still alive.
      backend.clock.advance(const Duration(minutes: 9, seconds: 59));
      clockwork.pulse();
      await pumpEventQueue();
      expect(onlyMessage().status, MessageStatus.transferring);

      // At finalizingTimeout (10m00s): trips cleanly.
      backend.clock.advance(const Duration(seconds: 1));
      clockwork.pulse();
      await pumpEventQueue();

      expect(onlyMessage().status, MessageStatus.failed);
      expect(backend.repo.transferOf('hung')!.error, kStalledError);
      expect(backend.transfer.cancels, hasLength(1));
      expect(clockwork.liveTimers, 0);

      hungForever.completeError(const TransferCanceledException('aborted'));
      final SendOutcome outcome = await sending;
      expect(outcome.ok, isFalse);
      expect(outcome.error, kStalledError);
    });

    test(
        'concurrent multi-file batch keeps 30s timeout while any worker is '
        'streaming, and widens to finalizingTimeout once all active workers '
        'are at 100%', () async {
      final Map<String, Completer<void>> gates = <String, Completer<void>>{};
      final Map<String, void Function(int)?> progressCbs =
          <String, void Function(int)?>{};
      backend.transfer.onUpload = ({
        required PeerDevice peer,
        required PreparedUpload prepared,
        required OutgoingFile file,
        required int offset,
        void Function(int bytesSent)? onProgress,
      }) async {
        progressCbs[file.id] = onProgress;
        final Completer<void> gate = Completer<void>();
        gates[file.id] = gate;
        await gate.future;
        return file.size;
      };

      final Future<SendOutcome> sending = orchestrator.send(
        peer: _peer(),
        files: <OutgoingFile>[
          _outgoing('f1', size: 100 * _mib),
          _outgoing('f2', size: 100 * _mib),
        ],
      );
      await pumpEventQueue();

      // Worker 1 reaches 100% (finalizing), Worker 2 is still at 50% (streaming).
      progressCbs['f1']!(100 * _mib);
      progressCbs['f2']!(50 * _mib);

      // Advance 25s (still within 30s streaming timeout).
      backend.clock.advance(const Duration(seconds: 25));
      clockwork.pulse();
      await pumpEventQueue();
      expect(onlyMessage().status, MessageStatus.transferring);

      // Now Worker 2 also reaches 100% → all active workers are finalizing.
      progressCbs['f2']!(100 * _mib);

      // Survives 90s while both await server response!
      backend.clock.advance(const Duration(seconds: 90));
      clockwork.pulse();
      await pumpEventQueue();
      expect(onlyMessage().status, MessageStatus.transferring);
      expect(backend.transfer.cancels, isEmpty);

      gates['f1']!.complete();
      gates['f2']!.complete();
      final SendOutcome outcome = await sending;
      expect(outcome.delivered, isTrue);
      expect(onlyMessage().status, MessageStatus.done);
    });
  });

  group('Folder send limit raised to 2,000 files', () {
    test('500-file folder (previously rejected at 200) now succeeds cleanly',
        () async {
      const String root = '/album500';
      final FolderScan scan = await scanFolderForSending(
        root: root,
        list: (String path) async => path == root
            ? <FolderEntry>[
                for (int i = 0; i < 500; i++)
                  FolderEntry(
                    name: 'photo_$i.jpg',
                    path: '$root/photo_$i.jpg',
                    isDirectory: false,
                    size: 1024,
                  ),
              ]
            : const <FolderEntry>[],
      );

      expect(scan.tooMany, isFalse);
      expect(scan.availableCount, 500);
      expect(scan.files, hasLength(500));
      expect(scan.totalBytes, 500 * 1024);
    });

    test('kFolderSendMaxFiles + 1 (2,001) still cleanly returns tooMany',
        () async {
      const String root = '/album2001';
      final FolderScan scan = await scanFolderForSending(
        root: root,
        list: (String path) async => path == root
            ? <FolderEntry>[
                for (int i = 0; i < kFolderSendMaxFiles + 1; i++)
                  FolderEntry(
                    name: 'photo_$i.jpg',
                    path: '$root/photo_$i.jpg',
                    isDirectory: false,
                    size: 1024,
                  ),
              ]
            : const <FolderEntry>[],
      );

      expect(kFolderSendMaxFiles, 2000);
      expect(kFolderSendCountCap, 10000);
      expect(scan.tooMany, isTrue);
      expect(scan.availableCount, kFolderSendMaxFiles + 1);
      expect(scan.files, hasLength(kFolderSendMaxFiles));
    });
  });
}
