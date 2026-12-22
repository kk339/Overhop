/// Tests for system tray sync, background receive notifications, persistent
/// settings (`closeToTray`, `notifyOnBackgroundReceive`), `SettingsBody`
/// switches, and `ShellPage` notification navigation.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:overhop_app/app.dart';
import 'package:overhop_app/data/real/native_system_presence.dart';
import 'package:overhop_app/data/real/system_platform_ports.dart';
import 'package:overhop_app/domain/models.dart';
import 'package:overhop_app/domain/system_presence.dart';
import 'package:overhop_app/ui/appearance.dart';
import 'package:overhop_app/ui/shell/shell_module.dart';
import 'package:overhop_app/ui/widgets/overhop_widgets.dart';
import 'package:path/path.dart' as p;

import '../support/fakes.dart';
import '../support/pump_app.dart';

class TrayCall {
  const TrayCall({required this.closeToTray, required this.accepting});

  final bool closeToTray;
  final bool accepting;
}

class NotificationCall {
  const NotificationCall({
    required this.title,
    required this.body,
    required this.senderFingerprint,
  });

  final String title;
  final String body;
  final String senderFingerprint;
}

class FakeSystemPresencePort implements SystemPresencePort {
  FakeSystemPresencePort({
    this.supportsTray = true,
    this.supportsBackgroundNotifications = true,
    String? initialNotificationPeer,
  }) : _initialNotificationPeer = initialNotificationPeer;

  @override
  final bool supportsTray;

  @override
  final bool supportsBackgroundNotifications;

  String? _initialNotificationPeer;
  final StreamController<SystemPresenceEvent> _events =
      StreamController<SystemPresenceEvent>.broadcast();

  final List<TrayCall> trayCalls = <TrayCall>[];
  final List<bool> windowThemes = <bool>[];
  final List<NotificationCall> notifications = <NotificationCall>[];

  @override
  Stream<SystemPresenceEvent> get events => _events.stream;

  void emit(SystemPresenceEvent event) {
    if (!_events.isClosed) {
      _events.add(event);
    }
  }

  @override
  Future<void> configureTray({
    required bool closeToTray,
    required bool accepting,
  }) async {
    trayCalls.add(TrayCall(closeToTray: closeToTray, accepting: accepting));
  }

  @override
  Future<void> setWindowTheme({required bool dark}) async {
    windowThemes.add(dark);
  }

  @override
  Future<bool> showIncomingNotification({
    required String title,
    required String body,
    required String senderFingerprint,
  }) async {
    notifications.add(
      NotificationCall(
        title: title,
        body: body,
        senderFingerprint: senderFingerprint,
      ),
    );
    return true;
  }

  @override
  Future<String?> takeInitialNotificationPeer() async {
    final String? peer = _initialNotificationPeer;
    _initialNotificationPeer = null;
    return peer;
  }

  @override
  Future<void> dispose() async {
    await _events.close();
  }
}

DiscoveredPeer _senderPeer({
  String fingerprint = 'AAAA1111',
  String alias = 'Alice Laptop',
}) =>
    DiscoveredPeer(
      fingerprint: fingerprint,
      alias: alias,
      kind: DeviceKind.desktop,
      address: '192.168.1.20',
      port: 49494,
      isOnline: true,
      lastSeen: fixedEpoch,
    );

ReceivedTransfer _fileEvent({
  required DiscoveredPeer sender,
  required String id,
  required String fileName,
  String? folderName,
  int folderFiles = 0,
}) =>
    ReceivedTransfer(
      sender: sender,
      file: IncomingFile(
        fileId: id,
        fileName: fileName,
        size: 1024,
        sha256: '00' * 32,
        savedPath: '/received/$fileName',
      ),
      folderName: folderName,
      folderFiles: folderFiles,
    );

