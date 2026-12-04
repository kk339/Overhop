/// The middle-pane conversation row (design §1.3 / K4 — rewritten and renamed
/// from the old `device_card.dart`).
///
/// One merged [PeerDevice] per line: a circular kind icon, the alias in **bold**,
/// the `[类型] 文件名` summary in gray, and the last-activity time on the right.
///
/// **Two selection looks, deliberately (docs/18d §1):**
/// * the **phone card** (`carded`) keeps what it always had — the brand-tinted
///   full-bleed fill plus a 2px brand bar;
/// * the **wide / compact** row paints an **inset rounded block** instead — the
///   reference's selected row is 342 x 69 image px inset 9 on each side of a
///   360-wide column (docs/18b §2b / §6.2), so the block does *not* span the
///   pane, and the reference has **no** 2px bar.
/// The two branches are gated rather than split so the phone's widget tree stays
/// byte-for-byte what it was.
///
/// The `[类型]` prefix reuses `ui/format.dart::fileSummaryPrefix` (itself derived
/// from `domain/selectors.dart::classifyFile`), so there is no second file-type
/// table. A multi-file preview (the store produces `"N files"`) carries a
/// tooltip so the known precision limit is never read as a bug (PRD §8-G2-34/35).
///
/// **Right click (0.2.75).** A caller may hand the row a context menu through
/// the optional `onSecondaryTapDown`; a caller that passes nothing gets the
/// exact tree and behaviour it had before (the phone's `carded` rows, and every
/// call site that has not asked for a menu).
///
/// **Layering (design §9.6):** imports only `package:flutter/**`, this package's
/// `domain/**` and sibling `ui/**` — never `dart:io` / `dart:ffi` /
/// `lanlink_core` / `lanlink_store`.
library;

import 'package:flutter/material.dart';

import '../../domain/models.dart';
import '../format.dart';
import '../scope.dart';
import '../theme.dart';
import 'oink_widgets.dart';
import 'press_scale.dart';

/// The icon for a [DeviceKind], hoisted from the old `device_card._iconForKind`
/// (design K4) so a device kind becomes pixels in exactly one place.
///
/// **0.2.66 (Oink parity, spec §2-A):** outline glyphs only — the filled set
/// (`smartphone` / `desktop_windows`) read heavier than the reference's
/// hairline device marks. The three kinds the prototype actually draws are
/// pinned by the spec (`laptop_mac_outlined` / `desktop_windows_outlined` /
/// `smartphone_outlined`); the rest take their outline twins so one row can
/// never mix a filled icon with an outline one.
IconData deviceKindIcon(DeviceKind kind) => switch (kind) {
      DeviceKind.mobile => Icons.smartphone_outlined,
      DeviceKind.desktop => Icons.desktop_windows_outlined,
      DeviceKind.web => Icons.language_outlined,
      DeviceKind.headless => Icons.terminal_outlined,
      DeviceKind.server => Icons.dns_outlined,
      DeviceKind.unknown => Icons.devices_other_outlined,
    };

/// The glyph for a laptop-shaped peer — the spec's third device mark. Kept
/// beside [deviceKindIcon] so a future `DeviceKind` can pick it without a
/// second icon table growing somewhere else.
const IconData kLaptopOutlineIcon = Icons.laptop_mac_outlined;

/// A single middle-pane conversation row (device / session merged view).
class DeviceRow extends StatelessWidget {
  /// Creates a conversation row.
  ///
  /// [onTap] selects the row (the caller wires it to
  /// `ShellController.selectPeer`); `null` renders a non-interactive row.
  const DeviceRow({
    super.key,
    required this.device,
    this.selected = false,
    this.onTap,
    this.onSecondaryTapDown,
    this.carded = false,
  });

  /// The merged device view to render.
  final PeerDevice device;

  /// Whether this row is the shell's current selection.
  final bool selected;

  /// Called when the row is tapped, or `null`.
  final VoidCallback? onTap;

