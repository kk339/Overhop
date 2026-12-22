/// Widget tests for the bubble's in-flight read-outs (0.2.25 → 0.2.70).
///
/// 0.2.70 replaced the one `已传 / 总量 · NN% · 剩 N 秒` line with the reference
/// card's **three-segment row** for a single non-media file
/// (`传输中 · 1.0 MB/s · 剩余 10 秒 · 50% + ●●●`), so every assertion below is
/// expressed against that row. What each one still measures:
///
/// * a steady 10 MiB/s with 100 MiB left prints `剩余 10 秒` **and** `10 MB/s`
///   **on the same line as the percentage**, percentage to its right — the whole
///   point of the feature (`剩 10 秒` / wrong unit / two rows would all be red);
/// * under 2 s of history the row shows **no** speed and **no** remaining time
///   (a 1 s window projects noise) — but the percentage is still there, so the
///   feature hides without breaking the display;
/// * a **stalled** link shows nothing either — not `剩 ∞`, not a number that
///   climbs every tick, and not a `0 B/s`;
/// * the row is present **only** while `transferring`: `pending` /
///   `awaitingConfirm` / `done` / `failed` / `canceled` must all be clean (no
///   `传输中`, no `%`), so an implementation that leaves the last text in place
///   is red — this is the same gate [_withTransferOverlay] uses for the media
///   ring;
/// * the styling contract (one row, muted middle segment, a **larger, bolder**
///   percentage) and the 320 dp layout: no overflow, the ETA **wraps rather than
///   being ellipsised**, and the file name — which lives on its own row — still
///   has room;
/// * the media overlay itself: a photo carries the ring while `transferring`
///   (one per cell), and **nothing at all** once `done`.
///
/// Time comes from a [FixedClock] the test advances, never from a real clock or
/// a `sleep`: the bubble reads its clock once per build and hands the instant to
/// the pure estimator, so 10 s of transfer is 10 pumps.
library;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:overhop_app/domain/clock.dart';
import 'package:overhop_app/domain/models.dart';
import 'package:overhop_app/domain/remaining_time.dart';
import 'package:overhop_app/ui/format.dart';
import 'package:overhop_app/ui/theme.dart';
import 'package:overhop_app/ui/widgets/file_thumbnail.dart';
import 'package:overhop_app/ui/widgets/message_bubble.dart';
import 'package:overhop_app/ui/widgets/overhop_widgets.dart';
import 'package:overhop_app/ui/widgets/type_icon.dart';

import '../support/fakes.dart';
import '../support/pump_app.dart';

const int _mib = 1024 * 1024;

/// One outgoing file message, the shape progress attaches to.
ChatMessage _message({
  MessageStatus status = MessageStatus.transferring,
  MessageKind kind = MessageKind.file,
}) =>
    ChatMessage(
      id: 'm-eta',
      conversationId: 'c-eta',
      direction: MessageDirection.outgoing,
      kind: kind,
      createdAt: fixedEpoch,
      updatedAt: fixedEpoch,
      status: status,
    );

FileAttachment _file(String name, int size, {String? mime}) => FileAttachment(
      id: 'f-eta',
      messageId: 'm-eta',
      fileName: name,
      mime: mime,
      size: size,
      sha256: '00',
      localPath: '/src/$name',
    );

MessageBubble _bubble({
  required TransferProgress progress,
  required Clock clock,
  MessageStatus status = MessageStatus.transferring,
  String fileName = 'big.iso',
  bool isMobile = false,
}) =>
    MessageBubble(
      message: _message(status: status),
      files: <FileAttachment>[_file(fileName, progress.bytesTotal)],
      progress: progress,
      clock: clock,
      isMobile: isMobile,
    );

