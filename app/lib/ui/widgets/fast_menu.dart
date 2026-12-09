import 'package:flutter/material.dart';

import '../theme.dart';

/// One row of a [showFastMenu] menu.
class FastMenuItem {
  /// Creates a menu row.
  const FastMenuItem({
    required this.value,
    required this.label,
    this.icon,
    this.destructive = false,
    this.enabled = true,
    this.dividerBefore = false,
  });

  /// Returned by [showFastMenu] when this row is chosen.
  final String value;

  /// The visible label.
  final String label;

  /// Optional leading outline/rounded icon rendered in a 15 px slot.
  final IconData? icon;

  /// `true` tints the row (icon, text, and hover pill) with [dangerAction].
  final bool destructive;

  /// `false` renders the row **greyed out and inert** — the caller must disable
  /// an action it cannot perform rather than let a tap do nothing.
  final bool enabled;

  /// Draws an inset hairline above this row (group separator; ignored at index 0).
  final bool dividerBefore;
}

/// One visual row inside [OinkMenuSurface].
///
/// Used directly by [showFastMenu] (which attaches `fast-menu-<value>` keys)
/// and by `ConversationThread._selectionContextMenu` so every desktop context
/// and popup menu renders with the exact same chrome.
class OinkMenuRow {
  /// Creates a menu row for [OinkMenuSurface].
  const OinkMenuRow({
    required this.label,
    this.icon,
    this.destructive = false,
    this.enabled = true,
    this.dividerBefore = false,
    this.rowKey,
    this.onTap,
  });

  /// Visible row text.
  final String label;

  /// Optional leading icon.
  final IconData? icon;

  /// `true` highlights the row in [dangerAction].
  final bool destructive;

  /// Whether this row can be activated.
  final bool enabled;

  /// Draws an inset hairline above this row when not the first row.
  final bool dividerBefore;

  /// Optional key placed directly on the row's [InkWell].
  final Key? rowKey;

  /// Invoked when an enabled row is tapped.
  final VoidCallback? onTap;
}

/// The shared Oink desktop/mobile popup menu surface.
///
/// Renders a crisp 10 px continuous-curvature squircle with a 1 px hairline
/// border, dual-layer ambient+contact shadow, 5 px outer inset padding so
/// 7 px hover pills float cleanly inside the frame, optional aligned 15 px
/// leading icon slots, and [dangerAction] styling for destructive actions.
class OinkMenuSurface extends StatelessWidget {
  /// Creates the shared menu surface.
  const OinkMenuSurface({
    super.key,
    required this.rows,
    required this.rowHeight,
  });

  /// Menu rows in display order.
  final List<OinkMenuRow> rows;

  /// Fixed height of each row (36 px on desktop, 48 px on mobile).
  final double rowHeight;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final bool isDark = theme.brightness == Brightness.dark;
    final Color line = dividerColor(theme);
    final Color borderColor =
        isDark ? Colors.white.withValues(alpha: 0.12) : line;
    final bool hasAnyIcon = rows.any((OinkMenuRow r) => r.icon != null);
    final Color normalHover = isDark
        ? Colors.white.withValues(alpha: 0.08)
        : const Color(0xFF111827).withValues(alpha: 0.06);
    final Color destructiveHover =
        dangerAction.withValues(alpha: isDark ? 0.18 : 0.10);

