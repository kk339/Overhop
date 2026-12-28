/// HTTPS client for the Overhop endpoints, with certificate pinning.
///
/// The Dart method names (`register`, `prepareUpload`, `upload`, `cancel`) are
/// kept from the LocalSend-shaped era so `cli/` and `app/` need no change; only
/// the paths and the JSON frames differ (design `docs/13`).
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../identity/device_certificate.dart';
import '../protocol/constants.dart';
import '../protocol/device_info.dart';
import '../protocol/transfer.dart';
import '../security/fingerprint.dart';

/// Thrown when a peer responds with an unexpected status code, or when a frame
/// is rejected (e.g. an identity mismatch, R-SEC-1).
class PeerHttpException implements Exception {
  PeerHttpException(this.statusCode, this.message, [this.body = '']);

  /// HTTP status returned by the peer (or the response's status when the body
  /// was rejected after a `200`).
  final int statusCode;

  /// Human readable description.
  final String message;

  /// Raw response body, when any.
  final String body;

  @override
  String toString() =>
      'PeerHttpException($statusCode): $message${body.isEmpty ? '' : ' - $body'}';
}

/// HTTPS client for the Overhop endpoints.
///
/// Certificate pinning is enforced in HTTPS mode: the client only accepts a
/// peer whose certificate DER SHA-256 equals [expectedFingerprint] (compared
/// case-insensitively). When no fingerprint is known the client fails closed
/// unless [allowUnknownCertificate] is explicitly enabled for a discovery
/// probe (trust-on-first-use).
class PeerClient {
  PeerClient({
    required this.host,
    required this.port,
    this.expectedFingerprint,
    this.scheme = ProtocolScheme.https,
    this.allowUnknownCertificate = false,
    this.certificate,
    this.onCertificateSeen,
    this.onLog,
  }) {
    // Present our own identity as the TLS **client** certificate.
    //
    // LocalSend HTTPS is mutual TLS: the receiver asks for a client certificate
    // and, against a strict peer, a bare `HttpClient()` makes the handshake
    // abort with `TLSV1_ALERT_CERTIFICATE_REQUIRED` because we never sent one.
    // Passing a context that carries our certificate chain + private key makes
    // the handshake complete. When [certificate] is null the context is null
    // too, which keeps the old behaviour (plain HTTP, or a discovery probe that
    // deliberately dials without an identity).
    _client = HttpClient(context: certificate?.toSecurityContext())
      ..connectionTimeout = const Duration(seconds: 10)
      ..idleTimeout = const Duration(seconds: 15)
      ..maxConnectionsPerHost = 4
      ..userAgent = 'overhop/0.1'
      ..findProxy = _directProxy;
    if (scheme == ProtocolScheme.https) {
      _client.badCertificateCallback = _verifyPeer;
    }
  }

  /// LAN traffic must never be routed through a proxy.
  ///
  /// dart:io's [HttpClient] default honours `http_proxy` / `https_proxy` from
  /// the environment. For a LAN transfer that is wrong twice over: the file
  /// would be silently relayed through a third party (this project's hard
  /// constraint is no third-party relay), and when the proxy cannot reach a
  /// private address the failure surfaces as a misleading
  /// "Proxy failed to establish tunnel (502 Bad Gateway)" instead of a plain
  /// connection error.
  static String _directProxy(Uri uri) => 'DIRECT';

  /// Peer host (IP or name).
  final String host;

  /// Peer TCP port.
  final int port;

  /// Expected certificate fingerprint (compared case-insensitively).
  final String? expectedFingerprint;

  /// Transport scheme.
  final ProtocolScheme scheme;

  /// When true, an unknown certificate is accepted and its fingerprint is
  /// reported via [onCertificateSeen] (trust-on-first-use). Only meant for the
  /// subnet-scan bootstrap, never for a real transfer.
  final bool allowUnknownCertificate;

  /// Our own TLS identity, presented to the peer as the **client** certificate.
  ///
  /// Real transfers and the post-discovery `register` back-dial must pass the
  /// local identity here; only the subnet-scan probe leaves it `null` on purpose
  /// (it dials strangers it has not authenticated yet).
  final DeviceCertificate? certificate;

  /// Invoked with the observed fingerprint before the accept/reject decision.
  final void Function(String actualFingerprint)? onCertificateSeen;

