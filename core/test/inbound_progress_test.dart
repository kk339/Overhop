import 'dart:async';
import 'dart:io';

import 'package:lanlink_core/lanlink_core.dart';
import 'package:test/test.dart';

void main() {
  String p(Directory dir, String name) =>
      '${dir.path}${Platform.pathSeparator}$name';

  late Directory root;
  late DeviceCertificate serverCert;
  late DeviceCertificate clientCert;
  late DeviceInfo self;

  late Directory saveDir;
  late Directory srcDir;
  late PeerServer server;
  late PeerClient client;
  late List<InboundTransferUpdate> updates;
  late List<ReceivedFile> finished;
  late List<(String, bool)> ended;
  late List<String> timeline;

  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('lanlink_inbound_prog_');
    serverCert = await DeviceCertificate.loadOrCreate(
      directory: Directory(p(root, 'server-cert')),
    );
    clientCert = await DeviceCertificate.loadOrCreate(
      directory: Directory(p(root, 'client-cert')),
      commonName: 'sender',
    );
    self = DeviceInfo(
      alias: 'Sender-PC',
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
    updates = <InboundTransferUpdate>[];
    finished = <ReceivedFile>[];
    ended = <(String, bool)>[];
    timeline = <String>[];
    saveDir = await Directory.systemTemp.createTemp('lanlink_inbound_recv_');
    srcDir = await Directory.systemTemp.createTemp('lanlink_inbound_src_');
    server = PeerServer(
      alias: 'Receiver-Phone',
      certificates: serverCert,
      saveDirectory: saveDir,
      acceptUploads: true,
      port: 0,
      onInboundProgress: (InboundTransferUpdate update) {
        updates.add(update);
        timeline.add('progress:${update.phase.name}:${update.fileId}');
      },
      onUploadFinished: (ReceivedFile file) {
        finished.add(file);
        timeline.add('finished:${file.fileId}');
      },
      onInboundSessionEnded: (String sessionId, {required bool completed}) {
        ended.add((sessionId, completed));
        timeline.add('ended:$completed');
      },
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
      for (final dir in <Directory>[saveDir, srcDir]) {
        if (await dir.exists()) {
          await dir.delete(recursive: true);
        }
      }
    });
  });

  Future<File> writeBytes(String name, int length, {int fill = 42}) async {
    final file = File(p(srcDir, name));
    final sink = file.openWrite();
    final chunk = List<int>.filled(64 * 1024, fill);
    var remaining = length;
    while (remaining > 0) {
      final take = remaining < chunk.length ? remaining : chunk.length;
      sink.add(take == chunk.length ? chunk : chunk.sublist(0, take));
      remaining -= take;
    }
    await sink.close();
    return file;
  }

  test(
      'single-file upload emits receiving -> verifying -> onUploadFinished -> '
      'onInboundSessionEnded(completed: true)', () async {
    const int size = 2 * 1024 * 1024;
    final source = await writeBytes('sample.bin', size);
    final sha = await sha256FileHex(source);

    final prepared = await client.prepareUpload(
      self: self,
      files: <FileMetadata>[
        FileMetadata(
          id: 'f1',
          fileName: 'sample.bin',
          size: size,
          fileType: 'application/octet-stream',
          sha256: sha,
        ),
      ],
    );

    await client.upload(
      sessionId: prepared.sessionId,
      fileId: 'f1',
      token: prepared.files['f1']!,
      file: source,
    );

    expect(updates, isNotEmpty);
    expect(updates.first.phase, InboundTransferPhase.receiving);
    expect(updates.first.fileBytesReceived, 0);
    expect(updates.first.sessionId, prepared.sessionId);
    expect(updates.first.sender.alias, 'Sender-PC');
    expect(updates.first.fileName, 'sample.bin');
    expect(updates.first.mimeType, 'application/octet-stream');
    expect(updates.first.totalFiles, 1);
    expect(updates.first.totalBytes, size);

    expect(updates.last.phase, InboundTransferPhase.verifying);
    expect(updates.last.fileBytesReceived, size);
    expect(updates.last.sessionBytesReceived, size);
    expect(updates.last.bytesPerSecond, greaterThanOrEqualTo(0));

    expect(finished, hasLength(1));
    expect(ended, <(String, bool)>[(prepared.sessionId, true)]);

    final int idxReceiving = timeline.indexOf('progress:receiving:f1');
    final int idxVerifying = timeline.indexOf('progress:verifying:f1');
    final int idxFinished = timeline.indexOf('finished:f1');
    final int idxEnded = timeline.indexOf('ended:true');
    expect(idxReceiving, greaterThanOrEqualTo(0));
    expect(idxVerifying, greaterThan(idxReceiving));
    expect(idxFinished, greaterThan(idxVerifying));
    expect(idxEnded, greaterThan(idxFinished));
  });

  test('multi-file upload tracks cumulative completedFiles and completedBytes',
      () async {
    const int sizeA = 256 * 1024;
    const int sizeB = 512 * 1024;
    final fileA = await writeBytes('alpha.txt', sizeA, fill: 65);
    final fileB = await writeBytes('beta.mp4', sizeB, fill: 66);
    final shaA = await sha256FileHex(fileA);
    final shaB = await sha256FileHex(fileB);

    final prepared = await client.prepareUpload(
      self: self,
      folder: const FolderDescriptor(name: 'Assets', count: 2),
      files: <FileMetadata>[
        FileMetadata(
          id: 'f-a',
          fileName: 'alpha.txt',
          size: sizeA,
          fileType: 'text/plain',
          sha256: shaA,
          relativePath: 'alpha.txt',
        ),
        FileMetadata(
          id: 'f-b',
          fileName: 'beta.mp4',
          size: sizeB,
          fileType: 'video/mp4',
          sha256: shaB,
          relativePath: 'sub/beta.mp4',
        ),
      ],
    );

    await client.upload(
      sessionId: prepared.sessionId,
      fileId: 'f-a',
      token: prepared.files['f-a']!,
      file: fileA,
    );

    // Session must NOT end after the first of two files.
    expect(ended, isEmpty);
    expect(finished, hasLength(1));

    await client.upload(
      sessionId: prepared.sessionId,
      fileId: 'f-b',
      token: prepared.files['f-b']!,
      file: fileB,
    );

    expect(finished, hasLength(2));
    expect(ended, <(String, bool)>[(prepared.sessionId, true)]);

    final List<InboundTransferUpdate> secondFileUpdates =
        updates.where((InboundTransferUpdate u) => u.fileId == 'f-b').toList();
    expect(secondFileUpdates, isNotEmpty);
    expect(secondFileUpdates.first.completedFiles, 1);
    expect(secondFileUpdates.first.totalFiles, 2);
    expect(secondFileUpdates.first.completedBytes, sizeA);
    expect(secondFileUpdates.first.totalBytes, sizeA + sizeB);
    expect(secondFileUpdates.first.folder?.name, 'Assets');
    expect(secondFileUpdates.first.relativePath, 'sub/beta.mp4');

    expect(secondFileUpdates.last.phase, InboundTransferPhase.verifying);
    expect(secondFileUpdates.last.fileBytesReceived, sizeB);
    expect(secondFileUpdates.last.sessionBytesReceived, sizeA + sizeB);
  });

  test('cancel after partial multi-file session triggers ended(completed: false)',
      () async {
    const int sizeA = 64 * 1024;
    const int sizeB = 64 * 1024;
    final fileA = await writeBytes('one.bin', sizeA, fill: 1);
    final shaA = await sha256FileHex(fileA);

    final prepared = await client.prepareUpload(
      self: self,
      files: <FileMetadata>[
        FileMetadata(
          id: 'f1',
          fileName: 'one.bin',
          size: sizeA,
          sha256: shaA,
        ),
        const FileMetadata(
          id: 'f2',
          fileName: 'two.bin',
          size: sizeB,
        ),
      ],
    );

    await client.upload(
      sessionId: prepared.sessionId,
      fileId: 'f1',
      token: prepared.files['f1']!,
      file: fileA,
    );
    expect(ended, isEmpty);

    await client.cancel(sessionId: prepared.sessionId);
    expect(ended, <(String, bool)>[(prepared.sessionId, false)]);
  });

  test('abrupt socket close mid-upload triggers ended(completed: false)',
      () async {
    const int declaredSize = 1024 * 1024;
    final prepared = await client.prepareUpload(
      self: self,
      files: const <FileMetadata>[
        FileMetadata(
          id: 'f-abort',
          fileName: 'abort.bin',
          size: declaredSize,
        ),
      ],
    );
    final String token = prepared.files['f-abort']!;
    final Completer<void> endedSignal = Completer<void>();

    // Wait via polling/callback by wrapping a dedicated raw HTTPS request
    // that sends only 16 KiB of a 1 MiB body and forcefully destroys the socket.
    final HttpClient raw = HttpClient()
      ..badCertificateCallback = (_, __, ___) => true;
    addTearDown(() => raw.close(force: true));

    final Uri uri = Uri.https(
      '127.0.0.1:${server.actualPort}',
      kPathPut,
      <String, String>{
        'session': prepared.sessionId,
        'file': 'f-abort',
        'token': token,
      },
    );
    final HttpClientRequest req = await raw.postUrl(uri);
    req.contentLength = declaredSize;
    req.add(List<int>.filled(16 * 1024, 9));
    await req.flush();
    // Wait briefly so the server enters _streamUpload and emits initial progress.
    await Future<void>.delayed(const Duration(milliseconds: 50));
    raw.close(force: true);

    final Stopwatch watch = Stopwatch()..start();
    while (ended.isEmpty && watch.elapsed < const Duration(seconds: 3)) {
      await Future<void>.delayed(const Duration(milliseconds: 25));
    }
    if (!endedSignal.isCompleted) {
      endedSignal.complete();
    }

    expect(updates, isNotEmpty);
    expect(finished, isEmpty);
    expect(ended, <(String, bool)>[(prepared.sessionId, false)]);
  });
}
