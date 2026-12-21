/// The single status renderer (spec §2 `status_chip.dart`, §8.4), upgraded to
/// Overhop soft-tinted pill geometry while remaining strictly animation-free so
/// widget tests calling `pumpAndSettle` never hang.
///
/// Layering (M4 §8.1): `ui/**` imports only `package:flutter/**` and this
/// package's `domain/**`; never `lanlink_core` / `lanlink_store` / `dart:io`.
library;

import 'package:flutter/material.dart';

import '../../domain/models.dart';
import '../format.dart';
import '../theme.dart';

/// Renders a [MessageStatus] as its unique copy + colour.
class StatusChip extends StatelessWidget {
  /// Creates a status chip.
  const StatusChip({
    super.key,
    required this.status,
    this.compact = false,
    this.labelOverride,
  });

  /// The lifecycle state to render.
  final MessageStatus status;

  /// Whether to drop the leading dot and show the label only.
  final bool compact;

  /// Optional label replacing the default [statusText] copy (e.g. live inbound
  /// stages `正在接收` / `正在校验…` / `正在保存…`).
  final String? labelOverride;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final Color color = switch (status) {
      MessageStatus.awaitingConfirm ||
      MessageStatus.transferring =>
        theme.colorScheme.primary,
      _ => statusColor(status),
    };
    final Text label = Text(
      labelOverride ?? statusText(status),
      style: theme.textTheme.labelMedium?.copyWith(
            color: color,
            fontWeight: FontWeight.w500,
          ),
    );
    if (compact) {
      return label;
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.11),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Container(
            width: 6.5,
            height: 6.5,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
          const SizedBox(width: 6),
          label,
        ],
      ),
    );
  }
}