  /// Optional diagnostic sink. When `null` the client stays silent.
  final void Function(String message)? onLog;

  late final HttpClient _client;
  final Set<Socket> _activeUploadSockets = <Socket>{};

  /// Whether the last TLS handshake was pinned (as opposed to TOFU-accepted).
  bool pinnedAccept = false;

  String? _observedFingerprint;

  /// SHA-256 of the certificate DER **actually presented during the last TLS
  /// handshake**, uppercase hex, or `null` when no handshake has happened yet
  /// (or the scheme is plain HTTP).
  ///
  /// This is the trustworthy value: it is computed from the peer's real
  /// certificate, so it cannot be spoofed the way a self-reported JSON
  /// fingerprint field can. It is recorded even when [allowUnknownCertificate]
  /// is `true` (trust-on-first-use), which is exactly the subnet-scan bootstrap
  /// case.
  String? get observedFingerprint => _observedFingerprint;

  bool _verifyPeer(X509Certificate certificate, String peerHost, int peerPort) {
    final actual = sha256HexOfBytes(certificate.der);
    _observedFingerprint = actual;
    onCertificateSeen?.call(actual);

    final expected = expectedFingerprint;
    if (expected == null || normalizeFingerprint(expected).isEmpty) {
      if (allowUnknownCertificate) {
        _log('TOFU accept (no expected fingerprint): $actual');
        return true;
      }
      _log('REJECT $host:$port - no expected fingerprint (failing closed); '
          'peer presented $actual');
      return false;
    }

    if (!fingerprintsEqual(expected, actual)) {
      _log('REJECT $host:$port - fingerprint mismatch\n'
          '      expected = ${normalizeFingerprint(expected)}\n'
          '      actual   = $actual');
      return false;
    }

    pinnedAccept = true;
    _log('PIN OK $host:$port -> $actual');
    return true;
  }

  /// R-SEC-1 (docs/13 §5.2): the identity a peer *claims* inside a frame must
  /// equal the identity of the certificate it actually presented in the TLS
  /// handshake.
  ///
  /// The frame's `peer.fp` is only a claim; [observedFingerprint] is measured
  /// from the real certificate. When the two disagree the peer is lying about
  /// who it is, so the response is rejected.
  void _enforceFrameIdentity(DeviceInfo peer) {
    final observed = _observedFingerprint;
    if (observed == null || peer.fingerprint.isEmpty) {
      return;
    }
    if (!fingerprintsEqual(peer.fingerprint, observed)) {
      throw PeerHttpException(
        HttpStatus.ok,
        'peer identity mismatch (R-SEC-1): frame fp=${peer.fingerprint} != '
        'TLS-observed $observed',
      );
    }
  }

  Uri _uri(String path, [Map<String, String>? query]) => Uri(
        scheme: scheme.wire,
        host: host,
        port: port,
        path: path,
        queryParameters: query,
      );

  /// `POST /api/overhop/v1/hello` — announces [self] and returns the peer.
  ///
  /// Enforces R-SEC-1: the reply's `peer.fp` must equal the fingerprint observed
  /// during the TLS handshake.
  Future<DeviceInfo> register({required DeviceInfo self}) async {
    final request = await _client.postUrl(_uri(kPathHello));
    _writeJson(
      request,
      encodeFrame(kFrameHello, <String, dynamic>{'peer': self.toJson()}),
    );
    final response = await request.close();
    final body = await _readAll(response);
    if (response.statusCode != HttpStatus.ok) {
      throw PeerHttpException(response.statusCode, 'hello failed', body);
    }
    final map = _decodeObject(body, response.statusCode, 'hello');
    requireFrameTypeIs(map, kFrameHelloReply);
    final peer = peerOf(map);
    _enforceFrameIdentity(peer);
    return peer;
  }

