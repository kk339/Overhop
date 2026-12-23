/// The persistent error banner (spec §2 `error_banner.dart`, PRD §4.1 / E10).
///
/// A pure view: a human-readable message plus an optional retry action. It is
/// meant to stay pinned at the top of a page (发现层失败不静默, A2-14) rather
/// than to disappear on its own — the controller owns when it is shown.
///
/// Layering (M4 §8.1): `ui/**` imports only `package:flutter/**` and this
/// package's `domain/**`; never `lanlink_core` / `lanlink_store` / `dart:io`.
library;

import 'package:flutter/material.dart';

import '../theme.dart';

/// An inset error banner card with an optional retry button.
class ErrorBanner extends StatelessWidget {
  /// Creates an error banner.
  ///
  /// [onRetry] = `null` hides the action (an unrecoverable error); when given, a
  /// button labelled [retryLabel] is shown.
  const ErrorBanner({
    super.key,
    required this.message,
    this.onRetry,
    this.retryLabel = '重试',
    this.icon = Icons.error_outline_rounded,
    this.onDismiss,
  });

  /// The human-readable error text.
  final String message;

  /// Called when retry is tapped, or `null` to omit the action.
  final VoidCallback? onRetry;

  /// The retry button label.
  final String retryLabel;

  /// The leading icon.
  final IconData icon;

  /// Optional callback to dismiss the banner (omitted for hard errors).
  final VoidCallback? onDismiss;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final bool isDark = theme.brightness == Brightness.dark;
    final Color foreground = isDark ? const Color(0xFFFCA5A5) : dangerAction;
    final VoidCallback? retry = onRetry;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
      child: DecoratedBox(
        decoration: ShapeDecoration(
          color: dangerAction.withValues(alpha: isDark ? 0.16 : 0.08),
          shape: overhopSquircleShape(
            12,
            side: BorderSide(
              color: dangerAction.withValues(alpha: isDark ? 0.36 : 0.24),
              width: 1,
            ),
          ),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Row(
            children: <Widget>[
              Icon(icon, size: 18, color: foreground),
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
              if (retry != null) ...<Widget>[
                const SizedBox(width: 6),
                TextButton(
                  onPressed: retry,
                  style: TextButton.styleFrom(
                    foregroundColor: foreground,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 6,
                    ),
                    minimumSize: const Size(0, 32),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: Text(retryLabel),
                ),
              ],
              if (onDismiss != null) ...<Widget>[
                const SizedBox(width: 2),
                IconButton(
                  key: const ValueKey<String>('error-banner-dismiss'),
                  tooltip: '关闭提示',
                  onPressed: onDismiss,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints.tightFor(
                    width: 28,
                    height: 28,
                  ),
                  iconSize: 16,
                  visualDensity: VisualDensity.compact,
                  icon: Icon(
                    Icons.close_rounded,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
