/// The right pane of the three-pane shell (design §1.4 / §2.4 / §6).
///
/// It is a **dispatcher** over `ShellController.module` and the single owner of
/// the per-conversation `ConversationController` (design §2.5): when the
/// selected conversation changes, the old controller is disposed and a new one
/// is built and loaded. It also renders the conversation header (peer avatar +
/// alias + online marker + the 时间线 / 媒体与文件 segment + menu) and the
/// narrow window's back affordance.
///
/// **0.2.72 — one segmented control, two views.** The header's segment used to
/// be 「消息 / 文件」 with a separate `Icons.tune` button beside it that pushed
/// `DeviceProfilePage` (the 图片 / 视频 / 文件 wall) as a whole page; the phone
/// bar carried the same pair. That is now **one** segment: 时间线 (the thread)
/// and 媒体与文件 (the wall, embedded — `panes/device_profile.dart`). The tune
/// button, its constructor, the `_openDeviceProfile` push and the flat
/// `ConversationFiles` list are gone with it: the wall already shows every
/// attachment of this conversation, split by kind, and the flat list was the
/// thing the user read as 「电脑这只有一个文件」.
///
/// The selected recent file (recent-files module) is read from the **same**
/// `RecentFilesController` the middle pane uses (design §2.4): the shell carries
/// only `selectedFileId` / `selectedFileMessageId` (design §2.3), which this
/// pane resolves against `RecentFilesController.visible`. Both panes therefore
/// render the *one* `RecentFileItem` — including its single `sourceMissing`
/// verdict, so the two panes can never disagree about whether a file is gone.
///
/// **Layering (design §9.6):** imports only `package:flutter/**`, this package's
/// `domain/**`, `controllers/**` and sibling `ui/**` — never `dart:io` /
/// `dart:ffi` / `lanlink_core` / `lanlink_store`.
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../../bootstrap/app_deps.dart';
import '../../controllers/conversation_controller.dart';
import '../../controllers/home_controller.dart';
import '../../controllers/recent_files_controller.dart';
import '../../domain/models.dart';
import '../../domain/platform_ports.dart';
import '../../domain/selectors.dart';
import '../../domain/transfer_service.dart';
import '../format.dart';
import '../panes/conversation_thread.dart';
import '../panes/device_profile.dart';
import '../panes/file_detail.dart';
import '../scope.dart';
import '../notices.dart';
import '../theme.dart';
import '../widgets/overhop_widgets.dart';
import '../widgets/device_row.dart';
import '../widgets/empty_state.dart';
import '../widgets/fade_in.dart';
import '../widgets/fast_menu.dart';
import '../widgets/loading_state.dart';
import 'shell_controller.dart';
import 'shell_module.dart';
import 'share_intake.dart';

/// The right pane: the selected conversation, the selected file detail, or a
/// module placeholder.
class DetailPane extends StatefulWidget {
  /// Creates the right pane.
  ///
  /// [showBack] draws the narrow-window "←" (design §6.1), wired to
  /// `ShellController.closeDetail`.
  const DetailPane({
    super.key,
    required this.controller,
    required this.home,
    required this.recentFiles,
    this.shareIntake,
    this.onRetargetDraft,
    this.showBack = false,
  });

  /// The shared shell state (module + selection + right tab).
  final ShellController controller;

  /// The app-level home state (merged cards for the peer header).
  final HomeController home;

  /// The app-level recent-files state — the **same** source the middle pane
  /// reads, so a selected row's file (and its `sourceMissing` verdict) is
  /// identical on both sides.
  final RecentFilesController recentFiles;

  /// The inbound-share intake (0.2.18), or `null` in a test that mounts this
  /// pane alone. When present, a file the user shared **into** lanlink is handed
  /// to the thread as an unsent draft (`ShareIntake.draftFor`), so it appears
  /// above the composer and waits for 发送.
  final ShareIntake? shareIntake;

  /// Asks to move the staged draft to another device (0.2.63), or `null` when
  /// this host has no device chooser to offer.
  ///
  /// Only the shell can answer it: it owns the picker and the selection the draft
  /// is keyed on. The pane therefore does no work of its own — it only forwards
  /// the callback to the thread, which draws 「改发到…」 **only when it is
  /// non-null** (so a thread mounted by a test, or by a host without the shell,
  /// keeps the pre-0.2.63 one-line row).
  final VoidCallback? onRetargetDraft;

