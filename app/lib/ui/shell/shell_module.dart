/// The three-pane shell's vocabulary: the module/tab enums, their rail labels
/// and icons, and the responsive breakpoints (design §2.3 / §6 / §9.3).
///
/// **Layering (design §9.6):** `ui/**` may import `package:flutter/*` and this
/// package's `domain/**`; it never imports `dart:io` / `dart:ffi` /
/// `lanlink_core` / `lanlink_store`.
library;

import 'package:flutter/material.dart';

/// The four left-rail modules, in navigation order (design §2.3).
enum ShellModule {
  /// The merged device / session list — the default module.
  conversations,

  /// The global recent-files list.
  recentFiles,

  /// The read-only archived-session list.
  archived,

  /// The three V1 settings.
  settings,
}

/// The two segments of the right pane's "conversation" module (design §2.3).
///
/// **0.2.72 — 「消息 / 文件」 became 「时间线 / 媒体与文件」.** The second segment used
/// to be a flat attachment list, while the media wall (图片 / 视频 / 文件) sat
/// behind a **separate** `Icons.tune` button that pushed it as a full page —
/// on the desktop header *and* in the phone bar. Two doors, two views of one
/// conversation's files, and the user read the flat 文件 list as 「电脑这只有一个
/// 文件」. There is now **one** segmented control, and its second segment *is*
/// the wall (`panes/device_profile.dart::DeviceMediaWall`).
enum RightTab { timeline, media }

/// The width at or above which all three panes stay visible (design §6.1).
const double kWideBreakpoint = 1000;

/// The width below which the shell degrades to two levels (design §6.1).
const double kNarrowBreakpoint = 760;

/// The expanded rail width (design §6.1).
const double kRailWidth = 168;

/// The collapsed rail width — icons only (design §6.1).
const double kRailCollapsedWidth = 64;

/// The middle pane width on a wide window (design §6.1).
const double kListWidth = 320;

/// The middle pane width on a compact window (design §6.1).
const double kListWidthCompact = 280;

/// The minimum width of the right pane (design §6.1).
const double kDetailMinWidth = 360;

/// The responsive shape a window width resolves to (design §6.1).
enum ShellLayout {
  /// `>= kWideBreakpoint`: three panes always visible, full-width rail.
  wide,

  /// `[kNarrowBreakpoint, kWideBreakpoint)`: three panes, collapsed rail.
  compact,

  /// `< kNarrowBreakpoint`: two levels (list ⇄ detail), collapsed rail.
  narrow,
}

/// Resolves a window [width] to its [ShellLayout] (design §6.1).
ShellLayout layoutForWidth(double width) {
  if (width >= kWideBreakpoint) {
    return ShellLayout.wide;
  }
  if (width >= kNarrowBreakpoint) {
    return ShellLayout.compact;
  }
  return ShellLayout.narrow;
}

/// Presentation for a [ShellModule]: its rail label and icon.
extension ShellModuleUi on ShellModule {
  /// The Chinese rail label.
  String get label => switch (this) {
        ShellModule.conversations => '会话',
        ShellModule.recentFiles => '最近文件',
        ShellModule.archived => '已归档',
        ShellModule.settings => '设置',
      };

  /// The rail icon (the selected state is expressed with colour + fill).
  ///
  /// **0.2.66 (Overhop parity, spec §2-A):** every navigation glyph is a **thin
  /// outline**. The filled Material set (`forum` / `history` / `archive` /
  /// `settings`) read as heavy Android-native tools next to the reference's
  /// hairline icons, so the four entries now use their `*_outlined` / rounded
  /// outline twins. Sizes live at the call sites (19 expanded, 20 collapsed).
  IconData get icon => switch (this) {
        ShellModule.conversations => Icons.chat_bubble_outline_rounded,
        ShellModule.recentFiles => Icons.schedule_rounded,
        ShellModule.archived => Icons.inventory_2_outlined,
        ShellModule.settings => Icons.settings_outlined,
      };
}

/// Presentation for a [RightTab].
extension RightTabUi on RightTab {
  /// The segment label.
  ///
  /// 「媒体与文件」 is not a new name invented here: it is what the removed
  /// `Icons.tune` entry (and its page) was already called after 0.2.59, so the
  /// merge keeps the noun the user has been reading and drops the second door.
  String get label => switch (this) {
        RightTab.timeline => '时间线',
        RightTab.media => '媒体与文件',
      };
}
