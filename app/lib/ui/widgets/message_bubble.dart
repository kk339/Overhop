/// A message bubble: `out` right / `in` left, one row per file, an inline image
/// thumbnail, inline progress and the resend / cancel actions (spec §2).
///
/// The bubble is a **pure view**: it takes a [ChatMessage], its
/// [FileAttachment]s and an optional [TransferProgress], and reports intent
/// through [onResend] / [onCancel] / [onOpenFile]. It subscribes to nothing and
/// owns no state, so a page or a widget test can drive any of the seven states
/// by constructing the models directly (spec §8.8: assert behaviour, not
/// implementation).
///
/// **Skin (PRD §2.4):** `out` is the brand container, `in` the surface container;
/// both are radius [kRadiusCard] with a 4px "tail" corner on the sender's side,
/// capped at [kBubbleMaxWidthFactor] of the pane. Image attachments render a
/// [FileThumbnail] (one image up to 240×240 **keeping its own ratio**, or a
/// 3-column 96px square grid for several — PRD §5) **with the file name in a
/// one-line caption underneath**, so an image attachment never hides which file
/// it is (A2-3 / E3 / E11); any non-image attachment keeps the [FileTile] row.
///
/// Which action is offered is derived from the frozen [MessageStatus] set:
/// `pending` / `awaitingConfirm` / `transferring` may be canceled — and since
/// 0.2.22 every one of those really cancels (the controller used to refuse the
/// two in-flight ones, which made the button dead in exactly the case the user
/// reaches for it); `failed` / `canceled` offers resend, **disabled while the
/// source file is provably gone** ([sourceUnavailable], A2-18). Date separators
/// are **not** drawn here; the conversation thread owns the timeline (A2-6).
///
/// **「文件没了」 and 「这是我们自己删的」 are two different facts (0.2.49).**
/// [sourceUnavailable] is only the disk: *at least one of this message's
/// attachments is not at its `localPath`*. Whether that is **bad news** is the
/// second question, and the answer is **who removed it** — never the message's
/// status:
///
/// | who removed it | [sourceCleanedByUs] | what the bubble draws |
/// |---|---|---|
/// | we did — the Android post-send cache cleanup | `true` | **nothing**: a plain, completed bubble |
/// | the user / another program (desktop, a moved file, a photo deleted from 下载) | `false` | 源文件不可用 + red link-off, and — on `failed` / `canceled` only — a greyed 重新发送 |
///
/// A `done` row never gets the button: `canResend` refuses anything that is not
/// `failed` / `canceled`, so on a delivered message it could only ever be pressed
/// zero times. The loss it would have described is already on screen twice (the red
/// mark and 「源文件不可用」).
///
/// The first row is the defect this split fixes. On Android a picked or shared
/// file is a **cache copy** that is deleted as soon as the send succeeds
/// (`PlatformPorts.discardPickedCopy` → `ConversationController._discardPickedCopies`),
/// so *every* successfully sent file leaves its attachment pointing at a path
/// that is gone. Judged with the bare disk fact — which is what 0.2.48 did — a
/// mere **cleanup** painted a red broken-link icon next to 「已完成」 and a
/// greyed-out 重新发送 under it, on every file the user had ever sent:
/// *"发送成功后，已完成旁边却会显示离线的那个红色图标，下面还有重新发送。"*
///
/// **Status is deliberately not the switch.** 0.2.49's first attempt keyed this
/// on `outgoing && done`, which silences the *real* loss too: delete your own
/// source file on the desktop after sending it and the bubble says nothing. The
/// honest reason "a `done` file is gone" is routine is that *we* are the ones who
/// deleted it — so that is what the caller reports
/// (`ConversationController.discardedByUs`), and the status plays no part.
/// [SourceAvailability] keeps answering the disk question for the surfaces that
/// genuinely need it (文件 tab / 最近文件 / 设备资料墙: *"this file cannot be opened
/// now"* is the right thing to say there, whatever removed it); the **warning**
/// is drawn here.
///
/// **Text is selectable (0.2.28).** A text message's body is a real selectable
/// paragraph (`SelectionArea` over the plain [Text], see [_textBody]) — mouse
/// drag + `Ctrl+C` on the desktop, long press + handles + the copy toolbar on a
/// phone — and the right-click 「复制文字」 of 0.2.27 stays as the one-gesture
/// "copy the whole message". A file bubble is untouched by all of this.
///
/// Layering (M4 §8.1): `ui/**` imports only `package:flutter/**` and this
/// package's `domain/**`; never `lanlink_core` / `lanlink_store` / `dart:io`.
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../domain/clock.dart';
import '../../domain/models.dart';
import '../../domain/platform_ports.dart';
import '../../domain/remaining_time.dart';
import '../../domain/selectors.dart';
import '../format.dart';
import '../notices.dart';
import '../scope.dart';
import '../theme.dart';
import 'drag_out_region.dart';
import 'overhop_widgets.dart';
import 'file_thumbnail.dart';
import 'file_tile.dart';
import 'missing_files_note.dart';
import 'status_chip.dart';

/// The **minimum width** of a folder card on the desktop (0.2.39).
///
/// The card shrinks to its content, and its content is two short lines
/// (`放这看` + `110 KB · 1 个文件`) — so a real desktop report was a card **229.6 dp
/// wide in a ~700 dp message column**: 21 % of the row, sitting next to file rows
/// that fill it, reading like a stray line rather than a card. The phone does not
/// have the problem (its card is stretched to the bubble cap — 449.3 of 576), which
/// is exactly why the user said *"电脑显示的看着有点短，手机上感觉合适的"*.
///
/// A **floor**, not a fixed width: a long folder name still grows the card, up to
/// the bubble's own cap (the `ConstrainedBox` in [build] still clamps it), and the
/// value is additionally clamped to the room actually available, so a narrow
/// desktop pane cannot be overrun by it.
const double kFolderCardMinWidth = 320;

/// How far (in logical pixels) the pointer must move after pressing an
/// attachment before the move counts as a **drag out** of the app (0.2.45).
///
/// Measured from the press point, not from the moment Flutter's pan recogniser
/// accepts the gesture: with a mouse the recogniser accepts after ~1 px (the
/// precise-pointer slop), so a threshold taken from *there* would fire on the
/// first jitter of a click. From the press point the number means what it says,
/// and it keeps the three gestures on one attachment row distinct — a tap opens
/// the file, a right click / long press opens its menu, and only a real move
/// starts a drag.
///
/// 12 dp is roughly half the 18 dp touch slop Flutter uses for scrolling, i.e. a
/// deliberate move with a mouse and clearly more than a click's tremor.
const double kDragOutSlop = 12;

/// Identifies the **in-flight ring badge** drawn over a photo / video thumbnail
/// (0.2.70, reshaped in 0.2.73).
///
/// Public because it is a **contract with the tests**, in the same way
/// [kFileChecklistLine] is: a test must be able to say "the ring is on the
/// thumbnail" / "it is gone" without reaching into a private painter class or,
/// worse, guessing at "a black `Container`". One per media cell: a single hero
/// thumbnail has one, each cell of the grid has its own.
///
/// 0.2.73 — the key now sits on the **44 × 44 (grid: 32 × 32) badge itself**,
/// not on a full-bleed dimming layer: the overlay used to wash the whole picture
/// dark, and it no longer does (see `_withTransferOverlay` in this file).
/// So `tester.getSize(find.byKey(kMediaTransferOverlayKey))` is a *measurement of
/// the invariant* "the dimming covers the badge only, not the photo" — a
/// regression that brings the full-bleed scrim back reports the thumbnail's size
/// here and turns that assertion red.
const Key kMediaTransferOverlayKey =
    ValueKey<String>('bubble-media-ring-badge');

/// Identifies the **in-flight ring around a plain file row's type icon**
/// (0.2.73) — the second placement of the *same* ring.
///
/// Separate from [kMediaTransferOverlayKey] because the two are different
/// objects in different places (a badge over a picture vs. a halo on an icon)
/// and a test has to be able to say which one it is looking at: with one shared
/// key, a bubble holding both a photo and a PDF could not tell them apart.
const Key kFileTransferRingKey = ValueKey<String>('bubble-file-ring');

/// The fill of the media ring badge: `Color(0x7A000000)`, i.e. black at 47.8 %.
///
/// **A disc, not a scrim.** 0.38 alpha over the *whole* thumbnail (what 0.2.70
/// did) drowned the picture the user was waiting for; the same darkness confined
/// to a 44 dp circle behind the ring is enough to make white type and a white arc
/// read on a white screenshot while the photo around it keeps its brightness.
const Color kMediaRingBadgeFill = Color(0x7A000000);

/// How many lines of a **multi-file card's** 逐行清单 are drawn before the rest
/// is folded into 「还有 N 个」.
///
/// **Five, from the card's own height budget.** A line is [kFileChecklistLine]
/// (32) + [kFileChecklistGap] (2), so five of them are 168 dp; with the badge row
/// above (~28) and the 「已存至 …」 footer (~40) that is a ~230 dp card — still
/// shorter than a phone's 1/3 viewport, so the newest message never pushes the
/// composer off screen. Six rows at 32 dp would be 204 dp of list and would beat
/// the folder card this replaces, which is the point at which "a summary" stops
/// summarising. The rest is **counted, not hidden silently**: 「还有 N 个」 is a
/// line of its own, so the user can see the card is truncated and open the
/// directory for the whole list.
const int kFileChecklistRows = 5;

/// Height of one 逐行清单 line.
///
/// **32, not the reference card's 24.** 24 read well in the mock, but it is half
/// of this project's 48 dp rule (`kMinTapTarget`) and the line is *tappable*
/// (opens the file). 32 is the usual floor for a dense list: the row and its hit
/// box stay the same object — no invisible hot zone stretched over a 24 dp line —
/// while five of them still fit a card that does not push the composer off screen.
const double kFileChecklistLine = 32;

/// Vertical gap between two 逐行清单 lines.
const double kFileChecklistGap = 2;

/// Renders one conversation message as a bubble.
class MessageBubble extends StatelessWidget {
  /// Creates a message bubble.
  ///
  /// [files] are the message's attachments (empty for a text message).
  /// [progress] is shown inline while the status is `transferring`.
  /// [sourceUnavailable] says that at least one of this message's attachments is
  /// **not at its `localPath`** (A2-18) — a fact about the disk, nothing more.
  /// [sourceCleanedByUs] says **we** are the ones who deleted it, which is what
  /// turns that fact into no news at all; see [_sourceWarning].
  /// [isMobile] makes an image/video thumbnail **tap-to-open** (M5 §D) — the
  /// desktop bubble keeps non-tappable thumbnails unchanged.
  const MessageBubble({
    super.key,
    required this.message,
    this.files = const <FileAttachment>[],
    this.progress,
    this.progressOrdinal,
    this.onResend,
    this.onCancel,
    this.onOpenFile,
    this.sourceUnavailable = false,
    this.sourceCleanedByUs = false,
    this.isMobile = false,
    this.clock = const SystemClock(),
    this.incomingAvatar,
    this.isLastInThread = true,
    this.onShowAttachmentMenu,
    this.onCopyText,
    this.failureNote,
    this.publishNote,
    this.selectableText = true,
    this.folder,
    this.onOpenFolder,
    this.onDragOut,
    this.onShowFolderMenu,
    this.statusLabelOverride,
    this.progressDetailOverride,
    this.progressBytesPerSecond,
    this.progressIndeterminate = false,
  });

  /// Optional status label overriding the default `statusText(message.status)`
  /// copy (e.g. `正在接收` / `正在校验…` / `正在保存…` for live inbound bubbles).
  final String? statusLabelOverride;

  /// Optional extra detail shown on the live progress strip (e.g.
  /// `第 2/8 个 · video.mp4` or `文件夹「素材」· 第 2/8 个`).
  final String? progressDetailOverride;

  /// Optional live throughput in bytes per second supplied directly by the
  /// receive stream (bypasses the polling estimator).
  final double? progressBytesPerSecond;

  /// Whether to draw a bounded indeterminate progress bar when `bytesTotal <= 0`.
  final bool progressIndeterminate;

  /// What a **folder message** prints on its card, or `null` for an ordinary
  /// message (0.2.38 / `docs/22` §5.1).
  ///
  /// The summary arrives ready-made from the caller: the bubble must **not**
  /// walk `files` itself, or the card's `12/20` and the directory page's row
  /// count would slowly disagree (`selectors.dart::summarizeFolder` is the one
  /// place that counts).
  final FolderSummary? folder;

  /// Opens the folder's directory page. Wired only when [folder] is set.
  ///
  /// The whole card is the tap target: a folder is **one** object, and a second
  /// clickable region inside it (one per file) would fight the "open the folder"
  /// gesture the reference app uses.
  final VoidCallback? onOpenFolder;

  /// Reports that the user **dragged attachments out** of the app (0.2.45).
  ///
  /// One callback for both shapes the timeline has, because they are the same
  /// intent:
  ///  * a file row or a thumbnail reports **just that one file** —
  ///    `onDragOut([file])`;
  ///  * a **folder message** (which draws one card, not N rows) reports the whole
  ///    message's attachments — `onDragOut(files)` — because dragging a folder out
  ///    means "take the folder's files", and the card is the only thing there is to
  ///    grab.
  ///
  /// `null` ⇒ **no gesture at all** (`null` is what a phone, Web or any
  /// non-Windows host passes: `PlatformPorts.supportsDragOut` is false there). The
  /// bubble deliberately decides nothing beyond "the user grabbed this": whether
  /// the files still exist, whether the drag may start, what the OS reported and
  /// what happens to the row afterwards all belong to the caller — the same
  /// division [onResend] / [onCancel] / [onOpenFile] already follow.
  ///
  /// The gesture is a **pan**: pointer down, then movement past [kDragOutSlop]
  /// (measured from the press, so a click, a long press and a right click are
  /// untouched). That is the same threshold-or-move rule Explorer itself uses, and
  /// it is why a row can still be tapped to open and right-clicked for its menu.
  final void Function(List<FileAttachment> files)? onDragOut;

  /// Opens the **folder card's** context menu at a global position, or `null`
  /// for no menu at all (0.2.46).
  ///
  /// A folder message draws one card, so it never goes through
  /// [onShowAttachmentMenu] (which is per attachment): before 0.2.46 a
  /// right-click on that card did nothing at all, and 「转发到…」 — the one thing
  /// the user actually wants from it — had no way in. The same
  /// secondary-tap / long-press pair as the attachment rows, for the same
  /// reason (a desktop has a right button, a phone has a finger).
  ///
  /// The bubble still decides **nothing** about the menu: the entries (转发到… /
  /// 删除) are the caller's — see `attachment_menu.dart::showFolderMessageMenu`.
  final void Function(Offset position)? onShowFolderMenu;

