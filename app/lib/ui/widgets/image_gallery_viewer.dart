/// Cross-platform fullscreen in-app image gallery viewer (P7).
///
/// Pure Flutter (`PageView`, `InteractiveViewer`, `CallbackShortcuts`) with
/// zero external plugins and zero `dart:io` imports — production image bytes
/// are loaded through `PlatformPorts.readFileBytes` (Web-safe) and decoded
/// with a bounded `cacheWidth` ([kGalleryDecodeMaxWidth]) to prevent OOM on
/// high-resolution photos.
library;

import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../domain/platform_ports.dart';
import '../format.dart';
import '../scope.dart';
import '../theme.dart';
import 'overhop_widgets.dart';

/// Maximum file byte size read for an in-app fullscreen gallery image (32 MiB).
const int kGalleryImageMaxBytes = 32 * 1024 * 1024;

/// Maximum decoded image width in physical pixels to bound texture memory.
const int kGalleryDecodeMaxWidth = 2560;

/// One image slide presented by [ImageGalleryViewer].
class GalleryImageItem {
  /// Creates an image gallery entry.
  const GalleryImageItem({
    required this.fileId,
    required this.fileName,
    required this.localPath,
    required this.size,
    this.messageId,
    this.mime,
    this.timestamp,
  });

  /// Attachment id (or stable unique key).
  final String fileId;

  /// Display file name.
  final String fileName;

  /// Local path on disk.
  final String localPath;

  /// File size in bytes (`-1` when unknown).
  final int size;

  /// Owning message id, if any (enables `转到消息` / `转发`).
  final String? messageId;

  /// Optional MIME type.
  final String? mime;

  /// Optional creation timestamp.
  final DateTime? timestamp;
}

/// Opens the fullscreen [ImageGalleryViewer] over [context] with a smooth
/// fade + subtle scale transition.
Future<void> showImageGalleryViewer(
  BuildContext context, {
  required List<GalleryImageItem> items,
  required int initialIndex,
  ValueChanged<GalleryImageItem>? onOpenExternal,
  ValueChanged<GalleryImageItem>? onShareOrReveal,
  ValueChanged<GalleryImageItem>? onForward,
  ValueChanged<GalleryImageItem>? onRevealMessage,
  ImageProvider<Object>? Function(GalleryImageItem item)? imageProviderBuilder,
}) {
  if (items.isEmpty) {
    return Future<void>.value();
  }
  final int safeIndex = initialIndex.clamp(0, items.length - 1);
  final bool disableAnimations = MediaQuery.disableAnimationsOf(context);
  return Navigator.of(context).push<void>(
    PageRouteBuilder<void>(
      opaque: false,
      barrierDismissible: false,
      barrierColor: Colors.transparent,
      transitionDuration: disableAnimations
          ? Duration.zero
          : const Duration(milliseconds: 220),
      reverseTransitionDuration: disableAnimations
          ? Duration.zero
          : const Duration(milliseconds: 180),
      pageBuilder: (
        BuildContext routeContext,
        Animation<double> animation,
        Animation<double> secondaryAnimation,
      ) =>
          ImageGalleryViewer(
        items: items,
        initialIndex: safeIndex,
        onOpenExternal: onOpenExternal,
        onShareOrReveal: onShareOrReveal,
        onForward: onForward,
        onRevealMessage: onRevealMessage,
        imageProviderBuilder: imageProviderBuilder,
      ),
      transitionsBuilder: (
        BuildContext routeContext,
        Animation<double> animation,
        Animation<double> secondaryAnimation,
        Widget child,
      ) {
        if (disableAnimations) {
          return child;
        }
        final CurvedAnimation curved = CurvedAnimation(
          parent: animation,
          curve: Curves.easeOutCubic,
          reverseCurve: Curves.easeInCubic,
        );
        final Animation<double> scale = Tween<double>(
          begin: 0.94,
          end: 1.0,
        ).animate(curved);
        return FadeTransition(
          opacity: curved,
          child: ScaleTransition(
            scale: scale,
            child: child,
          ),
        );
      },
    ),
  );
}

/// Fullscreen interactive image gallery with pinch/double-tap zoom, swipe
/// paging mutex, pull-down-to-dismiss, desktop keyboard navigation, and
/// contextual file actions.
class ImageGalleryViewer extends StatefulWidget {
  /// Creates a fullscreen gallery viewer.
  const ImageGalleryViewer({
    super.key,
    required this.items,
    this.initialIndex = 0,
    this.onOpenExternal,
    this.onShareOrReveal,
    this.onForward,
    this.onRevealMessage,
    this.imageProviderBuilder,
  });

