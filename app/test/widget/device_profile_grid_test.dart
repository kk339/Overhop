/// High-density 媒体与文件 layout contract (v0.3).
///
/// The v0.3 redesign splits the wall by media kind so high item counts stay
/// scannable on both desktop and mobile:
///  1. **图片 / 视频**: high-density square gallery grouped by day (`>= 5`
///     columns on the 896-wide desktop pane, capped at [kWallCardMaxSide],
///     and 3 columns on narrow phones) with zero overflow;
///  2. **文件**: compact single-column rows (`FileThumbnail(edge: 34)` +
///     filename / size / time + quick reveal action) so long filenames never
///     collide with square thumbnails;
///  3. a large gallery scrolls smoothly to the end with the last tile fully
///     visible inside the viewport.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:lanlink_app/data/fake/fake_backend.dart';
import 'package:lanlink_app/domain/models.dart';
import 'package:lanlink_app/ui/panes/device_profile.dart';
import 'package:lanlink_app/ui/shell/shell_module.dart';
import 'package:lanlink_app/ui/theme.dart';
import 'package:lanlink_app/ui/widgets/file_thumbnail.dart';

import '../support/pump_app.dart';

const Size _desktop = Size(1400, 1000);

PeerDevice _peer(String fingerprint, {required String alias}) => PeerDevice(
      fingerprint: fingerprint,
      alias: alias,
      kind: DeviceKind.desktop,
      isOnline: true,
      lastPort: 53317,
    );

FakeBackend _backend({
  required int images,
  required int videos,
  required int documents,
  String alias = 'Alice Laptop',
}) {
  final FakeBackend backend = FakeBackend(
    devices: <PeerDevice>[_peer('AAAA1111', alias: alias)],
  );
  final Conversation conversation = backend.repo.addConversation(
    id: 'c-grid',
    deviceFingerprint: 'AAAA1111',
    createdAt: fixedEpoch,
    lastMessageAt: fixedEpoch,
  );
  final List<(String, String, String)> specs = <(String, String, String)>[
    for (int i = 0; i < images; i++)
      ('photo-$i.png', 'image/png', 'f-img-$i'),
    for (int i = 0; i < videos; i++)
      ('clip-$i.mp4', 'video/mp4', 'f-vid-$i'),
    for (int i = 0; i < documents; i++)
      ('doc-$i.pdf', 'application/pdf', 'f-doc-$i'),
  ];
  for (int i = 0; i < specs.length; i++) {
    final (String name, String mime, String id) = specs[i];
    backend.repo.addMessage(
      id: 'm-$i',
      conversationId: conversation.id,
      direction: MessageDirection.incoming,
      status: MessageStatus.done,
      createdAt: fixedEpoch.add(Duration(minutes: i)),
      files: <FileAttachment>[
        FileAttachment(
          id: id,
          messageId: 'm-$i',
          fileName: name,
          size: 2048,
          sha256: 'AA',
          mime: mime,
          localPath: '/received/$name',
        ),
      ],
    );
  }
  return backend;
}

Future<void> _openWall(WidgetTester tester, FakeBackend backend) async {
  addTearDown(backend.dispose);
  await pumpShell(
    tester,
    backend: backend,
    settle: true,
    initialPeer: _peer('AAAA1111', alias: 'Alice Laptop'),
  );
  final Finder mobileDetailBtn =
      find.byKey(const ValueKey<String>('phone-conversation-detail-button'));
  if (mobileDetailBtn.evaluate().isNotEmpty) {
    await tester.tap(mobileDetailBtn);
  } else {
    await tester.tap(find.text(RightTab.media.label));
  }
  await tester.pumpAndSettle();
  expect(find.byType(DeviceMediaWall), findsOneWidget);
}

Finder _wallSquares() => find.descendant(
      of: find.byType(DeviceMediaWall),
      matching: find.byType(FileThumbnail),
    );

Finder _wallScrollable() => find.descendant(
      of: find.descendant(
        of: find.byType(DeviceMediaWall),
        matching: find.byType(CustomScrollView),
      ),
      matching: find.byType(Scrollable),
    );

double _availableWidth(WidgetTester tester) =>
    tester.getSize(_wallScrollable().first).width - kListRowPadding * 2;

