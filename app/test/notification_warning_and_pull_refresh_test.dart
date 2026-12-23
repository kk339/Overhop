/// Tests for:
/// 1) Android notification permission warning lifecycle
///    (`AndroidForegroundService`, `HomeController`, `ErrorBanner`, `ListPane`);
/// 2) Mobile pull-to-refresh ("下拉刷新 = 重新扫描") on `ListPane`.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:overhop_app/bootstrap/app_deps.dart';
import 'package:overhop_app/data/fake/fake_backend.dart';
import 'package:overhop_app/data/fake/fake_peer_discovery.dart';
import 'package:overhop_app/data/real/android_foreground_service.dart';
import 'package:overhop_app/domain/models.dart';
import 'package:overhop_app/domain/peer_discovery.dart';
import 'package:overhop_app/ui/shell/shell_page.dart';
import 'package:overhop_app/ui/widgets/device_row.dart';
import 'package:overhop_app/ui/widgets/error_banner.dart';

import 'support/pump_app.dart';

const MethodChannel _foregroundChannel =
    MethodChannel('overhop/foreground_service');

void _mockForegroundChannel(Future<Object?> Function(MethodCall call) handler) {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(_foregroundChannel, handler);
  addTearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_foregroundChannel, null);
  });
}

/// Programmable [FakePeerDiscovery] that also implements [KeepAliveWarningControl].
class _WarningDiscovery extends FakePeerDiscovery
    implements KeepAliveWarningControl {
  _WarningDiscovery({
    required super.clock,
    super.peers,
  });

  String? _warning;
  bool _isNotificationWarning = false;
  int startCalls = 0;
  int fixCalls = 0;
  int refreshCalls = 0;
  bool clearOnFix = true;

  void setWarning(String? message, {bool notification = false}) {
    _warning = message;
    _isNotificationWarning = message != null && notification;
  }

  @override
  String? get multicastWarning => _warning;

  @override
  bool get isNotificationPermissionWarning => _isNotificationWarning;

  @override
  Future<void> start() async {
    startCalls++;
    await super.start();
  }

  @override
  Future<void> fixKeepAliveWarning() async {
    fixCalls++;
    if (clearOnFix) {
      _warning = null;
      _isNotificationWarning = false;
    }
  }

  @override
  Future<void> refreshKeepAliveWarning() async {
    refreshCalls++;
  }
}

