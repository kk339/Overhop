/// The middle pane of the three-pane shell (design §1.3 / §2.4 / §6).
///
/// It is a **dispatcher**: it reads `ShellController.module` and renders that
/// module's body, wrapped in the shared `kSurfaceList` surface and one module
/// header. The four bodies are:
///
/// * `conversations` — the merged device list (with a rescan action and a local
///   device-name filter); it lives here, as a private widget, because the design
///   has no separate `conversations_list.dart`.
/// * `recentFiles` → `RecentFilesList`
/// * `archived` → `ArchivedList`
/// * `settings` → `SettingsBody`
///
/// The rows read the selection straight from [ShellController]
/// (`selectedFingerprint`), so the highlight and the right pane can never
/// disagree (PRD E16). The list order is the controller's
/// (`HomeController.cards`); this pane **never re-sorts** it.
///
/// **Layering (design §9.6):** imports only `package:flutter/**`, this package's
/// `domain/**`, `controllers/**` and sibling `ui/**` — never `dart:io` /
/// `dart:ffi` / `lanlink_core` / `lanlink_store`.
library;

import 'dart:async';
import 'dart:convert';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../controllers/conversation_controller.dart';
import '../../controllers/home_controller.dart';
import '../../controllers/recent_files_controller.dart';
import '../../controllers/settings_controller.dart';
import '../../domain/manual_targets.dart';
import '../../domain/models.dart';
import '../../domain/peer_discovery.dart';
import '../../domain/platform_ports.dart';
import '../../domain/selectors.dart';
import '../../domain/session_repository.dart';
import '../../domain/text_limits.dart';
import '../../domain/transfer_service.dart';
import '../widgets/local_info_sheet.dart';
import '../widgets/overhop_widgets.dart';
import '../format.dart';
import '../notices.dart';
import '../panes/archived_list.dart';
import '../panes/recent_files_list.dart';
import '../panes/settings_body.dart';
import '../scope.dart';
import '../theme.dart';
import '../widgets/device_row.dart';
import '../widgets/empty_state.dart';
import '../widgets/error_banner.dart';
import '../widgets/fade_in.dart';
import '../widgets/fast_menu.dart';
import '../widgets/loading_state.dart';
import '../widgets/manual_peer_dialog.dart';
import '../widgets/notice_banner.dart';
import '../widgets/troubleshoot_hints.dart';
import 'shell_controller.dart';
import 'shell_module.dart';

/// The row height of a **desktop** fast menu, in logical px.
///
/// 36 is a desktop number on purpose: Windows / Feishu menus are 28-36, and a
/// mouse menu built out of 48s reads as a long airy strip (the reasoning the
/// conversations ⋮ has carried since 0.2.56). A phone menu keeps the touch floor,
/// `kMinInteractiveDimension`. The header ⋮ and a device row's right click both
/// read this constant, so the two menus cannot drift apart.
const double _kDesktopMenuRowHeight = 36;

/// The middle pane: a module header over the active module's body.
class ListPane extends StatelessWidget {
  /// Creates the middle pane.
  ///
  /// [controller] is the shared shell state; [home] / [recentFiles] /
  /// [settings] are the app-level controllers created once by the host and
  /// handed down (design §2.5).
  ///
  /// [showHeader] draws the module header (title + actions). The phone shell
  /// passes `false` — the title moves to the top bar, so it must not be drawn
  /// twice (M5 §3.3 / S5). The default keeps the wide / compact rendering
  /// **byte-for-byte** unchanged (constraint #1).
  const ListPane({
    super.key,
    required this.controller,
    required this.home,
    required this.recentFiles,
    required this.settings,
    this.showHeader = true,
  });

  /// The shared shell state (module + selection).
  final ShellController controller;

  /// The app-level home state (device cards, error, rescan).
  final HomeController home;

  /// The app-level recent-files state.
  final RecentFilesController recentFiles;

  /// The app-level settings state.
  final SettingsController settings;

  /// Whether to draw the module header (title + actions). `false` on a phone,
  /// where the top bar owns the title (M5 §3.3 / S5).
  final bool showHeader;

  @override
  Widget build(BuildContext context) {
    return Container(
      color: surfaceList(Theme.of(context)),
      child: Material(
        // A transparent Material so the middle pane's rows host their own ink /
        // hover highlight *above* this pane's opaque surface colour (PRD §2.5);
        // otherwise the Scaffold's Material paints the ink underneath it.
        type: MaterialType.transparency,
        child: ListenableBuilder(
          listenable: Listenable.merge(<Listenable>[
            controller,
            home,
            recentFiles,
            settings,
          ]),
          builder: (BuildContext context, Widget? child) => Column(
            children: <Widget>[
              _transferNotice(context),
              // The header (and its divider) is omitted on a phone, where the
              // title lives in the top bar (M5 §3.3 / S5); the default path is
              // unchanged.
              if (showHeader) ...<Widget>[
                _header(context),
                // 0.2.66 (spec §2-B): the header is exactly
                // [kPaneHeaderHeight] tall and closes with a **1 px hairline**,
                // which is also what the right pane draws — the two rules line
                // up across the seam. It used to be a 48 px bar plus 16 px of
                // blank air, so the middle column had no top rule at all.
                Divider(
                  height: 1,
                  thickness: 1,
                  color: dividerColor(Theme.of(context)),
                ),
              ],
              Expanded(child: _body()),
            ],
          ),
        ),
      ),
    );
  }

  /// The app-level "someone tried to send and we refused" notice (P0-7
  /// follow-up).
  ///
  /// Shown at the top of the middle pane, across **every** module, and
  /// dismissible — a **neutral** sibling of the discovery [ErrorBanner] (red is
  /// reserved for real failures). A refusal is not a message: it belongs to no
  /// conversation (any device may send, and there may be no conversation at
  /// all), so it must never enter the message list.
  Widget _transferNotice(BuildContext context) {
    final UploadRejected? event = home.transferNotice;
    if (event == null) {
      return const SizedBox.shrink();
    }
    return NoticeBanner(
      message: transferRejectedText(event),
      onDismiss: home.clearTransferNotice,
    );
  }