  /// Whether this bubble wraps its own text body in a [SelectionArea]
  /// (`true` by default — 0.2.28).
  ///
  /// **0.2.30 passes `false` from the timeline.** The selection layer has to be
  /// **one** region for the whole list, mounted **above** the `ListView`
  /// (`ConversationThread._timeline`), not one per row: a `SelectableRegion`
  /// only competes for a drag that was hit-tested **inside its own box**, and
  /// with a region per bubble that box is one paragraph. So any press that
  /// landed on the card's padding, in the gap between two line boxes, or in the
  /// empty half of a short last line was a drag on **nothing**, and a drag that
  /// ran past the bubble it started in could select that one bubble only — the
  /// two cases `desktop_mouse_selection_test.dart` case C fails on 0.2.29 and
  /// passes now. One region above the scrollable is also what Flutter documents
  /// for text inside a list.
  ///
  /// Nesting **two** regions would be the worst of both: the inner one owns the
  /// gesture (recognizers are added deepest-first) and the outer one never sees
  /// it. So this is a switch, not an addition — exactly one region exists in a
  /// mounted thread.
  ///
  /// Keeping the default `true` means a bubble used on its own (every widget
  /// test that mounts one, and any future single-message surface) is still
  /// selectable without wiring anything.
  final bool selectableText;

  /// Opens the attachment's context menu at a global position.
  ///
  /// The bubble does not know what the menu contains on purpose: the entries are
  /// the caller's (and the platform's) business — see
  /// `ui/widgets/attachment_menu.dart`. Invoked by a **secondary tap** on the
  /// desktop and a **long press** on a phone (docs/19 §9.6).
  final void Function(FileAttachment file, Offset position)?
      onShowAttachmentMenu;

  /// Copies the **whole** body of a text message, or `null` to draw no
  /// 「复制」button at all (0.2.31).
  ///
  /// **0.2.31 — the button replaces the bubble's right-click menu, and that is
  /// the whole point.** 0.2.27 answered *"我发文字出去电脑端貌似没办法复制文本"*
  /// with a `复制文字` entry on the bubble's secondary tap; 0.2.28/0.2.30 added
  /// real text selection on top. The two then fought for the same button: the
  /// bubble's own `onSecondaryTapDown` had to sit **inside** the selection layer
  /// to win the arena, which meant the layer's recognizer **never saw a right
  /// click** — so the user could drag a selection and then had no way to copy
  /// *that range*, only the whole message again. His report (*"我怀疑电脑上选中
  /// 文字后，右键优先级是整个文字气泡右键的复制文字"*) names the cause exactly.
  ///
  /// So the bubble no longer takes the secondary tap on a text body at all: the
  /// right click belongs to the selection layer, which owns the `复制 / 全选`
  /// menu for the range. "Copy the whole message, verbatim" — still the fastest
  /// way to get one line out — moves to a **button under the bubble**
  /// ([_copyButton]), where it competes with nothing.
  ///
  /// The bubble still decides **nothing** about the clipboard: like
  /// [onShowAttachmentMenu] it only reports "the user asked to copy this one",
  /// and the caller owns the write and the confirmation. `null` ⇒ no button
  /// (which is why a bare bubble — every widget test, any future single-message
  /// surface — is byte-identical to 0.2.30).
  final VoidCallback? onCopyText;

  /// Whether this is the **last** message of the thread (default `true`).
  ///
  /// Retained for thread-level layout callers; delivered (`done`) messages no
  /// longer draw the lower `● 已完成` [StatusChip] footer at any position
  /// (success is quiet by default, while file/batch cards keep their in-card
  /// green check badge).
  final bool isLastInThread;

  /// A round avatar drawn **outside** an incoming bubble, aligned with its top
  /// (docs/19 §8-⑥, desktop only).
  ///
  /// The caller owns it because the bubble does not know which peer a message
  /// belongs to — `conversation_thread` already resolves the peer for its header
  /// and passes the same avatar here. `null` reserves the same width with a
  /// blank space, so every incoming bubble still lines up.
  final Widget? incomingAvatar;

  /// The message to render.
  final ChatMessage message;

  /// The message's file attachments.
  final List<FileAttachment> files;

  /// Recent delivery progress, or `null`.
  ///
  /// **For a message with N attachments this is the batch, not the first file**
  /// (0.2.49) — the caller sums them up with
  /// `selectors.dart::MessageTransferProgress.of` and passes that aggregate's
  /// `bar`. The bubble never counts `files` itself: it holds no per-file lookup,
  /// and the message-level arithmetic (which file is home, which is in flight)
  /// belongs in the pure selector where it can be tested without a repository.
  final TransferProgress? progress;

  /// 「第 k/N 个」 — which attachment of the batch is being uploaded now, or
  /// `null` (0.2.49).
  ///
  /// Drawn on the progress line, beside the bytes and the percentage. It exists
  /// because a percentage alone cannot answer "is this still moving?": a batch of
  /// videos sits at 97 % for minutes while the last one trickles in, and a number
  /// that sits still is indistinguishable from a stalled link — the exact shape
  /// of the report this release fixes (`第 2/5 个` moves when the batch moves on;
  /// `97 %` does not).
  ///
  /// The **caller** supplies it (`MessageTransferProgress.ordinal`) so that one
  /// function owns the counting: `null` for a one-attachment message and for a
  /// batch with nothing in flight, which is why a lone file bubble and a finished
  /// batch both draw nothing extra.
  final String? progressOrdinal;

  /// Invoked to resend a failed message, or `null` to hide the action.
  final VoidCallback? onResend;

  /// Invoked to cancel an in-flight message, or `null` to hide the action.
  final VoidCallback? onCancel;

  /// A one-line reason drawn under a failed bubble's actions, or `null`
  /// (0.2.22).
  ///
  /// The bubble is a pure view and does not know why a send died, so the copy
  /// comes from the caller — which is also what keeps a raw
  /// `SocketException: …` (a diagnostic, not an answer) out of the UI: the
  /// thread passes a sentence only for causes it can name, e.g. 连接中断.
  final String? failureNote;

  /// A one-line note on a bubble that **succeeded**, or `null` (0.2.23).
  ///
  /// The case it exists for: a file was received (`done`) but could not be
  /// exported to the user-visible store, so it is still inside the app. That is
  /// not a failure — the bytes are on disk and openable through 分享 — which is
  /// why it is drawn in the **neutral** text colour instead of the error colour
  /// [failureNote] uses, and why it never replaces the status chip.
  final String? publishNote;

  /// Invoked with the tapped attachment, or `null` for non-interactive rows.
  final ValueChanged<FileAttachment>? onOpenFile;

  /// Whether **some** attachment of this message is off disk — the shared
  /// [SourceAvailability] verdict, handed in by the caller.
  ///
  /// This is the *disk* question only. Read it through [_sourceWarning], which is
  /// the same fact minus our own cleanup, and never decide anything on it
  /// directly — see the library doc for why one bool could not carry both.
  final bool sourceUnavailable;

  /// Whether the missing attachment(s) are missing **because the app deleted
  /// them** — the Android post-send cache cleanup (0.2.49).
  ///
  /// The caller answers it with `ConversationController.discardedByUs(path)`,
  /// i.e. from "did we delete this?" and not from the message's status, because a
  /// `done` message can lose its file either way and the two cases need opposite
  /// treatment. Only ever meaningful together with [sourceUnavailable].
  final bool sourceCleanedByUs;

  /// Whether this is a mobile build — thumbnails become tap-to-open (M5 §D).
  final bool isMobile;

  /// The time source the remaining-time estimate is sampled from (0.2.25).
  ///
  /// Defaults to the system clock, so every existing caller is unchanged and
  /// the bubble still calls **no** `DateTime.now()` itself (spec §3.2: reading
  /// the clock is a port's job). A test injects a [FixedClock] and advances it,
  /// which is the only way to measure a *duration* without sleeping.
  final Clock clock;

  /// The bubble-edge length used when a message carries a single image (§5).
  static const double _singleImageEdge = 240;

  /// The per-cell edge of the multi-image grid (§5).
  static const double _gridEdge = 96;

  /// The columns in the multi-image grid (§5).
  static const int _gridColumns = 3;

