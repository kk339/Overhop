/// The right pane's file detail (design §1.4; PRD §1.4).
///
/// A large preview (a real thumbnail for an image, else a large type icon), the
/// file name, its size, the direction and time, the owning conversation
/// (tappable — jumps back to the conversations module) and the two actions.
///
/// **The actions are platform-dependent (M5 §E — the same intent, a different
/// landing per platform):** a **mobile** build offers 「打开 / 分享」 (Android has
/// no "show me the folder"), a **desktop** build keeps 「打开文件 /
/// 打开所在位置」 unchanged. [isMobile] selects which; the default (`false`) is
/// the desktop wording, so the desktop pane renders byte-for-byte as before.
///
/// Opening is **only** available here (never on the middle-pane row tap), so a
/// file whose source is gone can never be opened (PRD §8-F26).
///
/// **Layering (design §9.6):** imports only `package:flutter/**` and this
/// package's `domain/**` + sibling `ui/**`; never `dart:io` / `dart:ffi` /
/// `lanlink_core` / `lanlink_store`.
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../../domain/models.dart';
import '../../domain/selectors.dart';
import '../format.dart';
import '../theme.dart';
import '../widgets/fade_in.dart';
import '../widgets/file_thumbnail.dart';
import '../widgets/image_gallery_viewer.dart';
import '../widgets/overhop_widgets.dart';
import '../widgets/type_icon.dart';

/// The detail view of one selected recent file.
class FileDetail extends StatelessWidget {
  /// Creates the file detail.
  ///
  /// [onOpen] / [onReveal] / [onShare] are `null` when there is no local path
  /// (the buttons render disabled). [onOpenConversation] jumps to the owning
  /// conversation. [isMobile] selects the mobile actions (打开 / 分享) instead
  /// of the desktop ones (打开文件 / 打开所在位置).
  const FileDetail({
    super.key,
    required this.fileName,
    required this.size,
    this.mime,
    this.path,
    required this.direction,
    required this.at,
    required this.conversationLabel,
    this.onOpenConversation,
    this.onOpen,
    this.onReveal,
    this.onShare,
    this.isMobile = false,
    this.available = true,
  });

  /// File name on the wire.
  final String fileName;

  /// Size in bytes (`-1` = unknown).
  final int size;

  /// MIME type, or `null` to classify by [fileName].
  final String? mime;

  /// On-disk path, or `null` (no open/reveal, no thumbnail).
  final String? path;

  /// Whether the file was received or sent.
  final MessageDirection direction;

  /// When the owning message was created.
  final DateTime at;

  /// The owning conversation's display label.
  final String conversationLabel;

  /// Called to jump to the owning conversation, or `null`.
  final VoidCallback? onOpenConversation;

  /// Called to open the file, or `null`.
  final VoidCallback? onOpen;

  /// Called to reveal the file in the OS file manager, or `null`.
  final VoidCallback? onReveal;

  /// Called to share the file via the OS share sheet, or `null`.
  final VoidCallback? onShare;

  /// Whether this is a mobile build (selects 打开 / 分享 over the desktop
  /// 打开文件 / 打开所在位置 — M5 §E).
  final bool isMobile;

  /// Whether the file is still available on disk.
  final bool available;

