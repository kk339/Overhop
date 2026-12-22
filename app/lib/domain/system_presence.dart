/// System tray and background notification port.
///
/// Pure Dart: imports only `dart:async` (never `dart:io`, `package:flutter`,
/// `lanlink_core` or `lanlink_store`) so the `domain/` layer stays Web-safe.
library;

import 'dart:async';

/// Host-originated system-presence events routed into the UI shell.
sealed class SystemPresenceEvent {
  /// Const constructor for subclasses.
  const SystemPresenceEvent();
}

/// The user tapped an incoming-transfer system notification for
/// [senderFingerprint].
final class OpenPeerFromNotification extends SystemPresenceEvent {
  /// Creates the event for [senderFingerprint].
  const OpenPeerFromNotification(this.senderFingerprint);

  /// The sender's certificate fingerprint carried by the notification.
  final String senderFingerprint;
}

/// The user toggled receive mode from the desktop system tray menu.
final class ToggleAcceptingFromTray extends SystemPresenceEvent {
  /// Creates the tray toggle event.
  const ToggleAcceptingFromTray();
}

/// Platform capability port for system tray state and background receive
/// notifications.
abstract interface class SystemPresencePort {
  /// Whether this platform exposes a desktop system tray.
  bool get supportsTray;

  /// Whether this platform can post background incoming-transfer notifications.
  bool get supportsBackgroundNotifications;

  /// Broadcast stream of host-originated presence events.
  Stream<SystemPresenceEvent> get events;

  /// Syncs the desktop system tray's close-to-tray preference and accepting
  /// indicator. No-op on platforms where [supportsTray] is `false`.
  Future<void> configureTray({
    required bool closeToTray,
    required bool accepting,
  });

  /// Syncs the native desktop window title bar / frame theme with the active
  /// app brightness. No-op on platforms where [supportsTray] is `false`.
  Future<void> setWindowTheme({required bool dark});

  /// Shows a background notification when the app is not actively focused.
  ///
  /// Returns `true` when the platform posted the notification, `false` when it
  /// was suppressed (e.g. app is already foreground, permission missing, or
  /// unsupported platform).
  Future<bool> showIncomingNotification({
    required String title,
    required String body,
    required String senderFingerprint,
  });

  /// Returns the sender fingerprint from a notification that cold-launched the
  /// app, clearing it so subsequent calls return `null`.
  Future<String?> takeInitialNotificationPeer();

  /// Releases platform channel handlers and internal streams.
  Future<void> dispose();
}

/// Null-object [SystemPresencePort] for platforms without tray or native
/// background notification support (Web, tests by default).
class NoopSystemPresence implements SystemPresencePort {
  /// Creates a no-op system presence port.
  const NoopSystemPresence();

  @override
  bool get supportsTray => false;

  @override
  bool get supportsBackgroundNotifications => false;

  @override
  Stream<SystemPresenceEvent> get events =>
      const Stream<SystemPresenceEvent>.empty();

  @override
  Future<void> configureTray({
    required bool closeToTray,
    required bool accepting,
  }) async {}

  @override
  Future<void> setWindowTheme({required bool dark}) async {}

  @override
  Future<bool> showIncomingNotification({
    required String title,
    required String body,
    required String senderFingerprint,
  }) async =>
      false;

  @override
  Future<String?> takeInitialNotificationPeer() async => null;

  @override
  Future<void> dispose() async {}
}