/// Mounts/replaces [bubble] under the same [backend] so the element tree — and
/// therefore the progress bar's `State`, which holds the sample history — is
/// **reused** across pumps, exactly as it is when the controller pushes a new
/// progress value into a live bubble.
Future<void> _pump(
  WidgetTester tester,
  FakeBackend backend,
  Widget bubble,
) async {
  await tester.pumpWidget(
    // ★ Overhop（0.2.65）：气泡里的读数（百分比 / 剩余时间）现在取
    //   `theme.colorScheme.onSurfaceVariant`。不传主题就是 Material 的默认紫系
    //   主题（#49454F），量的不是我们的配色 —— 所以把**本 App 的浅色主题**
    //   显式传进来，断言才落在我们自己的令牌上。
    appWithScope(
      child: Scaffold(body: bubble),
      deps: testDeps(backend),
      theme: buildLightTheme(),
    ),
  );
  await tester.pump();
}

/// The row's **middle segment** — `1.0 MB/s · 剩余 10 秒` (or whichever half the
/// estimator can honestly give) — or `null` when it is absent.
String? _metaText(WidgetTester tester) {
  final Finder finder = find.textContaining('剩余');
  if (finder.evaluate().isEmpty) {
    return null;
  }
  expect(finder, findsOneWidget,
      reason: 'exactly one middle segment per bubble');
  return tester.widget<Text>(finder).data;
}

/// The row's **percentage** segment (`50%`), never the bytes label of a batch.
Finder _percentFinder() => find.textContaining(RegExp(r'^\d+%$'));

/// Drives [ticks] one-second progress updates at [bytesPerTick] from [from].
///
/// Returns the clock it used, so a caller can continue the same history.
Future<FixedClock> _drive(
  WidgetTester tester,
  FakeBackend backend, {
  required int from,
  required int bytesPerTick,
  required int total,
  int ticks = 10,
  MessageStatus status = MessageStatus.transferring,
  String fileName = 'big.iso',
  bool isMobile = false,
  FixedClock? clock,
}) async {
  final FixedClock time = clock ?? FixedClock(DateTime.utc(2026, 1, 7, 12));
  for (int i = 0; i <= ticks; i++) {
    await _pump(
      tester,
      backend,
      _bubble(
        progress: TransferProgress(
          fileId: 'f-eta',
          bytesDone: from + bytesPerTick * i,
          bytesTotal: total,
        ),
        clock: time,
        status: status,
        fileName: fileName,
        isMobile: isMobile,
      ),
    );
    if (i < ticks) {
      time.advance(const Duration(seconds: 1));
    }
  }
  return time;
}

