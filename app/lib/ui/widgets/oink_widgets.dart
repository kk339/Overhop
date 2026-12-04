/// Oink-inspired reusable UI primitives and bounded motion widgets for lanlink.
///
/// Design rules:
/// * Soft, flat, quiet surfaces with 1px hairlines instead of heavy elevation.
/// * Continuous-curvature squircle shapes via [oinkSquircleShape].
/// * Every animation is **strictly bounded** (no infinite `repeat()`), so
///   Flutter widget tests calling `pumpAndSettle` always settle cleanly.
///
/// Layering (spec §8.1): `ui/**` imports only `package:flutter/*` and sibling
/// `ui/**`; never `dart:io` / `lanlink_core` / `lanlink_store`.
library;

import 'package:flutter/material.dart';

import '../appearance.dart';
import '../theme.dart';

/// A subtle press-down scale wrapper (0.965 on pointer down, spring release).
class OinkPressScale extends StatefulWidget {
  /// Creates a press-scale wrapper.
  const OinkPressScale({
    super.key,
    required this.child,
    this.enabled = true,
    this.pressedScale = 0.965,
  });

  /// The wrapped control.
  final Widget child;

  /// When false, pointer presses do not animate.
  final bool enabled;

  /// Scale factor while pressed.
  final double pressedScale;

  @override
  State<OinkPressScale> createState() => _OinkPressScaleState();
}

class _OinkPressScaleState extends State<OinkPressScale> {
  bool _pressed = false;

  void _setPressed(bool value) {
    if (!widget.enabled || _pressed == value) {
      return;
    }
    setState(() => _pressed = value);
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (_) => _setPressed(true),
      onPointerUp: (_) => _setPressed(false),
      onPointerCancel: (_) => _setPressed(false),
      child: AnimatedScale(
        scale: _pressed ? widget.pressedScale : 1.0,
        duration: kMotionFast,
        curve: _pressed ? kCurveOutExpo : kCurveSpring,
        child: widget.child,
      ),
    );
  }
}

/// Oink-style stretchy-thumb switch (44x26 track, 26x20 thumb, 12px travel,
/// thumb stretches horizontally while pressed).
class OinkSwitch extends StatefulWidget {
  /// Creates an Oink switch.
  ///
  /// Set [compact] to `true` inside tight horizontal containers (such as the
  /// 168px navigation rail) so adjacent labels never truncate.
  const OinkSwitch({
    super.key,
    required this.value,
    required this.onChanged,
    this.compact = false,
  });

  /// Current checked state.
  final bool value;

  /// Callback when toggled; `null` renders a disabled switch.
  final ValueChanged<bool>? onChanged;

  /// Compact 34x20 geometry for narrow rails.
  final bool compact;

  @override
  State<OinkSwitch> createState() => _OinkSwitchState();
}

