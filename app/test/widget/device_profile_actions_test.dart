/// The media wall's items are **actionable** (0.2.59, updated for v0.3
/// high-density gallery + compact file rows).
///
/// Covers:
///  * single tap opens the file through `openLocalPath`;
///  * tapping an off-disk item shows `文件已不在原位置，无法打开`;
///  * long press (phone) and right click (desktop) open `打开` then `转到消息`;
///  * `转到消息` switches back to `时间线`;
///  * segment label is `媒体与文件` and `设备设置` is gone;
///  * `文件` compact rows show filename, size, and time (omitting unknown `-1`
///    size and ellipsizing long names on one line without overflow);
///  * inline filename search filters items cleanly.
library;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:overhop_app/data/fake/scenarios.dart';
import 'package:overhop_app/domain/models.dart';
import 'package:overhop_app/ui/panes/conversation_thread.dart';
import 'package:overhop_app/ui/panes/device_profile.dart';
import 'package:overhop_app/ui/shell/shell_module.dart';
import 'package:overhop_app/ui/widgets/file_thumbnail.dart';
import 'package:overhop_app/ui/widgets/image_gallery_viewer.dart';
import 'package:overhop_app/ui/widgets/overhop_widgets.dart';

import '../support/pump_app.dart';

const String _kEntry = '媒体与文件';
const String _kOldEntry = '设备设置';
const String _kOpen = '打开';
const String _kReveal = '转到消息';
const String _kGoneNotice = '文件已不在原位置，无法打开';
const String _kPhotoPath = '/received/photo.png';

PeerDevice _peer() => const PeerDevice(
      fingerprint: 'AAAA1111',
      alias: 'Alice Laptop',
      kind: DeviceKind.desktop,
      isOnline: true,
      lastPort: 53317,
    );

Finder _photoCard() => find.descendant(
      of: find.byType(DeviceMediaWall),
      matching: find.byType(FileThumbnail),
    );

Finder _brokenCard() => find.descendant(
      of: find.byType(DeviceMediaWall),
      matching: find.byIcon(Icons.broken_image_outlined),
    );

