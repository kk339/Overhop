/// Overhop "soft, flat, quiet" light & dark theme and semantic palette
/// (`ui/theme.dart`).
///
/// Preserves every existing exported constant and helper signature so all
/// callers and widget tests remain source-compatible, while upgrading surfaces,
/// continuous-curvature squircle shapes, hairlines, and dynamic accent theming.
///
/// Layering (spec §8.1): `ui/**` may import `package:flutter/*` and this
/// package's `domain/**`; it never imports `lanlink_core` / `lanlink_store` /
/// `dart:io`.
library;

import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';

import '../domain/models.dart';
import 'fonts.dart';

/// The default seed colour (restrained brand blue).
const Color kSeedColor = Color(0xFF3B6EF6);

/// Background of the left navigation rail — quiet neutral cool-grey.
const Color kSurfaceRail = Color(0xFFF3F4F7);

/// Background of the middle list pane.
const Color kSurfaceList = Color(0xFFFAFAFC);

/// The 1px hairline divider between panes, cards, and rows.
const Color kDividerColor = Color(0xFFE6E8EE);

/// Stronger hairline used on interactive card hover borders.
const Color kHairlineStrong = Color(0xFFD5D9E2);

/// Default selection fill behind a selected rail/list item (10% alpha).
final Color kSelectionFill = kSeedColor.withValues(alpha: 0.10);

/// Legacy middle-pane selection fill constant (kept for compatibility).
const Color kSelectionFillList = Color(0xFFE8EEFD);

/// Neutral hover tint on light surfaces.
const Color kHoverFill = Color(0x0C111827);

/// The width of the selected row's leading brand-coloured bar.
const double kSelectionBarWidth = 3;

/// Corner radius for cards and message bubbles (Overhop generous squircle).
const double kRadiusCard = 16;

/// Corner radius for thumbnails and compact controls.
const double kRadiusThumb = 8;

/// Corner radius of the capsule input field.
const double kRadiusInput = 20;

/// Short UI transition duration (bounded; safe for `pumpAndSettle`).
const Duration kTransitionDuration = Duration(milliseconds: 160);

/// Quick micro-interaction duration (press scale, hover border).
const Duration kMotionFast = Duration(milliseconds: 140);

/// Standard state transition duration (switch travel, pill slide, progress).
const Duration kMotionBase = Duration(milliseconds: 220);

/// Expressive entrance / completion morph duration (still strictly bounded).
const Duration kMotionSlow = Duration(milliseconds: 320);

/// A strictly bounded [Curve] backed by a real damped harmonic oscillator
/// ([SpringSimulation]), matching Overhop UI's analytical spring presets while
/// guaranteeing `transformInternal(1.0) == 1.0` so `pumpAndSettle()` always
/// terminates cleanly.
class OverhopSpringCurve extends Curve {
  /// Creates a bounded spring curve for [spring] sampled over [durationSeconds].
  const OverhopSpringCurve({
    required this.stiffness,
    required this.damping,
    required this.durationSeconds,
  });

  /// Spring stiffness `k`.
  final double stiffness;

  /// Spring damping `c`.
  final double damping;

  /// Simulated time window corresponding to `t = 1.0`.
  final double durationSeconds;

  @override
  double transformInternal(double t) {
    if (t <= 0.0) {
      return 0.0;
    }
    if (t >= 1.0) {
      return 1.0;
    }
    final SpringSimulation sim = SpringSimulation(
      SpringDescription(mass: 1.0, stiffness: stiffness, damping: damping),
      0.0,
      1.0,
      0.0,
    );
    return sim.x(t * durationSeconds);
  }
}

/// Critically damped soft spring (`k: 170, c: 26`, 0% overshoot) for sheets,
/// panes, and press-in motion.
const Curve kSpringSoft = OverhopSpringCurve(
  stiffness: 170,
  damping: 26,
  durationSeconds: 0.56,
);

/// Signature Overhop spring (`k: 260, c: 24`, ~3% gentle overshoot) for switches,
/// sliding pills, and focus transitions.
const Curve kSpringOverhop = OverhopSpringCurve(
  stiffness: 260,
  damping: 24,
  durationSeconds: 0.45,
);

/// Expressive release spring (`k: 300, c: 18`) for tactile press-up rebound and
/// completion badge pops.
const Curve kSpringBouncy = OverhopSpringCurve(
  stiffness: 300,
  damping: 18,
  durationSeconds: 0.52,
);

