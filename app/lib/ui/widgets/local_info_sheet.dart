/// The phone's **本机信息 sheet** (docs/18 §3.3) — device alias, LAN address,
/// port and fingerprint, sliding **up from the bottom**, full-bleed across the
/// screen width, over a dimmed backdrop.
///
/// **No QR code** — the user ruled "add it when there is a real scan-to-pair
/// landing" (§3.3), so this sheet deliberately draws none. Do not add one here
/// without that landing existing.
///
/// **What is measured vs taken as a tier** (the rule we keep: don't dress a guess
/// up as a measurement):
///  * **full-bleed** — measured: the Flix sheet's top row spans the full 1200px
///    screenshot width (its edges are the screen edges, not a floating card);
///  * **backdrop** — the *composite* was measured as `#CCCCCC` over our
///    `#EEEFF4` page. The scrim's own colour was **not** measured, so the barrier
///    below is **derived** (black at ~14%) to reproduce that composite. Labelled
///    as derived, not measured.
///  * **top corner radius** — the corners **are** rounded (visible in the shot)
///    but the **radius was not measured**. This takes `kRadiusCard` (12) **as a
///    tier**, chosen because it already exists in the app rather than picking an
///    arbitrary 12-or-16 — **it is not a measured value.**
///
/// **The footer's two actions** (bottom-right, 36 high, radius 10, 8 apart):
///  * **复制地址** writes `IP:端口` — the *whole* string the other machine's
///    「手动添加设备」 field wants, so it is copied in one piece rather than as two
///    halves the user has to re-join. With no real address (`''`, `0.0.0.0`, or
///    [kSelfAddressUnknown]) the button is **disabled**: pasting a Chinese
///    sentence where a peer address belongs is worse than no button.
///  * **完成** closes the sheet.
///
/// **Why the copy button also relabels itself**: the notice goes through
/// [showTransientNoticeOn] — the app's single transient mechanism — but this is a
/// *modal route*, and the Scaffold that owns the messenger sits **under** the
/// sheet's barrier, so that toast comes up dimmed and behind the very surface
/// being looked at. `manual_peer_dialog.dart` hit the same wall and settled on an
/// in-place confirmation; here it is the label itself (「复制地址」→「已复制」),
/// which cannot be missed and needs no timer.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../format.dart';
import '../notices.dart';
import '../theme.dart';
import 'overhop_widgets.dart';

/// Identifies the sheet for tests (`find.byKey(kLocalInfoSheetKey)`).
const Key kLocalInfoSheetKey = ValueKey<String>('local-info-sheet');

/// One label/value line in the sheet.
class _Field extends StatelessWidget {
  const _Field({
    required this.label,
    required this.value,
    this.monospace = false,
  });

  final String label;
  final String value;
  final bool monospace;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final TextStyle? valueStyle = monospace
        ? theme.textTheme.bodyMedium?.copyWith(
            fontFamily: 'Consolas',
            fontFamilyFallback: const <String>['monospace'],
            fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
          )
        : theme.textTheme.bodyMedium;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SizedBox(
            width: 82,
            child: Text(
              label,
              style: theme.textTheme.bodySmall
                  ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: SelectableText(
              value,
              style: valueStyle,
            ),
          ),
        ],
      ),
    );
  }
}

/// The sheet body: alias / address / port / fingerprint, plus the two actions.
class LocalInfoSheet extends StatefulWidget {
  /// Creates the sheet body.
  const LocalInfoSheet({
    super.key,
    required this.alias,
    required this.address,
    required this.port,
    required this.fingerprint,
  });

  /// This device's display name.
  final String alias;

  /// This device's LAN address, or a placeholder when the NIC is not chosen yet.
  final String address;

  /// The listening port.
  final int port;

  /// This device's identity fingerprint.
  final String fingerprint;

  @override
  State<LocalInfoSheet> createState() => _LocalInfoSheetState();
}

class _LocalInfoSheetState extends State<LocalInfoSheet> {
  /// True once a real `IP:端口` has reached the clipboard.
  bool _copied = false;

  /// The one-line endpoint this sheet may honestly copy, or `null`.
  ///
  /// Three states collapse into "nothing to copy": `''` (no NIC chosen), `0.0.0.0`
  /// (bound to every NIC — an address nobody types at the other end) and
  /// [kSelfAddressUnknown] (the placeholder this sheet is handed for that state).
  /// Anything else is copied verbatim — this is a "is this a fact" test, not a
  /// validator.
  String? get _copyableEndpoint {
    final String address = widget.address.trim();
    if (address.isEmpty ||
        address == '0.0.0.0' ||
        address == kSelfAddressUnknown) {
      return null;
    }
    return '$address:${widget.port}';
  }

