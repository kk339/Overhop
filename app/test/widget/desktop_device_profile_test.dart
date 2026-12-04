/// The right pane's **媒体与文件** segment — the 图片 / 视频 / 文件 wall, in the
/// pane (0.2.72; it was a pushed `DeviceProfilePage` behind an `Icons.tune`
/// button before that).
///
/// The user's original report: *"电脑端的会话里，能做成手机那样的文件分类吗，手机
/// 分了图片视频文件来着，电脑这只有一个文件"*. 0.2.27 answered it by adding a
/// second door (a tune button) that pushed the wall as a whole page — which left
/// three views of one conversation's files (文件 tab, tune page, phone copy) and
/// a pane header that only ever said 「消息 / 文件」. 0.2.72 folds the wall into the
/// segmented control itself: 时间线 / 媒体与文件, one door, no tune icon.
///
/// These tests pin what could go wrong with that merge:
///
///  1. the header carries **one** segmented control with those two labels, the
///     tune button is gone, and the second segment draws the three filters
///     **in the pane** (no route, no ← on a desktop);
///  2. a blank right pane (nothing selected) carries neither the segment nor the
///     ⋮;
///  3. the filters show the **seeded** contents, counted;
///  4. a filter with nothing in it says so;
///  5. a phone has exactly **one** 媒体与文件 (the chips under its bar), and it
///     leads to the same wall;
///  6. a 40-character peer name still reads in the desktop header instead of
///     being squeezed out by the segment;
///  7. the round trip 时间线 ⇄ 媒体与文件 works — the thread comes back.
library;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:lanlink_app/data/fake/scenarios.dart';
import 'package:lanlink_app/domain/models.dart';
import 'package:lanlink_app/ui/panes/conversation_thread.dart';
import 'package:lanlink_app/ui/panes/device_profile.dart';
import 'package:lanlink_app/ui/shell/detail_pane.dart';
import 'package:lanlink_app/ui/widgets/file_thumbnail.dart';

import '../support/pump_app.dart';

/// The desktop surface the brief names: 1400×1000 resolves to `ShellLayout.wide`
/// (rail 168 + seam 8 + list 320 + seam 8 ⇒ an 896-wide right pane).
const Size _desktop = Size(1400, 1000);

/// A dialable peer for `initialPeer` — without one no conversation opens, and
/// the header (where the segment lives) is never built.
PeerDevice _peer(String fingerprint,
        {required String alias, bool online = false}) =>
    PeerDevice(
      fingerprint: fingerprint,
      alias: alias,
      kind: DeviceKind.desktop,
      isOnline: online,
      lastPort: 53317,
    );

/// The 媒体与文件 **segment**, scoped to the right pane (the phone's chips are
/// drawn by the same widget, but a desktop never mounts them).
Finder _mediaSegment() => find.descendant(
      of: find.byType(DetailPane),
      matching: find.text('媒体与文件'),
    );

/// The 时间线 **segment**, scoped the same way.
Finder _timelineSegment() => find.descendant(
      of: find.byType(DetailPane),
      matching: find.text('时间线'),
    );

/// The wall's **card count** for the filter currently selected.
///
/// Scoped to [DeviceMediaWall] on purpose: the conversation thread beside it has
/// thumbnails of its own (and a `.file` bubble draws `FileTile`, not this), so an
/// unscoped `find.byType(FileThumbnail)` could count someone else's cards.
int _wallCards(WidgetTester tester) => tester
    .widgetList<FileThumbnail>(
      find.descendant(
        of: find.byType(DeviceMediaWall),
        matching: find.byType(FileThumbnail),
      ),
    )
    .length;