class _OinkSwitchState extends State<OinkSwitch> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final bool enabled = widget.onChanged != null;
    final Color trackColor = widget.value
        ? theme.colorScheme.primary
        : (theme.brightness == Brightness.dark
            ? const Color(0xFF343A46)
            : const Color(0xFFD5D9E2));

    final double trackW = widget.compact ? 34 : 44;
    final double trackH = widget.compact ? 20 : 26;
    final double inset = widget.compact ? 2.5 : 3;
    final double baseThumbW = widget.compact ? 19 : 26;
    final double pressedThumbW = widget.compact ? 23 : 31;
    final double thumbW = _pressed && enabled ? pressedThumbW : baseThumbW;
    final double thumbH = trackH - inset * 2;
    final double thumbLeft =
        widget.value ? (trackW - inset - thumbW) : inset;

    return Semantics(
      toggled: widget.value,
      enabled: enabled,
      child: Opacity(
        opacity: enabled ? 1.0 : 0.45,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: enabled ? (_) => setState(() => _pressed = true) : null,
          onTapUp: enabled ? (_) => setState(() => _pressed = false) : null,
          onTapCancel: enabled ? () => setState(() => _pressed = false) : null,
          onTap: enabled ? () => widget.onChanged!(!widget.value) : null,
          child: SizedBox(
            width: widget.compact ? 36 : kMinTapTarget,
            height: widget.compact ? 26 : 34,
            child: Center(
              child: AnimatedContainer(
                duration: kMotionBase,
                curve: kCurveOutExpo,
                width: trackW,
                height: trackH,
                decoration: BoxDecoration(
                  color: trackColor,
                  borderRadius: BorderRadius.circular(trackH / 2),
                ),
                child: Stack(
                  children: <Widget>[
                    AnimatedPositioned(
                      duration: kMotionBase,
                      curve: _pressed ? kCurveOutExpo : kCurveSpring,
                      left: thumbLeft,
                      top: inset,
                      width: thumbW,
                      height: thumbH,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(thumbH / 2),
                          boxShadow: const <BoxShadow>[
                            BoxShadow(
                              color: Color(0x24000000),
                              blurRadius: 3,
                              offset: Offset(0, 1),
                            ),
                          ],
                        ),
                      ),
                    ),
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

/// Smoothly interpolated Oink transfer progress bar.
///
/// Uses a bounded [TweenAnimationBuilder] over [value] (180ms) so tick-by-tick
/// byte updates glide fluidly instead of jumping in discrete steps, while
/// always settling cleanly for `pumpAndSettle`.
class OinkTransferProgressBar extends StatelessWidget {
  /// Creates a fluid transfer progress bar for [value] in `[0.0, 1.0]`.
  const OinkTransferProgressBar({
    super.key,
    required this.value,
    this.height = 6,
  });

  /// Normalised progress in `[0.0, 1.0]`.
  final double value;

  /// Bar height in logical pixels.
  final double height;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final Color primary = theme.colorScheme.primary;
    final double clamped = value.clamp(0.0, 1.0).toDouble();

    return TweenAnimationBuilder<double>(
      tween: Tween<double>(end: clamped),
      duration: const Duration(milliseconds: 180),
      curve: kCurveOutExpo,
      builder: (BuildContext context, double animatedValue, Widget? _) {
        return ClipRRect(
          borderRadius: BorderRadius.circular(height),
          child: Container(
            height: height,
            width: double.infinity,
            color: primary.withValues(alpha: 0.14),
            alignment: Alignment.centerLeft,
            child: FractionallySizedBox(
              widthFactor: animatedValue,
              heightFactor: 1,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(height),
                  gradient: LinearGradient(
                    colors: <Color>[
                      primary,
                      Color.lerp(primary, Colors.white, 0.22) ?? primary,
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// One-shot spring pop check badge shown when a transfer reaches `done`.
class OinkCheckBadge extends StatelessWidget {
  /// Creates a completion check badge.
  const OinkCheckBadge({super.key, this.size = 24});

  /// Badge diameter.
  final double size;

  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(begin: 0.55, end: 1.0),
      duration: kMotionSlow,
      curve: kCurveSpring,
      builder: (BuildContext context, double scale, Widget? child) {
        return Transform.scale(scale: scale, child: child);
      },
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: statusDeviceOn.withValues(alpha: 0.13),
          shape: BoxShape.circle,
        ),
        child: Icon(
          Icons.check_rounded,
          size: size * 0.62,
          color: statusDeviceOn,
        ),
      ),
    );
  }
}

/// Oink-style grouped settings card (flat surface + 1px hairline + squircle).
class OinkGroup extends StatelessWidget {
  /// Creates a grouped card holding [children] separated by 1px hairlines.
  const OinkGroup({
    super.key,
    required this.children,
    this.title,
  });

  /// Optional small muted section label above the card.
  final String? title;

  /// Rows inside the group.
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final Color line = dividerColor(theme);
    final List<Widget> separated = <Widget>[];
    for (int i = 0; i < children.length; i++) {
      if (i > 0) {
        separated.add(Divider(height: 1, thickness: 1, color: line));
      }
      separated.add(children[i]);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        if (title != null)
          Padding(
            padding: const EdgeInsets.only(left: 4, bottom: 8),
            child: Text(
              title!,
              style: theme.textTheme.labelMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        Material(
          color: cardSurface(theme),
          shape: oinkSquircleShape(
            kRadiusCard,
            side: BorderSide(color: line, width: 1),
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: separated,
          ),
        ),
      ],
    );
  }
}

/// Oink-style sliding-pill segmented control.
///
/// **0.2.66 (spec §2-D1) — the pill now really slides.** Until 0.2.65 every
/// segment faded its *own* fill in and the previous one faded out, which at two
/// options reads as a cross-dissolve and at three (the 外观 mode picker) reads as
/// two different pills blinking at each other. The control is now one `Stack`:
/// a single white, 1 px hairline squircle rides on [AnimatedPositioned.left]
/// between the segments (`kMotionBase` / [kCurveOutExpo]), and the labels only
/// change colour. The travel is bounded, so `pumpAndSettle` always settles.
///
/// **Widths are measured, not assumed.** The segments are as wide as their own
/// label plus the 11 dp side padding — «时间线» and «媒体与文件» are different
/// widths, and a `FractionallySizedBox` pill would either undershoot the shorter
/// one or overhang the longer. A [TextPainter] with the *same* resolved style
/// (and the ambient text scaler) gives the exact box each label occupies, so the
/// pill's left edge and width are the segment's own rectangle to the pixel.
class OinkSegmented<T> extends StatelessWidget {
  /// Creates a segmented control.
  const OinkSegmented({
    super.key,
    required this.value,
    required this.options,
    required this.onChanged,
  });

  /// Currently selected value.
  final T value;

  /// Ordered `(value, label)` options.
  final List<(T, String)> options;

  /// Called when an option is tapped.
  final ValueChanged<T> onChanged;

  /// The height of one segment (text `labelMedium` line + 5 dp above and below).
  static const double _segmentHeight = 26;

  /// The control's own inner padding, i.e. the air the pill floats in.
  static const double _inset = 3;

  /// The side padding inside one segment.
  ///
  /// **10, not 11.** The labels are measured (see [_measure]) instead of being
  /// laid out by a `Row`, so the control's total width is now width + 20 per
  /// segment rather than width + 22. That 4 dp is the difference between the
  /// right pane's conversation header fitting a 40-character device name and
  /// ellipsising it (`desktop_device_profile_test.dart` caught exactly that), and
  /// at this size the 1 dp of inset is not visible.
  static const double _segmentInset = 10;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final Color line = dividerColor(theme);
    final TextStyle labelStyle =
        (theme.textTheme.labelMedium ?? const TextStyle(fontSize: 12))
            .copyWith(fontWeight: FontWeight.w600);
    final TextScaler scaler = MediaQuery.textScalerOf(context);
    // Measured with the **selected** weight for every option: w600 is the widest
    // the label will ever be, so the box never jumps sideways on selection.
    final List<double> widths = <double>[
      for (final (T, String) opt in options)
        _measure(opt.$2, labelStyle, scaler) + _segmentInset * 2,
    ];
    final int index = options.indexWhere(((T, String) opt) => opt.$1 == value);

    return Container(
      padding: const EdgeInsets.all(_inset),
      decoration: ShapeDecoration(
        color: theme.colorScheme.surfaceContainer,
        shape: oinkSquircleShape(12, side: BorderSide(color: line, width: 1)),
      ),
      child: Stack(
        children: <Widget>[
          // The slider. `IgnorePointer` so it can never eat a tap meant for the
          // segment it is currently covering.
          if (index >= 0)
            AnimatedPositioned(
              duration: kMotionBase,
              curve: kCurveOutExpo,
              left: _leftOf(index, widths),
              top: 0,
              width: widths[index],
              height: _segmentHeight,
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: ShapeDecoration(
                    color: cardSurface(theme),
                    shape: oinkSquircleShape(
                      9,
                      side: BorderSide(color: line, width: 1),
                    ),
                  ),
                ),
              ),
            ),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              for (int i = 0; i < options.length; i++)
                GestureDetector(
                  onTap: () => onChanged(options[i].$1),
                  behavior: HitTestBehavior.opaque,
                  child: SizedBox(
                    width: widths[i],
                    height: _segmentHeight,
                    child: Center(
                      child: Text(
                        options[i].$2,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: labelStyle.copyWith(
                          color: options[i].$1 == value
                              ? theme.colorScheme.onSurface
                              : theme.colorScheme.onSurfaceVariant,
                          // Not selected ⇒ regular weight: the pill and the
                          // colour already say "this one", a third signal is noise.
                          fontWeight: options[i].$1 == value
                              ? FontWeight.w600
                              : FontWeight.w400,
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  /// The left edge of segment [index] inside the `Stack`.
  double _leftOf(int index, List<double> widths) {
    double left = 0;
    for (int i = 0; i < index; i++) {
      left += widths[i];
    }
    return left;
  }

  /// The width one label occupies at [style] / [scaler].
  static double _measure(String text, TextStyle style, TextScaler scaler) {
    final TextPainter painter = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: TextDirection.ltr,
      textScaler: scaler,
      maxLines: 1,
    )..layout();
    final double width = painter.width;
    painter.dispose();
    return width;
  }
}

/// The 「外观」 settings section wired to [AppearanceScope]:
/// * Theme mode (`跟随系统` / `浅色` / `深色`)
/// * Multi-accent preset picker (`克制蓝` / `Oink 柔粉` / `暖橙` / `紫罗兰` / `琥珀`)
class AppearanceSettingsSection extends StatelessWidget {
  /// Creates the appearance settings group.
  const AppearanceSettingsSection({super.key});

  @override
  Widget build(BuildContext context) {
    final AppearanceController appearance = AppearanceScope.of(context);
    return ListenableBuilder(
      listenable: appearance,
      builder: (BuildContext context, Widget? _) {
        final ThemeData theme = Theme.of(context);
        return OinkGroup(
          title: '外观',
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              child: Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 12,
                runSpacing: 10,
                children: <Widget>[
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Text('外观模式', style: theme.textTheme.bodyMedium),
                      const SizedBox(height: 2),
                      Text(
                        '在浅色、深色或跟随系统间切换',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                  OinkSegmented<ThemeMode>(
                    value: appearance.themeMode,
                    options: const <(ThemeMode, String)>[
                      (ThemeMode.system, '系统'),
                      (ThemeMode.light, '浅色'),
                      (ThemeMode.dark, '深色'),
                    ],
                    onChanged: appearance.setThemeMode,
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: <Widget>[
                      Text('主题强调色', style: theme.textTheme.bodyMedium),
                      Text(
                        appearance.accent.label,
                        style: theme.textTheme.labelMedium?.copyWith(
                          color: theme.colorScheme.primary,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 10,
                    runSpacing: 8,
                    children: LanlinkAccent.values.map((LanlinkAccent preset) {
                      final bool selected = appearance.accent == preset;
                      return Tooltip(
                        message: preset.label,
                        child: OinkPressScale(
                          child: GestureDetector(
                            onTap: () => appearance.setAccent(preset),
                            child: AnimatedContainer(
                              duration: kMotionBase,
                              curve: kCurveSpring,
                              width: 30,
                              height: 30,
                              padding: const EdgeInsets.all(3),
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                border: Border.all(
                                  color: selected
                                      ? preset.color
                                      : Colors.transparent,
                                  width: 2,
                                ),
                              ),
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  color: preset.color,
                                  shape: BoxShape.circle,
                                ),
                                child: selected
                                    ? const Icon(
                                        Icons.check_rounded,
                                        size: 13,
                                        color: Colors.white,
                                      )
                                    : null,
                              ),
                            ),
                          ),
                        ),
                      );
                    }).toList(growable: false),
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}

/// Unified Oink squircle device avatar with a single bottom-right status dot.
///
/// Always wrapped in [Center] + [SizedBox.square] so parent [Row] stretch
/// constraints (at 1600px, 900px collapsed, or 700px phone) never shift the
/// status dot off the bottom-right corner.
class OinkDeviceAvatar extends StatelessWidget {
  /// Creates a unified device avatar.
  const OinkDeviceAvatar({
    super.key,
    required this.icon,
    required this.online,
    required this.cutoutColor,
    this.size = kListIconDiameter,
    this.radius = 13,
    this.selected = false,
    this.fillColor,
    this.iconColor,
    this.dotColor,
  });

  /// Device kind glyph.
  final IconData icon;

  /// Whether the peer is currently online.
  final bool online;

  /// Background colour behind the avatar, used as the status dot's 2px cutout.
  final Color cutoutColor;

  /// Outer square dimension.
  final double size;

  /// Squircle corner radius.
  final double radius;

  /// Whether the owning row is selected.
  final bool selected;

  /// Optional custom container fill when not selected.
  final Color? fillColor;

  /// Optional custom glyph colour when not selected.
  final Color? iconColor;

  /// Optional explicit dot colour (defaults to emerald when [online]).
  final Color? dotColor;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final Color resolvedFill = selected
        ? theme.colorScheme.primary.withValues(alpha: 0.11)
        : (fillColor ?? theme.colorScheme.surfaceContainer);
    final Color resolvedIcon = selected
        ? theme.colorScheme.primary
        : (iconColor ?? theme.colorScheme.onSurfaceVariant);
    final Color resolvedDot =
        dotColor ?? (online ? statusDeviceOn : theme.colorScheme.outline);
    final double dotSize = size <= 36 ? 10 : 11;

    return Center(
      child: SizedBox.square(
        dimension: size,
        child: Stack(
          clipBehavior: Clip.none,
          children: <Widget>[
            AnimatedContainer(
              duration: kMotionBase,
              curve: kCurveOutExpo,
              width: size,
              height: size,
              decoration: ShapeDecoration(
                color: resolvedFill,
                shape: oinkSquircleShape(
                  radius,
                  side: selected
                      ? BorderSide.none
                      : BorderSide(color: dividerColor(theme), width: 1),
                ),
              ),
              child: Icon(icon, size: size * 0.48, color: resolvedIcon),
            ),
            Positioned(
              right: -2,
              bottom: -2,
              child: Container(
                width: dotSize,
                height: dotSize,
                decoration: BoxDecoration(
                  color: resolvedDot,
                  shape: BoxShape.circle,
                  border: Border.all(color: cutoutColor, width: 2),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