  /// The preview edge (design §5.1: at most 320×320).
  static const double _previewEdge = 320;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final Color line = dividerColor(theme);
    final String? location = path;
    final bool canPreview = available &&
        location != null &&
        location.isNotEmpty &&
        classifyFile(fileName, mime: mime) == FileClass.image;
    final Widget preview = canPreview
        ? MouseRegion(
            cursor: SystemMouseCursors.click,
            child: Tooltip(
              message: '点击全屏查看',
              child: DecoratedBox(
                position: DecorationPosition.foreground,
                decoration: ShapeDecoration(
                  shape: overhopSquircleShape(
                    14,
                    side: BorderSide(color: line, width: 1),
                  ),
                ),
                child: ClipPath(
                  clipper: ShapeBorderClipper(shape: overhopSquircleShape(14)),
                  child: Stack(
                    children: <Widget>[
                      FileThumbnail(
                        fileName: fileName,
                        mime: mime,
                        path: location,
                        edge: _previewEdge,
                        radius: 14,
                        // The large preview must not distort: keep the source ratio
                        // within the 320×320 cap (PRD §5) — same rule as a bubble's
                        // single image.
                        preserveAspect: true,
                        onTap: () => _openImageGallery(context, location),
                      ),
                      Positioned(
                        right: 8,
                        bottom: 8,
                        child: IgnorePointer(
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              color: const Color(0x99111827),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: const Padding(
                              padding: EdgeInsets.all(5),
                              child: Icon(
                                Icons.zoom_in_rounded,
                                size: 16,
                                color: Colors.white,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          )
        : Container(
            width: 120,
            height: 120,
            alignment: Alignment.center,
            decoration: ShapeDecoration(
              color: theme.colorScheme.surfaceContainer,
              shape: overhopSquircleShape(
                22,
                side: BorderSide(color: line, width: 1),
              ),
            ),
            child: TypeIcon(
              fileName: fileName,
              mime: mime,
              size: 48,
              color: theme.colorScheme.onSurfaceVariant,
            ),
          );

    return FadeIn(
      child: Material(
        type: MaterialType.transparency,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(24, 12, 24, 24),
          child: Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 520),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Center(child: preview),
                  const SizedBox(height: 10),
                  Text(
                    fileName,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                      letterSpacing: -0.2,
                    ),
                  ),
                  const SizedBox(height: 8),
                  OverhopGroup(
                    children: <Widget>[
                      _metaRow(
                        theme,
                        label: '文件大小',
                        value: fileSizeText(size),
                      ),
                      _metaRow(
                        theme,
                        label: '传输记录',
                        value: '${directionText(direction)} · ${dateTimeText(at)}',
                      ),
                      _conversationRow(context),
                    ],
                  ),
                  if (!available) ...<Widget>[
                    const SizedBox(height: 10),
                    DecoratedBox(
                      decoration: ShapeDecoration(
                        color: dangerBroken.withValues(
                          alpha:
                              theme.brightness == Brightness.dark ? 0.14 : 0.08,
                        ),
                        shape: overhopSquircleShape(
                          12,
                          side: BorderSide(
                            color: dangerBroken.withValues(
                              alpha: theme.brightness == Brightness.dark
                                  ? 0.32
                                  : 0.22,
                            ),
                            width: 1,
                          ),
                        ),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 10,
                        ),
                        child: Row(
                          children: <Widget>[
                            const Icon(
                              Icons.warning_amber_rounded,
                              size: 18,
                              color: dangerBroken,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                '源文件已不在原位置，无法打开或分享',
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: theme.colorScheme.onSurface,
                                  height: 1.4,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 10,
                    runSpacing: 8,
                    children: <Widget>[
                      OverhopPressScale(
                        enabled: available && onOpen != null,
                        child: FilledButton.icon(
                          onPressed: available ? onOpen : null,
                          icon: const Icon(Icons.open_in_new, size: 18),
                          label: Text(isMobile ? '打开' : '打开文件'),
                        ),
                      ),
                      // The secondary intent ("do something else with this
                      // file") lands differently per platform (M5 §E): a phone
                      // has no "folder to reveal", so it shares; a desktop
                      // keeps reveal.
                      if (isMobile)
                        OverhopPressScale(
                          enabled: available && onShare != null,
                          child: OutlinedButton.icon(
                            onPressed: available ? onShare : null,
                            icon: const Icon(Icons.share, size: 18),
                            label: const Text('分享'),
                          ),
                        )
                      else
                        OverhopPressScale(
                          enabled: available && onReveal != null,
                          child: OutlinedButton.icon(
                            onPressed: available ? onReveal : null,
                            icon: const Icon(Icons.folder_outlined, size: 18),
                            label: const Text('打开所在位置'),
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

  void _openImageGallery(BuildContext context, String location) {
    final VoidCallback? shareOrReveal = isMobile ? onShare : onReveal;
    unawaited(
      showImageGalleryViewer(
        context,
        items: <GalleryImageItem>[
          GalleryImageItem(
            fileId: location,
            fileName: fileName,
            localPath: location,
            size: size,
            mime: mime,
            timestamp: at,
          ),
        ],
        initialIndex: 0,
        onOpenExternal:
            onOpen == null ? null : (GalleryImageItem _) => onOpen!(),
        onShareOrReveal: shareOrReveal == null
            ? null
            : (GalleryImageItem _) => shareOrReveal(),
      ),
    );
  }

  Widget _metaRow(
    ThemeData theme, {
    required String label,
    required String value,
  }) =>
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
        child: Row(
          children: <Widget>[
            Text(
              label,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                value,
                textAlign: TextAlign.right,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurface,
                ),
              ),
            ),
          ],
        ),
      );

  /// The "所属会话" line (tappable when a callback is supplied).
  Widget _conversationRow(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final VoidCallback? onTap = onOpenConversation;
    final Widget content = ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 44),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Row(
          children: <Widget>[
            Icon(
              Icons.forum_outlined,
              size: 18,
              color: theme.colorScheme.onSurfaceVariant,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                '所属会话：$conversationLabel',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodyMedium
                    ?.copyWith(color: theme.colorScheme.primary),
              ),
            ),
            if (onTap != null) ...<Widget>[
              const SizedBox(width: 4),
              Icon(
                Icons.chevron_right_rounded,
                size: 18,
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ],
          ],
        ),
      ),
    );
    if (onTap == null) {
      return content;
    }
    return InkWell(
      onTap: onTap,
      customBorder: overhopSquircleShape(10),
      child: content,
    );
  }
}
