/// 媒体与文件 — one peer's media wall, **embedded in the right pane**
/// (docs/18 §3.1).
///
/// The wall is "the transfer record **with this device**" — the user's own
/// wording, kept as the spec's 口径 even though Flix's screenshot could also be
/// read as "everything on that device" (§0-A 口径 2: the two readings are kept
/// side by side, and this implements the user's).
///
/// **What is deliberately absent** (§3.1's own table, applied consistently):
///  * 跨设备复制粘贴 — no such capability;
///  * 「清空消息记录」 — we archive, we do not hard-delete; a real delete would
///    change the data layer, which is out of a UI round;
///  * **消息通知 / 自动接收 (per device)** — §3.1 marks these "做" on the ground
///    that "我们有对应能力". **That ground does not hold**: `SettingsController`
///    has only *global* settings, and the store has no per-device preference —
///    so a switch here could not change anything, and a control that does
///    nothing is the one shape this whole round keeps ruling out (§8.2, and the
///    user's own "宁可形状差一点，不要一个假的菜单项").
///    Reported before building rather than shipped as two dead switches.
///  * the ✎ beside the name — same reason: there is no "rename a peer" ability
///    (only our own alias is ours to change), so it would be a dead affordance.
///
/// **0.2.72 — the wall is the right pane's second segment, not a page.** Until
/// this release it was `DeviceProfilePage`: a `Scaffold` + `AppBar` route pushed
/// by an `Icons.tune` button that the conversation header (0.2.27) and the phone
/// bar both carried. That gave one conversation's files three doors — the flat
/// 文件 tab, the tune page, and the phone's copy of the same page — and it left
/// the pane's own segmented control reading 「消息 / 文件」 only. The page shell
/// is gone: this widget is the body (the 图片 / 视频 / 文件 filter row plus the
/// wall) and it is mounted **inside** the right pane as `RightTab.media`
/// (`shell/detail_pane.dart`). Nothing is duplicated per platform: one
/// implementation, one segment.
///
/// **原 `ui/panes/conversation_files.dart` 的平铺文件列表已于 0.2.72 并入本文件的
/// 媒体墙，不是丢了** — 它的每一条附件在这里都能找到（同一个
/// `buildConversationFiles`、同一份 `SourceAvailability`、同一个 `openLocalPath`），
/// 只是从「行」变成了「三分类卡片」。git 历史里那个文件名是本文件的来源，不是一处
/// 不该被删掉的入口。
///
/// **0.2.28 — the wall adapts to a desktop width.** The user's report: *"电脑
/// 会话的那个文件分类适配做的不行，看起来像是直接把手机上的放到电脑上，导致
/// 很多东西看着放大了许多"*. The wall's column count was the literal `2` in
/// `(maxWidth - 2·padding) / 2`, so the card edge grew with the window and
/// nothing else did: the pushed page was the **full window** width, so on a
/// 1400×1000 desktop each square measured **685×685** (measured, not guessed).
/// The wall now asks how many columns fit at a capped edge ([kWallCardMaxSide],
/// [_wallColumns]) and gives the extra width to **more files per row**; a narrow
/// (phone) surface keeps the shipped shape and the shipped formula untouched —
/// see [_wall]. Since 0.2.72 the width it reacts to is the **pane's**, which is
/// the honest one: on a 1400-wide window the right pane is 896, so the wall is
/// 4 columns of 207.5 rather than the 6 of 218.3 it drew when it owned the whole
/// window.
///
/// **0.2.59 — a card is now something you can act on.** The wall used to be
/// **inert**: no `onTap`, no menu, on any platform (`_card` returned a bare
/// `Column`). The two things it gains, and why exactly there:
///  * **单击 → 打开** through `openLocalPath` — the single implementation the
///    timeline uses, so the two surfaces cannot answer "file is gone"
///    differently. A broken card is **not** blocked: it opens nothing and says
///    「文件已不在原位置，无法打开」, which is what the timeline does, and the
///    alternative (a card that swallows the tap) is the one shape the round
///    forbids;
///  * **长按 / 右键 → 打开 · 转到消息** — the second entry is what this wall was
///    asked for: pick a file here, land on the message it came in with.
///    **0.2.72**: it used to close the pushed page with the owning message's id
///    as the route's result — there is no route any more, so it calls
///    [onRevealMessage] and the pane that owns the segment does the two things
///    that used to be the caller's: bring the 时间线 segment forward, and hand
///    the id to `ConversationController.requestReveal`. Nothing is duplicated
///    per platform in this file either: the `GestureDetector` carries both the
///    long-press and the secondary-tap-down, and `showFastMenu` decides nothing
///    but the row height.
///
/// The segment's label is 「媒体与文件」 (it was 「设备设置」, which promised
/// per-device settings this wall deliberately has none of).
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../domain/drag_out.dart';
import '../../domain/models.dart';
import '../../domain/selectors.dart';
import '../../domain/source_availability.dart';
import '../format.dart';
import '../scope.dart';
import '../shell/shell_module.dart';
import '../theme.dart';
import '../widgets/drag_out_region.dart';
import '../widgets/empty_state.dart';
import '../widgets/fast_menu.dart';
import '../widgets/file_thumbnail.dart';
import '../widgets/oink_widgets.dart';
import '../widgets/open_local_path.dart';
import '../widgets/press_scale.dart';