  /// Whether the missing source is **worth warning about**: it is off disk and it
  /// is **not** there because we deleted it (0.2.49).
  ///
  /// The single verdict behind all three places a missing attachment shows up —
  /// the red marker ([_marker]), the row's 「源文件不可用」 ([_fileRow]) and the
  /// thumbnail that stops trying to read ([_thumbnail]). They used to share one
  /// bool; they must keep sharing the *right* one, or the bubble stops being red
  /// while its thumbnail stays grey.
  ///
  /// Why "who deleted it" and not the status: the only reason a `done` file being
  /// gone is unremarkable is that the app cleaned up its own cache copy
  /// (`ConversationController._discardPickedCopies`). On the desktop the same
  /// state means the user deleted or moved **their own** source file — a real
  /// loss, still reported. `direction`/`status` cannot tell those apart; the
  /// deleter can. A `failed` / `canceled` message therefore behaves exactly as in
  /// 0.2.48 unless we removed the file ourselves (which cannot happen: the cleanup
  /// only runs on a delivered send).
  bool get _sourceWarning => sourceUnavailable && !sourceCleanedByUs;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final bool outgoing = message.direction == MessageDirection.outgoing;
    final Widget? progressBar = _progressBar();
    // The width cap is a fraction of the **pane this bubble is laid out in**, not
    // of the whole window (theme.dart: "as a fraction of its pane"). Reading the
    // pane width off the incoming constraints is what keeps `in` / `out` readable
    // on a phone: measured against the *window* width the cap grew to ~93% of a
    // narrow pane, both sides filled the pane and the left/right split vanished —
    // the "#4 左右反了" report (the alignment code was never wrong). On a wide
    // pane the absolute cap still binds, so the desktop split is unchanged.
    final Widget laidOut = LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final double maxWidth = _maxBubbleWidth(constraints.maxWidth);
        return Align(
          alignment: outgoing ? Alignment.centerRight : Alignment.centerLeft,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: maxWidth),
            child: _bubble(context, theme, outgoing, progressBar, maxWidth),
          ),
        );
      },
    );
    // ★ 0.2.66 (spec §2-D3) — **one bounded entrance per message.**
    //
    // 260 ms, `opacity 0 → 1`, `translateY 8 → 0`, `scale 0.98 → 1.0`, on
    // `Curves.easeOutCubic`: a new bubble rises and settles instead of appearing
    // fully formed. It is a [TweenAnimationBuilder], so the value is animated
    // once and the tween then holds at 1 — nothing repeats and `pumpAndSettle`
    // cannot hang.
    //
    // **The stable key is the whole trick.** Keying the builder with the
    // message's own id means the *element* (and therefore the animation's
    // progress) is tied to that message: an ordinary rebuild of the thread —
    // a new status, a new scroll frame, a re-sort — reuses the state and the
    // bubble does not replay. Only a genuinely new message id gets a new state,
    // i.e. only a message the user has not seen before animates in.
    return KeyedSubtree(
      key: ValueKey<String>('bubble-${message.id}'),
      child: TweenAnimationBuilder<double>(
        tween: Tween<double>(begin: 0, end: 1),
        duration: const Duration(milliseconds: 260),
        curve: Curves.easeOutCubic,
        builder: (BuildContext context, double t, Widget? child) {
          return Opacity(
            opacity: t.clamp(0.0, 1.0),
            child: Transform.translate(
              offset: Offset(0, 8 * (1 - t)),
              child: Transform.scale(scale: 0.98 + 0.02 * t, child: child),
            ),
          );
        },
        child: laidOut,
      ),
    );
  }

  /// The bubble's box (colour, radius, padding, content and footer), given the
  /// pane-resolved cap by [build].
  Widget _bubble(
    BuildContext context,
    ThemeData theme,
    bool outgoing,
    Widget? progressBar,

    /// The bubble's width cap for this pane — passed down so the folder card can
    /// floor its width **without ever exceeding it** (0.2.39).
    double maxWidth,
  ) {
    // docs/19 §8: the **desktop** bubble is restructured — avatar outside, file
    // name + status below the card, and a single photo/video filling the card.
    // The **phone** keeps the tree it had, with **one** exception since 0.2.37: a
    // single photo/video is now the same **bare card** it is on the desktop — see
    // [bareMediaOnPhone] below.
    final bool desktop = !isMobile;
    // 0.2.37 — *"按电脑的那种气泡来"*. A single image/video fills the card edge to
    // edge, so the card's own fill is never visible (the thumbnail paints an
    // opaque image / loading / error box over it, exactly as on the desktop).
    // Until now this was `desktop && _isSingleMedia()`: on a phone the media kept
    // the 12 dp bubble inset **and** printed the file name inside the coloured
    // box, which is the "video in a light-blue bubble" the user sent a screenshot
    // of. One expression for both surfaces means the shape cannot drift again.
    // ★ A folder whose only attachment is an image/video must NOT become a hero
    // media card — it would hide the folder behind its first picture.
    final bool mediaCard = !message.isFolder && _isSingleMedia();
    // …and on a phone a bare card forces everything else **out** of it: a status
    // chip, a 重新发送 row or a failure note left inside would put the card's fill
    // back on screen as a coloured strip under the image — the "no background but
    // still indented one notch" failure this change exists to avoid.
    final bool bareMediaOnPhone = mediaCard && !desktop;
    final Widget? actions = _actions();
    final Widget? marker = desktop ? _marker(context) : null;
    // Success is quiet by default: never draw the lower `● 已完成` [StatusChip]
    // footer on `MessageStatus.done` (even on the last bubble in the thread).
    // Non-done states (pending / awaitingConfirm / transferring / failed /
    // canceled / rejected) always show their status chip; file and multi-file
    // cards keep their in-card green check badge (`已发送` / `已接收`).
    final bool showStatus = message.status != MessageStatus.done;
    final Widget? footer =
        desktop ? null : _footer(context, showStatus: showStatus);
    // The two "why" lines, in one place: they sit inside the bubble normally, and
    // below a bare media card (see [bareMediaOnPhone]).
    final List<Widget> notes = <Widget>[
      // 0.2.22: the reason a send died, on **both** surfaces (the phone footer and
      // the desktop action row both already say 失败; this says *why*, which is
      // the difference between "try again" and "the peer is gone, walk closer to
      // the router").
      if (failureNote != null) ...<Widget>[
        const SizedBox(height: 4),
        // A diagnosis, not message content — same rule as the buttons.
        SelectionContainer.disabled(
          child: Text(
            failureNote!,
            style: theme.textTheme.bodySmall
                ?.copyWith(color: theme.colorScheme.error),
          ),
        ),
      ],
      // 0.2.38: how many files of a folder are **not coming**. Since 0.2.42 the
      // thread fills it in for real (`selectors.dart::missingFolderFiles`): the
      // sender's declared count minus what arrived, but **only** once the folder
      // has been silent for longer than `kFolderQuietPeriod` (90 s) — the
      // receiver has no "batch finished" signal, so silence is the only proof.
      // The bubble still decides nothing itself: `0` simply draws no line, so a
      // folder that is merely slow, or complete, or flat, never grows this row.
      // Same slot and style as [publishNote]: it is a remark on a `done`
      // message, not a failure.
      //
      // ★ 0.2.52 — the sentence itself now lives in [MissingFilesNote], **one**
      // implementation shared with the flat-batch bubble that
      // `conversation_thread.dart` draws under a multi-attachment message. Two
      // written-out copies of one line is precisely the shape that produced the
      // 0.2.49 folder-card bug (`summarizeFolder` existed, the card counted for
      // itself, and they drifted). The tree below is byte-identical to what was
      // here before: `SelectionContainer.disabled` + `bodySmall` in
      // `onSurfaceVariant`.
      if ((folder?.missing ?? 0) > 0) ...<Widget>[
        const SizedBox(height: 4),
        MissingFilesNote(count: folder!.missing),
      ],
      // 0.2.23: a *delivered* file that did not land in 下载. Neutral colour on
      // purpose — nothing failed, the file is just somewhere else, and the
      // sentence says which somewhere.
      if (publishNote != null) ...<Widget>[
        const SizedBox(height: 4),
        SelectionContainer.disabled(
          child: Text(
            publishNote!,
            style: theme.textTheme.bodySmall
                ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
          ),
        ),
      ],
    ];

    final bool isFileCard = message.kind != MessageKind.text && !mediaCard;
    final bool isOutgoingText = outgoing && message.kind == MessageKind.text;
    // ★ 0.2.68 — the card's last row on a **finished** file message: where the
    // files are, and the one button that acts on that fact. `null` (no path, no
    // platform that can open a folder) means the card simply ends earlier — see
    // [_savedFooter].
    final Widget? savedFooter =
        (isFileCard && folder == null && message.status == MessageStatus.done)
            ? _savedFooter(context, theme, outgoing: outgoing)
            : null;
    final Color cardBorderColor = switch (message.status) {
      MessageStatus.transferring =>
        theme.colorScheme.primary.withValues(alpha: 0.45),
      MessageStatus.failed => dangerAction.withValues(alpha: 0.45),
      _ => dividerColor(theme),
    };
    final Decoration cardDecoration = isFileCard
        ? ShapeDecoration(
            color: cardSurface(theme),
            shape: overhopSquircleShape(
              18,
              side: BorderSide(color: cardBorderColor, width: 1),
            ),
          )
        : BoxDecoration(
            color: isOutgoingText
                ? theme.colorScheme.primary
                : (outgoing
                    ? cardSurface(theme)
                    : (desktop
                        ? incomingBubbleFill(theme)
                        : theme.colorScheme.surfaceContainerHighest)),
            borderRadius: _bubbleRadius(outgoing),
            // **A media card draws no hairline** (0.2.66): the photo / video *is*
            // the card, edge to edge, so a 1 px frame would be a visible ring of
            // chrome around the picture — the very "packed inside a box" look the
            // bare media card exists to avoid (`phone_media_bubble_test.dart`
            // proves card rect == thumbnail rect, to the pixel).
            border: (isOutgoingText || mediaCard)
                ? null
                : Border.all(color: dividerColor(theme), width: 1),
          );

    final Widget card = Container(
      decoration: cardDecoration,
      padding: mediaCard
          ? EdgeInsets.zero
          : (isFileCard
              ? const EdgeInsets.fromLTRB(14, 13, 14, 13)
              : const EdgeInsets.symmetric(horizontal: 14, vertical: 10)),
      clipBehavior: mediaCard ? Clip.antiAlias : Clip.none,
      child: Column(
        crossAxisAlignment: outgoing && !isFileCard
            ? CrossAxisAlignment.end
            : CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (isFileCard &&
              folder == null &&
              message.status == MessageStatus.done)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  const OverhopCheckBadge(size: 20),
                  const SizedBox(width: 7),
                  Text(
                    outgoing
                        ? (files.length > 1
                            ? '已发送 · ${files.length} 个文件'
                            : '已发送')
                        : (files.length > 1
                            ? '已接收 · ${files.length} 个文件'
                            : '已接收'),
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: statusDeviceOn,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ],
              ),
            ),
          folder != null
              ? SelectionContainer.disabled(
                  child: _folderDragOut(
                    _folderMenu(_folderCard(context, theme, maxWidth)),
                  ),
                )
              : message.kind == MessageKind.text
                  ? DefaultTextStyle.merge(
                      style: TextStyle(
                        color: isOutgoingText
                            ? theme.colorScheme.onPrimary
                            : theme.colorScheme.onSurface,
                      ),
                      child: _content(context, showMediaCaption: !mediaCard),
                    )
                  : SelectionContainer.disabled(
                      child: _content(context, showMediaCaption: !mediaCard),
                    ),
          // ★ 0.2.66 (spec §2-D4) — **transferring → done is one continuous
          // motion.** The progress strip used to vanish between two frames (the
          // `progressBar == null` test simply stopped emitting it), which left the
          // card snapping shorter at the exact moment the ✓ appeared. It now sits
          // in an [AnimatedSize] ([kMotionSlow] / [kCurveOutExpo]): on `done` the
          // child becomes a 0×0 box and the card **closes** over 320 ms while the
          // [OverhopCheckBadge] above it springs in on [kCurveSpring] (easeOutBack).
          //
          // A 0×0 child, not a full-width spacer: this `Column` shrink-wraps the
          // bubble, so any child with an unbounded width would drag the whole
          // bubble out to its cap (the 0.2.47 width bug, re-introduced from the
          // other side).
          AnimatedSize(
            duration: kMotionSlow,
            curve: kCurveOutExpo,
            alignment: Alignment.topCenter,
            child: (progressBar != null &&
                    (folder == null ||
                        (!outgoing &&
                            message.status == MessageStatus.transferring)))
                ? Padding(
                    padding: const EdgeInsets.only(top: 8),
                    // 百分比 / `已传 / 总量` / `剩 3 分 20 秒` — read-outs, not text.
                    child: SelectionContainer.disabled(
                      child: mediaCard
                          ? Padding(
                              padding: const EdgeInsets.all(8),
                              child: progressBar,
                            )
                          : progressBar,
                    ),
                  )
                : const SizedBox.shrink(),
          ),
          // ★ 0.2.68 — 「已存至 …」 + 「打开目录」, the card's own foot: it belongs to
          // the **files** (where they are), not to the message (which the phone
          // footer below the bubble already covers), so it sits inside the card on
          // both surfaces. 10 dp above it, the same step the progress strip uses.
          if (savedFooter != null) ...<Widget>[
            const SizedBox(height: 10),
            SelectionContainer.disabled(child: savedFooter),
          ],
          // ★ 0.2.47 — the phone footer is **outside the card** now (see the return
          // below). Leaving it in here is what made the newest bubble wider than
          // itself one message later: the chip is a line of its own, and any child
          // of this `Column` sets its width.
          if (desktop && actions != null) ...<Widget>[
            const SizedBox(height: 8),
            // The desktop action row: 重新发送 / 取消.
            SelectionContainer.disabled(child: actions),
          ],
          // 0.2.47: the phone carries the notes **under the bubble** (with the
          // footer), so they must not also be drawn inside the card — that would
          // print 「N 个未收到」 twice.
          if (desktop) ...notes,
        ],
      ),
    );

    // ★ 0.2.39/0.2.40 — a folder card's width is now decided **by the card**, on
    // both surfaces, instead of by whatever happens to sit next to it. See
    // [_sizeFolderCard]; for every other kind of message this is a no-op.
    final Widget sizedCard =
        folder != null ? _sizeFolderCard(card, maxWidth) : card;

    // 0.2.27–0.2.30 used to hang 「复制文字」on the card's right click and then on
    // the body's; **0.2.31 moves it out of the gesture arena entirely** — see
    // [onCopyText]. A file message keeps its per-attachment menu ([_withMenu]),
    // which is the one secondary-tap the app still owns, and it cannot collide
    // with a selection layer because the attachment cards have none.

    if (!desktop) {
      if (!bareMediaOnPhone) {
        // ★ `sizedCard`, not `card`: on the phone that is the folder card **filled
        // to the bubble's cap** (0.2.40). For a text bubble `sizedCard == card`.
        //
        // 0.2.47 — the status/actions row moved **out of the bubble**, which is
        // where the desktop has always had it. Inside, it was the widest child of a
        // shrink-wrapping column on the *newest* message (the only one that shows
        // 已完成), so `好` measured 449.28 as the last message and 38.25 a moment
        // later: *"我发的第一个文字消息会让气泡变得很长，第二消息会让第一个消息恢复
        // 正常大小"*. Under the bubble it can be as wide as it likes without the
        // bubble noticing — `message_bubble_footer_width_test.dart` pins it.
        if (footer == null && notes.isEmpty) {
          return sizedCard;
        }
        return Column(
          crossAxisAlignment:
              outgoing ? CrossAxisAlignment.end : CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            sizedCard,
            if (footer != null) ...<Widget>[
              const SizedBox(height: 4),
              SelectionContainer.disabled(child: footer),
            ],
            ...notes,
          ],
        );
      }
      // 0.2.37 — the phone's media bubble **is** the desktop shape now: bare
      // rounded thumbnail, then the name in the description colour, then the
      // status / actions, then any note — all of it outside the card, aligned the
      // same way the bubble is. (Same 4 dp gap the desktop uses between card and
      // its meta row, so the two surfaces read identically.)
      return Column(
        crossAxisAlignment:
            outgoing ? CrossAxisAlignment.end : CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          card,
          const SizedBox(height: 4),
          // The name is chrome, not selectable text (0.2.32's rule).
          SelectionContainer.disabled(child: _mediaFileName(theme)),
          if (footer != null) ...<Widget>[
            const SizedBox(height: 6),
            SelectionContainer.disabled(child: footer),
          ],
          ...notes,
        ],
      );
    }

    // Below the card: the file name a full-bleed media card can no longer show
    // inside (A2-3 / E3 / E11 still require it), the status (docs/19 §8-⑧), and
    // — for a text message — 「复制」 (0.2.31).
    //
    // `showCopy` keeps the row even when there is no status to show: the button
    // is the **only** way left to copy a whole text message, so it may not
    // depend on "is this the newest bubble". A file message with nothing to say
    // still draws no row at all (the old behaviour).
    final bool showCopy =
        message.kind == MessageKind.text && onCopyText != null;
    final Widget? below =
        (mediaCard || showStatus || marker != null || showCopy)
            ? Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  if (mediaCard) ...<Widget>[
                    // ★ 0.2.65 (Overhop) — `Flexible`, because the meta row can now be
                    // **wider than the bubble**. `StatusChip` grew from an 8 px dot
                    // + a word into a soft tinted pill (`horizontal: 8` padding),
                    // ~14.5 px wider than what it replaced. On a 320 dp phone the
                    // row then wanted 210.4 px inside a 204.9 px bubble and threw
                    // `A RenderFlex overflowed by 5.5 pixels on the right` — the
                    // yellow-and-black stripe, over a file name that already has an
                    // ellipsis and a 220 px cap. `Flexible` (loose) is exactly the
                    // fix Flutter's own error text names: the name keeps its full
                    // width whenever there is room (it is unchanged at 1400 dp, where
                    // nothing shrinks) and ellipsises instead of overflowing when
                    // there is not. The status chip and the 复制 button are never the
                    // ones to give way — they are the content, the name is a label.
                    Flexible(child: _mediaFileName(theme)),
                    if (showStatus || marker != null || showCopy)
                      const SizedBox(width: 8),
                  ],
                  if (showStatus)
                    StatusChip(
                      status: message.status,
                      labelOverride: statusLabelOverride,
                    ),
                  if (marker != null) ...<Widget>[
                    if (showStatus) const SizedBox(width: 6),
                    marker,
                  ],
                  if (showCopy) ...<Widget>[
                    // Separates the button from the status word without drawing a
                    // divider: on a delivered message the chip is absent and the
                    // button stands alone under the bubble.
                    if (showStatus || marker != null) const SizedBox(width: 8),
                    _copyButton(theme),
                  ],
                ],
              )
            : null;

    final Widget column = Column(
      crossAxisAlignment:
          outgoing ? CrossAxisAlignment.end : CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        sizedCard,
        if (below != null) ...<Widget>[
          const SizedBox(height: 4),
          // 0.2.32: the whole meta row is chrome — the media file name, 已完成 /
          // 失败（可重新发送）, the marker icon and the 「复制」 button. A cross-bubble
          // drag must not paste any of it, so the row is unselectable as a unit.
          SelectionContainer.disabled(child: below),
        ],
      ],
    );

    if (outgoing) {
      return column;
    }
    // Incoming: the round avatar sits **outside** the card, aligned to its top
    // (docs/19 §8-⑥). No avatar passed still reserves the width, so consecutive
    // incoming bubbles line up.
    return Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        SizedBox(
          width: 20,
          height: 20,
          child: incomingAvatar ?? const SizedBox.shrink(),
        ),
        const SizedBox(width: 6),
        Flexible(child: column),
      ],
    );
  }

  /// The **desktop** 「复制」 affordance under a text bubble (0.2.31).
  ///
  /// It replaces the bubble's right-click menu (see [onCopyText]) and is
  /// deliberately **quiet**: `bodySmall` in the muted `onSurfaceVariant` colour and
  /// 6 dp of side padding, which measures **36.8 × 20 dp** on the desktop — the
  /// weight of a remark under the bubble, not a call to action. (20, not the
  /// 28 dp `minimumSize`, because `VisualDensity.compact` shaves it; the row is
  /// therefore 20 dp tall instead of the status chip's 16, which is the +4 px the
  /// 0.2.30 → 0.2.31 geometry change in `bubble_copy_button_test.dart` accounts
  /// for.) It sits on the same meta line as the status chip, so a delivered
  /// message reads "bubble / 复制" and a failed one reads "bubble / 失败 / 复制"
  /// with nothing moving sideways.
  ///
  /// **Not drawn on a phone at all** (the caller only builds the meta row on the
  /// desktop): there a long press selects and the platform's own toolbar copies,
  /// which is one gesture instead of two, and an extra button under every bubble
  /// would be the only thing on the screen that is *not* part of the message.
  Widget _copyButton(ThemeData theme) {
    final VoidCallback? copy = onCopyText;
    if (copy == null) {
      return const SizedBox.shrink();
    }
    return TextButton(
      // A key, because the selection toolbar also has a button reading 复制 and a
      // test (or a future reader) must be able to say **which** one it means.
      key: const ValueKey<String>('bubble-copy-text'),
      onPressed: copy,
      style: TextButton.styleFrom(
        foregroundColor: theme.colorScheme.onSurfaceVariant,
        textStyle: theme.textTheme.bodySmall,
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        minimumSize: const Size(0, 28),
        // No 36/48 dp reserved tap ring: this is a mouse-only affordance, and on
        // the desktop the pointer is precise. On a phone the widget is not built.
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        visualDensity: VisualDensity.compact,
      ),
      child: const Text('复制'),
    );
  }

  /// The card a **folder message** draws instead of N file rows (0.2.38 / T05).
  ///
  /// Shape taken from the reference screenshot (`docs/22` §5.1): a folder glyph,
  /// the name (which may wrap to **two** lines — a folder name is longer than a
  /// file name), one meta line `32 MB · 20 个文件`, and — only while the batch is
  /// still arriving — `已收到 12/20`.
  ///
  /// Three deliberate omissions:
  /// * **no status chip**: both surfaces already draw one (the desktop meta row,
  ///   the phone footer). Repeating it inside the card was the "two 已完成" bug
  ///   waiting to happen;
  /// * **no percentage bar**: the caller suppresses `progressBar` for a folder —
  ///   `12/20` is the reference app's own unit and it moves on every file, where
  ///   a byte percentage sits at 97 % for the length of the last video;
  /// * **no per-file rows**: the whole card is one tap target that opens the
  ///   directory page. A second clickable region inside it would fight that.
  Widget _folderCard(BuildContext context, ThemeData theme, double maxWidth) {
    final FolderSummary data = folder!;
    // `tabularFigures` so `9/20` and `12/20` line up as the numbers tick over
    // instead of shifting the text sideways on every arrival.
    final TextStyle? countStyle = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
      fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
    );
    return InkWell(
      onTap: onOpenFolder,
      borderRadius:
          _bubbleRadius(message.direction == MessageDirection.outgoing),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          // Amber, not the muted grey a "document" icon would use: on a phone the
          // card has no thumbnail, so the glyph is the only thing that says
          // "this is a folder and it opens" (the reference screenshot's colour).
          Icon(Icons.folder, size: 24, color: Colors.amber.shade700),
          const SizedBox(width: 8),
          Flexible(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Text(
                  data.name,
                  // Two lines: `lanlink-电脑版-0.2.33-正式版` does not fit one line
                  // on a 320 dp phone, and truncating a folder's name to
                  // `lanlink-电脑版-…` makes two adjacent cards indistinguishable.
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyMedium,
                ),
                const SizedBox(height: 2),
                Text(
                  '${fileSizeText(data.bytes)} · ${data.total} 个文件',
                  style: theme.textTheme.bodySmall
                      ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                ),
                if (!data.isComplete) ...<Widget>[
                  const SizedBox(height: 4),
                  Text('已收到 ${data.done}/${data.total}', style: countStyle),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// Gives a **folder card** its width on each surface (0.2.39 / 0.2.40).
  ///
  /// **Why the card decides its own width now.** Measured on real data (a
  /// one-file folder named `放这看`, 600×1200): the phone drew it **449.28 × 84**
  /// when the message was the newest — the `已完成` footer's `Align` was what
  /// stretched the bubble — and **229.60 × 62** for an older message, where
  /// `showStatus` is false and there is no footer at all. Same card, same name,
  /// half the width, purely because of a sibling that is not part of it. A folder
  /// is a **container message, not a sentence**: it has to look the same every
  /// time, so nothing outside it may decide its size.
  ///
  /// * **phone** — the bubble's full width ([maxWidth]); one shape for every
  ///   folder message, footer or not. `SizedBox(width:)` is a constraint on the
  ///   card itself, so there is no "invisible stretcher" to copy the old bug:
  ///   if the footer disappears tomorrow the card does not move.
  /// * **desktop** — a **floor**, not a width: 320 dp so a short name still reads
  ///   as a card (0.2.39), while a long one keeps growing up to the bubble's cap
  ///   (`ConstrainedBox(maxWidth: …)` in [build] still clamps it).
  Widget _sizeFolderCard(Widget card, double maxWidth) {
    if (isMobile) {
      return SizedBox(width: maxWidth, child: card);
    }
    return ConstrainedBox(
      constraints: BoxConstraints(
        // `min(320, cap)`: on a narrow pane (a 420 dp compact layout) the floor
        // shrinks to what actually fits instead of overflowing it.
        minWidth:
            maxWidth < kFolderCardMinWidth ? maxWidth : kFolderCardMinWidth,
      ),
      child: card,
    );
  }

  /// The attachment's name, **below** a bare media card (A2-3 / E3 / E11: the
  /// thumbnail alone would hide which file it is).
  ///
  /// One widget for both surfaces (0.2.37): the desktop already printed it this
  /// way in its meta row, and the phone now shows the same line under the same
  /// bare card — a second copy of this style is how the two would drift into
  /// "(on the phone it is blue)".
  Widget _mediaFileName(ThemeData theme) => ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 220),
        child: Text(
          files.single.fileName,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.bodySmall
              ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
        ),
      );

  /// Whether the message carries exactly one image/video — the case whose card
  /// fills edge to edge on the desktop (docs/19 §8-⑤) **and, since 0.2.37, on the
  /// phone too** (the same bare-card shape, see [bareMediaOnPhone]).
  bool _isSingleMedia() {
    if (files.length != 1) {
      return false;
    }
    final FileAttachment single = files.single;
    // A transient incoming transfer has no local file on disk yet; keep it as a
    // clean file card with live progress instead of an empty 240x240 placeholder.
    if (message.direction == MessageDirection.incoming &&
        message.status == MessageStatus.transferring &&
        (single.localPath == null || single.localPath!.isEmpty)) {
      return false;
    }
    final FileClass cls = classifyFile(single.fileName, mime: single.mime);
    return cls == FileClass.image || cls == FileClass.video;
  }

  /// The bubble's width cap: the **smaller** of the absolute [kBubbleMaxWidthPx]
  /// and [kBubbleMaxWidthFactor] × [paneWidth] — the width the bubble is offered
  /// by its pane, not the window (PRD §2.4 / design §6 / `theme.dart` §"fraction
  /// of its pane").
  ///
  /// The absolute term dominates on a wide pane — so a bubble stays clearly
  /// narrower than the pane and the `in` / `out` split reads at a glance — while
  /// the proportional term takes over on a narrow one, so the split survives
  /// there too and the bubble never overflows.
  double _maxBubbleWidth(double paneWidth) {
    final double proportional = paneWidth * kBubbleMaxWidthFactor;
    return proportional < kBubbleMaxWidthPx ? proportional : kBubbleMaxWidthPx;
  }

  /// Radius [kRadiusCard] with a 4px tail on the sender's side (PRD §2.4).
  BorderRadius _bubbleRadius(bool outgoing) => BorderRadius.only(
        topLeft: const Radius.circular(kRadiusCard),
        topRight: const Radius.circular(kRadiusCard),
        bottomLeft: Radius.circular(outgoing ? kRadiusCard : 4),
        bottomRight: Radius.circular(outgoing ? 4 : kRadiusCard),
      );

  /// A **finished multi-file message** draws its files as a 逐行清单 instead of
  /// N [FileTile] rows (0.2.68, the reference card `VFx_MindWeb_Kit · 4 个文件`).
  ///
  /// A `FileTile` is a **destination** — icon, name, size on two lines, 48 dp of
  /// hit box — which is right for one file and wrong for eight: the card became a
  /// list of lists, taller than the photo next to it, and the "one message" the
  /// batch was folded into stopped reading as one thing. A finished batch is
  /// summarised instead: one [kFileChecklistLine]-tall line per file
  /// (`✓ 名字 … 大小`), the same shape the folder card has always used, capped by
  /// [kFileChecklistRows].
  ///
  /// **Only `transferring` / `done`, only `> 1` file, and only when there are
  /// ≥ 2 lines to summarise** (a mixed message with one PDF and one photo keeps
  /// the PDF's full row — there is nothing to collapse, and a single dense line
  /// inside a well would be a *worse* row than the one it replaced). The list is
  /// drawn **while the batch is still in flight** too (0.2.70, the reference
  /// card's 传输中 清单): a batch of eight is one object from the first byte, and
  /// collapsing it only at `done` made the card change shape at the exact moment
  /// the user stopped looking. A single-file message keeps its full row, because
  /// there the row **is** the content. `folder != null` never gets here at all —
  /// it has its own card.
  bool get _showsFileChecklist =>
      folder == null &&
      (message.status == MessageStatus.done ||
          message.status == MessageStatus.transferring) &&
      files.length > 1;

  Widget _content(BuildContext context, {required bool showMediaCaption}) {
    if (message.kind == MessageKind.text) {
      return _textBody(message.textBody ?? '');
    }
    // Images render as thumbnails; every other attachment stays a file row.
    final List<FileAttachment> images = <FileAttachment>[];
    final List<FileAttachment> others = <FileAttachment>[];
    final bool transientIncoming =
        message.direction == MessageDirection.incoming &&
            message.status == MessageStatus.transferring;
    for (final FileAttachment file in files) {
      final FileClass cls = classifyFile(file.fileName, mime: file.mime);
      final bool hasLocalPath =
          file.localPath != null && file.localPath!.isNotEmpty;
      // **Images and videos share the big-thumbnail path** (docs/18 §4). The user
      // ruled "两端都改": on the desktop an image was already a big thumbnail, so
      // leaving a video as a small row was the inconsistency. This is the **one
      // approved exception** to §7.1's "wide is byte-identical" contract — every
      // other wide assertion still has to match its baseline.
      if ((cls == FileClass.image || cls == FileClass.video) &&
          (!transientIncoming || hasLocalPath)) {
        images.add(file);
      } else {
        others.add(file);
      }
    }
    // ★ 0.2.68 — a finished batch is a **summary**, so the `others` collapse
    // into one checklist. The image grid above is untouched: a thumbnail is
    // not a line of text and shrinking it would lose the only preview. One
    // non-image file is **not** collapsed (see [_showsFileChecklist]).
    final bool checklist = _showsFileChecklist && others.length > 1;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        if (images.isNotEmpty) ...<Widget>[
          _imageGrid(context, images, showCaption: showMediaCaption),
          if (others.isNotEmpty) SizedBox(height: checklist ? 8 : 6),
        ],
        if (checklist)
          _fileChecklist(context, others)
        else
          for (final FileAttachment file in others)
            _attachment(file, _fileRow(context, file)),
      ],
    );
  }

  /// A text message's body, **selectable like any other text** (0.2.28).
  ///
  /// The defect it answers: *"你这个复制只能右键复制文字，不能是我选择文字进行复制的那种吗"*
  /// — 0.2.27 only offered "copy the whole message", which is the wrong unit when
  /// what the user wants is three words out of a paragraph.
  ///
  /// **Why [SelectionArea] and not [SelectableText]:** *layout*. [SelectableText]
  /// is an `EditableText`, i.e. a **different text renderer**: it reserves a caret
  /// margin beside the text, and it resolves its own `strutStyle` / `textScaler`
  /// defaults, so the same string can break its lines on different pixels than the
  /// [Text] it replaces — and the bubble **shrink-wraps** its body, so a 2 px
  /// difference moves the whole card. [SelectionArea] inserts **no render object**
  /// between the bubble and the [Text] (its wrappers are a focus node, a mouse
  /// region, a tap region and a selection registrar — all pass-through), so the
  /// paragraph is measured by exactly the same `RenderParagraph`, with the same
  /// `DefaultTextStyle`, the same wrapping and the same `textAlign`/`maxLines`
  /// (there are none to restore: this body never set them). The 40-character
  /// baseline in `test/widget/message_selection_test.dart` pins that to the pixel.
  ///
  /// What the user gets is the platform's own behaviour, not a re-implementation:
  /// **mouse drag + `Ctrl+C`** on the desktop and **long press → drag a handle →
  /// the copy toolbar** on a phone, both owned by [SelectionArea]'s
  /// `SelectableRegion`.
  ///
  /// **0.2.30 — where that [SelectionArea] lives.** It used to be created here,
  /// i.e. **inside every bubble**, and a bubble lives **inside** the timeline's
  /// `ListView`; the region is therefore inside the scrollable and its box is
  /// only the bubble's own paragraph. The user's report (*"手机上倒是可以选择
  /// 文字，电脑上反而不行"*) is precisely the asymmetry that arrangement
  /// produces: a finger's **long press** is a gesture no sibling competes for,
  /// so the phone path always works, while a mouse **drag** is a pan that only
  /// reaches the region when the pointer came down inside that one paragraph's
  /// box — one row at a time, never across the rows a human drags over. The
  /// timeline now mounts **one** `SelectionArea` above the `ListView` and passes
  /// [selectableText] `false`; see that parameter for why it is a switch and not
  /// a second layer.
  ///
  /// **0.2.31 — nothing in this bubble touches a pointer any more.** 0.2.27–0.2.30
  /// wrapped the body in a `GestureDetector(onSecondaryTapDown:)` to offer
  /// 「复制文字」on the right click, and had to place it **inside** the selection
  /// layer to win the arena — which is exactly why the layer never received a
  /// right click and could not offer 复制 for the *range* the user had just
  /// dragged. That detector is **gone**: the body is a bare [Text], the right
  /// click goes to whatever selection layer is above it (the timeline's), and
  /// "copy the whole message" is the button below the bubble ([onCopyText]).
  /// No `GestureDetector` here also means no `HitTestBehavior.opaque` between
  /// the paragraph and the region, so the region sees the full press path.
  Widget _textBody(String body) {
    final Widget text = Text(body);
    // `selectableText` is `false` inside a thread (the timeline owns the one
    // region); `true` keeps a bubble used on its own selectable.
    return selectableText ? SelectionArea(child: text) : text;
  }

  /// One image → a single capped thumbnail (up to 240×240, **keeping the
  /// image's ratio**); several → a fixed 3-column grid of 96px square
  /// thumbnails (PRD §5). The grid cells stay square so the wrapped rows line
  /// up; only the single, "hero" image is unconstrained to its own ratio.
  Widget _imageGrid(BuildContext context, List<FileAttachment> images,
      {required bool showCaption}) {
    if (images.length == 1) {
      return _attachment(
        images.single,
        _thumbnail(
          context,
          images.single,
          _singleImageEdge,
          kRadiusCard,
          preserveAspect: true,
          showCaption: showCaption,
        ),
      );
    }
    const double gridWidth =
        _gridColumns * _gridEdge + (_gridColumns - 1) * kRadiusThumb;
    return SizedBox(
      width: gridWidth,
      child: Wrap(
        spacing: kRadiusThumb,
        runSpacing: kRadiusThumb,
        children: <Widget>[
          for (final FileAttachment file in images)
            _attachment(
              file,
              _thumbnail(context, file, _gridEdge, kRadiusThumb,
                  showCaption: showCaption),
            ),
        ],
      ),
    );
  }

  /// A thumbnail with its file name in a one-line caption underneath (A2-3 /
  /// E3 / E11): the thumbnail alone would hide which file an image attachment
  /// is, so the name is always shown — small, muted, single-line, ellipsised.
  ///
  /// When [preserveAspect] (the single "hero" image) the thumbnail keeps the
  /// image's ratio and the caption is merely **capped** at [edge] so it never
  /// widens the bubble; otherwise the thumbnail is a fixed [edge] × [edge]
  /// square (the multi-image grid) and the caption matches that width.
  Widget _thumbnail(
    BuildContext context,
    FileAttachment file,
    double edge,
    double radius, {
    bool preserveAspect = false,
    bool showCaption = true,
  }) {
    final ThemeData theme = Theme.of(context);
    final Widget caption = Text(
      file.fileName,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: theme.textTheme.bodySmall
          ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        _withTransferOverlay(
          FileThumbnail(
            fileName: file.fileName,
            mime: file.mime,
            path: file.localPath,
            // 0.2.49: the *fact* is not enough — a file the app deleted itself must
            // not turn its thumbnail grey. [_sourceWarning] is the same verdict the
            // row below gets, so a thumbnail and a row of the same file never
            // disagree.
            unavailable: _sourceWarning,
            edge: edge,
            radius: radius,
            preserveAspect: preserveAspect,
            // The ▶ is a *"play this"* promise; a video still arriving is not
            // playable, and the ▶ sits exactly where the badge is — under it,
            // which is what the user saw on a real device (*"大白圆三角也被压暗
            // 下去了"*). It returns with the picture: the same flag that decides
            // the overlay decides this, so the two cannot disagree.
            showPlayBadge: !_showsTransferOverlay,
            onTap: _openAttachment(file),
          ),
          // One shape, two sizes (0.2.73): a single "hero" thumbnail (240) gets
          // the full 44 dp disc with a 3 dp ring and 12 px number; a 96 dp grid
          // cell gets 32 / 2.5 / 10 px — the same badge, scaled to the cell, so
          // nine cells do not become nine dark medallions.
          badgeDiameter: preserveAspect ? 44 : 32,
          badgeStroke: preserveAspect ? 3 : 2.5,
          percentFontSize: preserveAspect ? 12 : 10,
        ),
        // docs/19 §8-⑤: a full-bleed media card on the desktop hides the caption
        // (the caller prints the name **below** the card instead, so A2-3 / E3 /
        // E11 — "an attachment never hides which file it is" — still holds).
        if (showCaption) ...<Widget>[
          const SizedBox(height: 4),
          preserveAspect
              ? ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: edge),
                  child: caption,
                )
              : SizedBox(width: edge, child: caption),
        ],
      ],
    );
  }

  /// Whether a media thumbnail is currently **carrying the in-flight overlay**
  /// (0.2.70).
  ///
  /// One verdict, three readers: the dimmer + ring ([_withTransferOverlay]), the
  /// ring's percentage, and the **▶ badge** the thumbnail must *not* draw while it
  /// is true. They were written separately once already and drifted within the
  /// hour (the badge kept appearing under a ring that had no ring yet — the
  /// user's *"大白圆三角也被压暗下去了"*), so the condition lives here and
  /// nowhere else.
  ///
  /// `bytesTotal <= 0` counts as "no overlay": without a total there is no
  /// fraction to draw, and a scrim over a photo that says nothing would be a
  /// dimmer with no reason.
  bool get _showsTransferOverlay {
    final TransferProgress? current = progress;
    return message.status == MessageStatus.transferring &&
        current != null &&
        current.bytesTotal > 0;
  }

  /// The **in-flight badge** on a photo / video thumbnail (0.2.70, reshaped in
  /// 0.2.73).
  ///
  /// The user's report: *"传输过程中是图片或者视频缩略图中间"* — a media message
  /// used to show its (empty or half-written) thumbnail with **no** sign that
  /// anything was happening; the only progress read-out was the thin bar under
  /// the card, on the far side of the picture. The overlay puts the answer where
  /// the eye already is: **the centre of the picture**.
  ///
  /// **0.2.73 — a disc, not a scrim.** Until this version the answer was also a
  /// `ColoredBox` over the *whole* thumbnail at 38 % black. That dimmed the very
  /// thing the user was waiting for, and on a grid of nine cells it turned the
  /// batch into a grey wall. The verdict (UI review) is: keep the picture at full
  /// brightness, drop a **44 × 44 semi-transparent disc** (`0x7A000000`) in the
  /// middle and draw the ring inside *that*. The disc is a perfect circle, so it
  /// reads as a badge laid on the photo rather than as a mask over it — which is
  /// also why the key now sits on the badge ([kMediaTransferOverlayKey]).
  ///
  /// **Why no `×` in the middle.** The reference puts "percentage *or* cancel `×`"
  /// there. This app has **no cancel-transfer port** — nothing on a media bubble
  /// can stop an in-flight message — so an `×` would be a control that does
  /// nothing when pressed, which is worse than no control at all. The badge
  /// therefore only ever prints the number.
  ///
  /// **The value is the progress, never an animation.** `value:` comes straight
  /// from [TransferProgress]; there is no `CircularProgressIndicator`, no
  /// `AnimationController` and no `repeat()` — a project-wide
  /// `pumpAndSettle` cannot hang on a widget that only ever jumps to the number
  /// it was given (this codebase has paid for that once already).
  ///
  /// **Nothing is drawn unless the transfer is genuinely underway with a known
  /// total**: `status != transferring`, no [progress], or `bytesTotal <= 0` all
  /// return [child] untouched. That is what makes a finished thumbnail "reappear"
  /// — on `done` the badge is simply not in the tree any more, so there is no
  /// fade to wait for and no 100 % ring left parked over the picture.
  Widget _withTransferOverlay(
    Widget child, {
    required double badgeDiameter,
    required double badgeStroke,
    required double percentFontSize,
  }) {
    final TransferProgress? current = progress;
    if (!_showsTransferOverlay || current == null) {
      return child;
    }
    final double value =
        (current.bytesDone / current.bytesTotal).clamp(0.0, 1.0).toDouble();
    return Stack(
      children: <Widget>[
        child,
        Positioned.fill(
          // `IgnorePointer`: the badge is a *read-out*, not a control. It sits in
          // the middle of the thumbnail, i.e. exactly where the tap that opens the
          // picture lands, so it must not swallow that tap (or the right click
          // that opens the attachment menu) while the file is in flight.
          child: IgnorePointer(
            child: Center(
              child: _TransferRingBadge(
                key: kMediaTransferOverlayKey,
                value: value,
                diameter: badgeDiameter,
                strokeWidth: badgeStroke,
                percentFontSize: percentFontSize,
              ),
            ),
          ),
        ),
      ],
    );
  }

  /// The in-flight ring around a **plain file row's type icon** (0.2.73).
  ///
  /// The second placement of the same ring: a non-media message is one [FileTile]
  /// row, whose leading slot is the file-type glyph, and there the ring is a
  /// **halo on the icon** — no badge, no disc, and the row is *not* dimmed: a
  /// file row already says everything in text, and greying the name is how a
  /// perfectly readable row becomes "disabled".
  ///
  /// **Geometry.** The rule is "icon edge + 6", drawn at `strokeWidth 2.5`. The
  /// leading slot of a file row is a **20 dp [TypeIcon] glyph** (`FileTile`'s
  /// `TypeIcon(size: 20)`; `kListIconDiameter` is the 40 dp *thumbnail* branch,
  /// which a non-media file never takes — media goes to `_thumbnail` instead),
  /// so the halo is **26 × 26**, i.e. 3 dp of air on every side of the glyph. A
  /// 46 dp halo around a 20 dp glyph would reach into the 8 dp gap and then under
  /// the file name.
  ///
  /// **Colour is the theme's, not white.** Unlike the media badge this ring sits
  /// on the card surface, and on the light skin the card is white — a white ring
  /// there is invisible. So: track `primary@20%`, fill `primary`.
  ///
  /// **Placement.** [FileTile] owns its own leading slot and this file may not
  /// grow a new parameter for one ring, so the halo is an overlay: a [Stack] over
  /// the row with the ring pinned to the leading slot (x = glyph centre, y = the
  /// row's own centre). `clipBehavior: Clip.none` keeps its 3 dp of left overhang
  /// visible — it lands in the card's padding, not on the next widget.
  ///
  /// Gated by the **same** [_showsTransferOverlay] as the media badge: no
  /// `transferring`, no [progress] or `bytesTotal <= 0` ⇒ the row is returned
  /// exactly as [FileTile] built it, and on `done` the ring is not in the tree at
  /// all.
  Widget _fileIconRing(BuildContext context, Widget row) {
    final TransferProgress? current = progress;
    if (!_showsTransferOverlay || current == null) {
      return row;
    }
    final Color accent = Theme.of(context).colorScheme.primary;
    final double value =
        (current.bytesDone / current.bytesTotal).clamp(0.0, 1.0).toDouble();
    const double glyphEdge = 20;
    const double halo = glyphEdge + 6;
    return Stack(
      clipBehavior: Clip.none,
      children: <Widget>[
        row,
        Positioned(
          left: (glyphEdge - halo) / 2,
          top: 0,
          bottom: 0,
          child: IgnorePointer(
            child: Center(
              child: _RingProgress(
                key: kFileTransferRingKey,
                value: value,
                diameter: halo,
                strokeWidth: 2.5,
                color: accent,
                trackColor: accent.withValues(alpha: 0.20),
              ),
            ),
          ),
        ),
      ],
    );
  }

  /// A tap-to-open handler for a bubble attachment, or `null` when the caller
  /// did not wire [onOpenFile].
  ///
  /// **Not gated on `isMobile` any more** (docs/19 §9.6): a media card is the
  /// biggest, most obviously clickable thing in the bubble, and on the desktop it
  /// used to do nothing at all — the user's "点不开视频" report. The phone keeps
  /// its tap-to-open, the desktop gains the same behaviour through the same
  /// `openFile` port call.
  VoidCallback? _openAttachment(FileAttachment file) {
    final ValueChanged<FileAttachment>? open = onOpenFile;
    if (open == null) {
      return null;
    }
    return () => open(file);
  }

  /// Wraps one attachment's card with the gestures its context menu needs:
  /// **secondary tap** on the desktop, **long press** on a phone (a right-click
  /// never happens there). Both hand back the global position so the menu opens
  /// under the cursor / finger (docs/19 §9.6).
  ///
  /// **0.2.31 — this is now the app's only secondary-tap handler.** A text
  /// message used to share it (to offer 「复制文字」), which is what starved the
  /// selection layer of right clicks; the text body has no gesture of its own any
  /// more (see [_textBody]) and "copy the whole message" is a button
  /// ([_copyButton]). Attachments are unaffected: they have no selection layer,
  /// so nothing competes for the right button here.
  Widget _withMenu(FileAttachment file, Widget child) {
    final void Function(FileAttachment, Offset)? showMenu =
        onShowAttachmentMenu;
    if (showMenu == null) {
      return child;
    }
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onSecondaryTapDown: (TapDownDetails details) => showMenu(
        file,
        details.globalPosition,
      ),
      // A phone has no right button; a long press is the same request there.
      onLongPressStart: isMobile
          ? (LongPressStartDetails details) => showMenu(
                file,
                details.globalPosition,
              )
          : null,
      child: child,
    );
  }

  /// One attachment's card with **all** of its gestures on it: drag-out outside,
  /// the context menu inside (0.2.45).
  ///
  /// The drag wrapper is on the **outside** on purpose: the menu detector below it
  /// only claims the secondary button, so the two never fight, and putting the pan
  /// outermost means it sees the press before the row's own tap target does (which
  /// is what a drag is). For a bubble with no [onDragOut] this returns exactly what
  /// 0.2.44 returned — the `child` wrapped in the menu, or the bare `child`.
  Widget _attachment(FileAttachment file, Widget child) {
    final Widget withMenu = _withMenu(file, child);
    final void Function(List<FileAttachment>)? drag = onDragOut;
    if (drag == null) {
      return withMenu;
    }
    return DragOutRegion(
      onStart: () => drag(<FileAttachment>[file]),
      builder: (BuildContext context, bool hovered) {
        if (!hovered || message.status != MessageStatus.done) {
          return withMenu;
        }
        return Stack(
          clipBehavior: Clip.none,
          children: <Widget>[
            withMenu,
            const Positioned(
              top: 4,
              right: 4,
              child: DragOutGripBadge(),
            ),
          ],
        );
      },
    );
  }

  /// The **folder card** with the drag-out gesture (0.2.45).
  Widget _folderDragOut(Widget card) {
    final void Function(List<FileAttachment>)? drag = onDragOut;
    if (drag == null) {
      return card;
    }
    return DragOutRegion(
      onStart: () => drag(files),
      builder: (BuildContext context, bool hovered) {
        if (!hovered || message.status != MessageStatus.done) {
          return card;
        }
        return Stack(
          clipBehavior: Clip.none,
          children: <Widget>[
            card,
            const Positioned(
              top: 6,
              right: 6,
              child: DragOutGripBadge(),
            ),
          ],
        );
      },
    );
  }

  /// Wraps the folder card with the gestures its **message menu** needs (0.2.46):
  /// a secondary tap on the desktop, a long press on a phone — the same pair
  /// [_withMenu] gives an attachment row, on the same reasoning (a phone has no
  /// right button).
  ///
  /// It claims *only* those two gestures, so the card's own tap (which opens the
  /// folder) and the drag-out pan above it are untouched. `null` ⇒ the card is
  /// returned exactly as 0.2.45 built it.
  Widget _folderMenu(Widget card) {
    final void Function(Offset position)? show = onShowFolderMenu;
    if (show == null) {
      return card;
    }
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onSecondaryTapDown: (TapDownDetails details) =>
          show(details.globalPosition),
      onLongPressStart: isMobile
          ? (LongPressStartDetails details) => show(details.globalPosition)
          : null,
      child: card,
    );
  }

  Widget _fileRow(BuildContext context, FileAttachment file) {
    final ValueChanged<FileAttachment>? open = onOpenFile;
    // [FileTile] lays out its name / size with an [Expanded], so on its own it
    // always fills the widest width it is offered — a short file name would
    // still yield a full-width bubble. [IntrinsicWidth] hands it a tight,
    // content-sized width instead, while the bubble's outer cap still clamps a
    // long name. (This is a bounded, few-row context — unlike the three-pane
    // `Row`, where `IntrinsicWidth` is avoided for resize jank, design §6.2.)
    // 0.2.73: the row, optionally haloed by the in-flight ring around its type
    // icon. The ring is a *read-out*, so it is mounted **inside** the row's own
    // size (an [IntrinsicWidth] and, below, the tap wrapper) and never decides
    // the bubble's width — see [_fileIconRing].
    final Widget tile = _fileIconRing(
      context,
      IntrinsicWidth(
        child: FileTile(
          fileName: file.fileName,
          size: file.size,
          mime: file.mime,
          // ★ Hand the path down — **the wiring this row was missing**. Without it
          // `FileTile._leading` bails on `location != null` and *every* attachment
          // renders the type-icon fallback; images only look right because the
          // bubble routes them the other way (`_imageGrid` → `FileThumbnail`, which
          // gets `file.localPath` directly). Same fix, same reason, as the wiring
          // the recent-files page already needed (`recent_files_list.dart:172-174`).
          path: file.localPath,
          // 0.2.49: [_sourceWarning], not the raw disk fact — a file the app cleaned
          // up after a successful send must keep its normal row. See the library doc.
          unavailable: _sourceWarning,
          unavailableLabel: '源文件不可用',
          onTap: open == null ? null : () => open(file),
        ),
      ),
    );
    // ★ 0.2.48 — a row that already reads 「源文件不可用」 must still **answer** a
    // tap. `FileTile` drops its `InkWell` for an unavailable row (by design: the
    // row's own label is the normal feedback), which left this one shape with no
    // handler at all — the "点「打开」完全没反应" the user reported. The wrapper is
    // only mounted in that state, so it cannot compete with the live `InkWell` of
    // a row whose file is there; it calls the same [onOpenFile] the row would,
    // and the caller answers with a notice and marks the file gone.
    //
    // 0.2.49: same flag as the row, i.e. [_sourceWarning]. A row whose file the app
    // deleted itself is *not* in that state, so it keeps `FileTile`'s own
    // `InkWell` — its tap still reaches `ConversationThread._openAttachment`,
    // which answers 「文件已不在原位置，无法打开」 for the discarded cache copy
    // instead of opening nothing.
    if (!_sourceWarning || open == null) {
      return tile;
    }
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => open(file),
      child: tile,
    );
  }

  /// How many of a batch's files the aggregate counter can honestly call
  /// **landed** (0.2.70).
  ///
  /// `done` → all of them. While `transferring` the only number the model has is
  /// [TransferProgress], and it is for the **whole** message, not one file — so
  /// the claim is made at the granularity that number supports: bytes arrive in
  /// order, therefore `floor(ratio * count)` files are complete and the rest are
  /// not. No [progress], or `bytesTotal <= 0` → nothing is claimed (`0`), which
  /// is the same rule the percentage follows: an unknown total is not a reason to
  /// print a guess.
  ///
  /// ⚠ **This is an estimate, and its premise is that the files are of similar
  /// size.** `bytesDone / bytesTotal` is a byte ratio; multiplying it by the file
  /// *count* only equals "how many files are home" when every file carries about
  /// the same number of bytes. A 900 MB ISO followed by two 10 KB text files
  /// shows `· · ·` at 50 % even though the small ones are long done, and a batch
  /// of one big + one small can show a tick before the small one has finished.
  /// It is not a per-file counter and must not be quoted as one — the model has
  /// no per-file progress (that was removed with the "第 k/N 个" bar, which had the
  /// same limitation). Exact per-file ticks would need a real per-file progress
  /// source; until then this only ever *understates* progress, never overstates
  /// it by more than one file.
  int _arrivedFileCount(int count) {
    if (message.status == MessageStatus.done) {
      return count;
    }
    final TransferProgress? current = progress;
    if (current == null || current.bytesTotal <= 0) {
      return 0;
    }
    final double ratio =
        (current.bytesDone / current.bytesTotal).clamp(0.0, 1.0).toDouble();
    return (ratio * count).floor().clamp(0, count);
  }

  /// The **逐行清单** a multi-file message draws — finished, or still in flight
  /// (0.2.68, extended in 0.2.70).
  ///
  /// One line per file — `✓ 名字 … 大小` — in a shallow well of its own
  /// (`surfaceContainer`, radius 12, 12/10 padding) so the list reads as *one
  /// object* inside the card rather than as the card's content spilling out.
  /// Width is **intrinsic**, exactly like [_fileRow]'s [IntrinsicWidth]: a short
  /// name must not stretch the bubble to its cap, and a long one is truncated by
  /// the bubble's own `ConstrainedBox` (the 0.2.47 rule, from the other side).
  ///
  /// Lines past [kFileChecklistRows] are folded into 「还有 N 个」 — counted, not
  /// dropped in silence, so the user can tell the difference between "4 files"
  /// and "the 4 that fit".
  ///
  /// **In flight it is the same list with a different tick** (0.2.70): the lines
  /// that have already landed keep the green `✓`, the ones still to come lead
  /// with a muted `·`. The split is [_arrivedFileCount] — the aggregate byte
  /// counter, which is all a batch has; a per-file counter does not exist in the
  /// model, and inventing one here would be a second source of truth for
  /// progress. Files go out in order, so the completed prefix is exactly what
  /// the aggregate number can honestly claim.
  Widget _fileChecklist(BuildContext context, List<FileAttachment> items) {
    final ThemeData theme = Theme.of(context);
    final int arrivedCount = _arrivedFileCount(items.length);
    final int hidden = items.length - kFileChecklistRows;
    final List<FileAttachment> shown =
        hidden > 0 ? items.sublist(0, kFileChecklistRows) : items;
    final TextStyle? moreStyle = theme.textTheme.bodySmall?.copyWith(
      fontSize: 12,
      color: theme.colorScheme.onSurfaceVariant,
    );
    return IntrinsicWidth(
      child: Container(
        decoration: ShapeDecoration(
          // A **step** below the card's own `cardSurface` in both skins, so the
          // well is visible on light and dark without a second border.
          color: theme.colorScheme.surfaceContainer,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            for (int i = 0; i < shown.length; i++) ...<Widget>[
              if (i > 0) const SizedBox(height: kFileChecklistGap),
              _checklistLine(shown[i], theme, arrived: i < arrivedCount),
            ],
            if (hidden > 0) ...<Widget>[
              const SizedBox(height: kFileChecklistGap),
              // Aligned under the names (14 dp glyph + 8 dp gap), so the count
              // reads as a continuation of the list and not as a footnote.
              Padding(
                padding: const EdgeInsets.only(left: 22),
                child: Text('还有 $hidden 个', style: moreStyle),
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// One line of [_fileChecklist]: `✓ / ·` + name (13 px, one line) + size.
  ///
  /// [arrived] is the **row's** fact, not the message's: a green tick for a file
  /// that is on disk, a muted `·` for one that is still on its way (in flight)
  /// or missing. It is passed in because only the caller knows the file's
  /// position in the batch (see [_arrivedFileCount]).
  ///
  /// The line keeps the interactions the file row had — tap opens the file, the
  /// secondary tap / long press opens its menu, a drag takes it out — because a
  /// summarised line the user can no longer open is a **downgrade** disguised as
  /// a redesign (and this project does not ship controls that do not answer).
  ///
  /// **The row and its hit box are the same 32 dp object** ([kFileChecklistLine]):
  /// 24 (the mock's height) was under half this project's 48 dp rule on a line
  /// that *is* tappable, and stretching an invisible hot zone over a 24 dp line
  /// only moves the miss. The card's one *button* is still 「打开目录」 (30 dp,
  /// desktop only since 0.2.69) and the per-file menu is on the secondary tap.
  ///
  /// **A missing file still says so.** The size slot becomes 「源文件不可用」 and
  /// the whole line dims, exactly as [FileTile] does it (`unavailable` +
  /// `unavailableLabel`) — a summary is not allowed to be *quieter* than the rows
  /// it replaced. The verdict is the message-level [_sourceWarning], the same one
  /// the full rows use: one genuinely lost attachment makes the whole message's
  /// story false, and 0.2.49 already fixed the trap this must not re-open (our own
  /// Android cache cleanup is **not** news, so a cleaned copy keeps its tick and
  /// its size). A file that is merely **not there yet** is not missing: it keeps
  /// its size and is not dimmed — a `·` is "waiting", 「源文件不可用」 is "lost".
  Widget _checklistLine(
    FileAttachment file,
    ThemeData theme, {
    required bool arrived,
  }) {
    final bool missing = _sourceWarning;
    final Widget line = SizedBox(
      height: kFileChecklistLine,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          SizedBox(
            width: 14,
            child: arrived
                ? const Icon(Icons.check, size: 14, color: statusDeviceOn)
                : Icon(
                    Icons.circle,
                    size: 7,
                    color: theme.colorScheme.outline,
                  ),
          ),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              file.fileName,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(
                fontSize: 13,
                color: arrived
                    ? theme.colorScheme.onSurface
                    : theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          const SizedBox(width: 12),
          Text(
            // Same substitution `FileTile` makes (`file_tile.dart:93`). A file
            // that is still **in flight** is not a missing one: it keeps its size.
            missing ? '源文件不可用' : fileSizeText(file.size),
            style: theme.textTheme.bodySmall?.copyWith(
              fontSize: 12,
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
    // `Opacity 0.6` on a **missing** file, the row that is no longer openable:
    // the same dim FileTile gives it, so a glance at the batch says "that one is
    // gone" without reading the label. A line still waiting its turn is not
    // dimmed — it is coming, not lost.
    final Widget row = missing ? Opacity(opacity: 0.6, child: line) : line;
    final VoidCallback? open = _openAttachment(file);
    if (open == null) {
      return _attachment(file, row);
    }
    return _attachment(
      file,
      GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: open,
        child: row,
      ),
    );
  }

  /// 「已存至 <目录>」 + 「打开目录」, or `null` when there is nothing honest to say
  /// (0.2.68).
  ///
  /// **Where the directory comes from:** the attachment's own recorded
  /// [FileAttachment.localPath], cut at its last separator ([_directoryLabel]).
  /// The bubble never assembles a path — the store is the only thing that knows
  /// where a file landed on this device, and a guessed `Download/lanlink` would
  /// be a lie the moment the user picked another folder (0.2.29).
  ///
  /// **The line is for both surfaces; the button is desktop-only (0.2.69).** On
  /// a phone the button landed on `viewInDownloads` — the *system* 下载 folder,
  /// next to every other app's downloads — which is a worse place than the file
  /// manager the user already has, so it is not drawn there at all. The sentence
  /// 「已存至 <目录>」 stays, because the **path** is the half they act on (it is
  /// what they paste or browse to themselves). See [_openDirectoryButton].
  ///
  /// **And it is drawn only where it can act.** No [AppScope] (a bubble mounted
  /// on its own) or Web ⇒ no button at all — hidden, never drawn dead.
  Widget? _savedFooter(
    BuildContext context,
    ThemeData theme, {
    required bool outgoing,
  }) {
    // ★ 0.2.49's distinction, used for the same reason: a file **we** deleted
    // after a successful send (the Android cache copy) has no directory worth
    // naming and no folder worth opening — 「已存至 /data/user/0/…/cache」 would
    // describe a path that is already gone.
    if (sourceCleanedByUs) {
      return null;
    }
    final String path = _firstLocalPath ?? '';
    if (path.isEmpty) {
      return null;
    }
    final String dir = _directoryLabel(path);
    if (dir.isEmpty) {
      return null;
    }
    // ★ 0.2.69 — **the phone gets the sentence, not the button.** `isMobile` is
    // `platform.isMobile` at every call site (`conversation_thread.dart`,
    // `detail_pane.dart`), so this is the same fact the button used to branch on,
    // decided one level up: on Android the button only ever reached
    // `viewInDownloads`, and dropping the user into the system 下载 folder beside
    // every other app's downloads is worse than letting them find the file where
    // they always do. The path above still names it for them.
    final Widget? button =
        isMobile ? null : _openDirectoryButton(context, path, dir);
    // 12 px green: the file is **on this device**, which is what the tick above
    // claimed and what 「打开目录」 acts on.
    final TextStyle? style = theme.textTheme.bodySmall?.copyWith(
      fontSize: 12,
      color: statusDeviceOn,
      fontWeight: FontWeight.w500,
    );
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Flexible(
          child: Text(
            // An **outgoing** message was not "stored" anywhere — the file is
            // where the user picked it from. Saying 「已存至」 there would claim a
            // write that never happened, so the line names the same path with
            // the honest verb.
            outgoing ? '源文件在 $dir' : '已存至 $dir',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: style,
          ),
        ),
        if (button != null) ...<Widget>[const SizedBox(width: 8), button],
      ],
    );
  }

  /// The 「打开目录」 button, or `null` where the platform has no such action.
  ///
  /// **Desktop only (0.2.69).** The phone used to reach `viewInDownloads` here;
  /// [_savedFooter] now asks [isMobile] first, so the Android branch is gone
  /// rather than left as code no surface can reach.
  ///
  /// * **desktop** — `PlatformPorts.revealInFolder` (`explorer /select,`), the
  ///   same call the attachment menu's 「打开所在位置」 makes; it needs a shell, so
  ///   Web draws nothing;
  /// * **nowhere else** — no button.
  Widget? _openDirectoryButton(
    BuildContext context,
    String path,
    String dir,
  ) {
    final PlatformPorts? platform = _platformOf(context);
    if (platform == null || kIsWeb) {
      return null;
    }
    final ThemeData theme = Theme.of(context);
    // 30 dp tall, 0/12 padding, r10 — the reference card's small button.
    // `shrinkWrap` keeps the 48 dp Material tap box from turning it back into a
    // 48 dp row.
    return SizedBox(
      height: 30,
      child: TextButton(
        onPressed: () =>
            unawaited(_openDirectory(context, platform, path, dir)),
        style: TextButton.styleFrom(
          minimumSize: const Size(0, 30),
          padding: const EdgeInsets.symmetric(horizontal: 12),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          visualDensity: VisualDensity.compact,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
            side: BorderSide(color: dividerColor(theme)),
          ),
        ),
        child: const Text('打开目录', style: TextStyle(fontSize: 12)),
      ),
    );
  }

  /// Opens the folder the file sits in, and **answers** when it cannot.
  ///
  /// The desktop's one division: `revealInFolder` either works or throws, and a
  /// failure copies the readable path first and *then* says so — a "路径已复制"
  /// that beat the clipboard would be a lie the user could catch by pasting. (The
  /// phone's `viewInDownloads` branch left with the button in 0.2.69.)
  Future<void> _openDirectory(
    BuildContext context,
    PlatformPorts platform,
    String path,
    String dir,
  ) async {
    // Captured before the first `await` (the rule this file already follows).
    final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);
    try {
      await platform.revealInFolder(path);
    } on Object {
      await Clipboard.setData(ClipboardData(text: dir));
      showTransientNoticeOn(
        messenger,
        '这个系统没有能打开文件夹的应用，路径已复制到剪贴板',
        bottomInset: kComposerNoticeInset,
      );
    }
  }

  /// The wired platform, or `null` when this bubble is mounted outside an
  /// [AppScope] — every widget test that builds a bare bubble, and any future
  /// single-message surface. `null` simply means "no folder button": the bubble
  /// still renders, it just cannot claim a capability nobody wired.
  PlatformPorts? _platformOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<AppScope>()?.deps.platform;

  /// The first attachment that knows where it is on this device.
  String? get _firstLocalPath {
    for (final FileAttachment file in files) {
      final String? path = file.localPath;
      if (path != null && path.isNotEmpty) {
        return path;
      }
    }
    return null;
  }

  /// The folder a file sits in, read off its **own** path (0.2.68).
  ///
  /// A phone's landed path is absolute
  /// (`/storage/emulated/0/Download/lanlink/x.pdf`) and the absolute form says
  /// nothing a person can act on, so the part from `Download/` down is shown —
  /// that is the string a file manager displays and the one the settings page
  /// names. A desktop path keeps its drive letter: there `C:\Users\…` **is** the
  /// address, and trimming it would hide which disk the file is on.
  String _directoryLabel(String path) {
    final int forward = path.lastIndexOf('/');
    final int backward = path.lastIndexOf(r'\');
    final int cut = forward > backward ? forward : backward;
    final String dir = cut > 0 ? path.substring(0, cut) : path;
    final Match? downloads = RegExp(r'Download[\\/]').firstMatch(dir);
    if (downloads == null) {
      return dir;
    }
    return dir.substring(downloads.start).replaceAll(r'\', '/');
  }

  /// The inline progress strip, or `null` when nothing is in flight.
  ///
  /// [singleFile] is the card's shape, not the strip's preference: a **one-file,
  /// non-media** card gets the reference layout of 0.2.70 (`传输中 · 速度 · 剩余 N
  /// 秒 · 42% · ●●●`) because that card has exactly one transfer to describe; a
  /// batch keeps the aggregate `已传 / 总量 · NN%` line, where a per-file speed
  /// would be a number nobody can attribute to a file.
  Widget? _progressBar() {
    final TransferProgress? current = progress;
    if (current == null || message.status != MessageStatus.transferring) {
      return null;
    }
    final bool incoming = message.direction == MessageDirection.incoming;
    final bool singleFile = files.length == 1 &&
        message.kind != MessageKind.text &&
        !_isSingleMedia();
    return _ProgressBar(
      progress: current,
      clock: clock,
      ordinal: progressOrdinal,
      singleFile: singleFile,
      incoming: incoming,
      statusLabelOverride: statusLabelOverride,
      detailOverride: progressDetailOverride,
      bytesPerSecondOverride: progressBytesPerSecond,
      indeterminate: progressIndeterminate,
    );
  }

  Widget? _footer(BuildContext context, {required bool showStatus}) {
    final bool outgoing = message.direction == MessageDirection.outgoing;
    final Widget? marker = _marker(context);
    final Widget? actions = _actions();
    final List<Widget> rows = <Widget>[
      if (showStatus || marker != null)
        Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            if (showStatus)
                    StatusChip(
                      status: message.status,
                      labelOverride: statusLabelOverride,
                    ),
            if (marker != null) ...<Widget>[
              if (showStatus) const SizedBox(width: 6),
              marker,
            ],
          ],
        ),
    ];
    if (actions != null) {
      rows.add(actions);
    }
    if (rows.isEmpty) {
      // Nothing to say (a delivered message with no actions) — the caller then
      // draws no footer at all, instead of an empty row plus its 6px gap.
      return null;
    }
    // ★ 0.2.47 — **this is what used to stretch the phone bubble.** `Align` with no
    // `widthFactor` is as wide as its parent allows, so inside the card's `Column`
    // it made the whole bubble take the full width **whenever a footer existed**.
    // On a phone the footer exists only on the *newest* message (`docs/19` §9-A
    // shows 已完成 on the last bubble) and on anything not `done` — so the same
    // sentence was 449.28 wide as the last message and 38.25 wide one second later
    // when the next message arrived. That is the user's "我发的第一个文字消息会让气泡
    // 变得很长".
    //
    // The footer is a *remark under the content*, never a width constraint: it now
    // shrink-wraps and the card's own Column aligns it (see above), so every kind of
    // bubble — text, file row, folder card — measures the same at both positions.
    // The desktop never had this bug because its footer is the `below` row outside
    // the card; `message_bubble_footer_width_test.dart` pins both surfaces.
    return Column(
      crossAxisAlignment:
          outgoing ? CrossAxisAlignment.end : CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: rows,
    );
  }

  Widget? _marker(BuildContext context) {
    // 0.2.49 — **the reported bug was here.** This used to be
    // `if (sourceUnavailable)`, i.e. the bare disk fact, unconditionally: every
    // file a successful Android send had just cleaned up wore a red broken-link
    // icon beside 「已完成」. [_sourceWarning] subtracts only *our own* cleanup —
    // a file the user deleted or moved (the desktop case) still gets the icon.
    if (_sourceWarning) {
      return Icon(
        Icons.link_off,
        size: 16,
        color: Theme.of(context).colorScheme.error,
      );
    }
    if (message.status == MessageStatus.failed ||
        message.status == MessageStatus.rejected) {
      // The status palette keeps failed (red) and rejected (amber) distinct.
      return Icon(Icons.close, size: 16, color: statusColor(message.status));
    }
    return null;
  }

  Widget? _actions() {
    final bool outgoing = message.direction == MessageDirection.outgoing;
    final MessageStatus status = message.status;
    // Outgoing messages can be canceled in any of the three cancelable states;
    // live incoming receiving bubbles can also be canceled while transferring
    // when the caller wires [onCancel] (hidden during final storage save).
    final bool cancelable = (outgoing && kCancelableStatuses.contains(status)) ||
        (!outgoing && status == MessageStatus.transferring);
    // ★ 0.2.49 — **the button is drawn only for the two states that can act on
    // it.** 0.2.48 added `|| sourceUnavailable` here, i.e. the bare disk fact, and
    // that fact is true on **every completed Android send** (its cache copy has
    // just been cleaned up) — so every delivered file grew a 「重新发送」 it could
    // never use. `_sourceWarning` would have narrowed that to "genuinely lost
    // files", but the narrowing is not enough: `ConversationController.canResend`
    // refuses anything that is not `failed` / `canceled`, so on a **`done`** row
    // this button has exactly one destiny — permanently grey. A control that can
    // never be pressed is the thing this project keeps deleting (docs/18 §8.2), and
    // the row already says 「源文件不可用」 next to a red mark; a dead button adds
    // nothing but a thing to tap that does not answer.
    //
    // So: no `|| _sourceWarning`. The mark still reports the loss (that is
    // [_sourceWarning]'s other three readers), the button simply is not offered
    // where it could not work.
    final bool resendable = outgoing &&
        (status == MessageStatus.failed || status == MessageStatus.canceled);
    final VoidCallback? cancel = onCancel;
    final VoidCallback? resend = onResend;
    // A ≥44px hit target (M5c §5): the actions are reached for in a hurry, and a
    // missed tap on 重新发送 is exactly when it hurts.
    final ButtonStyle actionStyle =
        TextButton.styleFrom(minimumSize: const Size(44, 44));
    final List<Widget> buttons = <Widget>[
      // A `failed` / `canceled` row whose source is provably gone cannot be
      // re-sent **this moment**, so the button is drawn **disabled** rather than
      // hidden: the row above already says 源文件不可用, and hiding it would leave
      // the user guessing whether he mis-tapped. The authority on "can this be
      // re-sent" stays `canResend` (it re-`exists` every path, so restoring the
      // file re-enables it); this is only the synchronous face of the same answer,
      // which a `build` cannot await.
      if (resendable && resend != null)
        TextButton(
          style: actionStyle,
          onPressed: _sourceWarning ? null : resend,
          child: const Text('重新发送'),
        ),
      if (cancelable && cancel != null)
        TextButton(
          style: actionStyle,
          onPressed: cancel,
          child: const Text('取消'),
        ),
    ];
    if (buttons.isEmpty) {
      return null;
    }
    return Row(mainAxisSize: MainAxisSize.min, children: buttons);
  }
}

/// Copies a **whole text message** to the clipboard and says so (0.2.31).
///
/// This is what the 「复制」button under a text bubble runs ([onCopyText]). It is
/// the surviving half of 0.2.27's `showMessageTextMenu`: the *menu* is gone —
/// that gesture now belongs to the selection layer, where 复制 means "copy the
/// range I just dragged" — but the two rules that menu got right are kept
/// verbatim, because they are about the clipboard, not about the gesture:
///
/// * **what is copied is the message body, exactly** — no time, no status, no
///   quotation marks, no trailing decoration. The user asked to get his own words
///   out of the app; anything else would have to be deleted again by hand;
/// * the clipboard write is `await`ed **before** the confirmation appears: a
///   toast that says 已复制 while the clipboard is still empty is a lie the user
///   can catch by pasting (the same rule `attachment_menu.dart` follows).
Future<void> copyMessageText(
  BuildContext context, {
  required String text,
}) async {
  // A text message with an empty body (only reachable through a hand-built
  // model — the composer refuses to send one) has nothing to offer.
  if (text.isEmpty) {
    return;
  }
  // Captured before the first `await`: the button can outlive this frame, and
  // `ScaffoldMessenger.of(context)` after it may run on a dead element.
  final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);
  await Clipboard.setData(ClipboardData(text: text));
  // 0.2.36: a floating 2 s notice that clears the composer (see `ui/notices.dart`).
  showTransientNoticeOn(messenger, '已复制', bottomInset: kComposerNoticeInset);
}

/// The inline `bytes_done / bytes_total` bar shown while transferring.
///
/// **One bar per message, whatever the number of attachments (0.2.49).** The
/// numbers it draws are the message's aggregate
/// (`selectors.dart::MessageTransferProgress`), and [ordinal] adds 「第 k/N 个」
/// in front of them — the batch's position, which is the only signal that keeps
/// moving when a single huge file pins the percentage.
///
/// The bar is always determinate ([TransferProgress.bytesTotal] `> 0`), so it
/// never spins forever and never blocks `pumpAndSettle`; an unknown total
/// ([TransferProgress.bytesTotal] `<= 0`) renders the byte label without a bar.
///
/// When the total is known the label also carries the **percentage** (A4-1 /
/// M5 §3.6 / W1): `已传 / 总量 · NN%`. This is a **pure addition** on the shared
/// label — the screenshot/desktop rendering gains the suffix and the `total <=
/// 0` downgrade below is untouched, so no existing label behaviour changes.
///
/// **0.2.25 — the remaining time.** Asked "要不要等？", a percentage has no
/// answer, so the same line gains `剩 3 分 20 秒` after the percentage. It is a
/// `StatefulWidget` for exactly one reason: a rate needs a *history*, and this
/// widget is where the successive [progress] values arrive. It owns a
/// [RemainingTimeEstimator] and feeds it one sample per build — **no timer** is
/// created here (the progress updates themselves are already throttled by the
/// controller's 1 Hz poll; a second clock would only be a second thing to leak,
/// which this project has already paid for once).
///
/// The estimate is `null` — and therefore invisible — whenever the estimator
/// says it has nothing honest to say: less than
/// [kRemainingTimeMinSpan] of history, a stalled link, an unknown total, or an
/// absurd projection. Nothing is drawn then, not a placeholder and not `∞`.
class _ProgressBar extends StatefulWidget {
  const _ProgressBar({
    required this.progress,
    required this.clock,
    this.ordinal,
    this.singleFile = false,
    this.incoming = false,
    this.statusLabelOverride,
    this.detailOverride,
    this.bytesPerSecondOverride,
    this.indeterminate = false,
  });

  final TransferProgress progress;

  /// Where each sample's timestamp comes from (see [MessageBubble.clock]).
  final Clock clock;

  /// 「第 k/N 个」, or `null` (see [MessageBubble.progressOrdinal]).
  ///
  /// Passed in, never derived here: the bar sees one aggregate number and cannot
  /// know how many files a batch has.
  final String? ordinal;

  /// Whether this strip describes **one** non-media file (0.2.70).
  ///
  /// See [MessageBubble._progressBar] for why the shape of the message, and not
  /// this widget, decides it.
  final bool singleFile;

  /// Whether this strip describes a live incoming receive bubble.
  final bool incoming;

  /// Optional stage label overriding `传输中` (e.g. `正在接收` / `正在校验…` / `正在保存…`).
  final String? statusLabelOverride;

  /// Optional batch detail override (e.g. `第 2/8 个 · video.mp4`).
  final String? detailOverride;

  /// Optional live throughput in bytes/sec from the inbound stream.
  final double? bytesPerSecondOverride;

  /// Whether to draw a bounded indeterminate bar when `bytesTotal <= 0`.
  final bool indeterminate;

  @override
  State<_ProgressBar> createState() => _ProgressBarState();
}

class _ProgressBarState extends State<_ProgressBar> {
  /// One estimator per mounted progress bar, i.e. per in-flight transfer. It
  /// resets itself when the byte counter restarts (a retry), so a new attempt
  /// never inherits the previous one's rate.
  final RemainingTimeEstimator _estimator = RemainingTimeEstimator();

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final int total = widget.progress.bytesTotal;
    final int done = widget.progress.bytesDone;
    if (widget.incoming) {
      return _inboundContent(theme, total: total, done: done);
    }
    // `total > 0` → `已传 / 总量 · NN%` (clamped to 0..100, floored). `total <=
    // 0` keeps the existing "already-sent bytes only" label — never a fake
    // percentage, never a `-1 B` (A4-2).
    final String label = total > 0
        ? '${fileSizeText(done)} / ${fileSizeText(total)}'
            ' · ${(done / total * 100).clamp(0, 100).floor()}%'
        : fileSizeText(done);
    // Sampled **in build** on purpose: every rebuild is a new observation of
    // `bytes_done`, and that is exactly the history the rate needs. It is not
    // new state to react to, so no `setState` is involved. `_estimate` runs
    // first because it is also what **records** the sample the rate is read
    // from (`rateBytesPerSecond` measures the same trailing window).
    final Duration? remaining = _estimate(total);
    final double? rate = _estimator.rateBytesPerSecond;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        if (total > 0)
          OverhopTransferProgressBar(
            value: (done / total).clamp(0.0, 1.0).toDouble(),
          ),
        const SizedBox(height: 6),
        // ★ 0.2.70 — **a one-file card's strip is the reference three-segment
        // row** (`传输中 · 1.2 MB/s · 剩余 8 秒 · 42% ●●●`). Only with a known
        // total: without one there is no percentage and no ETA, so the old
        // bytes-only line is the honest thing to draw.
        if (widget.singleFile && total > 0)
          _singleFileRow(
            theme,
            total: total,
            done: done,
            remaining: remaining,
            rate: rate,
          )
        // A **batch** keeps the aggregate read-out. `Wrap`, not `Row`: on a
        // 320 dp phone the pair is wider than the bubble, and a `Row` would
        // overflow instead of dropping the ETA to a second line. Same
        // `bodySmall` size, muted colour, so it reads as a remark on the
        // numbers rather than as another number competing with them.
        else
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            children: <Widget>[
              // ★ 0.2.49 — 「第 2/5 个」 leads the line, because it is the answer to
              // *"is this still going?"* and the numbers after it are the answer to
              // *"how much longer?"*. Slightly heavier than the bytes: the batch
              // position is the moving part, the percentage is the slow one. Absent
              // for a one-file message and for a batch with nothing in flight, so a
              // lone bubble's line is exactly what it was.
              if (widget.ordinal != null)
                Text(
                  widget.ordinal!,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              Text(
                label,
                style: theme.textTheme.bodySmall?.copyWith(
                  fontFeatures: const <FontFeature>[
                    FontFeature.tabularFigures(),
                  ],
                ),
              ),
              if (remaining != null)
                Text(
                  remainingTimeText(remaining),
                  style: theme.textTheme.bodySmall
                      ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                ),
            ],
          ),
      ],
    );
  }

  /// The reference card's in-flight row for **one** file (0.2.70):
  /// `传输中` · `速度 · 剩余 N 秒` · `42%` · three dots.
  ///
  /// **Every segment degrades independently.** The middle one is built by
  /// [_speedAndRemainingText] and simply vanishes when the estimator has nothing
  /// honest to say — no `0 MB/s`, no `剩余 0 秒`. The dots are static: three dots
  /// at 1.0 / 0.6 / 0.3 is the mock's "working" mark, and *animating* it would be
  /// an unbounded animation in a `pumpAndSettle` project for no information the
  /// percentage does not already carry.
  ///
  /// **`Wrap`, not `Row` — and that is the 320 dp fix, not a style choice.** The
  /// middle segment is up to `1.0 MB/s · 剩余 16 分 30 秒` (~285 dp at
  /// `bodySmall`); a shrink-wrapping `Row` pushes the percentage off the card and
  /// a stretched one squeezes the ETA into `剩余 16 …` — i.e. it cuts the one
  /// number the row exists for. A [Wrap] lets the segments that do not fit drop
  /// to the next run **at the card's full width**, where the ETA wraps as text
  /// instead of being ellipsised, which is the same rule the old aggregate line
  /// followed (`320 dp: wraps instead of overflowing`). On a wide card all four
  /// fit in one run and read left→right in the mock's order.
  Widget _singleFileRow(
    ThemeData theme, {
    required int total,
    required int done,
    required Duration? remaining,
    required double? rate,
  }) {
    final TextStyle? muted = theme.textTheme.bodySmall
        ?.copyWith(color: theme.colorScheme.onSurfaceVariant);
    final String? meta = _speedAndRemainingText(remaining, rate);
    return Wrap(
      spacing: 10,
      runSpacing: 2,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: <Widget>[
        Text(
          statusText(MessageStatus.transferring),
          style: muted?.copyWith(fontWeight: FontWeight.w600),
        ),
        if (meta != null) Text(meta, style: muted),
        Text(
          '${(done / total * 100).clamp(0, 100).floor()}%',
          // One step up from the two muted labels beside it, and heavier: this is
          // the number the user checks twice.
          style: theme.textTheme.bodySmall?.copyWith(
            fontSize: 14,
            fontWeight: FontWeight.w700,
            fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
          ),
        ),
        const _InFlightDots(),
      ],
    );
  }

  /// `<速度> · 剩余 <N> 秒`, or whichever half is honest, or `null`.
  ///
  /// The speed is [RemainingTimeEstimator.rateBytesPerSecond] — the *measured*
  /// window rate, not `done / elapsed` recomputed here (that would be a second
  /// estimator with different numbers for the same second). The remaining time is
  /// the value [RemainingTimeEstimator.addSample] just returned, i.e. exactly
  /// what the batch strip prints, worded to fit this row (`剩余 8 秒`).
  String? _speedAndRemainingText(Duration? remaining, double? rate) {
    final String? speed =
        (rate != null && rate > 0) ? '${fileSizeText(rate.round())}/s' : null;
    final String? left = _remainingText(remaining);
    if (speed == null) {
      return left;
    }
    return left == null ? speed : '$speed · $left';
  }

  /// [remaining] as this row words it: `剩余 8 秒` / `即将完成`, and the shared
  /// minute / hour shapes from [remainingTimeText] past a minute.
  String? _remainingText(Duration? remaining) {
    if (remaining == null) {
      return null;
    }
    final int seconds = remaining.inSeconds;
    if (seconds <= 1) {
      return '即将完成';
    }
    if (seconds < 60) {
      return '剩余 $seconds 秒';
    }
    return remainingTimeText(remaining).replaceFirst('剩 ', '剩余 ');
  }

  /// The remaining-time estimate for the current [TransferProgress], or `null`.
  ///
  /// The timestamp is read here — once per build — and handed to the estimator
  /// with the byte counter; the estimator itself never looks at a clock.
  Duration? _estimate(int total) {
    if (total <= 0) {
      return null;
    }
    return _estimator.addSample(
      bytesDone: widget.progress.bytesDone,
      at: widget.clock.nowUtc(),
      bytesTotal: total,
    );
  }

  /// Dedicated live receiving progress layout for incoming `transferring`
  /// bubbles: stage header + determinate/indeterminate bar + bytes + speed + ETA
  /// + optional multi-file/folder detail.
  Widget _inboundContent(
    ThemeData theme, {
    required int total,
    required int done,
  }) {
    final String stageLabel = widget.statusLabelOverride ?? '正在接收';
    final int? percent =
        total > 0 ? (done / total * 100).clamp(0, 100).floor() : null;
    final Duration? estimatedRemaining = _estimate(total);
    final double? liveRate =
        (widget.bytesPerSecondOverride != null &&
                widget.bytesPerSecondOverride! > 0)
            ? widget.bytesPerSecondOverride
            : _estimator.rateBytesPerSecond;
    final String? speedLabel =
        liveRate != null ? transferSpeedText(liveRate) : null;
    Duration? eta = estimatedRemaining;
    if (liveRate != null && liveRate > 0 && total > done) {
      final double secs = (total - done) / liveRate;
      if (secs.isFinite && secs >= 0 && secs <= 86400) {
        eta = Duration(seconds: secs.round());
      }
    }
    final TextStyle? muted = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
      fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
    );
    final String bytesLabel = total > 0
        ? '${fileSizeText(done)} / ${fileSizeText(total)}'
        : '已接收 ${fileSizeText(done)}';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text(
              stageLabel,
              style: theme.textTheme.labelSmall?.copyWith(
                color: readableAccent(theme),
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(width: 6),
            const _InFlightDots(),
            if (percent != null) ...<Widget>[
              const SizedBox(width: 8),
              Text(
                '$percent%',
                style: theme.textTheme.bodySmall?.copyWith(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w700,
                  fontFeatures: const <FontFeature>[
                    FontFeature.tabularFigures(),
                  ],
                ),
              ),
            ],
          ],
        ),
        const SizedBox(height: 6),
        if (total > 0)
          OverhopTransferProgressBar(
            value: (done / total).clamp(0.0, 1.0).toDouble(),
          )
        else if (widget.indeterminate)
          _IndeterminateTransferBar(bytesDone: done),
        const SizedBox(height: 6),
        Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 8,
          runSpacing: 2,
          children: <Widget>[
            if (widget.detailOverride != null)
              Text(
                widget.detailOverride!,
                style: muted?.copyWith(fontWeight: FontWeight.w600),
              ),
            Text(bytesLabel, style: muted),
            if (speedLabel != null) Text(speedLabel, style: muted),
            if (eta != null) Text(remainingTimeText(eta), style: muted),
          ],
        ),
      ],
    );
  }
}

