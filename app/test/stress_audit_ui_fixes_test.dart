/// Regression tests for the 5 verified UI/controller fixes:
///  * P0-1: `LocalInfoSheet` at `320×640 @ 1.3x` and `640×360 @ 1.0x` (0 overflow,
///    actions tappable, zero-icon/zero-image invariant preserved);
///  * P1-1: Desktop multi-select `Esc` exits multi-select immediately after
///    `⋮ → 多选` AND after dismissing the forward target picker;
///  * P1-2: Archiving an offline peer with a stored `devices` row hides it from
///    the home offline list, keeps it in 「已归档」, restores it on unarchive,
///    and still shows it if it comes back online;
///  * P1-3: Landscape `640×360 @ 1.0x` zero overflow on Quick-Send sheet and
///    3-item Save-Location sheet;
///  * P1-4: Re-entrancy guard on `HomeController.retryDiscovery()` so rapid
///    3× taps on 「去开启」 invoke `fixKeepAliveWarning()` strictly once.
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
import 'package:overhop_app/domain/selectors.dart';
import 'package:overhop_app/ui/shell/detail_pane.dart';
import 'package:overhop_app/ui/shell/shell_module.dart';
import 'package:overhop_app/ui/shell/shell_page.dart';
import 'package:overhop_app/ui/widgets/device_row.dart';
import 'package:overhop_app/ui/widgets/error_banner.dart';
import 'package:overhop_app/ui/widgets/local_info_sheet.dart';

import 'support/pump_app.dart';

DiscoveredPeer _onlinePeer(
  String fp,
  String alias, {
  DeviceKind kind = DeviceKind.desktop,
  String address = '192.168.1.42',
  int port = 53317,
}) =>
    DiscoveredPeer(
      fingerprint: fp,
      alias: alias,
      kind: kind,
      address: address,
      port: port,
      isOnline: true,
      lastSeen: fixedEpoch,
    );

class _PendingWarningDiscovery extends FakePeerDiscovery
    implements KeepAliveWarningControl {
  _PendingWarningDiscovery({
    required super.clock,
    super.peers,
  });

  String? _warning = kNotificationPermissionWarning;
  bool _isNotificationWarning = true;
  int fixCalls = 0;
  Completer<void>? pendingFix;

  @override
  String? get multicastWarning => _warning;

  @override
  bool get isNotificationPermissionWarning => _isNotificationWarning;

  @override
  Future<void> fixKeepAliveWarning() async {
    fixCalls++;
    final Completer<void>? gate = pendingFix;
    if (gate != null) {
      await gate.future;
    }
    _warning = null;
    _isNotificationWarning = false;
  }

  @override
  Future<void> refreshKeepAliveWarning() async {}
}

Future<void> _openLocalInfoHost(
  WidgetTester tester, {
  required Size size,
  double textScale = 1.0,
}) async {
  useSurfaceSize(tester, size);
  final List<String> clipboardWrites = <String>[];
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(SystemChannels.platform,
          (MethodCall call) async {
    if (call.method == 'Clipboard.setData') {
      final Map<Object?, Object?>? args =
          call.arguments as Map<Object?, Object?>?;
      final Object? text = args?['text'];
      if (text is String) {
        clipboardWrites.add(text);
      }
      return null;
    }
    return null;
  });
  addTearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
  });

  await pumpApp(
    tester,
    MediaQuery(
      data: MediaQueryData(
        size: size,
        textScaler: TextScaler.linear(textScale),
      ),
      child: Scaffold(
        body: Builder(
          builder: (BuildContext context) => TextButton(
            onPressed: () => showLocalInfoSheet(
              context,
              alias: '我的随身测试设备',
              address: '192.168.123.234',
              port: 53317,
              fingerprint: 'AB12CD34EF567890AB12CD34',
            ),
            child: const Text('open-local-info'),
          ),
        ),
      ),
    ),
    settle: true,
  );
  await tester.tap(find.text('open-local-info'));
  await tester.pumpAndSettle();
}