/// Maximum square edge for a compact media tile on desktop (5–6 cols on wide).
const double kWallCardMaxSide = 128;

/// Gap between two compact gallery tiles on desktop.
const double kWallCardGap = 6;

/// Gap between two compact gallery tiles on narrow/phone viewports.
const double _kPhoneGalleryGap = 4;

/// The gap between the source name and the time inside a file row's meta line.
const double kMetaLineGap = 8;

/// Which slice of the wall is shown. **Three, not Flix's four**: we have no
/// `FileKind.text`, and the wall's subject is *files*, not text messages
/// (§3.1, user-ruled).
enum _WallFilter {
  images('图片'),
  videos('视频'),
  files('文件');

  const _WallFilter(this.label);

  final String label;
}

/// One peer's media wall — the right pane's 媒体与文件 segment (docs/18 §3.1).
///
/// It is a **body**, not a page: `RightTab.media` in `shell/detail_pane.dart`
/// mounts it under the conversation header, in the same slot the 时间线 thread
/// occupies. See the library comment for why the old `DeviceProfilePage` route
/// (and its `Icons.tune` doors) is gone.
class DeviceMediaWall extends StatefulWidget {
  /// Creates the wall for the conversation [conversationId].
  const DeviceMediaWall({
    super.key,
    required this.conversationId,
    this.listen,
    this.onRevealMessage,
  });

  /// The conversation whose files make up the wall.
  final String conversationId;

  /// Optional change notification — the conversation controller, when the pane
  /// owns one.
  ///
  /// The wall reads the history from the repository, so without this a message
  /// arriving while the segment is open would leave the wall one file behind
  /// (it was invisible while the wall was a pushed page: the page was built
  /// once, and the user had come back to the timeline to see anything new). The
  /// listener re-reads the history and re-runs the disk probe, guarded by a
  /// signature so a transfer tick does not stat every attachment again.
  final Listenable? listen;

  /// 「转到消息」 — hand [messageId] to whoever can scroll the timeline to it.
  ///
  /// The wall does not know, and must not know, what the pane does with it: it
  /// used to be the pushed route's result, and since 0.2.72 it is this callback
  /// (the pane switches to 时间线 and calls
  /// `ConversationController.requestReveal`). `null` in a test that mounts the
  /// wall alone ⇒ the row is still drawn (it is not a dead entry: it is wired by
  /// every real host) — see [_showCardMenu].
  final ValueChanged<String>? onRevealMessage;

  @override
  State<DeviceMediaWall> createState() => _DeviceMediaWallState();
}

class _DeviceMediaWallState extends State<DeviceMediaWall> {
  _WallFilter _filter = _WallFilter.images;
  String _query = '';
  final TextEditingController _searchController = TextEditingController();

  /// The wall's **broken state**, judged by the same rule as every other surface
  /// (0.2.48).
  ///
  /// This wall used to be the **fourth** copy of "is the file still there": a
  /// private `Map<String, bool>` of broken cards plus its own `exists` loop, next
  /// to the timeline's `_probeSources`, the 文件 tab's probe and
  /// `RecentFilesController`'s `Set`. Four surfaces, four chances to disagree
  /// about one file — and the wall is the one the user compares by eye, because
  /// it shows the same attachments as thumbnails.
  ///
  /// It now reads [SourceAvailability], the same object (type, not instance) the
  /// other surfaces use, so 「损毁」 here and 「源文件不可用」 there are one
  /// judgement.
  final SourceAvailability _sources = SourceAvailability();