  /// Ordered list of images to browse.
  final List<GalleryImageItem> items;

  /// Starting slide index.
  final int initialIndex;

  /// Invoked when the user asks to open the current image in the OS app.
  final ValueChanged<GalleryImageItem>? onOpenExternal;

  /// Invoked when the user taps `分享` (mobile) or `在文件夹中显示` (desktop).
  final ValueChanged<GalleryImageItem>? onShareOrReveal;

  /// Invoked after closing the gallery when the user taps `转发`.
  final ValueChanged<GalleryImageItem>? onForward;

  /// Invoked after closing the gallery when the user taps `转到消息`.
  final ValueChanged<GalleryImageItem>? onRevealMessage;

  /// Optional image provider override (primarily for deterministic tests).
  final ImageProvider<Object>? Function(GalleryImageItem item)?
      imageProviderBuilder;

  @override
  State<ImageGalleryViewer> createState() => _ImageGalleryViewerState();
}

class _ImageGalleryViewerState extends State<ImageGalleryViewer>
    with TickerProviderStateMixin {
  static const double _kZoomMutexThreshold = 1.01;
  static const double _kDoubleTapZoomOutThreshold = 1.05;
  static const double _kDoubleTapTargetScale = 2.5;
  static const double _kDismissDistance = 110.0;
  static const double _kDismissVelocity = 650.0;

  late final PageController _pageController;
  late final AnimationController _zoomAnimController;
  late final AnimationController _dragResetController;
  late final FocusNode _focusNode;

  late int _currentIndex;
  bool _chromeVisible = true;
  bool _isZoomed = false;
  double _dragOffsetY = 0.0;
  Animation<double>? _dragResetAnim;
  Animation<Matrix4>? _zoomAnim;
  TransformationController? _zoomAnimTarget;
  Offset? _doubleTapLocalPosition;
  double _pinchBaseScale = 1.0;
  Offset _pinchBaseFocal = Offset.zero;

  final Map<int, TransformationController> _transformControllers =
      <int, TransformationController>{};
  final Map<String, Uint8List?> _bytesCache = <String, Uint8List?>{};

  @override
  void initState() {
    super.initState();
    _currentIndex = widget.items.isEmpty
        ? 0
        : widget.initialIndex.clamp(0, widget.items.length - 1);
    _pageController = PageController(initialPage: _currentIndex);
    _focusNode = FocusNode(debugLabel: 'image-gallery-viewer');
    _zoomAnimController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 220),
    )..addListener(_onZoomAnimationTick);
    _dragResetController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 180),
    )..addListener(_onDragResetTick);
  }

  @override
  void dispose() {
    _zoomAnimController.dispose();
    _dragResetController.dispose();
    _pageController.dispose();
    _focusNode.dispose();
    for (final TransformationController c in _transformControllers.values) {
      c.dispose();
    }
    _transformControllers.clear();
    super.dispose();
  }

  TransformationController _controllerForPage(int index) {
    return _transformControllers.putIfAbsent(index, () {
      final TransformationController controller = TransformationController();
      controller.addListener(() => _onTransformChanged(index, controller));
      return controller;
    });
  }

  void _onTransformChanged(int index, TransformationController controller) {
    if (index != _currentIndex || !mounted) {
      return;
    }
    final bool zoomed =
        controller.value.getMaxScaleOnAxis() > _kZoomMutexThreshold;
    if (zoomed != _isZoomed) {
      setState(() => _isZoomed = zoomed);
    }
  }

  void _onZoomAnimationTick() {
    final Animation<Matrix4>? anim = _zoomAnim;
    final TransformationController? target = _zoomAnimTarget;
    if (anim != null && target != null) {
      target.value = anim.value;
    }
  }

  void _onDragResetTick() {
    final Animation<double>? anim = _dragResetAnim;
    if (anim != null && mounted) {
      setState(() => _dragOffsetY = anim.value);
    }
  }

  void _resetZoomForPage(int index) {
    final TransformationController? controller = _transformControllers[index];
    if (controller == null) {
      return;
    }
    if (_zoomAnimTarget == controller) {
      _zoomAnimController.stop();
      _zoomAnim = null;
      _zoomAnimTarget = null;
    }
    if (controller.value != Matrix4.identity()) {
      controller.value = Matrix4.identity();
    }
  }

  void _onPageChanged(int nextIndex) {
    final int previousIndex = _currentIndex;
    _resetZoomForPage(previousIndex);
    final TransformationController? nextController =
        _transformControllers[nextIndex];
    final bool nextZoomed = nextController != null &&
        nextController.value.getMaxScaleOnAxis() > _kZoomMutexThreshold;
    setState(() {
      _currentIndex = nextIndex;
      _isZoomed = nextZoomed;
    });
  }

  void _handlePinchStart(int pageIndex, ScaleStartDetails details) {
    final TransformationController controller = _controllerForPage(pageIndex);
    _zoomAnimController.stop();
    _pinchBaseScale = controller.value.getMaxScaleOnAxis();
    _pinchBaseFocal = details.localFocalPoint;
  }

  void _handlePinchUpdate(
    int pageIndex,
    Size viewportSize,
    ScaleUpdateDetails details,
  ) {
    if (details.pointerCount < 2) {
      return;
    }
    final TransformationController controller = _controllerForPage(pageIndex);
    final double nextScale = (_pinchBaseScale * details.scale).clamp(1.0, 5.0);
    if (nextScale <= 1.001) {
      controller.value = Matrix4.identity();
      return;
    }
    final double tx = (_pinchBaseFocal.dx * (1.0 - nextScale) +
            (details.localFocalPoint.dx - _pinchBaseFocal.dx))
        .clamp(viewportSize.width * (1.0 - nextScale), 0.0);
    final double ty = (_pinchBaseFocal.dy * (1.0 - nextScale) +
            (details.localFocalPoint.dy - _pinchBaseFocal.dy))
        .clamp(viewportSize.height * (1.0 - nextScale), 0.0);
    controller.value = Matrix4.identity()
      ..setEntry(0, 0, nextScale)
      ..setEntry(1, 1, nextScale)
      ..setEntry(0, 3, tx)
      ..setEntry(1, 3, ty);
  }

  void _handleDoubleTap(int pageIndex, Size viewportSize) {
    final TransformationController controller = _controllerForPage(pageIndex);
    final double currentScale = controller.value.getMaxScaleOnAxis();
    final Matrix4 target;
    if (currentScale > _kDoubleTapZoomOutThreshold) {
      target = Matrix4.identity();
    } else {
      final Offset focal = _doubleTapLocalPosition ??
          Offset(viewportSize.width / 2, viewportSize.height / 2);
      final double tx = (focal.dx * (1 - _kDoubleTapTargetScale))
          .clamp(viewportSize.width * (1 - _kDoubleTapTargetScale), 0.0);
      final double ty = (focal.dy * (1 - _kDoubleTapTargetScale))
          .clamp(viewportSize.height * (1 - _kDoubleTapTargetScale), 0.0);
      target = Matrix4.identity()
        ..setEntry(0, 0, _kDoubleTapTargetScale)
        ..setEntry(1, 1, _kDoubleTapTargetScale)
        ..setEntry(0, 3, tx)
        ..setEntry(1, 3, ty);
    }

    if (MediaQuery.disableAnimationsOf(context)) {
      _zoomAnimController.stop();
      controller.value = target;
      return;
    }
    _zoomAnimController.stop();
    _zoomAnimTarget = controller;
    _zoomAnim = Matrix4Tween(
      begin: controller.value.clone(),
      end: target,
    ).animate(
      CurvedAnimation(
        parent: _zoomAnimController,
        curve: Curves.easeOutCubic,
      ),
    );
    _zoomAnimController.forward(from: 0.0);
  }

  void _handleVerticalDragUpdate(DragUpdateDetails details) {
    if (_isZoomed) {
      return;
    }
    if (_dragResetController.isAnimating) {
      _dragResetController.stop();
    }
    setState(() {
      _dragOffsetY = (_dragOffsetY + details.delta.dy).clamp(-40.0, 600.0);
    });
  }

  void _handleVerticalDragEnd(DragEndDetails details) {
    if (_isZoomed) {
      return;
    }
    final double velocity = details.primaryVelocity ?? 0.0;
    if (_dragOffsetY > _kDismissDistance ||
        (_dragOffsetY > 12 && velocity > _kDismissVelocity)) {
      _close();
      return;
    }
    _springBackDrag();
  }

  void _springBackDrag() {
    if (_dragOffsetY == 0.0) {
      return;
    }
    if (MediaQuery.disableAnimationsOf(context)) {
      setState(() => _dragOffsetY = 0.0);
      return;
    }
    _dragResetAnim = Tween<double>(begin: _dragOffsetY, end: 0.0).animate(
      CurvedAnimation(
        parent: _dragResetController,
        curve: Curves.easeOutCubic,
      ),
    );
    _dragResetController.forward(from: 0.0);
  }

  void _goToPage(int target) {
    if (widget.items.length <= 1) {
      return;
    }
    final int clamped = target.clamp(0, widget.items.length - 1);
    if (clamped == _currentIndex) {
      return;
    }
    _resetZoomForPage(_currentIndex);
    if (MediaQuery.disableAnimationsOf(context)) {
      _pageController.jumpToPage(clamped);
    } else {
      unawaited(
        _pageController.animateToPage(
          clamped,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
        ),
      );
    }
  }

  void _close() {
    if (!mounted) {
      return;
    }
    Navigator.of(context).maybePop();
  }

  void _toggleChrome() {
    setState(() => _chromeVisible = !_chromeVisible);
  }

  Future<Uint8List?> _loadBytesForPath(
    PlatformPorts? platform,
    String path,
  ) async {
    if (_bytesCache.containsKey(path)) {
      return _bytesCache[path];
    }
    if (platform == null || path.isEmpty) {
      _bytesCache[path] = null;
      return null;
    }
    Uint8List? result;
    try {
      result = await platform.readFileBytes(
        path,
        maxBytes: kGalleryImageMaxBytes,
      );
    } on Object {
      result = null;
    }
    _bytesCache[path] = result;
    return result;
  }

  @override
  Widget build(BuildContext context) {
    if (widget.items.isEmpty) {
      return const SizedBox.shrink();
    }
    final PlatformPorts? platform =
        context.dependOnInheritedWidgetOfExactType<AppScope>()?.deps.platform;
    final bool isMobile = platform?.isMobile ?? false;
    final bool disableAnimations = MediaQuery.disableAnimationsOf(context);
    final GalleryImageItem currentItem = widget.items[_currentIndex];

    final double positiveDrag = _dragOffsetY.clamp(0.0, 320.0);
    final double backdropAlpha =
        (1.0 - (positiveDrag / 320.0) * 0.75).clamp(0.2, 1.0);
    final double dragScale =
        (1.0 - (positiveDrag / 1400.0)).clamp(0.84, 1.0);
    final bool showChrome = _chromeVisible && _dragOffsetY.abs() < 4.0;
    final Duration chromeDuration = disableAnimations
        ? Duration.zero
        : const Duration(milliseconds: 160);

    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.escape): _close,
        const SingleActivator(LogicalKeyboardKey.arrowLeft): () =>
            _goToPage(_currentIndex - 1),
        const SingleActivator(LogicalKeyboardKey.arrowRight): () =>
            _goToPage(_currentIndex + 1),
      },
      child: Focus(
        focusNode: _focusNode,
        autofocus: true,
        child: Material(
          type: MaterialType.transparency,
          child: Stack(
            fit: StackFit.expand,
            children: <Widget>[
              // Fading black backdrop.
              Positioned.fill(
                child: ColoredBox(
                  color: Colors.black.withValues(alpha: backdropAlpha),
                ),
              ),
              // Main interactive PageView with pull-down-to-dismiss transform.
              Positioned.fill(
                child: GestureDetector(
                  behavior: HitTestBehavior.translucent,
                  onVerticalDragUpdate:
                      _isZoomed ? null : _handleVerticalDragUpdate,
                  onVerticalDragEnd: _isZoomed ? null : _handleVerticalDragEnd,
                  onVerticalDragCancel: _isZoomed ? null : _springBackDrag,
                  child: Transform.translate(
                    offset: Offset(0, _dragOffsetY),
                    child: Transform.scale(
                      scale: dragScale,
                      child: PageView.builder(
                        key: const ValueKey<String>('gallery-page-view'),
                        controller: _pageController,
                        physics: _isZoomed
                            ? const NeverScrollableScrollPhysics()
                            : null,
                        itemCount: widget.items.length,
                        onPageChanged: _onPageChanged,
                        itemBuilder: (BuildContext context, int index) {
                          final GalleryImageItem item = widget.items[index];
                          final TransformationController controller =
                              _controllerForPage(index);
                          final bool pageZoomed = index == _currentIndex &&
                              _isZoomed;
                          return LayoutBuilder(
                            builder: (
                              BuildContext context,
                              BoxConstraints constraints,
                            ) {
                              final Size viewport = Size(
                                constraints.maxWidth,
                                constraints.maxHeight,
                              );
                              return _GallerySlideImage(
                                item: item,
                                controller: controller,
                                pageZoomed: pageZoomed,
                                imageProviderBuilder:
                                    widget.imageProviderBuilder,
                                loadBytes: (String path) =>
                                    _loadBytesForPath(platform, path),
                                cachedBytes:
                                    _bytesCache.containsKey(item.localPath)
                                        ? _bytesCache[item.localPath]
                                        : null,
                                hasCachedEntry:
                                    _bytesCache.containsKey(item.localPath),
                                onTap: _toggleChrome,
                                onDoubleTapDown: (TapDownDetails details) {
                                  _doubleTapLocalPosition =
                                      details.localPosition;
                                },
                                onDoubleTap: () =>
                                    _handleDoubleTap(index, viewport),
                                onPinchStart: (ScaleStartDetails details) =>
                                    _handlePinchStart(index, details),
                                onPinchUpdate: (ScaleUpdateDetails details) =>
                                    _handlePinchUpdate(
                                      index,
                                      viewport,
                                      details,
                                    ),
                                onOpenExternal: widget.onOpenExternal == null
                                    ? null
                                    : () => widget.onOpenExternal!(item),
                              );
                            },
                          );
                        },
                      ),
                    ),
                  ),
                ),
              ),
              // Desktop left/right edge navigation arrows.
              if (!isMobile && widget.items.length > 1) ...<Widget>[
                if (_currentIndex > 0)
                  Positioned(
                    left: 16,
                    top: 0,
                    bottom: 0,
                    child: Center(
                      child: AnimatedOpacity(
                        opacity: showChrome ? 1.0 : 0.0,
                        duration: chromeDuration,
                        child: IgnorePointer(
                          ignoring: !showChrome,
                          child: _NavArrowButton(
                            key: const ValueKey<String>('gallery-prev'),
                            icon: Icons.chevron_left_rounded,
                            tooltip: '上一张',
                            onPressed: () => _goToPage(_currentIndex - 1),
                          ),
                        ),
                      ),
                    ),
                  ),
                if (_currentIndex < widget.items.length - 1)
                  Positioned(
                    right: 16,
                    top: 0,
                    bottom: 0,
                    child: Center(
                      child: AnimatedOpacity(
                        opacity: showChrome ? 1.0 : 0.0,
                        duration: chromeDuration,
                        child: IgnorePointer(
                          ignoring: !showChrome,
                          child: _NavArrowButton(
                            key: const ValueKey<String>('gallery-next'),
                            icon: Icons.chevron_right_rounded,
                            tooltip: '下一张',
                            onPressed: () => _goToPage(_currentIndex + 1),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
              // Top bar (counter, filename, size, close).
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: AnimatedOpacity(
                  key: const ValueKey<String>('gallery-top-chrome'),
                  opacity: showChrome ? 1.0 : 0.0,
                  duration: chromeDuration,
                  child: IgnorePointer(
                    ignoring: !showChrome,
                    child: _topBar(context, currentItem),
                  ),
                ),
              ),
              // Bottom action bar.
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: AnimatedOpacity(
                  key: const ValueKey<String>('gallery-bottom-chrome'),
                  opacity: showChrome ? 1.0 : 0.0,
                  duration: chromeDuration,
                  child: IgnorePointer(
                    ignoring: !showChrome,
                    child: _bottomBar(context, currentItem, isMobile: isMobile),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _topBar(BuildContext context, GalleryImageItem item) {
    final bool showCounter = widget.items.length > 1;
    final String sizeLabel = item.size >= 0 ? fileSizeText(item.size) : '';
    return DecoratedBox(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: <Color>[
            Color(0xCC000000),
            Color(0x66000000),
            Color(0x00000000),
          ],
        ),
      ),
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 12, 16),
          child: Row(
            children: <Widget>[
              if (showCounter) ...<Widget>[
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 4,
                  ),
                  decoration: ShapeDecoration(
                    color: const Color(0x88111827),
                    shape: overhopSquircleShape(
                      10,
                      side: const BorderSide(
                        color: Color(0x28FFFFFF),
                        width: 1,
                      ),
                    ),
                  ),
                  child: Text(
                    '${_currentIndex + 1} / ${widget.items.length}',
                    key: const ValueKey<String>('gallery-counter'),
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      fontFeatures: <FontFeature>[FontFeature.tabularFigures()],
                    ),
                  ),
                ),
                const SizedBox(width: 10),
              ],
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      item.fileName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 14.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (sizeLabel.isNotEmpty)
                      Text(
                        sizeLabel,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Color(0xB3FFFFFF),
                          fontSize: 12,
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              OverhopPressScale(
                child: IconButton(
                  key: const ValueKey<String>('gallery-close'),
                  tooltip: '关闭',
                  onPressed: _close,
                  style: IconButton.styleFrom(
                    backgroundColor: const Color(0x66111827),
                    foregroundColor: Colors.white,
                  ),
                  icon: const Icon(Icons.close_rounded, size: 22),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _bottomBar(
    BuildContext context,
    GalleryImageItem item, {
    required bool isMobile,
  }) {
    final bool canRevealMessage = widget.onRevealMessage != null &&
        item.messageId != null &&
        item.messageId!.isNotEmpty;
    final List<Widget> actions = <Widget>[
      if (widget.onForward != null)
        _GalleryActionButton(
          key: const ValueKey<String>('gallery-action-forward'),
          icon: Icons.shortcut_rounded,
          label: '转发',
          compact: isMobile,
          onTap: () {
            Navigator.of(context).pop();
            widget.onForward!(item);
          },
        ),
      if (canRevealMessage)
        _GalleryActionButton(
          key: const ValueKey<String>('gallery-action-reveal'),
          icon: Icons.my_location_rounded,
          label: '转到消息',
          compact: isMobile,
          onTap: () {
            Navigator.of(context).pop();
            widget.onRevealMessage!(item);
          },
        ),
      if (widget.onShareOrReveal != null)
        _GalleryActionButton(
          key: const ValueKey<String>('gallery-action-share-or-reveal'),
          icon: isMobile
              ? Icons.ios_share_rounded
              : Icons.folder_open_rounded,
          label: isMobile ? '分享' : '在文件夹中显示',
          compact: isMobile,
          onTap: () => widget.onShareOrReveal!(item),
        ),
      if (widget.onOpenExternal != null)
        _GalleryActionButton(
          key: const ValueKey<String>('gallery-action-open-external'),
          icon: Icons.open_in_new_rounded,
          label: '用系统打开',
          compact: isMobile,
          onTap: () => widget.onOpenExternal!(item),
        ),
    ];

    if (actions.isEmpty) {
      return const SizedBox.shrink();
    }

    return DecoratedBox(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.bottomCenter,
          end: Alignment.topCenter,
          colors: <Color>[
            Color(0xC8000000),
            Color(0x55000000),
            Color(0x00000000),
          ],
        ),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 14),
          child: isMobile
              ? DecoratedBox(
                  decoration: ShapeDecoration(
                    color: const Color(0xBA111827),
                    shape: overhopSquircleShape(
                      18,
                      side: const BorderSide(
                        color: Color(0x24FFFFFF),
                        width: 1,
                      ),
                    ),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 6,
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                      children: <Widget>[
                        for (final Widget action in actions)
                          Expanded(child: action),
                      ],
                    ),
                  ),
                )
              : Center(
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: DecoratedBox(
                      decoration: ShapeDecoration(
                        color: const Color(0xBA111827),
                        shape: overhopSquircleShape(
                          18,
                          side: const BorderSide(
                            color: Color(0x24FFFFFF),
                            width: 1,
                          ),
                        ),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 6,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: actions,
                        ),
                      ),
                    ),
                  ),
                ),
        ),
      ),
    );
  }
}

class _GallerySlideImage extends StatefulWidget {
  const _GallerySlideImage({
    required this.item,
    required this.controller,
    required this.pageZoomed,
    required this.imageProviderBuilder,
    required this.loadBytes,
    required this.cachedBytes,
    required this.hasCachedEntry,
    required this.onTap,
    required this.onDoubleTapDown,
    required this.onDoubleTap,
    required this.onPinchStart,
    required this.onPinchUpdate,
    required this.onOpenExternal,
  });

  final GalleryImageItem item;
  final TransformationController controller;
  final bool pageZoomed;
  final ImageProvider<Object>? Function(GalleryImageItem item)?
      imageProviderBuilder;
  final Future<Uint8List?> Function(String path) loadBytes;
  final Uint8List? cachedBytes;
  final bool hasCachedEntry;
  final VoidCallback onTap;
  final GestureTapDownCallback onDoubleTapDown;
  final VoidCallback onDoubleTap;
  final GestureScaleStartCallback onPinchStart;
  final GestureScaleUpdateCallback onPinchUpdate;
  final VoidCallback? onOpenExternal;

  @override
  State<_GallerySlideImage> createState() => _GallerySlideImageState();
}

class _GallerySlideImageState extends State<_GallerySlideImage> {
  Uint8List? _bytes;
  bool _loading = false;
  String? _loadedPath;

  @override
  void initState() {
    super.initState();
    _syncLoad();
  }

  @override
  void didUpdateWidget(covariant _GallerySlideImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.item.localPath != widget.item.localPath ||
        oldWidget.imageProviderBuilder != widget.imageProviderBuilder) {
      _syncLoad();
    }
  }

  void _syncLoad() {
    if (widget.imageProviderBuilder != null) {
      _loading = false;
      _bytes = null;
      _loadedPath = widget.item.localPath;
      return;
    }
    final String path = widget.item.localPath;
    if (_loadedPath == path && !_loading) {
      return;
    }
    if (widget.hasCachedEntry) {
      _bytes = widget.cachedBytes;
      _loading = false;
      _loadedPath = path;
      return;
    }
    _loadedPath = path;
    _bytes = null;
    _loading = true;
    unawaited(_fetch(path));
  }

  Future<void> _fetch(String path) async {
    final Uint8List? result = await widget.loadBytes(path);
    if (!mounted || widget.item.localPath != path) {
      return;
    }
    setState(() {
      _bytes = result;
      _loading = false;
    });
  }

  Widget _wrapZoomable(Widget child) {
    // When unzoomed (`!widget.pageZoomed`), `InteractiveViewer` is ignored for
    // pointers so its internal `ScaleGestureRecognizer` cannot steal 1-finger
    // horizontal swipes (PageView) or vertical pull-down drags. Multi-touch
    // pinch zoom is handled cleanly by `_PinchOnlyScaleGestureRecognizer`, and
    // once zoomed (`scale > 1.01`) `InteractiveViewer` takes over pan & zoom
    // while `PageView` locks with `NeverScrollableScrollPhysics`.
    final Widget viewer = IgnorePointer(
      ignoring: !widget.pageZoomed,
      child: InteractiveViewer(
        transformationController: widget.controller,
        minScale: 1.0,
        maxScale: 5.0,
        panEnabled: widget.pageZoomed,
        scaleEnabled: true,
        clipBehavior: Clip.none,
        child: Center(child: child),
      ),
    );
    final Widget tappable = GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: widget.onTap,
      onDoubleTapDown: widget.onDoubleTapDown,
      onDoubleTap: widget.onDoubleTap,
      child: viewer,
    );
    if (widget.pageZoomed) {
      return tappable;
    }
    return RawGestureDetector(
      behavior: HitTestBehavior.translucent,
      gestures: <Type, GestureRecognizerFactory>{
        _PinchOnlyScaleGestureRecognizer:
            GestureRecognizerFactoryWithHandlers<
                _PinchOnlyScaleGestureRecognizer>(
          _PinchOnlyScaleGestureRecognizer.new,
          (_PinchOnlyScaleGestureRecognizer instance) {
            instance
              ..onStart = widget.onPinchStart
              ..onUpdate = widget.onPinchUpdate;
          },
        ),
      },
      child: tappable,
    );
  }

  Widget _wrapBroken() {
    // Broken-image card sits above the background chrome-toggle tap layer with
    // no double-tap recognizer ancestor so tapping 「用系统打开」 fires
    // immediately without a 300ms double-tap disambiguation delay.
    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        Positioned.fill(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: widget.onTap,
          ),
        ),
        Center(child: _brokenPlaceholder()),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final ImageProvider<Object>? Function(GalleryImageItem item)? customBuilder =
        widget.imageProviderBuilder;
    if (customBuilder != null) {
      final ImageProvider<Object>? provider = customBuilder(widget.item);
      if (provider == null) {
        return _wrapBroken();
      }
      return _wrapZoomable(
        Image(
          image: provider,
          fit: BoxFit.contain,
          gaplessPlayback: true,
          errorBuilder:
              (BuildContext context, Object error, StackTrace? stackTrace) =>
                  _brokenPlaceholder(),
        ),
      );
    }

    if (_loading) {
      return _wrapZoomable(
        const SizedBox(
          width: 36,
          height: 36,
          child: CircularProgressIndicator(
            strokeWidth: 2.5,
            color: Color(0xCCFFFFFF),
          ),
        ),
      );
    }

    final Uint8List? bytes = _bytes;
    if (bytes == null || bytes.isEmpty) {
      return _wrapBroken();
    }

    return _wrapZoomable(
      Image(
        image: ResizeImage.resizeIfNeeded(
          kGalleryDecodeMaxWidth,
          null,
          MemoryImage(bytes),
        ),
        fit: BoxFit.contain,
        gaplessPlayback: true,
        errorBuilder:
            (BuildContext context, Object error, StackTrace? stackTrace) =>
                _brokenPlaceholder(),
      ),
    );
  }

  Widget _brokenPlaceholder() {
    return Container(
      constraints: const BoxConstraints(maxWidth: 280),
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 22),
      decoration: ShapeDecoration(
        color: const Color(0xFF1A1F2B),
        shape: overhopSquircleShape(
          16,
          side: const BorderSide(color: Color(0x26FFFFFF), width: 1),
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          const Icon(
            Icons.broken_image_outlined,
            size: 40,
            color: Color(0xB3FFFFFF),
          ),
          const SizedBox(height: 10),
          const Text(
            '图片无法预览',
            style: TextStyle(
              color: Colors.white,
              fontSize: 15,
              fontWeight: FontWeight.w600,
            ),
          ),
          if (widget.onOpenExternal != null) ...<Widget>[
            const SizedBox(height: 14),
            OutlinedButton.icon(
              key: const ValueKey<String>('gallery-fallback-open-external'),
              onPressed: widget.onOpenExternal,
              style: OutlinedButton.styleFrom(
                foregroundColor: Colors.white,
                side: const BorderSide(color: Color(0x4DFFFFFF)),
                shape: overhopSquircleShape(12),
              ),
              icon: const Icon(Icons.open_in_new_rounded, size: 16),
              label: const Text('用系统打开'),
            ),
          ],
        ],
      ),
    );
  }
}