void main() {
  group('P0-1: LocalInfoSheet small / large-font / landscape layout', () {
    testWidgets('320×640 @ 1.3x: zero overflow and actions are tappable',
        (WidgetTester tester) async {
      await _openLocalInfoHost(
        tester,
        size: const Size(320, 640),
        textScale: 1.3,
      );

      expect(tester.takeException(), isNull);
      expect(find.byKey(kLocalInfoSheetKey), findsOneWidget);

      final Finder copyBtn = find.text('复制地址');
      final Finder doneBtn = find.text('完成');
      await tester.ensureVisible(copyBtn);
      await tester.pumpAndSettle();
      await tester.tap(copyBtn);
      await tester.pumpAndSettle();
      expect(find.text('已复制'), findsOneWidget);

      await tester.ensureVisible(doneBtn);
      await tester.pumpAndSettle();
      await tester.tap(doneBtn);
      await tester.pumpAndSettle();
      expect(find.byKey(kLocalInfoSheetKey), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
        '640×360 @ 1.0x landscape: zero overflow, actions reachable, zero icons/images',
        (WidgetTester tester) async {
      await _openLocalInfoHost(
        tester,
        size: const Size(640, 360),
        textScale: 1.0,
      );

      expect(tester.takeException(), isNull);
      expect(find.byKey(kLocalInfoSheetKey), findsOneWidget);
      final int visibleMediaObjects = find
          .descendant(
            of: find.byKey(kLocalInfoSheetKey),
            matching: find.byWidgetPredicate(
              (Widget w) => w is Image || w is Icon,
            ),
          )
          .evaluate()
          .length;
      expect(visibleMediaObjects, 0);

      final Finder copyBtn = find.text('复制地址');
      final Finder doneBtn = find.text('完成');
      await tester.ensureVisible(copyBtn);
      await tester.pumpAndSettle();
      await tester.tap(copyBtn);
      await tester.pumpAndSettle();
      expect(find.text('已复制'), findsOneWidget);

      await tester.ensureVisible(doneBtn);
      await tester.pumpAndSettle();
      await tester.tap(doneBtn);
      await tester.pumpAndSettle();
      expect(find.byKey(kLocalInfoSheetKey), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  group('P1-1: Desktop multi-select Esc exits cleanly', () {
    FakeBackend desktopBackend() {
      final FakeBackend backend = FakeBackend(
        mobile: false,
        devices: const <PeerDevice>[
          PeerDevice(
            fingerprint: 'AAAA1111',
            alias: 'Alice Laptop',
            kind: DeviceKind.desktop,
            lastPort: 53317,
          ),
          PeerDevice(
            fingerprint: 'BBBB2222',
            alias: 'Bob Workstation',
            kind: DeviceKind.desktop,
            lastPort: 53317,
          ),
        ],
        online: <DiscoveredPeer>[
          _onlinePeer('AAAA1111', 'Alice Laptop'),
          _onlinePeer('BBBB2222', 'Bob Workstation', address: '192.168.1.43'),
        ],
      );
      final Conversation conv = backend.repo.addConversation(
        id: 'c-alice',
        deviceFingerprint: 'AAAA1111',
        lastMessageAt: fixedEpoch,
        lastPreview: 'hello desktop',
      );
      backend.repo.addMessage(
        id: 'm-1',
        conversationId: conv.id,
        direction: MessageDirection.incoming,
        status: MessageStatus.done,
        kind: MessageKind.text,
        textBody: 'hello desktop',
        createdAt: fixedEpoch,
      );
      return backend;
    }

    testWidgets('Esc exits immediately after header ⋮ → 多选',
        (WidgetTester tester) async {
      useSurfaceSize(tester, const Size(1280, 800));
      final FakeBackend backend = desktopBackend();
      addTearDown(backend.dispose);

      await pumpShell(
        tester,
        backend: backend,
        settle: true,
        initialPeer: const PeerDevice(
          fingerprint: 'AAAA1111',
          alias: 'Alice Laptop',
          kind: DeviceKind.desktop,
          isOnline: true,
          lastPort: 53317,
        ),
      );

      await tester.tap(
        find.descendant(
          of: find.byType(DetailPane),
          matching: find.byTooltip('更多'),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey<String>('fast-menu-multiSelect')),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey<String>('selection-forward')),
        findsOneWidget,
      );

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey<String>('selection-forward')),
        findsNothing,
      );
    });

    testWidgets(
        'Esc closes forward picker without leaving selection, then second Esc '
        'exits multi-select', (WidgetTester tester) async {
      useSurfaceSize(tester, const Size(1280, 800));
      final FakeBackend backend = desktopBackend();
      addTearDown(backend.dispose);

      await pumpShell(
        tester,
        backend: backend,
        settle: true,
        initialPeer: const PeerDevice(
          fingerprint: 'AAAA1111',
          alias: 'Alice Laptop',
          kind: DeviceKind.desktop,
          isOnline: true,
          lastPort: 53317,
        ),
      );

      // Enter multi-select via header ⋮ → 多选.
      await tester.tap(
        find.descendant(
          of: find.byType(DetailPane),
          matching: find.byTooltip('更多'),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey<String>('fast-menu-multiSelect')),
      );
      await tester.pumpAndSettle();

      // Select all messages and open the forward target picker dialog.
      await tester.tap(find.text('全选'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey<String>('selection-forward')));
      await tester.pumpAndSettle();
      expect(find.text('转发到'), findsOneWidget);

      // First Esc closes the dialog while staying in multi-select mode.
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.text('转发到'), findsNothing);
      expect(
        find.byKey(const ValueKey<String>('selection-forward')),
        findsOneWidget,
      );

      // Second Esc exits multi-select mode on the thread.
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey<String>('selection-forward')),
        findsNothing,
      );
    });
  });

  group('P1-2: Archiving an offline peer with a stored devices row', () {
    test('mergeDeviceCards omits archived-only offline peer, keeps if online',
        () {
      const PeerDevice offlineDevice = PeerDevice(
        fingerprint: 'BBBB2222',
        alias: 'Bob Phone',
        kind: DeviceKind.mobile,
        lastPort: 53317,
      );

      // Offline + archived-only -> omitted from home list.
      final List<PeerDevice> hidden = mergeDeviceCards(
        online: const <DiscoveredPeer>[],
        conversations: const <Conversation>[],
        devices: const <PeerDevice>[offlineDevice],
        archivedOnlyFingerprints: const <String>{'bb:bb:22:22'},
      );
      expect(hidden, isEmpty);

      // Same peer comes back online -> shown in online section.
      final List<PeerDevice> backOnline = mergeDeviceCards(
        online: <DiscoveredPeer>[
          _onlinePeer('BBBB2222', 'Bob Phone', kind: DeviceKind.mobile),
        ],
        conversations: const <Conversation>[],
        devices: const <PeerDevice>[offlineDevice],
        archivedOnlyFingerprints: const <String>{'BBBB2222'},
      );
      expect(backOnline, hasLength(1));
      expect(backOnline.single.isOnline, isTrue);
      expect(backOnline.single.fingerprint, 'BBBB2222');
    });

    testWidgets(
        'archiving offline peer with devices row hides it from home, keeps it '
        'in 已归档, and unarchiving restores it to home',
        (WidgetTester tester) async {
      useSurfaceSize(tester, const Size(1000, 700));
      final FakeBackend backend = FakeBackend(
        devices: const <PeerDevice>[
          PeerDevice(
            fingerprint: 'AAAA1111',
            alias: 'Alice Laptop',
            kind: DeviceKind.desktop,
            lastPort: 53317,
          ),
          PeerDevice(
            fingerprint: 'BBBB2222',
            alias: 'Bob Phone',
            kind: DeviceKind.mobile,
            lastPort: 53317,
          ),
        ],
        online: <DiscoveredPeer>[
          _onlinePeer('AAAA1111', 'Alice Laptop'),
        ],
      );
      addTearDown(backend.dispose);
      backend.repo.addConversation(
        id: 'c-bob',
        deviceFingerprint: 'BBBB2222',
        lastMessageAt: fixedEpoch,
        lastPreview: 'archive-me.pdf',
      );

      await pumpShell(tester, backend: backend, settle: true);
      expect(find.widgetWithText(DeviceRow, 'Alice Laptop'), findsOneWidget);
      expect(find.widgetWithText(DeviceRow, 'Bob Phone'), findsOneWidget);

      // Archive offline Bob Phone's conversation.
      backend.repo.archiveConversation('c-bob');
      await tester.pumpAndSettle();

      // Gone from home offline list, online Alice remains.
      expect(find.widgetWithText(DeviceRow, 'Bob Phone'), findsNothing);
      expect(find.widgetWithText(DeviceRow, 'Alice Laptop'), findsOneWidget);

      // Visible in 已归档.
      await tester.tap(find.byIcon(Icons.inventory_2_outlined));
      await tester.pumpAndSettle();
      expect(find.text('Bob Phone'), findsOneWidget);
      expect(find.textContaining('archive-me.pdf'), findsOneWidget);

      // Unarchive -> leaves 已归档 and reappears on home list.
      await tester.tap(find.text('恢复到列表'));
      await tester.pumpAndSettle();
      expect(find.text('Bob Phone'), findsNothing);

      await tester.tap(find.byIcon(Icons.chat_bubble_outline_rounded));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(DeviceRow, 'Bob Phone'), findsOneWidget);
      expect(find.textContaining('archive-me.pdf'), findsOneWidget);
    });
  });

  group('P1-3: Landscape 640×360 bottom sheets have zero overflow', () {
    testWidgets('Quick-Send sheet at 640×360 @ 1.0x renders without overflow',
        (WidgetTester tester) async {
      useSurfaceSize(tester, const Size(640, 360));
      final FakeBackend backend = FakeBackend(
        mobile: true,
        online: <DiscoveredPeer>[_onlinePeer('AAAA1111', 'Alice PC')],
      );
      backend.platform.setSupportsPickMedia(true);
      addTearDown(backend.dispose);

      await pumpShell(tester, backend: backend, settle: true);
      final Finder quickBtn =
          find.byKey(const ValueKey<String>('quick-send-AAAA1111'));
      await tester.ensureVisible(quickBtn);
      await tester.pumpAndSettle();
      await tester.tap(quickBtn);
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text('快捷发送给 Alice PC'), findsOneWidget);
      expect(
        find.byKey(const ValueKey<String>('quick-send-media')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('quick-send-file')),
        findsOneWidget,
      );
    });

    testWidgets(
        'Save-Location sheet (all 3 items) at 640×360 @ 1.0x renders without overflow',
        (WidgetTester tester) async {
      useSurfaceSize(tester, const Size(640, 360));
      final FakeBackend backend = FakeBackend(
        mobile: true,
        settings: const AppSettings(
          alias: '我的手机',
          saveDirectory: '/tmp/received',
          receivedSubdirectory: 'Overhop/Custom',
        ),
      );
      backend.platform.setSupportsViewInDownloads(true);
      addTearDown(backend.dispose);

      await pumpShell(
        tester,
        backend: backend,
        settle: true,
        initialModule: ShellModule.settings,
      );

      final Finder saveRow = find.text('文件保存位置');
      await tester.scrollUntilVisible(
        saveRow,
        120,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(saveRow);
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text('打开文件夹'), findsOneWidget);
      expect(find.text('选择文件夹'), findsOneWidget);
      expect(find.text('恢复默认'), findsOneWidget);
    });
  });

  group('P1-4: HomeController.retryDiscovery re-entrancy guard', () {
    testWidgets(
        'rapid 3× tap on 去开启 while fixKeepAliveWarning() is pending calls it '
        'strictly once', (WidgetTester tester) async {
      useSurfaceSize(tester, const Size(390, 844));
      final FakeBackend backend = FakeBackend(mobile: true);
      addTearDown(backend.dispose);
      final Completer<void> fixGate = Completer<void>();
      final _PendingWarningDiscovery discovery = _PendingWarningDiscovery(
        clock: backend.clock,
        peers: <DiscoveredPeer>[_onlinePeer('AAAA1111', 'Alice PC')],
      )..pendingFix = fixGate;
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
      final Finder action = find.text('去开启');
      expect(action, findsOneWidget);

      // Tap 3 times rapidly before fixKeepAliveWarning() completes.
      await tester.tap(action);
      await tester.pump();
      expect(action, findsOneWidget, reason: 'button stays visible (no flicker)');
      await tester.tap(action);
      await tester.pump();
      await tester.tap(action);
      await tester.pump();

      expect(
        discovery.fixCalls,
        1,
        reason: 're-entrancy guard must coalesce concurrent 去开启 taps',
      );

      fixGate.complete();
      await tester.pumpAndSettle();

      expect(discovery.fixCalls, 1);
      expect(find.byType(ErrorBanner), findsNothing);
    });
  });
}