  /// `POST /api/overhop/v1/prepare` — declares [files] and returns the
  /// receiver's per-file upload tokens.
  ///
  /// [folder] groups the declared files into one folder message
  /// (`docs/22` §1.1); each file's own position inside it travels in
  /// [FileMetadata.relativePath]. Both are **optional wire keys**, so leaving
  /// them out sends exactly the pre-0.2.38 frame and a 0.2.37 receiver ignores
  /// them when they are present.
  ///
  /// A `204 No Content` reply means the receiver has nothing to accept and is
  /// surfaced as a [PrepareUploadResponse.isEmpty] response. Any other non-`200`
  /// status throws a [PeerHttpException] carrying the code, e.g. `403` when the
  /// receiver has uploads disabled, `413` when a file exceeds the receiver's
  /// size limit, `503` when its session cap is reached, or `400` when a declared
  /// relative path is not one the receiver is willing to write to.
  Future<PrepareUploadResponse> prepareUpload({
    required DeviceInfo self,
    required List<FileMetadata> files,
    String? pin,
    FolderDescriptor? folder,
  }) async {
    final payload = PrepareUploadRequest(
      info: self,
      files: <String, FileMetadata>{for (final file in files) file.id: file},
      pin: pin,
      folder: folder,
    );
    final request = await _client.postUrl(_uri(kPathPrepare));
    _writeJson(request, payload.toJson());
    final response = await request.close();
    final body = await _readAll(response);
    if (response.statusCode == HttpStatus.noContent) {
      return const PrepareUploadResponse(
          sessionId: '', files: <String, String>{});
    }
    if (response.statusCode != HttpStatus.ok) {
      throw PeerHttpException(response.statusCode, 'prepare failed', body);
    }
    final map = _decodeObject(body, response.statusCode, 'prepare');
    requireFrameTypeIs(map, kFramePrepareReply);
    return PrepareUploadResponse.fromJson(map);
  }