  /// The `id|path` signature of the attachments last probed (0.2.72).
  ///
  /// The wall is mounted *inside* a live pane now, so it is rebuilt for reasons
  /// that have nothing to do with the disk (a selection, a transfer tick, a
  /// segment switch back). Re-stat'ing every attachment on each of those would
  /// be a stall for no new information; the signature is what says "the set
  /// changed, ask again".
  String _probed = '';

  /// Whether a probe is already walking the list.
  bool _probing = false;

  @override
  void initState() {
    super.initState();
    // ★ After the first frame, **not** directly: the probe reads `context.deps`,
    // and touching an inherited widget before `initState` completes throws
    // ("dependOnInheritedWidgetOfExactType<AppScope>() … called before … completed").
    // The widget test caught this — the wall would have thrown the moment a user
    // opened the segment, which is exactly what judgements are for.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(_probeIfNeeded());
    });
    widget.listen?.addListener(_onHistoryChanged);
  }

  @override
  void didUpdateWidget(DeviceMediaWall oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.listen, widget.listen)) {
      oldWidget.listen?.removeListener(_onHistoryChanged);
      widget.listen?.addListener(_onHistoryChanged);
    }
  }

  @override
  void dispose() {
    _searchController.dispose();
    widget.listen?.removeListener(_onHistoryChanged);
    super.dispose();
  }

  /// The history may have changed (a load finishing, a send recorded, a delete).
  void _onHistoryChanged() {
    if (!mounted) {
      return;
    }
    // Repaint as well as re-probe: a new file is visible immediately, and its
    // card is drawn in the "unknown ⇒ present" state until the probe answers
    // (the same order the timeline uses).
    setState(() {});
    unawaited(_probeIfNeeded());
  }

  /// The `id|path` of every attachment currently in the history.
  String _signature(List<ConversationFileItem> items) => <String>[
        for (final ConversationFileItem item in items)
          '${item.file.id}|${item.file.localPath}',
      ].join('\u0000');

  Future<void> _probeIfNeeded() async {
    if (!mounted || _probing) {
      return;
    }
    final List<ConversationFileItem> items = _items();
    final String signature = _signature(items);
    if (signature == _probed) {
      return;
    }
    _probing = true;
    try {
      await _sources.probeFiles(
        <FileAttachment>[
          for (final ConversationFileItem item in items) item.file,
        ],
        context.deps.platform,
      );
      _probed = signature;
    } finally {
      _probing = false;
    }
    if (mounted) {
      setState(() {});
    }
  }

  /// Whether one card is in the 损毁 state.
  ///
  /// Two facts, and only one of them is the shared judgement:
  /// * **no `localPath` at all** ⇒ broken. That was this wall's own rule before
  ///   0.2.48 (a null/empty path was recorded as broken) and it stays:
  ///   [SourceAvailability] deliberately reads "unknown" as **present** — a row
  ///   must not be accused before the probe answers — and a card with nothing to
  ///   point at has no thumbnail to draw either;
  /// * **a path that is off disk** ⇒ broken, and that half is [SourceAvailability]
  ///   `.isOnDisk`, i.e. exactly what the timeline and the 最近文件 page ask.
  bool _isBroken(FileAttachment file) {
    final String? path = file.localPath;
    if (path == null || path.isEmpty) {
      return true;
    }
    return !_sources.isOnDisk(path);
  }

  /// The wall's data: the same builder the timeline's attachments use — no new
  /// query (§3.1: 复用、不新增查询). It carries the owning message's time, which
  /// is what each card's header shows.
  List<ConversationFileItem> _items() {
    final List<ChatMessage> messages =
        context.deps.repo.history(widget.conversationId);
    return buildConversationFiles(
      messages: messages,
      filesByMessage: <String, List<FileAttachment>>{
        for (final ChatMessage message in messages)
          message.id: context.deps.repo.filesOf(message.id),
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    // A `Material` of the pane's own surface, so the cards' ink and the
    // `InkWell`s inside the filter row paint above an opaque sheet rather than
    // on the transparent canvas the pane hands its children.
    return Material(
      type: MaterialType.transparency,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          _filterRow(theme),
          Expanded(child: _wall(context, theme)),
        ],
      ),
    );
  }

  /// 图片 / 视频 / 文件 segmented bar + compact inline filename filter.
  Widget _filterRow(ThemeData theme) => Padding(
        padding:
            const EdgeInsets.fromLTRB(kListRowPadding, 10, kListRowPadding, 8),
        child: LayoutBuilder(
          builder: (BuildContext context, BoxConstraints constraints) {
            final Widget segmented = OinkSegmented<_WallFilter>(
              value: _filter,
              options: const <(_WallFilter, String)>[
                (_WallFilter.images, '图片'),
                (_WallFilter.videos, '视频'),
                (_WallFilter.files, '文件'),
              ],
              onChanged: (_WallFilter next) => setState(() => _filter = next),
            );
            final Widget searchBox = SizedBox(
              width: constraints.maxWidth >= 460 ? 200 : double.infinity,
              height: 36,
              child: TextField(
                key: const ValueKey<String>('media-wall-search'),
                controller: _searchController,
                onChanged: (String value) => setState(() => _query = value),
                textAlignVertical: TextAlignVertical.center,
                style: theme.textTheme.bodySmall,
                decoration: InputDecoration(
                  hintText: '筛选文件名',
                  prefixIcon: const Icon(Icons.search, size: 16),
                  prefixIconConstraints:
                      const BoxConstraints(minWidth: 32, minHeight: 36),
                  suffixIconConstraints:
                      const BoxConstraints.tightFor(width: 32, height: 36),
                  contentPadding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 0),
                  isDense: true,
                  suffixIcon: _query.isEmpty
                      ? null
                      : IconButton(
                          tooltip: '清空',
                          iconSize: 14,
                          padding: EdgeInsets.zero,
                          icon: const Icon(Icons.close_rounded),
                          onPressed: () {
                            _searchController.clear();
                            setState(() => _query = '');
                          },
                        ),
                ),
              ),
            );
            if (constraints.maxWidth >= 460) {
              return Row(
                children: <Widget>[
                  segmented,
                  const Spacer(),
                  searchBox,
                ],
              );
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                segmented,
                const SizedBox(height: 8),
                searchBox,
              ],
            );
          },
        ),
      );

  /// High-density dual-layout wall:
  /// * `图片` & `视频`: compact square gallery grid grouped by date (3 cols on
  ///   narrow/phone, 5–6 cols on desktop), removing verbose above-tile text.
  /// * `文件`: compact 52dp single-line rows inside hairline [OinkGroup] cards
  ///   grouped by date so dozens of documents scan effortlessly.
  Widget _wall(BuildContext context, ThemeData theme) {
    final String normalizedQuery = _query.trim().toLowerCase();
    final List<ConversationFileItem> allInCategory = _items()
        .where((ConversationFileItem item) => _matches(item.file))
        .toList();
    if (allInCategory.isEmpty) {
      return const EmptyState.conversationFiles();
    }
    final List<ConversationFileItem> items = normalizedQuery.isEmpty
        ? allInCategory
        : allInCategory
            .where((ConversationFileItem item) =>
                item.file.fileName.toLowerCase().contains(normalizedQuery))
            .toList();
    if (items.isEmpty) {
      return const EmptyState(
        title: '没有匹配的文件',
        message: '换个关键词试试',
        icon: Icons.search_off,
      );
    }

    final List<MapEntry<String, List<ConversationFileItem>>> groups =
        _groupByDay(items);

    if (_filter == _WallFilter.files) {
      return ListView(
        padding:
            const EdgeInsets.fromLTRB(kListRowPadding, 2, kListRowPadding, 24),
        children: <Widget>[
          for (final MapEntry<String, List<ConversationFileItem>> group
              in groups) ...<Widget>[
            _dateHeader(theme, group.key, group.value.length),
            OinkGroup(
              children: <Widget>[
                for (final ConversationFileItem item in group.value)
                  _compactFileRow(context, theme, item),
              ],
            ),
            const SizedBox(height: 12),
          ],
        ],
      );
    }

    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final bool narrow = constraints.maxWidth < kNarrowBreakpoint;
        final double gap = narrow ? _kPhoneGalleryGap : kWallCardGap;
        final double available =
            math.max(0, constraints.maxWidth - kListRowPadding * 2);
        final int columns = narrow ? 3 : _wallColumns(available);
        final double side =
            columns > 0 ? math.max(0, (available - (columns - 1) * gap) / columns) : 0;

        return CustomScrollView(
          slivers: <Widget>[
            for (final MapEntry<String, List<ConversationFileItem>> group
                in groups) ...<Widget>[
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(
                  kListRowPadding,
                  2,
                  kListRowPadding,
                  0,
                ),
                sliver: SliverToBoxAdapter(
                  child: _dateHeader(theme, group.key, group.value.length),
                ),
              ),
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(
                  kListRowPadding,
                  0,
                  kListRowPadding,
                  12,
                ),
                sliver: SliverGrid(
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: columns,
                    mainAxisSpacing: gap,
                    crossAxisSpacing: gap,
                    childAspectRatio: 1.0,
                  ),
                  delegate: SliverChildBuilderDelegate(
                    (BuildContext context, int index) => _galleryTile(
                      context,
                      theme,
                      group.value[index],
                      side,
                    ),
                    childCount: group.value.length,
                  ),
                ),
              ),
            ],
            const SliverToBoxAdapter(child: SizedBox(height: 12)),
          ],
        );
      },
    );
  }

  static int _wallColumns(double available) => math.max(
        3,
        ((available + kWallCardGap) / (kWallCardMaxSide + kWallCardGap)).ceil(),
      );

  List<MapEntry<String, List<ConversationFileItem>>> _groupByDay(
    List<ConversationFileItem> items,
  ) {
    final DateTime now = context.deps.clock.nowUtc().toLocal();
    final DateTime today = DateTime(now.year, now.month, now.day);
    final DateTime yesterday = today.subtract(const Duration(days: 1));
    final Map<String, List<ConversationFileItem>> buckets =
        <String, List<ConversationFileItem>>{};
    for (final ConversationFileItem item in items) {
      final DateTime local = item.messageCreatedAt.toLocal();
      final DateTime day = DateTime(local.year, local.month, local.day);
      final String label;
      if (day == today) {
        label = '今天';
      } else if (day == yesterday) {
        label = '昨天';
      } else {
        label =
            '${local.year}-${local.month.toString().padLeft(2, '0')}-${local.day.toString().padLeft(2, '0')}';
      }
      buckets.putIfAbsent(label, () => <ConversationFileItem>[]).add(item);
    }
    return buckets.entries.toList(growable: false);
  }

  Widget _dateHeader(ThemeData theme, String label, int count) => Padding(
        padding: const EdgeInsets.fromLTRB(2, 4, 2, 6),
        child: Row(
          children: <Widget>[
            Text(
              label,
              style: theme.textTheme.labelMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
                fontWeight: FontWeight.w500,
              ),
            ),
            const Spacer(),
            Text(
              '$count 项',
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      );

  bool _matches(FileAttachment file) {
    final FileClass kind = classifyFile(file.fileName, mime: file.mime);
    return switch (_filter) {
      _WallFilter.images => kind == FileClass.image,
      _WallFilter.videos => kind == FileClass.video,
      _WallFilter.files => kind != FileClass.image && kind != FileClass.video,
    };
  }

  void _startDragOut(BuildContext context, FileAttachment file) {
    final String? path = file.localPath;
    if (path == null || path.isEmpty) {
      return;
    }
    unawaited(
      context.deps.platform.startDrag(<String>[path]).catchError(
        (Object _) => DragOutEffect.none,
      ),
    );
  }

  /// Compact 1:1 gallery tile for photos & videos.
  Widget _galleryTile(
    BuildContext context,
    ThemeData theme,
    ConversationFileItem item,
    double side,
  ) {
    final FileAttachment file = item.file;
    final bool broken = _isBroken(file);
    final bool canDragOut = context.deps.platform.supportsDragOut && !broken;
    final bool isVideo =
        classifyFile(file.fileName, mime: file.mime) == FileClass.video;
    final String sizeText = file.size < 0 ? '' : fileSizeText(file.size);

    return DragOutRegion(
      onStart: canDragOut ? () => _startDragOut(context, file) : null,
      builder: (BuildContext context, bool hovered) {
        return Tooltip(
          message: sizeText.isEmpty
              ? file.fileName
              : '${file.fileName} ($sizeText)',
          waitDuration: const Duration(milliseconds: 500),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => unawaited(openLocalPath(
              context,
              path: file.localPath,
              sources: _sources,
              onRepaint: () => setState(() {}),
            )),
            onLongPressStart: (LongPressStartDetails details) =>
                unawaited(_showCardMenu(context, item, details.globalPosition)),
            onSecondaryTapDown: (TapDownDetails details) =>
                unawaited(_showCardMenu(context, item, details.globalPosition)),
            child: PressScale(
              child: AspectRatio(
                aspectRatio: 1,
                child: DecoratedBox(
                  decoration: ShapeDecoration(
                    color: cardSurface(theme),
                    shape: oinkSquircleShape(
                      10,
                      side: BorderSide(
                        color: hovered
                            ? theme.colorScheme.primary
                            : dividerColor(theme),
                        width: 1,
                      ),
                    ),
                  ),
                  child: ClipPath(
                    clipper: ShapeBorderClipper(shape: oinkSquircleShape(10)),
                    child: Stack(
                      fit: StackFit.expand,
                      children: <Widget>[
                        if (broken)
                          Center(
                            child: Icon(
                              Icons.broken_image_outlined,
                              size: math.max(20, side * 0.28),
                              color: dangerBroken,
                            ),
                          )
                        else
                          FileThumbnail(
                            fileName: file.fileName,
                            mime: file.mime,
                            path: file.localPath,
                            unavailable: false,
                            edge: math.max(64, side),
                            radius: 0,
                            preserveAspect: false,
                          ),
                        if (isVideo && !broken)
                          Positioned(
                            right: 5,
                            bottom: 5,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 5,
                                vertical: 1.5,
                              ),
                              decoration: BoxDecoration(
                                color: const Color(0xA60F172A),
                                borderRadius: BorderRadius.circular(5),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: <Widget>[
                                  const Icon(
                                    Icons.play_arrow_rounded,
                                    size: 11,
                                    color: Colors.white,
                                  ),
                                  if (sizeText.isNotEmpty) ...<Widget>[
                                    const SizedBox(width: 2),
                                    Text(
                                      sizeText,
                                      style: const TextStyle(
                                        fontSize: 10,
                                        color: Colors.white,
                                        fontWeight: FontWeight.w500,
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ),
                        if (hovered)
                          Positioned.fill(
                            child: DecoratedBox(
                              decoration: const BoxDecoration(
                                gradient: LinearGradient(
                                  begin: Alignment.topCenter,
                                  end: Alignment.bottomCenter,
                                  colors: <Color>[
                                    Color(0x550F172A),
                                    Color(0x180F172A),
                                    Color(0xC00F172A),
                                  ],
                                ),
                              ),
                              child: Padding(
                                padding: const EdgeInsets.all(5),
                                child: Column(
                                  mainAxisAlignment:
                                      MainAxisAlignment.spaceBetween,
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: <Widget>[
                                    Row(
                                      mainAxisAlignment:
                                          MainAxisAlignment.spaceBetween,
                                      children: <Widget>[
                                        if (canDragOut)
                                          const DragOutGripBadge(label: '拖出')
                                        else
                                          const SizedBox.shrink(),
                                        if (widget.onRevealMessage != null)
                                          GestureDetector(
                                            onTap: () => widget
                                                .onRevealMessage!(item.messageId),
                                            child: Container(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                horizontal: 5,
                                                vertical: 2,
                                              ),
                                              decoration: BoxDecoration(
                                                color: const Color(0x990F172A),
                                                borderRadius:
                                                    BorderRadius.circular(5),
                                              ),
                                              child: const Text(
                                                '↗',
                                                style: TextStyle(
                                                  fontSize: 10,
                                                  color: Colors.white,
                                                ),
                                              ),
                                            ),
                                          ),
                                      ],
                                    ),
                                    Text(
                                      file.fileName,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        fontSize: 10.5,
                                        color: Colors.white,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  /// Compact 52dp single-line row for non-media files (`文件` tab).
  Widget _compactFileRow(
    BuildContext context,
    ThemeData theme,
    ConversationFileItem item,
  ) {
    final FileAttachment file = item.file;
    final bool broken = _isBroken(file);
    final bool canDragOut = context.deps.platform.supportsDragOut && !broken;
    final String sizeText = file.size < 0 ? '' : fileSizeText(file.size);
    final String timeText = dateTimeText(item.messageCreatedAt);

    return DragOutRegion(
      onStart: canDragOut ? () => _startDragOut(context, file) : null,
      builder: (BuildContext context, bool hovered) {
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => unawaited(openLocalPath(
            context,
            path: file.localPath,
            sources: _sources,
            onRepaint: () => setState(() {}),
          )),
          onLongPressStart: (LongPressStartDetails details) =>
              unawaited(_showCardMenu(context, item, details.globalPosition)),
          onSecondaryTapDown: (TapDownDetails details) =>
              unawaited(_showCardMenu(context, item, details.globalPosition)),
          child: PressScale(
            child: Container(
              height: 52,
              color: hovered ? hoverFill(theme) : Colors.transparent,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Row(
                children: <Widget>[
                  if (broken)
                    Container(
                      width: 34,
                      height: 34,
                      decoration: BoxDecoration(
                        color: dangerBroken.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: const Icon(
                        Icons.broken_image_outlined,
                        size: 18,
                        color: dangerBroken,
                      ),
                    )
                  else
                    FileThumbnail(
                      fileName: file.fileName,
                      mime: file.mime,
                      path: file.localPath,
                      unavailable: false,
                      edge: 34,
                      radius: 8,
                    ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          file.fileName,
                          maxLines: 1,
                          softWrap: false,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            fontWeight: FontWeight.w500,
                            color: broken
                                ? theme.colorScheme.onSurfaceVariant
                                : theme.colorScheme.onSurface,
                          ),
                        ),
                        const SizedBox(height: 1),
                        Row(
                          children: <Widget>[
                            if (sizeText.isNotEmpty) ...<Widget>[
                              Text(
                                sizeText,
                                maxLines: 1,
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: theme.colorScheme.onSurfaceVariant,
                                ),
                              ),
                              const SizedBox(width: kMetaLineGap),
                            ],
                            Flexible(
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                alignment: Alignment.centerLeft,
                                child: Text(
                                  timeText,
                                  maxLines: 1,
                                  softWrap: false,
                                  style: theme.textTheme.labelSmall?.copyWith(
                                    color: theme.colorScheme.onSurfaceVariant,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  if (hovered && canDragOut) ...<Widget>[
                    const SizedBox(width: 8),
                    const DragOutGripBadge(),
                  ],
                  if (hovered && widget.onRevealMessage != null) ...<Widget>[
                    const SizedBox(width: 4),
                    IconButton(
                      tooltip: '转到消息',
                      iconSize: 16,
                      visualDensity: VisualDensity.compact,
                      onPressed: () =>
                          widget.onRevealMessage!(item.messageId),
                      icon: Icon(
                        Icons.near_me_outlined,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  /// The card's secondary menu: 「打开」 then 「转到消息」 (0.2.59).
  Future<void> _showCardMenu(
    BuildContext context,
    ConversationFileItem item,
    Offset position,
  ) async {
    final FileAttachment file = item.file;
    final bool mobile = context.deps.platform.isMobile;
    final String? choice = await showFastMenu(
      context,
      position: position,
      rowHeight: mobile ? kMinInteractiveDimension : 36,
      items: <FastMenuItem>[
        FastMenuItem(
          value: 'open',
          label: '打开',
          icon: Icons.open_in_new_rounded,
          enabled: !_isBroken(file),
        ),
        FastMenuItem(
          value: 'reveal',
          label: '转到消息',
          icon: Icons.chat_bubble_outline_rounded,
          enabled: widget.onRevealMessage != null,
        ),
      ],
    );
    if (choice == null || !context.mounted) {
      return;
    }
    switch (choice) {
      case 'open':
        await openLocalPath(
          context,
          path: file.localPath,
          sources: _sources,
          onRepaint: () => setState(() {}),
        );
      case 'reveal':
        widget.onRevealMessage?.call(item.messageId);
    }
  }
}
