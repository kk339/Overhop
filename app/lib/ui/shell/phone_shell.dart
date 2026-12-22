/// The narrow-window (<760) phone shell.
///
/// It replaces the narrow desktop rail layout with:
///
/// * an `AppBar` carrying the current title — on the 会话 list that title **is**
///   the brand (mark + `kAppName`), on a 会话 detail it is the peer's name and
///   nothing else — and, on the 会话 list, crisp `[扫一扫] [+]` actions where
///   `+` opens the action menu (筛选设备 / 重新扫描 / 手动填写 IP 连接);
/// * a **bottom `NavigationBar` of exactly three destinations** — 设备 / 文件 /
///   设置 — and **nothing above it**; the receive toggle lives in 设置
///   (`AcceptToggle`), so 接收模式 always has a single write entry;
/// * a **read-only** 「接收已关闭」 marker above the 设备 list, drawn
///   only while the receiver is off ([_receiveOffBanner]); while receiving is on
///   it costs zero pixels;
/// * a clean 文件 tab top bar: 「最近文件」 with an archive icon button on the
///   right to enter 「已归档」 (which carries a `←` back button back to
///   「最近文件」) — no second-row segmented bar;
/// * a `PopScope` so the system back button **steps back one layer** (detail →
///   list, or 已归档 → 最近文件) instead of leaving the app, and only on the
///   phone.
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
import '../../domain/qr_connect.dart';
import '../../domain/qr_scanner.dart';
import '../../domain/selectors.dart';
import '../../domain/session_repository.dart';
import '../../domain/transfer_service.dart';
import '../format.dart';
import '../notices.dart';
import '../scope.dart';
import '../theme.dart';
import '../widgets/fast_menu.dart';
import '../widgets/manual_peer_dialog.dart';
import '../widgets/notice_banner.dart';
import '../widgets/overhop_widgets.dart';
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

  @override
  State<PhoneShell> createState() => _PhoneShellState();
}

class _LiveTransferSummary {
  const _LiveTransferSummary({
    required this.peer,
    required this.progress,
    required this.activeFiles,
    this.inbound = false,
    this.inboundStage,
    this.indeterminate = false,
  });

  final PeerDevice peer;
  final double progress;
  final int activeFiles;
  final bool inbound;
  final InboundTransferStage? inboundStage;
  final bool indeterminate;
}