  /// The uniform module header (design §1.3: "模块标题 + 动作"). The
  /// conversations module offers a ⋮ with **two** actions (0.2.56).
  ///
  /// It used to be a bare 🔄 `IconButton` for the rescan, and 0.2.55 added a
  /// second icon beside it for 手动填写 IP 连接. Two 30px icons in a 48px header
  /// read as a toolbar, so both now live in the menu the phone has always used
  /// (`phone_shell.dart`): one shape on both platforms, and room for a third
  /// action without re-drawing the header.
  ///
  /// **Accepted cost:** the rescan is two taps on the desktop instead of one.
  /// That was a deliberate call, not an oversight.
  Widget _header(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final List<Widget> actions = controller.module == ShellModule.conversations
        ? <Widget>[
            // A plain `IconButton` over `showFastMenu`, **not** a
            // `PopupMenuButton`: the framework's menu is 300 ms with Material
            // styling, and this app already has a desktop menu (the file
            // bubble's right click). One menu, one look — see `fast_menu.dart`.
            //
            // The `Builder` matters: `showFastMenu` needs a screen coordinate,
            // and the context it is handed must be the **button's** box, not the
            // header's. A `Builder` gives exactly that.
            Builder(
              builder: (BuildContext buttonContext) => IconButton(
                tooltip: '更多',
                icon: const Icon(Icons.more_vert),
                onPressed: () =>
                    unawaited(_openConversationsMenu(buttonContext)),
              ),
            ),
          ]
        : const <Widget>[];
    return SizedBox(
      height: kPaneHeaderHeight,
      child: Padding(
        padding: const EdgeInsets.only(left: 16, right: 4),
        child: Row(
          children: <Widget>[
            Expanded(
              child: Text(
                controller.module.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                // 0.2.66 (spec §2-B): **15 / w600 / -0.2** — the same visual
                // weight as the right pane's device name, so the two headers
                // read as one row. The old 20 dp title floated above a 48 px bar
                // and was the single loudest thing in the window.
                style: theme.textTheme.titleMedium?.copyWith(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                  letterSpacing: -0.2,
                ),
              ),
            ),
            ...actions,
          ],
        ),
      ),
    );
  }

  /// Opens the conversations header's ⋮ menu (重新扫描 / 手动填写 IP 连接).
  ///
  /// The two rows are the ones the header has offered since 0.2.56 — same
  /// wording, same order, same enablement; only the menu that draws them
  /// changed (from the framework's `PopupMenuButton` to the app's own
  /// `showFastMenu`, which is what the file bubble's right click uses).
  ///
  /// **Row height 36 on a desktop, 48 on a phone** — the same split as
  /// `attachment_menu.dart`. 48 is a *touch* floor; Windows / Feishu desktop
  /// menus are 28-36, and a mouse menu made of 48s reads as a long airy strip.
  Future<void> _openConversationsMenu(BuildContext context) async {
    // At the cap the address entry goes **disabled**, exactly like the
    // 添加设备地址 row in 设置 (0.2.57). Opening a dialog whose only
    // possible ending is 「最多保存 8 个」 is the "tappable but inert"
    // shape we ruled out — and it would be inconsistent with the row
    // that shows the same limit, two taps away.
    final bool full =
        (settings.settings.valueOrNull?.manualPeers.length ?? 0) >=
            kMaxManualPeers;
    final bool mobile = context.deps.platform.isMobile;
    final String? choice = await showFastMenu(
      context,
      position: fastMenuAnchorOf(context),
      alignRight: true,
      rowHeight: mobile ? kMinInteractiveDimension : _kDesktopMenuRowHeight,
      items: <FastMenuItem>[
        const FastMenuItem(
          value: 'rescan',
          label: '重新扫描',
          icon: Icons.refresh_rounded,
        ),
        FastMenuItem(
          value: 'manualPeer',
          label: kManualPeerActionLabel,
          icon: Icons.add_link_rounded,
          enabled: !full,
        ),
      ],
    );
    // Dismissed (barrier / Esc) ⇒ nothing happens at all.
    if (choice == null || !context.mounted) {
      return;
    }
    _onConversationsMenu(context, choice);
  }