class _NavArrowButton extends StatelessWidget {
  const _NavArrowButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return OverhopPressScale(
      child: Tooltip(
        message: tooltip,
        child: Material(
          color: const Color(0x80111827),
          shape: const CircleBorder(
            side: BorderSide(color: Color(0x2EFFFFFF), width: 1),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onPressed,
            child: SizedBox(
              width: 44,
              height: 44,
              child: Icon(icon, color: Colors.white, size: 28),
            ),
          ),
        ),
      ),
    );
  }
}

class _GalleryActionButton extends StatelessWidget {
  const _GalleryActionButton({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
    this.compact = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    return OverhopPressScale(
      child: InkWell(
        onTap: onTap,
        customBorder: overhopSquircleShape(12),
        child: Padding(
          padding: compact
              ? const EdgeInsets.symmetric(horizontal: 4, vertical: 6)
              : const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: compact
              ? Column(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Icon(icon, size: 20, color: Colors.white),
                    const SizedBox(height: 3),
                    Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 11,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                )
              : Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Icon(icon, size: 18, color: Colors.white),
                    const SizedBox(width: 6),
                    Text(
                      label,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 13,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                ),
        ),
      ),
    );
  }
}

/// A [ScaleGestureRecognizer] that yields single-pointer drags (> 12px) back
/// to ancestor [PageView] / vertical-dismiss recognizers while still accepting
/// multi-touch (2+ pointer) pinch gestures.
class _PinchOnlyScaleGestureRecognizer extends ScaleGestureRecognizer {
  final Map<int, Offset> _downPositions = <int, Offset>{};

  @override
  void addAllowedPointer(PointerDownEvent event) {
    _downPositions[event.pointer] = event.position;
    super.addAllowedPointer(event);
  }

  @override
  void handleEvent(PointerEvent event) {
    if (event is PointerUpEvent || event is PointerCancelEvent) {
      _downPositions.remove(event.pointer);
    } else if (event is PointerMoveEvent && pointerCount < 2) {
      final Offset? start = _downPositions[event.pointer];
      if (start != null && (event.position - start).distance > 12.0) {
        _downPositions.remove(event.pointer);
        rejectGesture(event.pointer);
        return;
      }
    }
    super.handleEvent(event);
  }

  @override
  void didStopTrackingLastPointer(int pointer) {
    _downPositions.clear();
    super.didStopTrackingLastPointer(pointer);
  }
}
