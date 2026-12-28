import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:overhop_core/overhop_core.dart';
import 'package:path/path.dart' as pathlib;
import 'package:test/test.dart';

/// Virtual [File] backed only by a declared [length], paired with
/// `PeerClient.upload(openStream: ...)` so large streaming tests never allocate
/// a multi-hundred-MiB source file on disk.
class _SyntheticFile implements File {
  _SyntheticFile(this._length);

  final int _length;

  @override
  Future<int> length() async => _length;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Computes the SHA-256 hex digest of [block] repeated [count] times on a
/// worker isolate without capturing any enclosing test state.
Future<String> _hashRepeatedBlockOnIsolate(Uint8List block, int count) =>
    Isolate.run(() {
      final Sha256Accumulator acc = Sha256Accumulator();
      for (int i = 0; i < count; i++) {
        acc.add(block);
      }
      return acc.finish();
    });

void main() {
  const int kOneMiB = 1024 * 1024;
  const int kOneGiB = 1024 * kOneMiB;
  const int k100GiB = 100 * kOneGiB;
  const int kOneTiB = 1024 * kOneGiB;

  String joinPath(Directory dir, String name) => pathlib.join(dir.path, name);

  late Directory root;
  late DeviceCertificate serverCert;
  late DeviceCertificate clientCert;
  late DeviceInfo self;

  late Directory saveDir;
  late Directory srcDir;
  late PeerServer server;
  late PeerClient client;
  late DateTime fakeNow;
  late List<ReceivedFile> finished;
  late List<InboundTransferUpdate> inboundUpdates;
  late List<(String, bool)> endedSessions;

  Uint8List makePatternBytes(int length, {int seed = 19}) {
    final Uint8List data = Uint8List(length);
    for (int i = 0; i < length; i++) {
      data[i] = ((i * 37) + seed + (i >> 8)) & 0xff;
    }
    return data;
  }

  Future<void> uploadHalfAndDrop({
    required int port,
    required String sessionId,
    required String fileId,
    required String token,
    required Uint8List bytesToSend,
    required int declaredTotalSize,
    int offset = 0,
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
          if (offset > 0) 'offset': '$offset',
        },
      );
      final HttpClientRequest req = await raw.postUrl(uri);
      req.headers.contentType = ContentType.binary;
      req.contentLength = declaredTotalSize - offset;
      req.add(bytesToSend);
      await req.flush();
      await Future<void>.delayed(const Duration(milliseconds: 120));
    } finally {
      raw.close(force: true);
    }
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
      await Future<void>.delayed(const Duration(milliseconds: 25));
    }
  }

  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('overhop_large_');
    serverCert = await DeviceCertificate.loadOrCreate(
      directory: Directory(joinPath(root, 'server-cert')),
    );
    clientCert = await DeviceCertificate.loadOrCreate(
      directory: Directory(joinPath(root, 'client-cert')),
      commonName: 'sender',
    );
    self = DeviceInfo(
      alias: 'Overhop-Large-Sender',
      fingerprint: clientCert.fingerprint,
      port: 0,
    );
  });

  tearDownAll(() async {
    if (await root.exists()) {
      await root.delete(recursive: true);
    }
  });

  setUp(() async {
    fakeNow = DateTime.utc(2026, 6, 1, 12, 0, 0);
    finished = <ReceivedFile>[];
    inboundUpdates = <InboundTransferUpdate>[];
    endedSessions = <(String, bool)>[];
    saveDir = await Directory.systemTemp.createTemp('overhop_large_recv_');
    srcDir = await Directory.systemTemp.createTemp('overhop_large_src_');
    server = PeerServer(
      alias: 'Overhop-Large-Receiver',
      certificates: serverCert,
      saveDirectory: saveDir,
      acceptUploads: true,
      port: 0,
      now: () => fakeNow,
      onUploadFinished: finished.add,
      onInboundProgress: inboundUpdates.add,
      onInboundSessionEnded: (String id, {required bool completed}) =>
          endedSessions.add((id, completed)),
    );
    await server.start();
    client = PeerClient(
      host: '127.0.0.1',
      port: server.actualPort,
      expectedFingerprint: server.fingerprint,
    );
    addTearDown(() async {
      client.close();
      await server.stop();
      for (final Directory dir in <Directory>[saveDir, srcDir]) {
        if (await dir.exists()) {
          await dir.delete(recursive: true);
        }
      }
    });
  });

  group('large file & multi-file /prepare limits', () {
    test('/prepare accepts 100 GiB and 1 TiB single files, rejects > 1 TiB',
        () async {
      expect(kDefaultMaxUploadBytes, kOneTiB);

      // 100 GiB (107,374,182,400 bytes) must be accepted with 200 OK + token.
      final PrepareUploadResponse resp100 = await client.prepareUpload(
        self: self,
        files: const <FileMetadata>[
          FileMetadata(
            id: 'file-100gib',
            fileName: 'archive_100gib.tar',
            size: k100GiB,
          ),
        ],
      );
      expect(resp100.isEmpty, isFalse);
      expect(resp100.files['file-100gib'], isNotEmpty);
      expect(resp100.received['file-100gib'], 0);
      await client.cancel(sessionId: resp100.sessionId);

      // Exact 1 TiB cap must also be accepted.
      final PrepareUploadResponse resp1TiB = await client.prepareUpload(
        self: self,
        files: const <FileMetadata>[
          FileMetadata(
            id: 'file-1tib',
            fileName: 'archive_1tib.tar',
            size: kOneTiB,
          ),
        ],
      );
      expect(resp1TiB.isEmpty, isFalse);
      expect(resp1TiB.files['file-1tib'], isNotEmpty);
      await client.cancel(sessionId: resp1TiB.sessionId);

      // 1 TiB + 1 byte must still be rejected with 413 Payload Too Large.
      await expectLater(
        client.prepareUpload(
          self: self,
          files: const <FileMetadata>[
            FileMetadata(
              id: 'file-too-big',
              fileName: 'archive_over_1tib.tar',
              size: kOneTiB + 1,
            ),
          ],
        ),
        throwsA(
          isA<PeerHttpException>().having(
            (PeerHttpException e) => e.statusCode,
            'statusCode',
            HttpStatus.requestEntityTooLarge,
          ),
        ),
      );
    });

    test('/prepare accepts 40 GiB multi-file batch and 500-file batch',
        () async {
      // 20 files x 2 GiB = 40 GiB in a single session.
      final List<FileMetadata> batch40GiB = List<FileMetadata>.generate(
        20,
        (int i) => FileMetadata(
          id: 'part-$i',
          fileName: 'segment_$i.bin',
          size: 2 * kOneGiB,
        ),
      );
      final PrepareUploadResponse resp40 = await client.prepareUpload(
        self: self,
        files: batch40GiB,
      );
      expect(resp40.isEmpty, isFalse);
      expect(resp40.files, hasLength(20));
      for (int i = 0; i < 20; i++) {
        expect(resp40.files['part-$i'], isNotEmpty);
        expect(resp40.received['part-$i'], 0);
      }
      await client.cancel(sessionId: resp40.sessionId);

      // 500 files in one folder batch in a single session.
      final List<FileMetadata> batch500 = List<FileMetadata>.generate(
        500,
        (int i) => FileMetadata(
          id: 'f-$i',
          fileName: 'item_$i.dat',
          size: 100 * kOneMiB,
          relativePath: 'dir_${i ~/ 50}/item_$i.dat',
        ),
      );
      final PrepareUploadResponse resp500 = await client.prepareUpload(
        self: self,
        files: batch500,
        folder: const FolderDescriptor(name: 'Batch500', count: 500),
      );
      expect(resp500.isEmpty, isFalse);
      expect(resp500.files, hasLength(500));
      expect(resp500.files['f-0'], isNotEmpty);
      expect(resp500.files['f-499'], isNotEmpty);
      await client.cancel(sessionId: resp500.sessionId);
    });
  });

  group('real continuous TLS streaming & body-completion progress', () {
    test(
      'streams 512 MiB synthesized over real TLS with exact bytes, SHA-256, '
      'and pre-200 progress reporting',
      () async {
        const int totalBytes = 512 * kOneMiB; // 536,870,912 bytes
        const int chunkBytes = 256 * 1024; // 256 KiB per yielded chunk
        const int chunkCount = totalBytes ~/ chunkBytes; // 2048 chunks
        final Uint8List block = makePatternBytes(chunkBytes, seed: 73);

        // Precompute exact SHA-256 of the synthesized 512 MiB stream on a
        // worker isolate without writing any 512 MiB source file to disk.
        final String expectedSha =
            await _hashRepeatedBlockOnIsolate(block, chunkCount);

        final FileMetadata meta = FileMetadata(
          id: 'stream-512mib',
          fileName: 'stream_512mib.bin',
          size: totalBytes,
          sha256: expectedSha,
        );
        final PrepareUploadResponse prepared = await client.prepareUpload(
          self: self,
          files: <FileMetadata>[meta],
        );
        final String token = prepared.files['stream-512mib']!;

        final List<int> progress = <int>[];
        bool uploadReturned = false;
        bool fullReportedBeforeReturn = false;

        final Stopwatch watch = Stopwatch()..start();
        final int sent = await client.upload(
          sessionId: prepared.sessionId,
          fileId: 'stream-512mib',
          token: token,
          file: _SyntheticFile(totalBytes),
          openStream: (int offset) async* {
            int remaining = totalBytes - offset;
            while (remaining > 0) {
              final int take = remaining < chunkBytes ? remaining : chunkBytes;
              yield take == chunkBytes ? block : block.sublist(0, take);
              remaining -= take;
            }
          },
          onProgress: (int bytesSent) {
            progress.add(bytesSent);
            if (bytesSent == totalBytes && !uploadReturned) {
              fullReportedBeforeReturn = true;
            }
          },
        );
        uploadReturned = true;
        watch.stop();

        final double seconds = watch.elapsedMicroseconds / 1000000.0;
        final double mibPerSec =
            seconds > 0 ? (totalBytes / kOneMiB) / seconds : 0;
        // Visible in test output for throughput verification.
        // ignore: avoid_print
        print(
          '[512 MiB real TLS] ${totalBytes ~/ kOneMiB} MiB in '
          '${seconds.toStringAsFixed(2)}s '
          '(${mibPerSec.toStringAsFixed(1)} MiB/s)',
        );

        expect(sent, totalBytes);
        expect(fullReportedBeforeReturn, isTrue);
        expect(progress, isNotEmpty);
        expect(progress.length, greaterThanOrEqualTo(512));
        expect(progress.last, totalBytes);
        // Must not double-report final length after 200 OK.
        expect(progress.where((int v) => v == totalBytes).length, 1);
        for (int i = 1; i < progress.length; i++) {
          expect(progress[i], greaterThan(progress[i - 1]));
        }

        expect(finished, hasLength(1));
        final ReceivedFile record = finished.single;
        expect(record.size, totalBytes);
        expect(record.sha256, expectedSha);
        expect(record.sha256Matched, isTrue);
        expect(await File(record.savedPath).length(), totalBytes);

        // Verify receiver inbound progress observed 64-bit byte counts cleanly.
        expect(inboundUpdates, isNotEmpty);
        expect(inboundUpdates.last.fileBytesReceived, totalBytes);
        expect(inboundUpdates.last.sessionBytesReceived, totalBytes);
      },
      timeout: const Timeout(Duration(minutes: 2)),
    );

    test(
      'PeerClient.upload reports final length on body-stream completion BEFORE '
      '200 OK for non-1MiB-aligned size and does not double-report',
      () async {
        // 2 MiB + 300 KiB: the final 300 KiB tail is smaller than
        // kUploadProgressStepBytes (1 MiB), so only the `onDone` hook can
        // report `totalBytes` before the server sends `200 OK`.
        const int totalBytes = 2 * kOneMiB + 300 * 1024;
        final Uint8List chunk = makePatternBytes(64 * 1024, seed: 5);

        final Completer<void> allow200Response = Completer<void>();
        final Completer<void> serverReceivedAll = Completer<void>();

        final ServerSocket rawServer = await ServerSocket.bind(
          InternetAddress.loopbackIPv4,
          0,
        );
        addTearDown(rawServer.close);

        rawServer.listen((Socket socket) {
          var headersParsed = false;
          var bodyBytes = 0;
          final List<int> headerBuf = <int>[];
          socket.listen((Uint8List data) async {
            if (!headersParsed) {
              headerBuf.addAll(data);
              for (int i = 0; i + 3 < headerBuf.length; i++) {
                if (headerBuf[i] == 13 &&
                    headerBuf[i + 1] == 10 &&
                    headerBuf[i + 2] == 13 &&
                    headerBuf[i + 3] == 10) {
                  headersParsed = true;
                  bodyBytes = headerBuf.length - (i + 4);
                  break;
                }
              }
            } else {
              bodyBytes += data.length;
            }
            if (headersParsed &&
                bodyBytes >= totalBytes &&
                !serverReceivedAll.isCompleted) {
              serverReceivedAll.complete();
              await allow200Response.future;
              final String jsonBody = jsonEncode(
                encodeFrame(
                  kFramePutReply,
                  <String, dynamic>{'received': totalBytes},
                ),
              );
              final List<int> bodyBytesOut = utf8.encode(jsonBody);
              socket.write(
                'HTTP/1.1 200 OK\r\n'
                'Content-Type: application/json; charset=utf-8\r\n'
                'Content-Length: ${bodyBytesOut.length}\r\n'
                'Connection: close\r\n'
                '\r\n',
              );
              socket.add(bodyBytesOut);
              await socket.flush();
              await socket.close();
            }
          });
        });

        final PeerClient rawClient = PeerClient(
          host: '127.0.0.1',
          port: rawServer.port,
          scheme: ProtocolScheme.http,
        );
        addTearDown(rawClient.close);

        final List<int> progress = <int>[];
        final Completer<void> sawFullProgress = Completer<void>();
        final Future<int> uploadFuture = rawClient.upload(
          sessionId: 'sess-pre200',
          fileId: 'file-pre200',
          token: 'tok-pre200',
          file: _SyntheticFile(totalBytes),
          openStream: (int offset) async* {
            int remaining = totalBytes - offset;
            while (remaining > 0) {
              final int take =
                  remaining < chunk.length ? remaining : chunk.length;
              yield take == chunk.length ? chunk : chunk.sublist(0, take);
              remaining -= take;
            }
          },
          onProgress: (int bytesSent) {
            progress.add(bytesSent);
            if (bytesSent == totalBytes && !sawFullProgress.isCompleted) {
              sawFullProgress.complete();
            }
          },
        );

        // Both server receipt and client's final `onProgress(totalBytes)` MUST
        // complete while `allow200Response` is still uncompleted (before 200 OK
        // is even written to the wire!).
        await serverReceivedAll.future.timeout(const Duration(seconds: 5));
        await sawFullProgress.future.timeout(const Duration(seconds: 5));
        expect(allow200Response.isCompleted, isFalse);

        allow200Response.complete();
        final int sent = await uploadFuture.timeout(const Duration(seconds: 5));
        expect(sent, totalBytes);
        expect(progress.last, totalBytes);
        // Must be reported exactly once (no duplicate call after 200 OK).
        expect(progress.where((int v) => v == totalBytes).length, 1);
      },
    );
  });

  group('resume without declared sha256', () {
    test(
      'resuming upload with sha256: null skips worker and disk re-hash and '
      'produces exact bytes on disk',
      () async {
        var spawnerCalls = 0;
        final List<ReceivedFile> resumeFinished = <ReceivedFile>[];
        final List<(String, bool)> resumeEnded = <(String, bool)>[];
        final Directory resumeSave =
            await Directory.systemTemp.createTemp('overhop_nosha_save_');

        final PeerServer resumeServer = PeerServer(
          alias: 'Overhop-NoSha-Receiver',
          certificates: serverCert,
          saveDirectory: resumeSave,
          acceptUploads: true,
          port: 0,
          now: () => fakeNow,
          onUploadFinished: resumeFinished.add,
          onInboundSessionEnded: (String id, {required bool completed}) =>
              resumeEnded.add((id, completed)),
          hashWorkerSpawner: () {
            spawnerCalls += 1;
            throw StateError('worker intentionally disabled in test');
          },
        );
        await resumeServer.start();
        final PeerClient resumeClient = PeerClient(
          host: '127.0.0.1',
          port: resumeServer.actualPort,
          expectedFingerprint: resumeServer.fingerprint,
        );
        addTearDown(() async {
          resumeClient.close();
          await resumeServer.stop();
          if (await resumeSave.exists()) {
            await resumeSave.delete(recursive: true);
          }
        });

        const int size = kOneMiB;
        const int half = 512 * 1024;
        final Uint8List fullBytes = makePatternBytes(size, seed: 88);
        final File source = File(joinPath(srcDir, 'nosha_resume.bin'));
        await source.writeAsBytes(fullBytes);

        // No sha256 declared!
        const FileMetadata meta = FileMetadata(
          id: 'resume-nosha-1',
          fileName: 'nosha_resume.bin',
          size: size,
        );

        final PrepareUploadResponse firstPrepare = await resumeClient
            .prepareUpload(self: self, files: const <FileMetadata>[meta]);
        await uploadHalfAndDrop(
          port: resumeServer.actualPort,
          sessionId: firstPrepare.sessionId,
          fileId: 'resume-nosha-1',
          token: firstPrepare.files['resume-nosha-1']!,
          bytesToSend: fullBytes.sublist(0, half),
          declaredTotalSize: size,
        );

        final Directory partialsDir =
            Directory(pathlib.join(resumeSave.path, '.overhop_partials'));
        final String key = sha256HexOfString(
          '${normalizeFingerprint(self.fingerprint)}|resume-nosha-1',
        ).substring(0, 32);
        final File partFile = File(pathlib.join(partialsDir.path, '$key.part'));
        final File metaFile =
            File(pathlib.join(partialsDir.path, '$key.meta.json'));

        await waitUntil(() async =>
            await partFile.exists() &&
            await metaFile.exists() &&
            resumeEnded.isNotEmpty);

        // Reset spawner call counter before the resumed upload.
        spawnerCalls = 0;

        final PrepareUploadResponse retryPrepare = await resumeClient
            .prepareUpload(self: self, files: const <FileMetadata>[meta]);
        final int resumeOffset = retryPrepare.received['resume-nosha-1'] ?? 0;
        expect(resumeOffset, greaterThan(0));
        expect(resumeOffset, lessThan(size));

        final int sent = await resumeClient.upload(
          sessionId: retryPrepare.sessionId,
          fileId: 'resume-nosha-1',
          token: retryPrepare.files['resume-nosha-1']!,
          file: source,
          offset: resumeOffset,
        );
        expect(sent, size);

        // Neither the streaming hash worker nor full-disk re-hash ran on resume.
        expect(spawnerCalls, 0);
        expect(resumeFinished, hasLength(1));
        final ReceivedFile record = resumeFinished.single;
        expect(record.size, size);
        expect(record.sha256, isEmpty);
        expect(record.sha256Matched, isTrue);
        expect(await File(record.savedPath).readAsBytes(), fullBytes);
        expect(await partFile.exists(), isFalse);
        expect(await metaFile.exists(), isFalse);
      },
    );
  });

  group('large single partial preservation vs explicit small-cap eviction', () {
    test(
      'selectPartialKeysToEvict preserves single newest huge partial under '
      'default 64 GiB cap while evicting older partials and honoring small caps',
      () {
        expect(kDefaultMaxPartialCacheBytes, 64 * kOneGiB);
        final DateTime t0 = DateTime.utc(2026, 6, 1, 10, 0, 0);
        final DateTime t1 = t0.add(const Duration(minutes: 5));
        final DateTime t2 = t0.add(const Duration(minutes: 10));

        // Single 80 GiB partial exceeds 64 GiB default cap alone -> preserved!
        expect(
          PeerServer.selectPartialKeysToEvict(
            <({String key, int size, DateTime updatedAt})>[
              (key: 'huge-80g', size: 80 * kOneGiB, updatedAt: t0),
            ],
            maxPartialCacheBytes: kDefaultMaxPartialCacheBytes,
          ),
          isEmpty,
        );

        // 20 GiB old + 80 GiB newest -> evicts only the older partial and
        // preserves the single newest 80 GiB partial.
        expect(
          PeerServer.selectPartialKeysToEvict(
            <({String key, int size, DateTime updatedAt})>[
              (key: 'newest-80g', size: 80 * kOneGiB, updatedAt: t1),
              (key: 'old-20g', size: 20 * kOneGiB, updatedAt: t0),
            ],
            maxPartialCacheBytes: kDefaultMaxPartialCacheBytes,
          ),
          <String>['old-20g'],
        );

        // 30 GiB + 40 GiB + 70 GiB -> evicts both older partials, keeps newest.
        expect(
          PeerServer.selectPartialKeysToEvict(
            <({String key, int size, DateTime updatedAt})>[
              (key: 'old-1', size: 30 * kOneGiB, updatedAt: t0),
              (key: 'old-2', size: 40 * kOneGiB, updatedAt: t1),
              (key: 'newest-70g', size: 70 * kOneGiB, updatedAt: t2),
            ],
            maxPartialCacheBytes: kDefaultMaxPartialCacheBytes,
          ),
          <String>['old-1', 'old-2'],
        );

        // Explicit small cap (< kDefaultMaxPartialCacheBytes) keeps strict
        // cap eviction, even for a single partial exceeding the cap.
        expect(
          PeerServer.selectPartialKeysToEvict(
            <({String key, int size, DateTime updatedAt})>[
              (key: 'over-small-cap', size: 512 * 1024, updatedAt: t0),
            ],
            maxPartialCacheBytes: 256 * 1024,
          ),
          <String>['over-small-cap'],
        );
      },
    );

    test(
      'default maxPartialCacheBytes preserves partial end-to-end while '
      'explicit small cap evicts cleanly',
      () async {
        // 1. Default server (64 GiB cap) preserves an interrupted partial.
        const int size = kOneMiB;
        final Uint8List data = makePatternBytes(size, seed: 41);
        final FileMetadata meta = FileMetadata(
          id: 'preserve-default',
          fileName: 'preserve.bin',
          size: size,
          sha256: sha256HexOfBytes(data),
        );
        final PrepareUploadResponse pDefault = await client
            .prepareUpload(self: self, files: <FileMetadata>[meta]);
        await uploadHalfAndDrop(
          port: server.actualPort,
          sessionId: pDefault.sessionId,
          fileId: 'preserve-default',
          token: pDefault.files['preserve-default']!,
          bytesToSend: data.sublist(0, 512 * 1024),
          declaredTotalSize: size,
        );

        final Directory defaultPartials =
            Directory(pathlib.join(saveDir.path, '.overhop_partials'));
        final String defaultKey = sha256HexOfString(
          '${normalizeFingerprint(self.fingerprint)}|preserve-default',
        ).substring(0, 32);
        final File defaultPart =
            File(pathlib.join(defaultPartials.path, '$defaultKey.part'));
        await waitUntil(() async =>
            endedSessions.isNotEmpty && await defaultPart.exists());

        // Advance past the 10-minute partial cleanup throttle (still well within
        // 24h TTL) so `/prepare` runs `_cleanupPartials()` before resume lookup.
        fakeNow = fakeNow.add(const Duration(minutes: 11));
        final PrepareUploadResponse retryDefault = await client
            .prepareUpload(self: self, files: <FileMetadata>[meta]);
        expect(retryDefault.received['preserve-default'], greaterThan(0));
        expect(await defaultPart.exists(), isTrue);

        // 2. Explicit small cap (128 KiB) strictly evicts an over-cap partial
        // once inactive and swept during `/prepare`.
        final Directory smallSave =
            await Directory.systemTemp.createTemp('overhop_smallcap_save_');
        final Directory smallParts =
            await Directory.systemTemp.createTemp('overhop_smallcap_parts_');
        final List<(String, bool)> smallEnded = <(String, bool)>[];
        DateTime smallClock = DateTime.utc(2026, 6, 1, 12, 0, 0);
        final PeerServer smallServer = PeerServer(
          alias: 'SmallCap-Receiver',
          certificates: serverCert,
          saveDirectory: smallSave,
          partialDirectory: smallParts,
          maxPartialCacheBytes: 128 * 1024,
          acceptUploads: true,
          port: 0,
          now: () => smallClock,
          onInboundSessionEnded: (String id, {required bool completed}) =>
              smallEnded.add((id, completed)),
        );
        await smallServer.start();
        final PeerClient smallClient = PeerClient(
          host: '127.0.0.1',
          port: smallServer.actualPort,
          expectedFingerprint: smallServer.fingerprint,
        );
        addTearDown(() async {
          smallClient.close();
          await smallServer.stop();
          for (final Directory d in <Directory>[smallSave, smallParts]) {
            if (await d.exists()) {
              await d.delete(recursive: true);
            }
          }
        });

        final FileMetadata smallCapMeta = FileMetadata(
          id: 'evict-small-cap',
          fileName: 'evict.bin',
          size: size,
          sha256: sha256HexOfBytes(data),
        );
        final PrepareUploadResponse pSmall = await smallClient
            .prepareUpload(self: self, files: <FileMetadata>[smallCapMeta]);
        await uploadHalfAndDrop(
          port: smallServer.actualPort,
          sessionId: pSmall.sessionId,
          fileId: 'evict-small-cap',
          token: pSmall.files['evict-small-cap']!,
          bytesToSend: data.sublist(0, 512 * 1024),
          declaredTotalSize: size,
        );
        await waitUntil(() => smallEnded.isNotEmpty);

        // Advance past cleanup throttle -> `/prepare` sweeps and strictly
        // evicts the 512 KiB partial exceeding the explicit 128 KiB cap.
        smallClock = smallClock.add(const Duration(minutes: 11));
        final PrepareUploadResponse retrySmall = await smallClient
            .prepareUpload(self: self, files: <FileMetadata>[smallCapMeta]);
        expect(retrySmall.received['evict-small-cap'], 0);
        expect(await smallParts.list().toList(), isEmpty);
      },
    );
  });
}