int _columnsOnScreen(WidgetTester tester) {
  final Finder squares = _wallSquares();
  final int count = squares.evaluate().length;
  expect(count, greaterThan(0), reason: 'the wall drew nothing');
  final double firstTop = tester.getTopLeft(squares.first).dy;
  int columns = 0;
  for (int i = 0; i < count; i++) {
    if ((tester.getTopLeft(squares.at(i)).dy - firstTop).abs() < 0.5) {
      columns++;
    }
  }
  return columns;
}

Future<void> _tapFilter(WidgetTester tester, String label) async {
  await tester.tap(
    find.descendant(
      of: find.byType(DeviceMediaWall),
      matching: find.text(label),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
      '1400x1000: 图片 and 视频 render as high-density square galleries '
      '(>= 5 cols, <= kWallCardMaxSide) with zero overflow',
      (WidgetTester tester) async {
    useSurfaceSize(tester, _desktop);
    await _openWall(
      tester,
      _backend(images: 14, videos: 10, documents: 7),
    );

    for (final String label in <String>['图片', '视频']) {
      await _tapFilter(tester, label);
      final int columns = _columnsOnScreen(tester);
      final double side = tester.getSize(_wallSquares().first).width;
      final double available = _availableWidth(tester);

      expect(columns, greaterThanOrEqualTo(5),
          reason: '$label must show high-density columns on desktop');
      expect(side, lessThanOrEqualTo(kWallCardMaxSide),
          reason: '$label tiles stay compact at <= $kWallCardMaxSide dp');
      expect(
        side,
        closeTo((available - (columns - 1) * kWallCardGap) / columns, 0.5),
      );
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets(
      '1400x1000: 文件 tab switches to compact single-column rows with 34dp icons',
      (WidgetTester tester) async {
    useSurfaceSize(tester, _desktop);
    await _openWall(
      tester,
      _backend(images: 4, videos: 2, documents: 7),
    );

    await _tapFilter(tester, '文件');
    expect(_columnsOnScreen(tester), 1,
        reason: '文件 rows are a compact single-column list');
    final Size iconSize = tester.getSize(_wallSquares().first);
    expect(iconSize.width, 34);
    expect(iconSize.height, 34);
    expect(find.text('doc-6.pdf'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('360x800 phone: 图片 uses 3-column square gallery without overflow',
      (WidgetTester tester) async {
    useSurfaceSize(tester, const Size(360, 800));
    await _openWall(tester, _backend(images: 9, videos: 0, documents: 2));

    expect(_columnsOnScreen(tester), 3);
    final Size first = tester.getSize(_wallSquares().first);
    expect(first.width, closeTo(first.height, 0.5));
    expect(tester.takeException(), isNull);
  });

  testWidgets('320x800 narrow phone: 3-column gallery & compact 文件 rows fit cleanly',
      (WidgetTester tester) async {
    useSurfaceSize(tester, const Size(320, 800));
    await _openWall(tester, _backend(images: 6, videos: 0, documents: 3));

    expect(_columnsOnScreen(tester), 3);
    expect(tester.takeException(), isNull);

    await _tapFilter(tester, '文件');
    expect(_columnsOnScreen(tester), 1);
    expect(find.text('doc-2.pdf'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('120 images on 1400: last tile is fully visible after scrolling',
      (WidgetTester tester) async {
    useSurfaceSize(tester, _desktop);
    await _openWall(tester, _backend(images: 120, videos: 0, documents: 0));

    final Finder last = find.descendant(
      of: find.byType(DeviceMediaWall),
      matching: find.byWidgetPredicate(
        (Widget w) => w is FileThumbnail && w.fileName == 'photo-0.png',
      ),
    );
    expect(last, findsNothing, reason: 'it starts below the fold');

    await tester.scrollUntilVisible(
      last,
      400,
      scrollable: _wallScrollable(),
    );
    await tester.pumpAndSettle();

    final Rect tile = tester.getRect(last);
    final Rect viewport = tester.getRect(_wallScrollable().first);
    expect(tile.bottom, lessThanOrEqualTo(viewport.bottom));
    expect(tester.takeException(), isNull);
  });
}
