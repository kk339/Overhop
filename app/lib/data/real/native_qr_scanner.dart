/// Native Android/iOS QR scanner adapter over MethodChannel `overhop/qr_scanner`.
///
/// **Layering:** `data/real/**` — only wired by `bootstrap/create_deps_native.dart`.
library;

import 'dart:io';

import 'package:flutter/services.dart';

import '../../domain/qr_scanner.dart';

/// MethodChannel name shared with the Android/iOS host implementations.
const String kQrScannerChannelName = 'overhop/qr_scanner';

/// Method name invoked on [kQrScannerChannelName].
const String kScanQrCodeMethod = 'scanQrCode';

/// Mobile-backed [QrScannerPort] (Android & iOS).
class NativeQrScanner implements QrScannerPort {
  /// Creates the scanner adapter.
  ///
  /// [enabled] overrides [isSupported] for desktop VM unit tests; defaults to
  /// `Platform.isAndroid || Platform.isIOS`.
  NativeQrScanner({
    bool? enabled,
    MethodChannel? channel,
  })  : _enabled = enabled ?? (Platform.isAndroid || Platform.isIOS),
        _channel = channel ?? const MethodChannel(kQrScannerChannelName);

  final bool _enabled;
  final MethodChannel _channel;

  @override
  bool get isSupported => _enabled;

  @override
  Future<QrScanResult> scan() async {
    if (!_enabled) {
      return const QrScanResult.unsupported();
    }
    try {
      final Object? raw = await _channel.invokeMethod<Object?>(
        kScanQrCodeMethod,
      );
      if (raw is! Map) {
        return const QrScanResult.failed('扫码返回数据异常');
      }
      final String status = (raw['status'] as String?) ?? '';
      switch (status) {
        case 'ok':
          final Object? text = raw['text'];
          if (text is String && text.isNotEmpty) {
            return QrScanResult.ok(text);
          }
          return const QrScanResult.failed('未识别到二维码内容');
        case 'canceled':
          return const QrScanResult.canceled();
        case 'denied':
          return const QrScanResult.denied();
        case 'busy':
          return const QrScanResult.failed('扫码窗口已打开，请稍候');
        case 'error':
          final Object? message = raw['message'];
          final String text =
              message is String && message.trim().isNotEmpty
                  ? message.trim()
                  : '扫码失败，请重试';
          return QrScanResult.failed(text);
        default:
          return const QrScanResult.failed('扫码返回未知状态');
      }
    } on MissingPluginException {
      return const QrScanResult.unsupported();
    } on PlatformException catch (error) {
      final String? msg = error.message?.trim();
      return QrScanResult.failed(
        (msg != null && msg.isNotEmpty) ? msg : '扫码失败（${error.code}）',
      );
    } on Object catch (error) {
      return QrScanResult.failed('扫码失败：$error');
    }
  }
}