  /// Whether to draw the narrow-window back affordance.
  final bool showBack;

  @override
  State<DetailPane> createState() => _DetailPaneState();
}

class _DetailPaneState extends State<DetailPane> {
  ConversationController? _conversation;
  String? _boundConversationId;
  bool _listening = false;
  StreamSubscription<List<InboundTransfer>>? _inboundSub;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_listening) {
      widget.controller.addListener(_onShellChanged);
      widget.home.addListener(_onShellChanged);
      // A share landing (or being sent / discarded) must repaint this pane — the
      // draft row lives in the thread below it.
      widget.shareIntake?.addListener(_onShellChanged);
      _listening = true;
    }
    _inboundSub ??=
        context.deps.transfer.inboundTransfers.listen((List<InboundTransfer> _) {
      if (mounted) {
        setState(() {});
      }
    });
    _reconcileConversation();
  }

  @override
  void dispose() {
    if (_listening) {
      widget.controller.removeListener(_onShellChanged);
      widget.home.removeListener(_onShellChanged);
      widget.shareIntake?.removeListener(_onShellChanged);
    }
    _conversation?.dispose();
    unawaited(_inboundSub?.cancel());
    widget.controller.conversationController = null;
    super.dispose();
  }

  void _onShellChanged() {
    _reconcileConversation();
    if (mounted) {
      setState(() {});
    }
  }

  /// Creates / disposes the per-selection [ConversationController] (design
  /// §2.5). A no-op while the bound conversation id is unchanged, so a rebuild
  /// never re-creates or re-loads the thread.
  void _reconcileConversation() {
    widget.controller.syncAuthoritativeConversation();
    final String? id = widget.controller.selectedConversationId;
    if (id == _boundConversationId) {
      return;
    }
    _conversation?.dispose();
    _conversation = null;
    // 0.2.41: the shell's ⋯ menu points at whatever conversation is open, so the
    // reference has to be withdrawn together with the controller it named.
    widget.controller.conversationController = null;
    _boundConversationId = id;
    if (id == null) {
      return;
    }
    final AppDeps deps = context.deps;
    final ConversationController conversation = ConversationController(
      repo: deps.repo,
      orchestrator: deps.orchestrator,
      platform: deps.platform,
      ids: deps.ids,
      clock: deps.clock,
      conversationId: id,
      // 0.2.23: a delivered send frees the app's temporary copy of each picked /
      // shared file, so `cache/lanlink-picked/` no longer grows by one full copy
      // per file the user ever sends.
      pickedCache: deps.pickedCache,
    );
    _conversation = conversation;
    widget.controller.conversationController = conversation; // 0.2.41
    unawaited(conversation.load());
  }

  @override
  Widget build(BuildContext context) {
    // The narrow window shows one module at a time and needs a way back to the
    // list — for **both** detail kinds (conversation AND file), so the ← bar is
    // drawn here, wrapping whichever module body is active (M5 §3.4 / A2-4).
    // `showBack` is only `true` on a narrow window (the host passes it), so the
    // wide / compact layouts never draw a ← bar (constraints #1 / #5).
    final Widget body = switch (widget.controller.module) {
      ShellModule.conversations => _conversationModule(context),
      ShellModule.recentFiles => _fileModule(context),
      ShellModule.archived => const EmptyState(
          title: '已归档',
          message: '已归档的会话保留在「已归档」里；在列表中点「恢复到列表」即可放回会话列表',
          icon: Icons.archive_outlined,
        ),
      ShellModule.settings => const EmptyState(
          title: '设置',
          message: '请见左侧的设置列表',
          icon: Icons.settings_outlined,
        ),
    };
    // docs/19 §8-②: the right pane shares **one** surface with the middle pane
    // (`kPaneSurface`), so the two read as a single sheet cut by a seam. It used
    // to paint `colorScheme.surface` (#FAF8FF, a seed-tinted white) of its own —
    // that is what made the columns read as three differently-tinted bands.
    return Container(
      color: paneSurface(Theme.of(context)),
      child: body,
    );
  }

  // ── conversation module ──────────────────────────────────────────────────

  Widget _conversationModule(BuildContext context) {
    final String? conversationId = widget.controller.selectedConversationId;
    if (conversationId == null) {
      // H36: never a blank hole — the global placeholder.
      return const EmptyState.rightPlaceholder();
    }
    final ConversationController? conversation = _conversation;
    if (conversation == null) {
      return const LoadingState(showProgress: false);
    }
    final PeerDevice peer = _peerFor(context, conversationId);
    // A file the user shared **into** lanlink, staged for THIS conversation and
    // still unsent. `draftFor` returns it only for its own conversation, so
    // switching devices can never offer to send someone else's staged files.
    final ShareDraft? shareDraft = widget.shareIntake?.draftFor(conversationId);
    return Column(
      children: <Widget>[
        if (!widget.showBack) ...<Widget>[
          _conversationHeader(context, peer),
          const Divider(height: 1, thickness: 1),
        ],
        Expanded(
          child: FadeIn(
            key: ValueKey<String>(
              'right-${widget.controller.rightTab.name}-$conversationId',
            ),
            offset: widget.showBack
                ? Offset(
                    widget.controller.rightTab == RightTab.media ? 18 : -18,
                    0,
                  )
                : const Offset(0, 6),
            child: widget.controller.rightTab == RightTab.timeline
                ? ConversationThread(
                    // A fresh key per conversation gives each thread a fresh State
                    // (the source-existence probe is per-conversation).
                    key: ValueKey<String>('messages-$conversationId'),
                    controller: conversation,
                    peer: peer,
                    sharedPaths: shareDraft?.paths ?? const <String>[],
                    onSharedSent: widget.shareIntake?.consumeDraft,
                    onSharedDiscarded: widget.shareIntake?.discardDraft,
                    onRetargetDraft: widget.onRetargetDraft,
                  )
                // The wall, in the pane (0.2.72). Keyed per conversation for the
                // same reason the thread is: its `State` holds the filter
                // selection and that conversation's disk verdicts, neither of
                // which may leak into the next device.
                : DeviceMediaWall(
                    key: ValueKey<String>('media-$conversationId'),
                    conversationId: conversationId,
                    listen: conversation,
                    onRevealMessage: _revealMessage,
                    detailPeer: widget.showBack ? peer : null,
                    detailPeerOnline: widget.showBack && peer.isOnline,
                    onStartMultiSelect:
                        widget.showBack ? _startMobileMultiSelect : null,
                    onArchiveConversation: widget.showBack
                        ? () => _archiveMobileConversation(context)
                        : null,
                  ),
          ),
        ),
      ],
    );
  }

  /// Whether [conversation] has an outgoing or active inbound transfer in flight
  /// right now for [peerFingerprint].
  ///
  /// Used to stop the device marker from reading "离线" while bytes are still
  /// moving — the transfer's own state is the more truthful signal.
  bool _isTransferring(
    ConversationController? conversation, {
    required String peerFingerprint,
  }) {
    final List<ChatMessage>? messages = conversation?.messages.valueOrNull;
    final bool outgoingActive = messages != null &&
        messages.any((ChatMessage message) =>
            message.direction == MessageDirection.outgoing &&
            message.status == MessageStatus.transferring);
    if (outgoingActive) {
      return true;
    }
    final String peerFp = normalizeDeviceFingerprint(peerFingerprint);
    if (peerFp.isEmpty) {
      return false;
    }
    return context.deps.transfer.activeInbound.any(
      (InboundTransfer t) =>
          normalizeDeviceFingerprint(t.senderFingerprint) == peerFp,
    );
  }

  /// The device marker: an 8px dot plus a one-word status.
  ///
  /// Precedence: `online` wins outright. A live [transferring] conversation only
  /// overrides the **offline** verdict — because "离线" is the word the user read
  /// as a failure while his file was still uploading. When the peer already reads
  /// online there is nothing to correct, so no third state is added.
  Widget _statusLine(
    ThemeData theme, {
    required bool transferring,
    required bool online,
    required Color dot,
  }) {
    final Color color = (!online && transferring)
        ? statusColor(MessageStatus.transferring)
        : dot;
    final String label = online ? '在线' : (transferring ? '传输中' : '离线');
    return Row(
      children: <Widget>[
        Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: 6),
        Text(
          label,
          style: theme.textTheme.labelSmall
              ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
        ),
      ],
    );
  }

  /// The conversation header: avatar + alias + online marker + the
  /// 时间线 / 媒体与文件 segment + menu (PRD §1.4), with `地址 · 协议` on a second
  /// line under the name — the reference header's two-row shape (see
  /// [_headerSubtitle]), still in [kPaneHeaderHeight] (58 → 64, UI review).
  ///
  /// **Phone (narrow, `showBack`) is deliberately thinner (M5 §B):** the top bar
  /// already shows the peer's name, so the avatar and a second copy of the name —
  /// the "设备卡" the user called a thick 额头 — are dropped, leaving one line:
  /// status marker + menu. Desktop (wide / compact) renders exactly as before.
  Widget _conversationHeader(BuildContext context, PeerDevice peer) {
    final ThemeData theme = Theme.of(context);
    final bool online = peer.isOnline;
    final Color onlineDot =
        online ? statusColor(MessageStatus.done) : theme.colorScheme.outline;
    final ConversationController? conversation = _conversation;

    if (widget.showBack) {
      // Phone (narrow): the bar above already carries ← / name / ⋮, and the
      // segment's two options are drawn as chips by [_tabBar] below this point
      // (docs/18 §2.4), so this row is gone entirely — hence no header widget at
      // all. Wide / compact keep the full kPaneHeaderHeight (64 dp) header,
      // options in an `OverhopSegmented`, so the two platforms stay one product.
      return const SizedBox.shrink();
    }

    final String alias =
        peer.alias.isEmpty ? shortFingerprint(peer.fingerprint) : peer.alias;
    // 0.2.66 (spec §2-B): the **right column's** header is exactly
    // [kPaneHeaderHeight] — the same 64 as the left brand head and the middle
    // module head — and the pane then draws its 1 px hairline (the `Divider`
    // below `_conversationHeader`'s call site). The old 11 + 36 + 11 padding made
    // this row 58 by accident; it is now the box (58 → 64: Flutter's CJK line
    // box is taller than the browser's, see the constant's doc).
    return SizedBox(
      height: kPaneHeaderHeight,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(18, 0, 10, 0),
        child: Row(
          children: <Widget>[
            OverhopDeviceAvatar(
              icon: deviceKindIcon(peer.kind),
              online: online,
              size: kDetailAvatarDiameter,
              radius: 12,
              dotColor: onlineDot,
              cutoutColor: paneSurface(theme),
            ),
            const SizedBox(width: 12),
            Expanded(
              // **Two lines in one kPaneHeaderHeight box.** The reference header carries the
              // name + online pill on the first line and `<ip> · lanlink/v1
              // 加密会话` on the second; the height stays [kPaneHeaderHeight]
              // (three columns aligned), so the *line boxes* are what give —
              // 14/1.25 on top (17.5), 12/1.2 under it (14.4), 1 px between:
              // ~35 in total, level with the 36 avatar and 23 px clear of the
              // box, so no `RenderFlex overflowed` at any density.
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Row(
                    children: <Widget>[
                      Flexible(
                        child: Text(
                          alias,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          // `titleSmall` / w600 — **not** the reference's 15.
                          // The name's measured width is a budget
                          // `desktop_device_profile_test.dart` already spends
                          // down to a few dp (see `OverhopSegmented`'s
                          // `_segmentInset` note: 4 dp is the whole difference
                          // between a 40-character name fitting and being
                          // ellipsised). +7 % (14 → 15) would put ~40 px past
                          // that line, so the extra size stays a non-goal; the
                          // -0.2 tracking comes from the middle pane's title and
                          // only ever narrows the box.
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w600,
                            letterSpacing: -0.2,
                            height: 1.25,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: online
                              ? statusDeviceOn.withValues(alpha: 0.12)
                              : theme.colorScheme.surfaceContainer,
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: _statusMarker(
                          theme,
                          conversation: conversation,
                          peerFingerprint: peer.fingerprint,
                          online: online,
                          dot: onlineDot,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 1),
                  Text(
                    _headerSubtitle(peer),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelSmall?.copyWith(
                      fontSize: 12,
                      height: 1.2,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            OverhopSegmented<RightTab>(
              value: widget.controller.rightTab,
              options: RightTab.values
                  .map((RightTab t) => (t, t.label))
                  .toList(growable: false),
              onChanged: widget.controller.setRightTab,
            ),
            const SizedBox(width: 6),
            _menuButton(context),
          ],
        ),
      ),
    );
  }

  /// The header's **second line**: `<ip> · lanlink/v1 加密会话`.
  ///
  /// * the address is [PeerDevice.lastIp] — the *observed* address, filled by
  ///   `selectors.dart::mergeDeviceCards` from the live `DiscoveredPeer.address`
  ///   (and by history from the stored device row). It is `null` when the peer
  ///   has never been seen on the network, and it is **not** invented then: no
  ///   `0.0.0.0`, no loopback, no remembered guess.
  /// * `lanlink/v1` is the frame protocol the two ends actually speak
  ///   (`core/lib/src/protocol/constants.dart::kFrameVersion = 1`), and the
  ///   session is TLS with client certificates — so "加密会话" is a fact, not a
  ///   marketing word.
  ///
  /// With no address the whole IP segment **and its separator** are dropped and
  /// the line reads `lanlink/v1` alone (the brief's wording): an `— · ` prefix
  /// or a naked `·` would read as a rendering bug rather than as "this peer's
  /// address is unknown".
  String _headerSubtitle(PeerDevice peer) {
    final String ip = (peer.lastIp ?? '').trim();
    return ip.isEmpty ? 'lanlink/v1' : '$ip · lanlink/v1 加密会话';
  }

  /// 「转到消息」 from the 媒体与文件 segment: bring the timeline forward and ask it
  /// to scroll to [messageId].
  ///
  /// This is what the removed `_openDeviceProfile` used to do with the pushed
  /// page's route result (`Navigator.pop(messageId)`). Two steps, in this order:
  ///
  /// 1. **switch the segment first** — the wall is about to be disposed, and the
  ///    thread it points at is only mounted on 时间线; asking for a reveal while
  ///    文件 was showing would park the request on the controller (which is where
  ///    it has to live anyway, see 2) but show the user nothing;
  /// 2. `requestReveal` on the controller, **not** the timeline's `State`: that
  ///    is the object that survives the segment switch, and it is the only way to
  ///    say "scroll to this message" (0.2.59's contract, unchanged).
  void _revealMessage(String messageId) {
    widget.controller.setRightTab(RightTab.timeline);
    widget.controller.conversationController?.requestReveal(messageId);
  }

  /// The online / offline / "传输中" marker.
  ///
  /// ★ Honesty (#3): rebuilt from the conversation's own state so an in-flight
  /// transfer wins over a stale "offline" — the user's report was "it showed
  /// 离线 but it was still sending", and he read the badge as a failure. Scoped
  /// to this small subtree (the thread has its own subscription), so a status
  /// change never rebuilds the whole pane.
  Widget _statusMarker(
    ThemeData theme, {
    required ConversationController? conversation,
    required String peerFingerprint,
    required bool online,
    required Color dot,
  }) {
    if (conversation == null) {
      return _statusLine(
        theme,
        transferring: _isTransferring(null, peerFingerprint: peerFingerprint),
        online: online,
        dot: dot,
      );
    }
    return AnimatedBuilder(
      animation: conversation,
      builder: (BuildContext context, Widget? _) => _statusLine(
        theme,
        transferring:
            _isTransferring(conversation, peerFingerprint: peerFingerprint),
        online: online,
        dot: dot,
      ),
    );
  }

  /// The conversation overflow menu (归档会话 / 多选).
  ///
  /// **0.2.72 — 查看指纹 is gone.** The row printed `PeerDevice.fingerprint` into a
  /// transient notice, and it was the only "verification" the UI ever offered.
  /// It verified nothing: certificate pinning is automatic in the core
  /// (`core/.../peer_client.dart` REJECTs a mismatching peer inside the
  /// handshake), and no surface here compares a fingerprint against anything, so
  /// a string of hex only *looked* like something the user could check. Keeping
  /// it would have been a picture of a feature we do not have — the same rule
  /// that removed 消息通知 / 自动接收 from the media wall.
  ///
  /// An `IconButton` over `showFastMenu`, not a `PopupMenuButton`: the header's
  /// ⋮ and the file bubble's right click now open the **same** menu — 160 ms in
  /// / 100 ms out on the Fluent curve, radius 8, 36 px rows with a mouse. The
  /// framework's menu was 300 ms with Material's own styling, and having both in
  /// one app is exactly what read as "菜单丑".
  ///
  /// The `Builder` supplies the *button's* box to `fastMenuAnchorOf`, so the
  /// menu drops from this corner instead of the pane's.
  Widget _menuButton(BuildContext context) => Builder(
        builder: (BuildContext buttonContext) => IconButton(
          tooltip: '更多',
          icon: const Icon(Icons.more_vert),
          onPressed: () => unawaited(_openMenu(buttonContext)),
        ),
      );

  /// Opens the conversation ⋮ menu and runs the chosen row.
  Future<void> _openMenu(BuildContext context) async {
    final String? choice = await showFastMenu(
      context,
      position: fastMenuAnchorOf(context),
      alignRight: true,
      // 36 under a mouse, 48 under a finger — the split `attachment_menu.dart`
      // already uses (48 is a *touch* floor, not a desktop one).
      rowHeight: context.deps.platform.isMobile ? kMinInteractiveDimension : 36,
      items: const <FastMenuItem>[
        FastMenuItem(
          value: 'archive',
          label: '归档会话',
          icon: Icons.archive_outlined,
        ),
        // 0.2.41 — 多选: the entry the phone asked for (its bubbles have no
        // right-click), and the same menu exists on the desktop's header.
        FastMenuItem(
          value: 'multiSelect',
          label: '多选',
          icon: Icons.checklist_rounded,
        ),
      ],
    );
    // Dismissed (barrier / Esc) ⇒ nothing happens at all.
    if (choice == null || !context.mounted) {
      return;
    }
    _onMenu(context, choice);
  }

  Future<void> _onMenu(BuildContext context, String item) async {
    if (item == 'multiSelect') {
      // The selection lives in the **per-conversation** controller (created in
      // [_ensureConversation] and keyed to the selected conversation), so entering
      // the mode is one call on it — no callback to thread through the thread
      // widget, and the state cannot outlive the conversation it belongs to
      // (0.2.41).
      _conversation?.startSelecting();
      return;
    }
    // item == 'archive' (Q8: hidden from the home list).
    final String? id = widget.controller.selectedConversationId;
    if (id != null) {
      context.deps.repo.archiveConversation(id);
      // Return the right pane to the placeholder; the row un-highlights.
      widget.controller.clearSelection();
    }
  }

  void _startMobileMultiSelect() {
    widget.controller.setRightTab(RightTab.timeline);
    _conversation?.startSelecting();
  }

  void _archiveMobileConversation(BuildContext context) {
    final String? id = widget.controller.selectedConversationId;
    if (id == null) {
      return;
    }
    context.deps.repo.archiveConversation(id);
    widget.controller.setRightTab(RightTab.timeline);
    widget.controller.clearSelection();
    widget.controller.closeDetail();
  }

  /// The peer for the conversation header — the merged card (with live
  /// `isOnline` / `lastPort`) when present, else the stored device row, else a
  /// minimal stand-in that cannot receive.
  PeerDevice _peerFor(BuildContext context, String conversationId) {
    final PeerDevice? found =
        _peerByFingerprint(widget.controller.selectedFingerprint);
    if (found != null) {
      return found;
    }
    for (final Conversation conversation
        in context.deps.repo.conversations(includeArchived: true)) {
      if (conversation.id != conversationId) {
        continue;
      }
      final String fingerprint = conversation.deviceFingerprint ?? '';
      return PeerDevice(
        fingerprint: fingerprint,
        alias: fingerprint.isEmpty ? '本机会话' : shortFingerprint(fingerprint),
        kind: DeviceKind.unknown,
        lastPort: 0, // unknown peer → sending is honestly disabled
        conversationId: conversationId,
      );
    }
    return const PeerDevice(
      fingerprint: '',
      alias: '本机会话',
      kind: DeviceKind.unknown,
      lastPort: 0,
      conversationId: null,
    );
  }

  PeerDevice? _peerByFingerprint(String? fingerprint) {
    if (fingerprint == null) {
      return null;
    }
    final List<PeerDevice> cards =
        widget.home.cards.valueOrNull ?? const <PeerDevice>[];
    for (final PeerDevice device in cards) {
      if (device.fingerprint == fingerprint) {
        return device;
      }
    }
    return context.deps.repo.device(fingerprint);
  }

  // ── recent-files module ──────────────────────────────────────────────────

  Widget _fileModule(BuildContext context) {
    final RecentFileItem? item = _selectedRecentFile();
    final Widget content;
    if (item == null) {
      content = const EmptyState(
        title: '选一个文件查看详情',
        message: '在左侧列表中点击任一文件',
        icon: Icons.insert_drive_file_outlined,
      );
    } else {
      final String? path = item.file.localPath;
      final PlatformPorts platform = context.deps.platform;
      content = FileDetail(
        fileName: item.file.fileName,
        size: item.file.size,
        mime: item.file.mime,
        path: path,
        direction: item.direction,
        at: item.messageCreatedAt,
        conversationLabel: _conversationLabel(item.deviceFingerprint),
        onOpenConversation: () =>
            _openOwningConversation(context, item.deviceFingerprint),
        // The open/reveal actions are gated by the *same* `sourceMissing` the
        // middle pane shows, so a gone file can never be opened here (F26).
        available: !item.sourceMissing,
        // Mobile offers 「打开 / 分享」, desktop keeps 「打开文件 / 打开所在位置」
        // — the same intent, a different landing per platform (M5 §E).
        isMobile: platform.isMobile,
        onOpen: path == null ? null : () => unawaited(platform.openFile(path)),
        onReveal: path == null
            ? null
            : () => unawaited(platform.revealInFolder(path)),
        onShare:
            path == null ? null : () => unawaited(_shareFile(context, path)),
      );
    }
    if (widget.showBack) {
      return content;
    }
    final ThemeData theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        SizedBox(
          height: kPaneHeaderHeight,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                '文件详情',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.titleMedium?.copyWith(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                  letterSpacing: -0.2,
                ),
              ),
            ),
          ),
        ),
        Divider(height: 1, thickness: 1, color: dividerColor(theme)),
        Expanded(child: content),
      ],
    );
  }

  /// Shares [path] through the OS share sheet; a failure is surfaced (a
  /// `ScaffoldMessenger` snack bar), never swallowed (M5 §E).
  Future<void> _shareFile(BuildContext context, String path) async {
    final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);
    try {
      await context.deps.platform.shareFile(path);
    } on Object catch (error) {
      showTransientNoticeOn(messenger, '分享失败：$error',
          bottomInset: kComposerNoticeInset);
    }
  }

  /// The row the middle pane selected — read from the **same**
  /// [RecentFilesController] the middle pane renders, matched by file id (and by
  /// message id when the shell carries one). No second data source, so the two
  /// panes agree on the file *and* on its `sourceMissing`.
  ///
  /// Matched against the **unfiltered** `all` list, never the tab/query-filtered
  /// [RecentFilesController.visible]: `selectedFileId` is an *identity*, and an
  /// identity must not depend on the current *view* — otherwise switching the
  /// middle pane's tab (or typing a non-matching query) would drop the file out
  /// of the filtered list and collapse the detail into an empty state.
  RecentFileItem? _selectedRecentFile() {
    final String? fileId = widget.controller.selectedFileId;
    if (fileId == null) {
      return null;
    }
    final String? messageId = widget.controller.selectedFileMessageId;
    for (final RecentFileItem item
        in widget.recentFiles.all.valueOrNull ?? const <RecentFileItem>[]) {
      if (item.file.id != fileId) {
        continue;
      }
      if (messageId != null && item.messageId != messageId) {
        continue;
      }
      return item;
    }
    return null;
  }

  String _conversationLabel(String? fingerprint) {
    if (fingerprint == null) {
      return '本机会话';
    }
    final PeerDevice? peer = _peerByFingerprint(fingerprint);
    final String alias = peer?.alias ?? '';
    return alias.isNotEmpty ? alias : shortFingerprint(fingerprint);
  }

  /// "所属会话" is tappable: switch to the conversations module and select that
  /// peer, so the middle highlight and the right pane move together.
  void _openOwningConversation(BuildContext context, String? fingerprint) {
    widget.controller.selectModule(ShellModule.conversations);
    final PeerDevice? peer = _peerByFingerprint(fingerprint);
    if (peer != null) {
      widget.controller.selectPeer(peer);
    }
  }
}

// The conversation header's overflow menu entries (PRD §1.4) are named by
// string — `archive` / `multiSelect` — because that is what `showFastMenu`'s
// `FastMenuItem`s carry. The enum existed only to type `PopupMenuButton<T>`.
