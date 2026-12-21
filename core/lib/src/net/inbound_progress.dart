/// Live inbound transfer progress models and callbacks for [PeerServer].
///
/// Ephemeral and in-memory only: no wire protocol or database schema fields
/// depend on these types.
library;

import '../protocol/device_info.dart';
import '../protocol/transfer.dart';

/// Current receive-side processing phase of one inbound file upload.
enum InboundTransferPhase {
  /// Streaming bytes from the peer socket to disk and the streaming hasher.
  receiving,

  /// All bytes arrived; flushing to disk and verifying declared size / SHA-256.
  verifying,
}

/// Snapshot emitted by [PeerServer] while receiving an inbound upload session.
class InboundTransferUpdate {
  /// Creates an inbound progress update.
  const InboundTransferUpdate({
    required this.sessionId,
    required this.sender,
    required this.fileId,
    required this.fileName,
    this.mimeType,
    required this.fileSize,
    required this.fileBytesReceived,
    required this.completedFiles,
    required this.totalFiles,
    required this.completedBytes,
    required this.totalBytes,
    required this.phase,
    required this.bytesPerSecond,
    this.folder,
    this.relativePath,
    int? sessionBytesReceived,
  }) : _sessionBytesReceived = sessionBytesReceived;

  /// Receiver-assigned `prepare` session identifier.
  final String sessionId;

  /// Peer metadata declared in the session's `prepare` frame.
  final DeviceInfo sender;

  /// Wire file identifier currently being received.
  final String fileId;

  /// Declared file name of the file currently being received.
  final String fileName;

  /// Optional MIME type declared for the current file.
  final String? mimeType;

  /// Declared size of the current file in bytes, or `-1` when unknown.
  final int fileSize;

  /// Bytes received so far for the current file.
  final int fileBytesReceived;

  /// Number of files in this session already verified and completed.
  final int completedFiles;

  /// Total files expected in this session (`max(files.length, folder?.count ?? 0)`).
  final int totalFiles;

  /// Cumulative bytes across files already completed in this session.
  final int completedBytes;

  /// Total declared bytes across all files in this session, or `-1` if any
  /// file has an unknown size.
  final int totalBytes;

  /// Current processing phase (`receiving` or `verifying`).
  final InboundTransferPhase phase;

  /// Smoothed receive throughput in bytes per second (`>= 0`).
  final double bytesPerSecond;

  /// Optional sanitised folder descriptor when receiving a folder batch.
  final FolderDescriptor? folder;

  /// Optional normalised relative path of the current file inside [folder].
  final String? relativePath;

  final int? _sessionBytesReceived;

  /// Total bytes received across the entire session so far.
  int get sessionBytesReceived =>
      _sessionBytesReceived ?? (completedBytes + fileBytesReceived);
}

/// Called periodically while [PeerServer] is receiving an inbound upload.
typedef InboundProgressCallback = void Function(InboundTransferUpdate update);

/// Called once a tracked inbound upload session terminates.
///
/// [completed] is `true` when all declared files in the session have finished
/// verification, and `false` when cancelled, aborted, failed, swept, or stopped.
typedef InboundSessionEndedCallback = void Function(
  String sessionId, {
  required bool completed,
});
