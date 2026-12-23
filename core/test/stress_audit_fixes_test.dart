import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:overhop_core/overhop_core.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late Directory root;
  late DeviceCertificate serverCert;
  late DeviceCertificate clientCert;
  late DeviceInfo self;

  Uint8List makePatternBytes(int length, {int seed = 13}) {
    final Uint8List data = Uint8List(length);
    for (int i = 0; i < length; i++) {
      data[i] = ((i * 29) + seed + (i >> 8)) & 0xff;
    }
    return data;
  }

  Future<void> waitUntil(
    FutureOr<bool> Function() predicate, {
    Duration timeout = const Duration(seconds: 5),
  }) async {
    final Stopwatch watch = Stopwatch()..start();
    while (!await predicate()) {
      if (watch.elapsed >= timeout) {
        fail('Timed out waiting for condition after $timeout');
      }
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  }

  Future<void> uploadHalfAndDrop({
    required int port,
    required String sessionId,
    required String fileId,
    required String token,
    required Uint8List bytesToSend,
    required int declaredTotalSize,
  }) async {
    final HttpClient raw = HttpClient()
      ..badCertificateCallback = (_, __, ___) => true;
    try {
      final Uri uri = Uri.https(
        '127.0.0.1:$port',
        kPathPut,
        <String, String>{
          'session': sessionId,
          'file': fileId,
          'token': token,
        },
      );
      final HttpClientRequest req = await raw.postUrl(uri);
      req.headers.contentType = ContentType.binary;
      req.contentLength = declaredTotalSize;
      req.add(bytesToSend);
      await req.flush();
      await Future<void>.delayed(const Duration(milliseconds: 120));
    } finally {
      raw.close(force: true);
    }
  }

  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('overhop_audit_fixes_');
    serverCert = await DeviceCertificate.loadOrCreate(
      directory: Directory(p.join(root.path, 'server-cert')),
    );
    clientCert = await DeviceCertificate.loadOrCreate(
      directory: Directory(p.join(root.path, 'client-cert')),
      commonName: 'sender',
    );
    self = DeviceInfo(
      alias: 'Overhop-Sender',
      fingerprint: clientCert.fingerprint,
      port: 0,
    );
  });

  tearDownAll(() async {
    if (await root.exists()) {
      await root.delete(recursive: true);
    }
  });

  group('P1-1: PeerClient.upload preserves 409 canceled_by_receiver', () {
    test(
        'throttled stream with >500ms remaining stops early and surfaces '
        'PeerHttpException(409, canceled_by_receiver) instead of SocketException',
        () async {
      final Directory saveDir =
          await Directory.systemTemp.createTemp('overhop_p1_1_throttled_recv_');
      final Directory srcDir =
          await Directory.systemTemp.createTemp('overhop_p1_1_throttled_src_');
      const int size = 4 * 1024 * 1024; // 4 MiB
      final File source = File(p.join(srcDir.path, 'slow.bin'));
      await source.writeAsBytes(makePatternBytes(size, seed: 5));

      var canceledOnce = false;
      final List<(String, bool)> ended = <(String, bool)>[];
      late PeerServer server;
      server = PeerServer(
        alias: 'Overhop-Receiver',
        certificates: serverCert,
        saveDirectory: saveDir,
        acceptUploads: true,
        port: 0,
        onInboundProgress: (InboundTransferUpdate u) {
          if (!canceledOnce && u.fileBytesReceived > 0) {
            canceledOnce = true;
            server.cancelSession(u.sessionId);
          }
        },
        onInboundSessionEnded: (String id, {required bool completed}) {
          ended.add((id, completed));
        },
      );
      await server.start();
      final PeerClient client = PeerClient(
        host: '127.0.0.1',
        port: server.actualPort,
        expectedFingerprint: server.fingerprint,
      );
      addTearDown(() async {
        client.close();
        await server.stop();
        for (final Directory d in <Directory>[saveDir, srcDir]) {
          if (await d.exists()) {
            await d.delete(recursive: true);
          }
        }
      });

      final PrepareUploadResponse prepared = await client.prepareUpload(
        self: self,
        files: const <FileMetadata>[
          FileMetadata(id: 'slow-1', fileName: 'slow.bin', size: size),
        ],
      );

      // 64 chunks * 40ms = ~2.56 seconds total — far longer than the server's
      // 500ms drain timeout in `_writeAbortResponse`.
      var chunksEmitted = 0;
      Stream<List<int>> throttledStream(int offset) async* {
        const int chunkSize = 64 * 1024;
        final Uint8List chunk = Uint8List(chunkSize);
        var remaining = size - offset;
        while (remaining > 0) {
          final int n = remaining < chunkSize ? remaining : chunkSize;
          chunksEmitted += 1;
          yield n == chunkSize ? chunk : chunk.sublist(0, n);
          remaining -= n;
          if (remaining > 0) {
            await Future<void>.delayed(const Duration(milliseconds: 40));
          }
        }
      }

      final Stopwatch watch = Stopwatch()..start();
      Object? caught;
      try {
        await client.upload(
          sessionId: prepared.sessionId,
          fileId: 'slow-1',
          token: prepared.files['slow-1']!,
          file: source,
          openStream: throttledStream,
        );
      } catch (error) {
        caught = error;
      }
      watch.stop();

      expect(caught, isA<PeerHttpException>(),
          reason: 'must surface 409 PeerHttpException, not $caught');
      final PeerHttpException httpError = caught! as PeerHttpException;
      expect(httpError.statusCode, HttpStatus.conflict);
      expect(httpError.body, contains('canceled_by_receiver'));
      expect(chunksEmitted, lessThan(40),
          reason: 'upload must stop reading early once 409 arrives');
      expect(watch.elapsed, lessThan(const Duration(seconds: 2)));
      expect(ended, <(String, bool)>[(prepared.sessionId, false)]);

      final Directory partialsDir =
          Directory(p.join(saveDir.path, '.overhop_partials'));
      if (await partialsDir.exists()) {
        expect(await partialsDir.list().toList(), isEmpty);
      }
    });

    test(
        'large 64 MiB real file upload canceled mid-flight surfaces '
        'PeerHttpException(409, canceled_by_receiver)', () async {
      final Directory saveDir =
          await Directory.systemTemp.createTemp('overhop_p1_1_large_recv_');
      final Directory srcDir =
          await Directory.systemTemp.createTemp('overhop_p1_1_large_src_');
      const int size = 64 * 1024 * 1024; // 64 MiB
      final File source = File(p.join(srcDir.path, 'large64.bin'));
      final IOSink writer = source.openWrite();
      final Uint8List block = Uint8List(1024 * 1024);
      for (int i = 0; i < 64; i++) {
        writer.add(block);
      }
      await writer.close();

      var canceledOnce = false;
      late PeerServer server;
      server = PeerServer(
        alias: 'Overhop-Receiver',
        certificates: serverCert,
        saveDirectory: saveDir,
        acceptUploads: true,
        port: 0,
        onInboundProgress: (InboundTransferUpdate u) {
          if (!canceledOnce && u.fileBytesReceived > 0) {
            canceledOnce = true;
            server.cancelSession(u.sessionId);
          }
        },
      );
      await server.start();
      final PeerClient client = PeerClient(
        host: '127.0.0.1',
        port: server.actualPort,
        expectedFingerprint: server.fingerprint,
      );
      addTearDown(() async {
        client.close();
        await server.stop();
        for (final Directory d in <Directory>[saveDir, srcDir]) {
          if (await d.exists()) {
            await d.delete(recursive: true);
          }
        }
      });

      final PrepareUploadResponse prepared = await client.prepareUpload(
        self: self,
        files: const <FileMetadata>[
          FileMetadata(id: 'big-64', fileName: 'large64.bin', size: size),
        ],
      );

      Object? caught;
      try {
        await client.upload(
          sessionId: prepared.sessionId,
          fileId: 'big-64',
          token: prepared.files['big-64']!,
          file: source,
        );
      } catch (error) {
        caught = error;
      }

      expect(caught, isA<PeerHttpException>(),
          reason: 'must surface 409 PeerHttpException, not $caught');
      final PeerHttpException httpError = caught! as PeerHttpException;
      expect(httpError.statusCode, HttpStatus.conflict);
      expect(httpError.body, contains('canceled_by_receiver'));

      final Directory partialsDir =
          Directory(p.join(saveDir.path, '.overhop_partials'));
      if (await partialsDir.exists()) {
        expect(await partialsDir.list().toList(), isEmpty);
      }
    });
  });

  group('P1-2: PeerServer snapshots saveDirectory and tracks partial dirs', () {
    test(
        'clearing saveDirectory to null mid-flight does not crash resumable '
        'upload with HTTP 500', () async {
      final Directory dir1 =
          await Directory.systemTemp.createTemp('overhop_p1_2_d1_');
      final Directory srcDir =
          await Directory.systemTemp.createTemp('overhop_p1_2_src_');
      const int size = 512 * 1024; // >= 256 KiB so resumable staging is used
      final Uint8List payload = makePatternBytes(size, seed: 21);
      final File source = File(p.join(srcDir.path, 'midflight.bin'));
      await source.writeAsBytes(payload);
      final String sha = await sha256FileHex(source);

      final List<ReceivedFile> received = <ReceivedFile>[];
      late PeerServer server;
      server = PeerServer(
        alias: 'Overhop-Receiver',
        certificates: serverCert,
        saveDirectory: dir1,
        acceptUploads: true,
        port: 0,
        onUploadFinished: received.add,
        beforeResolveTarget: (String sessionId, String fileId) async {
          // Mutate saveDirectory to null *after* _handleUpload snapshotted it
          // and *before* _streamUpload resolves its partial staging directory.
          server.saveDirectory = null;
        },
      );
      await server.start();
      final PeerClient client = PeerClient(
        host: '127.0.0.1',
        port: server.actualPort,
        expectedFingerprint: server.fingerprint,
      );
      addTearDown(() async {
        client.close();
        await server.stop();
        for (final Directory d in <Directory>[dir1, srcDir]) {
          if (await d.exists()) {
            await d.delete(recursive: true);
          }
        }
      });

      final PrepareUploadResponse prepared = await client.prepareUpload(
        self: self,
        files: <FileMetadata>[
          FileMetadata(
            id: 'mid-1',
            fileName: 'midflight.bin',
            size: size,
            sha256: sha,
          ),
        ],
      );

      final int sent = await client.upload(
        sessionId: prepared.sessionId,
        fileId: 'mid-1',
        token: prepared.files['mid-1']!,
        file: source,
      );

      expect(sent, size);
      expect(received, hasLength(1));
      expect(p.isWithin(dir1.path, received.single.savedPath), isTrue);
      expect(await File(received.single.savedPath).readAsBytes(), payload);
    });

    test(
        'switching saveDirectory from D1 to D2 before cancelSession or '
        'POST /cancel still cleans up .part and .meta.json in D1', () async {
      final Directory dir1 =
          await Directory.systemTemp.createTemp('overhop_p1_2_switch_d1_');
      final Directory dir2 =
          await Directory.systemTemp.createTemp('overhop_p1_2_switch_d2_');

      final List<(String, bool)> ended = <(String, bool)>[];
      final PeerServer server = PeerServer(
        alias: 'Overhop-Receiver',
        certificates: serverCert,
        saveDirectory: dir1,
        acceptUploads: true,
        port: 0,
        onInboundSessionEnded: (String id, {required bool completed}) {
          ended.add((id, completed));
        },
      );
      await server.start();
      final PeerClient client = PeerClient(
        host: '127.0.0.1',
        port: server.actualPort,
        expectedFingerprint: server.fingerprint,
      );
      addTearDown(() async {
        client.close();
        await server.stop();
        for (final Directory d in <Directory>[dir1, dir2]) {
          if (await d.exists()) {
            await d.delete(recursive: true);
          }
        }
      });

      const int size = 512 * 1024;
      final Uint8List data = makePatternBytes(size, seed: 33);
      final Directory d1Partials =
          Directory(p.join(dir1.path, '.overhop_partials'));

      // 1. Receiver-side `cancelSession` after saveDirectory moved D1 -> D2.
      final PrepareUploadResponse p1 = await client.prepareUpload(
        self: self,
        files: const <FileMetadata>[
          FileMetadata(id: 'leak-sync', fileName: 'leak1.bin', size: size),
        ],
      );
      await uploadHalfAndDrop(
        port: server.actualPort,
        sessionId: p1.sessionId,
        fileId: 'leak-sync',
        token: p1.files['leak-sync']!,
        bytesToSend: data.sublist(0, 128 * 1024),
        declaredTotalSize: size,
      );
      final String key1 =
          sha256HexOfString('${normalizeFingerprint(self.fingerprint)}|leak-sync')
              .substring(0, 32);
      final File part1 = File(p.join(d1Partials.path, '$key1.part'));
      final File meta1 = File(p.join(d1Partials.path, '$key1.meta.json'));
      await waitUntil(() async =>
          ended.isNotEmpty && await part1.exists() && await meta1.exists());

      server.saveDirectory = dir2;
      expect(server.cancelSession(p1.sessionId), isTrue);
      expect(await part1.exists(), isFalse,
          reason: '.part in D1 must not leak after saveDirectory changed');
      expect(await meta1.exists(), isFalse,
          reason: '.meta.json in D1 must not leak after saveDirectory changed');

      // 2. Sender-side `POST /cancel` after saveDirectory moved D1 -> null.
      server.saveDirectory = dir1;
      ended.clear();
      final PrepareUploadResponse p2 = await client.prepareUpload(
        self: self,
        files: const <FileMetadata>[
          FileMetadata(id: 'leak-async', fileName: 'leak2.bin', size: size),
        ],
      );
      await uploadHalfAndDrop(
        port: server.actualPort,
        sessionId: p2.sessionId,
        fileId: 'leak-async',
        token: p2.files['leak-async']!,
        bytesToSend: data.sublist(0, 128 * 1024),
        declaredTotalSize: size,
      );
      final String key2 = sha256HexOfString(
              '${normalizeFingerprint(self.fingerprint)}|leak-async')
          .substring(0, 32);
      final File part2 = File(p.join(d1Partials.path, '$key2.part'));
      final File meta2 = File(p.join(d1Partials.path, '$key2.meta.json'));
      await waitUntil(() async =>
          ended.isNotEmpty && await part2.exists() && await meta2.exists());

      server.saveDirectory = null;
      await client.cancel(sessionId: p2.sessionId);
      expect(await part2.exists(), isFalse);
      expect(await meta2.exists(), isFalse);
    });
  });

  group('P1-3: Completed sessions without POST /finish do not trigger 503', () {
    test(
        '70 consecutive completed transfers without POST /finish succeed '
        'without 503 and newest session still accepts POST /finish', () async {
      final Directory saveDir =
          await Directory.systemTemp.createTemp('overhop_p1_3_recv_');
      final Directory srcDir =
          await Directory.systemTemp.createTemp('overhop_p1_3_src_');
      final File source = File(p.join(srcDir.path, 'tiny.bin'));
      await source.writeAsBytes(const <int>[1, 2, 3, 4]);

      final DateTime frozenClock = DateTime.utc(2026, 6, 1, 12, 0, 0);
      var clockTick = 0;
      final List<ReceivedFile> received = <ReceivedFile>[];
      final List<String> finishedBatches = <String>[];

      final PeerServer server = PeerServer(
        alias: 'Overhop-Receiver',
        certificates: serverCert,
        saveDirectory: saveDir,
        acceptUploads: true,
        port: 0,
        now: () => frozenClock.add(Duration(milliseconds: clockTick++)),
        onUploadFinished: received.add,
        onBatchFinished: (
          String sid, {
          required int completedFiles,
          required int declaredFiles,
        }) {
          finishedBatches.add(sid);
        },
      );
      await server.start();
      final PeerClient client = PeerClient(
        host: '127.0.0.1',
        port: server.actualPort,
        expectedFingerprint: server.fingerprint,
      );
      addTearDown(() async {
        client.close();
        await server.stop();
        for (final Directory d in <Directory>[saveDir, srcDir]) {
          if (await d.exists()) {
            await d.delete(recursive: true);
          }
        }
      });

      const int totalTransfers = kDefaultMaxSessions + 6; // 70 > 64
      late String lastSessionId;
      for (int i = 0; i < totalTransfers; i++) {
        final PrepareUploadResponse prepared = await client.prepareUpload(
          self: self,
          files: <FileMetadata>[
            FileMetadata(id: 'f$i', fileName: 'f$i.bin', size: 4),
          ],
        );
        lastSessionId = prepared.sessionId;
        await client.upload(
          sessionId: prepared.sessionId,
          fileId: 'f$i',
          token: prepared.files['f$i']!,
          file: source,
        );
      }

      expect(received, hasLength(totalTransfers));
      expect(server.openSessionCount, lessThanOrEqualTo(kDefaultMaxSessions));

      // The newest completed session was kept (only oldest completed ones were
      // evicted), so an optional POST /finish still resolves it cleanly.
      await client.finishSession(sessionId: lastSessionId);
      expect(finishedBatches, <String>[lastSessionId]);
    });

    test(
        'incomplete abandoned sessions still enforce maxSessions cap while '
        'completed inactive sessions are evicted first', () async {
      final Directory saveDir =
          await Directory.systemTemp.createTemp('overhop_p1_3_cap_recv_');
      final Directory srcDir =
          await Directory.systemTemp.createTemp('overhop_p1_3_cap_src_');
      final File source = File(p.join(srcDir.path, 'small.bin'));
      await source.writeAsBytes(const <int>[9, 8, 7]);

      final PeerServer server = PeerServer(
        alias: 'Overhop-Receiver',
        certificates: serverCert,
        saveDirectory: saveDir,
        acceptUploads: true,
        maxSessions: 4,
        port: 0,
        now: () => DateTime.utc(2026, 6, 1, 12, 0, 0),
      );
      await server.start();
      final PeerClient client = PeerClient(
        host: '127.0.0.1',
        port: server.actualPort,
        expectedFingerprint: server.fingerprint,
      );
      addTearDown(() async {
        client.close();
        await server.stop();
        for (final Directory d in <Directory>[saveDir, srcDir]) {
          if (await d.exists()) {
            await d.delete(recursive: true);
          }
        }
      });

      // 1 completed session + 3 incomplete sessions = 4 (at cap).
      final PrepareUploadResponse donePrep = await client.prepareUpload(
        self: self,
        files: const <FileMetadata>[
          FileMetadata(id: 'done', fileName: 'done.bin', size: 3),
        ],
      );
      await client.upload(
        sessionId: donePrep.sessionId,
        fileId: 'done',
        token: donePrep.files['done']!,
        file: source,
      );
      for (int i = 0; i < 3; i++) {
        await client.prepareUpload(
          self: self,
          files: <FileMetadata>[
            FileMetadata(id: 'inc$i', fileName: 'inc$i.bin', size: 3),
          ],
        );
      }
      expect(server.openSessionCount, 4);

      // Next prepare evicts the 1 completed session and succeeds (now 4
      // incomplete sessions in table).
      final PrepareUploadResponse fifth = await client.prepareUpload(
        self: self,
        files: const <FileMetadata>[
          FileMetadata(id: 'inc3', fileName: 'inc3.bin', size: 3),
        ],
      );
      expect(fifth.sessionId, isNotEmpty);
      expect(server.openSessionCount, 4);

      // Now all 4 sessions are incomplete -> 6th prepare MUST return 503.
      await expectLater(
        client.prepareUpload(
          self: self,
          files: const <FileMetadata>[
            FileMetadata(id: 'overflow', fileName: 'overflow.bin', size: 3),
          ],
        ),
        throwsA(
          isA<PeerHttpException>()
              .having((PeerHttpException e) => e.statusCode, 'statusCode', 503),
        ),
      );
    });
  });

  group('P2-1: PeerServer._handleText rejects empty/whitespace id & text', () {
    test('returns 400 for empty/whitespace id or text and accepts valid text',
        () async {
      final Directory saveDir =
          await Directory.systemTemp.createTemp('overhop_p2_1_recv_');
      final List<TextMessage> texts = <TextMessage>[];
      final List<UploadRejectReason> rejections = <UploadRejectReason>[];
      final PeerServer server = PeerServer(
        alias: 'Overhop-Receiver',
        certificates: serverCert,
        saveDirectory: saveDir,
        acceptUploads: true,
        port: 0,
        onTextReceived: (_, TextMessage m) => texts.add(m),
        onUploadRejected: (_, UploadRejectReason r) => rejections.add(r),
      );
      await server.start();
      final PeerClient client = PeerClient(
        host: '127.0.0.1',
        port: server.actualPort,
        expectedFingerprint: server.fingerprint,
      );
      addTearDown(() async {
        client.close();
        await server.stop();
        if (await saveDir.exists()) {
          await saveDir.delete(recursive: true);
        }
      });

      final List<(String id, String text)> invalidCases = <(String, String)>[
        ('', 'hello'),
        ('   \t ', 'hello'),
        ('id-empty', ''),
        ('id-spaces', '   \n\t  '),
      ];

      for (final (String id, String text) in invalidCases) {
        await expectLater(
          client.sendText(self: self, id: id, text: text),
          throwsA(
            isA<PeerHttpException>()
                .having((PeerHttpException e) => e.statusCode, 'statusCode', 400),
          ),
          reason: 'id="$id" text="$text" must be rejected with 400',
        );
      }

      expect(texts, isEmpty);
      expect(
        rejections,
        List<UploadRejectReason>.filled(
          invalidCases.length,
          UploadRejectReason.badRequest,
        ),
      );

      // Valid text still succeeds.
      await client.sendText(self: self, id: 'ok-1', text: '  hello overhop  ');
      expect(texts, hasLength(1));
      expect(texts.single.id, 'ok-1');
      expect(texts.single.text, '  hello overhop  ');
    });
  });

  group('P2-2: PeerServer duplicate resolution stays clean and bounded', () {
    test(
        'uploads with 200+ char names containing interior spaces/dots land '
        'distinctly with <=200-char basenames and no trailing dots/spaces',
        () async {
      final Directory saveDir =
          await Directory.systemTemp.createTemp('overhop_p2_2_recv_');
      final Directory srcDir =
          await Directory.systemTemp.createTemp('overhop_p2_2_src_');
      final File source = File(p.join(srcDir.path, 'data.bin'));
      await source.writeAsBytes(const <int>[1, 2, 3, 4, 5]);

      final List<ReceivedFile> received = <ReceivedFile>[];
      final PeerServer server = PeerServer(
        alias: 'Overhop-Receiver',
        certificates: serverCert,
        saveDirectory: saveDir,
        acceptUploads: true,
        port: 0,
        onUploadFinished: received.add,
      );
      await server.start();
      final PeerClient client = PeerClient(
        host: '127.0.0.1',
        port: server.actualPort,
        expectedFingerprint: server.fingerprint,
      );
      addTearDown(() async {
        client.close();
        await server.stop();
        for (final Directory d in <Directory>[saveDir, srcDir]) {
          if (await d.exists()) {
            await d.delete(recursive: true);
          }
        }
      });

      final String spacedLong = '${'a' * 195}     ${'b' * 50}';
      final String maxExtName = '${'x' * 196}.txt';
      final PrepareUploadResponse prepared = await client.prepareUpload(
        self: self,
        files: <FileMetadata>[
          FileMetadata(id: 's1', fileName: spacedLong, size: 5),
          FileMetadata(id: 's2', fileName: spacedLong, size: 5),
          FileMetadata(id: 'e1', fileName: maxExtName, size: 5),
          FileMetadata(id: 'e2', fileName: maxExtName, size: 5),
        ],
      );

      for (final String id in <String>['s1', 's2', 'e1', 'e2']) {
        await client.upload(
          sessionId: prepared.sessionId,
          fileId: id,
          token: prepared.files[id]!,
          file: source,
        );
      }

      expect(received, hasLength(4));
      expect(
        received.map((ReceivedFile r) => r.savedPath).toSet(),
        hasLength(4),
      );
      for (final ReceivedFile r in received) {
        expect(r.fileName.length, lessThanOrEqualTo(kMaxFileNameLength));
        expect(r.fileName.endsWith(' '), isFalse);
        expect(r.fileName.endsWith('.'), isFalse);
        expect(await File(r.savedPath).exists(), isTrue);
      }
    });
  });
}
