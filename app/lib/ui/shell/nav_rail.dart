/// The left navigation rail (design §1.2 / §2.4 / §6).
///
/// It reads [ShellController] (which module is active), [HomeController]
/// (this device's alias + short fingerprint and the discovery error) and
/// [SettingsController] (the receiver mode), and writes back through
/// `selectModule` / [SettingsController.setAccepting] — the **single**
/// receive-mode write entry (P0-7), so the rail toggle persists exactly like the
/// settings switch (the earlier rail path never persisted).
///
/// **Layering (design §9.6):** imports only `package:flutter/*`, this package's
/// `domain/**`, `controllers/**` and `ui/**` — never `dart:io` / `dart:ffi` /
/// `lanlink_core` / `lanlink_store`.
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../../app_info.dart';
import '../../controllers/home_controller.dart';
import '../../controllers/settings_controller.dart';
import '../../domain/models.dart';
import '../../domain/peer_discovery.dart';
import '../format.dart';
import '../theme.dart';
import '../widgets/local_info_sheet.dart';
import '../widgets/overhop_widgets.dart';
import 'shell_controller.dart';
import 'shell_module.dart';

/// The height of one rail module entry (spec §2-D2: fixed `42`).
const double _navItemHeight = 42;

/// The 本机身份 card's height at the rail's foot (measured on the prototype).
const double _localCardHeight = 46;

/// The 本机身份 card's corner radius (12, as measured).
const double _localCardRadius = 12;

/// The 「本」 mark's square: 30×30, radius 10.
const double _localAvatarSize = 30;

/// The 「本」 mark's corner radius.
const double _localAvatarRadius = 10;

/// The identity card's name when the device has not been named yet — a
/// placeholder, not a guess (the sheet itself says 「（未命名）」).
const String _localAliasFallback = '本机';

/// The air above and below one entry, so the entries' pitch is 45.
const double _navItemGap = 1.5;

/// The centre-to-centre distance between two rail entries (`42 + 2 × 1.5`).
const double _navPitch = _navItemHeight + _navItemGap * 2;

/// The far-left rail: the brand row (`lanlink`), the four module entries, the
/// discovery error dot, the always-visible receiver toggle and — at its foot —
/// the 本机身份 card that opens the 本机信息 sheet (the same sheet 设置 uses).
///
/// The top row is **brand only** and the foot carries **the identity** — one
/// device name in the whole rail, printed once, at the bottom.
class NavRail extends StatelessWidget {
  /// Creates the rail.
  ///
  /// [collapsed] shows icons only (design §6.1, used at compact and narrow
  /// widths); labels become tooltips.
  const NavRail({
    super.key,
    required this.controller,
    required this.home,
    required this.settings,
    this.collapsed = false,
  });

  /// The shared shell state (current module).
  final ShellController controller;

  /// The app-level home state (identity, error).
  final HomeController home;

  /// The app-level settings state — the **only** writer of the receiver mode.
  final SettingsController settings;

