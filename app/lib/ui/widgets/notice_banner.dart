/// The persistent informational banner (P0-7 follow-up), styled with Overhop UI
/// flat neutral surface, 1px hairline, and bounded entrance motion.
///
/// Layering (M4 §8.1): `ui/**` imports only `package:flutter/**` and this
/// package's `domain/**`; never `lanlink_core` / `lanlink_store` / `dart:io`.
library;

import 'package:flutter/material.dart';

import '../theme.dart';
import 'fade_in.dart';

/// A full-width neutral info strip with an optional dismiss action.
class NoticeBanner extends StatelessWidget {
  /// Creates a notice banner.
  const NoticeBanner({
    super.key,
    required this.message,
    this.onDismiss,
    this.dismissLabel = '知道了',
    this.icon = Icons.info_outline,
  });

  /// The human-readable message.
  final String message;

  /// Called when the dismiss action is tapped, or `null` to omit it.
  final VoidCallback? onDismiss;

  /// The dismiss button label.
  final String dismissLabel;

  /// The leading icon.
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final VoidCallback? dismiss = onDismiss;
    return FadeIn(
      duration: kMotionBase,
      offset: const Offset(0, -4),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        child: Material(
          color: cardSurface(theme),
          shape: overhopSquircleShape(
            12,
            side: BorderSide(color: dividerColor(theme), width: 1),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Row(
              children: <Widget>[
                Container(
                  width: 26,
                  height: 26,
                  alignment: Alignment.center,
                  decoration: ShapeDecoration(
                    color: scheme.surfaceContainer,
                    shape: overhopSquircleShape(8),
                  ),
                  child: Icon(icon, size: 15, color: scheme.onSurfaceVariant),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    message,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurface,
                      height: 1.4,
                    ),
                  ),
                ),
                if (dismiss != null) ...<Widget>[
                  const SizedBox(width: 6),
                  TextButton(
                    onPressed: dismiss,
                    style: TextButton.styleFrom(
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      minimumSize: const Size(0, 30),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 4,
                      ),
                    ),
                    child: Text(dismissLabel),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