  /// Runs one conversation-header action.
  ///
  /// Both land on capabilities that already exist — the menu adds no new
  /// behaviour, which is why there is nothing here about probes or retries.
  void _onConversationsMenu(BuildContext context, String item) {
    switch (item) {
      case 'rescan':
        home.rescan();
      case 'manualPeer':
        // Not awaited: the menu is already closed and the dialog owns its own
        // lifetime. The reload keeps 设置's count and rows honest — it is inside
        // `openManualPeerDialog` so all three doors behave the same.
        //
        // `localAddress` / `localPort` (0.2.58): the dialog now opens with this
        // device's own address, so the user does not have to go and look it up on
        // the *other* machine's screen. Read straight off the discovery status —
        // no new state, and the dialog decides for itself what "not known" means.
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

  Widget _body() => FadeIn(
        // Keyed by the module so a module switch re-runs the one-shot fade; an
        // unchanged module keeps this subtree's state and does not re-animate
        // (PRD §2.5: switching modules / recent files should not feel "僵硬").
        key: ValueKey<ShellModule>(controller.module),
        child: switch (controller.module) {
          ShellModule.conversations => _ConversationsBody(
              home: home,
              settings: settings,
              controller: controller,
              // The phone hides the search field behind its ⋮ menu (M5c §3);
              // the desktop (`showHeader`) keeps it always visible.
              collapsibleSearch: !showHeader,
              // `!showHeader` is this pane's existing "I am the phone shell"
              // signal (only `PhoneShell` passes `showHeader: false`), and the
              // card look is narrow-only by definition (docs/18 §2.0/§2.1), so
              // it is reused rather than threading a second, parallel flag from
              // the shell down here.
              carded: !showHeader,
            ),
          ShellModule.recentFiles =>
            RecentFilesList(files: recentFiles, selection: controller),
          ShellModule.archived => const ArchivedList(),
          ShellModule.settings =>
            SettingsBody(controller: settings, home: home),
        },
      );
}

/// The middle-pane body of the conversations module: status filter + list.
class _ConversationsBody extends StatefulWidget {
  const _ConversationsBody({
    required this.home,
    required this.settings,
    required this.controller,
    this.collapsibleSearch = false,
    this.carded = false,
  });

  final HomeController home;

  /// The settings state, touched by exactly one thing here: after a hand-typed
  /// address is accepted (0.2.54) the persisted document has one more entry, and
  /// this is what re-reads it into the settings page's mirror.
  final SettingsController settings;

  final ShellController controller;

  /// Phone only: hide the search field until the shell's ⋮ reveals it (M5c §3).
  /// `false` (the desktop) keeps the field always visible.
  final bool collapsibleSearch;

  /// Phone only: draw each conversation as a card with air between cards
  /// (docs/18 §2.1). `false` (wide / compact) keeps the current full-bleed
  /// `ListView.builder` **byte for byte** — the wide-screen baseline in
  /// `test/widget/responsive_test.dart` pins that.
  final bool carded;

  @override
  State<_ConversationsBody> createState() => _ConversationsBodyState();
}

class _ConversationsBodyState extends State<_ConversationsBody>
    with WidgetsBindingObserver {
  final FocusNode _searchFocusNode = FocusNode();
  StreamSubscription<RepoEvent>? _repoSub;
  StreamSubscription<List<InboundTransfer>>? _inboundSub;
  Timer? _progressPoll;
  String? _clipboardText;
  String? _dismissedClipboardText;
  bool _probedClipboard = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _inboundSub ??=
        context.deps.transfer.inboundTransfers.listen((List<InboundTransfer> _) {
      if (mounted) {
        setState(() {});
      }
    });
    if (widget.carded && context.deps.platform.isMobile) {
      if (!_probedClipboard) {
        _probedClipboard = true;
        unawaited(_probeMobileClipboard());
      }
      _repoSub ??= context.deps.repo.events.listen((RepoEvent _) {
        _syncMobileProgressPoll(rebuild: true);
      });
      _syncMobileProgressPoll(rebuild: false);
    }
  }

  @override
  void didUpdateWidget(_ConversationsBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.carded && !widget.carded) {
      unawaited(_repoSub?.cancel());
      _repoSub = null;
      _progressPoll?.cancel();
      _progressPoll = null;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && mounted) {
      unawaited(widget.home.refreshKeepAliveWarning());
      if (widget.carded && context.deps.platform.isMobile) {
        unawaited(_probeMobileClipboard());
        _syncMobileProgressPoll(rebuild: true);
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_repoSub?.cancel());
    unawaited(_inboundSub?.cancel());
    _progressPoll?.cancel();
    _searchFocusNode.dispose();
    super.dispose();
  }

  bool _hasActiveMobileTransfer() {
    if (!mounted || !widget.carded || !context.deps.platform.isMobile) {
      return false;
    }
    final List<PeerDevice> devices =
        widget.home.cards.valueOrNull ?? const <PeerDevice>[];
    for (final PeerDevice device in devices) {
      if (device.isOnline && _transferProgressFor(context, device) != null) {
        return true;
      }
    }
    return false;
  }

  void _syncMobileProgressPoll({required bool rebuild}) {
    if (!mounted) {
      return;
    }
    final bool active = _hasActiveMobileTransfer();
    if (!active) {
      _progressPoll?.cancel();
      _progressPoll = null;
    } else {
      _progressPoll ??= Timer.periodic(
        const Duration(seconds: 1),
        (Timer _) => _syncMobileProgressPoll(rebuild: true),
      );
    }
    if (rebuild) {
      setState(() {});
    }
  }

  Future<void> _probeMobileClipboard() async {
    try {
      final ClipboardData? data =
          await Clipboard.getData(Clipboard.kTextPlain);
      final String text = data?.text?.trim() ?? '';
      if (!mounted) {
        return;
      }
      if (text.isEmpty || text == _dismissedClipboardText) {
        if (_clipboardText != null) {
          setState(() => _clipboardText = null);
        }
        return;
      }
      if (text != _clipboardText) {
        setState(() => _clipboardText = text);
      }
    } catch (_) {
      // Clipboard access can be restricted on backgrounded mobile shells;
      // silently skip rather than showing noise.
    }
  }

  PeerDevice? _firstOnlineDialablePeer() {
    final List<PeerDevice> devices =
        widget.home.cards.valueOrNull ?? const <PeerDevice>[];
    for (final PeerDevice device in devices) {
      if (device.isOnline && device.canSend) {
        return device;
      }
    }
    return null;
  }

  Future<void> _quickSendClipboard(PeerDevice target, String text) async {
    unawaited(HapticFeedback.selectionClick());
    final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);
    if (utf8.encode(text).length > kMaxTextBytes) {
      showTransientNoticeOn(
        messenger,
        '剪贴板内容过长（超过 ${kMaxTextBytes ~/ 1024}KB），无法直接发送',
      );
      return;
    }
    final ShellController shellController = widget.controller;
    final orchestrator = context.deps.orchestrator;
    final String nonce = context.deps.ids.newId();
    setState(() {
      _dismissedClipboardText = text;
      _clipboardText = null;
    });
    shellController.selectPeer(target);
    try {
      await orchestrator.sendText(peer: target, text: text, nonce: nonce);
      showTransientNoticeOn(
        messenger,
        '已发送剪贴板内容到 ${target.alias}',
        bottomInset: kComposerNoticeInset,
      );
    } catch (error) {
      showTransientNoticeOn(
        messenger,
        '发送剪贴板内容失败：$error',
        bottomInset: kComposerNoticeInset,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final String? error = widget.home.error;
    final String? warning = error == null ? widget.home.visibleWarning : null;
    final bool showSearch =
        !widget.collapsibleSearch || widget.controller.conversationSearchVisible;
    final bool isRealMobile = widget.carded && context.deps.platform.isMobile;
    final PeerDevice? clipboardTarget =
        isRealMobile && _clipboardText != null ? _firstOnlineDialablePeer() : null;
    final Widget column = Column(
      children: <Widget>[
        // The **network** layer, directly under the top bar (docs/18 §5.1
        // 候选①). Phone only — the wide / compact panes never draw it, so their
        // rendering is untouched (docs/18 §2.0).
        //
        // 0.2.9: the brand row that used to sit **above** this line is gone. The
        // brand moved up into the top bar itself (`PhoneShell._barTitle`), so the
        // bar's title, the mark and the product name are one row instead of two
        // stacked ones. The mark there is a real asset — `assets/brand/mark.png`,
        // the user's own artwork (source: `stick/极简三角方案2_多端流转环/icon.svg`)
        // — which replaces the coloured-square stand-in this file used to draw
        // because no logo existed back then.
        if (widget.carded)
          NetworkStatusRow(status: widget.home.discoveryStatus),
        if (clipboardTarget != null && _clipboardText != null)
          _clipboardQuickSendCard(context, clipboardTarget, _clipboardText!),
        if (error != null)
          // E10 / A2-14: the persistent banner stays visible in the middle pane
          // (the left rail also shows its error dot, design §2.4).
          ErrorBanner(message: error, onRetry: widget.home.retryDiscovery)
        else if (warning != null)
          ErrorBanner(
            message: warning,
            retryLabel: widget.home.isNotificationWarning ? '去开启' : '重试',
            onRetry: widget.home.retryDiscovery,
            onDismiss: widget.home.dismissWarning,
          ),
        if (showSearch) _searchField(context),
        Expanded(child: _list(context)),
      ],
    );
    if (widget.carded || context.deps.platform.isMobile) {
      return column;
    }
    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.keyF, control: true): () {
          _searchFocusNode.requestFocus();
        },
      },
      child: column,
    );
  }

  /// Mobile v0.3 top clipboard quick-send card: appears under `NetworkStatusRow`
  /// when the clipboard holds non-empty text and at least one peer is online.
  Widget _clipboardQuickSendCard(
    BuildContext context,
    PeerDevice target,
    String text,
  ) {
    final ThemeData theme = Theme.of(context);
    final bool isDark = theme.brightness == Brightness.dark;
    final Color primary = theme.colorScheme.primary;
    final Color accentFg = readableAccent(theme);
    final String preview = text.replaceAll(RegExp(r'\s+'), ' ');
    return Padding(
      padding: const EdgeInsets.fromLTRB(kListRowPadding, 4, kListRowPadding, 6),
      child: DecoratedBox(
        key: const ValueKey<String>('mobile-clipboard-quick-send'),
        decoration: ShapeDecoration(
          color: primary.withValues(alpha: isDark ? 0.16 : 0.08),
          shape: overhopSquircleShape(
            14,
            side: BorderSide(
              color: primary.withValues(alpha: isDark ? 0.30 : 0.22),
              width: 1,
            ),
          ),
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
          child: Row(
            children: <Widget>[
              Icon(Icons.content_paste_rounded, size: 18, color: accentFg),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Text(
                      '剪贴板快发 · ${target.alias}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                        color: accentFg,
                      ),
                    ),
                    const SizedBox(height: 1),
                    Text(
                      preview,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 6),
              OverhopPressScale(
                child: FilledButton(
                  key: const ValueKey<String>('mobile-clipboard-send-btn'),
                  onPressed: () => unawaited(_quickSendClipboard(target, text)),
                  style: FilledButton.styleFrom(
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    minimumSize: const Size(0, 32),
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    shape: overhopSquircleShape(10),
                    textStyle: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  child: const Text('发送'),
                ),
              ),
              const SizedBox(width: 4),
              IconButton(
                tooltip: '忽略',
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints.tightFor(width: 32, height: 32),
                iconSize: 18,
                onPressed: () => setState(() {
                  _dismissedClipboardText = text;
                  _clipboardText = null;
                }),
                icon: Icon(
                  Icons.close_rounded,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // **0.2.9 — the brand row that used to sit above `NetworkStatusRow` is gone.**
  // The brand moved into the top bar itself (`PhoneShell._barTitle`), where the
  // mark is now a real asset — `assets/brand/mark.png`, the user's own artwork
  // (source: `stick/极简三角方案2_多端流转环/icon.svg`) — instead of the coloured
  // square this file used to draw because no logo existed (§3.4 marked it 待核;
  // there was no `assets/` directory at all). The two rulings that shaped that
  // row still stand and are recorded with the replacement: no scan button (we
  // have no scan-to-pair — "抄了形状、没抄用途", §3.4), no ➕ (0.2.8, docs/19 §9.9:
  // the ⋮'s 「重新扫描」 already does it), and no 「网页版」 (a menu entry that can
  // never work is worse than a missing one).
  /// The device-name filter, at the reference's weight (spec §2-B).
  ///
  /// **36 dp tall, a 12 squircle, `surfaceContainer` + a 1 px hairline, 13 dp
  /// hint.** It used to inherit the theme's filled field (a 16-radius box in
  /// `kSearchFill` with no outline), which at this width read as a slab. The
  /// shape is drawn by the `DecoratedBox` rather than by `InputDecoration`:
  /// `InputBorder` has no continuous-curvature variant, so the Overhop squircle can
  /// only come from [overhopSquircleShape] on the container. The field inside it is
  /// borderless and `filled: false` so the two cannot double up.
  Widget _searchField(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final TextStyle hintStyle =
        (theme.textTheme.bodyMedium ?? const TextStyle()).copyWith(
      fontSize: 13,
      color: theme.colorScheme.onSurfaceVariant,
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
      child: SizedBox(
        height: 36,
        child: DecoratedBox(
          decoration: ShapeDecoration(
            color: theme.colorScheme.surfaceContainer,
            shape: overhopSquircleShape(
              12,
              side: BorderSide(color: dividerColor(theme), width: 1),
            ),
          ),
          child: TextField(
            focusNode: _searchFocusNode,
            onChanged: widget.controller.setConversationQuery,
            // 36dp 的框里 `isDense` 会让内容贴顶让基线偏上 —— 显式居中，
            // 否则 hint 会压在框的上沿（2026-12-02 用户截图指出）。
            textAlignVertical: TextAlignVertical.center,
            style: theme.textTheme.bodyMedium?.copyWith(fontSize: 13),
            decoration: InputDecoration(
              prefixIcon: Icon(
                Icons.search,
                size: 16,
                color: theme.colorScheme.onSurfaceVariant,
              ),
              // The default 48 dp icon slot would force the row past 36.
              prefixIconConstraints: const BoxConstraints(
                minWidth: 34,
                minHeight: 36,
              ),
              // 「筛选」, not 「搜索」 (0.2.56, the user's own wording call).
              //
              // The field only filters the rows that are **already in this list**
              // — `onChanged: setConversationQuery`, and `_list` drops rows whose
              // alias does not contain the query. It sends nothing, scans nothing,
              // and finds no new device. 「搜索设备」 read as "look for devices in
              // range", i.e. as the *discovery* action, which this never was.
              hintText: '筛选设备名',
              hintStyle: hintStyle,
              // The container owns both the fill and the hairline now.
              filled: false,
              isDense: true,
              contentPadding: const EdgeInsets.only(right: 12),
              border: InputBorder.none,
              enabledBorder: InputBorder.none,
              focusedBorder: InputBorder.none,
              disabledBorder: InputBorder.none,
            ),
          ),
        ),
      ),
    );
  }

  Widget _list(BuildContext context) {
    // A2-2: loading is a distinct state, never the empty one.
    if (widget.home.cards.isLoading) {
      return const LoadingState();
    }
    final List<PeerDevice> devices =
        widget.home.cards.valueOrNull ?? const <PeerDevice>[];
    if (devices.isEmpty) {
      // A2-1: guidance + the four P0-10 troubleshooting hints + (0.2.54) the
      // escape hatch for a network that eats both discovery legs.
      //
      // The `SingleChildScrollView` and `EmptyState.devices` used to be `const`;
      // the button needs a callback, so both lose it. Nothing else about the
      // empty state changes.
      final bool mobileRefresh =
          widget.carded && context.deps.platform.isMobile;
      final Widget emptyScroll = SingleChildScrollView(
        physics:
            mobileRefresh ? const AlwaysScrollableScrollPhysics() : null,
        padding: const EdgeInsets.all(24),
        child: EmptyState.devices(footer: _emptyFooter(context)),
      );
      return mobileRefresh
          ? _wrapMobileRefresh(context, emptyScroll)
          : emptyScroll;
    }
    final String query = widget.controller.conversationQuery.trim().toLowerCase();
    final List<PeerDevice> visible = <PeerDevice>[
      for (final PeerDevice device in devices)
        if (query.isEmpty || device.alias.toLowerCase().contains(query)) device,
    ];
    if (visible.isEmpty) {
      return const EmptyState(
        title: '没有匹配的设备',
        message: '换个关键词试试',
        icon: Icons.search_off,
      );
    }
    if (widget.carded) {
      if (context.deps.platform.isMobile) {
        return _mobileNearbyList(context, visible);
      }
      // The narrow-desktop card list (docs/18 §2.1): cards separated by air.
      final int onlineCount = visible.where((PeerDevice d) => d.isOnline).length;
      final int offlineCount = visible.length - onlineCount;
      if (onlineCount == 0 || offlineCount == 0) {
        return ListView.separated(
          itemCount: visible.length,
          separatorBuilder: (BuildContext context, int index) =>
              const SizedBox(height: kCardGap),
          itemBuilder: (BuildContext context, int index) => DeviceRow(
            device: visible[index],
            selected: widget.controller.selectedFingerprint ==
                visible[index].fingerprint,
            transferProgress: _transferProgressFor(context, visible[index]),
            isReceiving: _isReceivingFor(context, visible[index]),
            onTap: () => widget.controller.selectPeer(visible[index]),
            carded: true,
          ),
        );
      }
      // Built as a literal list rather than a `ListView.separated`: the gap
      // belongs *between* cards, and a separator between every pair of entries
      // would also pad the head against its own group.
      final List<Widget> cards = <Widget>[];
      bool first = true;
      void add(Widget widget) {
        if (!first) {
          cards.add(const SizedBox(height: kCardGap));
        }
        first = false;
        cards.add(widget);
      }

      bool onlineHeaded = false;
      bool offlineHeaded = false;
      for (final PeerDevice device in visible) {
        if (device.isOnline) {
          if (!onlineHeaded) {
            add(_cardGroupHead(context, '在线设备', onlineCount));
            onlineHeaded = true;
          }
        } else if (!offlineHeaded) {
          // 「离线 · 自动排队」 — the phone's one sentence about what happens to a
          // device that is not here right now: the send is queued, not lost
          // (`outbox` / `pending`, the same fact the conversation page states as
          // 「对方离线，排队等待上传」). The desktop head keeps the bare 「离线」:
          // that column is frozen pixel-for-pixel (hard constraint #1).
          add(_cardGroupHead(context, '离线 · 自动排队', offlineCount));
          offlineHeaded = true;
        }
        add(
          DeviceRow(
            device: device,
            selected: widget.controller.selectedFingerprint == device.fingerprint,
            transferProgress: _transferProgressFor(context, device),
            isReceiving: _isReceivingFor(context, device),
            onTap: () => widget.controller.selectPeer(device),
            carded: true,
          ),
        );
      }
      return ListView(children: cards);
    }
    // 0.2.66 (spec §2-B): when the list holds **both** an online and an offline
    // device, each group gets one hairline-weight head (11.5 dp,
    // `onSurfaceVariant`, e.g. 「在线设备  2」 / 「离线  1」) at its first row — so
    // the column reads as two bands instead of one flat run. The order stays the
    // controller's (`HomeController.cards`); this pane still never re-sorts, it
    // only labels. A list that is entirely online or entirely offline gets **no**
    // head at all (there would be nothing to tell apart), and that path is the
    // exact `ListView.builder` it always was.
    final int onlineCount = visible.where((PeerDevice d) => d.isOnline).length;
    final int offlineCount = visible.length - onlineCount;
    if (onlineCount == 0 || offlineCount == 0) {
      return ListView.builder(
        itemCount: visible.length,
        itemBuilder: (BuildContext context, int index) =>
            _desktopDeviceRow(context, visible[index]),
      );
    }
    final List<Widget> rows = <Widget>[];
    bool onlineHeaded = false;
    bool offlineHeaded = false;
    for (final PeerDevice device in visible) {
      if (device.isOnline) {
        if (!onlineHeaded) {
          rows.add(_groupHead(context, '在线设备', onlineCount));
          onlineHeaded = true;
        }
      } else if (!offlineHeaded) {
        rows.add(_groupHead(context, '离线', offlineCount));
        offlineHeaded = true;
      }
      rows.add(_desktopDeviceRow(context, device));
    }
    return ListView(children: rows);
  }

  /// Mobile v0.3 nearby device grid: online peers render as 2-column squircle
  /// tiles with a 36dp `⚡ 快捷发送` button and optional live progress ring;
  /// offline peers stay as compact full-width cards below `离线 · 自动排队`.
  Widget _mobileNearbyList(BuildContext context, List<PeerDevice> visible) {
    final List<PeerDevice> online = <PeerDevice>[
      for (final PeerDevice d in visible)
        if (d.isOnline) d,
    ];
    final List<PeerDevice> offline = <PeerDevice>[
      for (final PeerDevice d in visible)
        if (!d.isOnline) d,
    ];
    final List<Widget> items = <Widget>[];
    if (online.isNotEmpty) {
      items.add(_cardGroupHead(context, '附近在线设备', online.length));
      items.add(const SizedBox(height: 8));
      for (int i = 0; i < online.length; i += 2) {
        if (i > 0) {
          items.add(const SizedBox(height: 10));
        }
        final PeerDevice left = online[i];
        final PeerDevice? right = i + 1 < online.length ? online[i + 1] : null;
        items.add(
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: kListRowPadding),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Expanded(
                  child: DeviceRow(
                    device: left,
                    selected:
                        widget.controller.selectedFingerprint == left.fingerprint,
                    carded: true,
                    tile: true,
                    transferProgress: _transferProgressFor(context, left),
                    isReceiving: _isReceivingFor(context, left),
                    onTap: () => widget.controller.selectPeer(left),
                    onQuickSend: () =>
                        unawaited(_openQuickSendSheet(context, left)),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: right != null
                      ? DeviceRow(
                          device: right,
                          selected: widget.controller.selectedFingerprint ==
                              right.fingerprint,
                          carded: true,
                          tile: true,
                          transferProgress:
                              _transferProgressFor(context, right),
                          isReceiving: _isReceivingFor(context, right),
                          onTap: () => widget.controller.selectPeer(right),
                          onQuickSend: () =>
                              unawaited(_openQuickSendSheet(context, right)),
                        )
                      : const SizedBox.shrink(),
                ),
              ],
            ),
          ),
        );
      }
    }
    if (offline.isNotEmpty) {
      if (items.isNotEmpty) {
        items.add(const SizedBox(height: 14));
      }
      items.add(_cardGroupHead(context, '离线 · 自动排队', offline.length));
      for (final PeerDevice device in offline) {
        items.add(const SizedBox(height: kCardGap));
        items.add(
          DeviceRow(
            device: device,
            selected: widget.controller.selectedFingerprint == device.fingerprint,
            transferProgress: _transferProgressFor(context, device),
            isReceiving: _isReceivingFor(context, device),
            onTap: () => widget.controller.selectPeer(device),
            carded: true,
          ),
        );
      }
    }
    return _wrapMobileRefresh(
      context,
      ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.only(top: 4, bottom: 16),
        children: items,
      ),
    );
  }

  Widget _wrapMobileRefresh(BuildContext context, Widget child) {
    final ThemeData theme = Theme.of(context);
    return RefreshIndicator(
      key: const ValueKey<String>('mobile-device-refresh-indicator'),
      color: theme.colorScheme.primary,
      backgroundColor: theme.colorScheme.surfaceContainerHigh,
      onRefresh: _onPullToRefresh,
      child: child,
    );
  }

  Future<void> _onPullToRefresh() async {
    unawaited(HapticFeedback.lightImpact());
    await Future.wait<void>(<Future<void>>[
      widget.home.rescan(),
      Future<void>.delayed(const Duration(milliseconds: 350)),
    ]);
  }

  bool _isReceivingFor(BuildContext context, PeerDevice device) {
    final String peerFp = normalizeDeviceFingerprint(device.fingerprint);
    if (peerFp.isEmpty) {
      return false;
    }
    return context.deps.transfer.activeInbound.any(
      (InboundTransfer t) =>
          normalizeDeviceFingerprint(t.senderFingerprint) == peerFp,
    );
  }

  double? _transferProgressFor(BuildContext context, PeerDevice device) {
    final String peerFp = normalizeDeviceFingerprint(device.fingerprint);
    if (peerFp.isNotEmpty) {
      int inboundDone = 0;
      int inboundTotal = 0;
      bool hasInbound = false;
      bool unknownTotal = false;
      for (final InboundTransfer t in context.deps.transfer.activeInbound) {
        if (normalizeDeviceFingerprint(t.senderFingerprint) != peerFp) {
          continue;
        }
        hasInbound = true;
        inboundDone += t.bytesReceived;
        if (t.totalBytes > 0) {
          inboundTotal += t.totalBytes;
        } else {
          unknownTotal = true;
        }
      }
      if (hasInbound) {
        if (unknownTotal || inboundTotal <= 0) {
          return 0.0;
        }
        return (inboundDone / inboundTotal).clamp(0.0, 1.0);
      }
    }
    final String? convId = device.conversationId;
    if (convId == null) {
      return null;
    }
    final SessionRepository repo = context.deps.repo;
    final List<ChatMessage> history;
    try {
      history = repo.history(convId);
    } catch (_) {
      return null;
    }
    int bytesDone = 0;
    int bytesTotal = 0;
    bool active = false;
    for (final ChatMessage msg in history) {
      if (msg.status != MessageStatus.transferring &&
          msg.status != MessageStatus.awaitingConfirm) {
        continue;
      }
      active = true;
      for (final FileAttachment file in repo.filesOf(msg.id)) {
        final TransferProgress? p = repo.transferOf(file.id);
        if (p != null && p.error == null) {
          bytesDone += p.bytesDone;
          bytesTotal += p.bytesTotal;
        } else if (file.size > 0) {
          bytesTotal += file.size;
        }
      }
    }
    if (!active) {
      return null;
    }
    return bytesTotal > 0 ? (bytesDone / bytesTotal).clamp(0.0, 1.0) : 0.0;
  }

  Future<void> _openQuickSendSheet(
    BuildContext context,
    PeerDevice device,
  ) async {
    unawaited(HapticFeedback.selectionClick());
    final PlatformPorts platform = context.deps.platform;
    final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);
    final String? action = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      backgroundColor: cardSurface(Theme.of(context)),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (BuildContext sheetContext) {
        final ThemeData theme = Theme.of(sheetContext);
        final Color accentFg = readableAccent(theme);
        final double maxHeight = MediaQuery.sizeOf(sheetContext).height * 0.9;
        return ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxHeight),
          child: SafeArea(
            top: false,
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Center(
                    child: Container(
                      width: 36,
                      height: 4,
                      decoration: BoxDecoration(
                        color: theme.colorScheme.onSurfaceVariant
                            .withValues(alpha: 0.30),
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),
                  Padding(
                    padding: const EdgeInsets.only(left: 4, bottom: 12),
                    child: Text(
                      '快捷发送给 ${device.alias}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  if (platform.supportsPickMedia)
                    ListTile(
                      key: const ValueKey<String>('quick-send-media'),
                      leading: Icon(
                        Icons.photo_library_outlined,
                        color: accentFg,
                      ),
                      title: const Text('照片或视频'),
                      subtitle: const Text('从系统相册选取'),
                      shape: overhopSquircleShape(14),
                      onTap: () => Navigator.of(sheetContext).pop('media'),
                    ),
                  ListTile(
                    key: const ValueKey<String>('quick-send-file'),
                    leading: Icon(
                      Icons.insert_drive_file_outlined,
                      color: accentFg,
                    ),
                    title: const Text('发送文件'),
                    subtitle: const Text('文档、安装包或任意文件'),
                    shape: overhopSquircleShape(14),
                    onTap: () => Navigator.of(sheetContext).pop('file'),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
    if (action == null || !mounted) {
      return;
    }
    final ShellController shellController = widget.controller;
    shellController.selectPeer(device);
    if (shellController.conversationController == null) {
      await WidgetsBinding.instance.endOfFrame;
    }
    final ConversationController? conversation =
        shellController.conversationController;
    if (conversation == null) {
      return;
    }
    try {
      if (action == 'media') {
        await conversation.pickAndSendMedia(peer: device);
      } else if (action == 'file') {
        await conversation.pickAndSend(peer: device, kind: FileKind.any);
      }
    } catch (error) {
      showTransientNoticeOn(
        messenger,
        '发送失败：$error',
        bottomInset: kComposerNoticeInset,
      );
    }
  }

  Widget _desktopDeviceRow(BuildContext context, PeerDevice device) {
    final bool selected =
        widget.controller.selectedFingerprint == device.fingerprint;
    final double? progress = _transferProgressFor(context, device);
    final bool receiving = _isReceivingFor(context, device);
    if (context.deps.platform.isMobile) {
      return DeviceRow(
        device: device,
        selected: selected,
        transferProgress: progress,
        isReceiving: receiving,
        onTap: () => widget.controller.selectPeer(device),
        onSecondaryTapDown: (TapDownDetails details) => unawaited(
          _openDeviceMenu(context, device, details.globalPosition),
        ),
      );
    }
    return _DeviceRowDropTarget(
      device: device,
      selected: selected,
      transferProgress: progress,
      isReceiving: receiving,
      onTap: () => widget.controller.selectPeer(device),
      onSecondaryTapDown: (TapDownDetails details) => unawaited(
        _openDeviceMenu(context, device, details.globalPosition),
      ),
      onDropFiles: (List<String> paths) => _dropOnDevice(context, device, paths),
    );
  }

  Future<void> _dropOnDevice(
    BuildContext context,
    PeerDevice device,
    List<String> rawPaths,
  ) async {
    if (rawPaths.isEmpty) {
      return;
    }
    if (!device.canSend) {
      showTransientNotice(context, '对方当前不可接收');
      return;
    }
    final PlatformPorts platform = context.deps.platform;
    final List<String> files = <String>[];
    int folderCount = 0;
    for (final String path in rawPaths) {
      if (await platform.isDirectory(path)) {
        folderCount++;
      } else {
        files.add(path);
      }
    }
    if (!mounted) {
      return;
    }
    widget.controller.selectPeer(device);
    final ConversationController? conversation =
        widget.controller.conversationController;
    if (files.isNotEmpty && conversation != null) {
      await conversation.sendPaths(peer: device, paths: files);
    }
    if (!mounted) {
      return;
    }
    if (folderCount > 0) {
      showTransientNotice(
        this.context,
        '已切换到 ${device.alias}，请将文件夹拖入右侧对话区确认发送',
      );
    }
  }

  /// Opens a device row's context menu at [position] — the desktop right click.
  ///
  /// **One entry, and it is an existing action.** 「归档会话」 is the *same*
  /// action under the *same* name as the right pane's ⋮ (`detail_pane.dart`,
  /// whose `FastMenuItem` carries the identical label); what this adds is a
  /// second door to it, one right click away from the row the user is aiming at.
  /// The name matters: one action with two names is two actions as far as the
  /// user is concerned.
  ///
  /// **Disabled, not absent, for a row with no thread.** A device that has only
  /// ever been seen on the network has nothing to archive
  /// ([PeerDevice.conversationId] is `null`), so the row is greyed out —
  /// "there is nothing here to archive" — rather than accepting a click that
  /// does nothing (the same rule as the header's address entry at capacity).
  Future<void> _openDeviceMenu(
    BuildContext context,
    PeerDevice device,
    Offset position,
  ) async {
    final bool mobile = context.deps.platform.isMobile;
    final String? choice = await showFastMenu(
      context,
      position: position,
      rowHeight: mobile ? kMinInteractiveDimension : _kDesktopMenuRowHeight,
      items: <FastMenuItem>[
        FastMenuItem(
          value: 'archive',
          label: '归档会话',
          icon: Icons.archive_outlined,
          enabled: device.conversationId != null,
        ),
      ],
    );
    // Dismissed (click elsewhere / Esc) ⇒ nothing happens at all.
    if (choice == null || !context.mounted) {
      return;
    }
    _archiveConversation(context, device.conversationId);
  }

  /// Archives [conversationId] — the device row menu's one action.
  ///
  /// The same two steps the right pane's ⋮ performs (`detail_pane.dart::_onMenu`):
  /// the repository hides the thread from the conversations list (Q8 — the
  /// history is kept and the 已归档 module still lists it), then the selection is
  /// cleared so the right pane drops back to its placeholder instead of showing
  /// a thread that has just left the list.
  ///
  /// `archiveConversation` is **synchronous** — the repository notifies in the
  /// same turn and `HomeController` re-reads the cards — so there is nothing to
  /// await here, and the row disappears on the next frame.
  void _archiveConversation(BuildContext context, String? conversationId) {
    if (conversationId == null) {
      return;
    }
    context.deps.repo.archiveConversation(conversationId);
    widget.controller.clearSelection();
  }

  /// One 11.5 dp group head above 在线设备 / 离线 (spec §2-B).
  ///
  /// Deliberately *not* a section of its own: it is a label on the run of rows
  /// that follows, so it carries no rule, no fill and no action — only the
  /// muted colour and the count, which is the one thing a 320 px column can say
  /// about the group without repeating the rows.
  Widget _groupHead(BuildContext context, String label, int count) {
    final ThemeData theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 6),
      child: Text(
        '$label  $count',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: 11.5,
          height: 1.2,
          fontWeight: FontWeight.w500,
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }

  /// The phone's group head: the same 11.5 dp muted label as [_groupHead], but
  /// with the count pushed to the **right edge of the card column** (the
  /// reference's `在线设备 … 2`), because on the card layout the labels sit
  /// above full-width cards and the count reads as the column's own tally.
  ///
  /// Inset by [kListRowPadding] + 4 so it lines up with the cards' outer edge
  /// rather than with the page, and it carries no rule / fill / action — it is a
  /// label on the run of cards that follows, exactly like its desktop twin.
  Widget _cardGroupHead(BuildContext context, String label, int count) {
    final ThemeData theme = Theme.of(context);
    final TextStyle style = TextStyle(
      fontSize: 11.5,
      height: 1.2,
      fontWeight: FontWeight.w500,
      color: theme.colorScheme.onSurfaceVariant,
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        kListRowPadding + 4,
        2,
        kListRowPadding + 4,
        0,
      ),
      child: Row(
        children: <Widget>[
          Expanded(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: style,
            ),
          ),
          const SizedBox(width: 8),
          Text('$count', maxLines: 1, style: style),
        ],
      ),
    );
  }

  /// The empty list's footer: the four hints, then the manual-address entry.
  ///
  /// The button is **inside the empty state, not on the list** (0.2.54): typing
  /// an address is the *last* resort, after the four things worth checking — a
  /// permanently visible 「手动填写 IP」 would be a standing invitation to skip
  /// them, and it would also be one more control on a screen that has none. It is
  /// therefore rendered only while nothing has been found, and it disappears the
  /// moment a device appears.
  ///
  /// One implementation for both layouts: the phone and the desktop share this
  /// body (`carded` only changes how the *rows* are drawn), so there is no second
  /// copy of the entry point to keep in step.
  Widget _emptyFooter(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        const TroubleshootHints(),
        const SizedBox(height: 20),
        FilledButton.icon(
          key: const ValueKey<String>('manual-peer-entry'),
          onPressed: () => unawaited(_connectManualPeer(context)),
          icon: const Icon(Icons.add_link),
          label: const Text(kManualPeerActionLabel),
        ),
        const SizedBox(height: 8),
        Text(
          kManualPeerActionHint,
          textAlign: TextAlign.center,
          style: theme.textTheme.bodySmall
              ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
        ),
      ],
    );
  }

  /// Asks for an address, then hands it straight to the controller.
  ///
  /// The dialog owns no probe (see `manual_peer_dialog.dart`): it returns the
  /// typed string, `HomeController.addManualPeer` decides what it means, and the
  /// same string is what the user can correct in place when it comes back as a
  /// sentence. On success the device simply appears — no confirmation dialog,
  /// because the list growing *is* the confirmation.
  ///
  /// The settings reload that has to follow a successful add lives inside
  /// [openManualPeerDialog] (0.2.56), because three doors now share this path:
  /// the empty list, this pane's ⋮, and 设置's add row. It is the one step that
  /// is easy to forget and impossible to notice until 设置 shows a stale count.
  Future<void> _connectManualPeer(BuildContext context) =>
      openManualPeerDialog(
        context,
        add: widget.home.addManualPeer,
        reload: widget.settings.load,
        // This device's own address, so the dialog can show it (0.2.58): on a
        // desktop this is the only place it can be read at all.
        localAddress: widget.home.discoveryStatus.selfAddress,
        localPort: widget.home.discoveryStatus.selfPort,
        localFingerprint: widget.home.discoveryStatus.selfFingerprint,
        localAlias: widget.home.discoveryStatus.selfAlias,
      );
}

/// Desktop per-row [DropTarget] that arms [DeviceRow.dropArmed] while a file
/// hovers over the row and dispatches [onDropFiles] on release.
class _DeviceRowDropTarget extends StatefulWidget {
  const _DeviceRowDropTarget({
    required this.device,
    required this.selected,
    required this.onTap,
    required this.onSecondaryTapDown,
    required this.onDropFiles,
    this.transferProgress,
    this.isReceiving = false,
  });

  final PeerDevice device;
  final bool selected;
  final double? transferProgress;
  final bool isReceiving;
  final VoidCallback onTap;
  final void Function(TapDownDetails) onSecondaryTapDown;
  final Future<void> Function(List<String> paths) onDropFiles;

  @override
  State<_DeviceRowDropTarget> createState() => _DeviceRowDropTargetState();
}

class _DeviceRowDropTargetState extends State<_DeviceRowDropTarget> {
  bool _armed = false;

  void _setArmed(bool value) {
    if (_armed == value || !mounted) {
      return;
    }
    setState(() => _armed = value);
  }

  @override
  Widget build(BuildContext context) {
    return DropTarget(
      onDragEntered: (DropEventDetails _) => _setArmed(true),
      onDragExited: (DropEventDetails _) => _setArmed(false),
      onDragDone: (DropDoneDetails details) {
        _setArmed(false);
        final List<String> paths = <String>[
          for (final file in details.files) file.path,
        ];
        unawaited(widget.onDropFiles(paths));
      },
      child: DeviceRow(
        device: widget.device,
        selected: widget.selected,
        dropArmed: _armed,
        transferProgress: widget.transferProgress,
        isReceiving: widget.isReceiving,
        onTap: widget.onTap,
        onSecondaryTapDown: widget.onSecondaryTapDown,
      ),
    );
  }
}

/// The address to print on the phone's status line, or `null` when there is
/// nothing honest to print.
///
/// Three inputs are rejected on purpose:
/// * `null` / blank — the NIC has not been chosen yet (the field's own contract);
/// * `0.0.0.0` — the "any interface" sentinel is not an address anyone can dial;
/// * [kSelfAddressUnknown] — the 本机信息 sheet's placeholder is a *sentence*
///   (`（未获取）`), and printing a sentence where an address belongs is worse
///   than printing `''` (the user copies it, pastes it, and only then finds out).
String? _knownAddress(String? raw) {
  final String value = raw?.trim() ?? '';
  if (value.isEmpty || value == '0.0.0.0' || value == kSelfAddressUnknown) {
    return null;
  }
  return value;
}

/// The **network** status line on the phone home page (docs/18 §5.1 候选①).
///
/// This is the "本机这一侧" layer, deliberately separate from the per-peer layer
/// the device rows carry: mixing them into one dot leaves the user unable to tell
/// "my machine has no network" from "that machine is off" (docs/18 §5). Sitting
/// under the top bar is also what lets the two layers be told apart by
/// **position + icon + copy** rather than by colour — both stay in the blue
/// family by decision (docs/18 §1.3, candidate B).
///
/// It reads only data that already exists: [DiscoveryStatus.phase].
///
/// **It opens the 本机信息 sheet** (S9, docs/18 §3.3): tapping the row slides up
/// the alias / LAN address / port / fingerprint, and the row is the **only**
/// entry to it. (This note used to say the row deliberately had **no `onTap`**
/// while the sheet was still to come — that is no longer true, so it is
/// replaced rather than left to rot.)
class NetworkStatusRow extends StatelessWidget {
  /// Creates the line for [status] (the local discovery phase).
  const NetworkStatusRow({super.key, required this.status});

  /// The local discovery status — the network layer's only source.
  final DiscoveryStatus status;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final bool isDark = theme.brightness == Brightness.dark;
    final bool running = status.phase == DiscoveryPhase.running;
    final Color color = running
        ? readableAccent(theme)
        : statusNetworkOff(theme);
    final Color pillFill = running
        ? theme.colorScheme.primary.withValues(alpha: isDark ? 0.18 : 0.10)
        : statusNetworkOff(theme).withValues(alpha: 0.10);
    final IconData icon = switch (status.phase) {
      DiscoveryPhase.running => Icons.wifi,
      DiscoveryPhase.starting => Icons.wifi_find,
      DiscoveryPhase.failed => Icons.wifi_off,
    };
    // 0.2.68 — the copy says **what the connection is**, not just that it exists:
    // the reference's chip reads `Wi-Fi · 局域网直连` (green) and this row is the
    // only place the phone states how it is reachable. The two non-running phases
    // keep their own words — 「直连」 on a machine that is not connected would be
    // the same class of lie as a made-up address.
    final String label = switch (status.phase) {
      DiscoveryPhase.running => 'Wi-Fi · 局域网直连',
      DiscoveryPhase.starting => '正在连接…',
      DiscoveryPhase.failed => '未连接',
    };
    // This device's own LAN address, right-aligned on the same line (the
    // reference puts `192.168.1.64` there). Same source as 设置's 「本机信息」 row
    // (`home.discoveryStatus.selfAddress`), so the two can never disagree.
    //
    // Shown **only while discovery is running**: the address comes from the
    // egress interface the discovery layer picked, and next to 「未连接」 it would
    // read as "you are reachable at this address" — which is exactly the promise
    // the failed phase cannot keep. No address ⇒ nothing drawn (never
    // `0.0.0.0`, never the sheet's 「（未获取）」 placeholder: that string is a
    // sentence, not an address).
    final String? address = status.phase == DiscoveryPhase.running
        ? _knownAddress(status.selfAddress)
        : null;
    return InkWell(
      onTap: () => showLocalInfoSheet(
        context,
        // The two placeholders are constants (0.2.58) because the 设置 page's
        // 「本机信息」 row opens this same sheet with the same fallbacks — one
        // source, so the two doors cannot drift apart.
        alias: status.selfAlias ?? kSelfAliasUnknown,
        address: status.selfAddress ?? kSelfAddressUnknown,
        port: status.selfPort ?? 0,
        fingerprint: status.selfFingerprint ?? '',
      ),
      child: Padding(
        // 8, not 6 (0.2.9): the brand row's bottom padding (2) used to sit above
        // this line. With the row gone the row would hug the top bar, so its own
        // top padding takes over that air — 6 + 2 = 8 keeps the optical gap.
        padding:
            const EdgeInsets.fromLTRB(kListRowPadding, 8, kListRowPadding, 4),
        child: Row(
          children: <Widget>[
            // `Expanded` + `Align`: the pill keeps its intrinsic width on the
            // left, the leftover width belongs to the address on the right.
            // 0.2.66 (spec §2-C): a **compact soft pill**, not a bare icon + word.
            // `Wi-Fi · 局域网直连` states both what the row is about (this machine
            // is on the network) and its verdict, in the reference's status-chip
            // shape — the same one a device row's online state uses, one step
            // smaller.
            Expanded(
              child: Align(
                alignment: Alignment.centerLeft,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: ShapeDecoration(
                    color: pillFill,
                    shape: const StadiumBorder(),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Icon(icon, size: 13, color: color),
                      const SizedBox(width: 5),
                      // `Flexible`: at a large text scale the label is the part
                      // that has to give, not the row (a non-flexible `Text`
                      // ignores its own `ellipsis` and overflows the screen).
                      Flexible(
                        child: Text(
                          label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelSmall?.copyWith(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w500,
                            color: color,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            if (address != null) ...<Widget>[
              const SizedBox(width: 8),
              Text(
                address,
                key: const ValueKey<String>('network-status-ip'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelSmall?.copyWith(
                  fontSize: 11.5,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

// The conversations header's ⋮ items (0.2.56) are named `rescan` /
// `manualPeer` — the string values their `FastMenuItem` rows carry.
//
// Both are **existing** capabilities; the menu changed *where* they live, never
// *what* they do. They are plain strings rather than an enum because
// `showFastMenu` keys its rows by a string value; the phone keeps its own list
// for its own menu because it carries one extra action (the search reveal) the
// desktop does not need.