class _PhoneShellState extends State<PhoneShell>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pushController;
  final GlobalKey _listBodyKey = GlobalKey();
  final GlobalKey _detailPaneKey = GlobalKey();
  StreamSubscription<RepoEvent>? _repoSub;
  StreamSubscription<List<InboundTransfer>>? _inboundSub;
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
    _inboundSub ??=
        context.deps.transfer.inboundTransfers.listen((List<InboundTransfer> _) {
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
    unawaited(_inboundSub?.cancel());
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
                next.activeFiles != _liveTransfer!.activeFiles ||
                next.inbound != _liveTransfer!.inbound ||
                next.inboundStage != _liveTransfer!.inboundStage ||
                next.indeterminate != _liveTransfer!.indeterminate));
    if (changed) {
      setState(() => _liveTransfer = next);
    }
  }

  _LiveTransferSummary? _scanLiveTransfer(BuildContext context) {
    final SessionRepository repo = context.deps.repo;
    final List<PeerDevice> cards =
        home.cards.valueOrNull ?? const <PeerDevice>[];

    final List<InboundTransfer> inboundList = context.deps.transfer.activeInbound;
    if (inboundList.isNotEmpty) {
      final InboundTransfer inbound = inboundList.first;
      final String normFp = normalizeDeviceFingerprint(inbound.senderFingerprint);
      PeerDevice? peer;
      for (final PeerDevice card in cards) {
        if (normalizeDeviceFingerprint(card.fingerprint) == normFp) {
          peer = card;
          break;
        }
      }
      peer ??= repo.device(inbound.senderFingerprint);
      peer ??= PeerDevice(
        fingerprint: inbound.senderFingerprint,
        alias: inbound.senderAlias.isNotEmpty
            ? inbound.senderAlias
            : shortFingerprint(inbound.senderFingerprint),
        kind: DeviceKind.unknown,
        isOnline: true,
      );
      final double? frac = inbound.fraction;
      return _LiveTransferSummary(
        peer: peer,
        progress: frac ?? 0.0,
        activeFiles: inbound.totalFiles > 0 ? inbound.totalFiles : 1,
        inbound: true,
        inboundStage: inbound.stage,
        indeterminate: frac == null,
      );
    }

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
        final bool isArchivedRoot =
            shell.module == ShellModule.archived && !shell.detailVisible;
        return PopScope(
          // List page → let the system pop (exit the app); detail page or
          // archived sub-page → swallow the pop and step back one layer
          // (Device Detail → Timeline → List; Archived → Recent Files).
          canPop: !shell.detailVisible && !isArchivedRoot,
          onPopInvokedWithResult: (bool didPop, Object? result) {
            if (!didPop) {
              if (isArchivedRoot) {
                _selectFilesSegment(ShellModule.recentFiles);
              } else if (shell.module == ShellModule.conversations &&
                  shell.detailVisible &&
                  shell.rightTab == RightTab.media) {
                shell.setRightTab(RightTab.timeline);
              } else {
                shell.closeDetail();
              }
            }
          },
          child: Scaffold(
            appBar: _appBar(context),
            body: _bodyWithLivePill(context, showDetail),
            bottomNavigationBar: showDetail ? null : _bottomBar(context),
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
        normalizeDeviceFingerprint(shell.selectedFingerprint ?? '') ==
            normalizeDeviceFingerprint(live.peer.fingerprint);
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
    final String pillLabel;
    if (!live.inbound) {
      pillLabel = '正在与 $peerName 传输';
    } else if (live.inboundStage == InboundTransferStage.saving) {
      pillLabel = '正在保存来自 $peerName 的文件';
    } else if (live.inboundStage == InboundTransferStage.verifying) {
      pillLabel = '正在校验来自 $peerName 的文件';
    } else if (live.indeterminate) {
      pillLabel = '正在接收来自 $peerName';
    } else {
      pillLabel = '正在接收来自 $peerName · $pct%';
    }
    return ColoredBox(
      color: surfaceList(theme),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
        child: OverhopPressScale(
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              key: const ValueKey<String>('phone-live-transfer-pill'),
              onTap: () {
                unawaited(HapticFeedback.selectionClick());
                shell.selectModule(ShellModule.conversations);
                shell.setRightTab(RightTab.timeline);
                shell.selectPeer(live.peer);
              },
              customBorder: overhopSquircleShape(14),
              child: Ink(
                decoration: ShapeDecoration(
                  color: primary,
                  shape: overhopSquircleShape(14),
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
                          value: live.indeterminate
                              ? 0.35
                              : live.progress.clamp(0.06, 1.0),
                          strokeWidth: 2.2,
                          color: onPrimary,
                          backgroundColor: onPrimary.withValues(alpha: 0.25),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          pillLabel,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelMedium?.copyWith(
                            color: onPrimary,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      if (!live.inbound) ...<Widget>[
                        const SizedBox(width: 8),
                        Text(
                          '$pct%',
                          maxLines: 1,
                          style: theme.textTheme.labelMedium?.copyWith(
                            color: onPrimary,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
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
    final bool isConversationDetail =
        shell.module == ShellModule.conversations && shell.detailVisible;
    final bool isDeviceDetail =
        isConversationDetail && shell.rightTab == RightTab.media;
    final bool isArchivedRoot =
        shell.module == ShellModule.archived && !shell.detailVisible;
    return AppBar(
      elevation: 0,
      scrolledUnderElevation: 0,
      backgroundColor: surfaceList(theme),
      surfaceTintColor: Colors.transparent,
      automaticallyImplyLeading: false,
      leading: isDeviceDetail
          ? IconButton(
              tooltip: '返回会话',
              icon: const Icon(Icons.arrow_back),
              onPressed: () => shell.setRightTab(RightTab.timeline),
            )
          : isArchivedRoot
              ? IconButton(
                  key: const ValueKey<String>('phone-archived-back-button'),
                  tooltip: '返回最近文件',
                  icon: const Icon(Icons.arrow_back),
                  onPressed: () =>
                      _selectFilesSegment(ShellModule.recentFiles),
                )
              : (shell.detailVisible && PhoneShell._hasDetail(shell.module))
                  ? IconButton(
                      tooltip: '返回列表',
                      icon: const Icon(Icons.arrow_back),
                      onPressed: shell.closeDetail,
                    )
                  : null,
      title: _barTitle(context),
      bottom: PreferredSize(
        preferredSize: const Size.fromHeight(1),
        child: Container(height: 1, color: dividerColor(theme)),
      ),
      actions: <Widget>[
        if (shell.module == ShellModule.conversations &&
            !shell.detailVisible) ...<Widget>[
          if (context.deps.qrScanner.isSupported)
            IconButton(
              key: const ValueKey<String>('phone-scan-qr-button'),
              tooltip: '扫码连接',
              icon: const Icon(Icons.qr_code_scanner_rounded, size: 20),
              onPressed: () => unawaited(_scanQrAndConnect(context)),
            ),
          Builder(
            builder: (BuildContext buttonContext) => IconButton(
              key: const ValueKey<String>('phone-home-menu-button'),
              tooltip: '更多操作',
              icon: const Icon(Icons.add_rounded),
              onPressed: () => unawaited(_openPhoneMenu(buttonContext)),
            ),
          ),
          const SizedBox(width: 4),
        ],
        if (shell.module == ShellModule.recentFiles &&
            !shell.detailVisible) ...<Widget>[
          IconButton(
            key: const ValueKey<String>('phone-open-archived-button'),
            tooltip: '已归档',
            icon: const Icon(Icons.inventory_2_outlined, size: 22),
            onPressed: () => _selectFilesSegment(ShellModule.archived),
          ),
          const SizedBox(width: 4),
        ],
        if (isConversationDetail && !isDeviceDetail)
          IconButton(
            key: const ValueKey<String>('phone-conversation-detail-button'),
            tooltip: '会话详情与记录',
            icon: const Icon(Icons.menu_rounded),
            onPressed: () => shell.setRightTab(RightTab.media),
          ),
      ],
    );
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
            localFingerprint: home.discoveryStatus.selfFingerprint,
            localAlias: home.discoveryStatus.selfAlias,
          ),
        );
    }
  }

  /// One-tap QR scan-to-connect flow for Android phones.
  Future<void> _scanQrAndConnect(BuildContext context) async {
    final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);
    final QrScannerPort scanner = context.deps.qrScanner;
    final QrScanResult result = await scanner.scan();
    switch (result.status) {
      case QrScanStatus.canceled:
      case QrScanStatus.unsupported:
        return;
      case QrScanStatus.denied:
        showTransientNoticeOn(messenger, '需要相机权限才能扫码，请在系统设置中开启');
        return;
      case QrScanStatus.failed:
        final String? msg = result.message?.trim();
        showTransientNoticeOn(
          messenger,
          (msg != null && msg.isNotEmpty) ? msg : '扫码失败，请重试',
        );
        return;
      case QrScanStatus.ok:
        final QrConnectPayload? payload =
            QrConnectPayload.tryParse(result.text ?? '');
        if (payload == null) {
          showTransientNoticeOn(messenger, '这不是 Overhop 的连接二维码');
          return;
        }
        final String? error = await home.addManualPeer(payload.manualTarget);
        if (error != null) {
          showTransientNoticeOn(messenger, error);
          return;
        }
        unawaited(settings.load());
        final PeerDevice? peer = _findScannedPeer(payload);
        if (peer != null) {
          if (mounted) {
            shell.selectModule(ShellModule.conversations);
            shell.setRightTab(RightTab.timeline);
            shell.selectPeer(peer);
          }
          showTransientNoticeOn(
            messenger,
            '已连接 ${peer.alias}',
            bottomInset: kComposerNoticeInset,
          );
        } else {
          showTransientNoticeOn(
            messenger,
            '已连接 ${payload.alias ?? payload.host}',
          );
        }
    }
  }

  PeerDevice? _findScannedPeer(QrConnectPayload payload) {
    final List<PeerDevice> cards =
        home.cards.valueOrNull ?? const <PeerDevice>[];
    final String normFp = payload.fingerprint == null
        ? ''
        : normalizeDeviceFingerprint(payload.fingerprint!);
    if (normFp.isNotEmpty) {
      for (final PeerDevice card in cards) {
        final String cardFp = normalizeDeviceFingerprint(card.fingerprint);
        if (cardFp == normFp ||
            cardFp.startsWith(normFp) ||
            normFp.startsWith(cardFp)) {
          return card;
        }
      }
    }
    for (final PeerDevice card in cards) {
      if (card.lastIp == payload.host && card.lastPort == payload.port) {
        return card;
      }
    }
    for (final PeerDevice card in cards) {
      if (card.lastIp == payload.host) {
        return card;
      }
    }
    if (payload.alias != null && payload.alias!.isNotEmpty) {
      for (final PeerDevice card in cards) {
        if (card.alias == payload.alias) {
          return card;
        }
      }
    }
    return null;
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
      if (!shell.detailVisible) {
        return _brandTitle(context);
      }
      if (shell.rightTab == RightTab.media) {
        return const SizedBox.shrink();
      }
      return _conversationBarTitle(context);
    }
    return Text(_title(), maxLines: 1, overflow: TextOverflow.ellipsis);
  }

  /// Minimal single-line peer title + subtle online status dot for the mobile
  /// conversation timeline bar.
  Widget _conversationBarTitle(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final PeerDevice? peer = _selectedPeer();
    final bool online = peer?.isOnline ?? false;
    final Color dotColor =
        online ? statusColor(MessageStatus.done) : theme.colorScheme.outline;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Flexible(
          child: Text(
            _title(),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        const SizedBox(width: 7),
        Container(
          width: 7,
          height: 7,
          decoration: BoxDecoration(
            color: dotColor,
            shape: BoxShape.circle,
          ),
        ),
      ],
    );
  }

  PeerDevice? _selectedPeer() {
    final String? fingerprint = shell.selectedFingerprint;
    if (fingerprint == null || fingerprint.isEmpty) {
      return null;
    }
    final List<PeerDevice> cards =
        home.cards.valueOrNull ?? const <PeerDevice>[];
    for (final PeerDevice device in cards) {
      if (device.fingerprint == fingerprint) {
        return device;
      }
    }
    return context.deps.repo.device(fingerprint);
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
    if (shell.module == ShellModule.recentFiles && !shell.detailVisible) {
      return '最近文件';
    }
    if (shell.module == ShellModule.archived) {
      return '已归档';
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

  /// The body for the list (no detail) case: the plain list, with the read-only
  /// 「接收已关闭」 marker above the 设备 tab's list when it applies.
  ///
  /// The marker is inserted **only when it exists**. With receiving on this
  /// method returns [listPane] directly — no `Column`, no zero-height
  /// `SizedBox`, no reserved space — so an enabled receiver pays nothing at all,
  /// which is what the geometry test asserts (`ListPane`'s top edge sits
  /// exactly at the app bar's bottom edge).
  Widget _listBody() {
    final Widget? banner = _receiveOffBanner();
    if (banner == null) {
      return listPane;
    }
    return Column(
      children: <Widget>[banner, Expanded(child: listPane)],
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

  /// Switches between 最近文件 and 已归档 on the 文件 tab. Resets the detail flag
  /// first so leaving a file detail returns cleanly to the target list.
  void _selectFilesSegment(ShellModule target) {
    shell.closeDetail();
    shell.selectModule(target);
  }

  /// The three-tab bottom bar — one bar, no row above it (docs/18, "照 Flix").
  ///
  /// **0.2.66 (spec §2-C) — the Material `NavigationBar` is gone.** Its default
  /// M3 pill is the **secondary container** (`#E8DEF8`, a lilac) with a rounded
  /// capsule behind the selected icon: at 700 px that single strip read as
  /// stock Android and defeated every other Overhop surface. It is replaced by the
  /// app's own bar:
  ///
  /// * height `60`, fill `cardSurface(theme)`, closed at the top by a 1 px
  ///   `dividerColor(theme)` hairline (no elevation, no shadow);
  /// * the selected destination is a `primary@11 %` squircle capsule with the
  ///   `primary` foreground — the same 11 % the cards and avatars already use;
  /// * every destination keeps an `OverhopPressScale` dip and its label in the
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
      key: const ValueKey<String>('overhop-bottom-bar'),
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
    return OverhopPressScale(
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
                shape: overhopSquircleShape(12),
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