/// Crisp deceleration curve (Overhop-style purposeful motion).
const Curve kCurveOutExpo = kSpringSoft;

/// Gentle overshoot spring curve for switches and completion badges.
const Curve kCurveSpring = kSpringOverhop;

/// Multiplier matching the `1.45` continuous-curvature factor so continuous-curvature
/// squircles read at the same visual generosity as their nominal radius.
const double kSquircleFactor = 1.45;

/// Continuous-curvature superellipse border (Flutter-native squircle).
OutlinedBorder overhopSquircleShape(
  double radius, {
  BorderSide side = BorderSide.none,
}) =>
    ContinuousRectangleBorder(
      borderRadius: BorderRadius.circular(radius * kSquircleFactor),
      side: side,
    );

/// The fixed height of a middle-pane list row.
const double kRowHeight = 40;

/// The **one** top-bar height all three columns align to (0.2.66, spec §2-B).
///
/// The left brand head, the middle module head and the right conversation head
/// are each exactly this tall, so a single horizontal rule reads across the
/// whole window instead of three headers floating at 48 / 60 / 52.
///
/// **58 → 64 (UI review).** The prototype's CSS hard-codes `58px`, which the
/// browser's Latin-led line box renders comfortably. Flutter measures a **CJK**
/// line taller (the fallback family's ascent/descent, see `fonts.dart`), so the
/// right column's two-line head (name + `<ip> · lanlink/v1`) and the middle
/// column's 15/w600 title were pressed against both edges of a 58 box. 64 is
/// the same rule with a 6 dp reserve for the taller line: the three columns are
/// still flush (that is the contract — the *number* moved, not the alignment).
const double kPaneHeaderHeight = 64;

/// The minimum size of a touch target (48x48 dp floor).
const double kMinTapTarget = 48;

/// The diameter of a list row's leading icon container.
const double kListIconDiameter = 40;

/// The diameter of the detail header / rail self avatar.
const double kDetailAvatarDiameter = 36;

/// A message bubble's absolute maximum width in logical pixels.
const double kBubbleMaxWidthPx = 460;

/// A message bubble's maximum width as a fraction of its pane on narrow views.
const double kBubbleMaxWidthFactor = 0.78;

/// Builds the app's Overhop-styled **light** theme for [seedColor].
ThemeData buildLightTheme({Color seedColor = kSeedColor}) {
  final ColorScheme scheme = ColorScheme.fromSeed(
    seedColor: seedColor,
    brightness: Brightness.light,
  ).copyWith(
    primary: seedColor,
    surface: const Color(0xFFFFFFFF),
    surfaceContainerLowest: const Color(0xFFFFFFFF),
    surfaceContainerLow: const Color(0xFFFAFAFC),
    surfaceContainer: const Color(0xFFF6F7FA),
    surfaceContainerHigh: const Color(0xFFF3F4F7),
    surfaceContainerHighest: const Color(0xFFECEEF3),
    outline: kHairlineStrong,
    outlineVariant: kDividerColor,
    onSurface: const Color(0xFF14171F),
    onSurfaceVariant: const Color(0xFF5B6475),
  );
  return _applyOverhopComponentThemes(
    _withCjkFallback(
      ThemeData(
        useMaterial3: true,
        colorScheme: scheme,
        scaffoldBackgroundColor: kPaneSurface,
        dividerColor: kDividerColor,
        hoverColor: kHoverFill,
        splashFactory: NoSplash.splashFactory,
        dividerTheme: const DividerThemeData(color: kDividerColor, thickness: 1),
      ),
    ),
    hairline: kDividerColor,
    cardFill: kCardSurface,
    inputFill: const Color(0xFFF3F5F8),
  );
}