DiscoveredPeer _onlinePeer(String fp, String alias) => DiscoveredPeer(
      fingerprint: fp,
      alias: alias,
      kind: DeviceKind.desktop,
      address: '192.168.1.42',
      port: 53317,
      isOnline: true,
      lastSeen: DateTime.utc(2026, 12, 23, 12, 0),
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('AndroidForegroundService notification permission lifecycle', () {
    test(
      'start() awaits requestNotificationPermission(openSettingsIfDenied: false) '
      'and sets no warning when user grants permission',
      () async {
        final Completer<bool> dialogDecision = Completer<bool>();
        Object? capturedArgs;
        int warningChanges = 0;

        _mockForegroundChannel((MethodCall call) async {
          switch (call.method) {
            case 'start':
              return <String, Object?>{'started': true};
            case 'status':
              return <String, Object?>{'running': true};
            case 'notificationPermission':
              return false;
            case 'requestNotificationPermission':
              capturedArgs = call.arguments;
              return dialogDecision.future;
          }
          return null;
        });

        final AndroidForegroundService service = AndroidForegroundService(
          enabled: true,
          onWarningChanged: () => warningChanges++,
        );

        final Future<void> starting = service.start();
        await Future<void>.delayed(Duration.zero);
        expect(
          service.warning,
          isNull,
          reason: 'must wait for the user decision instead of warning early',
        );

        dialogDecision.complete(true);
        await starting;

        expect(
          capturedArgs,
          <String, Object?>{'openSettingsIfDenied': false},
        );
        expect(service.warning, isNull);
        expect(service.isNotificationPermissionWarning, isFalse);
        expect(warningChanges, 0);
      },
    );

    test(
      'start() sets kNotificationPermissionWarning and fires onWarningChanged '
      'when denied, then requestNotificationPermission(openSettingsIfDenied: true) '
      'clears warning on grant',
      () async {
        bool granted = false;
        final List<Object?> requestArgs = <Object?>[];
        int warningChanges = 0;

        _mockForegroundChannel((MethodCall call) async {
          switch (call.method) {
            case 'start':
              return <String, Object?>{'started': true};
            case 'status':
              return <String, Object?>{'running': true};
            case 'notificationPermission':
              return granted;
            case 'requestNotificationPermission':
              requestArgs.add(call.arguments);
              return granted;
          }
          return null;
        });

        final AndroidForegroundService service = AndroidForegroundService(
          enabled: true,
          onWarningChanged: () => warningChanges++,
        );

        await service.start();
        expect(service.warning, kNotificationPermissionWarning);
        expect(service.isNotificationPermissionWarning, isTrue);
        expect(warningChanges, 1);
        expect(
          requestArgs.single,
          <String, Object?>{'openSettingsIfDenied': false},
        );

        // User taps "去开启" and grants permission.
        granted = true;
        final bool ok = await service.requestNotificationPermission(
          openSettingsIfDenied: true,
        );
        expect(ok, isTrue);
        expect(service.warning, isNull);
        expect(service.isNotificationPermissionWarning, isFalse);
        expect(warningChanges, 2);
        expect(
          requestArgs.last,
          <String, Object?>{'openSettingsIfDenied': true},
        );
      },
    );

    test(
      'ensureRunning() when service is already running re-checks '
      'notificationPermission and clears warning after returning from settings',
      () async {
        bool granted = false;
        int startCalls = 0;
        int warningChanges = 0;

        _mockForegroundChannel((MethodCall call) async {
          switch (call.method) {
            case 'start':
              startCalls++;
              return <String, Object?>{'started': true};
            case 'status':
              return <String, Object?>{'running': true};
            case 'notificationPermission':
              return granted;
            case 'requestNotificationPermission':
              return granted;
          }
          return null;
        });

        final AndroidForegroundService service = AndroidForegroundService(
          enabled: true,
          onWarningChanged: () => warningChanges++,
        );

        await service.start();
        expect(startCalls, 1);
        expect(service.warning, kNotificationPermissionWarning);
        expect(warningChanges, 1);

        // User enables notifications in Android system settings and returns.
        granted = true;
        await service.ensureRunning();

        expect(
          startCalls,
          1,
          reason: 'service is already running so start() must not be re-called',
        );
        expect(service.warning, isNull);
        expect(service.isNotificationPermissionWarning, isFalse);
        expect(warningChanges, 2);
      },
    );
  });

  group('HomeController + ErrorBanner in ListPane', () {
    testWidgets(
      'notification warning shows 去开启 and dismiss ×; tapping 去开启 calls '
      'fixKeepAliveWarning (not dead start()) and clears banner',
      (WidgetTester tester) async {
        useSurfaceSize(tester, const Size(390, 844));
        final FakeBackend backend = FakeBackend(mobile: true);
        addTearDown(backend.dispose);
        final _WarningDiscovery discovery = _WarningDiscovery(
          clock: backend.clock,
          peers: <DiscoveredPeer>[_onlinePeer('AAAA1111', 'Alice PC')],
        )..setWarning(kNotificationPermissionWarning, notification: true);
        addTearDown(discovery.dispose);

        final AppDeps deps = AppDeps(
          repo: backend.repo,
          discovery: discovery,
          transfer: backend.transfer,
          platform: backend.platform,
          clock: backend.clock,
          ids: backend.ids,
          config: testAppConfig,
        );

        await tester.pumpWidget(
          appWithScope(child: const ShellPage(), deps: deps),
        );
        await tester.pumpAndSettle();

        expect(find.byType(ErrorBanner), findsOneWidget);
        expect(find.text(kNotificationPermissionWarning), findsOneWidget);
        expect(find.text('去开启'), findsOneWidget);
        expect(
          find.byKey(const ValueKey<String>('error-banner-dismiss')),
          findsOneWidget,
        );

        final int startsBeforeTap = discovery.startCalls;
        await tester.tap(find.text('去开启'));
        await tester.pumpAndSettle();

        expect(discovery.fixCalls, 1);
        expect(
          discovery.startCalls,
          startsBeforeTap,
          reason: 'tapping 去开启 must call fixKeepAliveWarning, not start()',
        );
        expect(find.byType(ErrorBanner), findsNothing);
      },
    );

    testWidgets(
      'tapping × dismisses notification warning banner for the session',
      (WidgetTester tester) async {
        useSurfaceSize(tester, const Size(390, 844));
        final FakeBackend backend = FakeBackend(mobile: true);
        addTearDown(backend.dispose);
        final _WarningDiscovery discovery = _WarningDiscovery(
          clock: backend.clock,
          peers: <DiscoveredPeer>[_onlinePeer('AAAA1111', 'Alice PC')],
        )..setWarning(kNotificationPermissionWarning, notification: true);
        addTearDown(discovery.dispose);

        final AppDeps deps = AppDeps(
          repo: backend.repo,
          discovery: discovery,
          transfer: backend.transfer,
          platform: backend.platform,
          clock: backend.clock,
          ids: backend.ids,
          config: testAppConfig,
        );

        await tester.pumpWidget(
          appWithScope(child: const ShellPage(), deps: deps),
        );
        await tester.pumpAndSettle();

        expect(find.byType(ErrorBanner), findsOneWidget);
        await tester.tap(
          find.byKey(const ValueKey<String>('error-banner-dismiss')),
        );
        await tester.pumpAndSettle();

        expect(find.byType(ErrorBanner), findsNothing);
      },
    );

    testWidgets(
      'real DiscoveryFailed error shows 重试 without dismiss × and calls start()',
      (WidgetTester tester) async {
        useSurfaceSize(tester, const Size(390, 844));
        final FakeBackend backend = FakeBackend(mobile: true);
        addTearDown(backend.dispose);
        final _WarningDiscovery discovery = _WarningDiscovery(
          clock: backend.clock,
        );
        addTearDown(discovery.dispose);

        final AppDeps deps = AppDeps(
          repo: backend.repo,
          discovery: discovery,
          transfer: backend.transfer,
          platform: backend.platform,
          clock: backend.clock,
          ids: backend.ids,
          config: testAppConfig,
        );

        await tester.pumpWidget(
          appWithScope(child: const ShellPage(), deps: deps),
        );
        await tester.pumpAndSettle();

        discovery.fail('UDP 端口 53317 已被占用');
        await tester.pumpAndSettle();

        expect(find.byType(ErrorBanner), findsOneWidget);
        expect(find.text('UDP 端口 53317 已被占用'), findsOneWidget);
        expect(find.text('重试'), findsOneWidget);
        expect(
          find.byKey(const ValueKey<String>('error-banner-dismiss')),
          findsNothing,
          reason: 'hard discovery errors must not be dismissible',
        );

        final int startsBeforeRetry = discovery.startCalls;
        await tester.tap(find.text('重试'));
        await tester.pumpAndSettle();

        expect(discovery.startCalls, startsBeforeRetry + 1);
        expect(discovery.fixCalls, 0);
        expect(find.byType(ErrorBanner), findsNothing);
      },
    );
  });

  group('Mobile ListPane pull-to-refresh', () {
    testWidgets(
      'dragging down on mobile device list (even with 1 device) triggers rescan()',
      (WidgetTester tester) async {
        useSurfaceSize(tester, const Size(390, 844));
        final FakeBackend backend = FakeBackend(
          mobile: true,
          online: <DiscoveredPeer>[_onlinePeer('AAAA1111', 'Alice PC')],
        );
        addTearDown(backend.dispose);

        await pumpShell(tester, backend: backend, settle: true);

        expect(
          find.byKey(const ValueKey<String>('mobile-device-refresh-indicator')),
          findsOneWidget,
        );
        expect(find.widgetWithText(DeviceRow, 'Alice PC'), findsOneWidget);
        expect(backend.discovery.rescanCount, 0);

        await tester.drag(find.byType(ListView), const Offset(0, 320));
        await tester.pumpAndSettle();

        expect(backend.discovery.rescanCount, 1);
      },
    );

    testWidgets(
      'dragging down on mobile empty device list triggers rescan()',
      (WidgetTester tester) async {
        useSurfaceSize(tester, const Size(390, 844));
        final FakeBackend backend = FakeBackend(mobile: true);
        addTearDown(backend.dispose);

        await pumpShell(tester, backend: backend, settle: true);

        expect(
          find.byKey(const ValueKey<String>('mobile-device-refresh-indicator')),
          findsOneWidget,
        );
        expect(backend.discovery.rescanCount, 0);

        await tester.drag(
          find.byType(SingleChildScrollView),
          const Offset(0, 320),
        );
        await tester.pumpAndSettle();

        expect(backend.discovery.rescanCount, 1);
      },
    );

    testWidgets(
      'desktop ListPane does not render a RefreshIndicator',
      (WidgetTester tester) async {
        useSurfaceSize(tester, const Size(1200, 800));
        final FakeBackend backend = FakeBackend(
          mobile: false,
          online: <DiscoveredPeer>[_onlinePeer('AAAA1111', 'Alice PC')],
        );
        addTearDown(backend.dispose);

        await pumpShell(tester, backend: backend, settle: true);

        expect(find.byType(RefreshIndicator), findsNothing);
        expect(
          find.byKey(const ValueKey<String>('mobile-device-refresh-indicator')),
          findsNothing,
        );
      },
    );
  });
}