  /// `POST /api/overhop/v1/put?session=&file=&token=[&offset=]` — streams [file]
  /// as a raw binary body without buffering it in memory.
  ///
  /// Returns the number of bytes sent. Throws [PeerHttpException] on any
  /// non-`200` status, e.g. `403` for an unknown session/token, `409` when the
  /// file was already uploaded, or `413` when it exceeds the receiver's limit.
  ///
  /// [onProgress] is called with the bytes sent so far **while the body
  /// streams**, throttled to one call per [kUploadProgressStepBytes] (plus a
  /// final call at the size) — enough for a live percentage, cheap enough not to
  /// slow the transfer. Callbacks are synchronous; keep them cheap.
  /// [openStream] optionally overrides `file.openRead` (primarily a test seam
  /// for deterministic throttling); production callers omit it.
  ///
  /// Uses a direct full-duplex HTTP/1.1 [SecureSocket]/[Socket] connection so
  /// an early receiver abort (e.g. `409 canceled_by_receiver`) is read while
  /// the request body is still streaming. `dart:io`'s [HttpClientRequest.done]
  /// waits for both the response and full outbound completion with
  /// `eagerError: true`, which would otherwise discard the `409` body behind a
  /// TCP RST `SocketException` whenever the remaining upload outlasts the
  /// server's drain window.
  Future<int> upload({
    required String sessionId,
    required String fileId,
    required String token,
    required File file,
    int offset = 0,
    void Function(int bytesSent)? onProgress,
    Stream<List<int>> Function(int offset)? openStream,
  }) async {
    final length = await file.length();
    if (offset < 0 || offset > length) {
      throw RangeError.range(offset, 0, length, 'offset');
    }
    final int remaining = length - offset;
    final Uri uri = _uri(kPathPut, <String, String>{
      'session': sessionId,
      'file': fileId,
      'token': token,
      if (offset > 0) 'offset': '$offset',
    });
    final Socket socket = await _openUploadSocket();
    _activeUploadSockets.add(socket);

    var earlyAbort = false;
    final Completer<_RawHttpResponse> responseCompleter =
        Completer<_RawHttpResponse>();
    StreamSubscription<List<int>>? sourceSub;
    final StreamController<List<int>> controller =
        StreamController<List<int>>();

    void stopSource() {
      final StreamSubscription<List<int>>? sub = sourceSub;
      sourceSub = null;
      if (sub != null) {
        unawaited(sub.cancel().catchError((Object _) {}));
      }
      if (!controller.isClosed) {
        unawaited(controller.close().catchError((Object _) {}));
      }
    }

    final _Http11ResponseParser parser = _Http11ResponseParser(
      onHeaders: (int statusCode) {
        if (statusCode != HttpStatus.ok) {
          earlyAbort = true;
          stopSource();
        }
      },
      onComplete: (_RawHttpResponse response) {
        if (!responseCompleter.isCompleted) {
          responseCompleter.complete(response);
        }
      },
      onError: (Object error, StackTrace stack) {
        if (!responseCompleter.isCompleted) {
          responseCompleter.completeError(error, stack);
        }
      },
    );

    final StreamSubscription<Uint8List> socketSub = socket.listen(
      parser.add,
      onError: (Object error, StackTrace stack) {
        parser.fail(error, stack);
      },
      onDone: parser.finish,
      cancelOnError: true,
    );
    // Prevent unhandled async errors if streaming throws before we await
    // `responseCompleter.future`.
    unawaited(responseCompleter.future.then((_) {}, onError: (Object _) {}));

    try {
      final String hostHeader = host.contains(':') && !host.startsWith('[')
          ? '[$host]:$port'
          : '$host:$port';
      final String requestTarget =
          uri.hasQuery ? '${uri.path}?${uri.query}' : uri.path;
      final String headers = 'POST $requestTarget HTTP/1.1\r\n'
          'Host: $hostHeader\r\n'
          'User-Agent: overhop/0.1\r\n'
          'Content-Type: application/octet-stream\r\n'
          'Content-Length: $remaining\r\n'
          'Connection: close\r\n'
          '\r\n';
      socket.add(utf8.encode(headers));

      // `openRead(offset)` yields the remaining bytes in chunks so large files
      // never land in memory as one buffer. Counting on the way through costs a
      // comparison per chunk, so progress reporting cannot slow the link down.
      var sent = offset;
      var reportedAt = offset;
      if (offset > 0) {
        onProgress?.call(offset);
      }

      final Stream<List<int>> source =
          openStream != null ? openStream(offset) : file.openRead(offset);

      controller.onListen = () {
        if (earlyAbort || responseCompleter.isCompleted) {
          unawaited(controller.close().catchError((Object _) {}));
          return;
        }
        sourceSub = source.listen(
          (List<int> chunk) {
            if (earlyAbort || responseCompleter.isCompleted) {
              stopSource();
              return;
            }
            sent += chunk.length;
            final report = onProgress;
            if (report != null &&
                sent - reportedAt >= kUploadProgressStepBytes) {
              reportedAt = sent;
              report(sent);
            }
            if (!controller.isClosed) {
              controller.add(chunk);
            }
          },
          onError: (Object error, StackTrace stack) {
            if (!controller.isClosed) {
              controller.addError(error, stack);
            }
          },
          onDone: () {
            sourceSub = null;
            if (!earlyAbort && sent == length && reportedAt < length) {
              reportedAt = length;
              onProgress?.call(length);
            }
            if (!controller.isClosed) {
              unawaited(controller.close().catchError((Object _) {}));
            }
          },
          cancelOnError: true,
        );
      };
      controller.onPause = () => sourceSub?.pause();
      controller.onResume = () => sourceSub?.resume();
      controller.onCancel = () {
        final StreamSubscription<List<int>>? sub = sourceSub;
        sourceSub = null;
        return sub?.cancel();
      };

      Object? streamError;
      StackTrace? streamStack;
      final Completer<void> streamingDone = Completer<void>();
      unawaited(
        socket.addStream(controller.stream).then(
          (_) {
            if (!streamingDone.isCompleted) {
              streamingDone.complete();
            }
          },
          onError: (Object error, StackTrace stack) {
            streamError = error;
            streamStack = stack;
            if (!streamingDone.isCompleted) {
              streamingDone.complete();
            }
          },
        ),
      );

      await Future.any<Object?>(<Future<Object?>>[
        streamingDone.future,
        responseCompleter.future.then<Object?>(
          (_RawHttpResponse r) => r,
          onError: (Object _) => null,
        ),
      ]);

      _RawHttpResponse? response;
      if (responseCompleter.isCompleted) {
        try {
          response = await responseCompleter.future;
        } catch (_) {
          // If the socket read errored before headers, fall through so a
          // stream error or the response error is surfaced cleanly.
        }
      }

      if (response == null && streamError != null) {
        if (streamError is SocketException ||
            streamError is HttpException ||
            streamError is TlsException) {
          try {
            response = await responseCompleter.future
                .timeout(const Duration(milliseconds: 500));
          } catch (_) {
            // No HTTP response arrived before the connection broke.
          }
        }
        if (response == null) {
          Error.throwWithStackTrace(streamError!, streamStack!);
        }
      }

      if (response == null) {
        if (!earlyAbort && sent == length) {
          try {
            await socket.flush();
          } on Object catch (error, stack) {
            try {
              response = await responseCompleter.future
                  .timeout(const Duration(milliseconds: 500));
            } catch (_) {
              Error.throwWithStackTrace(error, stack);
            }
          }
        }
        response ??= await responseCompleter.future;
      }

      if (response.statusCode != HttpStatus.ok) {
        throw PeerHttpException(response.statusCode, 'put failed', response.body);
      }
      // The final call always lands, so a finished upload reads 100% even when
      // the size is below one step (or empty). Avoid double-reporting when
      // `onDone` already emitted `length` at body-stream completion.
      if (reportedAt < length || (length == 0 && offset == 0)) {
        reportedAt = length;
        onProgress?.call(length);
      }
      return length;
    } finally {
      stopSource();
      _activeUploadSockets.remove(socket);
      unawaited(socketSub.cancel().catchError((Object _) {}));
      socket.destroy();
    }
  }