void main() {
  Future<FakeBackend> openProfile(
    WidgetTester tester, {
    void Function(FakeBackend backend)? prepared,
    Size size = const Size(600, 800),
  }) async {
    useSurfaceSize(tester, size);
    final FakeBackend backend = Scenarios.e16SelectionSync();
    addTearDown(backend.dispose);
    if (size.width < 760) {
      backend.platform.setMobile(true);
    }
    prepared?.call(backend);
    await pumpShell(
      tester,
      backend: backend,
      settle: true,
      initialPeer: _peer(),
    );
    if (size.width < 760) {
      await tester.tap(
        find.byKey(const ValueKey<String>('phone-conversation-detail-button')),
      );
    } else {
      await tester.tap(find.text(_kEntry));
    }
    await tester.pumpAndSettle();
    expect(find.byType(DeviceMediaWall), findsOneWidget);
    return backend;
  }

  Future<void> drainNotice(WidgetTester tester) async {
    await tester.pump(const Duration(seconds: 3));
  }

  testWidgets(
      'entry: mobile conversation uses ☰ button and drops second-row segment '
      'bar and old 设备设置', (WidgetTester tester) async {
    useSurfaceSize(tester, const Size(600, 800));
    final FakeBackend backend = Scenarios.e16SelectionSync();
    addTearDown(backend.dispose);
    await pumpShell(tester, backend: backend, settle: true, initialPeer: _peer());

    expect(
      find.byKey(const ValueKey<String>('phone-conversation-detail-button')),
      findsOneWidget,
    );
    expect(find.text(_kEntry), findsNothing);
    expect(find.byTooltip(_kOldEntry), findsNothing);
    expect(find.byIcon(Icons.tune), findsNothing);
    expect(find.text(RightTab.timeline.label), findsNothing);
  });

  testWidgets(
      'entry: the desktop header carries the same 媒体与文件, and no 设备设置',
      (WidgetTester tester) async {
    useSurfaceSize(tester, const Size(1400, 1000));
    final FakeBackend backend = Scenarios.e16SelectionSync();
    addTearDown(backend.dispose);
    await pumpShell(tester, backend: backend, settle: true, initialPeer: _peer());

    expect(find.text(_kEntry), findsOneWidget);
    expect(find.byTooltip(_kOldEntry), findsNothing);
    expect(find.byIcon(Icons.tune), findsNothing);
  });

  FakeBackend backendWithDoc(int size, {String fileName = 'spec.pdf'}) {
    final FakeBackend backend = FakeBackend(devices: <PeerDevice>[_peer()]);
    final Conversation conversation = backend.repo.addConversation(
      id: 'c-size',
      deviceFingerprint: 'AAAA1111',
      createdAt: fixedEpoch,
      lastMessageAt: fixedEpoch,
    );
    backend.repo.addMessage(
      id: 'm-size',
      conversationId: conversation.id,
      direction: MessageDirection.incoming,
      status: MessageStatus.done,
      createdAt: fixedEpoch,
      files: <FileAttachment>[
        FileAttachment(
          id: 'f-size',
          messageId: 'm-size',
          fileName: fileName,
          size: size,
          sha256: 'AA',
          mime: 'application/pdf',
          localPath: '/received/$fileName',
        ),
      ],
    );
    return backend;
  }

  testWidgets(
      'compact 文件 row: shows filename, size and time without repeating peer name',
      (WidgetTester tester) async {
    useSurfaceSize(tester, const Size(600, 800));
    final FakeBackend backend = backendWithDoc(2048);
    addTearDown(backend.dispose);
    await pumpShell(
      tester,
      backend: backend,
      settle: true,
      initialPeer: _peer(),
    );
    await tester.tap(
      find.byKey(const ValueKey<String>('phone-conversation-detail-button')),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(
        of: find.byType(DeviceMediaWall),
        matching: find.text('文件'),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('spec.pdf'), findsOneWidget);
    expect(find.textContaining('2.0 KB'), findsOneWidget);
    // Peer alias appears once in the mobile Device Detail header, not repeated
    // inside the file-list group card.
    expect(
      find.descendant(
        of: find.byType(OverhopGroup).last,
        matching: find.text('Alice Laptop'),
      ),
      findsNothing,
    );
  });

  testWidgets(
      'compact 文件 row: unknown size (-1) omits size segment and never prints 0 B',
      (WidgetTester tester) async {
    useSurfaceSize(tester, const Size(600, 800));
    final FakeBackend backend = backendWithDoc(-1);
    addTearDown(backend.dispose);
    await pumpShell(
      tester,
      backend: backend,
      settle: true,
      initialPeer: _peer(),
    );
    await tester.tap(
      find.byKey(const ValueKey<String>('phone-conversation-detail-button')),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(
        of: find.byType(DeviceMediaWall),
        matching: find.text('文件'),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('spec.pdf'), findsOneWidget);
    expect(find.textContaining('0 B'), findsNothing);
    expect(find.textContaining('未知大小'), findsNothing);
  });

  testWidgets(
      'compact 文件 row: a 40-char filename on 320px ellipsises on one line without overflow',
      (WidgetTester tester) async {
    final String longName = '${'a' * 36}.pdf';
    useSurfaceSize(tester, const Size(320, 800));
    final FakeBackend backend = backendWithDoc(2048, fileName: longName);
    addTearDown(backend.dispose);
    await pumpShell(
      tester,
      backend: backend,
      settle: true,
      initialPeer: _peer(),
    );
    await tester.tap(
      find.byKey(const ValueKey<String>('phone-conversation-detail-button')),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(
        of: find.byType(DeviceMediaWall),
        matching: find.text('文件'),
      ),
    );
    await tester.pumpAndSettle();

    final Finder name = find.descendant(
      of: find.byType(DeviceMediaWall),
      matching: find.text(longName),
    );
    expect(name, findsOneWidget);
    final RenderParagraph paragraph =
        tester.renderObject<RenderParagraph>(name);
    expect(paragraph.maxLines, 1);
    expect(paragraph.didExceedMaxLines, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('card: a single tap opens THIS file, through the shared port call',
      (WidgetTester tester) async {
    final FakeBackend backend = await openProfile(tester);

    await tester.tap(_photoCard());
    await tester.pumpAndSettle();

    // P7: tapping an existing image on the media wall opens the in-app
    // fullscreen gallery; tapping 「用系统打开」 invokes openLocalPath.
    expect(find.byType(ImageGalleryViewer), findsOneWidget);
    expect(find.text(_kGoneNotice), findsNothing);
    await tester.tap(
      find.byKey(const ValueKey<String>('gallery-action-open-external')),
    );
    await tester.pumpAndSettle();

    expect(backend.platform.opened, <String>[_kPhotoPath]);
    expect(find.text(_kGoneNotice), findsNothing);
  });

  testWidgets(
      'card: a file that is off disk opens NOTHING and says why',
      (WidgetTester tester) async {
    final FakeBackend backend = await openProfile(
      tester,
      prepared: (FakeBackend backend) =>
          backend.platform.setExists(_kPhotoPath, false),
    );

    expect(_brokenCard(), findsOneWidget);

    await tester.tap(_brokenCard());
    await tester.pumpAndSettle();

    expect(backend.platform.opened, isEmpty);
    expect(find.text(_kGoneNotice), findsOneWidget);
    await drainNotice(tester);
  });

  testWidgets(
      'menu: long press opens 打开 then 转到消息 — two rows, fixed order, both live',
      (WidgetTester tester) async {
    final FakeBackend backend = await openProfile(tester);

    await tester.longPress(_photoCard());
    await tester.pumpAndSettle();

    expect(find.text(_kOpen), findsOneWidget);
    expect(find.text(_kReveal), findsOneWidget);
    expect(
      tester.getTopLeft(find.text(_kOpen)).dy,
      lessThan(tester.getTopLeft(find.text(_kReveal)).dy),
    );

    await tester.tap(find.text(_kOpen));
    await tester.pumpAndSettle();
    expect(backend.platform.opened, <String>[_kPhotoPath]);
    expect(find.byType(DeviceMediaWall), findsOneWidget);
  });

  testWidgets(
      'menu: right click (desktop) opens the same two rows',
      (WidgetTester tester) async {
    final FakeBackend backend = await openProfile(
      tester,
      size: const Size(1400, 1000),
    );

    await tester.tap(_photoCard(), buttons: kSecondaryButton);
    await tester.pumpAndSettle();

    expect(find.text(_kOpen), findsOneWidget);
    expect(find.text(_kReveal), findsOneWidget);
    expect(backend.platform.opened, isEmpty);
  });

  testWidgets(
      '转到消息: switches to 时间线 without opening the file',
      (WidgetTester tester) async {
    final FakeBackend backend = await openProfile(tester);
    expect(backend.platform.opened, isEmpty);

    await tester.longPress(_photoCard());
    await tester.pumpAndSettle();
    await tester.tap(find.text(_kReveal));
    await tester.pumpAndSettle();

    expect(find.byType(DeviceMediaWall), findsNothing);
    expect(find.byType(ConversationThread), findsOneWidget);
    expect(backend.platform.opened, isEmpty);
  });

  testWidgets(
      'broken card menu greys 打开 and keeps 转到消息 enabled',
      (WidgetTester tester) async {
    await openProfile(
      tester,
      prepared: (FakeBackend backend) =>
          backend.platform.setExists(_kPhotoPath, false),
    );

    await tester.longPress(_brokenCard());
    await tester.pumpAndSettle();

    final InkWell openRow = tester.widget<InkWell>(
      find.byKey(const ValueKey<String>('fast-menu-open')),
    );
    expect(openRow.onTap, isNull);
    final InkWell revealRow = tester.widget<InkWell>(
      find.byKey(const ValueKey<String>('fast-menu-reveal')),
    );
    expect(revealRow.onTap, isNotNull);
  });

  testWidgets('inline filename search filters visible media items',
      (WidgetTester tester) async {
    await openProfile(tester, size: const Size(1400, 1000));
    expect(_photoCard(), findsOneWidget);

    await tester.enterText(
      find.byKey(const ValueKey<String>('media-wall-search')),
      'no-such-file',
    );
    await tester.pumpAndSettle();

    expect(_photoCard(), findsNothing);
    expect(find.text('没有匹配的文件'), findsOneWidget);
  });
}
