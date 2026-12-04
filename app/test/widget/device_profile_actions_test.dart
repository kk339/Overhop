/// The media wall's cards are **actionable** (0.2.59) — and the segment that
/// shows them has a name that matches what it opens.
///
/// Two user reports, one wall:
///  1. *"墙上的卡片点不开"* — true by construction: the wall's `_card` returned a
///     bare `Column` with no gesture anywhere, so no card had ever been
///     clickable. Not a regression, a never-built;
///  2. *"选一个文件 → 跳到它当初被发出来的那条消息"* — the reason the wall exists
///     as a second view of the same attachments.
///
/// What this file pins, in the user's own terms:
///  * a **single tap opens the file**, through `openLocalPath` (the one shared
///    implementation), not through a private copy;
///  * a tap on a card whose file is **off disk** opens nothing and says
///    「文件已不在原位置，无法打开」 — the same sentence the timeline gives;
///  * **long press** (a finger) and **right click** (a mouse) both open the same
///    two-row menu, in the fixed order 打开 → 转到消息;
///  * 「转到消息」 brings the **时间线** segment forward (0.2.72: it used to close
///    the pushed page with the owning message's id; there is no page any more, so
///    the segment switches and the id goes to `requestReveal`);
///  * the segment is called **媒体与文件**, and 「设备设置」 is gone from both
///    layouts (the wall never had settings in the first place — see the header
///    of `device_profile.dart`);
///  * the 「大小 时间」 line above a card is **exactly the card's width** — it used
///    to take the whole row (a 570-wide line over a 285-wide card on a phone), so
///    the time floated in empty space to the right of the card it belongs to.
///
/// Behavioural only: every assertion reads what a user could see or what the
/// fake platform port was asked to do.
library;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:lanlink_app/data/fake/scenarios.dart';
import 'package:lanlink_app/domain/models.dart';
import 'package:lanlink_app/ui/panes/conversation_thread.dart';
import 'package:lanlink_app/ui/panes/device_profile.dart';
import 'package:lanlink_app/ui/shell/shell_module.dart';
import 'package:lanlink_app/ui/widgets/file_thumbnail.dart';

import '../support/pump_app.dart';

/// The segment's label after 0.2.72 — one string, two layouts, and this test.
const String _kEntry = '媒体与文件';

/// The label the entry carried before 0.2.59. It must not be findable anywhere:
/// two names for one door is exactly what the rename removes.
const String _kOldEntry = '设备设置';

/// The two menu rows, in their fixed order.
const String _kOpen = '打开';
const String _kReveal = '转到消息';

/// What a tap on a card whose source is gone answers (identical to the
/// timeline's wording — one sentence, one meaning).
const String _kGoneNotice = '文件已不在原位置，无法打开';

/// `Scenarios.e16SelectionSync`'s image attachment: its path, and the message it
/// arrived with. The wall's default filter is 图片, so this is the one card the
/// wall draws before any filter is tapped.
const String _kPhotoPath = '/received/photo.png';

/// The peer `e16SelectionSync` is about — `initialPeer` has to be dialable, and
/// `openActive` resolves it to that conversation.
PeerDevice _peer() => const PeerDevice(
      fingerprint: 'AAAA1111',
      alias: 'Alice Laptop',
      kind: DeviceKind.desktop,
      isOnline: true,
      lastPort: 53317,
    );

/// The wall card of the one image in the fixture — scoped to the wall, because
/// the timeline beside it (when 时间线 is the open segment) has thumbnails of
/// its own.
Finder _photoCard() => find.descendant(
      of: find.byType(DeviceMediaWall),
      matching: find.byType(FileThumbnail),
    );

/// The 损毁 card's glyph — the tap target when the source is off disk (there is
/// no `FileThumbnail` in that state by design: `_isBroken` chooses the white
/// card). Tapping the glyph still reaches the card's `GestureDetector`, which is
/// an ancestor of it.
Finder _brokenCard() => find.descendant(
      of: find.byType(DeviceMediaWall),
      matching: find.byIcon(Icons.broken_image_outlined),
    );

/// The card's `yyyy-MM-dd HH:mm` paragraph.
Finder _timeText() => find
    .descendant(
      of: find.byType(DeviceMediaWall),
      matching: find.textContaining(RegExp(r'^\d{4}-\d{2}-\d{2} \d{2}:\d{2}$')),
    )
    .first;

