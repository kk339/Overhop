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
import 'package:flutter/services.dart';

import '../../domain/drag_out.dart';
import '../../domain/models.dart';
import '../../domain/platform_ports.dart';
import '../../domain/selectors.dart';
import '../../domain/source_availability.dart';
import '../format.dart';
import '../notices.dart';
import '../scope.dart';
import '../shell/shell_module.dart';
import '../theme.dart';
import '../widgets/drag_out_region.dart';
import '../widgets/empty_state.dart';
import '../widgets/fast_menu.dart';
import '../widgets/file_thumbnail.dart';
import '../widgets/image_gallery_viewer.dart';
import '../widgets/overhop_widgets.dart';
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

/// Which slice of the conversation history wall is shown.
enum _WallFilter {
  images('图片'),
  videos('视频'),
  files('文件'),
  texts('文字');

  const _WallFilter(this.label);

  final String label;
}

/// One peer's media/history wall — the right pane's 媒体与文件 segment on desktop,
/// and the full Device Detail & 4-tab History page on mobile when [detailPeer]
/// is supplied.
class DeviceMediaWall extends StatefulWidget {
  /// Creates the wall for the conversation [conversationId].
  const DeviceMediaWall({
    super.key,
    required this.conversationId,
    this.listen,
    this.onRevealMessage,
    this.detailPeer,
    this.detailPeerOnline = false,
    this.onStartMultiSelect,
    this.onArchiveConversation,
  });

  /// The conversation whose media and text history make up the wall.
  final String conversationId;

  /// Optional change notification — the conversation controller, when the pane
  /// owns one.
  final Listenable? listen;

  /// 「转到消息」 — hand [messageId] to whoever can scroll the timeline to it.
  final ValueChanged<String>? onRevealMessage;

  /// Mobile-only: when non-null, renders the full unified Device Detail header,
  /// conversation actions, and underline tabs above the wall inside a single
  /// `CustomScrollView`. Always `null` on desktop.
  final PeerDevice? detailPeer;

  /// Mobile-only: live online flag for [detailPeer].
  final bool detailPeerOnline;

  /// Mobile-only: switches back to timeline and enters multi-select mode.
  final VoidCallback? onStartMultiSelect;