  /// Whether to draw the icons-only (64px) variant.
  final bool collapsed;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge(<Listenable>[controller, home, settings]),
      builder: (BuildContext context, Widget? child) {
        final ThemeData theme = Theme.of(context);
        return Container(
          width: collapsed ? kRailCollapsedWidth : kRailWidth,
          color: surfaceRail(theme),
          child: Material(
            // A transparent Material so the rail items' ink / hover highlight
            // shows *above* the rail's opaque surface colour (PRD §2.5);
            // without it the ink would be painted on the Scaffold's Material,
            // hidden behind this Container.
            type: MaterialType.transparency,
            child: SafeArea(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Expanded(
                    child: SingleChildScrollView(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: <Widget>[
                          _brandRow(theme),
                          SizedBox(height: collapsed ? 8 : kSectionGap),
                          // 0.2.66 (spec §2-B/§2-D2): the four entries are one
                          // `Stack` whose white hairline slider **slides** between
                          // them, instead of four rows each fading their own fill.
                          _navItems(context),
                        ],
                      ),
                    ),
                  ),
                  if (home.error != null || home.warning != null)
                    _errorIndicator(context, theme),
                  SizedBox(height: collapsed ? 4 : 8),
                  _receiveMode(context, theme),
                  _localIdentityCard(context, theme),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  /// The rail's head — **brand only**: the vector Overhop `3A` mark +
  /// [kAppName], on the shared [kPaneHeaderHeight] line.
  ///
  /// **Why the device name is not here (UI review).** This row used to be a
  /// device identity head (`My Laptop` + `A182C3D4`), and the 本机身份 card at
  /// the rail's foot printed the *same* alias again — one machine, two names,
  /// six centimetres apart. The ruling was 「品牌归品牌、身份归身份」: the top
  /// says whose app this is, the bottom says which machine it is, and the device
  /// name appears **exactly once** in the rail (the card).
  ///
  /// Drawn directly with [CustomPaint] (`_OverhopBrandMarkPainter`) instead of
  /// `Image.asset` so it stays resolution-independent at 22×22 and does not
  /// alter `find.byType(Image)` counts in existing desktop widget tests.
  ///
  /// It is deliberately **not tappable**: there is nothing behind a logo, and a
  /// dead-looking tap target in the header is worse than none.
  Widget _brandRow(ThemeData theme) {
    final Widget mark = CustomPaint(
      key: const ValueKey<String>('nav-rail-brand-mark'),
      size: const Size.square(22),
      painter: _OverhopBrandMarkPainter(
        dark: theme.brightness == Brightness.dark,
      ),
    );
    return SizedBox(
      // Exactly the middle / right pane header height (spec §2-B) — the three
      // columns' hairline rules still read as one line across the window.
      height: kPaneHeaderHeight,
      child: Padding(
        // The same 12 dp inset the old identity head used, so the mark's optical
        // position did not move with the copy change.
        padding: EdgeInsets.symmetric(horizontal: collapsed ? 0 : 12),
        child: collapsed
            // 64 dp rail: the wordmark cannot fit, so the mark stands alone —
            // the same degradation the identity head and the local card use.
            // The tooltip keeps the name reachable (it is the only thing the
            // mark stands for).
            ? Tooltip(message: kAppName, child: Center(child: mark))
            : Row(
                children: <Widget>[
                  mark,
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      // Never a second hand-written 'lanlink' — the constant is
                      // guarded against pubspec by its own test.
                      kAppName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w600,
                        letterSpacing: -0.2,
                        color: theme.colorScheme.onSurface,
                      ),
                    ),
                  ),
                ],
              ),
      ),
    );
  }