  Future<Socket> _openUploadSocket() async {
    const Duration timeout = Duration(seconds: 10);
    if (scheme == ProtocolScheme.https) {
      var verified = false;
      final SecureSocket secure = await SecureSocket.connect(
        host,
        port,
        context: certificate?.toSecurityContext(),
        onBadCertificate: (X509Certificate cert) {
          verified = true;
          return _verifyPeer(cert, host, port);
        },
        timeout: timeout,
      );
      if (!verified) {
        final X509Certificate? peerCert = secure.peerCertificate;
        if (peerCert != null && !_verifyPeer(peerCert, host, port)) {
          secure.destroy();
          throw const HandshakeException('peer certificate rejected');
        }
      }
      return secure;
    }
    return Socket.connect(host, port, timeout: timeout);
  }

  /// `POST /api/overhop/v1/text` — sends a native text message.
  ///
  /// [id] is a sender-generated nonce the receiver uses for idempotent
  /// de-duplication. Throws [PeerHttpException] on any non-`200` status, e.g.
  /// `403` when the receiver has receiving disabled, or `413` when the body
  /// exceeds the receiver's text limit.
  Future<void> sendText({
    required DeviceInfo self,
    required String id,
    required String text,
  }) async {
    final frame = TextMessage(peer: self, id: id, text: text);
    final request = await _client.postUrl(_uri(kPathText));
    _writeJson(request, frame.toJson());
    final response = await request.close();
    final body = await _readAll(response);
    if (response.statusCode != HttpStatus.ok) {
      throw PeerHttpException(response.statusCode, 'text failed', body);
    }
  }

  /// `POST /api/overhop/v1/cancel?session=` — abandons an in-flight session.
  ///
  /// The server always answers `200`; matching that keeps the call idempotent
  /// and never throws.
  Future<void> cancel({required String sessionId}) async {
    final request = await _client
        .postUrl(_uri(kPathCancel, <String, String>{'session': sessionId}));
    request.contentLength = 0;
    final response = await request.close();
    await _readAll(response);
  }

  /// `POST /api/overhop/v1/finish?session=` — optional batch-finish signal.
  ///
  /// Notifies the receiver that the sender has finished this session (even if
  /// some declared files were skipped or failed) so live receiving UI clears
  /// promptly. Backward-compatible with older peers: `404` and `405` complete
  /// silently without throwing.
  Future<void> finishSession({required String sessionId}) async {
    final request = await _client
        .postUrl(_uri(kPathFinish, <String, String>{'session': sessionId}));
    _writeJson(
      request,
      encodeFrame(kFrameFinish, <String, dynamic>{'session': sessionId}),
    );
    final response = await request.close();
    final body = await _readAll(response);
    if (response.statusCode == HttpStatus.ok ||
        response.statusCode == HttpStatus.notFound ||
        response.statusCode == HttpStatus.methodNotAllowed) {
      return;
    }
    throw PeerHttpException(response.statusCode, 'finish failed', body);
  }

  /// `GET /api/overhop/v1/resume?session=&file=` — returns the byte offset the
  /// receiver already holds for [fileId].
  Future<int> resume({
    required String sessionId,
    required String fileId,
  }) async {
    final request = await _client.getUrl(_uri(kPathResume, <String, String>{
      'session': sessionId,
      'file': fileId,
    }));
    final response = await request.close();
    final body = await _readAll(response);
    if (response.statusCode != HttpStatus.ok) {
      throw PeerHttpException(response.statusCode, 'resume failed', body);
    }
    final map = _decodeObject(body, response.statusCode, 'resume');
    requireFrameTypeIs(map, kFrameResumeReply);
    final raw = map['offset'];
    return raw is num ? raw.toInt() : 0;
  }

