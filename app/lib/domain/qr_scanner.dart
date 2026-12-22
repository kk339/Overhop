/// Pure-Dart QR scanner port for camera-assisted peer connection.
///
/// **Layering:** pure Dart — zero `flutter` or `dart:io` imports.
library;

/// Outcome status of a single QR scan attempt.
enum QrScanStatus {
  /// A QR code was decoded; [QrScanResult.text] holds the raw string.
  ok,

  /// The user dismissed the scanner without scanning a code.
  canceled,

  /// Camera permission was denied by the user or OS policy.
  denied,

  /// This platform does not provide an integrated QR scanner.
  unsupported,

  /// The scanner encountered an error; [QrScanResult.message] explains why.
  failed,
}

/// Result returned by [QrScannerPort.scan].
class QrScanResult {
  /// Creates a scan result.
  const QrScanResult({
    required this.status,
    this.text,
    this.message,
  });

  /// A successfully scanned QR payload.
  const QrScanResult.ok(String this.text)
      : status = QrScanStatus.ok,
        message = null;

  /// The user cancelled scanning.
  const QrScanResult.canceled()
      : status = QrScanStatus.canceled,
        text = null,
        message = null;

  /// Camera permission was denied.
  const QrScanResult.denied()
      : status = QrScanStatus.denied,
        text = null,
        message = null;

  /// Scanning is unsupported on this platform.
  const QrScanResult.unsupported()
      : status = QrScanStatus.unsupported,
        text = null,
        message = null;

  /// Scanning failed with an optional human-readable [message].
  const QrScanResult.failed([this.message])
      : status = QrScanStatus.failed,
        text = null;

  /// Outcome status.
  final QrScanStatus status;

  /// Decoded QR text when [status] is [QrScanStatus.ok].
  final String? text;

  /// Failure description when [status] is [QrScanStatus.failed].
  final String? message;

  @override
  String toString() =>
      'QrScanResult(status: ${status.name}, text: $text, message: $message)';
}

/// Platform port for launching a native QR code scanner.
abstract interface class QrScannerPort {
  /// Whether this platform can launch a camera QR scanner.
  bool get isSupported;

  /// Launches the QR scanner and resolves with the scan outcome.
  Future<QrScanResult> scan();
}

/// Default no-op implementation used on desktop, Web, and tests that do not
/// exercise QR scanning.
class NoopQrScanner implements QrScannerPort {
  /// Creates a no-op QR scanner.
  const NoopQrScanner();

  @override
  bool get isSupported => false;

  @override
  Future<QrScanResult> scan() async => const QrScanResult.unsupported();
}