  /// The four module entries plus the **sliding** selected slider (spec §2-D2).
  ///
  /// One `Stack`: a white 1 px hairline squircle rides on
  /// [AnimatedPositioned.top] between four fixed-42 entries (`42 + 2 × 1.5 = 45`
  /// pitch, which is why the offset is `index * 45.0`). Switching modules now
  /// moves one card up or down instead of cross-fading two fills — the motion is
  /// [kMotionBase] / [kCurveOutExpo], i.e. bounded, so `pumpAndSettle` settles.
  Widget _navItems(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    const List<ShellModule> modules = ShellModule.values;
    final int selectedIndex = modules.indexOf(controller.module);
    final double inset = collapsed ? 8 : kNavItemInset;
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: inset),
      child: SizedBox(
        height: modules.length * _navPitch,
        child: Stack(
          children: <Widget>[
            AnimatedPositioned(
              duration: kMotionBase,
              curve: kCurveOutExpo,
              top: selectedIndex * _navPitch + _navItemGap,
              left: 0,
              right: 0,
              height: _navItemHeight,
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: ShapeDecoration(
                    color: cardSurface(theme),
                    shape: overhopSquircleShape(
                      kRadiusNavItem,
                      side: BorderSide(color: dividerColor(theme), width: 1),
                    ),
                  ),
                ),
              ),
            ),
            for (int i = 0; i < modules.length; i++)
              Positioned(
                top: i * _navPitch,
                left: 0,
                right: 0,
                height: _navPitch,
                child: _navItem(context, modules[i]),
              ),
          ],
        ),
      ),
    );
  }

  /// One module entry: highlight = brand fill + brand icon + bold label
  /// (PRD §1.2).
  ///
  /// The fill itself is drawn **once**, by the slider in [_navItems]; this row
  /// paints only its icon and label, and keeps the ink / hover feedback.
  Widget _navItem(BuildContext context, ShellModule module) {
    final ThemeData theme = Theme.of(context);
    final bool selected = controller.module == module;
    final Color primary = theme.colorScheme.primary;
    final Color foreground =
        selected ? primary : theme.colorScheme.onSurfaceVariant;

    final Widget row = SizedBox(
      height: _navItemHeight,
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: collapsed ? 0 : 11),
        child: collapsed
            ? Center(child: Icon(module.icon, size: 20, color: foreground))
            : Row(
                children: <Widget>[
                  Icon(module.icon, size: 19, color: foreground),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      module.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color:
                            selected ? theme.colorScheme.onSurface : foreground,
                        fontWeight:
                            selected ? FontWeight.w500 : FontWeight.w400,
                      ),
                    ),
                  ),
                ],
              ),
      ),
    );

    final Widget tappable = OverhopPressScale(
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          onTap: () => controller.selectModule(module),
          customBorder: overhopSquircleShape(kRadiusNavItem),
          child: row,
        ),
      ),
    );
    final Widget item = Padding(
      padding: const EdgeInsets.symmetric(vertical: _navItemGap),
      child: tappable,
    );
    return collapsed ? Tooltip(message: module.label, child: item) : item;
  }

  /// The always-visible receiver toggle at the rail's foot (PRD §1.2 / P0-7).
  ///
  /// The caption spells out the two things the toggle's semantics are not
  /// obvious about (P0-7 follow-up after a real-device walkthrough): the choice
  /// is **remembered** (next launch is still "on"), and while it is **off** an
  /// incoming transfer is refused outright — the sender then sees "被拒绝". It
  /// is an explanation, not a warning ([kReceiveModeNote]).
  ///
  /// While the settings are still loading ([SettingsController.ready] `false`)
  /// the toggle is **disabled and greyed** — never clickable-but-inert, which
  /// would be the UI lying about what a tap does.
  Widget _receiveMode(BuildContext context, ThemeData theme) {
    final bool accepting = settings.accepting;
    final bool enabled = settings.ready;
    final String label = accepting ? '接收已开启' : '接收已关闭';
    final Color color = !enabled
        ? theme.disabledColor
        : accepting
            ? statusColor(MessageStatus.done)
            : theme.colorScheme.onSurfaceVariant;

    final Widget icon = Icon(
      accepting ? Icons.wifi_tethering : Icons.wifi_tethering_off,
      color: color,
    );

    // docs/19 §9-C: **one line, not a paragraph.** The caption used to sit in the
    // rail permanently (up to three wrapped lines) and was the tallest thing in
    // the rail's foot; the same explanation is already on the settings page and
    // in this toggle's tooltip. So the visible part is now icon + state, and the
    // explanation is one hover away.
    final Widget tappable = collapsed
        ? Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: OverhopPressScale(
              enabled: enabled,
              pressedScale: 0.96,
              child: Material(
                type: MaterialType.transparency,
                child: InkWell(
                  customBorder: overhopSquircleShape(kRadiusNavItem),
                  onTap: enabled
                      ? () => unawaited(settings.setAccepting(!accepting))
                      : null,
                  child: SizedBox(
                    height: 44,
                    child: Center(child: icon),
                  ),
                ),
              ),
            ),
          )
        : Padding(
            padding: const EdgeInsets.fromLTRB(8, 2, 8, 8),
            child: OverhopPressScale(
              enabled: enabled,
              pressedScale: 0.98,
              child: Material(
                color: cardSurface(theme),
                shape: overhopSquircleShape(
                  kRadiusNavItem,
                  side: BorderSide(color: dividerColor(theme), width: 1),
                ),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  customBorder: overhopSquircleShape(kRadiusNavItem),
                  onTap: enabled
                      ? () => unawaited(settings.setAccepting(!accepting))
                      : null,
                  child: Padding(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: <Widget>[
                        Expanded(
                          child: Text(
                            label,
                            maxLines: 1,
                            softWrap: false,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: color,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        OverhopSwitch(
                          value: accepting,
                          compact: true,
                          onChanged: enabled
                              ? (bool v) => unawaited(settings.setAccepting(v))
                              : null,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          );
    // The caption cannot fit in the collapsed (64px) rail, so the full meaning
    // always also lives in a tooltip — including on the expanded toggle, so it
    // is reachable by hover there too.
    return Tooltip(
      message: enabled ? '$label\n$kReceiveModeNote' : '接收设置加载中…',
      child: tappable,
    );
  }

  /// The **本机身份 card** at the rail's foot (below the receive toggle).
  ///
  /// It is the prototype's third door to the 本机信息 sheet — the one that
  /// answers "what do I type on the other machine?" without leaving the module
  /// you are in. The sheet itself is **not** reimplemented here: it is
  /// [showLocalInfoSheet], the same destination the phone's `NetworkStatusRow`
  /// and the 设置 page's 本机信息 row open, with the same fallbacks.
  ///
  /// **What it prints (UI review, 2026-12): 名字 + 8 位短指纹.**
  ///
  /// * line 1 — the device alias (`本机` when unnamed, the same placeholder the
  ///   sheet's own `（未命名）` complements);
  /// * line 2 — the **short fingerprint** (`PeerDevice.fingerprint` normalised
  ///   and cut to 8 upper-case hex chars by [shortFingerprint]). Omitted
  ///   entirely when no fingerprint is known — a blank line would read as a
  ///   rendering bug, and there is nothing honest to put there.
  ///
  /// It used to print `名字 / <ip>:<port>`. The address was ~98 px of dense
  /// digits in a 152 px card (it already ellipsised at 168), it changed with
  /// every DHCP lease, and the rail is only 168 wide — so per the ruling it
  /// moved into the 本机信息 sheet, which is where a value you *copy out* belongs.
  /// The **fingerprint** is what stays: it is the machine's stable identity and
  /// the thing the other end shows for you, so it is the one that must be
  /// readable without opening anything. The address survives in the tooltip (a
  /// hover, not a second on-screen copy) for the "read it out loud" case.
  ///
  /// **One data source.** Alias / fingerprint / address all come from
  /// `home.discoveryStatus` — the rail already listens to [home], and no new
  /// controller or cached copy is introduced: a second copy of "what am I"
  /// is a second thing that can be stale.
  ///
  /// **This is the only place in the rail that names this device.** The top row
  /// is brand only ([_brandRow]); `home_page_test` pins the count at exactly 1.
  ///
  /// **Collapsed (64 px).** The text lines cannot fit, so the row degrades to
  /// the 30×30 「本」 mark alone, wrapped in a tooltip that carries the alias;
  /// the tap still opens the sheet.
  Widget _localIdentityCard(BuildContext context, ThemeData theme) {
    final DiscoveryStatus status = home.discoveryStatus;
    final String alias = (status.selfAlias ?? '').trim();
    final String name = alias.isEmpty ? _localAliasFallback : alias;
    // The 8-hex short fingerprint — `null` (not '') when we do not have one, so
    // the card can leave the line out instead of drawing an empty Text.
    final String rawFingerprint = (status.selfFingerprint ?? '').trim();
    final String? shortFp =
        rawFingerprint.isEmpty ? null : shortFingerprint(rawFingerprint);
    // Only the *tooltip* still spells the address out: `<ip>:<port>` with no
    // spaces around the colon, the same spelling the 设置 page's 本机信息 row and
    // every terminal in the docs use. No port yet is a real state (the NIC is
    // not chosen) — then it is the address alone, never `: 0`.
    final String address = status.selfAddress ?? kSelfAddressUnknown;
    final String addressLine =
        status.selfPort == null ? address : '$address:${status.selfPort}';

    final Color primary = theme.colorScheme.primary;
    final Widget avatar = Container(
      width: _localAvatarSize,
      height: _localAvatarSize,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        // primary @ 11% — the same soft accent fill the chips use, so the mark
        // follows the active accent instead of hard-coding a blue.
        color: primary.withValues(alpha: 0.11),
        borderRadius: BorderRadius.circular(_localAvatarRadius),
      ),
      // A glyph, not an emoji: the emoji would render differently on every
      // platform and would not take the accent colour.
      child: Text(
        '本',
        style: theme.textTheme.labelMedium?.copyWith(
          fontSize: 12.5,
          fontWeight: FontWeight.w600,
          color: primary,
          height: 1,
        ),
      ),
    );

    if (collapsed) {
      return Tooltip(
        // The alias (the card's only text) plus the address, which is the one
        // fact the collapsed rail has no room to paint.
        message: '$name\n$addressLine',
        child: Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Center(
            child: OverhopPressScale(
              pressedScale: 0.98,
              child: Material(
                type: MaterialType.transparency,
                child: InkWell(
                  key: const ValueKey<String>('rail-local-identity'),
                  onTap: () => _openLocalInfo(context),
                  customBorder: overhopSquircleShape(_localAvatarRadius),
                  hoverColor:
                      theme.colorScheme.onSurface.withValues(alpha: 0.045),
                  // The mark stays 30×30; only the **hit** box is grown to
                  // HIG's 44, so the collapsed rail is not a 30 dp target.
                  child: SizedBox(
                    width: 44,
                    height: 44,
                    child: Center(child: avatar),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    return Padding(
      // Same 8 px content inset as the receive card above it, so the two cards
      // share one left/right edge (the rail's 168 − 16 = 152 content width).
      padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
      child: Tooltip(
        // The card itself says who I am (alias + short fingerprint); the
        // tooltip adds the one thing that no longer fits — `<ip>:<port>` — so
        // hovering still lets you read the address out loud without opening the
        // sheet.
        message: '$name\n$addressLine',
        child: OverhopPressScale(
          pressedScale: 0.98,
          child: Material(
            key: const ValueKey<String>('rail-local-identity'),
            color: cardSurface(theme),
            shape: overhopSquircleShape(
              _localCardRadius,
              side: BorderSide(color: dividerColor(theme), width: 1),
            ),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: () => _openLocalInfo(context),
              hoverColor: theme.colorScheme.onSurface.withValues(alpha: 0.045),
              child: SizedBox(
                height: _localCardHeight,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: Row(
                    children: <Widget>[
                      avatar,
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Text(
                              name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodySmall?.copyWith(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w500,
                                color: theme.colorScheme.onSurface,
                              ),
                            ),
                            const SizedBox(height: 1),
                            // Line 2 = the 8-hex short fingerprint, or nothing
                            // at all when we do not have one (see the doc on
                            // this method: an empty line reads as a bug).
                            if (shortFp != null)
                              Text(
                                shortFp,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  fontSize: 11,
                                  letterSpacing: 0.2,
                                  fontFeatures: const <FontFeature>[
                                    // Hex + digits: tabular so the 8 chars keep
                                    // one width when the card is resized.
                                    FontFeature.tabularFigures(),
                                  ],
                                  color: theme.colorScheme.onSurfaceVariant,
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Opens the shared 本机信息 sheet with the same fallbacks the other two
  /// doors use (`settings_body.dart`'s row, `list_pane.dart`'s status row).
  void _openLocalInfo(BuildContext context) {
    final DiscoveryStatus status = home.discoveryStatus;
    unawaited(
      showLocalInfoSheet(
        context,
        alias: status.selfAlias ?? kSelfAliasUnknown,
        address: status.selfAddress ?? kSelfAddressUnknown,
        port: status.selfPort ?? 0,
        fingerprint: status.selfFingerprint ?? '',
      ),
    );
  }

  /// The rail's discovery-error marker (PRD §6: the error must be visible from
  /// any module, not only the conversation list). Also covers a degraded
  /// receiving warning (e.g. the Android multicast lock) via [HomeController.warning].
  Widget _errorIndicator(BuildContext context, ThemeData theme) {
    final String message = home.error ?? home.warning ?? '';
    final bool isDark = theme.brightness == Brightness.dark;
    final Color foreground = isDark ? const Color(0xFFFCA5A5) : dangerAction;
    final Color tint = dangerAction.withValues(alpha: isDark ? 0.16 : 0.10);
    final Widget body = collapsed
        ? SizedBox(
            height: 36,
            child: Center(
              child: Container(
                width: 9,
                height: 9,
                decoration: BoxDecoration(
                  color: statusColor(MessageStatus.failed),
                  shape: BoxShape.circle,
                ),
              ),
            ),
          )
        : Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            child: Row(
              children: <Widget>[
                Container(
                  width: 8,
                  height: 8,
                  decoration: BoxDecoration(
                    color: statusColor(MessageStatus.failed),
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '设备发现异常',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: foreground,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              ],
            ),
          );
    return Tooltip(
      message: message.isEmpty ? '设备发现异常' : message,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        // Material (not DecoratedBox + ShapeDecoration) so nav_rail_capsule_test
        // keeps seeing only the one active-module slider fill.
        child: Material(
          color: tint,
          shape: overhopSquircleShape(10),
          clipBehavior: Clip.antiAlias,
          child: body,
        ),
      ),
    );
  }
}

/// Pure-2D vector painter for the Overhop `3A` brand mark (512×512 design
/// coordinates scaled to the target square).
class _OverhopBrandMarkPainter extends CustomPainter {
  const _OverhopBrandMarkPainter({required this.dark});

  final bool dark;

  @override
  void paint(Canvas canvas, Size size) {
    final double edge = size.width < size.height ? size.width : size.height;
    final Rect rect = Offset.zero & size;
    final double radius = edge * 0.24;

    // 1. Dark squircle plate: #121824 (top) -> #0B0F17 (bottom).
    final RRect plate = RRect.fromRectAndRadius(rect, Radius.circular(radius));
    final Paint platePaint = Paint()
      ..isAntiAlias = true
      ..shader = const LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: <Color>[Color(0xFF121824), Color(0xFF0B0F17)],
      ).createShader(rect);
    canvas.drawRRect(plate, platePaint);

    // 2. Vector `3A` mark geometry in 512×512 coordinates.
    canvas.save();
    canvas.scale(size.width / 512.0, size.height / 512.0);

    // Outer 45° chamfered chevron: #38BDF8 at (100,412) -> #2563EB at (412,100).
    final Path outerChevron = Path()
      ..moveTo(184, 116)
      ..lineTo(396, 116)
      ..lineTo(396, 328)
      ..lineTo(344, 380)
      ..lineTo(344, 168)
      ..lineTo(132, 168)
      ..close();
    final Paint outerPaint = Paint()
      ..isAntiAlias = true
      ..shader = const LinearGradient(
        begin: Alignment.bottomLeft,
        end: Alignment.topRight,
        colors: <Color>[Color(0xFF38BDF8), Color(0xFF2563EB)],
      ).createShader(const Rect.fromLTRB(100, 100, 412, 412));
    canvas.drawPath(outerChevron, outerPaint);

    // Inner 45° chamfered chevron: solid #FFFFFF.
    final Path innerChevron = Path()
      ..moveTo(168, 224)
      ..lineTo(288, 224)
      ..lineTo(288, 344)
      ..lineTo(236, 396)
      ..lineTo(236, 276)
      ..lineTo(116, 276)
      ..close();
    final Paint innerPaint = Paint()
      ..isAntiAlias = true
      ..color = const Color(0xFFFFFFFF);
    canvas.drawPath(innerChevron, innerPaint);

    // Origin diamond node: solid #38BDF8.
    final Path diamond = Path()
      ..moveTo(150, 328)
      ..lineTo(184, 362)
      ..lineTo(150, 396)
      ..lineTo(116, 362)
      ..close();
    final Paint diamondPaint = Paint()
      ..isAntiAlias = true
      ..color = const Color(0xFF38BDF8);
    canvas.drawPath(diamond, diamondPaint);

    canvas.restore();

    // 3. Subtle 1px inner border in dark mode so the badge separates crisply
    // from the dark navigation rail.
    if (dark) {
      final double innerRadius = (radius - 0.5).clamp(0.0, edge);
      final RRect border = RRect.fromRectAndRadius(
        rect.deflate(0.5),
        Radius.circular(innerRadius),
      );
      final Paint borderPaint = Paint()
        ..isAntiAlias = true
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.0
        ..color = Colors.white.withValues(alpha: 0.14);
      canvas.drawRRect(border, borderPaint);
    }
  }

  @override
  bool shouldRepaint(_OverhopBrandMarkPainter oldDelegate) =>
      oldDelegate.dark != dark;
}
