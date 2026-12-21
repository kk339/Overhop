/// The receive-mode switch (spec §2 `accept_toggle.dart`, PRD §4.1 status bar).
///
/// Upgraded to Overhop UI styling with [OverhopSwitch] stretchy-thumb press physics
/// while preserving the exact copy and controller contract.
///
/// Layering (M4 §8.1): `ui/**` imports only `package:flutter/**` and this
/// package's `domain/**`; never `lanlink_core` / `lanlink_store` / `dart:io`.
library;

import 'package:flutter/material.dart';

import '../format.dart';
import '../theme.dart';
import 'overhop_widgets.dart';

/// A labelled switch that turns the receive mode on or off.
class AcceptToggle extends StatelessWidget {
  /// Creates a receive-mode toggle.
  const AcceptToggle({
    super.key,
    required this.accepting,
    required this.onChanged,
    this.enabled = true,
  });

  /// Whether the receive mode is currently on.
  final bool accepting;

  /// Called with the requested new value when the switch is toggled.
  final ValueChanged<bool> onChanged;

  /// Whether the switch responds to input.
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final Color primary = theme.colorScheme.primary;
    return InkWell(
      onTap: enabled ? () => onChanged(!accepting) : null,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            AnimatedContainer(
              duration: kMotionBase,
              curve: kCurveOutExpo,
              width: 36,
              height: 36,
              decoration: ShapeDecoration(
                color: accepting
                    ? primary.withValues(alpha: 0.12)
                    : theme.colorScheme.surfaceContainer,
                shape: overhopSquircleShape(10),
              ),
              child: Icon(
                accepting ? Icons.download_done : Icons.download_outlined,
                size: 19,
                color:
                    accepting ? primary : theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Text('接收模式', style: theme.textTheme.bodyLarge),
                  const SizedBox(height: 2),
                  Text(
                    accepting
                        ? '已开启：自动接收对方发来的文件'
                        : '已关闭：需先开启才能接收文件',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: accepting
                          ? statusDeviceOn
                          : theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    kReceiveModeNote,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 10),
            OverhopSwitch(
              value: accepting,
              onChanged: enabled ? onChanged : null,
            ),
          ],
        ),
      ),
    );
  }
}