/// Builds the app's Overhop-styled **dark** theme for [seedColor].
ThemeData buildDarkTheme({Color seedColor = kSeedColor}) {
  final ColorScheme scheme = ColorScheme.fromSeed(
    seedColor: seedColor,
    brightness: Brightness.dark,
  ).copyWith(
    primary: seedColor,
    // **0.2.66 — `onPrimary` is white in the dark theme too.**
    //
    // `ColorScheme.fromSeed(brightness: dark, seed: #3B6EF6)` derives a *navy*
    // `onPrimary` (#1C2D61), which is the right answer for a light-blue container
    // and the wrong one for our **saturated** `primary`: #1C2D61 on #3B6EF6 is
    // ~1.9:1, so the outgoing text bubble (solid `primary` + `onPrimary`) and every
    // `FilledButton` label were barely legible in dark mode. The bubble-colour
    // test caught it (`dark: outgoing is ... with near-white text`).
    onPrimary: Colors.white,
    surface: const Color(0xFF1A1D24),
    surfaceContainerLowest: const Color(0xFF111318),
    surfaceContainerLow: const Color(0xFF15181E),
    surfaceContainer: const Color(0xFF21252E),
    surfaceContainerHigh: const Color(0xFF262B36),
    surfaceContainerHighest: const Color(0xFF2C313E),
    outline: const Color(0x24FFFFFF),
    outlineVariant: kDarkDividerColor,
    onSurface: const Color(0xFFF2F4F8),
    onSurfaceVariant: const Color(0xFFA1AAB9),
  );
  return _applyOverhopComponentThemes(
    _withCjkFallback(
      ThemeData(
        useMaterial3: true,
        colorScheme: scheme,
        scaffoldBackgroundColor: const Color(0xFF1A1D24),
        dividerColor: kDarkDividerColor,
        hoverColor: kDarkHoverFill,
        splashFactory: NoSplash.splashFactory,
        dividerTheme:
            const DividerThemeData(color: kDarkDividerColor, thickness: 1),
      ),
    ),
    hairline: kDarkDividerColor,
    cardFill: const Color(0xFF262B36),
    inputFill: const Color(0xFF222630),
  );
}

ThemeData _applyOverhopComponentThemes(
  ThemeData base, {
  required Color hairline,
  required Color cardFill,
  required Color inputFill,
}) {
  final bool isDark = base.brightness == Brightness.dark;
  final Color primary = base.colorScheme.primary;
  final Color onSurface = base.colorScheme.onSurface;
  final Color onSurfaceVariant = base.colorScheme.onSurfaceVariant;
  final Color errorColor = base.colorScheme.error;
  final Color listFill = surfaceList(base);
  return base.copyWith(
    appBarTheme: AppBarTheme(
      elevation: 0,
      scrolledUnderElevation: 0,
      surfaceTintColor: Colors.transparent,
      backgroundColor: listFill,
      foregroundColor: onSurface,
      titleTextStyle: (base.textTheme.titleMedium ?? const TextStyle()).copyWith(
        fontSize: 15.5,
        fontWeight: FontWeight.w600,
        letterSpacing: -0.2,
        color: onSurface,
      ),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      elevation: 0,
      surfaceTintColor: Colors.transparent,
      backgroundColor: cardFill,
      modalBackgroundColor: cardFill,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
    ),
    cardTheme: CardThemeData(
      elevation: 0,
      color: cardFill,
      margin: EdgeInsets.zero,
      shape: overhopSquircleShape(
        kRadiusCard,
        side: BorderSide(color: hairline, width: 1),
      ),
    ),
    dialogTheme: DialogThemeData(
      elevation: 0,
      backgroundColor: cardFill,
      surfaceTintColor: Colors.transparent,
      shape: overhopSquircleShape(
        22,
        side: BorderSide(color: hairline, width: 1),
      ),
      titleTextStyle: (base.textTheme.titleLarge ?? const TextStyle()).copyWith(
        fontSize: 16,
        fontWeight: FontWeight.w600,
        letterSpacing: -0.2,
        color: onSurface,
      ),
      contentTextStyle: (base.textTheme.bodyMedium ?? const TextStyle()).copyWith(
        fontSize: 13.5,
        height: 1.5,
        color: onSurface,
      ),
      actionsPadding: const EdgeInsets.fromLTRB(16, 4, 16, 14),
    ),
    tooltipTheme: TooltipThemeData(
      decoration: ShapeDecoration(
        color: isDark ? const Color(0xFF2C323F) : const Color(0xFF1E232E),
        shape: overhopSquircleShape(
          8,
          side: BorderSide(
            color: isDark
                ? Colors.white.withValues(alpha: 0.12)
                : Colors.black.withValues(alpha: 0.08),
            width: 1,
          ),
        ),
      ),
      textStyle: (base.textTheme.bodySmall ?? const TextStyle()).copyWith(
        fontSize: 12,
        color: Colors.white,
      ),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      waitDuration: const Duration(milliseconds: 450),
    ),
    scrollbarTheme: ScrollbarThemeData(
      thickness: const WidgetStatePropertyAll<double>(5),
      radius: const Radius.circular(99),
      thumbColor: WidgetStateProperty.resolveWith<Color?>(
        (Set<WidgetState> states) {
          final double alpha = states.contains(WidgetState.dragged)
              ? 0.42
              : (states.contains(WidgetState.hovered) ? 0.30 : 0.18);
          return onSurfaceVariant.withValues(alpha: alpha);
        },
      ),
    ),
    checkboxTheme: CheckboxThemeData(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(5)),
      side: BorderSide(
        color: isDark
            ? Colors.white.withValues(alpha: 0.28)
            : Colors.black.withValues(alpha: 0.24),
        width: 1.4,
      ),
    ),
    popupMenuTheme: PopupMenuThemeData(
      elevation: 0,
      color: cardFill,
      surfaceTintColor: Colors.transparent,
      shape: overhopSquircleShape(
        14,
        side: BorderSide(color: hairline, width: 1),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        elevation: 0,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        textStyle: const TextStyle(
          fontWeight: FontWeight.w500,
          fontFamilyFallback: kCjkFallback,
        ),
        shape: overhopSquircleShape(12),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        elevation: 0,
        foregroundColor: onSurface,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        side: BorderSide(color: hairline, width: 1),
        textStyle: const TextStyle(
          fontWeight: FontWeight.w500,
          fontFamilyFallback: kCjkFallback,
        ),
        shape: overhopSquircleShape(12),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        textStyle: const TextStyle(
          fontWeight: FontWeight.w500,
          fontFamilyFallback: kCjkFallback,
        ),
        shape: overhopSquircleShape(10),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: inputFill,
      isDense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: hairline, width: 1),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: hairline, width: 1),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: primary, width: 1.5),
      ),
      errorBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: errorColor, width: 1),
      ),
      focusedErrorBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: errorColor, width: 1.5),
      ),
      disabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: hairline, width: 1),
      ),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      elevation: 4,
      backgroundColor: cardFill,
      contentTextStyle: base.textTheme.bodyMedium?.copyWith(
        color: onSurface,
      ),
      shape: overhopSquircleShape(
        14,
        side: BorderSide(color: hairline, width: 1),
      ),
    ),
  );
}