/// Strictly bounded indeterminate bar for unknown-total inbound transfers.
///
/// Glides its highlight pill smoothly via [TweenAnimationBuilder] as [bytesDone]
/// advances, settling cleanly so widget tests using `pumpAndSettle` never hang.
class _IndeterminateTransferBar extends StatelessWidget {
  const _IndeterminateTransferBar({required this.bytesDone});

  final int bytesDone;

  @override
  Widget build(BuildContext context) {
    final Color primary = Theme.of(context).colorScheme.primary;
    final double phase = ((bytesDone ~/ (64 * 1024)) % 10) / 10.0;
    final double alignX = -1.0 + 2.0 * phase;
    return ClipRRect(
      key: const ValueKey<String>('inbound-indeterminate-bar'),
      borderRadius: BorderRadius.circular(6),
      child: Container(
        height: 6,
        width: double.infinity,
        color: primary.withValues(alpha: 0.14),
        child: TweenAnimationBuilder<double>(
          tween: Tween<double>(end: alignX),
          duration: const Duration(milliseconds: 220),
          curve: kCurveOutExpo,
          builder: (BuildContext context, double x, Widget? child) {
            return Align(
              alignment: Alignment(x, 0),
              child: child,
            );
          },
          child: FractionallySizedBox(
            widthFactor: 0.35,
            heightFactor: 1,
            child: DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(6),
                gradient: LinearGradient(
                  colors: <Color>[
                    primary.withValues(alpha: 0.45),
                    primary,
                    primary.withValues(alpha: 0.45),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Turns "press, then move" on one attachment into **one** drag-out request
/// (0.2.45).
///
/// Three properties, and each one is the answer to a real failure:
///
/// Three static dots — the reference card's「进行中」mark (0.2.70).
///
/// **Static on purpose.** The three dots at 1.0 / 0.6 / 0.3 are a *state* mark
/// (this transfer is live), not a spinner: the percentage beside them already
/// moves, and a `repeat()`ing opacity would be the one unbounded animation in a
/// project whose tests use `pumpAndSettle` — the exact failure mode this codebase
/// has already paid for. The pill is `primary` at 10 %, the dots the same colour
/// at the three alphas.
class _InFlightDots extends StatelessWidget {
  const _InFlightDots();

  /// The opacity of each 4 dp dot, left to right.
  static const List<double> _alphas = <double>[1.0, 0.6, 0.3];

  @override
  Widget build(BuildContext context) {
    final Color primary = Theme.of(context).colorScheme.primary;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 5),
      decoration: BoxDecoration(
        color: primary.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(9),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          for (int i = 0; i < _alphas.length; i++) ...<Widget>[
            if (i > 0) const SizedBox(width: 3),
            Container(
              width: 4,
              height: 4,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: primary.withValues(alpha: _alphas[i]),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// The **semi-transparent disc** a media ring is drawn on: `0x7A000000`, a
/// perfect circle, with the percentage centred inside the ring (0.2.73).
///
/// It replaces the 0.2.70 full-bleed scrim — see
/// [_MessageBubbleState._withTransferOverlay] for why the *disc* is the shape the
/// review settled on (`UI`: *"不是整块缩略图压暗，而是正中一个 44×44 的半透明暗
/// 底圆，环画在这个圆里"*).
///
/// **No `×`.** The centre would take "percentage or cancel"; this app has no
/// cancel-transfer port, so a `×` would be a control that is a lie. Only the
/// number is drawn.
///
/// **The number never outgrows the disc.** [percentFontSize] is the *requested*
/// size (12 on a hero thumbnail, 10 in the grid) and is capped at 12 — and the
/// [Text] sits in a [FittedBox] with a padding proportional to the disc, so a
/// large `textScaler` shrinks it back instead of painting over the ring. On a
/// 32 dp cell the inner chord is `32 − 2 × 2.5 ≈ 27 dp`, and `100%` at 10 px is
/// ~23 dp wide: it fits with ~2 dp of air on each side. That is the answer to
/// "does the percentage crowd a 32 cell" — at the hero's 12 px it would touch the
/// ring, at 10 px it does not, so the grid simply asks for 10.
class _TransferRingBadge extends StatelessWidget {
  const _TransferRingBadge({
    super.key,
    required this.value,
    required this.diameter,
    required this.strokeWidth,
    required this.percentFontSize,
  });

  /// Progress in `[0.0, 1.0]`.
  final double value;

  /// Disc (and ring) diameter: 44 on a hero thumbnail, 32 in the grid.
  final double diameter;

  /// Arc thickness: 3 on a hero thumbnail, 2.5 in the grid.
  final double strokeWidth;

  /// Type size for the percentage, **capped at 12** regardless of [diameter].
  final double percentFontSize;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: diameter,
      height: diameter,
      decoration: const BoxDecoration(
        color: kMediaRingBadgeFill,
        shape: BoxShape.circle,
      ),
      child: Stack(
        alignment: Alignment.center,
        children: <Widget>[
          // The ring fills the disc: `_RingPainter` insets by half a stroke, so
          // the arc rides *inside* the circle's edge instead of being clipped by
          // it.
          Positioned.fill(
            child: _RingProgress(
              value: value,
              diameter: diameter,
              strokeWidth: strokeWidth,
            ),
          ),
          Padding(
            // 16 % of the diameter is the ring's own footprint plus a hair, so
            // the type is kept inside the arc at every size.
            padding: EdgeInsets.symmetric(horizontal: diameter * 0.16),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                '${(value * 100).floor()}%',
                maxLines: 1,
                softWrap: false,
                style: TextStyle(
                  color: Colors.white,
                  fontSize: percentFontSize > 12 ? 12 : percentFontSize,
                  fontWeight: FontWeight.w600,
                  height: 1,
                  // Tabular so `8%` → `18%` → `100%` does not jitter the number
                  // inside a fixed 44 dp disc.
                  fontFeatures: const <FontFeature>[
                    FontFeature.tabularFigures(),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// A **determinate** progress ring, starting at 12 o'clock and sweeping
/// clockwise (0.2.70).
///
/// It is a [CustomPaint] over [value] rather than a `CircularProgressIndicator`
/// for one reason: a progress indicator without a value owns a repeating
/// `AnimationController`, and a *determinate* one still brings that machinery into
/// the tree. Here the arc is a pure function of the number the transfer reported
/// — nothing ticks, nothing repeats, and `pumpAndSettle` always returns.
///
/// Two placements, one widget (0.2.73): [color] is white on a media badge
/// (over a dark disc) and the theme's `primary` on a file row (over a card
/// surface, where white would vanish).
class _RingProgress extends StatelessWidget {
  const _RingProgress({
    super.key,
    required this.value,
    required this.diameter,
    required this.strokeWidth,
    this.color = Colors.white,
    Color? trackColor,
  }) : _trackColor = trackColor;

  /// Progress in `[0.0, 1.0]`.
  final double value;

  /// Outer diameter in logical pixels (44 / 32 on a media badge, 26 on a file
  /// row's icon).
  final double diameter;

  /// Arc thickness (3 / 2.5 / 2.5).
  final double strokeWidth;

  /// Arc colour; the track is [trackColor] if given, else this at 30 %.
  final Color color;

  final Color? _trackColor;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: diameter,
      height: diameter,
      child: CustomPaint(
        painter: _RingPainter(
          value: value,
          strokeWidth: strokeWidth,
          color: color,
          trackColor: _trackColor ?? color.withValues(alpha: 0.30),
        ),
      ),
    );
  }
}

class _RingPainter extends CustomPainter {
  const _RingPainter({
    required this.value,
    required this.strokeWidth,
    required this.color,
    required this.trackColor,
  });

  final double value;
  final double strokeWidth;
  final Color color;
  final Color trackColor;

  @override
  void paint(Canvas canvas, Size size) {
    final Offset center = size.center(Offset.zero);
    final double radius = (size.shortestSide - strokeWidth) / 2;
    final Paint track = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round
      ..color = trackColor;
    final Paint fill = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round
      ..color = color;
    canvas.drawCircle(center, radius, track);
    final double sweep = 2 * math.pi * value.clamp(0.0, 1.0).toDouble();
    if (sweep > 0) {
      // −90° is 12 o'clock in canvas coordinates (`drawArc` measures from
      // 3 o'clock, with y increasing downwards); a positive sweep therefore runs
      // clockwise from the top.
      canvas.drawArc(
        Rect.fromCircle(center: center, radius: radius),
        -math.pi / 2,
        sweep,
        false,
        fill,
      );
    }
  }

  @override
  bool shouldRepaint(_RingPainter oldDelegate) =>
      oldDelegate.value != value ||
      oldDelegate.strokeWidth != strokeWidth ||
      oldDelegate.color != color ||
      oldDelegate.trackColor != trackColor;
}
