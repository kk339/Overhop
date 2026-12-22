/// P7 widget tests: cross-platform in-app fullscreen [ImageGalleryViewer] and
/// mobile two-row quick composer.
library;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:overhop_app/controllers/conversation_controller.dart';
import 'package:overhop_app/controllers/transfer_orchestrator.dart';
import 'package:overhop_app/data/fake/fake_backend.dart';
import 'package:overhop_app/domain/models.dart';
import 'package:overhop_app/domain/unsent_dismissal_store.dart';
import 'package:overhop_app/ui/panes/conversation_thread.dart';
import 'package:overhop_app/ui/panes/device_profile.dart';
import 'package:overhop_app/ui/panes/file_detail.dart';
import 'package:overhop_app/ui/widgets/file_thumbnail.dart';
import 'package:overhop_app/ui/widgets/image_gallery_viewer.dart';
import 'package:overhop_app/ui/widgets/message_bubble.dart';

import '../support/pump_app.dart';

/// Valid 1x1 transparent PNG byte table for deterministic image decoding.
final Uint8List _kPngBytes = Uint8List.fromList(const <int>[
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
  0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
  0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
  0x89, 0x00, 0x00, 0x00, 0x0B, 0x49, 0x44, 0x41,
  0x54, 0x78, 0xDA, 0x63, 0x60, 0x00, 0x02, 0x00,
  0x00, 0x05, 0x00, 0x01, 0xE9, 0xFA, 0xDC, 0xD8,
  0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44,
  0xAE, 0x42, 0x60, 0x82,
]);

const PeerDevice _kPeer = PeerDevice(
  fingerprint: 'P7-PEER-01',
  alias: 'Alice Studio',
  kind: DeviceKind.desktop,
  isOnline: true,
  lastPort: 53317,
);

List<GalleryImageItem> _sampleItems() => const <GalleryImageItem>[
      GalleryImageItem(
        fileId: 'img-1',
        fileName: 'sunrise.png',
        localPath: '/received/sunrise.png',
        size: 1024,
        messageId: 'm-1',
        mime: 'image/png',
      ),
      GalleryImageItem(
        fileId: 'img-2',
        fileName: 'harbor.jpg',
        localPath: '/received/harbor.jpg',
        size: 2048,
        messageId: 'm-2',
        mime: 'image/jpeg',
      ),
      GalleryImageItem(
        fileId: 'img-3',
        fileName: 'night.webp',
        localPath: '/received/night.webp',
        size: 4096,
        messageId: 'm-3',
        mime: 'image/webp',
      ),
    ];

Future<void> _pumpLauncherGallery(
  WidgetTester tester, {
  required List<GalleryImageItem> items,
  int initialIndex = 0,
  bool isMobile = false,
  ValueChanged<GalleryImageItem>? onOpenExternal,
  ValueChanged<GalleryImageItem>? onShareOrReveal,
  ValueChanged<GalleryImageItem>? onForward,
  ValueChanged<GalleryImageItem>? onRevealMessage,
  ImageProvider<Object>? Function(GalleryImageItem item)? imageProviderBuilder,
}) async {
  final FakeBackend backend = FakeBackend();
  addTearDown(backend.dispose);
  backend.platform.setMobile(isMobile);
  for (final GalleryImageItem item in items) {
    backend.platform.setBytes(item.localPath, _kPngBytes);
  }
  await pumpApp(
    tester,
    Scaffold(
      body: Builder(
        builder: (BuildContext context) => Center(
          child: ElevatedButton(
            onPressed: () {
              showImageGalleryViewer(
                context,
                items: items,
                initialIndex: initialIndex,
                onOpenExternal: onOpenExternal,
                onShareOrReveal: onShareOrReveal,
                onForward: onForward,
                onRevealMessage: onRevealMessage,
                imageProviderBuilder: imageProviderBuilder ??
                    (_) => MemoryImage(_kPngBytes),
              );
            },
            child: const Text('OPEN_GALLERY'),
          ),
        ),
      ),
    ),
    backend: backend,
    settle: true,
  );
  await tester.tap(find.text('OPEN_GALLERY'));
  await tester.pumpAndSettle();
}