/// Attaches the CJK fallback chain to a finished theme.
ThemeData _withCjkFallback(ThemeData base) => base.copyWith(
      textTheme: withCjkFallback(base.textTheme),
      primaryTextTheme: withCjkFallback(base.primaryTextTheme),
    );

/// The dark-theme 1px hairline divider.
const Color kDarkDividerColor = Color(0x14FFFFFF);

/// The dark-theme row-hover fill.
const Color kDarkHoverFill = Color(0x0EFFFFFF);

/// The left-rail / status-bar surface for [theme].
Color surfaceRail(ThemeData theme) => theme.brightness == Brightness.dark
    ? const Color(0xFF111318)
    : kSurfaceRail;

/// The middle-pane surface for [theme].
Color surfaceList(ThemeData theme) => theme.brightness == Brightness.dark
    ? const Color(0xFF15181E)
    : kSurfaceList;

/// The shared surface of the detail pane (pure clean white in light mode).
const Color kPaneSurface = Color(0xFFFFFFFF);

/// The shared pane surface for [theme].
Color paneSurface(ThemeData theme) => theme.brightness == Brightness.dark
    ? const Color(0xFF1A1D24)
    : kPaneSurface;

/// The width of the seam between two panes (crisp 1px Overhop hairline).
const double kPaneSeam = 1;

/// The seam's fill in the light theme.
const Color kPaneSeamColor = kDividerColor;

/// The seam's fill for [theme].
Color paneSeamColor(ThemeData theme) => theme.brightness == Brightness.dark
    ? kDarkDividerColor
    : kPaneSeamColor;

/// An incoming bubble's fill on the desktop (quiet soft neutral grey).
const Color kIncomingBubbleFill = Color(0xFFF4F5F8);