    return DecoratedBox(
      decoration: ShapeDecoration(
        color: cardSurface(theme),
        shape: oinkSquircleShape(
          10,
          side: BorderSide(color: borderColor, width: 1),
        ),
        shadows: <BoxShadow>[
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.42 : 0.10),
            blurRadius: 20,
            offset: const Offset(0, 8),
          ),
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.24 : 0.06),
            blurRadius: 4,
            offset: const Offset(0, 1),
          ),
        ],
      ),
      child: Material(
        type: MaterialType.transparency,
        shape: oinkSquircleShape(10),
        clipBehavior: Clip.antiAlias,
        child: IntrinsicWidth(
          child: ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 148, maxWidth: 260),
            child: Padding(
              padding: const EdgeInsets.all(5),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  for (int i = 0; i < rows.length; i++) ...<Widget>[
                    if (i > 0 && rows[i].dividerBefore)
                      Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 4,
                        ),
                        child: Container(height: 1, color: line),
                      ),
                    _buildRow(
                      theme: theme,
                      row: rows[i],
                      hasAnyIcon: hasAnyIcon,
                      normalHover: normalHover,
                      destructiveHover: destructiveHover,
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildRow({
    required ThemeData theme,
    required OinkMenuRow row,
    required bool hasAnyIcon,
    required Color normalHover,
    required Color destructiveHover,
  }) {
    final bool isEnabled = row.enabled && row.onTap != null;
    final Color dangerFg = readableDanger(theme);
    final Color disabledColor =
        theme.colorScheme.onSurface.withValues(alpha: 0.38);
    final Color textColor = !isEnabled
        ? disabledColor
        : (row.destructive ? dangerFg : theme.colorScheme.onSurface);
    final Color iconColor = !isEnabled
        ? disabledColor
        : (row.destructive ? dangerFg : theme.colorScheme.onSurfaceVariant);
    final Color hoverTint = row.destructive ? destructiveHover : normalHover;

    return InkWell(
      key: row.rowKey,
      onTap: isEnabled ? row.onTap : null,
      borderRadius: BorderRadius.circular(7),
      splashFactory: NoSplash.splashFactory,
      hoverColor: hoverTint,
      focusColor: hoverTint,
      highlightColor: hoverTint,
      child: SizedBox(
        height: rowHeight,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10),
          child: Row(
            children: <Widget>[
              if (hasAnyIcon) ...<Widget>[
                if (row.icon != null)
                  Icon(row.icon, size: 15, color: iconColor)
                else
                  const SizedBox(width: 15),
                const SizedBox(width: 8),
              ],
              Flexible(
                child: Text(
                  row.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: (theme.textTheme.bodyMedium ?? const TextStyle())
                      .copyWith(
                    fontSize: 13,
                    fontWeight: FontWeight.w400,
                    color: textColor,
                    decoration: TextDecoration.none,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A context menu that **appears like a desktop menu**, not like a Material one.
///
/// 160 ms in / 100 ms out, fade + 0.94→1.0 scale anchored to the menu's opening
/// corner on [kSpringSoft]. Positioning uses [OinkMenuPositionDelegate] so the
/// menu right-aligns for trailing `⋮` buttons, opens above composer controls
/// when requested, flips near screen edges, and clamps cleanly within an 8 px
/// viewport margin.
Future<String?> showFastMenu(
  BuildContext context, {
  required Offset position,
  required List<FastMenuItem> items,
  required double rowHeight,
  bool alignRight = false,
  bool preferAbove = false,
}) {
  return Navigator.of(context, rootNavigator: true).push<String>(
    _FastMenuRoute(
      position: position,
      items: items,
      rowHeight: rowHeight,
      alignRight: alignRight,
      preferAbove: preferAbove,
    ),
  );
}

/// The anchor [showFastMenu] wants for a trailing button (e.g. top-bar `⋮`):
/// the global bottom-right corner of [context]'s own box plus [verticalGap].
///
/// Pair with `alignRight: true` on [showFastMenu] so the menu hugs the button's
/// right edge instead of spilling past it into an adjacent pane.
Offset fastMenuAnchorOf(BuildContext context, {double verticalGap = 4}) {
  final RenderBox box = context.findRenderObject()! as RenderBox;
  return box.localToGlobal(box.size.bottomRight(Offset(0, verticalGap)));
}

/// The anchor [showFastMenu] wants for a bottom-bar button (e.g. composer `📎`):
/// the global top-left corner of [context]'s own box minus [verticalGap].
///
/// Pair with `preferAbove: true` on [showFastMenu].
Offset fastMenuAboveAnchorOf(BuildContext context, {double verticalGap = 4}) {
  final RenderBox box = context.findRenderObject()! as RenderBox;
  return box.localToGlobal(Offset(0, -verticalGap));
}

class _FastMenuRoute extends PopupRoute<String> {
  _FastMenuRoute({
    required this.position,
    required this.items,
    required this.rowHeight,
    required this.alignRight,
    required this.preferAbove,
  });

  final Offset position;
  final List<FastMenuItem> items;
  final double rowHeight;
  final bool alignRight;
  final bool preferAbove;

  @override
  Duration get transitionDuration => const Duration(milliseconds: 160);

  @override
  Duration get reverseTransitionDuration => const Duration(milliseconds: 100);

  @override
  bool get barrierDismissible => true;

  @override
  Color? get barrierColor => null;

  @override
  String? get barrierLabel => '关闭菜单';

  double _estimatedHeight() {
    int dividers = 0;
    for (int i = 1; i < items.length; i++) {
      if (items[i].dividerBefore) {
        dividers++;
      }
    }
    return 10.0 + items.length * rowHeight + dividers * 9.0;
  }

  Alignment _scaleAlignmentFor(Size screenSize) {
    const double margin = OinkMenuPositionDelegate.margin;
    const double approxWidth = 180;
    final double height = _estimatedHeight();

    final bool opensLeft =
        alignRight || (position.dx + approxWidth > screenSize.width - margin);
    final bool opensAbove = preferAbove
        ? (position.dy - height >= margin)
        : (position.dy + height > screenSize.height - margin);

    return Alignment(
      opensLeft ? 1.0 : -1.0,
      opensAbove ? 1.0 : -1.0,
    );
  }

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    final Widget surface = OinkMenuSurface(
      rowHeight: rowHeight,
      rows: <OinkMenuRow>[
        for (final FastMenuItem item in items)
          OinkMenuRow(
            rowKey: ValueKey<String>('fast-menu-${item.value}'),
            label: item.label,
            icon: item.icon,
            destructive: item.destructive,
            enabled: item.enabled,
            dividerBefore: item.dividerBefore,
            onTap: item.enabled
                ? () => Navigator.of(context).pop(item.value)
                : null,
          ),
      ],
    );

    final Widget animated;
    if (MediaQuery.disableAnimationsOf(context)) {
      animated = surface;
    } else {
      final Animation<double> curved = CurvedAnimation(
        parent: animation,
        curve: kSpringSoft,
        reverseCurve: Curves.easeIn,
      );
      animated = FadeTransition(
        opacity: curved,
        child: ScaleTransition(
          scale: Tween<double>(begin: 0.94, end: 1.0).animate(curved),
          alignment: _scaleAlignmentFor(MediaQuery.sizeOf(context)),
          child: surface,
        ),
      );
    }

    return CustomSingleChildLayout(
      delegate: OinkMenuPositionDelegate(
        anchor: position,
        alignRight: alignRight,
        preferAbove: preferAbove,
      ),
      child: animated,
    );
  }
}

/// Places an [OinkMenuSurface] at [anchor], supporting right-alignment,
/// prefer-above placement, edge flipping, and 8 px screen margin clamping.
class OinkMenuPositionDelegate extends SingleChildLayoutDelegate {
  /// Creates the menu layout delegate.
  const OinkMenuPositionDelegate({
    required this.anchor,
    this.alignRight = false,
    this.preferAbove = false,
  });

  /// Screen-space anchor coordinate.
  final Offset anchor;

  /// When `true`, aligns the menu's right edge to [anchor].dx.
  final bool alignRight;

  /// When `true`, places the menu above [anchor].dy if space permits.
  final bool preferAbove;

  /// Minimum clearance from all four viewport edges.
  static const double margin = 8;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      constraints.loosen();

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final double maxLeft = size.width - childSize.width - margin;
    final double maxTop = size.height - childSize.height - margin;

    double left = alignRight ? anchor.dx - childSize.width : anchor.dx;
    if (!alignRight && left + childSize.width > size.width - margin) {
      left = size.width - childSize.width - margin;
    }

    double top;
    if (preferAbove) {
      top = anchor.dy - childSize.height;
      if (top < margin) {
        top = anchor.dy;
      }
    } else {
      top = anchor.dy;
      if (top + childSize.height > size.height - margin) {
        top = anchor.dy - childSize.height;
      }
    }

    return Offset(
      left.clamp(margin, maxLeft < margin ? margin : maxLeft),
      top.clamp(margin, maxTop < margin ? margin : maxTop),
    );
  }

  @override
  bool shouldRelayout(OinkMenuPositionDelegate oldDelegate) =>
      oldDelegate.anchor != anchor ||
      oldDelegate.alignRight != alignRight ||
      oldDelegate.preferAbove != preferAbove;
}
