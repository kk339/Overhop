/// HTTPS server implementing the Overhop endpoints:
/// `POST /hello`, `GET /info`, `POST /text`, `POST /prepare`, `POST /put`,
/// `GET /resume`, `POST /cancel` (design `docs/13`).
///
/// Receiving is **opt-in**: with [PeerServer.acceptUploads] left `false` both
/// `prepare` and `text` are answered `403`, so a device that is only discovering
/// peers never exposes a write path. See [PeerServer] for the size, session-cap
/// and hash-verification rules.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import '../identity/device_certificate.dart';
import '../protocol/constants.dart';
import '../protocol/device_info.dart';
import '../protocol/transfer.dart';
import '../security/file_name.dart';
import '../security/fingerprint.dart';
import '../security/hash_worker.dart';
import '../security/isolate_hasher.dart';
import '../security/relative_path.dart';
import 'inbound_progress.dart';
import 'upload_stats.dart';

/// Called for every `hello` request received from a peer.
///
/// [remoteAddress] is the caller's IP as observed on the socket, which the
/// registry uses to remember where the peer lives.
typedef PeerSeenCallback = void Function(DeviceInfo peer, String remoteAddress);

/// Called once a file has been fully received and verified.
typedef UploadFinishedCallback = void Function(ReceivedFile file);

/// Called when a sender sends `POST /finish` for an open upload session.
typedef BatchFinishedCallback = void Function(
  String sessionId, {
  required int completedFiles,
  required int declaredFiles,
});

/// Why this receiver refused an inbound request.
///
/// Feeds the receiver's **own** UI trace. A refusal happens before any database
/// write, so the store holds no record of it: the sender sees "对方拒绝了请求"
/// while we would otherwise stay silent.
enum UploadRejectReason {
  /// The receiver is not accepting uploads (the P0-7 default is off).
  acceptingDisabled,

  /// A declared file or text body exceeds the receiver's limit.
  tooLarge,

  /// The concurrent-session cap is reached.
  sessionCapReached,

  /// The request was malformed, or its body could not be parsed.
  badRequest,

  /// No open session for the given id, or a mismatched upload token.
  unauthorized,
}

/// Called when this receiver refuses an inbound request, so the local UI can
/// make the refusal visible.
///
/// [peer] is the sender resolved from the hello table by socket address, or
/// `null` when it cannot be identified. The sender's alias is deliberately
/// **not** read from the refused request body: parsing the body of a request we
/// are about to refuse would widen the untrusted-input surface of a refusal just
/// to display a name — not worth it.
typedef UploadRejectedCallback = void Function(
  DeviceInfo? peer,
  UploadRejectReason reason,
);

/// Called when this receiver has validated and accepted a native text frame
/// (docs/13 §7.3), so the host app can persist it.
///
/// [sender] is the frame's `peer`; [message] is the decoded frame, whose `id`
/// is the sender's nonce — the value the receiver stores as its `event_nonce`
/// for idempotent de-duplication.
typedef TextReceivedCallback = void Function(
  DeviceInfo sender,
  TextMessage message,
);

/// How many bytes of an upload stream pass between two "this peer is alive"
/// reports to [PeerServer.onPeerSeen].
///
/// The registry's only other liveness source is the peer's 5s UDP
/// announcement; a long, purely-TCP transfer would otherwise let a healthy peer
/// time out as offline after `PeerRegistry.offlineAfter` (30s) and flip the UI
/// to 离线 mid-transfer. 8 MiB keeps the refresh far below that even on a slow
/// link, while costing one cheap `touch` per 8 MiB.
const int _kPeerTouchEveryBytes = 8 * 1024 * 1024;

/// How often the receive loop emits a `recv rate:` line (0.2.17), in
/// microseconds.
///
/// 1 Hz is the same cadence as the sender's `upload rate:` line, so the two logs
/// of a single transfer can be laid side by side: 1 s of phone log against 1 s of
/// PC log. Anything slower would miss the *shape* of a decaying curve, which is
/// the whole point of logging a rate rather than only a total.
const int _kRecvRateLogEveryMicros = 1000 * 1000;

/// How often [_streamUpload] emits live [InboundTransferUpdate] progress ticks,
/// in microseconds (~150 ms so overhead is negligible on 100+ MiB/s LAN links).
const int _kInboundProgressEveryMicros = 150 * 1000;


/// How long an idle upload session is kept before a later `prepare` reclaims it
/// (0.2.41).
///
/// **Why a sweep at all.** `_sessions` used to only ever grow — `/cancel` was
/// the single deletion point — while `maxSessions` (64) refused everything past
/// it with `503`. `/prepare` needs no pairing and no prior `hello`, so *any* host
/// on the LAN could send 64 one-file prepares, upload nothing, and leave every
/// legitimate sender refused until the receiver was restarted.
///
/// **Why 120 s and not 60.** A folder send is one session held for the whole
/// batch, and a person on the other end may take a moment between files
/// ("received it, now send the next"). 120 s is roomy enough for that, and short
/// enough that 64 abandoned prepares stop mattering within two minutes.
///
/// The sweep also requires `activeUploads == 0`, so this is the *idle* timeout:
/// a single large upload can legitimately run for minutes with no new request
/// starting, and killing its session mid-stream would break the batch.
const Duration kSessionIdleTimeout = Duration(seconds: 120);

/// Minimum interval between opportunistic expired-partial sweeps during
/// `/prepare` (clamped down to [PeerServer.partialTtl] when shorter).
const Duration _kPartialCleanupInterval = Duration(minutes: 10);

/// Default minimum declared file size that uses resumable `.part` staging.
const int kDefaultMinResumeBytes = 256 * 1024;

/// Default TTL for preserved partial uploads before automatic eviction.
const Duration kDefaultPartialTtl = Duration(hours: 24);

/// Default upper bound on total disk space used by preserved `.part` files
/// (64 GiB).
const int kDefaultMaxPartialCacheBytes = 64 * 1024 * 1024 * 1024;