  /// Closes the underlying client and its connections.
  void close() {
    for (final Socket socket in List<Socket>.of(_activeUploadSockets)) {
      socket.destroy();
    }
    _activeUploadSockets.clear();
    _client.close(force: true);
  }

  Map<String, dynamic> _decodeObject(String body, int status, String label) {
    Object? decoded;
    try {
      decoded = jsonDecode(body);
    } on FormatException {
      throw PeerHttpException(status, '$label returned invalid JSON', body);
    }
    if (decoded is! Map) {
      throw PeerHttpException(
          status, '$label returned a non-object body', body);
    }
    return Map<String, dynamic>.from(decoded);
  }

  void _writeJson(HttpClientRequest request, Object body) {
    final bytes = utf8.encode(jsonEncode(body));
    request.headers.contentType =
        ContentType('application', 'json', charset: 'utf-8');
    request.contentLength = bytes.length;
    request.add(bytes);
  }

  Future<String> _readAll(HttpClientResponse response) =>
      utf8.decoder.bind(response).join();

  void _log(String message) {
    onLog?.call(message);
  }
}

class _RawHttpResponse {
  const _RawHttpResponse(this.statusCode, this.body);

  final int statusCode;
  final String body;
}

/// Incremental HTTP/1.1 response parser for full-duplex [PeerClient.upload]
/// streams. Supports `Content-Length`, `Transfer-Encoding: chunked`, and
/// close-delimited bodies while notifying [onHeaders] the moment the response
/// status line and headers arrive.
class _Http11ResponseParser {
  _Http11ResponseParser({
    required this.onHeaders,
    required this.onComplete,
    required this.onError,
  });

  final void Function(int statusCode) onHeaders;
  final void Function(_RawHttpResponse response) onComplete;
  final void Function(Object error, StackTrace stack) onError;

  final List<int> _buffer = <int>[];
  final BytesBuilder _chunkedBody = BytesBuilder(copy: false);
  bool _headersParsed = false;
  bool _done = false;
  int _statusCode = 0;
  int? _contentLength;
  bool _isChunked = false;
  int _chunkCursor = 0;

  void add(Uint8List data) {
    if (_done || data.isEmpty) {
      return;
    }
    _buffer.addAll(data);
    _process();
  }

  void fail(Object error, StackTrace stack) {
    if (_done) {
      return;
    }
    if (_headersParsed && _statusCode != HttpStatus.ok) {
      _completeWithCurrentBody();
      return;
    }
    _done = true;
    onError(error, stack);
  }

  void finish() {
    if (_done) {
      return;
    }
    if (!_headersParsed) {
      _done = true;
      onError(
        const HttpException(
          'Connection closed before response headers were received',
        ),
        StackTrace.current,
      );
      return;
    }
    if (_isChunked) {
      _consumeChunks();
      if (_done) {
        return;
      }
      if (_statusCode != HttpStatus.ok) {
        _completeWithCurrentBody();
        return;
      }
      _done = true;
      onError(
        const HttpException('Connection closed before chunked body ended'),
        StackTrace.current,
      );
      return;
    }
    final int? expected = _contentLength;
    if (expected == null ||
        _buffer.length >= expected ||
        _statusCode != HttpStatus.ok) {
      _completeWithCurrentBody();
      return;
    }
    _done = true;
    onError(
      const HttpException(
        'Connection closed before full response body was received',
      ),
      StackTrace.current,
    );
  }

