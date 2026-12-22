/// Native platform adapter for [SystemPresencePort].
///
/// Wires:
/// * Windows `lanlink/desktop_tray` (`configureTray`, `setWindowTheme`,
///   `showNotification`, `restoreWindow`, and host callbacks
///   `onNotificationTap` / `onToggleAccepting`).
/// * Android `lanlink/system_notifications` (`showNotification`,
///   `takeInitialNotificationPeer`, and host callback `onNotificationTap`).
///
/// Every platform channel invocation is guarded against [PlatformException] and
/// [MissingPluginException] so an older runner or unavailable channel can never
/// crash the app.
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

import '../../domain/system_presence.dart';

/// Windows desktop tray & notification channel.
const MethodChannel _windowsTrayChannel = MethodChannel('lanlink/desktop_tray');

/// Android background receive notification channel.
const MethodChannel _androidNotificationsChannel =
    MethodChannel('lanlink/system_notifications');

/// Native implementation of [SystemPresencePort].
class NativeSystemPresence implements SystemPresencePort {
  /// Creates the adapter and registers host→Dart channel handlers on supported
  /// platforms.
  ///
  /// [isWindows] and [isAndroid] default to `Platform.isWindows` /
  /// `Platform.isAndroid` and may be overridden in unit tests.
  NativeSystemPresence({
    bool? isWindows,
    bool? isAndroid,
    void Function(String message)? onLog,
  })  : _isWindows = isWindows ?? Platform.isWindows,
        _isAndroid = isAndroid ?? Platform.isAndroid,
        _onLog = onLog {
    if (_isWindows) {
      _windowsTrayChannel.setMethodCallHandler(_onHostCall);
    }
    if (_isAndroid) {
      _androidNotificationsChannel.setMethodCallHandler(_onHostCall);
    }
  }

  final bool _isWindows;
  final bool _isAndroid;
  final void Function(String message)? _onLog;

  final StreamController<SystemPresenceEvent> _events =
      StreamController<SystemPresenceEvent>.broadcast();

  bool _initialTaken = false;
  bool _disposed = false;

  @override
  bool get supportsTray => _isWindows;

  @override
  bool get supportsBackgroundNotifications => _isWindows || _isAndroid;

  @override
  Stream<SystemPresenceEvent> get events => _events.stream;

  @override
  Future<void> configureTray({
    required bool closeToTray,
    required bool accepting,
  }) async {
    if (!_isWindows || _disposed) {
      return;
    }
    try {
      await _windowsTrayChannel.invokeMethod<void>(
        'configureTray',
        <String, Object>{
          'closeToTray': closeToTray,
          'accepting': accepting,
        },
      );
    } on PlatformException catch (error) {
      _log('configureTray failed: ${error.message ?? error.code}');
    } on MissingPluginException {
      _log('configureTray channel unavailable');
    }
  }

  @override
  Future<void> setWindowTheme({required bool dark}) async {
    if (!supportsTray || _disposed) {
      return;
    }
    try {
      await _windowsTrayChannel.invokeMethod<void>(
        'setWindowTheme',
        <String, Object>{'dark': dark},
      );
    } on PlatformException catch (error) {
      _log('setWindowTheme failed: ${error.message ?? error.code}');
    } on MissingPluginException {
      _log('setWindowTheme channel unavailable');
    }
  }

  @override
  Future<bool> showIncomingNotification({
    required String title,
    required String body,
    required String senderFingerprint,
  }) async {
    if (_disposed) {
      return false;
    }
    final MethodChannel? channel = _isWindows
        ? _windowsTrayChannel
        : (_isAndroid ? _androidNotificationsChannel : null);
    if (channel == null) {
      return false;
    }
    try {
      final bool? shown = await channel.invokeMethod<bool>(
        'showNotification',
        <String, Object>{
          'title': title,
          'body': body,
          'senderFingerprint': senderFingerprint,
        },
      );
      return shown ?? false;
    } on PlatformException catch (error) {
      _log('showNotification failed: ${error.message ?? error.code}');
      return false;
    } on MissingPluginException {
      _log('showNotification channel unavailable');
      return false;
    }
  }

  @override
  Future<String?> takeInitialNotificationPeer() async {
    if (!_isAndroid || _disposed || _initialTaken) {
      return null;
    }
    _initialTaken = true;
    try {
      final String? peer = await _androidNotificationsChannel
          .invokeMethod<String>('takeInitialNotificationPeer');
      final String trimmed = peer?.trim() ?? '';
      return trimmed.isEmpty ? null : trimmed;
    } on PlatformException catch (error) {
      _log('takeInitialNotificationPeer failed: ${error.message ?? error.code}');
      return null;
    } on MissingPluginException {
      _log('takeInitialNotificationPeer channel unavailable');
      return null;
    }
  }

  /// Brings the Windows main window back to the foreground if hidden in tray.
  Future<void> restoreWindow() async {
    if (!_isWindows || _disposed) {
      return;
    }
    try {
      await _windowsTrayChannel.invokeMethod<void>('restoreWindow');
    } on PlatformException catch (error) {
      _log('restoreWindow failed: ${error.message ?? error.code}');
    } on MissingPluginException {
      _log('restoreWindow channel unavailable');
    }
  }

  Future<Object?> _onHostCall(MethodCall call) async {
    if (_disposed) {
      return null;
    }
    switch (call.method) {
      case 'onNotificationTap':
        final Object? raw = call.arguments;
        if (raw is String) {
          final String fp = raw.trim();
          if (fp.isNotEmpty) {
            if (_isWindows) {
              unawaited(restoreWindow());
            }
            _events.add(OpenPeerFromNotification(fp));
          }
        }
        return null;
      case 'onToggleAccepting':
        _events.add(const ToggleAcceptingFromTray());
        return null;
      default:
        return null;
    }
  }

  @override
  Future<void> dispose() async {
    if (_disposed) {
      return;
    }
    _disposed = true;
    if (_isWindows) {
      _windowsTrayChannel.setMethodCallHandler(null);
    }
    if (_isAndroid) {
      _androidNotificationsChannel.setMethodCallHandler(null);
    }
    await _events.close();
  }

  void _log(String message) {
    _onLog?.call('PRESENCE $message');
  }
}