void main() {
  testWidgets(
      'steady 10 MiB/s with 100 MiB left reads 10 MB/s · 剩余 10 秒, on the same '
      'line as the percentage', (WidgetTester tester) async {
    useSurfaceSize(tester, const Size(600, 800));
    final FakeBackend backend = FakeBackend();
    addTearDown(backend.dispose);

    // 10 s at 10 MiB/s, file of 200 MiB → 100 MiB left, so ~10 s.
    await _drive(
      tester,
      backend,
      from: 0,
      bytesPerTick: 10 * _mib,
      total: 200 * _mib,
    );

    // ★ 0.2.70：速度与剩余时间现在是**同一段**（`1.0 MB/s · 剩余 10 秒`），
    //   百分比是它右边独立的一段。判据没变：一屏之内同时读得到「多快 / 还要
    //   多久 / 到哪儿了」，而且它们是**一行**里的三段。
    final Finder metaFinder = find.textContaining('剩余');
    expect(metaFinder, findsOneWidget);
    final String meta = tester.widget<Text>(metaFinder).data!;
    expect(meta, startsWith('10 MB/s · '),
        reason: 'the speed is the measured window rate, fileSizeText(10 MiB)');
    expect(meta, matches(RegExp(r'剩余 (9|10|11) 秒')),
        reason: 'remaining / window rate, ±1 s for the smoothing lag');

    final Finder pctFinder = _percentFinder();
    expect(pctFinder, findsOneWidget);
    final Text pct = tester.widget<Text>(pctFinder);
    expect(pct.data, '50%');

    // Same row, and the percentage sits to the **right** of the middle segment —
    // the left→right reading order of the mock (传输中 | 速度·剩余 | 百分比).
    // Compared by **centre**: the percentage is intentionally larger type, so its
    // top edge is not the middle segment's top edge.
    expect(
      tester.getCenter(metaFinder).dy,
      closeTo(tester.getCenter(pctFinder).dy, 0.5),
      reason: 'the three segments share one line on a wide card',
    );
    expect(
      tester.getTopRight(metaFinder).dx,
      lessThanOrEqualTo(tester.getTopLeft(pctFinder).dx),
      reason: 'percentage comes after the speed/ETA segment',
    );
    // Two 传输中 on a desktop bubble by design: the in-card row's first segment,
    // and the `StatusChip` in the meta row under the card.
    expect(find.text('传输中'), findsNWidgets(2));

    // ★ Overhop（0.2.65）读数色：onSurfaceVariant（浅色主题 #5B6475）。
    // 0.2.70：百分比比左右两段**大一号且加粗**，所以这里比的不再是"同字号"，
    //   而是"读数是旁注、百分比是正文"这个层级。
    expect(
        tester.widget<Text>(metaFinder).style?.color, const Color(0xFF5B6475),
        reason: 'onSurfaceVariant(light) —— 比正文弱一档的读数色');
    final double metaSize = tester.widget<Text>(metaFinder).style!.fontSize!;
    expect(pct.style!.fontSize!, greaterThan(metaSize),
        reason: 'the percentage is one step larger than the labels beside it');
    expect(pct.style?.fontWeight, FontWeight.w700);
  });

  testWidgets(
      'under 2 s of history prints no speed and no 剩余 — no noise estimate',
      (WidgetTester tester) async {
    useSurfaceSize(tester, const Size(600, 800));
    final FakeBackend backend = FakeBackend();
    addTearDown(backend.dispose);

    final FixedClock clock = FixedClock(DateTime.utc(2026, 1, 7, 12));
    // Two samples, 1 s apart: the span is below kRemainingTimeMinSpan.
    await _pump(
      tester,
      backend,
      _bubble(
        progress: const TransferProgress(
          fileId: 'f-eta',
          bytesDone: 0,
          bytesTotal: 200 * _mib,
        ),
        clock: clock,
      ),
    );
    clock.advance(const Duration(seconds: 1));
    await _pump(
      tester,
      backend,
      _bubble(
        progress: const TransferProgress(
          fileId: 'f-eta',
          bytesDone: 10 * _mib,
          bytesTotal: 200 * _mib,
        ),
        clock: clock,
      ),
    );

    expect(find.textContaining('剩余'), findsNothing);
    // The speed comes from the same window, so it must hide with it: one second
    // of history is not a rate (a `0 MB/s` or a 100 MB/s spike would be a lie).
    expect(find.textContaining('MB/s'), findsNothing);
    // The rest of the row is still there — the feature hides, it does not break
    // the progress display (`传输中` × 2: the row's first segment + the chip).
    expect(find.text('5%'), findsOneWidget);
    expect(find.text('传输中'), findsNWidgets(2));
  });

  testWidgets(
      'a stalled transfer prints nothing (no 剩 ∞, no ever-growing '
      'number)', (WidgetTester tester) async {
    useSurfaceSize(tester, const Size(600, 800));
    final FakeBackend backend = FakeBackend();
    addTearDown(backend.dispose);

    // Five seconds, zero bytes moved.
    await _drive(
      tester,
      backend,
      from: 40 * _mib,
      bytesPerTick: 0,
      total: 200 * _mib,
      ticks: 5,
    );

    expect(find.textContaining('剩余'), findsNothing);
    expect(find.textContaining('∞'), findsNothing);
    // A stalled link has no rate either — and the middle segment is one unit, so
    // "has no speed" means it disappears rather than printing `0 B/s`.
    expect(find.textContaining('MB/s'), findsNothing);
    expect(find.textContaining('B/s'), findsNothing);
    expect(find.text('20%'), findsOneWidget);
  });

  testWidgets(
      'the line is drawn ONLY while transferring: done / failed / canceled / '
      'pending / awaitingConfirm all show nothing',
      (WidgetTester tester) async {
    useSurfaceSize(tester, const Size(600, 800));
    final FakeBackend backend = FakeBackend();
    addTearDown(backend.dispose);

    // Build a real history first, so the text exists and can only disappear
    // because of the status — not because nothing was ever measured.
    final FixedClock clock = await _drive(
      tester,
      backend,
      from: 0,
      bytesPerTick: 10 * _mib,
      total: 300 * _mib,
    );
    expect(_metaText(tester), isNotNull);

    // ★ 0.2.70 — **this is the gate for both new pieces**: `_singleFileRow` and
    // `_withTransferOverlay` are only built for `transferring`, and this loop
    // must keep covering all five other states (a fix that only guards `done`
    // would leave the row/ring parked over a failed or queued bubble).
    for (final MessageStatus status in <MessageStatus>[
      MessageStatus.done,
      MessageStatus.failed,
      MessageStatus.canceled,
      MessageStatus.pending,
      MessageStatus.awaitingConfirm,
    ]) {
      await _pump(
        tester,
        backend,
        _bubble(
          progress: const TransferProgress(
            fileId: 'f-eta',
            bytesDone: 100 * _mib,
            bytesTotal: 300 * _mib,
          ),
          clock: clock,
          status: status,
        ),
      );
      expect(
        find.textContaining('剩余'),
        findsNothing,
        reason: '${status.name} must not carry an ETA',
      );
      expect(
        find.textContaining('MB/s'),
        findsNothing,
        reason: '${status.name} must not carry a speed',
      );
      expect(
        find.textContaining('%'),
        findsNothing,
        reason: '${status.name} must not carry a percentage',
      );
      expect(
        find.text('传输中'),
        findsNothing,
        reason: '${status.name} must not draw the in-flight row at all',
      );
    }

    // …and it comes back when the same bubble is transferring again — but only
    // after it has a window: the five non-transferring pumps disposed the
    // progress bar's State, so its sample history went with it (nothing polls a
    // finished bubble). Three more seconds of transfer rebuild a measurement,
    // which is exactly what a resumed transfer looks like on a real device.
    await _drive(
      tester,
      backend,
      from: 100 * _mib,
      bytesPerTick: 10 * _mib,
      total: 300 * _mib,
      ticks: 3,
      clock: clock,
    );
    expect(_metaText(tester), isNotNull);
  });

  testWidgets(
      '320 dp: the progress row wraps instead of overflowing, the ETA is never '
      'ellipsised, and the file name keeps its own row',
      (WidgetTester tester) async {
    // 320 logical px is the narrowest phone this app targets.
    useSurfaceSize(tester, const Size(320, 780));
    final FakeBackend backend = FakeBackend();
    addTearDown(backend.dispose);

    // A long, realistic ISO name plus an ETA long enough to be the worst case
    // (`剩余 16 分 30 秒`): 1 MiB/s on a 1000 MiB file, 10 MiB in.
    await _drive(
      tester,
      backend,
      from: 0,
      bytesPerTick: 1 * _mib,
      total: 1000 * _mib,
      isMobile: true,
      fileName: 'ubuntu-24.04.1-desktop-amd64.iso',
    );

    // No RenderFlex / RenderBox overflow anywhere (Flutter reports one as an
    // exception, which `takeException` turns into a failure).
    expect(tester.takeException(), isNull);

    final Finder metaFinder = find.textContaining('剩余');
    expect(metaFinder, findsOneWidget,
        reason: 'the middle segment survives the narrowest pane');
    final String meta = tester.widget<Text>(metaFinder).data!;
    expect(meta, startsWith('1.0 MB/s · '));
    expect(meta, contains('剩余 16 分'),
        reason: 'the worst case is a minutes ETA');

    final Finder pctFinder = _percentFinder();
    expect(pctFinder, findsOneWidget);
    // The row's leading segment. `传输中` appears twice on a desktop bubble (row +
    // status chip), so the segment assertions below address the first one.
    final Finder leadFinder = find.text('传输中').first;

    // The width the row is actually offered: the progress bar's own box, which
    // is the bubble's content box (cap − 2 × (14 dp padding + the 1 px hairline)).
    // Measuring the `MessageBubble` itself would report the whole pane — `Align`
    // fills it — so the bar is the honest probe.
    final double contentWidth =
        tester.getSize(find.byType(OverhopTransferProgressBar)).width;
    final double cap = 320 * kBubbleMaxWidthFactor < kBubbleMaxWidthPx
        ? 320 * kBubbleMaxWidthFactor
        : kBubbleMaxWidthPx;
    // v3.1: 14 + 1 on each side = 30, not the old 24.
    expect(contentWidth, closeTo(cap - 30, 1.0),
        reason: 'the row is capped at 78% of the 320 dp pane, minus the bubble '
            'inset (14 dp padding + 1 px hairline, both sides)');

    // ★ 0.2.70 — **the property this test now owns**: on a 320 dp pane the
    // three-segment row does not fit one line, and the answer is to **wrap**, not
    // to shrink the ETA to `剩余 16 …`. `didExceedMaxLines` is the precise probe:
    // an `ellipsis`/`maxLines: 1` middle segment reports `true` here even though
    // `Text.data` still holds the full string.
    expect(
      tester.renderObject<RenderParagraph>(metaFinder).didExceedMaxLines,
      isFalse,
      reason: 'the ETA wraps; it is never cut to fit the row',
    );

    // Every segment stays inside the bubble's content box.
    for (final Finder segment in <Finder>[
      metaFinder,
      pctFinder,
      leadFinder,
    ]) {
      expect(tester.getSize(segment).width, greaterThan(0));
      expect(
        tester.getSize(segment).width,
        lessThanOrEqualTo(contentWidth + 0.5),
        reason: 'segment "$segment" must fit the content box',
      );
    }

    // The file name survives: it is a row of its own, so a wide progress line
    // can never squeeze it — that is the property under test, not a coincidence.
    final Size nameSize =
        tester.getSize(find.text('ubuntu-24.04.1-desktop-amd64.iso'));
    expect(nameSize.width, greaterThan(60),
        reason: 'the progress line cannot shrink the name row: they are '
            'siblings in a Column, each widthed by the bubble');
    expect(nameSize.height, greaterThan(0));

    // Geometric evidence for the report: when the segments share a run, the
    // percentage is to the right of the middle one; when they wrap, it is on a
    // lower run. Either is legal — a same-run-with-ETA-on-the-left is not.
    final double dyDelta =
        (tester.getTopLeft(metaFinder).dy - tester.getTopLeft(pctFinder).dy)
            .abs();
    final bool sameLine = dyDelta < 1;
    if (sameLine) {
      expect(tester.getTopRight(metaFinder).dx,
          lessThanOrEqualTo(tester.getTopLeft(pctFinder).dx));
    }

    // Report the numbers the review asked for.
    // ignore: avoid_print
    print('320dp layout: content=${contentWidth.toStringAsFixed(1)} '
        'meta=${tester.getSize(metaFinder).width.toStringAsFixed(1)} ("$meta") '
        'sameLine=$sameLine dy=${dyDelta.toStringAsFixed(1)} '
        'nameRow=${nameSize.width.toStringAsFixed(1)}x'
        '${nameSize.height.toStringAsFixed(1)}');
  });

  testWidgets('the estimator the bubble feeds really is the 3 s window one',
      (WidgetTester tester) async {
    // Guards the wiring itself: with the default estimator constants the widget
    // must agree with the pure function on the same history. A bubble that
    // invented its own averaging (whole-run, or a fixed 1 s tick) disagrees.
    useSurfaceSize(tester, const Size(600, 800));
    final FakeBackend backend = FakeBackend();
    addTearDown(backend.dispose);

    const int bytesPerTick = 10 * _mib;
    const int total = 200 * _mib;
    final FixedClock time = await _drive(
      tester,
      backend,
      from: 0,
      bytesPerTick: bytesPerTick,
      total: total,
    );

    final DateTime start = DateTime.utc(2026, 1, 7, 12);
    final Duration? expected = estimateRemainingTime(
      <ProgressSample>[
        for (int i = 0; i <= 10; i++)
          ProgressSample(
            bytesDone: bytesPerTick * i,
            at: start.add(Duration(seconds: i)),
          ),
      ],
      bytesTotal: total,
    );
    expect(expected, isNotNull);
    // 0.2.70 words the same estimate `剩余 …` (it shares the row with the speed).
    expect(
      _metaText(tester),
      endsWith(remainingTimeText(expected!).replaceFirst('剩 ', '剩余 ')),
    );
    expect(kRemainingTimeWindow, const Duration(seconds: 3));
    expect(time.nowUtc(), start.add(const Duration(seconds: 10)));
  });

  testWidgets(
      'a photo thumbnail carries the ring ONLY while transferring — one per '
      'grid cell, nothing once done', (WidgetTester tester) async {
    useSurfaceSize(tester, const Size(600, 800));
    final FakeBackend backend = FakeBackend();
    addTearDown(backend.dispose);
    final FixedClock clock = FixedClock(DateTime.utc(2026, 1, 7, 12));

    FileAttachment photo(int i, [String extension = 'jpg']) => FileAttachment(
          id: 'f-photo-$i',
          messageId: 'm-photo',
          fileName: 'photo$i.$extension',
          mime: extension == 'mp4' ? 'video/mp4' : 'image/jpeg',
          size: 1000,
          sha256: '00',
          localPath: '/src/photo$i.$extension',
        );

    MessageBubble media({
      required MessageStatus status,
      required int count,
      required TransferProgress progress,
      String extension = 'jpg',
    }) =>
        MessageBubble(
          message: ChatMessage(
            id: 'm-photo',
            conversationId: 'c-photo',
            direction: MessageDirection.outgoing,
            // `MessageKind` only knows `file` / `text` (0.2.70): whether an
            // attachment is media is decided by its own name/mime
            // (`classifyFile`), which is exactly what the bubble does.
            kind: MessageKind.file,
            createdAt: fixedEpoch,
            updatedAt: fixedEpoch,
            status: status,
          ),
          files: <FileAttachment>[
            for (int i = 0; i < count; i++) photo(i, extension),
          ],
          progress: progress,
          clock: clock,
        );

    // 1. In flight, one hero photo → the badge (disc + ring + number), with the
    //    ring's own percentage (the card's progress strip prints the aggregate
    //    label, so a bare `50%` can only come from the overlay).
    await _pump(
      tester,
      backend,
      media(
        status: MessageStatus.transferring,
        count: 1,
        progress: const TransferProgress(
          fileId: 'f-photo-0',
          bytesDone: 500,
          bytesTotal: 1000,
        ),
      ),
    );
    expect(find.byKey(kMediaTransferOverlayKey), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(kMediaTransferOverlayKey),
        matching: find.text('50%'),
      ),
      findsOneWidget,
      reason: 'the ring is driven by done/total, and says so',
    );

    // 1b. **The shape of the reshape (0.2.73).** The badge is a 44 dp disc, so
    //     the key measures 44 — the 0.2.70 full-bleed scrim would measure the
    //     thumbnail here (240 × 240), which is exactly the "整块缩略图压暗" the
    //     review rejected. (Sizes carry the harness' own 0.98 scale, hence the
    //     tolerance; the *ratio* is what matters.)
    expect(
      tester.getSize(find.byKey(kMediaTransferOverlayKey)).width,
      closeTo(44, 1),
      reason: 'a disc centred on the photo, not a layer over it',
    );
    final Container disc = tester.widget<Container>(
      find.descendant(
        of: find.byKey(kMediaTransferOverlayKey),
        matching: find.byType(Container),
      ),
    );
    final BoxDecoration discDecoration = disc.decoration! as BoxDecoration;
    expect(discDecoration.color, kMediaRingBadgeFill);
    expect(discDecoration.shape, BoxShape.circle);
    expect(kMediaRingBadgeFill, const Color(0x7A000000));
    // …and it is **centred on the picture**, which is the other half of "正中":
    // a badge that drifts to a corner would still be 44 dp and still be wrong.
    final Rect thumb = tester.getRect(find.byType(FileThumbnail));
    final Rect badgeRect = tester.getRect(find.byKey(kMediaTransferOverlayKey));
    expect(badgeRect.center.dx, closeTo(thumb.center.dx, 0.5));
    expect(badgeRect.center.dy, closeTo(thumb.center.dy, 0.5));
    // The old dimmer is **gone**, not merely faint: nothing in this bubble paints
    // black at 38 % over anything.
    expect(
      tester.widgetList<ColoredBox>(find.byType(ColoredBox)).where(
          (ColoredBox box) =>
              box.color == Colors.black.withValues(alpha: 0.38)),
      isEmpty,
      reason: 'the full-bleed scrim must not come back',
    );

    // 2. Several photos → **every** cell carries its own overlay (the grid must
    //    not fall back to "the first picture shows progress").
    await _pump(
      tester,
      backend,
      media(
        status: MessageStatus.transferring,
        count: 3,
        progress: const TransferProgress(
          fileId: 'f-photo-0',
          bytesDone: 500,
          bytesTotal: 1000,
        ),
      ),
    );
    expect(find.byKey(kMediaTransferOverlayKey), findsNWidgets(3));
    // …and a grid cell's badge is the **scaled** one (32), not the hero's 44: a
    // 96 dp cell would otherwise be half covered by a medallion.
    for (int i = 0; i < 3; i++) {
      expect(
        tester.getSize(find.byKey(kMediaTransferOverlayKey).at(i)).width,
        closeTo(32, 1),
        reason: 'the grid asks for the smaller disc',
      );
    }

    // 3. A video goes through the same thumbnail path, so it gets the same ring —
    //    **and loses its ▶ while it is arriving**. This is the real-device report
    //    this assertion exists for: the ▶ sat under the ring, dimmed by the scrim,
    //    and read as a malformed ring (*"大白圆三角也被压暗下去了"*). A video that
    //    is still transferring cannot be played, so the promise is withdrawn.
    await _pump(
      tester,
      backend,
      media(
        status: MessageStatus.transferring,
        count: 1,
        extension: 'mp4',
        progress: const TransferProgress(
          fileId: 'f-photo-0',
          bytesDone: 500,
          bytesTotal: 1000,
        ),
      ),
    );
    expect(find.byKey(kMediaTransferOverlayKey), findsOneWidget);
    expect(
      find.byIcon(Icons.play_circle_fill),
      findsNothing,
      reason: 'the ▶ must not sit under the ring while the video is in flight',
    );

    // 4. …and it comes back the moment the message is `done`, together with the
    //    thumbnail itself, because the overlay is gone.
    await _pump(
      tester,
      backend,
      media(
        status: MessageStatus.done,
        count: 1,
        extension: 'mp4',
        progress: const TransferProgress(
          fileId: 'f-photo-0',
          bytesDone: 1000,
          bytesTotal: 1000,
        ),
      ),
    );
    expect(find.byKey(kMediaTransferOverlayKey), findsNothing);
    expect(find.byIcon(Icons.play_circle_fill), findsOneWidget);

    // 5. `done` on a photo → **nothing at all**: the overlay is not in the tree
    //    (not an invisible/faded one), which is what "缩略图再出现" means.
    await _pump(
      tester,
      backend,
      media(
        status: MessageStatus.done,
        count: 1,
        progress: const TransferProgress(
          fileId: 'f-photo-0',
          bytesDone: 1000,
          bytesTotal: 1000,
        ),
      ),
    );
    expect(find.byKey(kMediaTransferOverlayKey), findsNothing);
    expect(find.textContaining('%'), findsNothing,
        reason: 'no 100% ring parked over a delivered photo');
  });

  testWidgets(
      'the SAME ring, second placement: a plain file row rings its type icon '
      'only while transferring with a known total',
      (WidgetTester tester) async {
    useSurfaceSize(tester, const Size(600, 800));
    final FakeBackend backend = FakeBackend();
    addTearDown(backend.dispose);

    const TransferProgress half = TransferProgress(
      fileId: 'f-eta',
      bytesDone: 500,
      bytesTotal: 1000,
    );

    // 1. In flight → the halo is on the leading slot, and it is **the ring, not
    //    the media badge**: a PDF row has no thumbnail to centre a disc on.
    await _pump(
      tester,
      backend,
      _bubble(progress: half, clock: FixedClock(DateTime.utc(2026, 1, 7, 12))),
    );
    expect(find.byKey(kFileTransferRingKey), findsOneWidget);
    expect(find.byKey(kMediaTransferOverlayKey), findsNothing);

    // 2. It is centred on the **type icon** and sized "icon + 6" (20 → 26): the
    //    ring must read as a halo on the glyph, not as a circle sliding off it.
    final Rect icon = tester.getRect(find.byType(TypeIcon));
    final Rect ring = tester.getRect(find.byKey(kFileTransferRingKey));
    expect(ring.center.dx, closeTo(icon.center.dx, 0.5));
    expect(ring.center.dy, closeTo(icon.center.dy, 0.5));
    expect(ring.width, closeTo(icon.width + 6, 0.5));

    // 3. `done` → **not in the tree** (not a 100 % halo left behind).
    await _pump(
      tester,
      backend,
      _bubble(
        progress: const TransferProgress(
          fileId: 'f-eta',
          bytesDone: 1000,
          bytesTotal: 1000,
        ),
        clock: FixedClock(DateTime.utc(2026, 1, 7, 12)),
        status: MessageStatus.done,
      ),
    );
    expect(find.byKey(kFileTransferRingKey), findsNothing);

    // 4. …and so are `pending` / `failed`: "not started" and "gave up" are not
    //    progress, and a ring frozen at 50 % would claim otherwise.
    for (final MessageStatus status in <MessageStatus>[
      MessageStatus.pending,
      MessageStatus.failed,
    ]) {
      await _pump(
        tester,
        backend,
        _bubble(
          progress: half,
          clock: FixedClock(DateTime.utc(2026, 1, 7, 12)),
          status: status,
        ),
      );
      expect(find.byKey(kFileTransferRingKey), findsNothing,
          reason: '$status must not draw a ring');
    }

    // 5. No total → no fraction → no ring, even while `transferring` (the same
    //    guard the media badge uses; an unknown total is not a reason to guess).
    await _pump(
      tester,
      backend,
      _bubble(
        progress: const TransferProgress(
          fileId: 'f-eta',
          bytesDone: 500,
          bytesTotal: 0,
        ),
        clock: FixedClock(DateTime.utc(2026, 1, 7, 12)),
      ),
    );
    expect(find.byKey(kFileTransferRingKey), findsNothing);
  });
}
