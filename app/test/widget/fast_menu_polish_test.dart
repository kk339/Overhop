/// Unified Overhop Context & Popup Menu Redesign (P5-1) verification tests.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:overhop_app/controllers/conversation_controller.dart';
import 'package:overhop_app/controllers/transfer_orchestrator.dart';
import 'package:overhop_app/data/fake/fake_backend.dart';
import 'package:overhop_app/domain/draft_store.dart';
import 'package:overhop_app/domain/models.dart';
import 'package:overhop_app/ui/panes/conversation_thread.dart';
import 'package:overhop_app/ui/theme.dart';
import 'package:overhop_app/ui/widgets/attachment_menu.dart';
import 'package:overhop_app/ui/widgets/fast_menu.dart';

import '../support/fakes.dart';
import '../support/pump_app.dart';

PeerDevice _peer() => const PeerDevice(
      fingerprint: 'CC01',
      alias: 'Eve',
      kind: DeviceKind.desktop,
      isOnline: true,
      lastPort: 53317,
    );

FileAttachment _video() => const FileAttachment(
      id: 'f-1',
      messageId: 'm-1',
      fileName: 'clip.mp4',
      size: 2048,
      mime: 'video/mp4',
      sha256: '00',
      localPath: '/src/clip.mp4',
    );