  void _process() {
    while (!_headersParsed) {
      final int headerEnd = _indexOfCrlfCrlf(_buffer);
      if (headerEnd < 0) {
        return;
      }
      final String headerText = latin1.decode(_buffer.sublist(0, headerEnd));
      _buffer.removeRange(0, headerEnd + 4);
      final List<String> lines = headerText.split('\r\n');
      if (lines.isEmpty) {
        _done = true;
        onError(
          const HttpException('Malformed HTTP response status line'),
          StackTrace.current,
        );
        return;
      }
      final List<String> parts = lines.first.split(' ');
      final int? status = parts.length >= 2 ? int.tryParse(parts[1]) : null;
      if (status == null) {
        _done = true;
        onError(
          HttpException('Malformed HTTP status line: ${lines.first}'),
          StackTrace.current,
        );
        return;
      }
      // Skip 1xx interim responses (e.g. 100 Continue).
      if (status >= 100 && status < 200 && status != 101) {
        continue;
      }
      _statusCode = status;
      for (int i = 1; i < lines.length; i++) {
        final int colon = lines[i].indexOf(':');
        if (colon <= 0) {
          continue;
        }
        final String key = lines[i].substring(0, colon).trim().toLowerCase();
        final String value = lines[i].substring(colon + 1).trim();
        if (key == 'content-length') {
          _contentLength = int.tryParse(value);
        } else if (key == 'transfer-encoding' &&
            value.toLowerCase().contains('chunked')) {
          _isChunked = true;
        }
      }
      _headersParsed = true;
      onHeaders(_statusCode);
    }

    if (_isChunked) {
      _consumeChunks();
      return;
    }
    final int? expected = _contentLength;
    if (expected != null && _buffer.length >= expected) {
      _done = true;
      final String body = utf8.decode(
        _buffer.sublist(0, expected),
        allowMalformed: true,
      );
      onComplete(_RawHttpResponse(_statusCode, body));
    }
  }

  void _consumeChunks() {
    while (!_done) {
      final int lineEnd = _indexOfCrlf(_buffer, _chunkCursor);
      if (lineEnd < 0) {
        return;
      }
      final String sizeLine =
          latin1.decode(_buffer.sublist(_chunkCursor, lineEnd));
      final int semi = sizeLine.indexOf(';');
      final String hex = (semi >= 0 ? sizeLine.substring(0, semi) : sizeLine)
          .trim();
      final int? chunkSize = int.tryParse(hex, radix: 16);
      if (chunkSize == null || chunkSize < 0) {
        _done = true;
        onError(
          HttpException('Malformed HTTP chunk size: $sizeLine'),
          StackTrace.current,
        );
        return;
      }
      if (chunkSize == 0) {
        final int afterZero = lineEnd + 2;
        if (_buffer.length < afterZero + 2) {
          return;
        }
        if (_buffer[afterZero] == 13 && _buffer[afterZero + 1] == 10) {
          _done = true;
          final String body = utf8.decode(
            _chunkedBody.takeBytes(),
            allowMalformed: true,
          );
          onComplete(_RawHttpResponse(_statusCode, body));
          return;
        }
        final int trailerEnd = _indexOfCrlfCrlf(_buffer, afterZero);
        if (trailerEnd < 0) {
          return;
        }
        _done = true;
        final String body = utf8.decode(
          _chunkedBody.takeBytes(),
          allowMalformed: true,
        );
        onComplete(_RawHttpResponse(_statusCode, body));
        return;
      }
      final int dataStart = lineEnd + 2;
      final int dataEnd = dataStart + chunkSize;
      if (_buffer.length < dataEnd + 2) {
        return;
      }
      _chunkedBody.add(_buffer.sublist(dataStart, dataEnd));
      _chunkCursor = dataEnd + 2;
      if (_chunkCursor > 4096) {
        _buffer.removeRange(0, _chunkCursor);
        _chunkCursor = 0;
      }
    }
  }

  void _completeWithCurrentBody() {
    _done = true;
    final List<int> bytes = _isChunked
        ? _chunkedBody.takeBytes()
        : (_contentLength != null && _buffer.length > _contentLength!
            ? _buffer.sublist(0, _contentLength!)
            : _buffer);
    final String body = utf8.decode(bytes, allowMalformed: true);
    onComplete(_RawHttpResponse(_statusCode, body));
  }

  static int _indexOfCrlf(List<int> bytes, [int start = 0]) {
    for (int i = start; i + 1 < bytes.length; i++) {
      if (bytes[i] == 13 && bytes[i + 1] == 10) {
        return i;
      }
    }
    return -1;
  }

  static int _indexOfCrlfCrlf(List<int> bytes, [int start = 0]) {
    for (int i = start; i + 3 < bytes.length; i++) {
      if (bytes[i] == 13 &&
          bytes[i + 1] == 10 &&
          bytes[i + 2] == 13 &&
          bytes[i + 3] == 10) {
        return i;
      }
    }
    return -1;
  }
}
