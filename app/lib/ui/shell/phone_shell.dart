/// The narrow-window (<760) shell: the Flix-style phone form (M5 spec §3.1).
///
/// It replaces the old "collapsed `NavRail` + one pane" narrow layout with:
///
/// * an `AppBar` carrying the current title — on the 会话 list that title **is**
///   the brand (mark + `kAppName`), on a 会话 detail it is the peer's name and
///   nothing else — and, on the 会话 module, a ⋮ with the rescan and the search
///   reveal (M5c §2/§3);
/// * a **bottom `NavigationBar` of exactly three destinations** — 设备 / 文件 /
///   设置 (PRD §3.1) — and **nothing above it**: the receive-mode row that used
///   to sit there was removed (docs/18, "照 Flix": Flix's bottom bar is a single
///   bar). The switch it carried still exists in 设置 (`AcceptToggle`), which is
///   where Flix keeps it too — so 接收模式 can never become impossible to turn
///   off;
/// * **0.2.42** — a **read-only** 「接收已关闭」 marker above the 设备 list, drawn
///   only while the receiver is off ([_receiveOffBanner]). It replaces nothing:
///   it is the phone's *first* sight of a state that used to be visible only in
///   the desktop rails, and it is deliberately not a switch (one write entry).
///   While receiving is on it costs zero pixels — not a hidden row, an absent one;
/// * the 文件 page's secondary `[最近文件 | 已归档]` segment (the Q8 ruling);
/// * a `PopScope` so the system back button **steps back one layer** (detail →
///   list) instead of leaving the app, and only on the phone (PRD §5).
///
/// The wide and compact layouts never mount this widget, so their `Row(NavRail
/// + panes)` path — and the **absence of any `PopScope`** there — is untouched
/// (hard constraints #1 / #5).
///
/// It reuses the **same** `ListPane` / `DetailPane` instances the host builds, so
/// the two-level list ⇄ detail choice stays exactly the shell's
/// (`ShellController.detailVisible`): there is no second source of truth, and
/// the module/selection semantics are byte-for-byte the wide shell's.
///
/// **Layering (design §9.6):** imports only `package:flutter/**`, this package's
/// `domain/**`, `controllers/**` and sibling `ui/**` — never `dart:io` /
/// `dart:ffi` / `lanlink_core` / `lanlink_store`.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_info.dart';
import '../../controllers/home_controller.dart';
import '../../controllers/recent_files_controller.dart';
import '../../controllers/settings_controller.dart';
import '../../domain/manual_targets.dart';
import '../../domain/models.dart';
import '../../domain/session_repository.dart';
import '../format.dart';
import '../scope.dart';
import '../theme.dart';
import '../widgets/fast_menu.dart';
import '../widgets/manual_peer_dialog.dart';
import '../widgets/notice_banner.dart';
import '../widgets/oink_widgets.dart';
import 'phone_tabs.dart';
import 'shell_controller.dart';
import 'shell_module.dart';

/// The phone shell: top bar + one pane + a three-tab bottom navigation.
class PhoneShell extends StatefulWidget {
  /// Creates the narrow shell.
  ///
  /// [listPane] / [detailPane] are the host-built panes (with `showHeader:
  /// false` and `showBack: true` respectively) — reused, never rebuilt here.
  const PhoneShell({
    super.key,
    required this.shell,
    required this.home,
    required this.recentFiles,
    required this.settings,
    required this.listPane,
    required this.detailPane,
  });

  /// The shared shell state (module + selection + narrow detail flag).
  final ShellController shell;

  /// The app-level home state (identity, discovery, rescan).
  final HomeController home;

  /// The app-level recent-files state. The 文件 tab's rows come from the reused
  /// [listPane]; the state is carried so the shell's contract matches the
  /// wide shell's, where the same controller feeds the middle pane.
  final RecentFilesController recentFiles;

  /// The app-level settings state (the receive toggle's single writer).
  final SettingsController settings;

  /// The middle pane, built by the host with `showHeader: false` — the module
  /// title lives in the top bar on a phone, so it must not be drawn twice.
  final Widget listPane;

  /// The right pane, built by the host with `showBack: true` — every narrow
  /// detail (conversation *and* file) gets the ← affordance.
  final Widget detailPane;

  /// Whether [module] has a two-level detail on a phone.
  static bool _hasDetail(ShellModule module) =>
      module == ShellModule.conversations || module == ShellModule.recentFiles;

  /// Whether [module] is one of the 文件 tab's two secondary segments.
  static bool _isFilesTab(ShellModule module) =>
      module == ShellModule.recentFiles || module == ShellModule.archived;

  @override
  State<PhoneShell> createState() => _PhoneShellState();
}

class _LiveTransferSummary {
  const _LiveTransferSummary({
    required this.peer,
    required this.progress,
    required this.activeFiles,
  });

  final PeerDevice peer;
  final double progress;
  final int activeFiles;
}