/// The 「大小 时间」 **row** — the nearest `Row` above the time paragraph.
///
/// `find.ancestor` orders its matches from the closest ancestor outward
/// (`_AncestorMixin._collectAncestors` walks up with `visitAncestorElements`),
/// so `.first` is the meta line and not, say, the filter row above the wall or
/// the wide wall's own per-row `Row`.
Finder _metaRow() =>
    find.ancestor(of: _timeText(), matching: find.byType(Row)).first;

void main() {
  /// Mounts the real shell and opens the wall through the 媒体与文件 segment.
  ///
  /// [prepared] runs against the fake **before** the segment is opened, which is
  /// how the "file is off disk" case is set up: the wall's source probe runs on
  /// its first frame, so the answer has to exist by then.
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
    await tester.tap(find.text(_kEntry));
    await tester.pumpAndSettle();
    expect(find.byType(DeviceMediaWall), findsOneWidget,
        reason: 'the segment is the only way in, so it has to work');
    return backend;
  }

  /// Lets a floating notice (2 s) expire so the test ends with no live timers.
  Future<void> drainNotice(WidgetTester tester) async {
    await tester.pump(const Duration(seconds: 3));
  }

  testWidgets(
      'entry: the segment is called 媒体与文件, and 设备设置 is gone from the '
      'phone', (WidgetTester tester) async {
    useSurfaceSize(tester, const Size(600, 800));
    final FakeBackend backend = Scenarios.e16SelectionSync();
    addTearDown(backend.dispose);
    await pumpShell(tester, backend: backend, settle: true, initialPeer: _peer());

    // RED before the rename: this was the only label the bar carried.
    expect(find.text(_kEntry), findsOneWidget);
    expect(find.byTooltip(_kOldEntry), findsNothing,
        reason: 'one door, one name — the old label promised settings the wall '
            'deliberately does not have');
    // 0.2.72: the segment replaced the tune button, so there is exactly one way
    // in and the two labels are 时间线 / 媒体与文件.
    expect(find.byIcon(Icons.tune), findsNothing);
    expect(find.text(RightTab.timeline.label), findsOneWidget);
  });

  testWidgets(
      'entry: the desktop header carries the same 媒体与文件, and no 设备设置',
      (WidgetTester tester) async {
    useSurfaceSize(tester, const Size(1400, 1000));
    final FakeBackend backend = Scenarios.e16SelectionSync();
    addTearDown(backend.dispose);
    await pumpShell(tester, backend: backend, settle: true, initialPeer: _peer());

    expect(find.text(_kEntry), findsOneWidget,
        reason: 'the wide / compact header keeps the same two options');
    expect(find.byTooltip(_kOldEntry), findsNothing);
    expect(find.byIcon(Icons.tune), findsNothing,
        reason: 'one segmented control, no separate wall button');
  });

  // ── 0.2.72: the card carries 文件名 / 大小 时间, as the reference draws it ──

  /// One conversation with one image whose attachment carries [size] bytes
  /// (`-1` = unknown, the wire's own encoding).
  FakeBackend backendWithSize(int size, {String fileName = 'photo.png'}) {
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
          mime: 'image/png',
          localPath: _kPhotoPath,
        ),
      ],
    );
    return backend;
  }

  /// The 「文件名」 line of the one card on the wall, scoped to the wall.
  Finder nameLine() => find.descendant(
        of: find.byType(DeviceMediaWall),
        matching: find.text('photo.png'),
      );

  testWidgets(
      '★ card: the FILE NAME on the first line, then 大小 (left) + 时间 (right) — '
      'the size comes from the attachment itself', (WidgetTester tester) async {
    useSurfaceSize(tester, const Size(600, 800));
    final FakeBackend backend = backendWithSize(2048);
    addTearDown(backend.dispose);
    await pumpShell(
      tester,
      backend: backend,
      settle: true,
      initialPeer: _peer(),
    );
    await tester.tap(find.text(_kEntry));
    await tester.pumpAndSettle();

    // 2048 bytes through `fileSizeText` — the same formatter the timeline's rows
    // and the 最近文件 list use, so the three surfaces cannot disagree.
    final Finder size = find.descendant(
      of: find.byType(DeviceMediaWall),
      matching: find.text('2.0 KB'),
    );
    expect(size, findsOneWidget,
        reason: 'the reference card carries the file size; the wall did not');

    // 大小 and 时间 share one line, size on the left.
    expect(tester.getCenter(size).dy, closeTo(tester.getCenter(_timeText()).dy, 0.5),
        reason: 'they are one line: 大小 时间');
    expect(tester.getTopLeft(size).dx,
        lessThan(tester.getTopLeft(_timeText()).dx));

    // …and the file's own name is the line above them — not 来源: the wall is
    // already scoped to one conversation, so one peer name on every card said
    // nothing, while the name said which file this is.
    expect(nameLine(), findsOneWidget);
    expect(tester.getTopLeft(nameLine()).dy,
        lessThan(tester.getTopLeft(size).dy),
        reason: 'the file name is the card header, size+time is under it');
    // Nothing on the card repeats the peer: the pane header already names it.
    expect(
      find.descendant(
          of: find.byType(DeviceMediaWall), matching: find.text('Alice Laptop')),
      findsNothing,
      reason: 'the wall must not print the peer name on every card any more',
    );
  });

  testWidgets(
      '★ card: an UNKNOWN size (-1) draws no size segment at all — never 0 B, '
      'and the time keeps the card\'s right edge', (WidgetTester tester) async {
    useSurfaceSize(tester, const Size(600, 800));
    final FakeBackend backend = backendWithSize(-1);
    addTearDown(backend.dispose);
    await pumpShell(
      tester,
      backend: backend,
      settle: true,
      initialPeer: _peer(),
    );
    await tester.tap(find.text(_kEntry));
    await tester.pumpAndSettle();

    // `-1` is the wire's "unknown": the segment is absent, not a made-up number.
    expect(
      find.descendant(
          of: find.byType(DeviceMediaWall), matching: find.text('未知大小')),
      findsNothing,
      reason: 'no room for a sentence in the meta line, and nothing to say',
    );
    expect(
      find.descendant(of: find.byType(DeviceMediaWall), matching: find.text('0 B')),
      findsNothing,
      reason: 'an unknown size is NOT zero — printing 0 B would be a lie',
    );
    // The empty slot still holds its width, so the time sits where every other
    // card's time sits: on the card's trailing edge.
    final Rect card = tester.getRect(_photoCard());
    expect(tester.getTopRight(_timeText()).dx, closeTo(card.right, 0.5),
        reason: 'dropping the size must not drag the time off the card\'s edge');
  });

  testWidgets(
      '★ card: a 40-character file name on a 145-wide card ellipsises on ONE line '
      '— the name is not wrapped, and nothing overflows',
      (WidgetTester tester) async {
    // 40 characters is the widest plausible name, and under the widget-test font
    // one glyph is one em: 40 × 14 ≈ 560 px against the 145-px card a 320-wide
    // phone gives it. It has to shorten, not wrap (a wrapped name would make the
    // card taller and the grid's rows stop lining up).
    final String longName = '${'a' * 36}.png';
    expect(longName.length, 40);

    useSurfaceSize(tester, const Size(320, 800));
    final FakeBackend backend = backendWithSize(2048, fileName: longName);
    addTearDown(backend.dispose);
    await pumpShell(
      tester,
      backend: backend,
      settle: true,
      initialPeer: _peer(),
    );
    await tester.tap(find.text(_kEntry));
    await tester.pumpAndSettle();

    final Finder name = find.descendant(
      of: find.byType(DeviceMediaWall),
      matching: find.text(longName),
    );
    expect(name, findsOneWidget);

    final RenderParagraph paragraph =
        tester.renderObject<RenderParagraph>(name);
    final RenderBox card = tester.renderObject<RenderBox>(_photoCard());
    debugPrint('[0.2.72] 40-char file name @320: card ${card.size.width} wide, '
        'name box ${tester.getSize(name).width}×'
        '${tester.getSize(name).height.toStringAsFixed(1)}, '
        'maxLines=${paragraph.maxLines}, '
        'ellipsised=${paragraph.didExceedMaxLines}');

    expect(paragraph.maxLines, 1,
        reason: 'one line, always — the card height has to stay stable');
    expect(paragraph.didExceedMaxLines, isTrue,
        reason: '40 em into 145 px cannot fit, so the ellipsis HAS to be what '
            'happens (a silent clip would look like a shorter name)');
    expect(tester.getSize(name).width, lessThanOrEqualTo(card.size.width),
        reason: 'the name never paints past the card it belongs to');
    expect(tester.getSize(name).height, lessThan(2 * 14 * 1.45),
        reason: 'and it did not wrap onto a second line');
    expect(tester.takeException(), isNull,
        reason: 'no RenderFlex overflow from the long name');
  });

  testWidgets('card: a single tap opens THIS file, through the shared port call',
      (WidgetTester tester) async {
    final FakeBackend backend = await openProfile(tester);

    await tester.tap(_photoCard());
    await tester.pumpAndSettle();

    expect(backend.platform.opened, <String>[_kPhotoPath],
        reason: 'the wall must hand the platform the card\'s own path — the '
            'same `openFile` the timeline uses');
    expect(find.text(_kGoneNotice), findsNothing,
        reason: 'the file is on disk, so there is nothing to apologise for');
  });

  testWidgets(
      '★ card: a file that is off disk opens NOTHING and says why — the tap is '
      'not swallowed just because the card is 损毁',
      (WidgetTester tester) async {
    final FakeBackend backend = await openProfile(
      tester,
      prepared: (FakeBackend backend) =>
          backend.platform.setExists(_kPhotoPath, false),
    );

    // The card is drawn in its 损毁 state — that is `_isBroken`'s job, and it
    // still only decides which picture to paint.
    expect(_brokenCard(), findsOneWidget);

    await tester.tap(_brokenCard());
    await tester.pumpAndSettle();

    expect(backend.platform.opened, isEmpty,
        reason: 'never call the platform with a path we know is gone');
    expect(find.text(_kGoneNotice), findsOneWidget,
        reason: 'the same sentence the timeline gives — the wall is not a fourth '
            'opinion');
    await drainNotice(tester);
  });

  testWidgets(
      'menu: long press opens 打开 then 转到消息 — two rows, fixed order, both '
      'live (long press = the phone gesture)', (WidgetTester tester) async {
    final FakeBackend backend = await openProfile(tester);

    await tester.longPress(_photoCard());
    await tester.pumpAndSettle();

    expect(find.text(_kOpen), findsOneWidget);
    expect(find.text(_kReveal), findsOneWidget);
    // 打开 is what the card's own tap does, so it leads.
    expect(
      tester.getTopLeft(find.text(_kOpen)).dy,
      lessThan(tester.getTopLeft(find.text(_kReveal)).dy),
      reason: 'the order is part of the menu, not an accident of building',
    );

    // 「打开」 is not a decoration: it does what the single tap does.
    await tester.tap(find.text(_kOpen));
    await tester.pumpAndSettle();
    expect(backend.platform.opened, <String>[_kPhotoPath]);
    expect(find.byType(DeviceMediaWall), findsOneWidget,
        reason: '"open" must not also leave the segment');
  });

  testWidgets(
      'menu: right click (the desktop gesture) opens the same two rows',
      (WidgetTester tester) async {
    final FakeBackend backend = await openProfile(
      tester,
      size: const Size(1400, 1000),
    );

    // A mouse's secondary button, not a long press: the desktop path has to be
    // wired too (`onSecondaryTapDown`), and it is the one that carries the
    // cursor position the menu opens at.
    await tester.tap(_photoCard(), buttons: kSecondaryButton);
    await tester.pumpAndSettle();

    expect(find.text(_kOpen), findsOneWidget);
    expect(find.text(_kReveal), findsOneWidget);
    expect(backend.platform.opened, isEmpty,
        reason: 'a right click opens a menu; it never opens the file by itself');
  });

  testWidgets(
      '★ 转到消息: the 时间线 segment comes forward (the wall hands the message id '
      'to the conversation), and the card is not opened',
      (WidgetTester tester) async {
    final FakeBackend backend = await openProfile(tester);
    expect(backend.platform.opened, isEmpty);

    await tester.longPress(_photoCard());
    await tester.pumpAndSettle();
    await tester.tap(find.text(_kReveal));
    await tester.pumpAndSettle();

    // The user asked for "the message this file came in with": the wall steps
    // aside and the thread is what they see (0.2.72 replaced the pushed page's
    // `Navigator.pop(id)` with exactly this pair of calls).
    expect(find.byType(DeviceMediaWall), findsNothing,
        reason: '"转到消息" means the timeline, not staying on the wall');
    expect(find.byType(ConversationThread), findsOneWidget,
        reason: 'the thread is mounted and is now the visible segment');
    // The tap that opened the menu must not have opened the file.
    expect(backend.platform.opened, isEmpty);
  });

  testWidgets(
      '★ a 损毁 card\'s menu greys 打开 (it cannot work) but keeps 转到消息 (it '
      'always can)', (WidgetTester tester) async {
    await openProfile(
      tester,
      prepared: (FakeBackend backend) =>
          backend.platform.setExists(_kPhotoPath, false),
    );

    await tester.longPress(_brokenCard());
    await tester.pumpAndSettle();

    // The row is *drawn* — greying out is the documented alternative to hiding
    // it (docs/19 §9.6) — but it is inert, and `fast_menu`'s key is how that is
    // read without reaching into a private widget.
    final InkWell openRow = tester.widget<InkWell>(
      find.byKey(const ValueKey<String>('fast-menu-open')),
    );
    expect(openRow.onTap, isNull,
        reason: 'an entry that could not work is greyed out, not left clickable');
    final InkWell revealRow = tester.widget<InkWell>(
      find.byKey(const ValueKey<String>('fast-menu-reveal')),
    );
    expect(revealRow.onTap, isNotNull,
        reason: '「转到消息」 needs no file on disk — it is about the message');
  });

  // ── 5. 「大小 时间」 is exactly as wide as the card (0.2.59) ───────────────
  //
  // The defect: the line had no width of its own, the wall's list hands its
  // children the **tight** row width, so on a 320-wide phone the time sat on a
  // 290-wide line above a 145-wide card, and on a desktop on a 1370-wide line
  // above a 240-wide card. Measured in logical px, on both sides of
  // `kNarrowBreakpoint` — because the fix must hold in the phone path *and* the
  // wide grid, and neither may move its card edge or its column count.
  for (final Size surface in <Size>[
    Size(320, 800),
    Size(600, 800),
    Size(1400, 1000),
  ]) {
    testWidgets(
        'meta line: the 「大小 时间」 row is the CARD\'s width, not the row\'s '
        '(${surface.width.toInt()}×${surface.height.toInt()})',
        (WidgetTester tester) async {
      await openProfile(tester, size: surface);

      final Rect card = tester.getRect(_photoCard());
      final Rect meta = tester.getRect(_metaRow());
      // The measured numbers, in the same style the grid test prints its own
      // geometry: a judgement about pixels should leave a trace of the pixels.
      debugPrint('[0.2.72] ${surface.width.toInt()}×${surface.height.toInt()}: '
          'card ${card.width.toStringAsFixed(2)} wide, '
          'meta line ${meta.width.toStringAsFixed(2)} wide, '
          'card right ${card.right.toStringAsFixed(1)}, '
          'time right ${tester.getTopRight(_timeText()).dx.toStringAsFixed(1)}');

      // The judgement asked for: two `getSize`s, compared.
      expect(meta.width, closeTo(card.width, 0.01),
          reason: 'the 大小/时间 line must be exactly the square\'s width — '
              'card ${card.width}, line ${meta.width}');
      // Same left edge, so "same width" also means "same column" (a line that
      // were merely centred would pass the width test and still look wrong).
      expect(meta.left, closeTo(card.left, 0.01),
          reason: 'the line starts on the card\'s own left edge');
      // …and the time therefore ends where the card ends, which is the thing
      // the user actually saw floating in the middle of nowhere.
      expect(tester.getTopRight(_timeText()).dx, closeTo(card.right, 0.5),
          reason: 'the time ends on the card\'s right edge');
      // Regression guard: the old defect was a line as wide as the row.
      expect(meta.width, lessThan(surface.width),
          reason: 'a line as wide as the window is the bug, not the fix');
      expect(tester.takeException(), isNull,
          reason: 'a narrower line may not overflow (the time scales down)');
    });
  }
}
