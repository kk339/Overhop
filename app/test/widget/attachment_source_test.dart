/// **One** judgement of "is this attachment still on disk?" — and the tap that
/// no longer dies silently (0.2.48).
///
/// Two defects, one cause: the surfaces each had their own idea of whether a
/// file existed, and the ones that did not check acted on the answer anyway.
///
/// * the **timeline** only probed `outgoing` messages in `failed` / `canceled`
///   (through `canResend`), so a `done` message whose source was gone drew a
///   healthy, clickable row;
/// * the **media wall** used to keep a private `Map<String, bool>` of broken
///   cards and its own `exists` loop — a fourth opinion on one file;
/// * 「打开」 in both places called `platform.openFile` blind: no `exists`
///   pre-check and no `catch`. On Android the bridge answers
///   `result.error("open_missing")` (which the Dart adapter does not swallow) and
///   on Windows `explorer <missing>` simply does nothing — so the tap produced
///   **no visible effect on either platform**.
///
/// This is not an edge case: on Android a picked or shared file is a **cache
/// copy** that is deleted once the send succeeds, while the attachment row keeps
/// pointing at it. Every successfully sent file is in this state.
///
/// The state below is therefore the ordinary one, not a contrived one: a
/// `done` outgoing file message whose `localPath` no longer exists.
///
/// **0.2.72** — the wall is the right pane's 媒体与文件 **segment** now, not a
/// pushed page (`DeviceProfilePage` is gone), and the flat 文件 tab it used to
/// sit beside is gone with it. The judgement it shares with the timeline is
/// unchanged: the same [SourceAvailability], the same 「文件已不在原位置，无法
/// 打开」 answer from the same `openLocalPath`.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:lanlink_app/data/fake/fake_backend.dart';
import 'package:lanlink_app/domain/models.dart';
import 'package:lanlink_app/ui/panes/device_profile.dart';
import 'package:lanlink_app/ui/shell/shell_module.dart';
import 'package:lanlink_app/ui/theme.dart';

import '../support/fakes.dart';
import '../support/pump_app.dart';

const String _conv = 'c-src';
const String _fingerprint = 'EE11';
const String _gonePath = '/cache/picked-copy.bin';
const String _goneName = 'picked-copy.bin';

/// What the timeline says about an outgoing message whose source is gone (A2-18).
const String _kTimelineLabel = '源文件不可用';

/// What the 最近文件 list still says about the same file (FileTile's own label).
const String _kListLabel = '文件已不在原位置';

/// What a tap says when the file is not there.
const String _kTapNotice = '文件已不在原位置，无法打开';

PeerDevice _peer() => const PeerDevice(
      fingerprint: _fingerprint,
      alias: '小k',
      kind: DeviceKind.desktop,
      isOnline: true,
      lastPort: 53317,
    );

/// A conversation with one **`done`, outgoing** file message.
///
/// [gone] `true` puts the source off disk — the state every successful Android
/// send leaves behind, because the cache copy is discarded after the upload.
Future<FakeBackend> _seed(WidgetTester tester, {bool gone = true}) async {
  useSurfaceSize(tester, const Size(1400, 1000));
  final FakeBackend backend = FakeBackend();
  addTearDown(backend.dispose);
  backend.repo.addDevice(_peer());
  backend.repo.addConversation(
    id: _conv,
    deviceFingerprint: _fingerprint,
    createdAt: fixedEpoch,
    lastMessageAt: fixedEpoch,
  );
  backend.repo.addMessage(
    id: 'm-1',
    conversationId: _conv,
    direction: MessageDirection.outgoing,
    status: MessageStatus.done,
    kind: MessageKind.file,
    files: const <FileAttachment>[
      FileAttachment(
        id: 'f-1',
        messageId: 'm-1',
        fileName: _goneName,
        size: 2048,
        sha256: 'AA',
        localPath: _gonePath,
      ),
    ],
    createdAt: fixedEpoch,
    updatedAt: fixedEpoch,
  );
  if (gone) {
    backend.platform.setExists(_gonePath, false);
  }
  return backend;
}

/// Opens the right pane's 媒体与文件 segment, then its 文件 filter (the
/// attachment is a `.bin`, so it belongs to neither 图片 nor 视频).
Future<void> _openWallFiles(WidgetTester tester) async {
  await tester.tap(find.text(RightTab.media.label));
  await tester.pumpAndSettle();
  await tester.tap(
    find.descendant(
      of: find.byType(DeviceMediaWall),
      matching: find.text('文件'),
    ),
  );
  await tester.pumpAndSettle();
}

/// The wall's 损毁 glyphs — its way of saying "this source is gone" (the wall
/// has no row label to dim: a card is a picture).
Finder _brokenCards() => find.descendant(
      of: find.byType(DeviceMediaWall),
      matching: find.byIcon(Icons.broken_image_outlined),
    );