  /// Called when the row is **right-clicked** (a mouse's secondary button),
  /// carrying the cursor position the caller's context menu opens at — or
  /// `null`, which leaves this row's widget tree **exactly** what it was.
  ///
  /// **Why a `TapDownDetails` callback and not `InkWell.onSecondaryTap`:**
  /// `showFastMenu` positions the menu at the pointer, and `onSecondaryTap`
  /// hands over no coordinate at all (`device_profile.dart` takes the same
  /// route for the same reason).
  ///
  /// **`null` is the default and it is load-bearing.** The phone's `carded`
  /// rows and the wide-screen baseline pass nothing, and with nothing to handle
  /// no `GestureDetector` is inserted — a phone has no secondary button (its ⋮
  /// is the entry to the same action), and the desktop column's tree has to stay
  /// byte-for-byte what it was for every caller that does not ask for a menu.
  final void Function(TapDownDetails)? onSecondaryTapDown;

  /// Draw the row as a **card** (docs/18 §2.1) — the phone home list's look:
  /// a rounded [kCardSurface] surface of its own at [kCardHeight], inset by
  /// [kListRowPadding], with the air between cards owned by the list
  /// ([kCardGap]) instead of an inter-row hairline.
  ///
  /// **Defaults to `false`, and on `false` this widget's tree is exactly what it
  /// was** — the wide / compact rendering must stay byte-for-byte identical
  /// (docs/18 §2.0), which the wide-screen baseline in
  /// `test/widget/responsive_test.dart` enforces line by line.
  final bool carded;

  /// Summary shown for a device that has never transferred anything (A2-4).
  static const String neverTransferred = '尚未传输过';

  /// Note shown for a device whose `lastPort == 0` (PRD E6 / C11).
  static const String notReceivable = '对方当前不可接收';

  /// Tooltip shown on a multi-file summary line (PRD §8-G2-34/35).
  static const String multiFileTooltip = '多文件消息仅显示数量';

  /// Matches the store's multi-file preview (`"N files"`).
  ///
  /// The count is captured (0.2.68): [_cardSummary] prints it as `N 个文件`.
  /// `hasMatch` is unaffected by the group, so the tooltip check below is the
  /// same judgement it always was.
  static final RegExp _multiFile = RegExp(r'^(\d+)\s+files$');

  /// Fixed row height: a 40px leading icon plus 8px above and below (design
  /// §6.2 — every list row is a fixed height, so the text never wraps).
  static const double _rowHeight = kListIconDiameter + 16;

  /// Wraps the **whole row** in the right-click detector, or returns it
  /// untouched when [onSecondaryTapDown] is `null`.
  ///
  /// It wraps the branch's outermost box (not the inner [body]) on purpose: the
  /// desktop row's side inset ([kNavItemInset]) and its selection bar
  /// ([kSelectionBarWidth]) are part of the row a user aims at, and a detector
  /// *inside* them would leave those strips dead. The returned widget is the
  /// identical `row` when the callback is `null`, so a caller that wants no menu
  /// gets the old tree — not an extra `GestureDetector` with nothing on it.
  ///
  /// `HitTestBehavior.opaque` is the shape `device_profile.dart` uses: the row's
  /// content does not fill every pixel of its box, and under the default
  /// `deferToChild` a right-click in a blank strip would fall through to the
  /// list behind it — a row that looks right-clickable and is not.
  ///
  /// The detector registers **only** `onSecondaryTapDown`. A left click still
  /// belongs to the `InkWell` inside: `TapGestureRecognizer` rejects a primary
  /// pointer when the recognizer has no primary callback, so the two never meet
  /// in the gesture arena and [_withSecondaryTap] cannot steal a selection tap.
  Widget _withSecondaryTap(Widget row) {
    final void Function(TapDownDetails)? onSecondary = onSecondaryTapDown;
    if (onSecondary == null) {
      return row;
    }
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onSecondaryTapDown: onSecondary,
      child: row,
    );
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final String summary = carded ? _cardSummary() : _summary();
    final bool multi = _multiFile.hasMatch((device.lastPreview ?? '').trim());
    final DateTime? at =
        device.isOnline ? device.lastSeenAt : device.lastActivityAt;