class _PhoneShellState extends State<PhoneShell>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pushController;
  final GlobalKey _listBodyKey = GlobalKey();
  final GlobalKey _detailPaneKey = GlobalKey();
  StreamSubscription<RepoEvent>? _repoSub;
  Timer? _livePoll;
  _LiveTransferSummary? _liveTransfer;
  bool _wasDetailVisible = false;

  ShellController get shell => widget.shell;
  HomeController get home => widget.home;
  RecentFilesController get recentFiles => widget.recentFiles;
  SettingsController get settings => widget.settings;
  Widget get listPane => widget.listPane;
  Widget get detailPane => widget.detailPane;

  bool get _showDetail =>
      shell.detailVisible && PhoneShell._hasDetail(shell.module);

  @override
  void initState() {
    super.initState();
    _wasDetailVisible = _showDetail;
    _pushController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 260),
      reverseDuration: const Duration(milliseconds: 220),
      value: _wasDetailVisible ? 1.0 : 0.0,
    );
    shell.addListener(_onShellChanged);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _repoSub ??= context.deps.repo.events.listen((RepoEvent _) {
      _refreshLiveTransfer();
    });
    _refreshLiveTransfer();
  }

  @override
  void didUpdateWidget(PhoneShell oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.shell, widget.shell)) {
      oldWidget.shell.removeListener(_onShellChanged);
      widget.shell.addListener(_onShellChanged);
      _onShellChanged();
    }
  }

  @override
  void dispose() {
    shell.removeListener(_onShellChanged);
    unawaited(_repoSub?.cancel());
    _livePoll?.cancel();
    _pushController.dispose();
    super.dispose();
  }

  void _onShellChanged() {
    final bool nowDetail = _showDetail;
    if (nowDetail == _wasDetailVisible) {
      return;
    }
    _wasDetailVisible = nowDetail;
    final bool reduceMotion =
        mounted && MediaQuery.disableAnimationsOf(context);
    if (reduceMotion) {
      _pushController.value = nowDetail ? 1.0 : 0.0;
    } else if (nowDetail) {
      unawaited(_pushController.forward());
    } else {
      unawaited(_pushController.reverse());
    }
  }

  void _refreshLiveTransfer() {
    if (!mounted) {
      return;
    }
    final _LiveTransferSummary? next = _scanLiveTransfer(context);
    if (next == null) {
      _livePoll?.cancel();
      _livePoll = null;
    } else {
      _livePoll ??= Timer.periodic(
        const Duration(seconds: 1),
        (Timer _) => _refreshLiveTransfer(),
      );
    }
    final bool changed = (next == null) != (_liveTransfer == null) ||
        (next != null &&
            _liveTransfer != null &&
            (next.peer.fingerprint != _liveTransfer!.peer.fingerprint ||
                (next.progress - _liveTransfer!.progress).abs() >= 0.01 ||
                next.activeFiles != _liveTransfer!.activeFiles));
    if (changed) {
      setState(() => _liveTransfer = next);
    }
  }

  _LiveTransferSummary? _scanLiveTransfer(BuildContext context) {
    final SessionRepository repo = context.deps.repo;
    final List<PeerDevice> cards =
        home.cards.valueOrNull ?? const <PeerDevice>[];
    for (final Conversation conv in repo.conversations()) {
      final List<ChatMessage> history;
      try {
        history = repo.history(conv.id);
      } catch (_) {
        continue;
      }
      int bytesDone = 0;
      int bytesTotal = 0;
      int activeFiles = 0;
      for (final ChatMessage msg in history) {
        if (msg.status != MessageStatus.transferring &&
            msg.status != MessageStatus.awaitingConfirm) {
          continue;
        }
        for (final FileAttachment file in repo.filesOf(msg.id)) {
          final TransferProgress? p = repo.transferOf(file.id);
          if (p != null && p.error == null) {
            bytesDone += p.bytesDone;
            bytesTotal += p.bytesTotal;
            activeFiles++;
          } else {
            bytesTotal += file.size > 0 ? file.size : 0;
            activeFiles++;
          }
        }
      }
      if (activeFiles == 0) {
        continue;
      }
      final String? fp = conv.deviceFingerprint;
      if (fp == null || fp.isEmpty) {
        continue;
      }
      PeerDevice? peer;
      for (final PeerDevice card in cards) {
        if (card.fingerprint == fp) {
          peer = card;
          break;
        }
      }
      peer ??= repo.device(fp);
      if (peer == null) {
        continue;
      }
      final double ratio =
          bytesTotal > 0 ? (bytesDone / bytesTotal).clamp(0.0, 1.0) : 0.0;
      return _LiveTransferSummary(
        peer: peer,
        progress: ratio,
        activeFiles: activeFiles,
      );
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      // ★ 0.2.42: `settings` joined this merge. The home's 「接收已关闭」 marker
      // ([_receiveOffBanner]) reads `settings.accepting`, which forwards to the
      // receiver; without listening here, turning 接收 back on would leave the
      // marker standing on the home list until some *other* change happened to
      // rebuild the shell (a tab switch, an arriving message) — a stale warning,
      // which is the same class of bug as no warning.
      listenable: Listenable.merge(<Listenable>[shell, home, settings]),
      builder: (BuildContext context, Widget? child) {
        final bool showDetail = _showDetail;
        return PopScope(
          // List page → let the system pop (exit the app); detail page → swallow
          // the pop and step back exactly one layer (PRD §5 / A2-1..A2-3).
          // `selectModule` never clears the flag, so every bottom-nav / segment
          // switch calls `closeDetail()` first (see [_onTabSelected]).
          canPop: !shell.detailVisible,
          onPopInvokedWithResult: (bool didPop, Object? result) {
            if (!didPop) {
              shell.closeDetail();
            }
          },
          child: Scaffold(
            appBar: _appBar(context),
            body: _bodyWithLivePill(context, showDetail),
            bottomNavigationBar: _bottomBar(context),
          ),
        );
      },
    );
  }

  Widget _bodyWithLivePill(BuildContext context, bool showDetail) {
    final Widget transitioned = _transitionedBody(context, showDetail);
    final _LiveTransferSummary? live = _liveTransfer;
    if (live == null) {
      return transitioned;
    }
    final bool alreadyOnPeer = showDetail &&
        shell.module == ShellModule.conversations &&
        shell.selectedFingerprint == live.peer.fingerprint;
    if (alreadyOnPeer) {
      return transitioned;
    }
    return Column(
      children: <Widget>[
        _liveTransferPill(context, live),
        Expanded(child: transitioned),
      ],
    );
  }

  /// Cross-tab solid opaque transfer pill (Phase 4, zero `BackdropFilter` for
  /// locked 60/120fps on Android). Tapping jumps directly to the peer's thread.
  Widget _liveTransferPill(BuildContext context, _LiveTransferSummary live) {
    final ThemeData theme = Theme.of(context);
    final Color primary = theme.colorScheme.primary;
    final Color onPrimary = theme.colorScheme.onPrimary;
    final int pct = (live.progress * 100).round();
    final String peerName = live.peer.alias.isNotEmpty
        ? live.peer.alias
        : shortFingerprint(live.peer.fingerprint);
    return ColoredBox(
      color: surfaceList(theme),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
        child: OinkPressScale(
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              key: const ValueKey<String>('phone-live-transfer-pill'),
              onTap: () {
                unawaited(HapticFeedback.selectionClick());
                shell.selectModule(ShellModule.conversations);
                shell.selectPeer(live.peer);
              },
              customBorder: oinkSquircleShape(14),
              child: Ink(
                decoration: ShapeDecoration(
                  color: primary,
                  shape: oinkSquircleShape(14),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                  child: Row(
                    children: <Widget>[
                      SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                          value: live.progress.clamp(0.06, 1.0),
                          strokeWidth: 2.2,
                          color: onPrimary,
                          backgroundColor: onPrimary.withValues(alpha: 0.25),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          '正在与 $peerName 传输',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelMedium?.copyWith(
                            color: onPrimary,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        '$pct%',
                        maxLines: 1,
                        style: theme.textTheme.labelMedium?.copyWith(
                          color: onPrimary,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(width: 2),
                      Icon(
                        Icons.chevron_right_rounded,
                        size: 18,
                        color: onPrimary,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Smooth directional push transition between list and detail with subtle
  /// bottom-layer parallax (`0% -> -18%`), unmounting the inactive layer at rest
  /// so widget trees and back-stack contracts stay crisp.
  Widget _transitionedBody(BuildContext context, bool showDetail) {
    return AnimatedBuilder(
      animation: _pushController,
      builder: (BuildContext context, Widget? _) {
        final double raw = _pushController.value;
        if (raw <= 0.0 && !showDetail) {
          return KeyedSubtree(key: _listBodyKey, child: _listBody());
        }
        if (raw >= 1.0 && showDetail) {
          return KeyedSubtree(key: _detailPaneKey, child: detailPane);
        }
        final double t = kSpringSoft.transform(raw.clamp(0.0, 1.0));
        final ThemeData theme = Theme.of(context);
        return Stack(
          fit: StackFit.expand,
          children: <Widget>[
            IgnorePointer(
              ignoring: showDetail,
              child: FractionalTranslation(
                translation: Offset(-0.18 * t, 0),
                child: KeyedSubtree(key: _listBodyKey, child: _listBody()),
              ),
            ),
            if (t > 0.01)
              IgnorePointer(
                child: ColoredBox(
                  color: Colors.black.withValues(alpha: 0.08 * t),
                ),
              ),
            FractionalTranslation(
              translation: Offset(1.0 - t, 0),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: paneSurface(theme),
                  boxShadow: <BoxShadow>[
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.12 * t),
                      blurRadius: 20,
                      offset: const Offset(-4, 0),
                    ),
                  ],
                ),
                child: KeyedSubtree(key: _detailPaneKey, child: detailPane),
              ),
            ),
          ],
        );
      },
    );
  }

  /// The top bar: the current title, the conversation rescan and the receive
  /// toggle (PRD §3.1.1 / §3.3).
  ///
  /// **0.2.66 (spec §2-C):** flat — `elevation: 0` **and**
  /// `scrolledUnderElevation: 0` (Material 3 otherwise tints the bar the moment
  /// the list scrolls under it, which is the "grey sheet appears from nowhere"
  /// effect), the app's own `surfaceList` fill, and a 1 px hairline as its
  /// `bottom`. The bar is no longer a raised Material plate: it is a band of the
  /// list, cut off by one rule.
  PreferredSizeWidget _appBar(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return AppBar(
      elevation: 0,
      scrolledUnderElevation: 0,
      backgroundColor: surfaceList(theme),
      surfaceTintColor: Colors.transparent,
      // The ← affordance is this bar's `leading`, shown only while a detail is
      // open (`detailVisible && _hasDetail`) — the same condition the body uses,
      // so the conversation and the file preview both get it.
      //
      // `automaticallyImplyLeading` stays false: a phone shell is the app's root,
      // so there is nothing for the framework to pop — and with it true, a null
      // `leading` would make the bar inject its own back button.
      automaticallyImplyLeading: false,
      leading: (shell.detailVisible && PhoneShell._hasDetail(shell.module))
          ? IconButton(
              tooltip: '返回列表',
              icon: const Icon(Icons.arrow_back),
              onPressed: shell.closeDetail,
            )
          : null,
      title: _barTitle(context),
      // One hairline instead of a shadow — the same rule the middle and right
      // pane headers close with on the desktop, so the phone is the same language.
      bottom: PreferredSize(
        preferredSize: const Size.fromHeight(1),
        child: Container(height: 1, color: dividerColor(theme)),
      ),
      actions: <Widget>[
        // 0.2.68 — the reference's brand row carries **two** trailing glyphs: the
        // sync arrows and the ⋮. The sync one is not decoration here: it is
        // `home.rescan()`, the same call the ⋮'s 「重新扫描」 row makes — a
        // one-tap version of it, which is the only use this icon could honestly
        // have (we have no scan-to-pair, docs/18 §3.4, so an icon that opened a
        // pairing sheet would be a picture of a feature we do not have).
        //
        // Hidden on the detail page for the same reason the ⋮ is: while a
        // conversation is open the bar belongs to *that* conversation, and
        // re-scanning the network is a list-page act.
        if (shell.module == ShellModule.conversations && !shell.detailVisible)
          IconButton(
            tooltip: '重新扫描',
            // `swap_vert_rounded`, the reference's two opposed arrows: hairline,
            // 20 dp — one step under the ⋮'s 24 so the pair reads 图标 + 菜单
            // rather than two equals.
            icon: const Icon(Icons.swap_vert_rounded, size: 20),
            onPressed: () => unawaited(home.rescan()),
          ),
        // The conversations LIST's actions live in an overflow ⋮ (M5c §2/§3):
        // the search reveal and the rescan. Hidden on the detail page, where the
        // conversation header has its own ⋮ (归档 / 多选) — one ⋮ per page. The
        // receive switch is NOT here any more — it moved to the always-visible
        // bottom bar.
        if (shell.module == ShellModule.conversations && !shell.detailVisible)
          // `showFastMenu` (not `PopupMenuButton`): the same menu the file
          // bubble's long press opens — one look, one 160/100 ms animation, on
          // both ends of the app (see `fast_menu.dart`).
          Builder(
            builder: (BuildContext buttonContext) => IconButton(
              tooltip: '更多',
              icon: const Icon(Icons.more_vert),
              onPressed: () => unawaited(_openPhoneMenu(buttonContext)),
            ),
          ),
        // While a conversation is open the bar carries **that conversation's** ⋮
        // — 归档会话 / 多选 — moved up from the header row that used to sit below
        // this bar (docs/18 §2.4). The list page's ⋮ above is hidden while a
        // detail is open, so there is still exactly one ⋮ per page.
        //
        // **0.2.72 — the 媒体与文件 icon is gone from this bar.** It pushed
        // `DeviceProfilePage` as a route, duplicating what the detail pane's own
        // 时间线 / 媒体与文件 segment now shows in place (`detail_pane.dart`,
        // 「panes/device_profile.dart」). One conversation, one way in: the chips
        // right under this bar.
        if (shell.module == ShellModule.conversations && shell.detailVisible)
          Builder(
            builder: (BuildContext buttonContext) => IconButton(
              tooltip: '更多',
              icon: const Icon(Icons.more_vert),
              onPressed: () =>
                  unawaited(_openConversationActionMenu(buttonContext)),
            ),
          ),
      ],
    );
  }

  /// Opens the conversation page's top-bar ⋮ and runs the chosen row.
  ///
  /// The two rows are the ones left after 0.2.72 removed 查看指纹 — the wording and
  /// the order come straight from the `PopupMenuButton` this replaced, so the
  /// phone's ⋮ and the file bubble's long press still open the identical menu.
  ///
  /// Row height follows the platform (`attachment_menu.dart`'s rule): 48 under a
  /// finger, 36 under a mouse — a narrow *desktop* window is still a mouse.
  Future<void> _openConversationActionMenu(BuildContext context) async {
    final String? choice = await showFastMenu(
      context,
      position: fastMenuAnchorOf(context),
      alignRight: true,
      rowHeight: context.deps.platform.isMobile ? kMinInteractiveDimension : 36,
      items: const <FastMenuItem>[
        FastMenuItem(
          value: 'archive',
          label: '归档会话',
          icon: Icons.archive_outlined,
        ),
        // 0.2.41 — 多选: the phone's way in (its bubbles have no
        // right-click, and bumping a long press would fight text selection).
        FastMenuItem(
          value: 'multiSelect',
          label: '多选',
          icon: Icons.checklist_rounded,
        ),
      ],
    );
    if (choice == null || !context.mounted) {
      return;
    }
    _onConversationAction(context, choice);
  }

  /// Runs a conversation-page overflow action.
  ///
  /// **0.2.72 — 查看指纹 is gone** (the desktop menu's twin, `detail_pane.dart`):
  /// it showed a hex string next to a certificate pinning check that happens in
  /// the core, automatically, and that nothing in the UI ever compared against.
  ///
  /// The rest are the same two actions the removed header offered. They are
  /// written out **twice on purpose** — here and in `detail_pane.dart` (which now
  /// serves only the wide / compact header): the alternative is editing the
  /// desktop path, and "电脑版一个像素都不能变" forbids that. If a third caller
  /// ever appears, extract a shared widget instead of copying a third time.
  ///
  /// **They are no longer identical in one respect (0.2.10):** archiving here
  /// also closes the detail, because on a phone "detail visible with nothing
  /// selected" is a dead end (see the note in the archive branch). The desktop
  /// copy keeps the old behaviour on purpose — there `detailVisible` is ignored
  /// and the right pane is supposed to fall back to its placeholder.
  void _onConversationAction(BuildContext context, String item) {
    if (item == 'multiSelect') {
      // The state is per conversation; the shell only holds the handle (see
      // `ShellController.conversationController`).
      shell.conversationController?.startSelecting();
      return;
    }
    // item == 'archive' (Q8: hidden from the home list).
    final String? id = shell.selectedConversationId;
    if (id != null) {
      context.deps.repo.archiveConversation(id);
      // Back to the LIST, not to the detail's placeholder (0.2.10).
      //
      // `clearSelection()` nulls the fingerprint and the conversation id but
      // leaves `detailVisible` alone (see `ShellController.clearSelection`), so
      // the phone stayed on the detail branch with nothing selected: the body
      // showed `DetailPane`'s **desktop** placeholder ("左侧选一台设备开始" —
      // "left" is wrong on a phone) and the bar fell back to the module label
      // 「设备」. Closing the detail first is what makes "archive" mean "this
      // conversation is gone from this list": the user lands on the list and the
      // bar goes back to the brand.
      shell.clearSelection();
      shell.closeDetail();
    }
  }

  /// Opens the conversations LIST's top-bar ⋮ — 筛选设备 / 重新扫描 /
  /// 手动填写 IP 连接 (M5c §2/§3).
  ///
  /// Same three rows as the `PopupMenuButton` it replaces: same wording, same
  /// order, same enablement. Only the menu itself moved.
  Future<void> _openPhoneMenu(BuildContext context) async {
    // 0.2.56 — the third door to 手动填写 IP 连接. Without it the feature
    // is reachable only from the *empty* list, which stops existing the
    // first time a conversation is created: "再添一台设备，自动发现没扫到"
    // then has no entry at all.
    //
    // 0.2.57 — and it goes **disabled** at the cap, the same way the
    // 添加设备地址 row does: both would otherwise open a dialog whose
    // only ending is 「最多保存 8 个」.
    final bool roomForPeer =
        (settings.settings.valueOrNull?.manualPeers.length ?? 0) <
            kMaxManualPeers;
    final String? choice = await showFastMenu(
      context,
      position: fastMenuAnchorOf(context),
      alignRight: true,
      rowHeight: context.deps.platform.isMobile ? kMinInteractiveDimension : 36,
      items: <FastMenuItem>[
        // 「筛选设备」, not 「搜索设备」 (0.2.56): this only reveals a field
        // that filters the rows already in the list. It never looks for a
        // device — that is what 重新扫描 does, one row below. Two adjacent
        // items both saying "search" made the wrong one the obvious guess.
        const FastMenuItem(
          value: 'search',
          label: '筛选设备',
          icon: Icons.search_rounded,
        ),
        const FastMenuItem(
          value: 'rescan',
          label: '重新扫描',
          icon: Icons.refresh_rounded,
        ),
        FastMenuItem(
          value: 'manualPeer',
          label: kManualPeerActionLabel,
          icon: Icons.add_link_rounded,
          enabled: roomForPeer,
        ),
      ],
    );
    if (choice == null || !context.mounted) {
      return;
    }
    _onMenu(context, choice);
  }

  /// The top-bar ⋮ actions (M5c §2/§3).
  void _onMenu(BuildContext context, String item) {
    switch (item) {
      case 'search':
        shell.toggleConversationSearch();
      case 'rescan':
        home.rescan();
      case 'manualPeer':
        // The same path the empty list and the desktop ⋮ use — including the
        // settings reload that keeps 设置's count honest.
        //
        // The dialog also gets this device's own address (0.2.58): that is what
        // the user reads out to the other machine.
        unawaited(
          openManualPeerDialog(
            context,
            add: home.addManualPeer,
            reload: settings.load,
            localAddress: home.discoveryStatus.selfAddress,
            localPort: home.discoveryStatus.selfPort,
          ),
        );
    }
  }

  /// The top-bar title **widget** — three cases, deliberately not one `Row`.
  ///
  /// * **会话列表** → the brand: the mark + [kAppName]. It replaces the brand row
  ///   that used to sit *under* this bar (docs/18 §3.4): the reference puts the
  ///   name where our title goes, and having it twice (a bar title saying 设备
  ///   above a brand row saying lanlink) read as a bug.
  /// * **会话详情** → the peer's name as **plain text, no mark**. A brand mark
  ///   above a person's name reads as "this person sits under my brand"; the
  ///   product and the peer are different kinds of thing. There is a test for
  ///   this (`test/widget/home_brand_test.dart`), so the distinction does not
  ///   quietly collapse into "one Row for every branch".
  /// * **设置 / 文件** → exactly what they were: 设置 keeps the empty `Text('')`
  ///   (the page carries its own large 「软件设置」 title), 文件 keeps the tab
  ///   label.
  ///
  /// The brand mark comes from `assets/brand/mark.png` — the user's own artwork
  /// (source: `stick/极简三角方案2_多端流转环/icon.svg`), rasterised without the
  /// plate/shadow so it can sit on the bar. It is **not** a drawn placeholder:
  /// the earlier brand row faked the logo with a coloured square because no
  /// asset existed; that stand-in is gone with the row.
  Widget _barTitle(BuildContext context) {
    if (shell.module == ShellModule.conversations) {
      return shell.detailVisible
          ? Text(_title(), maxLines: 1, overflow: TextOverflow.ellipsis)
          : _brandTitle(context);
    }
    return Text(_title(), maxLines: 1, overflow: TextOverflow.ellipsis);
  }

  /// The conversation list's bar title: mark + product name, `mainAxisSize.min`
  /// so the `AppBar` centres nothing and the title keeps its leading edge.
  Widget _brandTitle(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        // 24dp, the same edge length the removed brand row used, so the bar's
        // height and the mark's optical weight do not change with the move.
        Image.asset(
          kBrandMarkAsset,
          width: 24,
          height: 24,
          // The mark is decorative here: the wordmark right beside it already
          // says "lanlink", and the bar's title node is a *header*, not a
          // picture. Without this, `Image` wraps itself in
          // `Semantics(image: true, label: '')` (SDK image.dart:1425), which
          // **merges into the AppBar title node** and gives it the `isImage`
          // flag — a screen reader then announces "lanlink, image, header".
          // `semanticLabel` would be worse: a second node, read twice.
          excludeFromSemantics: true,
          // The source is 96px for a 24dp slot (4x on the densest screens):
          // `medium` keeps the thin gradient edges from shimmering when it is
          // downscaled, where the default `low` resampling softens them.
          filterQuality: FilterQuality.medium,
        ),
        const SizedBox(width: 8),
        // `Flexible` so a very long product name ellipsises instead of
        // overflowing the bar — the row is `min` sized, so this is a guard, not
        // a layout decision (`kAppName` is short today).
        Flexible(
          child: Text(
            // The product name comes from the single constant (guarded against
            // pubspec by its own test) — never a second hand-written string.
            kAppName,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.titleLarge
                ?.copyWith(fontWeight: FontWeight.w600),
          ),
        ),
      ],
    );
  }

  /// The top-bar title **text**: the peer alias while a conversation detail is
  /// open (fingerprint fallback), else the current tab label (PRD §3.1.1 / W3).
  ///
  /// The conversation **list** never reaches the empty branch below — its bar
  /// carries the brand widget instead ([_barTitle]). The branch is kept for
  /// 设置, whose body already announces itself with 「软件设置」.
  String _title() {
    if (shell.module == ShellModule.conversations && shell.detailVisible) {
      final String? fingerprint = shell.selectedFingerprint;
      if (fingerprint != null && fingerprint.isNotEmpty) {
        final String? alias = _aliasFor(fingerprint);
        return (alias != null && alias.isNotEmpty)
            ? alias
            : shortFingerprint(fingerprint);
      }
    }
    // Pages that carry their **own** large title/wordmark keep the bar textless:
    // stacking the same name twice reads as a bug ("最上面有一个设置，下面又是软件
    // 设置" — the user hit exactly that).
    //
    // Today that is exactly one page: the settings body (「软件设置」, §3.5). The
    // conversation list used to be the other one — it now draws the brand in the
    // bar instead of nothing, so it is resolved by [_barTitle] before reaching
    // here. The About page's wordmark is a different word from its bar title, so
    // it is not this defect.
    if (shell.module == ShellModule.settings) {
      return '';
    }
    return phoneTabOf(shell.module).label;
  }

  /// The alias of the device [fingerprint] from the merged cards, or `null`.
  ///
  /// Read from [HomeController.cards] — the same merged source the list rows and
  /// the detail header use, so the title can never name a device differently.
  String? _aliasFor(String fingerprint) {
    final List<PeerDevice> cards =
        home.cards.valueOrNull ?? const <PeerDevice>[];
    for (final PeerDevice device in cards) {
      if (device.fingerprint == fingerprint && device.alias.isNotEmpty) {
        return device.alias;
      }
    }
    return null;
  }

  /// The body for the list (no detail) case: the plain list, or — on the 文件
  /// tab — the `[最近文件 | 已归档]` segment over it (Q8), with the read-only
  /// 「接收已关闭」 marker above the 设备 tab's list when it applies.
  ///
  /// The marker is inserted **only when it exists**. With receiving on this
  /// method returns the very same widget it returned before 0.2.42 — no
  /// `Column`, no zero-height `SizedBox`, no reserved space — so an enabled
  /// receiver pays nothing at all, which is what the geometry test asserts
  /// (`ListPane`'s top edge sits exactly at the app bar's bottom edge).
  Widget _listBody() {
    final Widget body = PhoneShell._isFilesTab(shell.module)
        ? Column(
            children: <Widget>[
              _filesSegment(),
              const Divider(height: 1, thickness: 1),
              Expanded(child: listPane),
            ],
          )
        : listPane;
    final Widget? banner = _receiveOffBanner();
    if (banner == null) {
      return body;
    }
    return Column(
      children: <Widget>[banner, Expanded(child: body)],
    );
  }

  /// 「接收已关闭」 — a **read-only** marker above the home list, or `null` when
  /// there is nothing to say (0.2.42).
  ///
  /// **The defect this closes.** The receiver state was visible in exactly one
  /// place: the desktop rail's toggle (`nav_rail.dart::_receiveMode`). `PhoneShell`
  /// never mounts that rail, so on a phone a user whose 接收 was off had **no way
  /// to see it** — files simply never arrived, and the natural conclusions are
  /// "the network is bad" and "the other side's app is broken", neither of which
  /// the user can act on. This banner says the one thing that is actually true.
  ///
  /// **It is not a switch, and it must not become one.** The single write entry
  /// stays `SettingsController.setAccepting` (desktop rail + 设置's `AcceptToggle`).
  /// A control here would give one boolean two places it can be flipped from — and
  /// then a third thing to keep in sync with the persisted default.
  ///
  /// **Same source as the desktop.** `SettingsController.accepting` forwards to
  /// the running receiver (`TransferService.accepting`), which is the one place
  /// the state lives; the rail reads that exact getter, so the two surfaces cannot
  /// disagree. Nothing is re-derived here.
  ///
  /// Only on the 设备 (home) tab: that is where a user lands and where the
  /// absence of incoming files is felt. 设置 already shows the switch itself, and
  /// the 文件 tab's `[最近文件 | 已归档]` strip is left byte-for-byte as it was.
  Widget? _receiveOffBanner() {
    if (settings.accepting || shell.module != ShellModule.conversations) {
      return null;
    }
    // `NoticeBanner` with no `onDismiss`: a strip of information with no button,
    // which is precisely "read-only" — and the same shape the rest of the app
    // uses for a sentence about state (error/notice banners).
    return const NoticeBanner(
      message: kReceiveOffNote,
      icon: Icons.wifi_tethering_off,
    );
  }

  /// The 文件 tab's secondary segment: 最近文件 ⇄ 已归档 (Q8). Both highlight
  /// the same bottom-nav「文件」slot, so 已归档 never becomes a fourth tab.
  Widget _filesSegment() {
    final ShellModule active = shell.module == ShellModule.archived
        ? ShellModule.archived
        : ShellModule.recentFiles;
    return ColoredBox(
      color: surfaceList(Theme.of(context)),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 6),
        child: Align(
          alignment: Alignment.centerLeft,
          child: OinkSegmented<ShellModule>(
            value: active,
            options: const <(ShellModule, String)>[
              (ShellModule.recentFiles, '最近文件'),
              (ShellModule.archived, '已归档'),
            ],
            onChanged: _selectFilesSegment,
          ),
        ),
      ),
    );
  }

  /// Switches the 文件 tab's segment. Resets the detail flag first, so leaving a
  /// file detail for the other segment returns to the list (not a stale detail).
  void _selectFilesSegment(ShellModule target) {
    shell.closeDetail();
    shell.selectModule(target);
  }

  /// The three-tab bottom bar — one bar, no row above it (docs/18, "照 Flix").
  ///
  /// **0.2.66 (spec §2-C) — the Material `NavigationBar` is gone.** Its default
  /// M3 pill is the **secondary container** (`#E8DEF8`, a lilac) with a rounded
  /// capsule behind the selected icon: at 700 px that single strip read as
  /// stock Android and defeated every other Oink surface. It is replaced by the
  /// app's own bar:
  ///
  /// * height `60`, fill `cardSurface(theme)`, closed at the top by a 1 px
  ///   `dividerColor(theme)` hairline (no elevation, no shadow);
  /// * the selected destination is a `primary@11 %` squircle capsule with the
  ///   `primary` foreground — the same 11 % the cards and avatars already use;
  /// * every destination keeps an `OinkPressScale` dip and its label in the
  ///   semantics tree (`Semantics.selected` + `label`), so an icon-only bar is
  ///   still readable by a screen reader.
  ///
  /// Narrow-screen only: this widget is mounted solely for `ShellLayout.narrow`
  /// (`shell_page.dart`), so the wide / compact shells are untouched.
  Widget _bottomBar(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final PhoneTab current = phoneTabOf(shell.module);
    return Container(
      // A stable name for the bar: the destinations are icon-only, so there is
      // no text in the render tree to identify the slot with, and "the third
      // `Container` under the body" is not a thing a reader (or a test) should
      // have to count. The same reason `bubble-copy-text` carries its key.
      key: const ValueKey<String>('oink-bottom-bar'),
      decoration: BoxDecoration(
        color: cardSurface(theme),
        border: Border(top: BorderSide(color: dividerColor(theme), width: 1)),
      ),
      child: SafeArea(
        top: false,
        child: SizedBox(
          height: 60,
          child: Row(
            children: <Widget>[
              for (final PhoneTab tab in PhoneTab.values)
                Expanded(child: _tabItem(context, tab, tab == current)),
            ],
          ),
        ),
      ),
    );
  }

  /// One bottom-bar destination.
  ///
  /// The capsule is a *paint*, so it sits inside the row's full 60 dp height: the
  /// tap target is the whole slot (60 × 1/3 of the width, comfortably over the
  /// 48 dp floor) while the pill itself stays 56 × 36.
  Widget _tabItem(BuildContext context, PhoneTab tab, bool selected) {
    final ThemeData theme = Theme.of(context);
    final Color foreground =
        selected ? theme.colorScheme.primary : theme.colorScheme.onSurfaceVariant;
    return OinkPressScale(
      child: Semantics(
        selected: selected,
        button: true,
        label: tab.label,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => _onTabSelected(tab.index),
          child: Center(
            child: AnimatedContainer(
              duration: kMotionBase,
              curve: kCurveOutExpo,
              width: 56,
              height: 36,
              decoration: ShapeDecoration(
                color: selected
                    ? theme.colorScheme.primary.withValues(alpha: 0.11)
                    : Colors.transparent,
                shape: oinkSquircleShape(12),
              ),
              // `size: 19` — the spec's single icon weight, shared with the rail.
              child: Icon(tab.icon, size: 19, color: foreground),
            ),
          ),
        ),
      ),
    );
  }

  /// A bottom-nav tap. **Resets the detail flag first**: `selectModule` never
  /// clears `_detailVisible`, so without the reset, tapping 设备 while a
  /// conversation detail is open would leave the user on the old detail instead
  /// of that module's list (M5 §3.2.3). The selection itself is kept (E16).
  void _onTabSelected(int index) {
    unawaited(HapticFeedback.selectionClick());
    final PhoneTab tab = PhoneTab.values[index];
    shell.closeDetail();
    shell.selectModule(tab.module);
  }
}

/// The phone home's 「接收已关闭」 sentence (0.2.42).
///
/// It has to answer **"why do I get nothing?"** in one glance, so it states the
/// consequence in the user's own terms — 别人现在发不进来 — rather than repeating
/// the rail's bare `接收已关闭` label (which the phone never shows, and which on its
/// own reads like a setting, not like a reason). It also says where the switch
/// is, because a read-only marker that names no way out is a dead end.
///
/// Declared here rather than beside `kReceiveModeNote` in `ui/format.dart` on
/// purpose: the rail's label and its long caption are separate copies already, and
/// the desktop is frozen pixel-for-pixel (hard constraint #1) — a shared constant
/// would invite one surface's rewording to drag the other's around.
const String kReceiveOffNote =
    '接收已关闭：别人现在发不进来，对方发文件会被直接拒绝。可在「设置」里开启。';

// The two top-bar ⋮ menus (M5c §2/§3 and docs/18 §2.4) name their rows by
// string — `search` / `rescan` / `manualPeer` and `viewFingerprint` / `archive` /
// `multiSelect` — because that is what `showFastMenu`'s `FastMenuItem`s carry.
// The enums they used to be existed only to type `PopupMenuButton<T>`.