void main() {
  testWidgets(
      '★ criterion 1 (timeline): a message whose source is gone is marked, and '
      'tapping its row SAYS SO instead of doing nothing',
      (WidgetTester tester) async {
    final FakeBackend backend = await _seed(tester);
    await pumpShell(
      tester,
      backend: backend,
      settle: true,
      initialPeer: _peer(),
    );

    // The row is already honest by the time it is drawn: the probe runs for
    // `done` messages too (it used to look only at failed/canceled ones).
    expect(find.text(_kTimelineLabel), findsWidgets,
        reason: 'a `done` message whose file is gone must be marked');

    await tester.tap(find.text(_goneName));
    await tester.pumpAndSettle();

    expect(find.text(_kTapNotice), findsOneWidget,
        reason: 'the tap must answer — silence is the reported defect');
    expect(backend.platform.opened, isEmpty,
        reason: 'and it must not call the platform with a missing path');

    // Let the notice retire before the tree goes away.
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets(
      '★ criterion 1 (媒体与文件): same judgement, same answer — the card is '
      'drawn 损毁, and a tap still explains itself',
      (WidgetTester tester) async {
    final FakeBackend backend = await _seed(tester);
    await pumpShell(
      tester,
      backend: backend,
      settle: true,
      initialPeer: _peer(),
    );
    await _openWallFiles(tester);

    // The wall's broken state is the glyph, not a dimmed row: this is the
    // judgement that used to be a private `Map` on the page (0.2.48).
    expect(_brokenCards(), findsOneWidget,
        reason: 'the wall must reach the same verdict as the timeline');

    await tester.tap(_brokenCards());
    await tester.pumpAndSettle();

    expect(find.text(_kTapNotice), findsOneWidget,
        reason: 'a tap that says nothing is the defect this release removed');
    expect(backend.platform.opened, isEmpty);

    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets(
      '★ criterion 1 (control): a file that IS there behaves exactly as before — '
      'it opens, and nothing is marked',
      (WidgetTester tester) async {
    final FakeBackend backend = await _seed(tester, gone: false);
    await pumpShell(
      tester,
      backend: backend,
      settle: true,
      initialPeer: _peer(),
    );

    expect(find.text(_kTimelineLabel), findsNothing);
    expect(find.text(_kListLabel), findsNothing);

    await tester.tap(find.text(_goneName));
    await tester.pumpAndSettle();

    expect(backend.platform.opened, <String>[_gonePath],
        reason: 'a present file opens through the same port call as before');
    expect(find.text(_kTapNotice), findsNothing);
  });

  testWidgets(
      '★ criterion 2: the same file is judged the same way by 消息 / 媒体与文件 / '
      '最近文件 — one rule, three surfaces',
      (WidgetTester tester) async {
    final FakeBackend backend = await _seed(tester);

    // 1. 消息 (the default right segment).
    await pumpShell(
      tester,
      backend: backend,
      settle: true,
      initialPeer: _peer(),
    );
    expect(find.text(_kTimelineLabel), findsWidgets, reason: '时间线');
    // 2. 媒体与文件, in the same mounted shell — the wall's verdict is a glyph
    //    (not a label): the card is drawn from `dangerBroken`.
    await _openWallFiles(tester);
    expect(_brokenCards(), findsOneWidget,
        reason: '媒体与文件 must reach the same verdict as the timeline');

    // 3. 最近文件 is a different module, so `ShellPage` has to be mounted again
    //    (it ignores a later `initialModule`). Unmount first, as its doc says.
    await tester.pumpWidget(const SizedBox.shrink());
    await pumpShell(
      tester,
      backend: backend,
      settle: true,
      initialModule: ShellModule.recentFiles,
    );
    expect(find.text(_kListLabel), findsWidgets, reason: '最近文件');
  });

  testWidgets(
      '★ criterion 2 (control): the wall\'s 损毁 state follows the disk — a file '
      'that is there is NOT drawn broken',
      (WidgetTester tester) async {
    // Without this half, "the wall says broken" could equally be a wall that
    // always says broken — the assertion would be green for the wrong reason.
    final FakeBackend backend = await _seed(tester, gone: false);
    await pumpShell(
      tester,
      backend: backend,
      settle: true,
      initialPeer: _peer(),
    );
    await _openWallFiles(tester);

    expect(_brokenCards(), findsNothing,
        reason: 'a present source must render its card, not the 损毁 glyph');
    // …and the colour really is the `dangerBroken` slot the other surfaces use.
    final Iterable<Icon> broken = tester
        .widgetList<Icon>(find.byType(Icon))
        .where((Icon icon) => icon.color == dangerBroken);
    expect(broken, isEmpty);
  });
}