/// A minimal but faithful Overhop HTTPS server for discovery and transfer.
class PeerServer {
  PeerServer({
    required this.alias,
    required this.certificates,
    this.saveDirectory,
    this.partialDirectory,
    this.minResumeBytes = kDefaultMinResumeBytes,
    this.partialTtl = kDefaultPartialTtl,
    this.maxPartialCacheBytes = kDefaultMaxPartialCacheBytes,
    this.acceptUploads = false,
    this.maxUploadBytes = kDefaultMaxUploadBytes,
    this.maxSessions = kDefaultMaxSessions,
    this.deviceType = DeviceType.desktop,
    this.deviceModel,
    this.port = kDefaultPort,
    this.onPeerSeen,
    this.onUploadFinished,
    this.onUploadRejected,
    this.onTextReceived,
    this.onInboundProgress,
    this.onInboundSessionEnded,
    this.onBatchFinished,
    this.onLog,
    this.hashWorkerSpawner,
    this.beforeResolveTarget,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  /// The clock every session-timeout decision reads (0.2.41).
  ///
  /// Injectable for the same reason as `EventLoopWatchdog`'s: the idle sweep is
  /// a *time* rule, and a test that has to wait two real minutes for it will not
  /// be run. Production passes nothing and gets [DateTime.now].
  final DateTime Function() _now;

  /// Name shown to peers (mutable so live renames do not drop active uploads).
  String alias;

  /// Certificate + private key; also the source of the fingerprint.
  final DeviceCertificate certificates;

  /// Directory received files are written to. Required only when
  /// [acceptUploads] is `true`; when it is `null` an upload is answered `500`.
  /// Mutable so changing the save path takes effect for new uploads without
  /// killing in-flight transfers.
  Directory? saveDirectory;

  /// Optional directory for `.part` and `.meta.json` resumable staging files.
  ///
  /// When `null`, lazily defaults to `<saveDirectory>/.overhop_partials` only
  /// when staging a resumable file (never created for small files).
  Directory? partialDirectory;

  /// Minimum declared file size (bytes) eligible for resumable `.part` staging.
  ///
  /// Files smaller than this threshold stream directly to their target file
  /// without staging or rename overhead.
  final int minResumeBytes;

  /// Maximum age of preserved partial files before automatic cleanup.
  final Duration partialTtl;

  /// Maximum cumulative bytes retained across preserved `.part` files.
  ///
  /// When exceeded, oldest inactive partials are evicted first.
  final int maxPartialCacheBytes;

  /// Whether this device accepts incoming files and text.
  ///
  /// Defaults to `false` (deliberately stricter than the spike, which accepted
  /// unconditionally) so merely running discovery never opens a write path. When
  /// `false`, `prepare` and `text` are answered `403 Forbidden`. Mutable so
  /// toggling receive mode never kills an active upload.
  bool acceptUploads;

  /// Maximum accepted file size in bytes; a larger declared file is answered
  /// `413 Payload Too Large`. Defaults to 1 TiB.
  final int maxUploadBytes;

  /// Maximum number of concurrent upload sessions; once reached, a new
  /// `prepare` is answered `503 Service Unavailable`. Bounds memory use.
  final int maxSessions;

  /// Device classification announced to peers.
  final DeviceType deviceType;

  /// Optional model string announced to peers.
  final String? deviceModel;

  /// Requested TCP port (`0` lets the OS pick one).
  final int port;

  /// Invoked whenever a peer completes the `hello` handshake with this server.
  final PeerSeenCallback? onPeerSeen;

  /// Invoked once an upload completes and its hash has been verified.
  final UploadFinishedCallback? onUploadFinished;

  /// Invoked whenever this receiver refuses an inbound request, so the local UI
  /// can surface a trace (the sender otherwise fails silently on our side).
  ///
  /// Same form as [onPeerSeen] / [onUploadFinished] / [onLog]: this layer speaks
  /// callbacks; the app layer turns it into a stream.
  final UploadRejectedCallback? onUploadRejected;

  /// Invoked once a native text frame has been validated and accepted, so the
  /// host app can write the `messages` row (docs/13 §7.3).
  ///
  /// Same form as [onUploadFinished] / [onUploadRejected]: this layer speaks
  /// callbacks; the app layer turns it into a stream.
  final TextReceivedCallback? onTextReceived;

  /// Invoked periodically while an inbound upload is streaming or verifying.
  final InboundProgressCallback? onInboundProgress;

  /// Invoked once a session that emitted inbound progress completes or aborts.
  final InboundSessionEndedCallback? onInboundSessionEnded;

  /// Invoked when a sender closes an open session via `POST /finish`.
  final BatchFinishedCallback? onBatchFinished;

  /// Optional diagnostic sink. When `null` the server stays silent.
  final void Function(String message)? onLog;

  /// Test/benchmark seam for the receive path's hashing worker (0.2.16).
  ///
  /// `null` — the default and the only value production passes — spawns the real
  /// `overhop-hash-worker` isolate. Injecting a factory that throws forces
  /// [IsolateHasher]'s inline fallback, which is how the test suite and the
  /// `E:\tmp\perf` harness A/B "hash on a worker" against "hash on the receiving
  /// isolate" through the *real* server, with no production toggle to forget.
  final HashWorkerSpawner? hashWorkerSpawner;

  /// Test seam (CR-2 ④): awaited for an authorised `/put` **after** the session
  /// has been marked busy and **before** its landing directory is resolved.
  ///
  /// Production passes nothing. It exists because the race this pins down needs
  /// [_resolveTarget] — a `create(recursive:)` plus an `exists()` loop — to take
  /// longer than [kSessionIdleTimeout], which on a slow external disk or an SMB
  /// mount is a real thing and in a test is not reachable by waiting.
  ///
  /// Same form and same reasoning as [hashWorkerSpawner]: a seam in the receive
  /// path that the test suite can hold, rather than a production toggle someone
  /// forgets to switch back.
  final Future<void> Function(String sessionId, String fileId)?
      beforeResolveTarget;

  final Random _random = Random.secure();
  HttpServer? _server;

  /// Open upload sessions, keyed by session id.
  final Map<String, _UploadSession> _sessions = <String, _UploadSession>{};

  /// Timestamp of the last opportunistic partial-cache sweep.
  DateTime? _lastPartialCleanupAt;

  /// Partial keys currently being written by active uploads (protected from
  /// eviction and external sweep deletion).
  final Set<String> _activePartialKeys = <String>{};

  /// Canonical target paths currently claimed by in-flight uploads, preventing
  /// concurrent uploads with identical filenames from colliding before rename.
  final Set<String> _reservedTargetPaths = <String>{};

  /// Peers that have completed the `hello` handshake, keyed by normalised
  /// fingerprint. Kept for diagnostics; the authoritative store is the
  /// [PeerRegistry].
  final Map<String, DeviceInfo> knownPeers = <String, DeviceInfo>{};

  /// Recent hello hits keyed by socket address, so a refused request can name
  /// its sender and so the in-session identity (R-SEC-2) can be checked. A
  /// sender hellos just before it prepares, and `/hello` is independent of
  /// [acceptUploads], so this works even while receiving is off. Best-effort: an
  /// address may be absent, in which case the refusal reports a `null` peer.
  final Map<String, DeviceInfo> _peersByAddress = <String, DeviceInfo>{};

  /// The number of sessions currently held open (diagnostics/tests).
  int get openSessionCount => _sessions.length;

  /// Certificate fingerprint (uppercase hex SHA-256 of the DER).
  String get fingerprint => certificates.fingerprint;

  /// Self description advertised over the wire.
  DeviceInfo get deviceInfo => DeviceInfo(
        alias: alias,
        fingerprint: fingerprint,
        port: actualPort,
        deviceType: deviceType,
        deviceModel: deviceModel,
        protocol: ProtocolScheme.https,
        download: acceptUploads,
        announce: false,
      );

  /// The port the server actually bound to (useful when [port] was `0`).
  int get actualPort => _server?.port ?? port;

  /// Binds the TLS server and starts listening.
  Future<void> start() async {
    await _cleanupPartials(force: true);
    final context = certificates.toSecurityContext();
    final server = await HttpServer.bindSecure(
      InternetAddress.anyIPv4,
      port,
      context,
    );
    _server = server;
    server.listen(
      (request) => unawaited(_handle(request)),
      onError: (Object error) => _log('socket error: $error'),
    );
    _log('listening on ${server.port}');
  }

  /// Cancels an active inbound upload session from the receiver side.
  ///
  /// Aborts every in-flight `/put` stream on [sessionId] immediately (replying
  /// `409 Conflict` with error code `'canceled_by_receiver'`), removes any
  /// preserved `.part` + `.meta.json` files for uncompleted files in the
  /// session, and fires [onInboundSessionEnded] with `completed: false`.
  ///
  /// Returns `true` if [sessionId] was open and canceled, or `false` if no
  /// matching open session exists.
  bool cancelSession(String sessionId) {
    final _UploadSession? session = _sessions.remove(sessionId);
    if (session == null) {
      return false;
    }
    session.canceledByReceiver = true;
    session.abortAll();
    _deleteNonActiveSessionPartialsSync(session);
    _log('session $sessionId canceled by receiver');
    _notifySessionEnded(session, completed: false);
    return true;
  }

  /// Stops accepting connections.
  Future<void> stop() async {
    await _server?.close(force: true);
    _server = null;
    if (_sessions.isNotEmpty) {
      final List<_UploadSession> active = _sessions.values.toList();
      _sessions.clear();
      for (final _UploadSession session in active) {
        _notifySessionEnded(session, completed: false);
      }
    }
  }

  Future<void> _handle(HttpRequest request) async {
    final path = request.uri.path;
    _log('${request.method} $path');
    try {
      if (path == kPathHello && request.method == 'POST') {
        await _handleRegister(request);
      } else if (path == kPathText && request.method == 'POST') {
        await _handleText(request);
      } else if (path == kPathPrepare && request.method == 'POST') {
        await _handlePrepareUpload(request);
      } else if (path == kPathPut && request.method == 'POST') {
        await _handleUpload(request);
      } else if (path == kPathResume && request.method == 'GET') {
        await _handleResume(request);
      } else if (path == kPathCancel && request.method == 'POST') {
        await _handleCancel(request);
      } else if (path == kPathFinish && request.method == 'POST') {
        await _handleFinish(request);
      } else if (path == kPathInfo) {
        _writeJson(
          request,
          HttpStatus.ok,
          encodeFrame(
            kFrameHelloReply,
            <String, dynamic>{'peer': deviceInfo.toJson()},
          ),
        );
      } else {
        _writeError(request, HttpStatus.notFound, 'unknown path: $path');
      }
    } catch (error, stack) {
      _log('handler error: $error\n$stack');
      _writeError(request, HttpStatus.internalServerError, '$error');
    }
  }

  /// `POST /hello` — the discovery handshake (`hello` frame in, `hello.reply`
  /// out). Not gated by [acceptUploads].
  Future<void> _handleRegister(HttpRequest request) async {
    final body = await _readJsonBody(request);
    if (body == null) {
      _writeError(request, HttpStatus.badRequest, 'missing or invalid body');
      return;
    }
    final DeviceInfo info;
    try {
      requireFrameTypeIs(body, kFrameHello);
      info = peerOf(body);
    } on FormatException catch (error) {
      _log('hello malformed: ${error.message}');
      _writeError(request, HttpStatus.badRequest, 'malformed hello frame');
      return;
    }

    // SECURITY (docs/13 §5.1, R-SEC-4) — the KDE "device id changed between two
    // packets" class: an address must not change the identity it claims. We see
    // only the HTTP side here (the UDP announce is handled elsewhere), so this
    // enforces "stable identity per source address" across successive hellos.
    final remoteAddress = request.connectionInfo?.remoteAddress.address ?? '';
    final previous =
        remoteAddress.isEmpty ? null : _peersByAddress[remoteAddress];
    if (previous != null &&
        previous.fingerprint.isNotEmpty &&
        info.fingerprint.isNotEmpty &&
        !fingerprintsEqual(previous.fingerprint, info.fingerprint)) {
      _log('hello rejected (R-SEC-4): $remoteAddress was '
          '${previous.fingerprint} but now claims ${info.fingerprint}');
      _writeError(request, HttpStatus.forbidden, 'identity changed');
      return;
    }

    if (info.fingerprint.isNotEmpty) {
      knownPeers[normalizeFingerprint(info.fingerprint)] = info;
    }
    if (remoteAddress.isNotEmpty) {
      // Remember who is at this address so a later refusal can name the sender
      // (P0-7 follow-up: `/hello` is not gated by [acceptUploads]).
      _peersByAddress[remoteAddress] = info;
    }
    onPeerSeen?.call(info, remoteAddress);
    _writeJson(
      request,
      HttpStatus.ok,
      encodeFrame(
        kFrameHelloReply,
        <String, dynamic>{'peer': deviceInfo.toJson()},
      ),
    );
  }

  /// `POST /text` — a native text message. `403` when receiving is off, `413`
  /// when the body exceeds [kMaxTextBytes], `400` when malformed.
  Future<void> _handleText(HttpRequest request) async {
    if (!acceptUploads) {
      _log('text refused: acceptUploads is disabled');
      await _reject(
        request,
        HttpStatus.forbidden,
        UploadRejectReason.acceptingDisabled,
      );
      return;
    }
    final body = await _readJsonBody(request);
    if (body == null) {
      await _reject(
          request, HttpStatus.badRequest, UploadRejectReason.badRequest);
      return;
    }
    final TextMessage message;
    try {
      requireFrameTypeIs(body, kFrameText);
      message = TextMessage.fromJson(body);
    } on FormatException catch (error) {
      _log('text malformed: ${error.message}');
      _reportRejected(request, UploadRejectReason.badRequest);
      _writeError(request, HttpStatus.badRequest, 'malformed text frame');
      return;
    }
    if (_identityMismatch(request, message.peer)) {
      _writeError(request, HttpStatus.forbidden, 'identity mismatch');
      return;
    }
    // A frame we could authenticate proves the sender is alive and reachable,
    // even when we go on to refuse it (docs/13 §4 keep-alive): refresh its
    // registry entry before the size check.
    _touchPeer(request, message.peer);
    if (message.id.trim().isEmpty) {
      _log('text refused: empty id');
      _reportRejected(request, UploadRejectReason.badRequest);
      _writeError(request, HttpStatus.badRequest, 'text id must not be empty');
      return;
    }
    if (utf8.encode(message.text).length > kMaxTextBytes) {
      _log('text refused: body exceeds kMaxTextBytes=$kMaxTextBytes');
      _reportRejected(request, UploadRejectReason.tooLarge);
      _writeError(request, HttpStatus.requestEntityTooLarge, 'text too large');
      return;
    }
    if (message.text.trim().isEmpty) {
      _log('text refused: empty text');
      _reportRejected(request, UploadRejectReason.badRequest);
      _writeError(request, HttpStatus.badRequest, 'text must not be empty');
      return;
    }

    // Hand the accepted frame to the host app before acknowledging, so its
    // `messages` row is written on the same success path the ack reports.
    _log('TEXT received from ${message.peer.alias} id=${message.id} '
        '${message.text.length} chars');
    onTextReceived?.call(message.peer, message);
    _writeJson(
      request,
      HttpStatus.ok,
      encodeFrame(kFrameAck, <String, dynamic>{}),
    );
  }

  Future<void> _handlePrepareUpload(HttpRequest request) async {
    if (!acceptUploads) {
      _log('prepare refused: acceptUploads is disabled');
      await _reject(
        request,
        HttpStatus.forbidden,
        UploadRejectReason.acceptingDisabled,
      );
      return;
    }
    final body = await _readJsonBody(request);
    if (body == null) {
      await _reject(
          request, HttpStatus.badRequest, UploadRejectReason.badRequest);
      return;
    }
    final PrepareUploadRequest payload;
    try {
      requireFrameTypeIs(body, kFramePrepare);
      payload = PrepareUploadRequest.fromJson(body);
    } on FormatException catch (error) {
      _log('prepare malformed: ${error.message}');
      _reportRejected(request, UploadRejectReason.badRequest);
      _writeError(request, HttpStatus.badRequest, 'malformed prepare frame');
      return;
    }
    if (_identityMismatch(request, payload.info)) {
      _writeError(request, HttpStatus.forbidden, 'identity mismatch');
      return;
    }
    // Keep-alive (docs/13 §4): the sender is demonstrably alive; refresh its
    // registry entry before any accept/refuse decision below.
    _touchPeer(request, payload.info);

    if (payload.files.isEmpty) {
      // 204 = the receiver has nothing to accept.
      _writeEmpty(request, HttpStatus.noContent);
      return;
    }

    // Reject an over-sized file up front, before any token is handed out. The
    // upload handler re-checks the declared content length as defence in depth
    // (a sender may under-declare its size here and lie on the wire).
    for (final file in payload.files.values) {
      if (file.size > maxUploadBytes) {
        _log('prepare refused: ${file.fileName} declares ${file.size} '
            'bytes > maxUploadBytes=$maxUploadBytes');
        _reportRejected(request, UploadRejectReason.tooLarge);
        _writeError(
            request, HttpStatus.requestEntityTooLarge, 'file too large');
        return;
      }
    }

    // Reclaim sessions nobody is using **before** deciding the receiver is full
    // (0.2.41). Order matters twice over: after the cap check this would never
    // help (the request is already refused), and before the size/path checks it
    // would let a malformed frame trigger work for no reason. Lazy, not a timer:
    // the sweep only has to run when it can change an answer, which is exactly
    // when someone is asking "do you have room?".
    _sweepIdleSessions();
    await _cleanupPartials();

    if (_sessions.length >= maxSessions) {
      _evictCompletedSessionsIfFull();
    }

    if (_sessions.length >= maxSessions) {
      _log('prepare refused: session cap reached ($maxSessions)');
      _reportRejected(request, UploadRejectReason.sessionCapReached);
      _writeError(
          request, HttpStatus.serviceUnavailable, 'session cap reached');
      return;
    }

    // --- Folder + relative paths (`docs/22` §4.3) --------------------------
    //
    // Decided **here**, before a single token is handed out, and for the whole
    // batch. A `prepare` is an all-or-nothing declaration: refusing one path
    // later, inside `/put`, would leave the sender holding tokens for files we
    // have already refused — it would show "19 of 20" and have no way to know
    // why — and the files it *did* accept would already have created
    // directories by then. So one unusable path refuses the lot.
    //
    // This sits after the size and session-cap checks on purpose: those two
    // answered first in 0.2.37 and the order is part of the observable
    // behaviour a 0.2.37 sender already relies on. A frame with no `folder` and
    // no `path` runs through the loop below without touching anything.
    final FolderDescriptor? folder = _normalizeFolderName(payload.folder);
    final Map<String, String?> relativePaths = <String, String?>{};
    for (final entry in payload.files.entries) {
      final String? declaredPath = entry.value.relativePath;
      // A `path` with no `folder` is a frame that contradicts itself: it says
      // "this file has a position inside a folder" while also saying "there is
      // no folder". Both halves cannot be honoured, and the two ways of
      // pretending otherwise are both wrong:
      //
      //  * honour the path → we create `sub/` for what the record will still
      //    call a flat transfer, leaving a directory on disk that nothing
      //    acknowledges and that the user cannot explain;
      //  * drop the path → the file lands somewhere the sender did not ask for.
      //
      // So the batch is refused, at the same level and with the same answer as
      // an unsafe path. Note this runs on the **normalised** [folder]: a frame
      // whose folder name sanitises to nothing (e.g. `"..."`) has no folder
      // either, and putting its files in a subdirectory is the same
      // contradiction.
      //
      // `path: ""` is caught by this too, on purpose. It is not a *real* case —
      // no sender emits an empty `path` key, and 0.2.37 emits no key at all —
      // but "the key is present" is the claim being made, and the claim is
      // false. If a peer ever legitimately sends `path: ""` for a flat
      // transfer, relax this to `declaredPath.isNotEmpty`.
      if (folder == null && declaredPath != null) {
        _log('prepare refused: fileId=${entry.key} declares path '
            '"$declaredPath" but the frame has no usable folder '
            '(from ${payload.info.alias})');
        _reportRejected(request, UploadRejectReason.badRequest);
        _writeError(request, HttpStatus.badRequest, 'malformed prepare frame');
        return;
      }
      final String? normalized = normalizeRelativePath(declaredPath);
      if (normalized == null) {
        _log('prepare refused: unsafe relative path '
            '"$declaredPath" for fileId=${entry.key} '
            'from ${payload.info.alias}');
        _reportRejected(request, UploadRejectReason.badRequest);
        _writeError(request, HttpStatus.badRequest, 'malformed prepare frame');
        return;
      }
      // `null` (no `path` key) and `''` (an empty one) both mean "flat"; they
      // are recorded as `null` so a pre-0.2.38 frame keeps producing a
      // `ReceivedFile` with every new field at its old default.
      relativePaths[entry.key] = normalized.isEmpty ? null : normalized;
    }

    var totalBytes = 0;
    for (final file in payload.files.values) {
      if (file.size < 0) {
        totalBytes = -1;
        break;
      }
      totalBytes += file.size;
    }
    final int totalFiles = max(payload.files.length, folder?.count ?? 0);

    final session = _UploadSession(
      id: _randomHex(16),
      peer: payload.info,
      lastActivityAt: _now(),
      folder: folder,
      totalBytes: totalBytes,
      totalFiles: totalFiles,
    );
    final Directory? preparePartialDir = _resolvePartialDirectory();
    if (preparePartialDir != null) {
      session.partialDirectoryPaths.add(p.normalize(preparePartialDir.path));
    }
    final tokens = <String, String>{};
    final received = <String, int>{};
    for (final file in payload.files.values) {
      final token = _randomHex(16);
      final bool resumable = file.size > 0 && file.size >= minResumeBytes;
      final int initialOffset = resumable
          ? await _readValidPartialOffset(
              senderFp: payload.info.fingerprint,
              meta: file,
            )
          : 0;
      session.files[file.id] = _PendingUpload(
        meta: file,
        token: token,
        relativePath: relativePaths[file.id],
        resumable: resumable,
        initialOffset: initialOffset,
      );
      tokens[file.id] = token;
      received[file.id] = initialOffset;
    }
    _sessions[session.id] = session;

    _log('session ${session.id} opened for ${payload.files.length} file(s) '
        'from ${payload.info.alias}'
        '${folder == null ? '' : ' folder="${folder.name}" '
            'declared=${folder.count}'}');
    _writeJson(
      request,
      HttpStatus.ok,
      encodeFrame(kFramePrepareReply, <String, dynamic>{
        'session': session.id,
        'tokens': tokens,
        'received': received,
      }),
    );
  }

  /// Sanitises the declared folder name once, here, so every later step — the
  /// landing directory in [_handleUpload] and `ReceivedFile.folderName` — reads
  /// the same value. Two places applying the same rules independently is how
  /// "one of them got a rule wrong" becomes a security bug.
  ///
  /// A descriptor whose name normalises to nothing is treated as **no folder**:
  /// flattening is honest (the files do arrive), whereas inventing an
  /// `unnamed/` directory would record a name the sender never used.
  FolderDescriptor? _normalizeFolderName(FolderDescriptor? folder) {
    if (folder == null) {
      return null;
    }
    final String name = sanitizeFolderName(folder.name);
    if (name.isEmpty) {
      _log('prepare: folder name "${folder.name}" normalises to nothing - '
          'treating the batch as a flat transfer');
      return null;
    }
    return FolderDescriptor(name: name, count: folder.count);
  }

  /// Drops sessions that have been idle for longer than [kSessionIdleTimeout]
  /// (0.2.41).
  ///
  /// **Only the session record is removed.** Anything already written to disk
  /// belongs to the received file — which the store may already have recorded —
  /// and deleting it here would be "reclaiming a slot" by destroying the user's
  /// data. A reaped session means "a later `/put` for it answers `403`", which is
  /// the same answer an unknown session has always got.
  ///
  /// **`activeUploads > 0` is never swept**, even if the timestamp is ancient: a
  /// single large upload streams for minutes without starting a new request, and
  /// there is no new activity to stamp while it runs.
  ///
  /// One aggregated log line, not one per session: 64 lines per prepare-after-
  /// the-cap would be noise, and the count is the fact worth keeping.
  void _sweepIdleSessions() {
    if (_sessions.isEmpty) {
      return;
    }
    final DateTime now = _now();
    final List<String> idle = <String>[];
    for (final MapEntry<String, _UploadSession> entry in _sessions.entries) {
      final _UploadSession session = entry.value;
      if (session.activeUploads > 0) {
        continue;
      }
      if (now.difference(session.lastActivityAt) <= kSessionIdleTimeout) {
        continue;
      }
      idle.add(entry.key);
    }
    if (idle.isEmpty) {
      return;
    }
    for (final String id in idle) {
      final _UploadSession? removed = _sessions.remove(id);
      if (removed != null) {
        _notifySessionEnded(removed, completed: false);
      }
    }
    _log('session sweep: dropped ${idle.length} idle session(s), '
        '${_sessions.length} still open (idle > ${kSessionIdleTimeout.inSeconds}s)');
  }

  /// Evicts already-completed, inactive sessions (oldest `lastActivityAt`
  /// first) when the session table has reached [maxSessions].
  ///
  /// Completed sessions stay open while capacity remains so an optional
  /// `POST /finish` can still resolve them. Reclaiming completed inactive
  /// sessions on cap pressure avoids spurious `503` refusals after 64 rapid
  /// transfers without `/finish`, while keeping [maxSessions] enforced against
  /// abandoned incomplete prepares.
  void _evictCompletedSessionsIfFull() {
    if (_sessions.length < maxSessions) {
      return;
    }
    final List<MapEntry<String, _UploadSession>> completed = _sessions.entries
        .where(
          (MapEntry<String, _UploadSession> entry) =>
              entry.value.activeUploads == 0 &&
              entry.value.files.isNotEmpty &&
              entry.value.completedFiles >= entry.value.files.length,
        )
        .toList()
      ..sort(
        (
          MapEntry<String, _UploadSession> a,
          MapEntry<String, _UploadSession> b,
        ) =>
            a.value.lastActivityAt.compareTo(b.value.lastActivityAt),
      );
    if (completed.isEmpty) {
      return;
    }
    var evicted = 0;
    for (final MapEntry<String, _UploadSession> entry in completed) {
      if (_sessions.length < maxSessions) {
        break;
      }
      final _UploadSession? removed = _sessions.remove(entry.key);
      if (removed != null) {
        _notifySessionEnded(removed, completed: true);
        evicted += 1;
      }
    }
    if (evicted > 0) {
      _log('session eviction: dropped $evicted completed session(s) '
          'to make room (${_sessions.length}/$maxSessions)');
    }
  }

  /// Creates the directories a file lands in and resolves its non-colliding
  /// target path (`docs/22` §4.3), reserving the resolved path in
  /// [_reservedTargetPaths] so concurrent uploads with the same filename never
  /// collide before moving into place.
  ///
  /// [relativePath] has already been normalised at `prepare` time: no `..`, no
  /// absolute form, no empty segments, ≤ 8 segments. [root] is the folder root,
  /// built from a sanitised single-segment name. So neither join can walk
  /// upwards — the containment check in [_streamUpload] is the *second* layer,
  /// never the only one.
  Future<File> _resolveTarget({
    required Directory root,
    required String relativePath,
    required String fileName,
  }) async {
    final String directoryPart =
        relativePath.isEmpty ? '' : p.dirname(relativePath);
    final Directory targetDir = (directoryPart.isEmpty || directoryPart == '.')
        ? root
        : Directory(p.join(root.path, directoryPart));
    final String rawName = (directoryPart.isEmpty || directoryPart == '.')
        ? (relativePath.isEmpty ? fileName : relativePath)
        : p.basename(relativePath);
    await targetDir.create(recursive: true);
    final String safe = sanitizeFileName(rawName);
    final String sep = Platform.pathSeparator;
    for (int index = 0; index < 100000; index++) {
      final String name = formatIndexedFileName(safe, index);
      final File candidate = File('${targetDir.path}$sep$name');
      final String key = _canonicalTargetKey(candidate.path);
      if (_reservedTargetPaths.contains(key)) {
        continue;
      }
      if (!await candidate.exists()) {
        if (_reservedTargetPaths.contains(key)) {
          continue;
        }
        _reservedTargetPaths.add(key);
        return candidate;
      }
    }
    throw FileSystemException('could not resolve a unique file name', safe);
  }

  String _canonicalTargetKey(String path) {
    final String normalized = p.normalize(File(path).absolute.path);
    return (Platform.isWindows || Platform.isMacOS || Platform.isIOS)
        ? normalized.toLowerCase()
        : normalized;
  }

  Future<void> _handleUpload(HttpRequest request) async {
    final query = request.uri.queryParameters;
    final sessionId = query['session'];
    final fileId = query['file'];
    final token = query['token'];
    if (sessionId == null || fileId == null || token == null) {
      await _reject(
          request, HttpStatus.badRequest, UploadRejectReason.badRequest);
      return;
    }
    final session = _sessions[sessionId];
    if (session == null) {
      await _reject(
        request,
        HttpStatus.forbidden,
        UploadRejectReason.unauthorized,
      );
      return;
    }
    final pending = session.files[fileId];
    if (pending == null) {
      await _reject(
          request, HttpStatus.badRequest, UploadRejectReason.badRequest);
      return;
    }
    if (pending.token != token) {
      await _reject(
        request,
        HttpStatus.forbidden,
        UploadRejectReason.unauthorized,
      );
      return;
    }
    if (pending.completed || pending.inFlight) {
      await _reject(
          request, HttpStatus.conflict, UploadRejectReason.badRequest);
      return;
    }

    final String? rawOffset = query['offset'];
    int offset = 0;
    if (rawOffset != null && rawOffset.isNotEmpty) {
      final int? parsed = int.tryParse(rawOffset);
      if (parsed == null || parsed < 0) {
        await _reject(
            request, HttpStatus.badRequest, UploadRejectReason.badRequest);
        return;
      }
      offset = parsed;
    }

    // 0.2.41 — this session is being used: it must not be swept as idle. Stamped
    // here, after every authorisation check and before any I/O, so a refused
    // `put` (wrong token, unknown file) cannot keep somebody else's slot alive.
    session.lastActivityAt = _now();

    final meta = pending.meta;
    if (meta.size >= 0 && offset > meta.size) {
      await _reject(
          request, HttpStatus.badRequest, UploadRejectReason.badRequest);
      return;
    }
    final declaredLength = request.contentLength;
    if (declaredLength >= 0 &&
        meta.size >= 0 &&
        declaredLength != meta.size - offset) {
      await _reject(
          request, HttpStatus.badRequest, UploadRejectReason.badRequest);
      return;
    }
    if ((meta.size > maxUploadBytes) ||
        (declaredLength >= 0 && offset + declaredLength > maxUploadBytes)) {
      _log('upload refused: exceeds maxUploadBytes=$maxUploadBytes');
      await _reject(
        request,
        HttpStatus.requestEntityTooLarge,
        UploadRejectReason.tooLarge,
      );
      return;
    }
    if (offset > 0 && !pending.resumable) {
      await _drainQuietly(request);
      _writeErrorCode(
        request,
        HttpStatus.conflict,
        'offset_mismatch',
        'offset mismatch',
      );
      return;
    }

    final directory = saveDirectory;
    if (directory == null) {
      _log('upload refused: acceptUploads is on but saveDirectory is null');
      await _reject(request, HttpStatus.internalServerError);
      return;
    }

    // 0.2.48 / CR-2 ④ — the session is busy from **here**, not from the moment
    // the bytes start flowing.
    pending.inFlight = true;
    session.activeUploads += 1;
    try {
      await _streamUpload(
        request,
        session: session,
        pending: pending,
        meta: meta,
        directory: directory,
        fileId: fileId,
        offset: offset,
      );
    } finally {
      pending.inFlight = false;
      session.activeUploads -= 1;
      session.lastActivityAt = _now();
    }
  }

  /// The body of an authorised `/put`: resolve the landing point, stream the
  /// bytes to disk (directly or via resumable `.part` staging), verify them
  /// and answer (`docs/22` §4.3).
  Future<void> _streamUpload(
    HttpRequest request, {
    required _UploadSession session,
    required _PendingUpload pending,
    required FileMetadata meta,
    required Directory directory,
    required String fileId,
    required int offset,
  }) async {
    final String? sessionFolder = session.folder?.name;
    final Directory root = (sessionFolder == null || sessionFolder.isEmpty)
        ? directory
        : Directory(p.join(directory.path, sessionFolder));
    final String relativePath = pending.relativePath ?? '';
    final File target;
    String? reservedTargetKey;
    try {
      await beforeResolveTarget?.call(session.id, fileId);
      target = await _resolveTarget(
        root: root,
        relativePath: relativePath,
        fileName: meta.fileName,
      );
      reservedTargetKey = _canonicalTargetKey(target.path);
    } on FileSystemException catch (error) {
      _log('upload refused: cannot prepare the landing directory for '
          'fileId=$fileId in "${root.path}": $error');
      await _drainQuietly(request);
      _writeError(
        request,
        HttpStatus.internalServerError,
        receiveFailureMessage(error),
      );
      if (session.activeUploads <= 1) {
        _notifySessionEnded(session, completed: false);
      }
      return;
    }

    // Second layer: compare *normalised absolute* paths instead of trusting the
    // joins above to "look right".
    final String rootPath = p.normalize(root.absolute.path);
    final String targetPath = p.normalize(target.absolute.path);
    if (!p.equals(rootPath, targetPath) &&
        !p.isWithin(rootPath, targetPath)) {
      _reservedTargetPaths.remove(reservedTargetKey);
      _log('upload refused: resolved target escapes the save root for '
          'fileId=$fileId (root="$rootPath", target="$targetPath")');
      await _drainQuietly(request);
      _writeError(request, HttpStatus.badRequest, 'malformed prepare frame');
      if (session.activeUploads <= 1) {
        _notifySessionEnded(session, completed: false);
      }
      return;
    }

    if (session.isCanceled) {
      _reservedTargetPaths.remove(reservedTargetKey);
      _writeErrorCode(
        request,
        HttpStatus.conflict,
        session.canceledByReceiver ? 'canceled_by_receiver' : 'canceled',
        session.canceledByReceiver ? 'receiver canceled' : 'session canceled',
        closeConnection: true,
      );
      return;
    }

    final bool resumable = pending.resumable;
    String? partialKey;
    File? partFile;
    File? metaFile;
    IOSink? sink;
    IsolateHasher? hash;
    var uploadSucceeded = false;
    var keepSessionAlive = false;

    try {
      if (resumable) {
        final Directory partialDir =
            _resolvePartialDirectoryForNonNull(directory);
        session.partialDirectoryPaths.add(p.normalize(partialDir.path));
        partialKey = _partialKey(session.peer.fingerprint, fileId);
        partFile = File(p.join(partialDir.path, '$partialKey.part'));
        metaFile = File(p.join(partialDir.path, '$partialKey.meta.json'));
        _activePartialKeys.add(partialKey);

        if (offset > 0) {
          final _PartialValidation validation = await _validatePartialForResume(
            metaFile: metaFile,
            partFile: partFile,
            senderFp: session.peer.fingerprint,
            meta: meta,
            offset: offset,
          );
          if (!validation.valid) {
            keepSessionAlive = true;
            await _drainQuietly(request);
            _writeErrorCode(
              request,
              HttpStatus.conflict,
              'offset_mismatch',
              'offset mismatch',
            );
            return;
          }
          try {
            if (validation.partLength > offset) {
              final RandomAccessFile raf =
                  await partFile.open(mode: FileMode.append);
              try {
                await raf.truncate(offset);
              } finally {
                await raf.close();
              }
            }
            await _writePartialMeta(
              metaFile: metaFile,
              senderFp: session.peer.fingerprint,
              meta: meta,
            );
            sink = partFile.openWrite(mode: FileMode.writeOnlyAppend);
          } on FileSystemException catch (error) {
            _log('upload refused: cannot open partial for resume: $error');
            await _drainQuietly(request);
            _writeError(
              request,
              HttpStatus.internalServerError,
              receiveFailureMessage(error),
            );
            return;
          }
        } else {
          try {
            await partialDir.create(recursive: true);
            await _writePartialMeta(
              metaFile: metaFile,
              senderFp: session.peer.fingerprint,
              meta: meta,
            );
            sink = partFile.openWrite(mode: FileMode.write);
          } on FileSystemException catch (error) {
            _log('upload refused: cannot open partial file: $error');
            await _drainQuietly(request);
            _writeError(
              request,
              HttpStatus.internalServerError,
              receiveFailureMessage(error),
            );
            return;
          }
        }
      } else {
        try {
          sink = target.openWrite();
        } on FileSystemException catch (error) {
          _log('upload refused: cannot open target file: $error');
          await _drainQuietly(request);
          _writeError(
            request,
            HttpStatus.internalServerError,
            receiveFailureMessage(error),
          );
          return;
        }
      }

      final IOSink activeSink = sink;
      // Avoid unhandled async errors from sink.done before explicit close();
      // awaiting sink.close() still propagates any buffered write error.
      unawaited(activeSink.done.then((_) {}, onError: (Object _) {}));

      // Fresh uploads (offset == 0) stream through IsolateHasher in one pass
      // (zero extra disk read). Resumed uploads (offset > 0) verify the full
      // `.part` file on a worker isolate once all remaining bytes land.
      if (offset == 0) {
        hash = IsolateHasher(spawnWorker: hashWorkerSpawner, log: _log);
      }

      final stats = UploadStats();
      final loopWatch = Stopwatch()..start();
      var rateMarkMicros = 0;
      var rateMarkBytes = 0;
      var progressMarkMicros = 0;
      var progressMarkBytes = 0;
      var smoothedBps = 0.0;
      var received = 0;
      var overflowed = false;
      var streamFailed = false;
      var canceled = false;
      FileSystemException? streamError;
      var nextTouchAt = _kPeerTouchEveryBytes;

      _touchPeer(request, session.peer);
      session.progressEmitted = true;
      session.endedNotified = false;
      session.activeFileBytes[fileId] = offset;
      _emitInboundProgress(
        session: session,
        meta: meta,
        pending: pending,
        fileId: fileId,
        fileBytesReceived: offset,
        phase: InboundTransferPhase.receiving,
        bytesPerSecond: 0,
      );

      void afterChunkAccounting(int elapsedMicros) {
        final int totalSoFar = offset + received;
        if (received >= nextTouchAt) {
          nextTouchAt = received + _kPeerTouchEveryBytes;
          _touchPeer(request, session.peer);
        }
        if (elapsedMicros - progressMarkMicros >=
            _kInboundProgressEveryMicros) {
          final int deltaMicros = elapsedMicros - progressMarkMicros;
          final int deltaBytes = received - progressMarkBytes;
          if (deltaMicros > 0 && deltaBytes >= 0) {
            final double instantBps = deltaBytes * 1000000.0 / deltaMicros;
            smoothedBps = smoothedBps <= 0
                ? instantBps
                : (smoothedBps * 0.6 + instantBps * 0.4);
          }
          progressMarkMicros = elapsedMicros;
          progressMarkBytes = received;
          _emitInboundProgress(
            session: session,
            meta: meta,
            pending: pending,
            fileId: fileId,
            fileBytesReceived: totalSoFar,
            phase: InboundTransferPhase.receiving,
            bytesPerSecond: smoothedBps,
          );
        }
        if (elapsedMicros - rateMarkMicros >= _kRecvRateLogEveryMicros) {
          _log(
            formatReceiveRate(
              deltaBytes: received - rateMarkBytes,
              elapsed: Duration(microseconds: elapsedMicros - rateMarkMicros),
              receivedBytes: totalSoFar,
              totalBytes: meta.size,
              chunkCount: stats.chunkCount,
              hashWaitMicros: hash?.backpressureWaitMicros ?? 0,
            ),
          );
          rateMarkMicros = elapsedMicros;
          rateMarkBytes = received;
        }
      }

      final Completer<void> streamDone = Completer<void>();
      late final StreamSubscription<Uint8List> sub;
      Future<void> pendingChunk = Future<void>.value();

      void abortUpload() {
        if (canceled) {
          return;
        }
        canceled = true;
        // Pause (without stacking pause counts) rather than canceling
        // immediately: canceling an unconsumed HttpRequest stream in dart:io
        // tears down the underlying socket before we can flush the 409 reply.
        if (!sub.isPaused) {
          sub.pause();
        }
        if (!streamDone.isCompleted) {
          streamDone.complete();
        }
      }

      session.registerAbort(abortUpload);
      try {
        sub = request.listen(
          (Uint8List chunk) {
            if (canceled || session.isCanceled || overflowed || streamFailed) {
              return;
            }
            received += chunk.length;
            stats.addChunk(chunk.length);
            if (offset + received > maxUploadBytes) {
              overflowed = true;
              unawaited(sub.cancel().catchError((Object _) {}));
              if (!streamDone.isCompleted) {
                streamDone.complete();
              }
              return;
            }
            final int tStart = loopWatch.elapsedMicroseconds;
            try {
              activeSink.add(chunk);
            } catch (error) {
              streamFailed = true;
              if (error is FileSystemException) {
                streamError = error;
              }
              _log('upload sink write error: $error');
              unawaited(sub.cancel().catchError((Object _) {}));
              if (!streamDone.isCompleted) {
                streamDone.complete();
              }
              return;
            }
            final int tAfterSink = loopWatch.elapsedMicroseconds;
            stats.addSink(tAfterSink - tStart);
            session.activeFileBytes[fileId] = offset + received;

            final IsolateHasher? activeHash = hash;
            if (activeHash != null) {
              sub.pause();
              pendingChunk = activeHash.add(chunk).then((_) {
                final int tAfterHash = loopWatch.elapsedMicroseconds;
                stats.addHash(tAfterHash - tAfterSink);
                if (!canceled && !session.isCanceled) {
                  afterChunkAccounting(tAfterHash);
                }
                if (!canceled &&
                    !session.isCanceled &&
                    !overflowed &&
                    !streamFailed &&
                    !streamDone.isCompleted) {
                  sub.resume();
                }
              });
            } else {
              afterChunkAccounting(tAfterSink);
            }
          },
          onDone: () {
            unawaited(pendingChunk.whenComplete(() {
              if (!streamDone.isCompleted) {
                streamDone.complete();
              }
            }));
          },
          onError: (Object error, StackTrace stack) {
            unawaited(pendingChunk.whenComplete(() {
              if (!canceled && !session.isCanceled) {
                streamFailed = true;
                if (error is FileSystemException) {
                  streamError = error;
                }
                _log('upload stream error: $error');
              }
              if (!streamDone.isCompleted) {
                streamDone.complete();
              }
            }));
          },
          cancelOnError: true,
        );
        if (session.isCanceled) {
          abortUpload();
        }
        await streamDone.future;
      } finally {
        session.unregisterAbort(abortUpload);
      }

      stats.loopMicros = loopWatch.elapsedMicroseconds;
      final int totalReceived = offset + received;

      if (canceled || session.isCanceled) {
        try {
          await activeSink.close();
        } catch (_) {}
        if (resumable) {
          await _deleteQuietly(partFile!);
          await _deleteQuietly(metaFile!);
        } else {
          await _deleteQuietly(target);
        }
        await _writeAbortResponse(
          request,
          byReceiver: session.canceledByReceiver,
          subscription: sub,
        );
        return;
      }

      if (!overflowed &&
          !streamFailed &&
          (meta.size < 0 || totalReceived == meta.size)) {
        if (smoothedBps <= 0 && stats.loopMicros > 0 && received > 0) {
          smoothedBps = received * 1000000.0 / stats.loopMicros;
        }
        _emitInboundProgress(
          session: session,
          meta: meta,
          pending: pending,
          fileId: fileId,
          fileBytesReceived: totalReceived,
          phase: InboundTransferPhase.verifying,
          bytesPerSecond: smoothedBps,
        );
      }

      if (!overflowed && streamError == null) {
        final flushWatch = Stopwatch()..start();
        try {
          await activeSink.flush();
        } catch (error) {
          streamFailed = true;
          if (error is FileSystemException) {
            streamError = error;
          }
          _log('upload sink flush error: $error');
        }
        stats.flushMicros = flushWatch.elapsedMicroseconds;
      }

      // Always close before touching the file: on Windows an open handle blocks
      // delete and rename.
      final closeWatch = Stopwatch()..start();
      try {
        await activeSink.close();
      } catch (error) {
        streamFailed = true;
        if (error is FileSystemException) {
          streamError = error;
        }
        _log('upload sink close error: $error');
      }
      stats.closeMicros = closeWatch.elapsedMicroseconds;

      if (canceled || session.isCanceled) {
        if (resumable) {
          await _deleteQuietly(partFile!);
          await _deleteQuietly(metaFile!);
        } else {
          await _deleteQuietly(target);
        }
        await _writeAbortResponse(
          request,
          byReceiver: session.canceledByReceiver,
          subscription: sub,
        );
        return;
      }

      if (stats.shouldLog) {
        _log(
          stats.summary(
            hashBackpressureWaits: hash?.backpressureWaits ?? 0,
            hashBackpressureMicros: hash?.backpressureWaitMicros ?? 0,
            usesIsolateWorker: hash?.usesWorker ?? true,
          ),
        );
      }

      if (overflowed) {
        if (resumable) {
          await _deleteQuietly(partFile!);
          await _deleteQuietly(metaFile!);
        } else {
          await _deleteQuietly(target);
        }
        _log('upload aborted: body exceeded maxUploadBytes=$maxUploadBytes');
        _reportRejected(request, UploadRejectReason.tooLarge);
        _writeError(
            request, HttpStatus.requestEntityTooLarge, 'upload too large');
        return;
      }

      if (streamFailed) {
        if (resumable) {
          await _preserveOrCleanPartial(
            partFile: partFile!,
            metaFile: metaFile!,
            senderFp: session.peer.fingerprint,
            meta: meta,
            keep: streamError == null,
          );
        } else {
          await _deleteQuietly(target);
        }
        _writeError(
          request,
          HttpStatus.internalServerError,
          streamError == null
              ? _kReceiveNotWritable
              : receiveFailureMessage(streamError!),
        );
        return;
      }

      if (meta.size >= 0 && totalReceived != meta.size) {
        if (resumable) {
          await _preserveOrCleanPartial(
            partFile: partFile!,
            metaFile: metaFile!,
            senderFp: session.peer.fingerprint,
            meta: meta,
            keep: totalReceived > 0 && totalReceived < meta.size,
          );
        } else {
          await _deleteQuietly(target);
        }
        _log('size mismatch: expected ${meta.size}, got $totalReceived');
        _reportRejected(request, UploadRejectReason.badRequest);
        _writeError(request, HttpStatus.badRequest, 'size mismatch');
        return;
      }

      final declaredSha = meta.sha256;
      final bool hasDeclaredSha =
          declaredSha != null && declaredSha.isNotEmpty;

      String receivedSha;
      if (hash != null) {
        try {
          receivedSha = await hash.finish();
        } on HashDigestUnavailable catch (error) {
          if (hasDeclaredSha) {
            final File fileToHash = resumable ? partFile! : target;
            _log('${error.reason} - re-hashing ${fileToHash.path} from disk');
            receivedSha = await _sha256FileOnIsolate(fileToHash.path);
          } else {
            _log('${error.reason} - no declared sha256, skipping disk re-hash');
            receivedSha = '';
          }
        }
      } else if (hasDeclaredSha) {
        receivedSha = await _sha256FileOnIsolate(partFile!.path);
      } else {
        receivedSha = '';
      }

      if (session.isCanceled) {
        if (resumable) {
          await _deleteQuietly(partFile!);
          await _deleteQuietly(metaFile!);
        } else {
          await _deleteQuietly(target);
        }
        await _writeAbortResponse(
          request,
          byReceiver: session.canceledByReceiver,
        );
        return;
      }

      if (hasDeclaredSha && !fingerprintsEqual(declaredSha, receivedSha)) {
        if (resumable) {
          await _deleteQuietly(partFile!);
          await _deleteQuietly(metaFile!);
        } else {
          await _deleteQuietly(target);
        }
        _log('sha256 mismatch for fileId=$fileId: declared=$declaredSha '
            'received=$receivedSha - file deleted, replying 400');
        _reportRejected(request, UploadRejectReason.badRequest);
        _writeError(request, HttpStatus.badRequest, 'sha256 mismatch');
        return;
      }

      if (resumable) {
        await _deleteQuietly(metaFile!);
        try {
          await _moveFileToTarget(partFile!, target);
        } on FileSystemException catch (error) {
          await _deleteQuietly(target);
          _log('upload failed moving partial to target: $error');
          _writeError(
            request,
            HttpStatus.internalServerError,
            receiveFailureMessage(error),
          );
          return;
        }
      }

      pending.completed = true;
      uploadSucceeded = true;
      session.activeFileBytes.remove(fileId);
      session.completedFiles += 1;
      session.completedBytes += totalReceived;

      final String savedRelative =
          p.relative(target.path, from: root.path).replaceAll(r'\', '/');
      final String? folderName = session.folder?.name;
      final int declaredFiles =
          session.files.length > 1 ? session.files.length : 0;
      final record = ReceivedFile(
        fileId: fileId,
        fileName: p.basename(target.path),
        savedPath: target.path,
        size: totalReceived,
        sha256: receivedSha,
        sha256Matched: true,
        sender: session.peer,
        sessionId: session.id,
        folderName: folderName,
        folderFiles:
            folderName == null ? declaredFiles : (session.folder?.count ?? 0),
        relativePath:
            (folderName == null || savedRelative.isEmpty) ? null : savedRelative,
      );
      _log('RECEIVED fileId=$fileId name=${record.fileName} bytes=$totalReceived '
          'sha256=$receivedSha shaMatch=${record.sha256Matched}'
          '${folderName == null ? '' : ' folder="$folderName" '
              'path="${record.relativePath}"'}');
      onUploadFinished?.call(record);
      if (session.completedFiles >= session.files.length) {
        _notifySessionEnded(session, completed: true);
      }

      _writeJson(
        request,
        HttpStatus.ok,
        encodeFrame(
            kFramePutReply, <String, dynamic>{'received': totalReceived}),
      );
    } finally {
      await hash?.dispose();
      if (partialKey != null) {
        _activePartialKeys.remove(partialKey);
      }
      _reservedTargetPaths.remove(reservedTargetKey);
      if (!uploadSucceeded) {
        session.activeFileBytes.remove(fileId);
      }
      if (!uploadSucceeded && !keepSessionAlive && session.activeUploads <= 1) {
        _notifySessionEnded(session, completed: false);
      }
    }
  }

  /// `GET /resume?session=&file=` — returns the verified byte offset the
  /// receiver currently holds for `fileId`.
  Future<void> _handleResume(HttpRequest request) async {
    final query = request.uri.queryParameters;
    final sessionId = query['session'];
    final fileId = query['file'];
    if (sessionId == null || fileId == null) {
      _writeError(request, HttpStatus.badRequest, 'missing session or file');
      return;
    }
    final session = _sessions[sessionId];
    if (session == null) {
      _writeError(request, HttpStatus.forbidden, 'unknown session');
      return;
    }
    final pending = session.files[fileId];
    if (pending == null) {
      _writeError(request, HttpStatus.notFound, 'unknown file');
      return;
    }
    session.lastActivityAt = _now();
    _touchPeer(request, session.peer);

    final int currentOffset;
    if (pending.completed) {
      currentOffset = pending.meta.size >= 0 ? pending.meta.size : 0;
    } else if (pending.resumable) {
      currentOffset = await _readValidPartialOffset(
        senderFp: session.peer.fingerprint,
        meta: pending.meta,
      );
    } else {
      currentOffset = 0;
    }
    _writeJson(
      request,
      HttpStatus.ok,
      encodeFrame(kFrameResumeReply, <String, dynamic>{
        'offset': currentOffset,
      }),
    );
  }

  Future<void> _handleCancel(HttpRequest request) async {
    final sessionId = request.uri.queryParameters['session'];
    final _UploadSession? removed =
        sessionId == null ? null : _sessions.remove(sessionId);
    if (removed != null) {
      removed.canceledBySender = true;
      removed.abortAll();
      await _deleteNonActiveSessionPartials(removed);
      _log('session $sessionId cancelled');
      _notifySessionEnded(removed, completed: false);
    }
    _writeJson(
      request,
      HttpStatus.ok,
      encodeFrame(kFrameAck, <String, dynamic>{}),
    );
  }

  Future<void> _handleFinish(HttpRequest request) async {
    final Map<String, dynamic>? body = await _readJsonBody(request);
    final String? querySession = request.uri.queryParameters['session'];
    final String sessionId = (querySession != null && querySession.isNotEmpty)
        ? querySession
        : ((body?['session'] as String?) ?? '');
    final _UploadSession? removed =
        sessionId.isEmpty ? null : _sessions.remove(sessionId);
    if (removed != null) {
      _log('session $sessionId finished '
          '(${removed.completedFiles}/${removed.totalFiles})');
      _notifySessionEnded(removed, completed: true);
      onBatchFinished?.call(
        sessionId,
        completedFiles: removed.completedFiles,
        declaredFiles: removed.totalFiles,
      );
    }
    _writeJson(
      request,
      HttpStatus.ok,
      encodeFrame(kFrameAck, <String, dynamic>{'session': sessionId}),
    );
  }

  void _emitInboundProgress({
    required _UploadSession session,
    required FileMetadata meta,
    required _PendingUpload pending,
    required String fileId,
    required int fileBytesReceived,
    required InboundTransferPhase phase,
    required double bytesPerSecond,
  }) {
    final callback = onInboundProgress;
    if (callback == null) {
      return;
    }
    callback(
      InboundTransferUpdate(
        sessionId: session.id,
        sender: session.peer,
        fileId: fileId,
        fileName: meta.fileName,
        mimeType: meta.fileType,
        fileSize: meta.size,
        fileBytesReceived: fileBytesReceived,
        completedFiles: session.completedFiles,
        totalFiles: session.totalFiles,
        completedBytes: session.completedBytes,
        totalBytes: session.totalBytes,
        phase: phase,
        bytesPerSecond: bytesPerSecond < 0 ? 0 : bytesPerSecond,
        folder: session.folder,
        relativePath: pending.relativePath,
        sessionBytesReceived: session.completedBytes + session.activeBytesSum,
      ),
    );
  }

  void _notifySessionEnded(_UploadSession session, {required bool completed}) {
    if (!session.progressEmitted || session.endedNotified) {
      return;
    }
    session.endedNotified = true;
    onInboundSessionEnded?.call(session.id, completed: completed);
  }

  /// Reports [peer] as freshly seen through [onPeerSeen].
  ///
  /// This is the receiver half of the "a live TCP exchange counts as liveness"
  /// rule (docs/13 §4): the app wires [onPeerSeen] into the same registry the
  /// UDP announcements feed, so an in-flight upload keeps the sender online even
  /// when multicast is momentarily lost. A missing callback or an empty source
  /// address is a quiet no-op (nothing to report).
  void _touchPeer(HttpRequest request, DeviceInfo peer) {
    final callback = onPeerSeen;
    if (callback == null) {
      return;
    }
    final address = request.connectionInfo?.remoteAddress.address ?? '';
    if (address.isEmpty) {
      return;
    }
    callback(peer, address);
  }

  /// R-SEC-2 (docs/13 §5.2): within a session the claimed `peer.fp` must not
  /// change — the identity in a `prepare`/`text` frame must equal the one the
  /// same source address used in its `hello`.
  ///
  /// Returns `false` (allow) when there is no baseline: the receiver cannot
  /// authenticate a caller on its own (R-SEC-3), so a first contact with no
  /// prior hello is permitted and only an *inconsistent* repeat is rejected.
  bool _identityMismatch(HttpRequest request, DeviceInfo peer) {
    final address = request.connectionInfo?.remoteAddress.address ?? '';
    if (address.isEmpty) {
      return false;
    }
    final known = _peersByAddress[address];
    if (known == null ||
        known.fingerprint.isEmpty ||
        peer.fingerprint.isEmpty ||
        fingerprintsEqual(known.fingerprint, peer.fingerprint)) {
      return false;
    }
    _log('R-SEC-2 reject: $address was ${known.fingerprint} but the frame '
        'claims ${peer.fingerprint}');
    return true;
  }

  // --- Resumable partial staging helpers ------------------------------------

  Directory _resolvePartialDirectoryForNonNull(Directory baseDir) {
    final Directory? configured = partialDirectory;
    if (configured != null) {
      return configured;
    }
    return Directory(p.join(baseDir.path, '.overhop_partials'));
  }

  Directory? _resolvePartialDirectoryFor(Directory? baseDir) =>
      baseDir == null ? null : _resolvePartialDirectoryForNonNull(baseDir);

  Directory? _resolvePartialDirectory() =>
      _resolvePartialDirectoryFor(saveDirectory);

  Iterable<Directory> _sessionPartialDirectories(_UploadSession session) {
    final Set<String> paths = <String>{...session.partialDirectoryPaths};
    final Directory? current = _resolvePartialDirectory();
    if (current != null) {
      paths.add(p.normalize(current.path));
    }
    return paths.map(Directory.new);
  }

  String _partialKey(String senderFp, String fileId) =>
      sha256HexOfString('${normalizeFingerprint(senderFp)}|$fileId')
          .substring(0, 32);

  bool _sha256Matches(String? a, String? b) {
    final String na = normalizeFingerprint(a ?? '');
    final String nb = normalizeFingerprint(b ?? '');
    if (na.isEmpty && nb.isEmpty) {
      return true;
    }
    return na.isNotEmpty && na == nb;
  }

  Future<void> _writePartialMeta({
    required File metaFile,
    required String senderFp,
    required FileMetadata meta,
  }) async {
    final Map<String, dynamic> payload = <String, dynamic>{
      'senderFp': normalizeFingerprint(senderFp),
      'fileId': meta.id,
      'size': meta.size,
      'sha256': normalizeFingerprint(meta.sha256 ?? ''),
      'updatedAt': _now().toUtc().toIso8601String(),
    };
    await metaFile.writeAsString(jsonEncode(payload), flush: true);
  }

  Future<_PartialMeta?> _readPartialMeta(File metaFile) async {
    try {
      if (!await metaFile.exists()) {
        return null;
      }
      final Object? decoded = jsonDecode(await metaFile.readAsString());
      if (decoded is! Map) {
        return null;
      }
      final String senderFp = (decoded['senderFp'] as String?) ?? '';
      final String fileId = (decoded['fileId'] as String?) ?? '';
      final Object? rawSize = decoded['size'];
      final int? size = rawSize is num ? rawSize.toInt() : null;
      final String sha256 = (decoded['sha256'] as String?) ?? '';
      final Object? rawUpdatedAt = decoded['updatedAt'];
      DateTime? updatedAt;
      if (rawUpdatedAt is String) {
        updatedAt = DateTime.tryParse(rawUpdatedAt);
      } else if (rawUpdatedAt is num) {
        updatedAt = DateTime.fromMillisecondsSinceEpoch(
          rawUpdatedAt.toInt(),
          isUtc: true,
        );
      }
      if (size == null || updatedAt == null) {
        return null;
      }
      return _PartialMeta(
        senderFp: senderFp,
        fileId: fileId,
        size: size,
        sha256: sha256,
        updatedAt: updatedAt,
      );
    } on FileSystemException {
      return null;
    } on FormatException {
      return null;
    }
  }

  Future<int> _readValidPartialOffset({
    required String senderFp,
    required FileMetadata meta,
  }) async {
    if (meta.size <= 0 || meta.size < minResumeBytes) {
      return 0;
    }
    final Directory? partialDir = _resolvePartialDirectory();
    if (partialDir == null || !await partialDir.exists()) {
      return 0;
    }
    final String key = _partialKey(senderFp, meta.id);
    final File metaFile = File(p.join(partialDir.path, '$key.meta.json'));
    final File partFile = File(p.join(partialDir.path, '$key.part'));
    final _PartialMeta? saved = await _readPartialMeta(metaFile);
    if (saved == null) {
      return 0;
    }
    if (_now().toUtc().difference(saved.updatedAt.toUtc()) > partialTtl) {
      if (!_activePartialKeys.contains(key)) {
        await _deleteQuietly(partFile);
        await _deleteQuietly(metaFile);
      }
      return 0;
    }
    if (normalizeFingerprint(saved.senderFp) !=
            normalizeFingerprint(senderFp) ||
        saved.fileId != meta.id ||
        saved.size != meta.size ||
        !_sha256Matches(saved.sha256, meta.sha256)) {
      return 0;
    }
    try {
      if (!await partFile.exists()) {
        return 0;
      }
      final int partLen = await partFile.length();
      if (partLen > 0 && partLen < meta.size) {
        return partLen;
      }
      return 0;
    } on FileSystemException {
      return 0;
    }
  }

  Future<_PartialValidation> _validatePartialForResume({
    required File metaFile,
    required File partFile,
    required String senderFp,
    required FileMetadata meta,
    required int offset,
  }) async {
    final _PartialMeta? saved = await _readPartialMeta(metaFile);
    if (saved == null) {
      return const _PartialValidation(valid: false, partLength: 0);
    }
    if (_now().toUtc().difference(saved.updatedAt.toUtc()) > partialTtl) {
      return const _PartialValidation(valid: false, partLength: 0);
    }
    if (normalizeFingerprint(saved.senderFp) !=
            normalizeFingerprint(senderFp) ||
        saved.fileId != meta.id ||
        saved.size != meta.size ||
        !_sha256Matches(saved.sha256, meta.sha256)) {
      return const _PartialValidation(valid: false, partLength: 0);
    }
    try {
      if (!await partFile.exists()) {
        return const _PartialValidation(valid: false, partLength: 0);
      }
      final int partLen = await partFile.length();
      if (partLen < offset) {
        return _PartialValidation(valid: false, partLength: partLen);
      }
      return _PartialValidation(valid: true, partLength: partLen);
    } on FileSystemException {
      return const _PartialValidation(valid: false, partLength: 0);
    }
  }

  Future<void> _preserveOrCleanPartial({
    required File partFile,
    required File metaFile,
    required String senderFp,
    required FileMetadata meta,
    required bool keep,
  }) async {
    if (!keep) {
      await _deleteQuietly(partFile);
      await _deleteQuietly(metaFile);
      return;
    }
    try {
      if (await partFile.exists()) {
        final int partLen = await partFile.length();
        if (partLen > 0 && (meta.size < 0 || partLen < meta.size)) {
          await _writePartialMeta(
            metaFile: metaFile,
            senderFp: senderFp,
            meta: meta,
          );
          await _evictPartialsOverCap(partialDir: partFile.parent);
          return;
        }
      }
    } on FileSystemException {
      // Fall through to cleanup.
    }
    await _deleteQuietly(partFile);
    await _deleteQuietly(metaFile);
  }

  Future<void> _moveFileToTarget(File source, File target) async {
    try {
      await source.rename(target.path);
    } on FileSystemException {
      // Cross-volume rename fallback: stream copy then delete source.
      final IOSink out = target.openWrite();
      try {
        await out.addStream(source.openRead());
        await out.flush();
      } finally {
        await out.close();
      }
      await _deleteQuietly(source);
    }
  }

  Future<void> _cleanupPartials({bool force = false}) async {
    final DateTime now = _now();
    final Duration throttle = partialTtl < _kPartialCleanupInterval
        ? partialTtl
        : _kPartialCleanupInterval;
    if (!force &&
        _lastPartialCleanupAt != null &&
        now.difference(_lastPartialCleanupAt!) < throttle) {
      return;
    }
    _lastPartialCleanupAt = now;

    final Directory? partialDir = _resolvePartialDirectory();
    if (partialDir == null || !await partialDir.exists()) {
      return;
    }

    final DateTime nowUtc = now.toUtc();
    final List<_PartialEntry> retained = <_PartialEntry>[];
    final Set<String> seenPartKeys = <String>{};
    final List<File> orphanMetaFiles = <File>[];

    try {
      await for (final FileSystemEntity entity in partialDir.list()) {
        if (entity is! File) {
          continue;
        }
        final String name = p.basename(entity.path);
        if (name.endsWith('.part')) {
          final String key = name.substring(0, name.length - '.part'.length);
          seenPartKeys.add(key);
          if (_activePartialKeys.contains(key)) {
            continue;
          }
          final File metaFile =
              File(p.join(partialDir.path, '$key.meta.json'));
          final _PartialMeta? saved = await _readPartialMeta(metaFile);
          DateTime updatedAt;
          int size;
          try {
            final FileStat stat = await entity.stat();
            size = stat.size;
            updatedAt = saved?.updatedAt.toUtc() ?? stat.modified.toUtc();
          } on FileSystemException {
            continue;
          }
          if (saved == null || nowUtc.difference(updatedAt) > partialTtl) {
            await _deleteQuietly(entity);
            await _deleteQuietly(metaFile);
            continue;
          }
          retained.add(_PartialEntry(
            key: key,
            partFile: entity,
            metaFile: metaFile,
            size: size,
            updatedAt: updatedAt,
          ));
        } else if (name.endsWith('.meta.json')) {
          orphanMetaFiles.add(entity);
        }
      }
    } on FileSystemException {
      return;
    }

    for (final File metaFile in orphanMetaFiles) {
      final String name = p.basename(metaFile.path);
      final String key = name.substring(0, name.length - '.meta.json'.length);
      if (!seenPartKeys.contains(key) && !_activePartialKeys.contains(key)) {
        await _deleteQuietly(metaFile);
      }
    }

    await _evictRetainedOverCap(retained);
  }

  Future<void> _evictPartialsOverCap({Directory? partialDir}) async {
    final Directory? resolvedDir = partialDir ?? _resolvePartialDirectory();
    if (resolvedDir == null || !await resolvedDir.exists()) {
      return;
    }
    final List<_PartialEntry> entries = <_PartialEntry>[];
    try {
      await for (final FileSystemEntity entity in resolvedDir.list()) {
        if (entity is! File) {
          continue;
        }
        final String name = p.basename(entity.path);
        if (!name.endsWith('.part')) {
          continue;
        }
        final String key = name.substring(0, name.length - '.part'.length);
        final File metaFile =
            File(p.join(resolvedDir.path, '$key.meta.json'));
        final _PartialMeta? saved = await _readPartialMeta(metaFile);
        try {
          final FileStat stat = await entity.stat();
          entries.add(_PartialEntry(
            key: key,
            partFile: entity,
            metaFile: metaFile,
            size: stat.size,
            updatedAt: saved?.updatedAt.toUtc() ?? stat.modified.toUtc(),
          ));
        } on FileSystemException {
          continue;
        }
      }
    } on FileSystemException {
      return;
    }
    await _evictRetainedOverCap(entries);
  }

  /// Pure eviction policy used by [_evictRetainedOverCap].
  ///
  /// Returns partial keys to evict in oldest-first order. When
  /// [maxPartialCacheBytes] is at least [kDefaultMaxPartialCacheBytes], at
  /// least the single newest non-expired partial is always preserved even if it
  /// alone exceeds [maxPartialCacheBytes] (e.g. an interrupted 80 GiB partial);
  /// older partials are still evicted once more than one partial exists.
  /// Explicit smaller caps keep strict cap eviction.
  static List<String> selectPartialKeysToEvict(
    List<({String key, int size, DateTime updatedAt})> entries, {
    required int maxPartialCacheBytes,
    Set<String> activeKeys = const <String>{},
  }) {
    var totalBytes = 0;
    for (final entry in entries) {
      totalBytes += entry.size;
    }
    if (totalBytes <= maxPartialCacheBytes) {
      return const <String>[];
    }
    final bool preserveNewest =
        maxPartialCacheBytes >= kDefaultMaxPartialCacheBytes;
    if (preserveNewest && entries.length <= 1) {
      return const <String>[];
    }
    final List<({String key, int size, DateTime updatedAt})> sorted =
        List<({String key, int size, DateTime updatedAt})>.of(entries)
          ..sort((a, b) => a.updatedAt.compareTo(b.updatedAt));
    final List<String> evict = <String>[];
    for (int i = 0; i < sorted.length; i++) {
      if (totalBytes <= maxPartialCacheBytes) {
        break;
      }
      if (preserveNewest && i == sorted.length - 1) {
        break;
      }
      final entry = sorted[i];
      if (activeKeys.contains(entry.key)) {
        continue;
      }
      evict.add(entry.key);
      totalBytes -= entry.size;
    }
    return evict;
  }

  Future<void> _evictRetainedOverCap(List<_PartialEntry> entries) async {
    final List<String> toEvict = selectPartialKeysToEvict(
      <({String key, int size, DateTime updatedAt})>[
        for (final _PartialEntry entry in entries)
          (key: entry.key, size: entry.size, updatedAt: entry.updatedAt),
      ],
      maxPartialCacheBytes: maxPartialCacheBytes,
      activeKeys: _activePartialKeys,
    );
    if (toEvict.isEmpty) {
      return;
    }
    final Map<String, _PartialEntry> byKey = <String, _PartialEntry>{
      for (final _PartialEntry entry in entries) entry.key: entry,
    };
    for (final String key in toEvict) {
      final _PartialEntry? entry = byKey[key];
      if (entry == null) {
        continue;
      }
      await _deleteQuietly(entry.partFile);
      await _deleteQuietly(entry.metaFile);
    }
  }

  Future<void> _deleteNonActiveSessionPartials(_UploadSession session) async {
    for (final Directory partialDir in _sessionPartialDirectories(session)) {
      if (!await partialDir.exists()) {
        continue;
      }
      for (final MapEntry<String, _PendingUpload> entry
          in session.files.entries) {
        if (entry.value.completed) {
          continue;
        }
        final String key = _partialKey(session.peer.fingerprint, entry.key);
        if (_activePartialKeys.contains(key)) {
          continue;
        }
        await _deleteQuietly(File(p.join(partialDir.path, '$key.part')));
        await _deleteQuietly(File(p.join(partialDir.path, '$key.meta.json')));
      }
    }
  }

  void _deleteNonActiveSessionPartialsSync(_UploadSession session) {
    for (final Directory partialDir in _sessionPartialDirectories(session)) {
      if (!partialDir.existsSync()) {
        continue;
      }
      for (final MapEntry<String, _PendingUpload> entry
          in session.files.entries) {
        if (entry.value.completed) {
          continue;
        }
        final String key = _partialKey(session.peer.fingerprint, entry.key);
        if (_activePartialKeys.contains(key)) {
          continue;
        }
        _deleteQuietlySync(File(p.join(partialDir.path, '$key.part')));
        _deleteQuietlySync(File(p.join(partialDir.path, '$key.meta.json')));
      }
    }
  }

  void _deleteQuietlySync(File file) {
    try {
      if (file.existsSync()) {
        file.deleteSync();
      }
    } on FileSystemException {
      // Best effort cleanup; ignore.
    }
  }

  Future<void> _deleteQuietly(File file) async {
    try {
      if (await file.exists()) {
        await file.delete();
      }
    } on FileSystemException {
      // Best effort cleanup; ignore.
    }
  }

  /// Rejects a request with [status], first draining any unread request body.
  ///
  /// Draining matters because a client that has already started streaming its
  /// file would otherwise see the connection reset instead of our response.
  ///
  /// When [reason] is given the refusal is also reported to [onUploadRejected]
  /// so the local UI can show a trace; purely internal failures pass `null`.
  Future<void> _reject(
    HttpRequest request,
    int status, [
    UploadRejectReason? reason,
  ]) async {
    if (reason != null) {
      _reportRejected(request, reason);
    }
    await _drainQuietly(request);
    _writeError(request, status, reason?.name ?? 'request rejected');
  }

  /// Resolves the sender of [request] by socket address and reports [reason] to
  /// [onUploadRejected]. Does nothing when no callback is wired.
  void _reportRejected(HttpRequest request, UploadRejectReason reason) {
    final callback = onUploadRejected;
    if (callback == null) {
      return;
    }
    final address = request.connectionInfo?.remoteAddress.address ?? '';
    callback(address.isEmpty ? null : _peersByAddress[address], reason);
  }

  Future<void> _drainQuietly(HttpRequest request) async {
    try {
      await request.drain<void>();
    } on Exception catch (error) {
      // The request is being rejected anyway; a broken stream changes nothing.
      _log('drain error while rejecting request: $error');
    }
  }

  Future<Map<String, dynamic>?> _readJsonBody(HttpRequest request) async {
    const maxBytes = 8 * 1024 * 1024;
    final builder = BytesBuilder(copy: false);
    var total = 0;
    await for (final chunk in request) {
      total += chunk.length;
      if (total > maxBytes) {
        return null;
      }
      builder.add(chunk);
    }
    if (total == 0) {
      return null;
    }
    try {
      final decoded = jsonDecode(utf8.decode(builder.takeBytes()));
      if (decoded is Map) {
        return Map<String, dynamic>.from(decoded);
      }
    } on FormatException {
      return null;
    }
    return null;
  }

  String _randomHex(int byteCount) {
    final bytes = Uint8List(byteCount);
    for (var index = 0; index < byteCount; index++) {
      bytes[index] = _random.nextInt(256);
    }
    return bytesToHex(bytes).toLowerCase();
  }

  void _writeJson(
    HttpRequest request,
    int status,
    Object body, {
    bool closeConnection = false,
  }) {
    try {
      final bytes = utf8.encode(jsonEncode(body));
      request.response.statusCode = status;
      if (closeConnection) {
        request.response.persistentConnection = false;
      }
      request.response.headers.contentType =
          ContentType('application', 'json', charset: 'utf-8');
      request.response.contentLength = bytes.length;
      request.response.add(bytes);
      unawaited(request.response.close().catchError((Object _) {}));
    } catch (_) {
      // Socket may already be closed (e.g. client dropped during cancel).
    }
  }

  /// Writes the unified error body (`{v, t:"error", code, message}`) for any
  /// non-2xx response.
  void _writeError(HttpRequest request, int status, String message) {
    _writeErrorCode(request, status, status, message);
  }

  void _writeErrorCode(
    HttpRequest request,
    int status,
    Object code,
    String message, {
    bool closeConnection = false,
  }) {
    _writeJson(
      request,
      status,
      encodeFrame(kFrameError, <String, dynamic>{
        'code': code,
        'message': message,
      }),
      closeConnection: closeConnection,
    );
  }

  Future<void> _writeAbortResponse(
    HttpRequest request, {
    required bool byReceiver,
    StreamSubscription<Uint8List>? subscription,
  }) async {
    try {
      final bytes = utf8.encode(jsonEncode(
        encodeFrame(kFrameError, <String, dynamic>{
          'code': byReceiver ? 'canceled_by_receiver' : 'canceled',
          'message': byReceiver ? 'receiver canceled' : 'session canceled',
        }),
      ));
      request.response.statusCode = HttpStatus.conflict;
      request.response.persistentConnection = false;
      request.response.headers.contentType =
          ContentType('application', 'json', charset: 'utf-8');
      request.response.contentLength = bytes.length;
      request.response.add(bytes);
      // Flush the 409 immediately so clients reading asynchronously observe it
      // right away, then briefly discard any in-flight bytes before closing so
      // clients waiting for request completion (e.g. dart:io HttpClient) read
      // the 409 cleanly instead of seeing a Windows TCP RST (10054).
      await request.response.flush();
      if (subscription != null) {
        final Completer<void> drained = Completer<void>();
        subscription.onData((Uint8List _) {});
        subscription.onError((Object _) {
          if (!drained.isCompleted) {
            drained.complete();
          }
        });
        subscription.onDone(() {
          if (!drained.isCompleted) {
            drained.complete();
          }
        });
        while (subscription.isPaused) {
          subscription.resume();
        }
        await Future.any<void>(<Future<void>>[
          drained.future,
          Future<void>.delayed(const Duration(milliseconds: 500)),
        ]);
        unawaited(subscription.cancel().catchError((Object _) {}));
      }
      await request.response.close();
    } catch (_) {
      unawaited(subscription?.cancel().catchError((Object _) {}));
    }
  }

  void _writeEmpty(HttpRequest request, int status) {
    request.response.statusCode = status;
    request.response.contentLength = 0;
    request.response.close();
  }

  void _log(String message) {
    onLog?.call(message);
  }
}

/// An in-flight `prepare` session and its per-file pending uploads.
class _UploadSession {
  _UploadSession({
    required this.id,
    required this.peer,
    required this.lastActivityAt,
    required this.totalBytes,
    required this.totalFiles,
    this.folder,
  });

  final String id;
  final DeviceInfo peer;

  /// When this session was last demonstrably in use (0.2.41).
  ///
  /// Set at `prepare` time, refreshed when a `/put` is accepted and again when it
  /// finishes. Only [_sweepIdleSessions] reads it, and only when
  /// [activeUploads] is zero.
  DateTime lastActivityAt;

  /// How many `/put` requests are streaming into this session **right now**.
  ///
  /// This, not a timestamp, is the safety key of the idle sweep: one large file
  /// can stream for minutes without any *new* request arriving, so an
  /// activity-time-only rule would delete the session out from under it.
  /// Incremented when a `put` is about to stream, decremented in its `finally`.
  int activeUploads = 0;

  /// Number of files in this session that have finished verification.
  int completedFiles = 0;

  /// Cumulative bytes received across files already completed in this session.
  int completedBytes = 0;

  /// Total declared bytes across all files in this session, or `-1` if unknown.
  final int totalBytes;

  /// Total files expected in this session (`max(files.length, folder?.count ?? 0)`).
  final int totalFiles;

  /// Whether at least one inbound progress update was emitted for this session.
  bool progressEmitted = false;

  /// Guards against emitting [PeerServer.onInboundSessionEnded] more than once.
  bool endedNotified = false;

  /// Set when the receiver explicitly canceled this session via
  /// [PeerServer.cancelSession].
  bool canceledByReceiver = false;

  /// Set when the sender canceled this session via `POST /cancel`.
  bool canceledBySender = false;

  bool get isCanceled => canceledByReceiver || canceledBySender;

  /// Per-file bytes currently received (including any resumed offset) for
  /// active in-flight uploads in this session.
  final Map<String, int> activeFileBytes = <String, int>{};

  int get activeBytesSum =>
      activeFileBytes.values.fold<int>(0, (int a, int b) => a + b);

  final List<void Function()> _abortCallbacks = <void Function()>[];

  void registerAbort(void Function() callback) {
    _abortCallbacks.add(callback);
  }

  void unregisterAbort(void Function() callback) {
    _abortCallbacks.remove(callback);
  }

  void abortAll() {
    for (final void Function() cb in List<void Function()>.of(_abortCallbacks)) {
      cb();
    }
  }

  /// The folder this whole session belongs to, with its name **already
  /// sanitised** at `prepare` time; `null` for a plain, flat transfer.
  ///
  /// Kept on the session rather than re-derived per file because one `prepare`
  /// *is* one folder: every file in it shares this root, which is also the
  /// aggregation key the store uses to rebuild a single message (`docs/22` §4.2).
  final FolderDescriptor? folder;

  /// Normalised paths of partial staging directories ever used by this session,
  /// so cleanup still finds and removes `.part`/`.meta.json` files even if
  /// [PeerServer.saveDirectory] changes before cancellation.
  final Set<String> partialDirectoryPaths = <String>{};

  final Map<String, _PendingUpload> files = <String, _PendingUpload>{};
}

/// One declared file awaiting (or done) upload, with its one-time token.
class _PendingUpload {
  _PendingUpload({
    required this.meta,
    required this.token,
    this.relativePath,
    this.resumable = false,
    this.initialOffset = 0,
  });

  final FileMetadata meta;
  final String token;

  /// Relative path normalised at `prepare` time — `/` separated, no `..`, no
  /// absolute form, ≤ 8 segments, ≤ 180 characters — or `null` for "write
  /// straight into the session root".
  ///
  /// Held here rather than written back into [meta] because `FileMetadata`
  /// cannot express "clear this optional field" (`copyWith` treats `null` as
  /// "keep"), and a flat file must stay `null` rather than becoming `''`.
  final String? relativePath;

  /// Whether this file uses resumable `.part` staging (`size >= minResumeBytes`).
  final bool resumable;

  /// Initial byte offset reported to the sender during `/prepare`.
  final int initialOffset;

  bool inFlight = false;
  bool completed = false;
}

class _PartialMeta {
  const _PartialMeta({
    required this.senderFp,
    required this.fileId,
    required this.size,
    required this.sha256,
    required this.updatedAt,
  });

  final String senderFp;
  final String fileId;
  final int size;
  final String sha256;
  final DateTime updatedAt;
}

class _PartialValidation {
  const _PartialValidation({required this.valid, required this.partLength});

  final bool valid;
  final int partLength;
}

class _PartialEntry {
  const _PartialEntry({
    required this.key,
    required this.partFile,
    required this.metaFile,
    required this.size,
    required this.updatedAt,
  });

  final String key;
  final File partFile;
  final File metaFile;
  final int size;
  final DateTime updatedAt;
}

/// Runs [sha256FileHex] on a worker isolate without capturing any enclosing
/// method context (only the sendable [filePath] string crosses the boundary).
Future<String> _sha256FileOnIsolate(String filePath) =>
    Isolate.run(() => sha256FileHex(File(filePath)));

/// Fixed wording for a failed inbound write (`docs/22` §4.3).
///
/// These strings travel to the **sender** — `upload` raises, the orchestrator
/// stores it in `transfers.error`, and the failing bubble shows it — so they
/// must be user-facing sentences. Never an OS error and never a local path.
const String _kReceiveNoSpace = '接收入站文件失败：磁盘空间不足';
const String _kReceiveTooLong = '接收入站文件失败：路径过长';
const String _kReceiveNotWritable = '接收入站文件失败：目标位置不可写';

/// Maps a [FileSystemException] onto one of the three fixed sentences above.
///
/// Matching on both the numeric OS code and the message text: the codes are
/// POSIX `ENOSPC`/`ENAMETOOLONG` and the Windows `ERROR_DISK_FULL` /
/// `ERROR_HANDLE_DISK_FULL` / `ERROR_FILENAME_EXCED_RANGE`, and whichever layer
/// reports it (Dart, or the OS through Dart) is not worth depending on.
String receiveFailureMessage(FileSystemException error) {
  final int code = error.osError?.errorCode ?? 0;
  final String detail = (error.osError?.message ?? '').toLowerCase();
  if (code == 28 || // ENOSPC
      code == 112 || // ERROR_DISK_FULL / ERROR_HANDLE_DISK_FULL
      detail.contains('no space') ||
      detail.contains('disk full')) {
    return _kReceiveNoSpace;
  }
  if (code == 36 || // ENAMETOOLONG
      code == 206 || // ERROR_FILENAME_EXCED_RANGE
      detail.contains('too long') ||
      detail.contains('name too long')) {
    return _kReceiveTooLong;
  }
  return _kReceiveNotWritable;
}