  /// Mobile-only: archives the active conversation and returns to the list.
  final VoidCallback? onArchiveConversation;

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
    final PeerDevice? peer = widget.detailPeer;
    return Material(
      type: MaterialType.transparency,
      child: peer != null
          ? _buildMobileDetail(context, theme, peer)
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                _filterRow(theme),
                Expanded(child: _desktopWall(context, theme)),
              ],
            ),
    );
  }

  /// Unified single-scroll mobile Device Detail & 4-Tab History page.
  Widget _buildMobileDetail(
    BuildContext context,
    ThemeData theme,
    PeerDevice peer,
  ) {
    final double bottomInset = MediaQuery.paddingOf(context).bottom;
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        return CustomScrollView(
          slivers: <Widget>[
            SliverToBoxAdapter(child: _mobileHeader(theme, peer)),
            SliverToBoxAdapter(child: _mobileActions(theme)),
            SliverToBoxAdapter(child: _underlineTabBar(theme)),
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(
                  kListRowPadding,
                  10,
                  kListRowPadding,
                  8,
                ),
                child: _searchBox(theme, width: double.infinity),
              ),
            ),
            ..._wallSlivers(
              context,
              theme,
              maxWidth: constraints.maxWidth,
              isMobileDetail: true,
            ),
            SliverToBoxAdapter(child: SizedBox(height: bottomInset + 20)),
          ],
        );
      },
    );
  }

  Widget _mobileHeader(ThemeData theme, PeerDevice peer) {
    final String alias = peer.alias.trim().isEmpty
        ? shortFingerprint(peer.fingerprint)
        : peer.alias.trim();
    final String ip = (peer.lastIp ?? '').trim();
    final Color dotColor = widget.detailPeerOnline
        ? statusColor(MessageStatus.done)
        : theme.colorScheme.outline;
    final String statusLabel = widget.detailPeerOnline ? '在线' : '离线';
    final String metaText = ip.isEmpty ? statusLabel : '$statusLabel · $ip';
    return Padding(
      padding:
          const EdgeInsets.fromLTRB(kListRowPadding, 14, kListRowPadding, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            alias,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.headlineSmall?.copyWith(
              fontSize: 22,
              fontWeight: FontWeight.w700,
              letterSpacing: -0.3,
              height: 1.2,
            ),
          ),
          const SizedBox(height: 6),
          Row(
            children: <Widget>[
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  color: dotColor,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  metaText,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _mobileActions(ThemeData theme) {
    final List<Widget> rows = <Widget>[
      if (widget.onStartMultiSelect != null)
        _actionRow(
          theme,
          key: const ValueKey<String>('device-detail-multi-select'),
          icon: Icons.checklist_rounded,
          title: '多选消息',
          subtitle: '批量转发或删除会话中的消息',
          onTap: widget.onStartMultiSelect!,
        ),
      if (widget.onArchiveConversation != null)
        _actionRow(
          theme,
          key: const ValueKey<String>('device-detail-archive'),
          icon: Icons.archive_outlined,
          title: '归档会话',
          subtitle: '隐藏到已归档列表，历史记录仍保留',
          onTap: widget.onArchiveConversation!,
        ),
    ];
    if (rows.isEmpty) {
      return const SizedBox.shrink();
    }
    return Padding(
      padding:
          const EdgeInsets.fromLTRB(kListRowPadding, 0, kListRowPadding, 16),
      child: OverhopGroup(children: rows),
    );
  }

  Widget _actionRow(
    ThemeData theme, {
    Key? key,
    required IconData icon,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
  }) {
    return InkWell(
      key: key,
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Row(
          children: <Widget>[
            Container(
              width: 34,
              height: 34,
              decoration: ShapeDecoration(
                color: theme.colorScheme.primary.withValues(alpha: 0.09),
                shape: overhopSquircleShape(10),
              ),
              child: Icon(
                icon,
                size: 18,
                color: theme.colorScheme.primary,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  const SizedBox(height: 1),
                  Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Icon(
              Icons.chevron_right_rounded,
              size: 20,
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ],
        ),
      ),
    );
  }

  /// Clean horizontal underline tab bar for mobile Device Detail:
  /// `图片 | 视频 | 文件 | 文字` with a 2.5px rounded primary indicator bar.
  Widget _underlineTabBar(ThemeData theme) {
    final Color line = dividerColor(theme);
    final Color primary = theme.colorScheme.primary;
    final bool reduced = MediaQuery.disableAnimationsOf(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: line, width: 1)),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: kListRowPadding),
        child: Row(
          children: <Widget>[
            for (final _WallFilter filter in _WallFilter.values)
              Expanded(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () {
                    if (_filter != filter) {
                      unawaited(HapticFeedback.selectionClick());
                      setState(() => _filter = filter);
                    }
                  },
                  child: SizedBox(
                    height: 44,
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: <Widget>[
                        Expanded(
                          child: Center(
                            child: Text(
                              filter.label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.titleSmall?.copyWith(
                                fontSize: 14,
                                fontWeight: _filter == filter
                                    ? FontWeight.w600
                                    : FontWeight.w400,
                                color: _filter == filter
                                    ? primary
                                    : theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                        ),
                        AnimatedContainer(
                          duration: reduced ? Duration.zero : kMotionBase,
                          curve: kCurveOutExpo,
                          height: 2.5,
                          width: _filter == filter ? 28 : 0,
                          decoration: BoxDecoration(
                            color: _filter == filter
                                ? primary
                                : Colors.transparent,
                            borderRadius: BorderRadius.circular(2),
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
    );
  }

  Widget _searchBox(ThemeData theme, {required double width}) => SizedBox(
        width: width,
        height: 36,
        child: TextField(
          key: const ValueKey<String>('media-wall-search'),
          controller: _searchController,
          onChanged: (String value) => setState(() => _query = value),
          textAlignVertical: TextAlignVertical.center,
          style: theme.textTheme.bodySmall,
          decoration: InputDecoration(
            hintText: _filter == _WallFilter.texts ? '筛选文字内容' : '筛选文件名',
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

  /// Desktop filter bar: `图片 / 视频 / 文件 / 文字` segmented bar + inline filter.
  Widget _filterRow(ThemeData theme) => Padding(
        padding:
            const EdgeInsets.fromLTRB(kListRowPadding, 10, kListRowPadding, 8),
        child: LayoutBuilder(
          builder: (BuildContext context, BoxConstraints constraints) {
            final Widget segmented = OverhopSegmented<_WallFilter>(
              value: _filter,
              options: const <(_WallFilter, String)>[
                (_WallFilter.images, '图片'),
                (_WallFilter.videos, '视频'),
                (_WallFilter.files, '文件'),
                (_WallFilter.texts, '文字'),
              ],
              onChanged: (_WallFilter next) => setState(() => _filter = next),
            );
            final Widget searchBox = _searchBox(
              theme,
              width: constraints.maxWidth >= 500 ? 200 : double.infinity,
            );
            if (constraints.maxWidth >= 500) {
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

  Widget _desktopWall(BuildContext context, ThemeData theme) {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        return CustomScrollView(
          slivers: <Widget>[
            ..._wallSlivers(
              context,
              theme,
              maxWidth: constraints.maxWidth,
              isMobileDetail: false,
            ),
            const SliverToBoxAdapter(child: SizedBox(height: 12)),
          ],
        );
      },
    );
  }

  /// High-density sliver builders shared by desktop and mobile detail views:
  /// * `图片` & `视频`: square gallery grid grouped by date (3 cols narrow, 5–6 wide);
  /// * `文件`: compact 52dp single-line rows inside [OverhopGroup] cards by date;
  /// * `文字`: newest-first text records inside [OverhopGroup] cards by date.
  List<Widget> _wallSlivers(
    BuildContext context,
    ThemeData theme, {
    required double maxWidth,
    required bool isMobileDetail,
  }) {
    final String normalizedQuery = _query.trim().toLowerCase();

    Widget wrapEmpty(Widget empty) => isMobileDetail
        ? SliverPadding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 32),
            sliver: SliverToBoxAdapter(child: empty),
          )
        : SliverFillRemaining(hasScrollBody: false, child: empty);

    if (_filter == _WallFilter.texts) {
      final List<ChatMessage> allTexts = _textMessages(context);
      if (allTexts.isEmpty) {
        return <Widget>[
          wrapEmpty(
            const EmptyState(
              title: '暂无文字记录',
              message: '发送或收到的文字消息会显示在这里',
              icon: Icons.chat_bubble_outline_rounded,
            ),
          ),
        ];
      }
      final List<ChatMessage> matched = normalizedQuery.isEmpty
          ? allTexts
          : allTexts
              .where((ChatMessage m) =>
                  (m.textBody ?? '').toLowerCase().contains(normalizedQuery))
              .toList(growable: false);
      if (matched.isEmpty) {
        return <Widget>[
          wrapEmpty(
            const EmptyState(
              title: '没有匹配的文字',
              message: '换个关键词试试',
              icon: Icons.search_off,
            ),
          ),
        ];
      }
      final String incomingLabel = _incomingSenderLabel(context);
      final List<MapEntry<String, List<ChatMessage>>> groups =
          _groupMessagesByDay(matched);
      return <Widget>[
        for (final MapEntry<String, List<ChatMessage>> group in groups)
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(
              kListRowPadding,
              2,
              kListRowPadding,
              12,
            ),
            sliver: SliverToBoxAdapter(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  _dateHeader(theme, group.key, group.value.length),
                  OverhopGroup(
                    children: <Widget>[
                      for (final ChatMessage message in group.value)
                        _textMessageRow(
                          context,
                          theme,
                          message,
                          incomingLabel: incomingLabel,
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),
      ];
    }

    final List<ConversationFileItem> allInCategory = _items()
        .where((ConversationFileItem item) => _matches(item.file))
        .toList();
    if (allInCategory.isEmpty) {
      return <Widget>[wrapEmpty(const EmptyState.conversationFiles())];
    }
    final List<ConversationFileItem> items = normalizedQuery.isEmpty
        ? allInCategory
        : allInCategory
            .where((ConversationFileItem item) =>
                item.file.fileName.toLowerCase().contains(normalizedQuery))
            .toList();
    if (items.isEmpty) {
      return <Widget>[
        wrapEmpty(
          const EmptyState(
            title: '没有匹配的文件',
            message: '换个关键词试试',
            icon: Icons.search_off,
          ),
        ),
      ];
    }

    final List<MapEntry<String, List<ConversationFileItem>>> groups =
        _groupByDay(items);

    if (_filter == _WallFilter.files) {
      return <Widget>[
        for (final MapEntry<String, List<ConversationFileItem>> group in groups)
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(
              kListRowPadding,
              2,
              kListRowPadding,
              12,
            ),
            sliver: SliverToBoxAdapter(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  _dateHeader(theme, group.key, group.value.length),
                  OverhopGroup(
                    children: <Widget>[
                      for (final ConversationFileItem item in group.value)
                        _compactFileRow(context, theme, item),
                    ],
                  ),
                ],
              ),
            ),
          ),
      ];
    }

    final bool narrow = maxWidth < kNarrowBreakpoint;
    final double gap = narrow ? _kPhoneGalleryGap : kWallCardGap;
    final double available = math.max(0, maxWidth - kListRowPadding * 2);
    final int columns = narrow ? 3 : _wallColumns(available);
    final double side = columns > 0
        ? math.max(0, (available - (columns - 1) * gap) / columns)
        : 0;

    return <Widget>[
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
                allGalleryItems: items,
              ),
              childCount: group.value.length,
            ),
          ),
        ),
      ],
    ];
  }

  List<ChatMessage> _textMessages(BuildContext context) {
    final List<ChatMessage> history =
        context.deps.repo.history(widget.conversationId);
    final List<ChatMessage> texts = <ChatMessage>[
      for (int i = history.length - 1; i >= 0; i--)
        if (history[i].kind == MessageKind.text &&
            (history[i].textBody ?? '').trim().isNotEmpty)
          history[i],
    ];
    texts.sort(
      (ChatMessage a, ChatMessage b) => b.createdAt.compareTo(a.createdAt),
    );
    return texts;
  }

  String _incomingSenderLabel(BuildContext context) {
    final PeerDevice? detailPeer = widget.detailPeer;
    if (detailPeer != null && detailPeer.alias.trim().isNotEmpty) {
      return detailPeer.alias.trim();
    }
    for (final Conversation conv
        in context.deps.repo.conversations(includeArchived: true)) {
      if (conv.id != widget.conversationId) {
        continue;
      }
      final String? fp = conv.deviceFingerprint;
      if (fp != null && fp.isNotEmpty) {
        final PeerDevice? peer = context.deps.repo.device(fp);
        if (peer != null && peer.alias.trim().isNotEmpty) {
          return peer.alias.trim();
        }
      }
      break;
    }
    return '对方';
  }

  List<MapEntry<String, List<ChatMessage>>> _groupMessagesByDay(
    List<ChatMessage> messages,
  ) {
    final DateTime now = context.deps.clock.nowUtc().toLocal();
    final DateTime today = DateTime(now.year, now.month, now.day);
    final DateTime yesterday = today.subtract(const Duration(days: 1));
    final Map<String, List<ChatMessage>> buckets =
        <String, List<ChatMessage>>{};
    for (final ChatMessage msg in messages) {
      final DateTime local = msg.createdAt.toLocal();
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
      buckets.putIfAbsent(label, () => <ChatMessage>[]).add(msg);
    }
    return buckets.entries.toList(growable: false);
  }

  Widget _textMessageRow(
    BuildContext context,
    ThemeData theme,
    ChatMessage message, {
    required String incomingLabel,
  }) {
    final bool outgoing = message.direction == MessageDirection.outgoing;
    final String sender = outgoing ? '本机' : incomingLabel;
    final String timeLabel = dateTimeText(message.createdAt);
    final String body = (message.textBody ?? '').trim();

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onLongPressStart: (LongPressStartDetails details) =>
          unawaited(_showTextMenu(context, message, details.globalPosition)),
      onSecondaryTapDown: (TapDownDetails details) =>
          unawaited(_showTextMenu(context, message, details.globalPosition)),
      child: InkWell(
        onTap: widget.onRevealMessage == null
            ? null
            : () => widget.onRevealMessage!(message.id),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      sender,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: outgoing
                            ? theme.colorScheme.primary
                            : theme.colorScheme.onSurfaceVariant,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    timeLabel,
                    maxLines: 1,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                body,
                maxLines: 5,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodyMedium?.copyWith(height: 1.4),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _showTextMenu(
    BuildContext context,
    ChatMessage message,
    Offset position,
  ) async {
    final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);
    final bool mobile = context.deps.platform.isMobile;
    final String? choice = await showFastMenu(
      context,
      position: position,
      rowHeight: mobile ? kMinInteractiveDimension : 36,
      items: <FastMenuItem>[
        const FastMenuItem(
          value: 'copy',
          label: '复制文字',
          icon: Icons.copy_rounded,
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
      case 'copy':
        await Clipboard.setData(ClipboardData(text: message.textBody ?? ''));
        showTransientNoticeOn(messenger, '已复制文字');
      case 'reveal':
        widget.onRevealMessage?.call(message.id);
    }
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
      _WallFilter.texts => false,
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
    double side, {
    required List<ConversationFileItem> allGalleryItems,
  }) {
    final FileAttachment file = item.file;
    final bool broken = _isBroken(file);
    final bool canDragOut = context.deps.platform.supportsDragOut && !broken;
    final FileClass kind = classifyFile(file.fileName, mime: file.mime);
    final bool isImage = kind == FileClass.image;
    final bool isVideo = kind == FileClass.video;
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
            onTap: () => unawaited(
              isImage
                  ? _openWallImage(context, item, allGalleryItems)
                  : openLocalPath(
                      context,
                      path: file.localPath,
                      sources: _sources,
                      onRepaint: () => setState(() {}),
                    ),
            ),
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
                    shape: overhopSquircleShape(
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
                    clipper: ShapeBorderClipper(shape: overhopSquircleShape(10)),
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

  Future<void> _openWallImage(
    BuildContext context,
    ConversationFileItem tapped,
    List<ConversationFileItem> allGalleryItems,
  ) async {
    final FileAttachment file = tapped.file;
    final String? path = file.localPath;
    if (_isBroken(file) ||
        path == null ||
        path.isEmpty ||
        !await context.deps.platform.exists(path)) {
      if (!context.mounted) {
        return;
      }
      await openLocalPath(
        context,
        path: file.localPath,
        sources: _sources,
        onRepaint: () => setState(() {}),
      );
      return;
    }
    if (!context.mounted) {
      return;
    }
    final List<GalleryImageItem> galleryItems = <GalleryImageItem>[];
    for (final ConversationFileItem entry in allGalleryItems) {
      final FileAttachment att = entry.file;
      final String? attPath = att.localPath;
      if (attPath == null || attPath.isEmpty) {
        continue;
      }
      if (classifyFile(att.fileName, mime: att.mime) != FileClass.image) {
        continue;
      }
      if (att.id != file.id && _isBroken(att)) {
        continue;
      }
      galleryItems.add(
        GalleryImageItem(
          fileId: att.id,
          fileName: att.fileName,
          localPath: attPath,
          size: att.size,
          messageId: entry.messageId,
          mime: att.mime,
          timestamp: entry.messageCreatedAt,
        ),
      );
    }
    int initialIndex = galleryItems
        .indexWhere((GalleryImageItem item) => item.fileId == file.id);
    if (initialIndex < 0) {
      galleryItems.add(
        GalleryImageItem(
          fileId: file.id,
          fileName: file.fileName,
          localPath: path,
          size: file.size,
          messageId: tapped.messageId,
          mime: file.mime,
          timestamp: tapped.messageCreatedAt,
        ),
      );
      initialIndex = galleryItems.length - 1;
    }
    await showImageGalleryViewer(
      context,
      items: galleryItems,
      initialIndex: initialIndex,
      onOpenExternal: (GalleryImageItem img) => unawaited(
        openLocalPath(
          context,
          path: img.localPath,
          sources: _sources,
          onRepaint: () => setState(() {}),
        ),
      ),
      onShareOrReveal: (GalleryImageItem img) =>
          unawaited(_shareOrRevealGalleryItem(context, img)),
      onRevealMessage: widget.onRevealMessage == null
          ? null
          : (GalleryImageItem img) {
              final String? msgId = img.messageId;
              if (msgId != null && msgId.isNotEmpty) {
                widget.onRevealMessage!(msgId);
              }
            },
    );
  }

  Future<void> _shareOrRevealGalleryItem(
    BuildContext context,
    GalleryImageItem item,
  ) async {
    final PlatformPorts platform = context.deps.platform;
    final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);
    try {
      if (platform.isMobile) {
        await platform.shareFile(item.localPath);
      } else {
        await platform.revealInFolder(item.localPath);
      }
    } on Object catch (error) {
      showTransientNoticeOn(
        messenger,
        platform.isMobile ? '分享失败：$error' : '打开位置失败：$error',
        bottomInset: kComposerNoticeInset,
      );
    }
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