void main() {
  group('ShellPage tray sync & presence events', () {
    testWidgets(
      'syncs configureTray on startup, on closeToTray/accepting toggles, and '
      'on ToggleAcceptingFromTray',
      (WidgetTester tester) async {
        useSurfaceSize(tester, const Size(1200, 800));
        final FakeBackend backend = FakeBackend.threeDevices();
        addTearDown(backend.dispose);
        final FakeSystemPresencePort presence = FakeSystemPresencePort(
          supportsTray: true,
          supportsBackgroundNotifications: true,
        );
        addTearDown(presence.dispose);

        await pumpShell(
          tester,
          backend: backend,
          systemPresence: presence,
          initialModule: ShellModule.settings,
          settle: true,
        );

        expect(presence.trayCalls.length, 1);
        expect(presence.trayCalls.last.closeToTray, isTrue);
        expect(presence.trayCalls.last.accepting, isTrue);

        // Toggle closeToTray off in SettingsBody.
        final Finder closeToTraySwitch =
            find.byKey(const ValueKey<String>('settings-close-to-tray'));
        expect(closeToTraySwitch, findsOneWidget);
        await tester.ensureVisible(closeToTraySwitch);
        await tester.tap(closeToTraySwitch);
        await tester.pumpAndSettle();

        expect(presence.trayCalls.length, 2);
        expect(presence.trayCalls.last.closeToTray, isFalse);
        expect(presence.trayCalls.last.accepting, isTrue);
        expect((await backend.platform.loadSettings()).closeToTray, isFalse);

        // Flip accepting from the tray menu.
        presence.emit(const ToggleAcceptingFromTray());
        await tester.pumpAndSettle();

        expect(backend.transfer.accepting, isFalse);
        expect((await backend.platform.loadSettings()).acceptByDefault, isFalse);
        expect(presence.trayCalls.length, 3);
        expect(presence.trayCalls.last.closeToTray, isFalse);
        expect(presence.trayCalls.last.accepting, isFalse);

        // Toggle back on from tray menu.
        presence.emit(const ToggleAcceptingFromTray());
        await tester.pumpAndSettle();

        expect(backend.transfer.accepting, isTrue);
        expect(presence.trayCalls.length, 4);
        expect(presence.trayCalls.last.accepting, isTrue);
      },
    );

    testWidgets(
      'OpenPeerFromNotification navigates from settings directly to peer '
      'conversation timeline',
      (WidgetTester tester) async {
        useSurfaceSize(tester, const Size(1200, 800));
        final FakeBackend backend = FakeBackend.threeDevices();
        addTearDown(backend.dispose);
        final FakeSystemPresencePort presence = FakeSystemPresencePort();
        addTearDown(presence.dispose);

        await pumpShell(
          tester,
          backend: backend,
          systemPresence: presence,
          initialModule: ShellModule.settings,
          settle: true,
        );

        expect(find.text('偏好设置'), findsOneWidget);

        // Fingerprint with lowercase + colons should still match AAAA1111.
        presence.emit(const OpenPeerFromNotification('aa:aa:11:11'));
        await tester.pumpAndSettle();

        expect(find.text('偏好设置'), findsNothing);
        expect(find.text('Alice Laptop'), findsWidgets);
        // Conversation timeline composer is visible on the right pane.
        expect(find.byType(TextField), findsWidgets);
      },
    );

    testWidgets(
      'takeInitialNotificationPeer opens peer detail directly on narrow phone',
      (WidgetTester tester) async {
        useSurfaceSize(tester, const Size(390, 844));
        final FakeBackend backend = FakeBackend(
          mobile: true,
          devices: <PeerDevice>[
            const PeerDevice(
              fingerprint: 'BBBB2222',
              alias: 'Bob Phone',
              kind: DeviceKind.mobile,
              isOnline: false,
              lastPort: 49494,
            ),
          ],
        );
        addTearDown(backend.dispose);
        final FakeSystemPresencePort presence = FakeSystemPresencePort(
          supportsTray: false,
          supportsBackgroundNotifications: true,
          initialNotificationPeer: 'BBBB2222',
        );
        addTearDown(presence.dispose);

        await pumpShell(
          tester,
          backend: backend,
          systemPresence: presence,
          settle: true,
        );

        // Detail pane for Bob Phone should be open directly on cold launch.
        expect(find.text('Bob Phone'), findsWidgets);
        expect(find.byTooltip('返回列表'), findsOneWidget);
        expect(
          find.byKey(const ValueKey<String>('phone-conversation-detail-button')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'syncs setWindowTheme on initial light mode and live theme switches',
      (WidgetTester tester) async {
        useSurfaceSize(tester, const Size(1200, 800));
        tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
        addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
        AppearanceController.instance.hydrateFromWire(
          themeMode: 'system',
          accent: 'blue',
        );
        addTearDown(() {
          AppearanceController.instance.hydrateFromWire(
            themeMode: 'system',
            accent: 'blue',
          );
        });

        final FakeBackend backend = FakeBackend.threeDevices();
        addTearDown(backend.dispose);
        final FakeSystemPresencePort presence = FakeSystemPresencePort(
          supportsTray: true,
          supportsBackgroundNotifications: true,
        );
        addTearDown(presence.dispose);

        await tester.pumpWidget(
          OverhopApp(deps: testDeps(backend, systemPresence: presence)),
        );
        await tester.pumpAndSettle();

        expect(presence.windowThemes, <bool>[false]);

        // Switch explicitly to dark mode.
        AppearanceController.instance.setThemeMode(ThemeMode.dark);
        await tester.pumpAndSettle();
        expect(presence.windowThemes, <bool>[false, true]);

        // Switch explicitly back to light mode.
        AppearanceController.instance.setThemeMode(ThemeMode.light);
        await tester.pumpAndSettle();
        expect(presence.windowThemes, <bool>[false, true, false]);

        // Follow system brightness when system switches to dark.
        AppearanceController.instance.setThemeMode(ThemeMode.system);
        await tester.pumpAndSettle();
        expect(presence.windowThemes, <bool>[false, true, false]);

        tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
        await tester.pumpAndSettle();
        expect(presence.windowThemes, <bool>[false, true, false, true]);
      },
    );
  });

  group('ShellPage background receive notifications', () {
    testWidgets(
      'notifies for single file, coalesces 3-file burst into 1 notification, '
      'notifies for folder and text, and suppresses when disabled',
      (WidgetTester tester) async {
        useSurfaceSize(tester, const Size(1200, 800));
        final FakeBackend backend = FakeBackend.threeDevices();
        addTearDown(backend.dispose);
        final FakeSystemPresencePort presence = FakeSystemPresencePort(
          supportsTray: true,
          supportsBackgroundNotifications: true,
        );
        addTearDown(presence.dispose);

        await pumpShell(
          tester,
          backend: backend,
          systemPresence: presence,
          initialModule: ShellModule.settings,
          settle: true,
        );

        final DiscoveredPeer alice = _senderPeer();

        // 1. Single file arrival.
        backend.transfer.emitReceived(
          _fileEvent(sender: alice, id: 'f1', fileName: 'report.pdf'),
        );
        await tester.pump(const Duration(milliseconds: 400));

        expect(presence.notifications.length, 1);
        expect(presence.notifications.last.title, '收到来自 Alice Laptop 的文件');
        expect(presence.notifications.last.body, 'report.pdf');
        expect(presence.notifications.last.senderFingerprint, 'AAAA1111');

        // 2. Rapid 3-file burst coalesces into one notification.
        backend.transfer.emitReceived(
          _fileEvent(sender: alice, id: 'f2', fileName: 'photo1.jpg'),
        );
        await tester.pump(const Duration(milliseconds: 100));
        backend.transfer.emitReceived(
          _fileEvent(sender: alice, id: 'f3', fileName: 'photo2.jpg'),
        );
        await tester.pump(const Duration(milliseconds: 100));
        backend.transfer.emitReceived(
          _fileEvent(sender: alice, id: 'f4', fileName: 'photo3.jpg'),
        );
        expect(presence.notifications.length, 1);
        await tester.pump(const Duration(milliseconds: 400));

        expect(presence.notifications.length, 2);
        expect(
          presence.notifications.last.title,
          '收到来自 Alice Laptop 的 3 个文件',
        );
        expect(presence.notifications.last.senderFingerprint, 'AAAA1111');

        // 3. Folder arrival.
        backend.transfer.emitReceived(
          _fileEvent(
            sender: alice,
            id: 'f5',
            fileName: 'a.txt',
            folderName: 'DesignAssets',
            folderFiles: 2,
          ),
        );
        backend.transfer.emitReceived(
          _fileEvent(
            sender: alice,
            id: 'f6',
            fileName: 'b.txt',
            folderName: 'DesignAssets',
            folderFiles: 2,
          ),
        );
        await tester.pump(const Duration(milliseconds: 400));

        expect(presence.notifications.length, 3);
        expect(presence.notifications.last.title, '收到来自 Alice Laptop 的文件夹');
        expect(presence.notifications.last.body, 'DesignAssets');

        // 4. Text message arrival (immediate, with truncated preview).
        final String longText = '你好世界 ' * 30;
        backend.transfer.emitReceivedText(
          ReceivedText(sender: alice, id: 'txt-1', text: longText),
        );
        await tester.pump();

        expect(presence.notifications.length, 4);
        expect(presence.notifications.last.title, 'Alice Laptop 发来一条消息');
        expect(presence.notifications.last.body.length, lessThanOrEqualTo(80));
        expect(presence.notifications.last.body, endsWith('…'));

        // 5. Turn off notifyOnBackgroundReceive in SettingsBody and verify
        // both files and text are suppressed.
        final Finder notifySwitch = find.byKey(
          const ValueKey<String>('settings-notify-background-receive'),
        );
        expect(notifySwitch, findsOneWidget);
        await tester.ensureVisible(notifySwitch);
        await tester.tap(notifySwitch);
        await tester.pumpAndSettle();

        expect(
          (await backend.platform.loadSettings()).notifyOnBackgroundReceive,
          isFalse,
        );

        backend.transfer.emitReceived(
          _fileEvent(sender: alice, id: 'f7', fileName: 'silent.pdf'),
        );
        backend.transfer.emitReceivedText(
          ReceivedText(sender: alice, id: 'txt-2', text: 'silent text'),
        );
        await tester.pump(const Duration(milliseconds: 400));

        expect(presence.notifications.length, 4);
      },
    );
  });

  group('SettingsBody 后台与通知 visibility & persistence', () {
    testWidgets(
      'renders both switches on desktop when tray & notifications supported',
      (WidgetTester tester) async {
        useSurfaceSize(tester, const Size(1200, 800));
        final FakeBackend backend = FakeBackend.threeDevices();
        addTearDown(backend.dispose);
        final FakeSystemPresencePort presence = FakeSystemPresencePort(
          supportsTray: true,
          supportsBackgroundNotifications: true,
        );
        addTearDown(presence.dispose);

        await pumpShell(
          tester,
          backend: backend,
          systemPresence: presence,
          initialModule: ShellModule.settings,
          settle: true,
        );

        expect(find.text('后台与通知'), findsOneWidget);
        expect(find.text('关闭窗口时最小化到托盘'), findsOneWidget);
        expect(find.text('点击关闭按钮时留在右下角托盘继续收发文件'), findsOneWidget);
        expect(find.text('后台收到消息时通知'), findsOneWidget);
        expect(find.text('应用在后台时弹出系统通知，点击直达对应会话'), findsOneWidget);
      },
    );

    testWidgets(
      'renders only notification switch on phone when supportsTray is false',
      (WidgetTester tester) async {
        useSurfaceSize(tester, const Size(390, 844));
        final FakeBackend backend = FakeBackend(mobile: true);
        addTearDown(backend.dispose);
        final FakeSystemPresencePort presence = FakeSystemPresencePort(
          supportsTray: false,
          supportsBackgroundNotifications: true,
        );
        addTearDown(presence.dispose);

        await pumpShell(
          tester,
          backend: backend,
          systemPresence: presence,
          initialModule: ShellModule.settings,
          settle: true,
        );

        expect(find.text('后台与通知'), findsOneWidget);
        expect(find.text('关闭窗口时最小化到托盘'), findsNothing);
        expect(find.text('后台收到消息时通知'), findsOneWidget);

        final Finder notifySwitch = find.byKey(
          const ValueKey<String>('settings-notify-background-receive'),
        );
        expect(tester.widget<OverhopSwitch>(notifySwitch).value, isTrue);
        await tester.ensureVisible(notifySwitch);
        await tester.tap(notifySwitch);
        await tester.pumpAndSettle();

        expect(tester.widget<OverhopSwitch>(notifySwitch).value, isFalse);
        expect(
          (await backend.platform.loadSettings()).notifyOnBackgroundReceive,
          isFalse,
        );
      },
    );

    testWidgets(
      'hides 后台与通知 section when neither capability is supported',
      (WidgetTester tester) async {
        useSurfaceSize(tester, const Size(1200, 800));
        final FakeBackend backend = FakeBackend.threeDevices();
        addTearDown(backend.dispose);

        await pumpShell(
          tester,
          backend: backend,
          initialModule: ShellModule.settings,
          settle: true,
        );

        expect(find.text('后台与通知'), findsNothing);
      },
    );
  });

  group('SystemPlatformPorts settings.json round-trip', () {
    late Directory root;
    late Directory saveDir;
    late String settingsPath;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('overhop_presence_cfg_');
      saveDir = Directory(p.join(root.path, 'received'));
      settingsPath = p.join(root.path, 'settings.json');
    });

    tearDown(() async {
      if (await root.exists()) {
        await root.delete(recursive: true);
      }
    });

    SystemPlatformPorts createPorts() => SystemPlatformPorts(
          settingsPath: settingsPath,
          defaultAlias: 'Desk',
          defaultSaveDirectory: saveDir.path,
        );

    test('defaults closeToTray & notifyOnBackgroundReceive to true when absent',
        () async {
      final File file = File(settingsPath);
      await file.parent.create(recursive: true);
      await file.writeAsString(
        jsonEncode(<String, Object?>{
          'settingsVersion': 3,
          'alias': 'OldInstall',
          'saveDirectory': saveDir.path,
          'acceptByDefault': true,
        }),
        flush: true,
      );

      final AppSettings loaded = await createPorts().loadSettings();
      expect(loaded.closeToTray, isTrue);
      expect(loaded.notifyOnBackgroundReceive, isTrue);
    });

    test('persists and reloads closeToTray & notifyOnBackgroundReceive',
        () async {
      final SystemPlatformPorts ports = createPorts();
      final AppSettings base = await ports.loadSettings();
      await ports.saveSettings(
        base.copyWith(
          closeToTray: false,
          notifyOnBackgroundReceive: false,
        ),
      );

      final Map<String, Object?> raw =
          jsonDecode(await File(settingsPath).readAsString())
              as Map<String, Object?>;
      expect(raw['closeToTray'], isFalse);
      expect(raw['notifyOnBackgroundReceive'], isFalse);

      final AppSettings reloaded = await createPorts().loadSettings();
      expect(reloaded.closeToTray, isFalse);
      expect(reloaded.notifyOnBackgroundReceive, isFalse);
    });
  });

  group('NativeSystemPresence MethodChannel contracts', () {
    const MethodChannel windowsChannel = MethodChannel('overhop/desktop_tray');
    const MethodChannel androidChannel =
        MethodChannel('overhop/system_notifications');

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(windowsChannel, null);
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(androidChannel, null);
    });

    test('Windows adapter invokes overhop/desktop_tray contract', () async {
      final List<MethodCall> calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(windowsChannel, (MethodCall call) async {
        calls.add(call);
        if (call.method == 'showNotification') {
          return true;
        }
        return null;
      });

      final NativeSystemPresence presence = NativeSystemPresence(
        isWindows: true,
        isAndroid: false,
      );
      addTearDown(presence.dispose);

      expect(presence.supportsTray, isTrue);
      expect(presence.supportsBackgroundNotifications, isTrue);

      await presence.configureTray(closeToTray: false, accepting: true);
      await presence.setWindowTheme(dark: true);
      await presence.setWindowTheme(dark: false);
      final bool shown = await presence.showIncomingNotification(
        title: 'Title',
        body: 'Body',
        senderFingerprint: 'FP1',
      );
      expect(shown, isTrue);
      expect(calls[0].method, 'configureTray');
      expect(
        calls[0].arguments,
        <String, Object>{'closeToTray': false, 'accepting': true},
      );
      expect(calls[1].method, 'setWindowTheme');
      expect(calls[1].arguments, <String, Object>{'dark': true});
      expect(calls[2].method, 'setWindowTheme');
      expect(calls[2].arguments, <String, Object>{'dark': false});
      expect(calls[3].method, 'showNotification');
      expect(
        calls[3].arguments,
        <String, Object>{
          'title': 'Title',
          'body': 'Body',
          'senderFingerprint': 'FP1',
        },
      );

      // Simulate native → Dart callbacks.
      final List<SystemPresenceEvent> received = <SystemPresenceEvent>[];
      final StreamSubscription<SystemPresenceEvent> sub =
          presence.events.listen(received.add);
      addTearDown(sub.cancel);

      await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .handlePlatformMessage(
        'overhop/desktop_tray',
        const StandardMethodCodec().encodeMethodCall(
          const MethodCall('onToggleAccepting'),
        ),
        (ByteData? _) {},
      );
      await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .handlePlatformMessage(
        'overhop/desktop_tray',
        const StandardMethodCodec().encodeMethodCall(
          const MethodCall('onNotificationTap', 'FP1'),
        ),
        (ByteData? _) {},
      );
      await Future<void>.delayed(Duration.zero);

      expect(received.length, 2);
      expect(received[0], isA<ToggleAcceptingFromTray>());
      expect(
        received[1],
        isA<OpenPeerFromNotification>()
            .having((OpenPeerFromNotification e) => e.senderFingerprint, 'fp', 'FP1'),
      );
    });

    test('Android adapter invokes overhop/system_notifications contract',
        () async {
      final List<MethodCall> calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(androidChannel, (MethodCall call) async {
        calls.add(call);
        if (call.method == 'showNotification') {
          return true;
        }
        if (call.method == 'takeInitialNotificationPeer') {
          return 'PEER99';
        }
        return null;
      });

      final NativeSystemPresence presence = NativeSystemPresence(
        isWindows: false,
        isAndroid: true,
      );
      addTearDown(presence.dispose);

      expect(presence.supportsTray, isFalse);
      expect(presence.supportsBackgroundNotifications, isTrue);

      expect(await presence.takeInitialNotificationPeer(), 'PEER99');
      expect(await presence.takeInitialNotificationPeer(), isNull);
      await presence.setWindowTheme(dark: true);
      expect(
        await presence.showIncomingNotification(
          title: 'T',
          body: 'B',
          senderFingerprint: 'PEER99',
        ),
        isTrue,
      );

      expect(calls.map((MethodCall c) => c.method).toList(), <String>[
        'takeInitialNotificationPeer',
        'showNotification',
      ]);
      expect(
        calls[1].arguments,
        <String, Object>{
          'title': 'T',
          'body': 'B',
          'senderFingerprint': 'PEER99',
        },
      );
    });
  });
}