  /// Copies `IP:端口` and says so.
  Future<void> _copyEndpoint() async {
    final String? endpoint = _copyableEndpoint;
    if (endpoint == null) {
      return;
    }
    // Captured **before** the await: a notice shown after a clipboard write must
    // not reach for a context that may already be unmounted (see notices.dart).
    final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);
    await Clipboard.setData(ClipboardData(text: endpoint));
    if (!mounted) {
      return;
    }
    setState(() => _copied = true);
    showTransientNoticeOn(messenger, '已复制：$endpoint');
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final Color line = dividerColor(theme);
    final String? endpoint = _copyableEndpoint;
    final double maxHeight = MediaQuery.sizeOf(context).height * 0.9;
    return Container(
      width: double.infinity,
      constraints: BoxConstraints(maxHeight: maxHeight),
      decoration: BoxDecoration(
        borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
        border: Border(top: BorderSide(color: line, width: 1)),
      ),
      child: SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
          child: Align(
            alignment: Alignment.topCenter,
            heightFactor: 1,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 560),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  // The drag handle: also the visual cue that this came up from below.
                  Center(
                    child: Container(
                      width: 36,
                      height: 4,
                      decoration: BoxDecoration(
                        color: theme.colorScheme.onSurfaceVariant
                            .withValues(alpha: 0.30),
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    kLocalInfoTitle,
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                      letterSpacing: -0.2,
                    ),
                  ),
                  const SizedBox(height: 12),
                  DecoratedBox(
                    decoration: ShapeDecoration(
                      color: theme.colorScheme.surfaceContainer,
                      shape: overhopSquircleShape(
                        14,
                        side: BorderSide(color: line, width: 1),
                      ),
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        _Field(label: '设备别名', value: widget.alias),
                        Divider(height: 1, thickness: 1, color: line),
                        _Field(
                          label: '本机 IP',
                          value: widget.address,
                          monospace: true,
                        ),
                        Divider(height: 1, thickness: 1, color: line),
                        _Field(
                          label: '端口',
                          value: '${widget.port}',
                          monospace: true,
                        ),
                        Divider(height: 1, thickness: 1, color: line),
                        _Field(
                          label: '指纹',
                          value: widget.fingerprint,
                          monospace: true,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: <Widget>[
                      OverhopPressScale(
                        enabled: endpoint != null,
                        child: OutlinedButton(
                          onPressed: endpoint == null ? null : _copyEndpoint,
                          style: OutlinedButton.styleFrom(
                            minimumSize: const Size(0, 42),
                            padding: const EdgeInsets.symmetric(horizontal: 16),
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            backgroundColor: cardSurface(theme),
                            foregroundColor: theme.colorScheme.onSurface,
                            side: BorderSide(color: line, width: 1),
                            shape: overhopSquircleShape(12),
                          ),
                          child: Text(_copied ? '已复制' : '复制地址'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      OverhopPressScale(
                        child: FilledButton(
                          onPressed: () => Navigator.of(context).pop(),
                          style: FilledButton.styleFrom(
                            minimumSize: const Size(0, 42),
                            padding: const EdgeInsets.symmetric(horizontal: 18),
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            backgroundColor: theme.colorScheme.primary,
                            foregroundColor: theme.colorScheme.onPrimary,
                            shape: overhopSquircleShape(12),
                          ),
                          child: const Text('完成'),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Slides the local-info sheet up from the bottom.
///
/// Full-bleed by construction: a modal bottom sheet spans the whole width unless
/// constrained, and this adds no width constraint (docs/18 §3.3).
Future<void> showLocalInfoSheet(
  BuildContext context, {
  required String alias,
  required String address,
  required int port,
  required String fingerprint,
}) {
  final ThemeData theme = Theme.of(context);
  final bool isDark = theme.brightness == Brightness.dark;
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    // Light mode keeps 0x24000000 (derived from the measured composite, pinned
    // by `local_info_sheet_test.dart`); dark mode uses a richer scrim.
    barrierColor: isDark ? const Color(0x66000000) : const Color(0x24000000),
    backgroundColor: cardSurface(theme),
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (BuildContext sheetContext) => LocalInfoSheet(
      key: kLocalInfoSheetKey,
      alias: alias,
      address: address,
      port: port,
      fingerprint: fingerprint,
    ),
  );
}