/// [kIncomingBubbleFill] for [theme].
Color incomingBubbleFill(ThemeData theme) => theme.brightness == Brightness.dark
    ? const Color(0xFF232732)
    : kIncomingBubbleFill;

/// The diameter of the avatar drawn outside an incoming bubble (desktop).
const double kMessageAvatar = 26;

/// The hairline divider for [theme].
Color dividerColor(ThemeData theme) => theme.brightness == Brightness.dark
    ? kDarkDividerColor
    : kDividerColor;

/// The selected-row fill for [theme] — dynamically tracks active accent.
Color selectionFill(ThemeData theme) => theme.brightness == Brightness.dark
    ? theme.colorScheme.primary.withValues(alpha: 0.20)
    : theme.colorScheme.primary.withValues(alpha: 0.10);

/// The middle-pane list selection fill for [theme] — clean elevated surface.
Color selectionFillList(ThemeData theme) => theme.brightness == Brightness.dark
    ? const Color(0xFF262B36)
    : const Color(0xFFFFFFFF);

/// The row-hover fill for [theme].
Color hoverFill(ThemeData theme) =>
    theme.brightness == Brightness.dark ? kDarkHoverFill : kHoverFill;

/// The colour used to render each [MessageStatus].
Color statusColor(MessageStatus status) => switch (status) {
      MessageStatus.pending => const Color(0xFF8A93A5),
      MessageStatus.awaitingConfirm => kSeedColor,
      MessageStatus.transferring => const Color(0xFF2563EB),
      MessageStatus.done => const Color(0xFF16A34A),
      MessageStatus.failed => const Color(0xFFDC2626),
      MessageStatus.canceled => const Color(0xFF9CA3AF),
      MessageStatus.rejected => const Color(0xFFD97706),
    };

/// Primary accent constant (kept for compatibility; runtime UI reads
/// `Theme.of(context).colorScheme.primary`).
const Color accent = kSeedColor;

/// Soft accent fill behind chips and selected rows.
Color accentSoft(ThemeData theme) => selectionFill(theme);

/// Dangerous action — destructive text/icon actions.
const Color dangerAction = Color(0xFFDC2626);

/// Broken / damaged state — missing or corrupt file.
const Color dangerBroken = Color(0xFFD9603F);

/// Network status = up.
const Color statusNetwork = Color(0xFF2563EB);

/// Accent foreground guaranteed to stay legible on dark card/list surfaces.
Color readableAccent(ThemeData theme) => theme.brightness == Brightness.dark
    ? (Color.lerp(theme.colorScheme.primary, Colors.white, 0.36) ??
        theme.colorScheme.primary)
    : theme.colorScheme.primary;

/// Destructive foreground guaranteed to stay legible on dark card/list surfaces.
Color readableDanger(ThemeData theme) => theme.brightness == Brightness.dark
    ? const Color(0xFFFCA5A5)
    : dangerAction;

/// Network status = down.
Color statusNetworkOff(ThemeData theme) => theme.brightness == Brightness.dark
    ? theme.colorScheme.onSurfaceVariant
    : theme.colorScheme.outline;

/// Device connected emerald green.
const Color statusDeviceOn = Color(0xFF16A34A);

/// Device offline muted neutral.
Color statusDeviceOff(ThemeData theme) => theme.colorScheme.onSurfaceVariant;

/// The light card fill.
const Color kCardSurface = Color(0xFFFFFFFF);

/// The card fill for [theme].
Color cardSurface(ThemeData theme) => theme.brightness == Brightness.dark
    ? const Color(0xFF262B36)
    : kCardSurface;

/// The vertical gap between two phone cards.
const double kCardGap = 10;

/// A phone card's height.
const double kCardHeight = 67;

/// The horizontal page inset of a phone card.
const double kListRowPadding = 15;

/// The ring behind a device row's leading icon.
Color deviceRingFill(ThemeData theme, {required bool online}) => online
    ? statusDeviceOn.withValues(alpha: 0.13)
    : theme.colorScheme.surfaceContainerHighest;

/// Corner radius of a rail's selected-item capsule.
const double kRadiusNavItem = 12;

/// Horizontal inset of a rail's selected-item capsule.
const double kNavItemInset = 10;

/// Vertical gap between sections.
const double kSectionGap = 16;

/// Fill behind a search field.
const Color kSearchFill = Color(0xFFF3F5F8);