    // **0.2.66 (spec §2-C) — one brand language for both surfaces.** The phone
    // card used to tint a connected peer's avatar with a 13 % emerald wash: at
    // card scale that read as a pale green block and made the phone look like a
    // different app from the desktop. The avatar is now the **same neutral
    // light-grey squircle** everywhere, and the only colour left is the small
    // emerald status dot in its bottom-right corner (drawn by
    // [OinkDeviceAvatar]) — which is exactly the reference's treatment.
    final Color iconColor = theme.colorScheme.onSurfaceVariant;
    // `surfaceContainerHighest` is the one neutral that still reads as a tile on
    // both `surfaceList` (the middle pane) and `cardSurface` (a phone card) —
    // `surfaceContainer` is within 4/255 of the list's own fill and vanished.
    final Color ringFill = theme.colorScheme.surfaceContainerHighest;

    // The row's body: identical in both modes — only the *shell* differs, so
    // the wide tree keeps exactly the widgets it had.
    final Widget body = Material(
      // Transparent so the InkWell's hover fill shows over the opaque pane
      // surface colour beneath this row.
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        // PRD §2.5: hovering the row must give visible feedback.
        //
        // **Press-in (the "没有动效" report).** The whole row dips to 97 % while a
        // finger / button is down and eases back over 220 ms (`PressScale`). It
        // sits **inside** the `InkWell` on purpose: the ink stays the row's own,
        // and the press scale is purely visual — the tap still belongs to the
        // `InkWell` above it. An inert row (`onTap == null`) does not move.
        child: PressScale(
          enabled: onTap != null,
          child: AnimatedContainer(
            duration: kTransitionDuration,
            // Painted by the **phone card only**. The wide / compact row paints its
            // own inset rounded block in the shell below (docs/18d §1), so exactly
            // one of the two paints the selection.
            color:
                carded && selected ? selectionFill(theme) : Colors.transparent,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                // The 2px "current row" bar (PRD §2.1) — **phone cards only** now.
                // The wide / compact row drops it: the reference has no such bar
                // (docs/18d §1). Gated rather than deleted so the phone branch's
                // widget tree is unchanged.
                if (carded)
                  AnimatedContainer(
                    duration: kTransitionDuration,
                    width: kSelectionBarWidth,
                    color: selected ? kSeedColor : Colors.transparent,
                  ),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: Row(
                      children: <Widget>[
                        OinkDeviceAvatar(
                          icon: deviceKindIcon(device.kind),
                          online: device.isOnline,
                          selected: selected,
                          size: kListIconDiameter,
                          radius: 13,
                          // One neutral tile on **both** surfaces (0.2.66): the
                          // desktop row used to paint `surfaceContainer`, which is
                          // within 4/255 of `surfaceList` — the mark dissolved into
                          // the column. `surfaceContainerHighest` (#ECEEF3) is the
                          // smallest step that still reads as a tile on #FAFAFC.
                          fillColor: ringFill,
                          iconColor: iconColor,
                          cutoutColor: (selected || carded)
                              ? cardSurface(theme)
                              : surfaceList(theme),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: <Widget>[
                              Text(
                                device.alias,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                // 0.2.66 (spec §2-B): 13.5 / w500 — the row's
                                // title is a *label*, not a headline; at w600 the
                                // column read as a stack of shouty names.
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                              // 2px **on purpose** — not the 4px grid step. This
                              // gap sits inside a row that is exactly 56 (the M3
                              // list-item height), and rounding it to 4 pushes the
                              // row to 58, i.e. off that spec. Two rules collide
                              // here and the row height wins: it decides how many
                              // rows fit on a screen, the gap only decides how
                              // airy one row looks (a 2px change is not visible).
                              // Measured for `test/widget/layout_host_probe_test.dart`.
                              const SizedBox(height: 2),
                              _subtitle(theme, summary, multi),
                            ],
                          ),
                        ),
                        if (at != null) ...<Widget>[
                          const SizedBox(width: 8),
                          Text(
                            rowTimeText(context.deps.clock.nowUtc(), at),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    if (!carded) {
      // The wide / compact row: a fixed 56 tall. **Its selection is an inset
      // rounded block, not a full-bleed fill (docs/18d §1)** — the reference's
      // selected row measures 342 x 69 image px inside a 360-wide column, i.e.
      // inset 9 image px on *each* side, so the block does not span the pane.
      //
      // Inset 8 = 9 image px / 360 content width = 2.50%, applied to our 320-wide
      // pane. Radius reuses [kRadiusNavItem] (8), which sits inside the
      // reference's 8~10 image px band. **Both come from ratios, not from a
      // measured absolute value** (docs/18d §0-1).
      return _withSecondaryTap(SizedBox(
        // 56 **total**, per the doc above and the docs/18 §7.1 baseline: the 2 px
        // of vertical air the inset block needs lives *inside* this box, not on
        // top of it. v3.1 had `_rowHeight + 4` here, i.e. a 60 dp row — the row
        // height stopped being the fixed number that decides how many devices fit
        // on a screen (`responsive_test.dart` measures 56 and caught it).
        height: _rowHeight,
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: kNavItemInset,
            vertical: 2,
          ),
          child: AnimatedContainer(
            duration: kMotionBase,
            curve: kCurveOutExpo,
            decoration: ShapeDecoration(
              color: selected ? cardSurface(theme) : Colors.transparent,
              shape: oinkSquircleShape(
                14,
                side: selected
                    ? BorderSide(color: dividerColor(theme), width: 1)
                    : BorderSide.none,
              ),
            ),
            child: Stack(
              children: <Widget>[
                body,
                if (selected)
                  Positioned(
                    left: 0,
                    top: 12,
                    bottom: 12,
                    child: Container(
                      width: kSelectionBarWidth,
                      decoration: BoxDecoration(
                        color: theme.colorScheme.primary,
                        borderRadius: BorderRadius.circular(99),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ));
    }

    // The phone card (docs/18 §2.1): its own rounded surface, **at least**
    // [kCardHeight] tall, with the page inset around it. `clipBehavior` keeps the
    // ink splash inside the rounded corners; the air *between* cards is the
    // list's job ([kCardGap]), which is why this row no longer draws a hairline.
    //
    // `minHeight`, not `height` (0.2.10): a hard 67 clipped the two text lines
    // once the system font scale grew — 7 px of overflow at 2x and 43 px at 3x,
    // measured at 320 / 360 / 412 wide — so the alias and the summary were cut
    // off. A `ListView.separated` is happy with taller items, so the card grows
    // with its content and 67 stays the **minimum** (it is still exactly 67.0 at
    // 1x, which `test/widget/phone_card_test.dart` pins). The wide / compact row
    // above keeps its fixed 56 and never grows.
    //
    // `IntrinsicHeight` is what makes that possible: [body]'s Row uses
    // `CrossAxisAlignment.stretch` (for the 2px selection bar), which needs a
    // **bounded** height — with only a `minHeight` the incoming constraint is
    // infinite and the layout asserts ("BoxConstraints forces an infinite
    // height"). Asking for the intrinsic height first turns "how tall does this
    // card want to be?" into a number, and the minimum then floors it at 67. The
    // price is one extra intrinsic pass per visible card; only the phone branch
    // pays it (the wide row keeps its const 56 and its tree).
    return _withSecondaryTap(Padding(
      padding: const EdgeInsets.symmetric(horizontal: kListRowPadding),
      child: IntrinsicHeight(
        child: Container(
          constraints: const BoxConstraints(minHeight: kCardHeight),
          clipBehavior: Clip.antiAlias,
          // 0.2.66 (spec §2-C): `ShapeDecoration` + [oinkSquircleShape] with a
          // **1 px hairline**, not a `BoxDecoration` circle-radius. The continuous
          // curvature is what makes the card read soft at 16; a plain
          // `BorderRadius.circular(16)` has visible corner "stops" at this size,
          // and the missing border let the card dissolve into the page.
          decoration: ShapeDecoration(
            color: cardSurface(theme),
            shape: oinkSquircleShape(
              kRadiusCard,
              side: BorderSide(color: dividerColor(theme), width: 1),
            ),
          ),
          child: body,
        ),
      ),
    ));
  }

  /// The gray second line: the `[类型] 文件名` summary, plus — for a device that
  /// cannot receive — its own `对方当前不可接收` marker (PRD C11), kept as a
  /// separate [Text] so it is never swallowed by the summary's ellipsis.
  Widget _subtitle(ThemeData theme, String summary, bool multi) {
    final Text text = Text(
      summary,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      // 0.2.66 (spec §2-B): 12 — one step under the 13.5 title, so the pair reads
      // as two ranks instead of two similar lines.
      style: theme.textTheme.bodySmall?.copyWith(
        fontSize: 12,
        color: theme.colorScheme.onSurfaceVariant,
      ),
    );
    final Widget summaryWidget =
        multi ? Tooltip(message: multiFileTooltip, child: text) : text;
    if (device.canSend) {
      return summaryWidget;
    }
    return Row(
      children: <Widget>[
        Expanded(child: summaryWidget),
        const SizedBox(width: 6),
        // `Flexible` (not a bare Text): a non-flexible child is laid out with an
        // unbounded width, so its own `ellipsis` can never apply and the row
        // overflows — spilling the marker off-screen (M5d ③; a large text scale
        // reproduces it on any platform).
        Flexible(
          child: Text(
            notReceivable,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.labelSmall
                ?.copyWith(color: theme.colorScheme.error),
          ),
        ),
      ],
    );
  }

  /// The summary copy (PRD §3.2 / §2.3): `[类型] 文件名`, `尚未传输过`, or
  /// `已建立会话` when a history exists but has no preview text.
  ///
  /// 0.2.68 — the **phone card** reads [_cardSummary] instead: it is one line
  /// under a person's name on a 67 dp card, not a file list.
  String _summary() {
    if (!device.hasHistory) {
      return neverTransferred;
    }
    final String preview = device.lastPreview?.trim() ?? '';
    if (preview.isEmpty) {
      return '已建立会话';
    }
    return '${fileSummaryPrefix(preview)} $preview';
  }

  /// The phone card's second line: **the last message's preview, plus its count
  /// when the preview can only report a count** (the reference's
  /// `实时 UI 参考 · 3 张原图`).
  ///
  /// What is *not* invented here:
  /// * a **named** file keeps its name and gets **no** count suffix — the store
  ///   hands us `"photo.png"`, which is one file, and 「photo.png · 1 个文件」 is a
  ///   sentence that only says what the name already said;
  /// * a **multi-file** message arrives from the store as the count-only preview
  ///   `"N files"` ([_multiFile]). That is the one case where a number exists at
  ///   all, so it is the one case that prints one — as `N 个文件`, in Chinese,
  ///   instead of the store's English `"N files"` under a `[文件]` prefix that
  ///   described neither the type nor the count.
  ///
  /// The wide / compact row keeps [_summary] untouched ([DeviceRow.carded]
  /// gates this), so the desktop column is byte-for-byte what it was.
  String _cardSummary() {
    if (!device.hasHistory) {
      return neverTransferred;
    }
    final String preview = device.lastPreview?.trim() ?? '';
    if (preview.isEmpty) {
      return '已建立会话';
    }
    final RegExpMatch? counted = _multiFile.firstMatch(preview);
    final int? count =
        counted == null ? null : int.tryParse(counted.group(1) ?? '');
    if (count != null && count > 1) {
      return '$count 个文件';
    }
    return '${fileSummaryPrefix(preview)} $preview';
  }
}