/// Taps one of the three wall filters (`图片` / `视频` / `文件`).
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
  // ── 1. one segmented control, and what its second segment shows ──────────

  testWidgets(
      '1400×1000 desktop: ONE segment — 时间线 / 媒体与文件 — and its second '
      'segment shows the three-filter wall in the pane (no tune icon, no route)',
      (WidgetTester tester) async {
    useSurfaceSize(tester, _desktop);
    final FakeBackend backend = Scenarios.e16SelectionSync();
    addTearDown(backend.dispose);
    await pumpShell(
      tester,
      backend: backend,
      settle: true,
      initialPeer: _peer('AAAA1111', alias: 'Alice Laptop', online: true),
    );

    // The two labels of the one control the merge produces.
    expect(_timelineSegment(), findsOneWidget);
    expect(_mediaSegment(), findsOneWidget);
    // …and the two «消息 / 文件» labels it replaced are gone from the header.
    // (文件 is still a *filter* inside the wall, but only once the wall is shown.)
    expect(
      find.descendant(of: find.byType(DetailPane), matching: find.text('消息')),
      findsNothing,
      reason: 'the segment is 时间线 now, not 消息',
    );
    // RED before 0.2.72: this button pushed `DeviceProfilePage` as a route.
    expect(find.byIcon(Icons.tune), findsNothing,
        reason: 'the media wall is the second segment now — one door, not two');
    // The thread is what 时间线 shows, i.e. the pane opens on the conversation.
    expect(find.byType(ConversationThread), findsOneWidget);
    expect(find.byType(DeviceMediaWall), findsNothing);

    await tester.tap(_mediaSegment());
    await tester.pumpAndSettle();

    expect(find.byType(DeviceMediaWall), findsOneWidget);
    // **In the pane**, not on a route: a pushed page would draw a ← and would
    // sit above the shell. Neither is true of a segment.
    expect(find.byType(BackButton), findsNothing,
        reason: 'nothing was pushed, so there is nothing to go back from');
    expect(find.byType(ConversationThread), findsNothing,
        reason: 'the segment replaces the thread instead of covering it');
    // Exactly the three filters, reused from the phone presentation (no 文字).
    for (final String label in <String>['图片', '视频', '文件']) {
      expect(
        find.descendant(
            of: find.byType(DeviceMediaWall), matching: find.text(label)),
        findsOneWidget,
        reason: '$label filter missing on the desktop wall',
      );
    }
    expect(find.text('文字'), findsNothing);
  });

  testWidgets('no conversation selected ⇒ no segment and no ⋮',
      (WidgetTester tester) async {
    useSurfaceSize(tester, _desktop);
    final FakeBackend backend = Scenarios.e16SelectionSync();
    addTearDown(backend.dispose);
    // No `initialPeer`: the right pane is the placeholder, exactly as when the
    // user has just launched the app or archived the open conversation.
    await pumpShell(tester, backend: backend, settle: true);

    expect(_mediaSegment(), findsNothing,
        reason: 'nothing is selected, so there is no peer to show a wall for');
    expect(find.byType(DeviceMediaWall), findsNothing);
    // …and neither is the ⋮, which is the company the segment keeps.
    //
    // **Scoped to the detail pane (0.2.56).** The middle pane's module header now
    // carries a ⋮ of its own (重新扫描 / 手动填写 IP 连接), with the same tooltip —
    // an unscoped `byTooltip('更多')` would match the wrong one.
    expect(_detailMenu(), findsNothing);
  });

  // ── 2. the three filters, by their seeded contents ──────────────────────

  testWidgets(
      'the three filters carry the seeded files — 1 图片 / 1 视频 / 1 文件 — not '
      'just three labels', (WidgetTester tester) async {
    useSurfaceSize(tester, _desktop);
    // E20's bound conversation: photo.png (image), clip.mp4 (video),
    // notes.pdf (neither ⇒ 文件). One of each, so a filter that lost its
    // predicate would be caught by the count.
    final FakeBackend backend = Scenarios.e20ConversationFiles();
    addTearDown(backend.dispose);
    await pumpShell(
      tester,
      backend: backend,
      settle: true,
      initialPeer: _peer('E2000020', alias: 'Eve Laptop', online: true),
    );
    await tester.tap(_mediaSegment());
    await tester.pumpAndSettle();

    // The wall opens on 图片.
    expect(_wallCards(tester), 1, reason: 'photo.png belongs to 图片');

    await _tapFilter(tester, '视频');
    expect(_wallCards(tester), 1, reason: 'clip.mp4 belongs to 视频');

    await _tapFilter(tester, '文件');
    expect(_wallCards(tester), 1,
        reason: 'notes.pdf is neither image nor video ⇒ 文件');

    // Back to 图片: the switch is not one-way.
    await _tapFilter(tester, '图片');
    expect(_wallCards(tester), 1);
  });

  testWidgets(
      'a filter with nothing in it says so — E16 has an image and a clip but no '
      'document', (WidgetTester tester) async {
    useSurfaceSize(tester, _desktop);
    final FakeBackend backend = Scenarios.e16SelectionSync();
    addTearDown(backend.dispose);
    await pumpShell(
      tester,
      backend: backend,
      settle: true,
      initialPeer: _peer('AAAA1111', alias: 'Alice Laptop', online: true),
    );
    await tester.tap(_mediaSegment());
    await tester.pumpAndSettle();

    expect(_wallCards(tester), 1, reason: 'photo.png');

    await _tapFilter(tester, '视频');
    expect(_wallCards(tester), 1, reason: 'clip.mp4');

    await _tapFilter(tester, '文件');
    expect(_wallCards(tester), 0, reason: 'E16 carries no document');
    // The pane's own "nothing here" copy (the empty state the removed 文件 tab
    // carried — one sentence, kept in `EmptyState.conversationFiles`).
    expect(find.text('本会话还没有文件'), findsOneWidget);
  });

  // ── 3. the phone is the same one control ────────────────────────────────

  testWidgets(
      '600×1200 phone: still exactly ONE 媒体与文件 — the chips under the bar — '
      'and it leads to the same wall', (WidgetTester tester) async {
    useSurfaceSize(tester, const Size(600, 1200));
    final FakeBackend backend = Scenarios.e16SelectionSync();
    addTearDown(backend.dispose);
    await pumpShell(
      tester,
      backend: backend,
      settle: true,
      initialPeer: _peer('AAAA1111', alias: 'Alice Laptop', online: true),
    );

    // The narrow shell draws no header row (`DetailPane.showBack`), so the chips
    // are the only 媒体与文件 on the page. `findsOneWidget` is the regression
    // guard for "two identical doors appeared" — which is exactly what the
    // 0.2.27 tune button did while the 消息 / 文件 chips were also there.
    expect(find.text('媒体与文件'), findsOneWidget);

    await tester.tap(find.text('媒体与文件'));
    await tester.pumpAndSettle();
    expect(find.byType(DeviceMediaWall), findsOneWidget);
    // Same wall, same counts as the desktop: one implementation, one segment.
    expect(_wallCards(tester), 1);
    await _tapFilter(tester, '视频');
    expect(_wallCards(tester), 1);
    await _tapFilter(tester, '文件');
    expect(_wallCards(tester), 0);
    expect(find.text('本会话还没有文件'), findsOneWidget);
  });

  // ── 4. a long peer name must not be squeezed out ─────────────────────────

  testWidgets(
      '40-character peer name on 1400: the header neither overflows nor hides the '
      'name behind the segment and the ⋮', (WidgetTester tester) async {
    useSurfaceSize(tester, _desktop);
    // Exactly 40 characters, all CJK — the widest plausible alias at one em each.
    final String longAlias = '超长对端设备名称' * 5;
    expect(longAlias.length, 40);

    final FakeBackend backend = FakeBackend(
      devices: <PeerDevice>[
        PeerDevice(
          fingerprint: 'LONG0001',
          alias: longAlias,
          kind: DeviceKind.desktop,
          lastPort: 53317,
        ),
      ],
    );
    addTearDown(backend.dispose);
    final Conversation conversation = backend.repo.addConversation(
      id: 'c-long',
      deviceFingerprint: 'LONG0001',
      createdAt: fixedEpoch,
      lastMessageAt: fixedEpoch,
    );
    backend.repo.addMessage(
      id: 'm-long',
      conversationId: conversation.id,
      direction: MessageDirection.incoming,
      status: MessageStatus.done,
      createdAt: fixedEpoch,
      files: <FileAttachment>[
        FileAttachment(
          id: 'f-long',
          messageId: 'm-long',
          fileName: 'photo.png',
          size: 2048,
          sha256: 'AA',
          mime: 'image/png',
          localPath: '/received/photo.png',
        ),
      ],
    );

    await pumpShell(
      tester,
      backend: backend,
      settle: true,
      initialPeer: _peer('LONG0001', alias: longAlias),
    );

    // No `RenderFlex overflowed` / clipped-text exception anywhere.
    expect(tester.takeException(), isNull);

    // Scoped to the **right pane**: the middle pane's device row shows the same
    // alias, and the assertion below is about the *header*'s column.
    final Finder name = find.descendant(
      of: find.byType(DetailPane),
      matching: find.text(longAlias),
    );
    expect(name, findsOneWidget);

    // `didExceedMaxLines == false` is the strongest reading of "名字仍可读": the
    // whole 40 characters are laid out, not ellipsised away.
    final RenderParagraph paragraph =
        tester.renderObject<RenderParagraph>(name);
    final Size nameSize = tester.getSize(name);
    debugPrint('[0.2.72] 40-char alias @1400×1000: name box '
        '${nameSize.width.toStringAsFixed(1)}×'
        '${nameSize.height.toStringAsFixed(1)}, '
        'ellipsised=${paragraph.didExceedMaxLines}');
    expect(paragraph.didExceedMaxLines, isFalse,
        reason: '40 chars fit the 896-wide right pane; the segment must not eat '
            'the name');
    expect(nameSize.width, greaterThan(300),
        reason: 'the name keeps a real column, not a sliver');

    // The ⋮ owns the pane's trailing edge, the segment sits left of it, and the
    // name keeps its own column left of both.
    expect(
      tester.getCenter(_mediaSegment()).dx,
      lessThan(tester.getCenter(_detailMenu()).dx),
      reason: 'the segment is left of the ⋮',
    );
    expect(tester.getCenter(_detailMenu()).dx,
        greaterThan(tester.getCenter(name).dx));

    // And the long name does not stop the segment from working.
    await tester.tap(_mediaSegment());
    await tester.pumpAndSettle();
    expect(find.byType(DeviceMediaWall), findsOneWidget);
  });

  // ── 5. the round trip ────────────────────────────────────────────────────

  testWidgets('时间线 ⇄ 媒体与文件: the thread comes back',
      (WidgetTester tester) async {
    useSurfaceSize(tester, _desktop);
    final FakeBackend backend = Scenarios.e16SelectionSync();
    addTearDown(backend.dispose);
    await pumpShell(
      tester,
      backend: backend,
      settle: true,
      initialPeer: _peer('AAAA1111', alias: 'Alice Laptop', online: true),
    );

    await tester.tap(_mediaSegment());
    await tester.pumpAndSettle();
    expect(find.byType(DeviceMediaWall), findsOneWidget);
    expect(find.byType(ConversationThread), findsNothing);

    await tester.tap(_timelineSegment());
    await tester.pumpAndSettle();
    expect(find.byType(DeviceMediaWall), findsNothing);
    expect(find.byType(ConversationThread), findsOneWidget,
        reason: 'the timeline is one tap back — the segment keeps its state, '
            'and both directions work');
    // Nothing was navigated, so the segment is still where it always was.
    expect(_mediaSegment(), findsOneWidget);
  });
}

/// The **detail** pane's ⋮, scoped.
///
/// Since 0.2.56 the middle pane's module header has a ⋮ too, and it carries the
/// same 「更多」 tooltip (the two shells have always used that word for their
/// overflow). Scoping is what keeps these assertions about the right pane's
/// button — an unscoped finder would match both and fail on the count.
Finder _detailMenu() => find.descendant(
      of: find.byType(DetailPane),
      matching: find.byTooltip('更多'),
    );