void main() {
  testWidgets(
      'FastMenu renders leading icons, dangerAction red for destructive 删除, '
      'and stays strictly < 200 px wide on desktop',
      (WidgetTester tester) async {
    final FakeBackend backend = FakeBackend();
    addTearDown(backend.dispose);
    backend.platform.setMobile(false);

    await pumpApp(
      tester,
      Builder(
        builder: (BuildContext context) => TextButton(
          onPressed: () => showAttachmentMenu(
            context,
            file: _video(),
            position: const Offset(120, 120),
            onForward: () {},
            onDelete: () {},
          ),
          child: const Text('open-menu'),
        ),
      ),
      backend: backend,
    );

    await tester.tap(find.text('open-menu'));
    await tester.pumpAndSettle();

    expect(find.byType(OverhopMenuSurface), findsOneWidget);
    final Size surfaceSize = tester.getSize(find.byType(OverhopMenuSurface));
    expect(surfaceSize.width, lessThan(200),
        reason: 'desktop attachment menu width was ${surfaceSize.width}');

    // Icons exist inside rows.
    expect(
      find.descendant(
        of: find.byKey(const ValueKey<String>('fast-menu-open')),
        matching: find.byIcon(Icons.open_in_new_rounded),
      ),
      findsOneWidget,
    );

    final Finder deleteRow =
        find.byKey(const ValueKey<String>('fast-menu-delete'));
    expect(deleteRow, findsOneWidget);

    final Text deleteText = tester.widget<Text>(
      find.descendant(of: deleteRow, matching: find.text('删除')),
    );
    expect(deleteText.style?.color, dangerAction);

    final Icon deleteIcon = tester.widget<Icon>(
      find.descendant(
        of: deleteRow,
        matching: find.byIcon(Icons.delete_outline_rounded),
      ),
    );
    expect(deleteIcon.color, dangerAction);
  });

  testWidgets('OverhopMenuSurface never draws a divider before index 0',
      (WidgetTester tester) async {
    await pumpApp(
      tester,
      const Scaffold(
        body: Center(
          child: OverhopMenuSurface(
            rowHeight: 36,
            rows: <OverhopMenuRow>[
              OverhopMenuRow(
                label: '删除',
                icon: Icons.delete_outline_rounded,
                destructive: true,
                dividerBefore: true,
              ),
            ],
          ),
        ),
      ),
    );

    final Column column = tester.widget<Column>(
      find.descendant(
        of: find.byType(OverhopMenuSurface),
        matching: find.byType(Column),
      ),
    );
    expect(column.children, hasLength(1),
        reason: 'dividerBefore on index 0 must be suppressed');
  });

  testWidgets(
      'alignRight: true keeps middle-pane ⋮ menu right-aligned to the button '
      'instead of spilling right into the detail pane',
      (WidgetTester tester) async {
    useSurfaceSize(tester, const Size(1400, 1000));
    final FakeBackend backend = FakeBackend();
    addTearDown(backend.dispose);
    backend.platform.setMobile(false);

    await pumpShell(
      tester,
      backend: backend,
      settle: true,
      initialPeer: _peer(),
    );

    // First `Icons.more_vert` is the middle pane (ListPane) header ⋮ button.
    final Finder middleMore = find.byIcon(Icons.more_vert).first;
    final Rect buttonRect = tester.getRect(middleMore);

    await tester.tap(middleMore);
    await tester.pumpAndSettle();

    expect(find.byType(OverhopMenuSurface), findsOneWidget);
    final Rect menuRect = tester.getRect(find.byType(OverhopMenuSurface));

    // Menu right edge should hug the button (not spill past button's right box).
    expect(
      menuRect.right,
      lessThanOrEqualTo(buttonRect.right + 16),
      reason: 'menu ($menuRect) spilled right past middle-pane ⋮ ($buttonRect)',
    );
    expect(
      menuRect.left,
      lessThan(buttonRect.left),
      reason: 'alignRight must open to the left of the button trailing edge',
    );
    expect(
      find.descendant(
        of: find.byType(OverhopMenuSurface),
        matching: find.byIcon(Icons.refresh_rounded),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byType(OverhopMenuSurface),
        matching: find.byIcon(Icons.add_link_rounded),
      ),
      findsOneWidget,
    );
  });

  testWidgets(
      'composer 📎 opens OverhopMenuSurface above the button (no raw MenuAnchor)',
      (WidgetTester tester) async {
    useSurfaceSize(tester, const Size(1400, 1000));
    final FakeBackend backend = FakeBackend();
    addTearDown(backend.dispose);
    backend.platform.setMobile(false);
    backend.platform.setSupportsSendFolder(true);
    backend.repo.addConversation(
      id: 'c-attach',
      deviceFingerprint: 'CC01',
      createdAt: fixedEpoch,
      lastMessageAt: fixedEpoch,
    );
    final ConversationController controller = ConversationController(
      repo: backend.repo,
      orchestrator: TransferOrchestrator(
        repo: backend.repo,
        transfer: backend.transfer,
      ),
      platform: backend.platform,
      ids: backend.ids,
      clock: backend.clock,
      conversationId: 'c-attach',
      drafts: ComposerDraftStore(),
    );
    addTearDown(controller.dispose);
    unawaited(controller.load());

    await pumpApp(
      tester,
      Scaffold(body: ConversationThread(controller: controller, peer: _peer())),
      backend: backend,
      settle: true,
    );

    expect(find.byType(MenuAnchor), findsNothing);

    final Finder attachBtn = find.byIcon(Icons.attach_file);
    final Rect btnRect = tester.getRect(attachBtn);
    await tester.tap(attachBtn);
    await tester.pumpAndSettle();

    expect(find.byType(OverhopMenuSurface), findsOneWidget);
    final Rect menuRect = tester.getRect(find.byType(OverhopMenuSurface));
    expect(
      menuRect.bottom,
      lessThanOrEqualTo(btnRect.top + 8),
      reason: 'composer attach menu should open above the 📎 button',
    );
    expect(find.text('发送文件'), findsOneWidget);
    expect(find.text('发送文件夹…'), findsOneWidget);
    expect(find.byIcon(Icons.insert_drive_file_outlined), findsOneWidget);
    expect(find.byIcon(Icons.folder_outlined), findsOneWidget);
  });

  testWidgets(
      'text bubble right-click renders OverhopMenuSurface with 删除消息 in dangerAction',
      (WidgetTester tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    try {
      useSurfaceSize(tester, const Size(1400, 1000));
      final FakeBackend backend = FakeBackend();
      addTearDown(backend.dispose);
      backend.platform.setMobile(false);
      backend.repo.addConversation(
        id: 'c-text',
        deviceFingerprint: 'CC01',
        createdAt: fixedEpoch,
        lastMessageAt: fixedEpoch,
      );
      backend.repo.addMessage(
        id: 'm-1',
        conversationId: 'c-text',
        direction: MessageDirection.incoming,
        status: MessageStatus.done,
        kind: MessageKind.text,
        textBody: '统一菜单样式验证文本',
        createdAt: fixedEpoch,
        updatedAt: fixedEpoch,
      );
      final ConversationController controller = ConversationController(
        repo: backend.repo,
        orchestrator: TransferOrchestrator(
          repo: backend.repo,
          transfer: backend.transfer,
        ),
        platform: backend.platform,
        ids: backend.ids,
        clock: backend.clock,
        conversationId: 'c-text',
        drafts: ComposerDraftStore(),
      );
      addTearDown(controller.dispose);
      unawaited(controller.load());

      await pumpApp(
        tester,
        Scaffold(body: ConversationThread(controller: controller, peer: _peer())),
        backend: backend,
        settle: true,
      );

      final TestGesture gesture = await tester.startGesture(
        tester.getCenter(find.text('统一菜单样式验证文本')),
        kind: PointerDeviceKind.mouse,
        buttons: kSecondaryMouseButton,
      );
      await gesture.up();
      await tester.pumpAndSettle();

      final Finder menu =
          find.byKey(const ValueKey<String>('overhop-text-context-menu'));
      expect(menu, findsOneWidget);
      expect(find.byType(OverhopMenuSurface), findsOneWidget);

      final Text deleteText = tester.widget<Text>(
        find.descendant(of: menu, matching: find.text('删除消息')),
      );
      expect(deleteText.style?.color, dangerAction);

      final Icon deleteIcon = tester.widget<Icon>(
        find.descendant(
          of: menu,
          matching: find.byIcon(Icons.delete_outline_rounded),
        ),
      );
      expect(deleteIcon.color, dangerAction);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets(
      'showFastMenu with 20 rows on 390x700 phone viewport respects safeArea '
      'padding, has zero overflow, and scrolls cleanly',
      (WidgetTester tester) async {
    useSurfaceSize(tester, const Size(390, 700));
    final FakeBackend backend = FakeBackend();
    addTearDown(backend.dispose);
    backend.platform.setMobile(true);

    String? picked;
    final List<FastMenuItem> items = <FastMenuItem>[
      for (int i = 0; i < 20; i++)
        FastMenuItem(
          value: 'item-$i',
          label: '菜单项 #$i',
          icon: Icons.label_outline_rounded,
          dividerBefore: i == 10,
        ),
    ];

    await pumpApp(
      tester,
      MediaQuery(
        data: const MediaQueryData(
          size: Size(390, 700),
          padding: EdgeInsets.only(top: 44, bottom: 34),
        ),
        child: Scaffold(
          body: Builder(
            builder: (BuildContext context) => Center(
              child: TextButton(
                onPressed: () async {
                  picked = await showFastMenu(
                    context,
                    position: const Offset(195, 350),
                    items: items,
                    rowHeight: kMinInteractiveDimension,
                  );
                },
                child: const Text('open-tall-menu'),
              ),
            ),
          ),
        ),
      ),
      backend: backend,
    );

    await tester.tap(find.text('open-tall-menu'));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull,
        reason: 'tall menu inside bounded safe area must never overflow');
    expect(find.byType(OverhopMenuSurface), findsOneWidget);

    final Rect menuRect = tester.getRect(find.byType(OverhopMenuSurface));
    expect(menuRect.top, greaterThanOrEqualTo(44 + 8),
        reason: 'menu top (${menuRect.top}) must stay below status bar + 8 px');
    expect(menuRect.bottom, lessThanOrEqualTo(700 - 34 - 8),
        reason:
            'menu bottom (${menuRect.bottom}) must stay above home indicator + 8 px');

    final Finder scrollView = find.descendant(
      of: find.byType(OverhopMenuSurface),
      matching: find.byType(SingleChildScrollView),
    );
    expect(scrollView, findsOneWidget);

    // Scroll to the bottom and tap the 20th row.
    await tester.drag(scrollView, const Offset(0, -600));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    final Finder lastRow =
        find.byKey(const ValueKey<String>('fast-menu-item-19'));
    await tester.ensureVisible(lastRow);
    await tester.pumpAndSettle();
    await tester.tap(lastRow);
    await tester.pumpAndSettle();

    expect(picked, 'item-19');
    expect(tester.takeException(), isNull);
  });
}
