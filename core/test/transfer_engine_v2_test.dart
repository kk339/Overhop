import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:overhop_core/overhop_core.dart';
import 'package:path/path.dart' as pathlib;
import 'package:test/test.dart';

void main() {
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
  late List<InboundTransferUpdate> progressUpdates;
  late List<(String, bool)> endedSessions;

  Uint8List makePatternBytes(int length, {int seed = 17}) {
    final Uint8List data = Uint8List(length);
    for (int i = 0; i < length; i++) {
      data[i] = ((i * 31) + seed + (i >> 8)) & 0xff;
    }
    return data;
  }

  Future<File> writePatternFile(
    String name,
    int length, {
    int seed = 17,
  }) async {
    final File file = File(joinPath(srcDir, name));
    await file.writeAsBytes(makePatternBytes(length, seed: seed));
    return file;
  }

  /// Sends [bytesToSend] of [source] (declared with [declaredTotalSize]) over a
  /// raw TLS socket and forcefully drops the TCP connection so the server
  /// observes a real mid-stream disconnect.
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
      // Give the server time to drain the flushed buffer into the `.part` sink.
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

  Future<PeerServer> startServer({
    Directory? saveDirectory,
    Directory? partialDirectory,
    int minResumeBytes = kDefaultMinResumeBytes,
    Duration partialTtl = kDefaultPartialTtl,
    int maxPartialCacheBytes = kDefaultMaxPartialCacheBytes,
    DateTime Function()? clock,
    void Function(InboundTransferUpdate)? onProgress,
    void Function(String, {required bool completed})? onEnded,
    void Function(ReceivedFile)? onFinished,
    BatchFinishedCallback? onBatchFinished,
  }) async {
    final PeerServer s = PeerServer(
      alias: 'Overhop-Receiver',
      certificates: serverCert,
      saveDirectory: saveDirectory ?? saveDir,
      partialDirectory: partialDirectory,
      minResumeBytes: minResumeBytes,
      partialTtl: partialTtl,
      maxPartialCacheBytes: maxPartialCacheBytes,
      acceptUploads: true,
      port: 0,
      now: clock ?? () => fakeNow,
      onUploadFinished: onFinished ?? finished.add,
      onInboundProgress: onProgress ?? progressUpdates.add,
      onInboundSessionEnded: onEnded ??
          (String id, {required bool completed}) =>
              endedSessions.add((id, completed)),
      onBatchFinished: onBatchFinished,
    );
    await s.start();
    return s;
  }

  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('overhop_v2_');
    serverCert = await DeviceCertificate.loadOrCreate(
      directory: Directory(joinPath(root, 'server-cert')),
    );
    clientCert = await DeviceCertificate.loadOrCreate(
      directory: Directory(joinPath(root, 'client-cert')),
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

  setUp(() async {
    fakeNow = DateTime.utc(2026, 6, 1, 12, 0, 0);
    finished = <ReceivedFile>[];
    progressUpdates = <InboundTransferUpdate>[];
    endedSessions = <(String, bool)>[];
    saveDir = await Directory.systemTemp.createTemp('overhop_v2_recv_');
    srcDir = await Directory.systemTemp.createTemp('overhop_v2_src_');
    server = await startServer();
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

  group('true lightweight resume', () {
    test(
        'drop at 50% -> partial preserved -> prepare & GET /resume report '
        'exact offset -> upload(offset:) resumes & verifies full SHA-256',
        () async {
      const int size = 1024 * 1024; // 1 MiB (>= 256 KiB minResumeBytes)
      const int half = 512 * 1024;
      final Uint8List fullBytes = makePatternBytes(size, seed: 42);
      final File source = File(joinPath(srcDir, 'resume.bin'));
      await source.writeAsBytes(fullBytes);
      final String sha = await sha256FileHex(source);

      final FileMetadata meta = FileMetadata(
        id: 'file-resume-1',
        fileName: 'resume.bin',
        size: size,
        sha256: sha,
      );

      // 1. Prepare and drop TCP after uploading 50%.
      final PrepareUploadResponse firstPrepare =
          await client.prepareUpload(self: self, files: <FileMetadata>[meta]);
      expect(firstPrepare.received['file-resume-1'], 0);

      await uploadHalfAndDrop(
        port: server.actualPort,
        sessionId: firstPrepare.sessionId,
        fileId: 'file-resume-1',
        token: firstPrepare.files['file-resume-1']!,
        bytesToSend: fullBytes.sublist(0, half),
        declaredTotalSize: size,
      );

      final Directory partialsDir =
          Directory(pathlib.join(saveDir.path, '.overhop_partials'));
      final String key =
          sha256HexOfString('${normalizeFingerprint(self.fingerprint)}|file-resume-1')
              .substring(0, 32);
      final File partFile = File(pathlib.join(partialsDir.path, '$key.part'));
      final File metaFile =
          File(pathlib.join(partialsDir.path, '$key.meta.json'));

      await waitUntil(() async =>
          await partFile.exists() &&
          await metaFile.exists() &&
          endedSessions.isNotEmpty);

      final int savedPartLen = await partFile.length();
      expect(savedPartLen, greaterThan(0));
      expect(savedPartLen, lessThan(size));
      expect(finished, isEmpty);

      // 2. Re-prepare reports exact preserved offset in `received`.
      final PrepareUploadResponse retryPrepare =
          await client.prepareUpload(self: self, files: <FileMetadata>[meta]);
      final int prepareOffset = retryPrepare.received['file-resume-1'] ?? 0;
      expect(prepareOffset, savedPartLen);

      // 3. GET /resume reports the exact same offset.
      final int resumeOffset = await client.resume(
        sessionId: retryPrepare.sessionId,
        fileId: 'file-resume-1',
      );
      expect(resumeOffset, savedPartLen);

      // 4. Resume upload from offset and verify client progress jumps to offset.
      final List<int> clientProgress = <int>[];
      final int uploadedLen = await client.upload(
        sessionId: retryPrepare.sessionId,
        fileId: 'file-resume-1',
        token: retryPrepare.files['file-resume-1']!,
        file: source,
        offset: resumeOffset,
        onProgress: clientProgress.add,
      );
      expect(uploadedLen, size);
      expect(clientProgress.first, resumeOffset);
      expect(clientProgress.last, size);

      // 5. Full SHA-256 verified, file byte-identical, `.part` & `.meta.json` deleted.
      expect(finished, hasLength(1));
      final ReceivedFile record = finished.single;
      expect(record.size, size);
      expect(record.sha256, sha);
      expect(record.sha256Matched, isTrue);
      expect(await File(record.savedPath).readAsBytes(), fullBytes);
      expect(await partFile.exists(), isFalse);
      expect(await metaFile.exists(), isFalse);
    });

    test('resume with offset smaller than preserved partial truncates cleanly',
        () async {
      const int size = 512 * 1024;
      const int initialSend = 300 * 1024;
      final Uint8List fullBytes = makePatternBytes(size, seed: 99);
      final File source = File(joinPath(srcDir, 'truncate.bin'));
      await source.writeAsBytes(fullBytes);
      final String sha = await sha256FileHex(source);

      final FileMetadata meta = FileMetadata(
        id: 'file-trunc',
        fileName: 'truncate.bin',
        size: size,
        sha256: sha,
      );

      final PrepareUploadResponse first =
          await client.prepareUpload(self: self, files: <FileMetadata>[meta]);
      await uploadHalfAndDrop(
        port: server.actualPort,
        sessionId: first.sessionId,
        fileId: 'file-trunc',
        token: first.files['file-trunc']!,
        bytesToSend: fullBytes.sublist(0, initialSend),
        declaredTotalSize: size,
      );

      await waitUntil(() => endedSessions.isNotEmpty);

      final PrepareUploadResponse retry =
          await client.prepareUpload(self: self, files: <FileMetadata>[meta]);
      final int serverHas = retry.received['file-trunc'] ?? 0;
      expect(serverHas, greaterThan(64 * 1024));

      // Deliberately request a smaller offset than what server persisted.
      final int rewindOffset = serverHas - 32 * 1024;
      final int sent = await client.upload(
        sessionId: retry.sessionId,
        fileId: 'file-trunc',
        token: retry.files['file-trunc']!,
        file: source,
        offset: rewindOffset,
      );
      expect(sent, size);
      expect(finished, hasLength(1));
      expect(finished.single.sha256, sha);
      expect(await File(finished.single.savedPath).readAsBytes(), fullBytes);
    });

    test('GET /resume returns 403 for unknown session, 404 for unknown file, '
        'and full size once completed', () async {
      final File source = await writePatternFile('done_resume.bin', 300 * 1024);
      final String sha = await sha256FileHex(source);
      final PrepareUploadResponse prepared = await client.prepareUpload(
        self: self,
        files: <FileMetadata>[
          FileMetadata(
            id: 'f-done',
            fileName: 'done_resume.bin',
            size: 300 * 1024,
            sha256: sha,
          ),
        ],
      );

      await expectLater(
        client.resume(sessionId: 'unknown-session', fileId: 'f-done'),
        throwsA(isA<PeerHttpException>()
            .having((e) => e.statusCode, 'statusCode', HttpStatus.forbidden)),
      );
      await expectLater(
        client.resume(sessionId: prepared.sessionId, fileId: 'unknown-file'),
        throwsA(isA<PeerHttpException>()
            .having((e) => e.statusCode, 'statusCode', HttpStatus.notFound)),
      );
      expect(
        await client.resume(sessionId: prepared.sessionId, fileId: 'f-done'),
        0,
      );

      await client.upload(
        sessionId: prepared.sessionId,
        fileId: 'f-done',
        token: prepared.files['f-done']!,
        file: source,
      );
      expect(
        await client.resume(sessionId: prepared.sessionId, fileId: 'f-done'),
        300 * 1024,
      );
    });

    test('PeerClient.upload validates out-of-range offsets', () async {
      final File source = await writePatternFile('small.bin', 1024);
      await expectLater(
        client.upload(
          sessionId: 's',
          fileId: 'f',
          token: 't',
          file: source,
          offset: -1,
        ),
        throwsA(isA<RangeError>()),
      );
      await expectLater(
        client.upload(
          sessionId: 's',
          fileId: 'f',
          token: 't',
          file: source,
          offset: 1025,
        ),
        throwsA(isA<RangeError>()),
      );
    });
  });

  group('resume safety', () {
    test('changed sha256 or size on retry resets prepare received to 0',
        () async {
      const int size = 512 * 1024;
      final Uint8List fullBytes = makePatternBytes(size, seed: 7);
      final File source = File(joinPath(srcDir, 'safe.bin'));
      await source.writeAsBytes(fullBytes);
      final String sha = await sha256FileHex(source);

      final FileMetadata metaV1 = FileMetadata(
        id: 'file-safe',
        fileName: 'safe.bin',
        size: size,
        sha256: sha,
      );

      final PrepareUploadResponse first =
          await client.prepareUpload(self: self, files: <FileMetadata>[metaV1]);
      await uploadHalfAndDrop(
        port: server.actualPort,
        sessionId: first.sessionId,
        fileId: 'file-safe',
        token: first.files['file-safe']!,
        bytesToSend: fullBytes.sublist(0, 256 * 1024),
        declaredTotalSize: size,
      );
      await waitUntil(() => endedSessions.isNotEmpty);

      // Retry with different SHA-256 -> must NOT resume stale bytes.
      final PrepareUploadResponse diffSha = await client.prepareUpload(
        self: self,
        files: <FileMetadata>[
          FileMetadata(
            id: 'file-safe',
            fileName: 'safe.bin',
            size: size,
            sha256: 'A' * 64,
          ),
        ],
      );
      expect(diffSha.received['file-safe'], 0);

      // Retry with different size -> must NOT resume stale bytes.
      final PrepareUploadResponse diffSize = await client.prepareUpload(
        self: self,
        files: <FileMetadata>[
          FileMetadata(
            id: 'file-safe',
            fileName: 'safe.bin',
            size: size + 1024,
            sha256: sha,
          ),
        ],
      );
      expect(diffSize.received['file-safe'], 0);
    });

    test('/put?offset= mismatch returns 409 and fallback to offset=0 succeeds',
        () async {
      const int size = 512 * 1024;
      final File source = await writePatternFile('mismatch.bin', size, seed: 5);
      final String sha = await sha256FileHex(source);
      final FileMetadata meta = FileMetadata(
        id: 'file-mismatch',
        fileName: 'mismatch.bin',
        size: size,
        sha256: sha,
      );

      final PrepareUploadResponse prepared =
          await client.prepareUpload(self: self, files: <FileMetadata>[meta]);

      // Request offset > 0 when server has no partial -> 409 offset_mismatch.
      PeerHttpException? mismatchError;
      try {
        await client.upload(
          sessionId: prepared.sessionId,
          fileId: 'file-mismatch',
          token: prepared.files['file-mismatch']!,
          file: source,
          offset: 128 * 1024,
        );
      } on PeerHttpException catch (error) {
        mismatchError = error;
      }
      expect(mismatchError, isNotNull);
      expect(mismatchError!.statusCode, HttpStatus.conflict);
      expect(mismatchError.body, contains('offset_mismatch'));

      // Transparent fallback to offset=0 in the same session succeeds.
      final int sent = await client.upload(
        sessionId: prepared.sessionId,
        fileId: 'file-mismatch',
        token: prepared.files['file-mismatch']!,
        file: source,
        offset: 0,
      );
      expect(sent, size);
      expect(finished, hasLength(1));
      expect(finished.single.sha256, sha);
    });

    test('resumed upload with corrupted remaining bytes returns 400 and deletes '
        '.part and .meta.json', () async {
      const int size = 512 * 1024;
      final Uint8List original = makePatternBytes(size, seed: 55);
      final String originalSha = sha256HexOfBytes(original);
      final FileMetadata meta = FileMetadata(
        id: 'corrupt-resume',
        fileName: 'corrupt.bin',
        size: size,
        sha256: originalSha,
      );

      final PrepareUploadResponse first =
          await client.prepareUpload(self: self, files: <FileMetadata>[meta]);
      await uploadHalfAndDrop(
        port: server.actualPort,
        sessionId: first.sessionId,
        fileId: 'corrupt-resume',
        token: first.files['corrupt-resume']!,
        bytesToSend: original.sublist(0, 256 * 1024),
        declaredTotalSize: size,
      );
      await waitUntil(() => endedSessions.isNotEmpty);

      final PrepareUploadResponse retry =
          await client.prepareUpload(self: self, files: <FileMetadata>[meta]);
      final int offset = retry.received['corrupt-resume'] ?? 0;
      expect(offset, greaterThan(0));

      // Flip a byte in the remaining tail so full-file SHA-256 verification fails.
      final Uint8List tampered = Uint8List.fromList(original);
      tampered[size - 1] ^= 0xff;
      final File tamperedFile = File(joinPath(srcDir, 'tampered.bin'));
      await tamperedFile.writeAsBytes(tampered);

      await expectLater(
        client.upload(
          sessionId: retry.sessionId,
          fileId: 'corrupt-resume',
          token: retry.files['corrupt-resume']!,
          file: tamperedFile,
          offset: offset,
        ),
        throwsA(isA<PeerHttpException>()
            .having((e) => e.statusCode, 'statusCode', HttpStatus.badRequest)),
      );

      final Directory partialsDir =
          Directory(pathlib.join(saveDir.path, '.overhop_partials'));
      final String key = sha256HexOfString(
              '${normalizeFingerprint(self.fingerprint)}|corrupt-resume')
          .substring(0, 32);
      expect(await File(pathlib.join(partialsDir.path, '$key.part')).exists(),
          isFalse);
      expect(
          await File(pathlib.join(partialsDir.path, '$key.meta.json')).exists(),
          isFalse);
      expect(finished, isEmpty);
    });

    test('small files below minResumeBytes never create .overhop_partials',
        () async {
      final File small = await writePatternFile('tiny.bin', 16 * 1024);
      final String sha = await sha256FileHex(small);
      final FileMetadata meta = FileMetadata(
        id: 'tiny-1',
        fileName: 'tiny.bin',
        size: 16 * 1024,
        sha256: sha,
      );

      final PrepareUploadResponse prepared =
          await client.prepareUpload(self: self, files: <FileMetadata>[meta]);
      await client.upload(
        sessionId: prepared.sessionId,
        fileId: 'tiny-1',
        token: prepared.files['tiny-1']!,
        file: small,
      );

      final Directory partialsDir =
          Directory(pathlib.join(saveDir.path, '.overhop_partials'));
      expect(await partialsDir.exists(), isFalse);
      expect(finished, hasLength(1));
    });
  });

  group('partial cleanup & eviction', () {
    test('expired partials (> TTL) are purged on prepare and on start()',
        () async {
      final Directory customSave =
          await Directory.systemTemp.createTemp('overhop_ttl_save_');
      final Directory customPartials =
          await Directory.systemTemp.createTemp('overhop_ttl_parts_');
      DateTime clock = DateTime.utc(2026, 6, 1, 10, 0, 0);

      final List<(String, bool)> ttlEnded = <(String, bool)>[];
      final PeerServer ttlServer = await startServer(
        saveDirectory: customSave,
        partialDirectory: customPartials,
        partialTtl: const Duration(minutes: 5),
        clock: () => clock,
        onEnded: (String id, {required bool completed}) =>
            ttlEnded.add((id, completed)),
      );
      final PeerClient ttlClient = PeerClient(
        host: '127.0.0.1',
        port: ttlServer.actualPort,
        expectedFingerprint: ttlServer.fingerprint,
      );
      addTearDown(() async {
        ttlClient.close();
        await ttlServer.stop();
        for (final Directory d in <Directory>[customSave, customPartials]) {
          if (await d.exists()) {
            await d.delete(recursive: true);
          }
        }
      });

      const int size = 512 * 1024;
      final Uint8List data = makePatternBytes(size, seed: 11);
      final FileMetadata meta = FileMetadata(
        id: 'ttl-file',
        fileName: 'ttl.bin',
        size: size,
        sha256: sha256HexOfBytes(data),
      );

      final PrepareUploadResponse p1 =
          await ttlClient.prepareUpload(self: self, files: <FileMetadata>[meta]);
      await uploadHalfAndDrop(
        port: ttlServer.actualPort,
        sessionId: p1.sessionId,
        fileId: 'ttl-file',
        token: p1.files['ttl-file']!,
        bytesToSend: data.sublist(0, 256 * 1024),
        declaredTotalSize: size,
      );
      await waitUntil(() async =>
          ttlEnded.isNotEmpty && (await customPartials.list().toList()).isNotEmpty);

      // Advance clock past TTL -> prepare purges expired partial and reports 0.
      clock = clock.add(const Duration(minutes: 6));
      final PrepareUploadResponse p2 =
          await ttlClient.prepareUpload(self: self, files: <FileMetadata>[meta]);
      expect(p2.received['ttl-file'], 0);
      expect(await customPartials.list().toList(), isEmpty);

      // Also verify purge on start(): plant a stale partial before booting a
      // fresh server instance.
      final File stalePart = File(pathlib.join(customPartials.path, 'stale.part'));
      final File staleMeta =
          File(pathlib.join(customPartials.path, 'stale.meta.json'));
      await stalePart.writeAsBytes(Uint8List(4096));
      await staleMeta.writeAsString(jsonEncode(<String, dynamic>{
        'senderFp': normalizeFingerprint(self.fingerprint),
        'fileId': 'stale',
        'size': 8192,
        'sha256': '',
        'updatedAt':
            clock.subtract(const Duration(minutes: 10)).toIso8601String(),
      }));
      final PeerServer bootServer = await startServer(
        saveDirectory: customSave,
        partialDirectory: customPartials,
        partialTtl: const Duration(minutes: 5),
        clock: () => clock,
      );
      addTearDown(bootServer.stop);
      expect(await stalePart.exists(), isFalse);
      expect(await staleMeta.exists(), isFalse);
    });

    test('over-cap partials evict oldest partials first', () async {
      final Directory capSave =
          await Directory.systemTemp.createTemp('overhop_cap_save_');
      final Directory capParts =
          await Directory.systemTemp.createTemp('overhop_cap_parts_');
      DateTime clock = DateTime.utc(2026, 6, 1, 10, 0, 0);

      // Cap at 400 KiB: two 256 KiB partials (512 KiB) exceed the cap, so the
      // oldest one must be evicted when the second partial is preserved.
      final PeerServer capServer = await startServer(
        saveDirectory: capSave,
        partialDirectory: capParts,
        maxPartialCacheBytes: 400 * 1024,
        clock: () => clock,
      );
      final PeerClient capClient = PeerClient(
        host: '127.0.0.1',
        port: capServer.actualPort,
        expectedFingerprint: capServer.fingerprint,
      );
      addTearDown(() async {
        capClient.close();
        await capServer.stop();
        for (final Directory d in <Directory>[capSave, capParts]) {
          if (await d.exists()) {
            await d.delete(recursive: true);
          }
        }
      });

      const int size = 512 * 1024;
      final Uint8List data1 = makePatternBytes(size, seed: 1);
      final Uint8List data2 = makePatternBytes(size, seed: 2);
      final FileMetadata meta1 = FileMetadata(
        id: 'cap-1',
        fileName: 'cap1.bin',
        size: size,
        sha256: sha256HexOfBytes(data1),
      );
      final FileMetadata meta2 = FileMetadata(
        id: 'cap-2',
        fileName: 'cap2.bin',
        size: size,
        sha256: sha256HexOfBytes(data2),
      );

      final PrepareUploadResponse p1 =
          await capClient.prepareUpload(self: self, files: <FileMetadata>[meta1]);
      await uploadHalfAndDrop(
        port: capServer.actualPort,
        sessionId: p1.sessionId,
        fileId: 'cap-1',
        token: p1.files['cap-1']!,
        bytesToSend: data1.sublist(0, 256 * 1024),
        declaredTotalSize: size,
      );
      final String key1 =
          sha256HexOfString('${normalizeFingerprint(self.fingerprint)}|cap-1')
              .substring(0, 32);
      final File part1 = File(pathlib.join(capParts.path, '$key1.part'));
      await waitUntil(() => part1.exists());

      // Advance clock so partial #2 is strictly newer than partial #1.
      clock = clock.add(const Duration(seconds: 30));
      final PrepareUploadResponse p2 =
          await capClient.prepareUpload(self: self, files: <FileMetadata>[meta2]);
      await uploadHalfAndDrop(
        port: capServer.actualPort,
        sessionId: p2.sessionId,
        fileId: 'cap-2',
        token: p2.files['cap-2']!,
        bytesToSend: data2.sublist(0, 256 * 1024),
        declaredTotalSize: size,
      );
      final String key2 =
          sha256HexOfString('${normalizeFingerprint(self.fingerprint)}|cap-2')
              .substring(0, 32);
      final File part2 = File(pathlib.join(capParts.path, '$key2.part'));
      await waitUntil(() async => await part2.exists() && !await part1.exists());

      expect(await part1.exists(), isFalse);
      expect(await part2.exists(), isTrue);
    });

    test('POST /cancel immediately deletes preserved .part and .meta.json',
        () async {
      const int size = 512 * 1024;
      final Uint8List data = makePatternBytes(size, seed: 33);
      final FileMetadata meta = FileMetadata(
        id: 'cancel-me',
        fileName: 'cancel.bin',
        size: size,
        sha256: sha256HexOfBytes(data),
      );

      final PrepareUploadResponse p1 =
          await client.prepareUpload(self: self, files: <FileMetadata>[meta]);
      await uploadHalfAndDrop(
        port: server.actualPort,
        sessionId: p1.sessionId,
        fileId: 'cancel-me',
        token: p1.files['cancel-me']!,
        bytesToSend: data.sublist(0, 256 * 1024),
        declaredTotalSize: size,
      );

      final Directory partialsDir =
          Directory(pathlib.join(saveDir.path, '.overhop_partials'));
      final String key = sha256HexOfString(
              '${normalizeFingerprint(self.fingerprint)}|cancel-me')
          .substring(0, 32);
      final File partFile = File(pathlib.join(partialsDir.path, '$key.part'));
      final File metaFile =
          File(pathlib.join(partialsDir.path, '$key.meta.json'));
      await waitUntil(() async =>
          endedSessions.isNotEmpty &&
          await partFile.exists() &&
          await metaFile.exists());

      await client.cancel(sessionId: p1.sessionId);

      expect(await partFile.exists(), isFalse);
      expect(await metaFile.exists(), isFalse);
    });
  });

  group('receiver-side mid-transfer cancel', () {
    test(
        'PeerServer.cancelSession aborts in-flight upload promptly, deletes '
        '.part, notifies ended(completed: false), and returns 409', () async {
      expect(server.cancelSession('does-not-exist'), isFalse);

      const int size = 4 * 1024 * 1024; // 4 MiB
      final FileMetadata meta = const FileMetadata(
        id: 'abort-mid',
        fileName: 'big.bin',
        size: size,
      );
      final PrepareUploadResponse prepared =
          await client.prepareUpload(self: self, files: <FileMetadata>[meta]);
      final String sessionId = prepared.sessionId;
      final String token = prepared.files['abort-mid']!;

      // Open a raw TLS socket that sends HTTP headers + 128 KiB of a 4 MiB body
      // and pauses mid-stream so we can deterministically trigger
      // `server.cancelSession(sessionId)` and verify the server flushes 409
      // immediately without waiting for the remaining 3.875 MiB.
      final SecureSocket socket = await SecureSocket.connect(
        '127.0.0.1',
        server.actualPort,
        onBadCertificate: (_) => true,
      );
      addTearDown(socket.destroy);

      final Completer<String> rawResponse = Completer<String>();
      final StringBuffer buffer = StringBuffer();
      socket.listen(
        (Uint8List data) {
          buffer.write(utf8.decode(data, allowMalformed: true));
          final String current = buffer.toString();
          if (current.contains('canceled_by_receiver') &&
              !rawResponse.isCompleted) {
            rawResponse.complete(current);
          }
        },
        onDone: () {
          if (!rawResponse.isCompleted) {
            rawResponse.complete(buffer.toString());
          }
        },
      );

      final String pathAndQuery = Uri(
        path: kPathPut,
        queryParameters: <String, String>{
          'session': sessionId,
          'file': 'abort-mid',
          'token': token,
        },
      ).toString();
      socket.write(
        'POST $pathAndQuery HTTP/1.1\r\n'
        'Host: 127.0.0.1:${server.actualPort}\r\n'
        'Content-Type: application/octet-stream\r\n'
        'Content-Length: $size\r\n'
        '\r\n',
      );
      socket.add(Uint8List(128 * 1024));
      await socket.flush();

      // Wait until the server has started receiving and created the `.part`.
      final Directory partialsDir =
          Directory(pathlib.join(saveDir.path, '.overhop_partials'));
      final String key = sha256HexOfString(
              '${normalizeFingerprint(self.fingerprint)}|abort-mid')
          .substring(0, 32);
      final File partFile = File(pathlib.join(partialsDir.path, '$key.part'));
      final File metaFile =
          File(pathlib.join(partialsDir.path, '$key.meta.json'));
      await waitUntil(() async =>
          progressUpdates.isNotEmpty && await partFile.exists());

      final Stopwatch cancelWatch = Stopwatch()..start();
      expect(server.cancelSession(sessionId), isTrue);
      // Calling a second time returns false (already removed).
      expect(server.cancelSession(sessionId), isFalse);

      final String wireResponse =
          await rawResponse.future.timeout(const Duration(seconds: 3));
      cancelWatch.stop();

      expect(cancelWatch.elapsed, lessThan(const Duration(seconds: 2)));
      expect(wireResponse, startsWith('HTTP/1.1 409'));
      final int headerEnd = wireResponse.indexOf('\r\n\r\n');
      expect(headerEnd, greaterThan(0));
      final Map<String, dynamic> decoded = jsonDecode(
        wireResponse.substring(headerEnd + 4),
      ) as Map<String, dynamic>;
      expect(decoded['t'], kFrameError);
      expect(decoded['code'], 'canceled_by_receiver');

      expect(await partFile.exists(), isFalse);
      expect(await metaFile.exists(), isFalse);
      expect(finished, isEmpty);
      expect(endedSessions, <(String, bool)>[(sessionId, false)]);
    });

    test(
        'PeerClient.upload surfaces PeerHttpException(409, canceled_by_receiver) '
        'when receiver cancels mid-transfer', () async {
      // Create a 12 MiB file and trigger receiver cancel as soon as receiving
      // progress arrives.
      const int size = 12 * 1024 * 1024;
      final File source = await writePatternFile('cancel_client.bin', size);
      final String sha = await sha256FileHex(source);

      var canceledOnce = false;
      final Directory cancelSave =
          await Directory.systemTemp.createTemp('overhop_rcancel_save_');
      final List<(String, bool)> cancelEnded = <(String, bool)>[];
      late PeerServer cancelServer;
      cancelServer = await startServer(
        saveDirectory: cancelSave,
        onProgress: (InboundTransferUpdate u) {
          if (!canceledOnce && u.fileBytesReceived > 0) {
            canceledOnce = true;
            cancelServer.cancelSession(u.sessionId);
          }
        },
        onEnded: (String id, {required bool completed}) =>
            cancelEnded.add((id, completed)),
      );
      final PeerClient cancelClient = PeerClient(
        host: '127.0.0.1',
        port: cancelServer.actualPort,
        expectedFingerprint: cancelServer.fingerprint,
      );
      addTearDown(() async {
        cancelClient.close();
        await cancelServer.stop();
        if (await cancelSave.exists()) {
          await cancelSave.delete(recursive: true);
        }
      });

      final PrepareUploadResponse prepared = await cancelClient.prepareUpload(
        self: self,
        files: <FileMetadata>[
          FileMetadata(
            id: 'client-cancel-1',
            fileName: 'cancel_client.bin',
            size: size,
            sha256: sha,
          ),
        ],
      );

      PeerHttpException? caught;
      try {
        await cancelClient.upload(
          sessionId: prepared.sessionId,
          fileId: 'client-cancel-1',
          token: prepared.files['client-cancel-1']!,
          file: source,
        );
      } on PeerHttpException catch (error) {
        caught = error;
      }

      expect(caught, isNotNull);
      expect(caught!.statusCode, HttpStatus.conflict);
      expect(caught.body, contains('canceled_by_receiver'));
      expect(cancelEnded, <(String, bool)>[(prepared.sessionId, false)]);

      final Directory partialsDir =
          Directory(pathlib.join(cancelSave.path, '.overhop_partials'));
      if (await partialsDir.exists()) {
        expect(await partialsDir.list().toList(), isEmpty);
      }
    });
  });

  group('concurrent uploads & monotonic session progress', () {
    test(
        '1 PeerClient uploads 6 files concurrently (3 workers) over 1 session '
        'with verified SHA-256 and strictly monotonic sessionBytesReceived',
        () async {
      // 6 files (all >= 256 KiB so they exercise resumable staging + rename
      // concurrency, including two files sharing the same filename to verify
      // target path reservation prevents silent overwrites).
      final List<({String id, String name, int size, File file, String sha})>
          items = <({String id, String name, int size, File file, String sha})>[];
      const List<(String name, int size)> specs = <(String, int)>[
        ('batch_0.bin', 512 * 1024),
        ('batch_1.bin', 768 * 1024),
        ('dup.bin', 640 * 1024),
        ('dup.bin', 600 * 1024),
        ('batch_4.bin', 1024 * 1024),
        ('batch_5.bin', 384 * 1024),
      ];

      var totalExpectedBytes = 0;
      for (int i = 0; i < specs.length; i++) {
        final (String name, int size) = specs[i];
        final File file =
            await writePatternFile('src_$i.bin', size, seed: 10 + i * 7);
        final String sha = await sha256FileHex(file);
        items.add((id: 'cf-$i', name: name, size: size, file: file, sha: sha));
        totalExpectedBytes += size;
      }

      final PrepareUploadResponse prepared = await client.prepareUpload(
        self: self,
        files: items
            .map((item) => FileMetadata(
                  id: item.id,
                  fileName: item.name,
                  size: item.size,
                  sha256: item.sha,
                ))
            .toList(),
      );

      // Run 3 concurrent worker tasks sharing the single Keep-Alive PeerClient.
      var nextIndex = 0;
      Future<void> worker() async {
        while (true) {
          final int index = nextIndex;
          if (index >= items.length) {
            return;
          }
          nextIndex++;
          final item = items[index];
          final int sent = await client.upload(
            sessionId: prepared.sessionId,
            fileId: item.id,
            token: prepared.files[item.id]!,
            file: item.file,
          );
          expect(sent, item.size);
        }
      }

      await Future.wait(<Future<void>>[worker(), worker(), worker()]);

      // All 6 files arrived with verified SHA-256 and distinct saved paths.
      expect(finished, hasLength(6));
      expect(
        finished.map((ReceivedFile f) => f.savedPath).toSet(),
        hasLength(6),
        reason: 'duplicate filenames must be resolved without overwriting',
      );
      for (final item in items) {
        final ReceivedFile record =
            finished.firstWhere((ReceivedFile r) => r.fileId == item.id);
        expect(record.size, item.size);
        expect(record.sha256, item.sha);
        expect(record.sha256Matched, isTrue);
        expect(
          await File(record.savedPath).readAsBytes(),
          await item.file.readAsBytes(),
        );
      }

      // Session ended cleanly once.
      expect(endedSessions, <(String, bool)>[(prepared.sessionId, true)]);

      // Every emitted InboundTransferUpdate has strictly monotonic
      // `sessionBytesReceived` (never jumps backwards despite 3 parallel files).
      expect(progressUpdates, isNotEmpty);
      var highWater = 0;
      for (final InboundTransferUpdate update in progressUpdates) {
        expect(
          update.sessionBytesReceived,
          greaterThanOrEqualTo(highWater),
          reason:
              'sessionBytesReceived jumped backwards: ${update.sessionBytesReceived} < $highWater '
              '(fileId=${update.fileId}, phase=${update.phase})',
        );
        expect(update.sessionBytesReceived, lessThanOrEqualTo(totalExpectedBytes));
        highWater = update.sessionBytesReceived;
      }
      expect(highWater, totalExpectedBytes);

      // All partials cleaned up after completion.
      final Directory partialsDir =
          Directory(pathlib.join(saveDir.path, '.overhop_partials'));
      if (await partialsDir.exists()) {
        expect(await partialsDir.list().toList(), isEmpty);
      }
    });
  });

  group('optional batch-finish signal', () {
    test(
        'PeerClient.finishSession closes a partial session, firing '
        'onInboundSessionEnded(completed: true) and onBatchFinished', () async {
      final List<(String, int, int)> batchFinishedEvents = <(String, int, int)>[];
      final PeerServer customServer = await startServer(
        onBatchFinished: (
          String sid, {
          required int completedFiles,
          required int declaredFiles,
        }) {
          batchFinishedEvents.add((sid, completedFiles, declaredFiles));
        },
      );
      final PeerClient customClient = PeerClient(
        host: '127.0.0.1',
        port: customServer.actualPort,
        expectedFingerprint: customServer.fingerprint,
      );
      addTearDown(() async {
        customClient.close();
        await customServer.stop();
      });

      final File f1 = await writePatternFile('part1.bin', 64 * 1024, seed: 3);
      final String sha1 = await sha256FileHex(f1);
      final PrepareUploadResponse prepared = await customClient.prepareUpload(
        self: self,
        files: <FileMetadata>[
          FileMetadata(
            id: 'bf-1',
            fileName: 'part1.bin',
            size: 64 * 1024,
            sha256: sha1,
          ),
          const FileMetadata(
            id: 'bf-2',
            fileName: 'skipped.bin',
            size: 64 * 1024,
          ),
        ],
      );

      // Upload only the first file (second file skipped/failed on sender).
      await customClient.upload(
        sessionId: prepared.sessionId,
        fileId: 'bf-1',
        token: prepared.files['bf-1']!,
        file: f1,
      );

      // Session is still open because only 1 of 2 files arrived.
      expect(customServer.openSessionCount, 1);
      expect(endedSessions, isEmpty);
      expect(batchFinishedEvents, isEmpty);

      // Sending POST /finish clears the partial session immediately.
      await customClient.finishSession(sessionId: prepared.sessionId);

      expect(customServer.openSessionCount, 0);
      expect(endedSessions, <(String, bool)>[(prepared.sessionId, true)]);
      expect(
        batchFinishedEvents,
        <(String, int, int)>[(prepared.sessionId, 1, 2)],
      );

      // Calling finishSession again is idempotent (200 OK, no duplicate callbacks).
      await customClient.finishSession(sessionId: prepared.sessionId);
      expect(endedSessions, hasLength(1));
      expect(batchFinishedEvents, hasLength(1));
    });

    test(
        'PeerClient.finishSession completes silently against an older peer '
        'returning 404 or 405', () async {
      for (final int status in <int>[
        HttpStatus.notFound,
        HttpStatus.methodNotAllowed,
      ]) {
        final HttpServer legacy = await HttpServer.bindSecure(
          InternetAddress.loopbackIPv4,
          0,
          serverCert.toSecurityContext(),
        );
        legacy.listen((HttpRequest req) async {
          await req.drain<void>();
          req.response.statusCode = status;
          req.response.write('unsupported');
          await req.response.close();
        });
        final PeerClient legacyClient = PeerClient(
          host: '127.0.0.1',
          port: legacy.port,
          expectedFingerprint: serverCert.fingerprint,
        );
        try {
          await expectLater(
            legacyClient.finishSession(sessionId: 'legacy-session'),
            completes,
          );
        } finally {
          legacyClient.close();
          await legacy.close(force: true);
        }
      }
    });
  });
}