void main() {
  setUp(clearThumbnailCache);

  group('ImageGalleryViewer', () {
    testWidgets(
        'renders counter 1 / 3, supports swipe paging, keyboard arrows, and Escape to close',
        (WidgetTester tester) async {
      useSurfaceSize(tester, const Size(1200, 800));
      await _pumpLauncherGallery(tester, items: _sampleItems());

      expect(find.byType(ImageGalleryViewer), findsOneWidget);
      expect(find.text('1 / 3'), findsOneWidget);
      expect(find.text('sunrise.png'), findsOneWidget);

      // Swipe left to page 2.
      await tester.fling(
        find.byKey(const ValueKey<String>('gallery-page-view')),
        const Offset(-400, 0),
        1000,
      );
      await tester.pumpAndSettle();
      expect(find.text('2 / 3'), findsOneWidget);
      expect(find.text('harbor.jpg'), findsOneWidget);

      // Keyboard ArrowRight -> page 3.
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      expect(find.text('3 / 3'), findsOneWidget);
      expect(find.text('night.webp'), findsOneWidget);

      // Keyboard ArrowLeft -> back to page 2.
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pumpAndSettle();
      expect(find.text('2 / 3'), findsOneWidget);

      // Keyboard Escape -> closes gallery.
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byType(ImageGalleryViewer), findsNothing);
    });

    testWidgets('single-tap toggles top and bottom chrome visibility',
        (WidgetTester tester) async {
      useSurfaceSize(tester, const Size(1000, 760));
      await _pumpLauncherGallery(
        tester,
        items: _sampleItems(),
        onOpenExternal: (_) {},
      );

      AnimatedOpacity topChrome() => tester.widget<AnimatedOpacity>(
            find.byKey(const ValueKey<String>('gallery-top-chrome')),
          );
      AnimatedOpacity bottomChrome() => tester.widget<AnimatedOpacity>(
            find.byKey(const ValueKey<String>('gallery-bottom-chrome')),
          );

      expect(topChrome().opacity, 1.0);
      expect(bottomChrome().opacity, 1.0);

      // Single tap center of viewport -> waits kDoubleTapTimeout then hides.
      await tester.tap(find.byKey(const ValueKey<String>('gallery-page-view')));
      await tester.pump(kDoubleTapTimeout + const Duration(milliseconds: 50));
      await tester.pumpAndSettle();

      expect(topChrome().opacity, 0.0);
      expect(bottomChrome().opacity, 0.0);

      // Tap again -> restores chrome.
      await tester.tap(find.byKey(const ValueKey<String>('gallery-page-view')));
      await tester.pump(kDoubleTapTimeout + const Duration(milliseconds: 50));
      await tester.pumpAndSettle();

      expect(topChrome().opacity, 1.0);
      expect(bottomChrome().opacity, 1.0);
    });

    testWidgets(
        'double-tap zooms in and locks PageView physics, second double-tap restores paging',
        (WidgetTester tester) async {
      useSurfaceSize(tester, const Size(1000, 760));
      await _pumpLauncherGallery(tester, items: _sampleItems());

      PageView pageView() => tester.widget<PageView>(
            find.byKey(const ValueKey<String>('gallery-page-view')),
          );

      expect(pageView().physics, isNot(isA<NeverScrollableScrollPhysics>()));

      final Offset center = tester.getCenter(
        find.byKey(const ValueKey<String>('gallery-page-view')),
      );

      // Double-tap to zoom in (2.5x).
      await tester.tapAt(center);
      await tester.pump(const Duration(milliseconds: 40));
      await tester.tapAt(center);
      await tester.pumpAndSettle();

      expect(pageView().physics, isA<NeverScrollableScrollPhysics>());

      // Double-tap again to zoom back out (1.0x).
      await tester.tapAt(center);
      await tester.pump(const Duration(milliseconds: 40));
      await tester.tapAt(center);
      await tester.pumpAndSettle();

      expect(pageView().physics, isNot(isA<NeverScrollableScrollPhysics>()));
    });

    testWidgets(
        'bottom action bar invokes 用系统打开, 转到消息, 转发, and 分享/在文件夹中显示',
        (WidgetTester tester) async {
      useSurfaceSize(tester, const Size(1200, 800));
      final List<String> opened = <String>[];
      final List<String> sharedOrRevealed = <String>[];
      final List<String> revealedMessages = <String>[];
      final List<String> forwarded = <String>[];

      // Desktop labels & non-dismissing actions (用系统打开 + 在文件夹中显示) + 转到消息.
      await _pumpLauncherGallery(
        tester,
        items: _sampleItems(),
        isMobile: false,
        onOpenExternal: (GalleryImageItem item) => opened.add(item.fileId),
        onShareOrReveal: (GalleryImageItem item) =>
            sharedOrRevealed.add(item.fileId),
        onRevealMessage: (GalleryImageItem item) =>
            revealedMessages.add(item.messageId ?? ''),
        onForward: (GalleryImageItem item) => forwarded.add(item.fileId),
      );

      expect(find.text('在文件夹中显示'), findsOneWidget);
      await tester.tap(
        find.byKey(const ValueKey<String>('gallery-action-open-external')),
      );
      await tester.pumpAndSettle();
      expect(opened, <String>['img-1']);
      expect(find.byType(ImageGalleryViewer), findsOneWidget);

      await tester.tap(
        find.byKey(const ValueKey<String>('gallery-action-share-or-reveal')),
      );
      await tester.pumpAndSettle();
      expect(sharedOrRevealed, <String>['img-1']);

      // 转到消息 pops the gallery and fires onRevealMessage.
      await tester.tap(
        find.byKey(const ValueKey<String>('gallery-action-reveal')),
      );
      await tester.pumpAndSettle();
      expect(revealedMessages, <String>['m-1']);
      expect(find.byType(ImageGalleryViewer), findsNothing);

      // Re-open on page 2 and tap 转发 -> pops and fires onForward.
      await tester.tap(find.text('OPEN_GALLERY'));
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey<String>('gallery-action-forward')),
      );
      await tester.pumpAndSettle();
      expect(forwarded, <String>['img-2']);
      expect(find.byType(ImageGalleryViewer), findsNothing);
    });

    testWidgets('broken image renders graceful fallback with external open button',
        (WidgetTester tester) async {
      useSurfaceSize(tester, const Size(900, 700));
      final List<String> opened = <String>[];
      await _pumpLauncherGallery(
        tester,
        items: _sampleItems().take(1).toList(),
        imageProviderBuilder: (_) => null,
        onOpenExternal: (GalleryImageItem item) => opened.add(item.fileId),
      );

      expect(find.text('图片无法预览'), findsOneWidget);
      await tester.tap(
        find.byKey(const ValueKey<String>('gallery-fallback-open-external')),
      );
      await tester.pumpAndSettle();
      expect(opened, <String>['img-1']);
    });

    testWidgets('pull-down drag dismisses gallery when unzoomed',
        (WidgetTester tester) async {
      useSurfaceSize(tester, const Size(420, 900));
      await _pumpLauncherGallery(
        tester,
        items: _sampleItems(),
        isMobile: true,
      );

      expect(find.byType(ImageGalleryViewer), findsOneWidget);
      await tester.drag(
        find.byKey(const ValueKey<String>('gallery-page-view')),
        const Offset(0, 260),
      );
      await tester.pumpAndSettle();
      expect(find.byType(ImageGalleryViewer), findsNothing);
    });
  });

  group('ConversationThread gallery entry points', () {
    Future<({FakeBackend backend, ConversationController controller})>
        mountThreadWithAttachments(
      WidgetTester tester, {
      required bool mobile,
    }) async {
      final FakeBackend backend = FakeBackend(devices: <PeerDevice>[_kPeer]);
      addTearDown(backend.dispose);
      backend.platform.setMobile(mobile);
      backend.platform.setBytes('/received/ok-1.png', _kPngBytes);
      backend.platform.setBytes('/received/ok-2.jpg', _kPngBytes);
      backend.platform.setExists('/received/ok-1.png', true);
      backend.platform.setExists('/received/ok-2.jpg', true);
      backend.platform.setExists('/received/gone.png', false);
      backend.platform.setExists('/received/spec.pdf', true);

      backend.repo.addConversation(
        id: 'c-gal',
        deviceFingerprint: _kPeer.fingerprint,
        createdAt: fixedEpoch,
        lastMessageAt: fixedEpoch,
      );
      backend.repo.addMessage(
        id: 'm-ok1',
        conversationId: 'c-gal',
        direction: MessageDirection.incoming,
        status: MessageStatus.done,
        createdAt: fixedEpoch,
        files: <FileAttachment>[
          FileAttachment(
            id: 'f-ok1',
            messageId: 'm-ok1',
            fileName: 'ok-1.png',
            size: _kPngBytes.length,
            mime: 'image/png',
            sha256: 'AA',
            localPath: '/received/ok-1.png',
          ),
        ],
      );
      backend.repo.addMessage(
        id: 'm-ok2',
        conversationId: 'c-gal',
        direction: MessageDirection.incoming,
        status: MessageStatus.done,
        createdAt: fixedEpoch.add(const Duration(seconds: 10)),
        files: <FileAttachment>[
          FileAttachment(
            id: 'f-ok2',
            messageId: 'm-ok2',
            fileName: 'ok-2.jpg',
            size: _kPngBytes.length,
            mime: 'image/jpeg',
            sha256: 'BB',
            localPath: '/received/ok-2.jpg',
          ),
        ],
      );
      backend.repo.addMessage(
        id: 'm-gone',
        conversationId: 'c-gal',
        direction: MessageDirection.incoming,
        status: MessageStatus.done,
        createdAt: fixedEpoch.add(const Duration(seconds: 20)),
        files: <FileAttachment>[
          const FileAttachment(
            id: 'f-gone',
            messageId: 'm-gone',
            fileName: 'gone.png',
            size: 100,
            mime: 'image/png',
            sha256: 'CC',
            localPath: '/received/gone.png',
          ),
        ],
      );
      backend.repo.addMessage(
        id: 'm-pdf',
        conversationId: 'c-gal',
        direction: MessageDirection.incoming,
        status: MessageStatus.done,
        createdAt: fixedEpoch.add(const Duration(seconds: 30)),
        files: <FileAttachment>[
          const FileAttachment(
            id: 'f-pdf',
            messageId: 'm-pdf',
            fileName: 'spec.pdf',
            size: 4096,
            mime: 'application/pdf',
            sha256: 'DD',
            localPath: '/received/spec.pdf',
          ),
        ],
      );

      final TransferOrchestrator orchestrator = TransferOrchestrator(
        repo: backend.repo,
        transfer: backend.transfer,
      );
      addTearDown(orchestrator.dispose);
      final ConversationController controller = ConversationController(
        repo: backend.repo,
        orchestrator: orchestrator,
        platform: backend.platform,
        ids: backend.ids,
        clock: backend.clock,
        conversationId: 'c-gal',
        dismissals: UnsentDismissalStore(),
      );
      addTearDown(controller.dispose);
      await controller.load();

      await pumpApp(
        tester,
        Scaffold(
          body: ConversationThread(controller: controller, peer: _kPeer),
        ),
        backend: backend,
        settle: true,
      );
      await settleImages(tester);
      return (backend: backend, controller: controller);
    }

    testWidgets(
        'tapping existing image opens ImageGalleryViewer across thread images',
        (WidgetTester tester) async {
      useSurfaceSize(tester, const Size(420, 900));
      await mountThreadWithAttachments(tester, mobile: true);

      final Finder ok2Thumb = find.descendant(
        of: find.byType(MessageBubble),
        matching: find.byWidgetPredicate(
          (Widget w) => w is FileThumbnail && w.fileName == 'ok-2.jpg',
        ),
      );
      await tester.ensureVisible(ok2Thumb);
      await tester.pumpAndSettle();
      await tester.tap(ok2Thumb);
      await tester.pumpAndSettle();

      expect(find.byType(ImageGalleryViewer), findsOneWidget);
      // Missing image `gone.png` is filtered out, leaving 2 existing images.
      expect(find.text('2 / 2'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(ImageGalleryViewer),
          matching: find.text('ok-2.jpg'),
        ),
        findsOneWidget,
      );
    });

    testWidgets(
        'tapping missing image shows 文件已不在原位置 notice instead of gallery',
        (WidgetTester tester) async {
      useSurfaceSize(tester, const Size(420, 900));
      final (:FakeBackend backend, :ConversationController controller) =
          await mountThreadWithAttachments(tester, mobile: true);
      expect(controller, isNotNull);

      final Finder goneThumb = find.descendant(
        of: find.byType(MessageBubble),
        matching: find.byWidgetPredicate(
          (Widget w) => w is FileThumbnail && w.fileName == 'gone.png',
        ),
      );
      await tester.ensureVisible(goneThumb);
      await tester.pumpAndSettle();
      await tester.tap(goneThumb);
      await tester.pumpAndSettle();

      expect(find.byType(ImageGalleryViewer), findsNothing);
      expect(find.textContaining('文件已不在原位置'), findsOneWidget);
      expect(backend.platform.opened, isEmpty);
      await tester.pump(const Duration(seconds: 3));
    });

    testWidgets('tapping .pdf calls external openFile directly',
        (WidgetTester tester) async {
      useSurfaceSize(tester, const Size(1200, 900));
      final (:FakeBackend backend, :ConversationController controller) =
          await mountThreadWithAttachments(tester, mobile: false);
      expect(controller, isNotNull);

      final Finder pdfText = find.text('spec.pdf');
      await tester.ensureVisible(pdfText);
      await tester.pumpAndSettle();
      await tester.tap(pdfText);
      await tester.pumpAndSettle();

      expect(find.byType(ImageGalleryViewer), findsNothing);
      expect(backend.platform.opened, <String>['/received/spec.pdf']);
    });
  });

  group('DeviceMediaWall and FileDetail gallery entry points', () {
    testWidgets(
        'DeviceMediaWall opens ImageGalleryViewer and 转到消息 invokes onRevealMessage',
        (WidgetTester tester) async {
      useSurfaceSize(tester, const Size(900, 800));
      final FakeBackend backend = FakeBackend(devices: <PeerDevice>[_kPeer]);
      addTearDown(backend.dispose);
      backend.platform.setBytes('/received/w1.png', _kPngBytes);
      backend.platform.setBytes('/received/w2.png', _kPngBytes);

      backend.repo.addConversation(
        id: 'c-wall',
        deviceFingerprint: _kPeer.fingerprint,
        createdAt: fixedEpoch,
        lastMessageAt: fixedEpoch,
      );
      backend.repo.addMessage(
        id: 'wm-1',
        conversationId: 'c-wall',
        direction: MessageDirection.incoming,
        status: MessageStatus.done,
        createdAt: fixedEpoch,
        files: <FileAttachment>[
          FileAttachment(
            id: 'wf-1',
            messageId: 'wm-1',
            fileName: 'w1.png',
            size: _kPngBytes.length,
            mime: 'image/png',
            sha256: 'AA',
            localPath: '/received/w1.png',
          ),
        ],
      );
      backend.repo.addMessage(
        id: 'wm-2',
        conversationId: 'c-wall',
        direction: MessageDirection.incoming,
        status: MessageStatus.done,
        createdAt: fixedEpoch.add(const Duration(minutes: 1)),
        files: <FileAttachment>[
          FileAttachment(
            id: 'wf-2',
            messageId: 'wm-2',
            fileName: 'w2.png',
            size: _kPngBytes.length,
            mime: 'image/png',
            sha256: 'BB',
            localPath: '/received/w2.png',
          ),
        ],
      );

      final List<String> revealed = <String>[];
      await pumpApp(
        tester,
        Scaffold(
          body: DeviceMediaWall(
            conversationId: 'c-wall',
            onRevealMessage: revealed.add,
          ),
        ),
        backend: backend,
        settle: true,
      );

      final Finder secondThumb = find.descendant(
        of: find.byType(DeviceMediaWall),
        matching: find.byWidgetPredicate(
          (Widget w) => w is FileThumbnail && w.fileName == 'w2.png',
        ),
      );
      await tester.tap(secondThumb);
      await tester.pumpAndSettle();

      expect(find.byType(ImageGalleryViewer), findsOneWidget);
      expect(find.byKey(const ValueKey<String>('gallery-counter')), findsOneWidget);

      await tester.tap(
        find.byKey(const ValueKey<String>('gallery-action-reveal')),
      );
      await tester.pumpAndSettle();

      expect(find.byType(ImageGalleryViewer), findsNothing);
      expect(revealed, <String>['wm-2']);
    });

    testWidgets('FileDetail tapping existing image preview opens ImageGalleryViewer',
        (WidgetTester tester) async {
      useSurfaceSize(tester, const Size(900, 800));
      final FakeBackend backend = FakeBackend();
      addTearDown(backend.dispose);
      backend.platform.setBytes('/received/detail.png', _kPngBytes);

      int externalOpens = 0;
      await pumpApp(
        tester,
        Scaffold(
          body: FileDetail(
            fileName: 'detail.png',
            mime: 'image/png',
            size: _kPngBytes.length,
            conversationLabel: _kPeer.alias,
            direction: MessageDirection.incoming,
            at: fixedEpoch,
            path: '/received/detail.png',
            available: true,
            isMobile: false,
            onOpen: () => externalOpens += 1,
          ),
        ),
        backend: backend,
        settle: true,
      );
      await settleImages(tester);

      await tester.tap(find.byType(FileThumbnail));
      await tester.pumpAndSettle();

      expect(find.byType(ImageGalleryViewer), findsOneWidget);
      expect(find.text('detail.png'), findsAtLeastNWidgets(1));

      await tester.tap(
        find.byKey(const ValueKey<String>('gallery-action-open-external')),
      );
      await tester.pumpAndSettle();
      expect(externalOpens, 1);
    });
  });

  group('Mobile two-row quick composer vs desktop single-row composer', () {
    Future<({FakeBackend backend, ConversationController controller})>
        mountComposer(
      WidgetTester tester, {
      required bool isMobile,
      bool supportsPickMedia = false,
      bool supportsSendFolder = false,
      Size surface = const Size(420, 900),
    }) async {
      useSurfaceSize(tester, surface);
      final FakeBackend backend = FakeBackend(devices: <PeerDevice>[_kPeer]);
      addTearDown(backend.dispose);
      backend.platform.setMobile(isMobile);
      backend.platform.setSupportsPickMedia(supportsPickMedia);
      backend.platform.setSupportsSendFolder(supportsSendFolder);
      backend.repo.addConversation(
        id: 'c-comp',
        deviceFingerprint: _kPeer.fingerprint,
        createdAt: fixedEpoch,
        lastMessageAt: fixedEpoch,
      );
      final TransferOrchestrator orchestrator = TransferOrchestrator(
        repo: backend.repo,
        transfer: backend.transfer,
      );
      addTearDown(orchestrator.dispose);
      final ConversationController controller = ConversationController(
        repo: backend.repo,
        orchestrator: orchestrator,
        platform: backend.platform,
        ids: backend.ids,
        clock: backend.clock,
        conversationId: 'c-comp',
        dismissals: UnsentDismissalStore(),
      );
      addTearDown(controller.dispose);
      await controller.load();

      await pumpApp(
        tester,
        Scaffold(
          body: ConversationThread(controller: controller, peer: _kPeer),
        ),
        backend: backend,
        settle: true,
      );
      return (backend: backend, controller: controller);
    }

    testWidgets(
        'mobile renders two-row composer with photo/file/folder quick icons and SafeArea',
        (WidgetTester tester) async {
      final (:FakeBackend backend, :ConversationController controller) =
          await mountComposer(
        tester,
        isMobile: true,
        supportsPickMedia: true,
        supportsSendFolder: true,
      );
      expect(controller, isNotNull);

      final Finder textField = find.byType(TextField);
      final Finder photoBtn =
          find.byKey(const ValueKey<String>('mobile-composer-photo'));
      final Finder fileBtn =
          find.byKey(const ValueKey<String>('mobile-composer-file'));
      final Finder folderBtn =
          find.byKey(const ValueKey<String>('mobile-composer-folder'));
      final Finder sendBtn = find.widgetWithText(FilledButton, '发送');

      expect(textField, findsOneWidget);
      expect(photoBtn, findsOneWidget);
      expect(fileBtn, findsOneWidget);
      expect(folderBtn, findsOneWidget);
      expect(sendBtn, findsOneWidget);
      expect(find.byIcon(Icons.attach_file), findsNothing);

      // Row 2 quick icons and 发送 sit strictly below Row 1 TextField.
      final double textFieldBottom = tester.getBottomLeft(textField).dy;
      expect(tester.getTopLeft(photoBtn).dy, greaterThanOrEqualTo(textFieldBottom));
      expect(tester.getTopLeft(fileBtn).dy, greaterThanOrEqualTo(textFieldBottom));
      expect(tester.getTopLeft(folderBtn).dy, greaterThanOrEqualTo(textFieldBottom));
      expect(tester.getTopLeft(sendBtn).dy, greaterThanOrEqualTo(textFieldBottom));

      // Quick icons on the left, 发送 on the right.
      expect(
        tester.getCenter(folderBtn).dx,
        lessThan(tester.getCenter(sendBtn).dx),
      );

      // Wrapped inside SafeArea(top: false, left: false, right: false).
      final Finder safeAreaFinder = find.ancestor(
        of: photoBtn,
        matching: find.byType(SafeArea),
      );
      expect(safeAreaFinder, findsAtLeastNWidgets(1));
      final SafeArea safeArea = tester.widget<SafeArea>(safeAreaFinder.first);
      expect(safeArea.top, isFalse);
      expect(safeArea.left, isFalse);
      expect(safeArea.right, isFalse);
      expect(safeArea.bottom, isTrue);

      // Quick buttons invoke their respective platform ports.
      await tester.tap(photoBtn);
      await tester.pumpAndSettle();
      expect(backend.platform.pickMediaCalls, 1);

      await tester.tap(folderBtn);
      await tester.pumpAndSettle();
      expect(backend.platform.pickSendFolderCalls, 1);

      // Text send works from Row 1 + Row 2 发送.
      await tester.enterText(textField, 'hello mobile');
      await tester.pump();
      await tester.tap(sendBtn);
      await tester.pumpAndSettle();
      expect(backend.repo.history('c-comp'), hasLength(1));
    });

    testWidgets(
        'desktop keeps single-row composer with Icons.attach_file and no mobile quick buttons',
        (WidgetTester tester) async {
      await mountComposer(
        tester,
        isMobile: false,
        supportsPickMedia: false,
        supportsSendFolder: true,
        surface: const Size(1200, 900),
      );

      final Finder attachIcon = find.byIcon(Icons.attach_file);
      final Finder textField = find.byType(TextField);
      final Finder sendBtn = find.widgetWithText(FilledButton, '发送');

      expect(attachIcon, findsOneWidget);
      expect(textField, findsOneWidget);
      expect(sendBtn, findsOneWidget);
      expect(
        find.byKey(const ValueKey<String>('mobile-composer-photo')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey<String>('mobile-composer-file')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey<String>('mobile-composer-folder')),
        findsNothing,
      );

      // Single-row alignment: attach icon, text field, and 发送 share the same row.
      expect(
        (tester.getCenter(attachIcon).dy - tester.getCenter(sendBtn).dy).abs(),
        lessThan(10),
      );
      expect(
        tester.getCenter(attachIcon).dx,
        lessThan(tester.getCenter(textField).dx),
      );
      expect(
        tester.getCenter(textField).dx,
        lessThan(tester.getCenter(sendBtn).dx),
      );
    });
  });
}
