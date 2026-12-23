/// The middle pane's `设置` body (design §1.3 / §1.4; Flix-aligned on a phone —
/// docs/18 §3.5).
///
/// **Two layouts, one owner.** On a **phone** the body is the Flix shape: a big
/// 「软件设置」 title, **grouped white cards** (1px lines *inside* a group, plain
/// air *between* groups), rows of `icon + title + grey value + ›`, the 检查更新
/// row as a static version string with no arrow, and 退出软件 as a standalone
/// card with centred red text. On **desktop / compact** the body is the
/// **two-column** page the Overhop prototype draws (`_twoColumnBody`): a 288 dp
/// entry column (标题「偏好设置」 + the three entry cards 外观与动效 / 传输与网络 /
/// 关于) and the right-hand detail that shows the group the selected card owns —
/// 视觉与主题 (外观模式 / 主题强调色), 传输行为 + every earlier desktop row
/// (本机信息 / 本机名称 / 保存位置 / 手动添加的设备), or the About body itself
/// (0.2.74: About used to be a row at the bottom of the transfer card that
/// pushed `AboutPage` over all three columns). The phone-only rows (big in-body
/// title, 退出软件) stay phone-only — `about_page_test` guards that direction.
///
/// **Which card opens first is a decision, not an accident:** 传输与网络. The
/// prototype selects 外观与动效 because its transfer card is empty, whereas ours
/// carries the receive switch, the alias and the save path (see `_group`).
///
/// **Why the legacy rows live under 传输与网络.** They are all "this device,
/// its files and its wire" — the same question the card's subtitle answers
/// (端口 · 组播). Putting them under 外观与动效 would have mixed a theme picker
/// with identity and storage, which is how a settings page turns into a long
/// list again — the exact shape this release removes.
///
/// **The receive switch lives here and must stay switchable** (docs/18 §3.5):
/// after the narrow bottom receive bar was removed, this is the **only** place
/// 接收模式 can be turned off — deleting it would make receiving impossible to
/// disable. Its name is deliberately **not** 「自动接收」: Flix's means "skip the
/// confirmation", ours means "receive at all", and the per-device settings page
/// already uses 「自动接收」 for the former.
///
/// Group code / transfer / extensions / donation / recommend / legal notice are
/// deliberately **absent** rather than present-but-inert (docs/18 §8.2): a row
/// that cannot do anything is a promise the app cannot keep.
///
/// Renaming only touches the alias through the controller — the certificate
/// directory is alias-independent, so the fingerprint never changes (spec §8.2).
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
import '../../controllers/settings_controller.dart';
import '../../domain/downloads_folder.dart'
    show
        downloadsFolderLabel,
        downloadsFolderPath,
        isDefaultDownloadsSubdirectory,
        kOverhopDownloadsSubdirectory;
import '../../domain/manual_targets.dart';
import '../../domain/models.dart';
import '../../domain/peer_discovery.dart' show DiscoveryStatus;
import '../../domain/platform_ports.dart'
    show
        DownloadsFolderChoice,
        PickDownloadsFolderOutcome,
        PlatformPorts,
        ViewInDownloadsOutcome;
import '../../domain/system_presence.dart' show SystemPresencePort;
import '../about_page.dart';
import '../appearance.dart';
import '../format.dart';
import '../notices.dart';
import '../scope.dart';
import '../theme.dart';
import '../widgets/overhop_widgets.dart';
import '../widgets/accept_toggle.dart';
import '../widgets/error_banner.dart';
import '../widgets/fade_in.dart';
import '../widgets/loading_state.dart';
import '../widgets/local_info_sheet.dart';
import '../widgets/manual_peer_dialog.dart';
import '../widgets/notice_banner.dart';

/// The width of the entry column on the two-column settings page (0.2.67).
///
/// 288 is the prototype's own number (`--pane-list-w` on the settings screen):
/// wide enough for 「传输与网络」 + its 「端口 49494 · 组播 …」 subtitle on one
/// line, narrow enough that the detail keeps the ~600 dp reading column the
/// Overhop spec asks for.
const double kSettingsEntryWidth = 288;

/// The multicast group printed on the 「传输与网络」 entry card.
///
/// **Printed copy, like the port on `about_page.dart`** — this widget layer
/// never imports `lanlink_core`, and the number's single source
/// (`core/lib/src/protocol/constants.dart`) is recorded in docs/16 §4 so drift
/// is catchable there instead of being invented here.
const String kSettingsMulticastGroup = '224.0.0.168';

/// The three entry cards of the settings page, in drawing order.
enum _SettingsGroup {
  /// 外观与动效 — 视觉与主题 (the Overhop theme + accent picker).
  appearance,

  /// 传输与网络 — 传输行为 plus every device / storage row.
  transfer,

  /// 关于 — the About content (`AboutBody`), third card since 0.2.74.
  ///
  /// It used to be a **row** at the bottom of 传输与网络 that pushed `AboutPage`
  /// over the whole window — three columns covered at once, which the user
  /// called 「有点奇怪」. About is a destination, not a switch, so it gets its own
  /// card and the right pane shows the content in place.
  about,
}

/// The settings and their persistence.
class SettingsBody extends StatefulWidget {
  /// Creates the settings body.
  ///
  /// [controller] is the app-level settings controller (created once by the
  /// host, design §2.5) — this widget never disposes it.
  ///
  /// [home] is the app-level home controller. It is read here for exactly one
  /// reason (0.2.54): removing a hand-typed address has to stop the discovery
  /// heartbeat that dials it, and that set lives behind the discovery port —
  /// `HomeController.removeManualPeer` is the one place that both forgets the
  /// address and edits the document.
  const SettingsBody({
    super.key,
    required this.controller,
    required this.home,
    this.twoColumn = false,
  });

  /// The app-level settings state.
  final SettingsController controller;

  /// The app-level home state (used only by 「手动添加的设备」 → 移除).
  final HomeController home;

  /// Whether the host has given this body the middle **and** right pane, i.e.
  /// a wide / compact desktop window (0.2.67).
  ///
  /// `false` draws the single Flix column on every platform — the phone shell
  /// mounts the body inside `ListPane` and passes nothing, and a desktop window
  /// narrow enough to land in `PhoneShell` keeps that same single column.
  final bool twoColumn;

  @override
  State<SettingsBody> createState() => _SettingsBodyState();
}

class _SettingsBodyState extends State<SettingsBody> {
  final TextEditingController _aliasController = TextEditingController();
  final TextEditingController _directoryController = TextEditingController();
  String? _syncedAlias;
  String? _syncedDirectory;

  /// Which entry card the middle column has selected.
  ///
  /// **Default: 传输与网络 — not the prototype's 外观与动效.** The prototype
  /// selects the first card because its 传输与网络 is an empty placeholder; ours
  /// is the opposite, it holds 接收开关 / 本机信息 / 保存位置 / 手动设备,
  /// i.e. the high-frequency rows and the "where do I find that?" ones. 外观与
  /// 动效 is one-off configuration that is set once and rarely revisited, so
  /// landing on it would hide the switches people actually come here for behind
  /// an extra tap — including the desktop's **only** way to turn receiving off.
  _SettingsGroup _group = _SettingsGroup.transfer;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onControllerChanged);
    // ★ Mirror the CURRENT settings once, right here.
    //
    // `addListener` only fires for *future* notifications — it never replays the
    // current value. `load()` runs when the shell starts, while on a phone this
    // page is opened later, so the load's notification has already been delivered
    // by the time we subscribe: without this call the mirror below never runs and
    // the editors open on the controllers' initial `''`, even though the rows
    // above them read the live value and show the real path.
    //
    // This reads only `widget.controller.settings`, i.e. **no inherited widget**,
    // so it is safe to run before `initState` completes.
    _syncFields();
  }

  /// Mirrors the loaded settings into the two field controllers, once per value.
  void _syncFields() {
    final settings = widget.controller.settings.valueOrNull;
    if (settings == null) {
      return;
    }
    if (_syncedAlias != settings.alias) {
      _syncedAlias = settings.alias;
      _aliasController.text = settings.alias;
    }
    if (_syncedDirectory != settings.saveDirectory) {
      _syncedDirectory = settings.saveDirectory;
      _directoryController.text = settings.saveDirectory;
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onControllerChanged);
    _aliasController.dispose();
    _directoryController.dispose();
    super.dispose();
  }

  /// Mirrors the loaded settings into the two fields once each, then rebuilds.
  void _onControllerChanged() {
    _syncFields();
    if (mounted) {
      setState(() {});
    }
  }

  void _saveAlias() {
    unawaited(widget.controller.applyAlias(_aliasController.text.trim()));
  }

  void _saveDirectory() {
    unawaited(
        widget.controller.setSaveDirectory(_directoryController.text.trim()));
  }

  @override
  Widget build(BuildContext context) {
    if (widget.controller.settings.isLoading) {
      return const LoadingState(message: '正在读取设置…', showProgress: false);
    }
    final String? error = widget.controller.error;
    final bool phone = context.deps.platform.isMobile;
    // ── desktop / compact: the two-column page (0.2.67) ──────────────────────
    //
    // The host mounts this body where the middle **and** right panes used to
    // be (`shell_page.dart` `_panes`), so the split drawn here is the whole
    // settings module: 288 dp of entry cards, a seam, then the detail. Only
    // when the host says it has given us both columns — a phone-shaped window
    // keeps the one-column Flix page below.
    if (widget.twoColumn && !phone) {
      return _twoColumnBody(context, error);
    }
    // ── one column ───────────────────────────────────────────────────────────
    //
    // The phone page keeps the Flix shape untouched. A **desktop window narrow
    // enough to land in `PhoneShell`** (no right pane to give us) keeps every
    // setting too, as the plain one-column list of 传输与网络's groups, followed
    // by 关于: the entry cards would be two thirds of the page spent on switches
    // we cannot honour, but nothing may disappear — 保存名称 / 更改位置 / 关于
    // are all here. With no right pane there is nowhere to render `AboutBody`,
    // so this one layout keeps the **pushed page** the phone uses (0.2.74).
    if (!phone) {
      return ListView(
        padding: const EdgeInsets.symmetric(vertical: 8),
        children: <Widget>[
          if (error != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
              child: ErrorBanner(
                message: error,
                onRetry: widget.controller.clearError,
                retryLabel: '知道了',
              ),
            ),
          Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 600),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(24, 8, 24, 28),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    _transferGroups(context, Theme.of(context)),
                    const SizedBox(height: 20),
                    // The one door to 关于 this layout has: with no right pane,
                    // a pushed page is the honest shape (the phone thinks the
                    // same way). Same row, same copy as `_phoneBody`'s.
                    OverhopGroup(
                      title: '关于',
                      children: <Widget>[
                        _navRow(
                          Theme.of(context),
                          icon: Icons.forum_outlined,
                          title: '关于我们',
                          value: '版本 $kAppVersion',
                          onTap: () => Navigator.of(context).push(
                            MaterialPageRoute<void>(
                              builder: (BuildContext context) =>
                                  const AboutPage(),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      );
    }
    return ListView(
      // The phone page inset is the card inset (docs/18 §2.1/§3.5).
      padding: const EdgeInsets.fromLTRB(kListRowPadding, 8, kListRowPadding, 28),
      children: <Widget>[
        if (error != null) ...<Widget>[
          const SizedBox(height: 8),
          ErrorBanner(
            message: error,
            onRetry: widget.controller.clearError,
            retryLabel: '知道了',
          ),
        ],
        ..._phoneBody(context),
      ],
    );
  }

  // ── phone: the Flix shape (docs/18 §3.5) ───────────────────────────────────

  List<Widget> _phoneBody(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final AppSettings? settings = widget.controller.settings.valueOrNull;
    return <Widget>[
      Padding(
        padding: const EdgeInsets.fromLTRB(4, 12, 4, 18),
        // The big in-body title. After scrolling, the shell's AppBar carries the
        // same word — that bar is the "sticks to the top, centred" title
        // (docs/18 §3.5); this one is the head of the page.
        child: Text(
          '软件设置',
          style: theme.textTheme.headlineMedium
              ?.copyWith(fontWeight: FontWeight.w600),
        ),
      ),
      // Card 1 — settings. The receive switch is the third row: it is a
      // `SwitchListTile` already (its own 「接收模式」 label + explanation), so it
      // drops in unchanged and stays the single, working place to turn
      // receiving off.
      _card(theme, <Widget>[
        // 0.2.58 — 本机信息 is the **first** row of the first card: the page's
        // identity block opens with "which machine is this", and its value (the
        // LAN address) is the one thing a user setting up a second device needs
        // before anything below it matters. Inside the same card, not a card of
        // its own: it answers the same question the rows under it do ("this
        // device"), which is the rule `_manualPeerCard` follows too.
        _localInfoRow(theme),
        _cardDivider(theme),
        _valueRow(
          theme,
          icon: Icons.smartphone_outlined,
          title: '本机名称',
          value: settings?.alias ?? '',
          onTap: () => unawaited(_editAlias(context)),
        ),
        _cardDivider(theme),
        // 0.2.23 — **not editable on a phone, and it says so honestly.**
        //
        // It used to be a `_valueRow` showing `settings.saveDirectory`, i.e.
        // `/data/user/0/<pkg>/files/lanlink/received` on Android — a path the
        // user can neither reach nor change, offered as a tappable 「更改位置」
        // editor that could not change anything: since 0.2.19 that directory is
        // only a **temporary landing spot** (`create_deps_native.dart`), and the
        // file is published to `Download/lanlink` and then deleted from it
        // (`received_file_publisher.dart`). Editing it therefore promised
        // something the app never did. The 复制/更改 editor stays gone.
        //
        // **0.2.26 — the row is tappable again, but for a real reason this time.**
        // 0.2.23's replacement was a `_noteRow`: no ink, no `›`, no handler. The
        // user read that as a bug ("点了没反应，是故意为之还是bug呢") — and they
        // were right to: a row that *looks* like a destination and cannot be
        // touched is indistinguishable from a broken one. The position is still
        // fixed (nothing can change it — see above), but the tap now does the one
        // useful thing: **opens that folder** in the system file manager, via the
        // same native `viewInDownloads` the attachment menu uses (0.2.24), in its
        // no-file form (`openDownloadsFolder`).
        //
        // The value moves into the trailing slot (「下载 / lanlink」 + `›`), so the
        // row states *where* and advertises *that it does something* — while the
        // subtitle names the action outright, because "值 + ›" alone could as
        // easily mean "edit this".
        // The value and the hint share the subtitle block — **two grey lines**,
        // one widget, `isThreeLine`.
        //
        // ★ Why the folder is not in the `›`-side slot (where 关于我们 keeps its
        // version): measured at 320dp, 「下载 / lanlink」 + the `›` leaves the title
        // *no* width at all — the row's own name 「文件保存位置」 renders 0 dp wide
        // (six one-character lines) or the row overflows by 9 px. A settings row
        // whose name disappears to make room for its value is worse than a taller
        // row: the title is what the user scans for. So the value sits under the
        // title, where it has the row's full width, and the `›` still says "this
        // does something".
        //
        // **0.2.29 — three states, one row.** The value is `下载 / <current>`, so
        // it reads `下载 / lanlink` on a fresh install and `下载 / 素材` after a
        // pick; the hint says what a tap does, and a tap opens a small menu
        // (打开 / 选择 / 恢复默认) rather than jumping anywhere. The menu is the
        // answer to "the row must not surprise me": 0.2.26 made the tap open the
        // folder, and 0.2.29 adds *choosing*, which is a different question — one
        // of them has to be asked rather than assumed.
        _navRow(
          theme,
          icon: Icons.folder_outlined,
          title: '文件保存位置',
          isThreeLine: true,
          subtitle: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Text(
                downloadsFolderLabel(settings?.receivedSubdirectory),
                style: theme.textTheme.bodySmall
                    ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
              ),
              Text(
                '点一下选择文件夹',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant
                      .withValues(alpha: 0.78),
                ),
              ),
            ],
          ),
          onTap: () => unawaited(_showSaveLocationMenu(context)),
        ),
        _cardDivider(theme),
        AcceptToggle(
          accepting: widget.controller.accepting,
          // Honest while unloaded: disabled rather than clickable-but-inert
          // (the controller also guards, but the UI must not lie).
          enabled: widget.controller.ready,
          onChanged: (bool value) =>
              unawaited(widget.controller.setAccepting(value)),
        ),
      ]),
      const SizedBox(height: kCardGap),
      if (_presenceGroup(context, theme) case final Widget presenceGroup) ...<Widget>[
        presenceGroup,
        const SizedBox(height: kCardGap),
      ],
      // Card 1b — 手动添加的设备 (0.2.54; **always drawn** since 0.2.56).
      //
      // It used to be hidden while the list was empty, on the theory that the
      // empty device list was the way in. That theory broke the first time the
      // user had one device: a card outlives discovery (it is rebuilt from the
      // stored row / the conversation), so the device list never empties again —
      // and "再加一台，自动发现又没扫到" had **no** entry anywhere. The block now
      // carries its own 添加设备地址 row and stays put.
      const AppearanceSettingsSection(),
      const SizedBox(height: kCardGap),
      ..._manualPeerSection(theme, settings),
      // Card 2 — about. Reuses the existing page; no new content.
      _card(theme, <Widget>[
        _navRow(
          theme,
          icon: Icons.forum_outlined,
          title: '关于我们',
          // The version rides here as this row's value. It used to be its own
          // 「检查更新」 row, but there is no update server: that row could only
          // ever be decorative, and a row that looks tappable and does nothing is
          // the one shape we ruled out (docs/18 §8.2). The spec allows "just
          // don't build it" — this is that, with the number still visible.
          value: '版本 $kAppVersion',
          onTap: () => Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (BuildContext context) => const AboutPage(),
            ),
          ),
        ),
      ]),
      const SizedBox(height: kCardGap),
      // The next card is 退出软件 — its own card, centred red text, no arrow
      // (docs/18 §3.5).
      _card(theme, <Widget>[_exitRow(context, theme)]),
    ];
  }

  /// One grouped white card: `icon + title (+ grey value) + ›` rows, separated
  /// by a 1px line **inside** the card — the air between cards is [kCardGap].
  Widget _card(ThemeData theme, List<Widget> children) => Material(
        color: cardSurface(theme),
        shape: overhopSquircleShape(
          kRadiusCard,
          side: BorderSide(color: dividerColor(theme), width: 1),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(children: children),
      );

  /// The hairline **inside** a card (docs/18 §2.1).
  Widget _cardDivider(ThemeData theme) =>
      Divider(height: 1, thickness: 1, color: dividerColor(theme));

  // ── 手动添加的设备 (0.2.54) ────────────────────────────────────────────────
  //
  // The user's own list of addresses, and the only place one can be removed.
  //
  // **Removal is not cosmetic — it is what keeps the feature alive.** The
  // heartbeat re-dials every address **serially** with a 3 s deadline each, so a
  // list that only ever grows (nine addresses that no longer exist would take
  // 27 s a pass) stalls the 25 s timer and takes the *working* peers down with
  // it. Hence a cap of `kMaxManualPeers` on the way in and a 移除 row on the way
  // out. Removing an address does **not** delete the device: the peer stays in the
  // list and goes grey when it stops answering, exactly like a peer found by
  // multicast.

  /// The 「手动添加的设备」 block. **Always** returns a heading + a card + the gap
  /// after it (0.2.56), even with zero addresses — see the caller for why an empty
  /// heading is now the lesser evil: the row inside it is the only durable door
  /// into the feature, and the only place the `n / 8` count is visible.
  ///
  /// The caller already emitted the gap before it, so a card-to-card rhythm
  /// stays uniform.
  List<Widget> _manualPeerSection(ThemeData theme, AppSettings? settings) {
    final List<ManualPeerTarget> peers =
        settings?.manualPeers ?? const <ManualPeerTarget>[];
    return <Widget>[
      Padding(
        padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
        child: Text(
          kManualPeerListTitle,
          style: theme.textTheme.labelMedium?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
            fontWeight: FontWeight.w500,
          ),
        ),
      ),
      _manualPeerCard(theme, peers),
      const SizedBox(height: kCardGap),
    ];
  }

  /// One grouped card: `192.168.1.23:49494` + 移除 per address, then the add row.
  ///
  /// The add row lives **inside** the same card, not in a card of its own: it
  /// answers the same question as the rows above it ("which addresses am I
  /// dialling?") and shares their count. A separate card would read as a
  /// different setting.
  Widget _manualPeerCard(ThemeData theme, List<ManualPeerTarget> peers) =>
      _card(theme, <Widget>[
        for (int i = 0; i < peers.length; i += 1) ...<Widget>[
          if (i > 0) _cardDivider(theme),
          _manualPeerRow(theme, peers[i]),
        ],
        if (peers.isNotEmpty) _cardDivider(theme),
        _manualPeerAddRow(theme, peers.length),
      ]);

  /// 「添加设备地址」 + the count on the right.
  ///
  /// At [kMaxManualPeers] the row is **disabled** (and says 已满) rather than
  /// opening a dialog whose only possible ending is the capacity sentence: a
  /// control that looks usable and always fails is the shape this project ruled
  /// out. The count is not decoration — the limit comes from the heartbeat's
  /// serial 3 s deadlines, so "how many are left" is the number that decides
  /// whether the feature keeps working.
  Widget _manualPeerAddRow(ThemeData theme, int count) {
    final bool full = count >= kMaxManualPeers;
    final Color accentFg = readableAccent(theme);
    return ListTile(
      key: const ValueKey<String>('manual-peer-add'),
      enabled: !full,
      leading: Icon(
        Icons.add_link,
        color: full ? theme.disabledColor : accentFg,
      ),
      title: Text(
        kManualPeerAddLabel,
        style: theme.textTheme.bodyMedium?.copyWith(
          color: full ? theme.disabledColor : accentFg,
        ),
      ),
      trailing: Text(
        full ? kManualPeerFullLabel : '$count / $kMaxManualPeers',
        // The trailing text greys out with the row (0.2.57). It carries the
        // sentence that *explains* why the row cannot be tapped (「已满 8 个」), and
        // it was the only part still painted in the live colour — the one string
        // that matters most reading as enabled.
        style: theme.textTheme.bodySmall?.copyWith(
          color: full ? theme.disabledColor : theme.colorScheme.onSurfaceVariant,
        ),
      ),
      onTap: full ? null : () => unawaited(_addManualPeer()),
    );
  }

  /// The add row's tap: the same dialog and the same controller call the device
  /// list uses (`openManualPeerDialog` also does the settings reload that makes
  /// the new row appear here without restarting).
  ///
  /// It passes this device's own address too (0.2.58), so the dialog opens
  /// stating what to type on the other machine — on a desktop, 设置 is the page
  /// the user is already on when they wonder what their own IP is.
  Future<void> _addManualPeer() => openManualPeerDialog(
        context,
        add: widget.home.addManualPeer,
        reload: widget.controller.load,
        localAddress: widget.home.discoveryStatus.selfAddress,
        localPort: widget.home.discoveryStatus.selfPort,
        localFingerprint: widget.home.discoveryStatus.selfFingerprint,
        localAlias: widget.home.discoveryStatus.selfAlias,
      );

  // ── 本机信息 (0.2.58) ────────────────────────────────────────────────────────
  //
  // **The gap this closes.** The 本机信息 sheet — alias, LAN address, port,
  // fingerprint — existed and had exactly **one** door: the phone's
  // `NetworkStatusRow` (`list_pane.dart`, drawn only when `carded`, i.e. only in
  // `PhoneShell`). On a desktop the sheet was unreachable, and the only port the
  // app ever printed there was `about_page.dart`'s hardcoded 49494. So "connect
  // by hand from the computer" required first walking over to the phone to read
  // its address — the exact dead end this row removes.
  //
  // It is the **same sheet**, opened with the **same fallbacks** the phone's row
  // uses: one destination, two doors. The row's value is the live address because
  // "what am I" is the question a settings page should answer without a tap.

  /// The 「本机信息」 row, shared by both layouts.
  ///
  /// [_navRow], not a new widget: it is the shape this page already uses for
  /// "name + value + ›", and the `›` is honest here — the tap really does open
  /// something.
  Widget _localInfoRow(ThemeData theme) {
    final DiscoveryStatus status = widget.home.discoveryStatus;
    return _navRow(
      theme,
      icon: Icons.info_outline,
      title: kLocalInfoTitle,
      // The grey value is the address itself, or the placeholder — never a guess.
      value: status.selfAddress ?? kSelfAddressUnknown,
      onTap: () => showLocalInfoSheet(
        context,
        alias: status.selfAlias ?? kSelfAliasUnknown,
        address: status.selfAddress ?? kSelfAddressUnknown,
        port: status.selfPort ?? 0,
        fingerprint: status.selfFingerprint ?? '',
      ),
    );
  }

  /// One stored address. The address is the title (it is what the user
  /// recognises); the action is a single icon with a tooltip, because a text
  /// button per row would dominate the card.
  Widget _manualPeerRow(ThemeData theme, ManualPeerTarget target) {
    final String text = manualPeerText(target);
    return ListTile(
      leading: Icon(Icons.link, color: theme.colorScheme.onSurfaceVariant),
      title: Text(
        text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: theme.textTheme.bodyMedium,
      ),
      trailing: IconButton(
        // Keyed by the address so a test can tap *this* row's button on a list
        // of several, and so two rows can never be confused.
        key: ValueKey<String>('manual-peer-remove-$text'),
        tooltip: '移除',
        style: ButtonStyle(
          foregroundColor: WidgetStateProperty.resolveWith<Color>(
            (Set<WidgetState> states) => states.contains(WidgetState.hovered)
                ? dangerAction
                : theme.colorScheme.onSurfaceVariant,
          ),
          overlayColor: WidgetStateProperty.resolveWith<Color?>(
            (Set<WidgetState> states) => states.contains(WidgetState.hovered)
                ? dangerAction.withValues(alpha: 0.10)
                : null,
          ),
        ),
        icon: const Icon(Icons.delete_outline, size: 20),
        onPressed: () => unawaited(_removeManualPeer(target)),
      ),
    );
  }

  /// 移除: stop the heartbeat, forget the address, then re-read the document.
  ///
  /// The order is the contract (`HomeController.removeManualPeer` owns it): the
  /// dialling stops first — that is the behaviour the user asked to end — and the
  /// document is edited second. This method only mirrors the result: `load()`
  /// replaces this page's settings state, which is what makes the row disappear
  /// (and what makes a **failed** write visible as a row that is still there,
  /// together with the sentence saying so).
  Future<void> _removeManualPeer(ManualPeerTarget target) async {
    final String? problem = await widget.home.removeManualPeer(target);
    if (!mounted) {
      return;
    }
    await widget.controller.load();
    if (!mounted || problem == null) {
      return;
    }
    final ScaffoldMessengerState? messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger != null) {
      showTransientNoticeOn(messenger, problem);
    }
  }

  /// A row that carries the current value as a grey second line and opens an
  /// editor — the `›` is backed by a real action, never decorative.
  Widget _valueRow(
    ThemeData theme, {
    required IconData icon,
    required String title,
    required String value,
    required VoidCallback onTap,
  }) =>
      ListTile(
        leading: Icon(icon, color: theme.colorScheme.onSurfaceVariant),
        title: Text(title),
        subtitle: value.isEmpty
            ? null
            : Text(
                value,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodyMedium
                    ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
              ),
        trailing: Icon(
          Icons.chevron_right,
          color: theme.colorScheme.onSurfaceVariant,
        ),
        onTap: onTap,
      );

  /// A row that **only states a fact**: no value, no `›`, no `onTap`.
  ///
  /// It existed so a setting that could not be changed on a platform was still
  /// visible (the user needs to know where their files go) without being offered
  /// as an action — a `ListTile` with no `onTap` paints no ink and reads as plain
  /// text to a screen reader, which is the contract docs/18 §8.2 asks for.
  ///
  /// **0.2.26 deleted it**, together with its only caller: 文件保存位置 is now a
  /// real action (it opens the folder), so nothing in this file is a read-only
  /// fact row any more. It is ten lines in git history (`git log -S _noteRow`)
  /// if a future candidate from docs/18c needs the shape again — carrying an
  /// uncalled widget with an `ignore: unused_element` would be the very kind of
  /// "looks supported, quietly is not" that this file keeps removing.

  /// A row that opens another page, optionally reporting a value beside its
  /// arrow (the reference's `value ›` shape).
  ///
  /// [subtitle] is a widget, not a string, because 0.2.26 needs **two** grey
  /// lines under the title (the folder, then what a tap does) while staying one
  /// `ListTile`; [isThreeLine] tells the tile to reserve that height.
  ///
  /// ★ **The `value` lives inside the `title` row, not in `trailing`.** Both
  /// shapes look identical (value right-aligned just before the `›`), but they
  /// degrade very differently on a narrow phone: `trailing` receives *loose
  /// constraints as wide as the tile*, so a value there is measured at full
  /// intrinsic width first and the title gets what is left — measured at 320dp
  /// with the test font, the title of the 「文件保存位置」 row came out **0 dp wide
  /// and 144 dp tall** (six one-character lines): the row's own name disappeared
  /// to make room for a secondary value.
  ///
  /// Inside the title row the two share one bounded width (`Expanded` title +
  /// `Flexible` value), so neither can overflow; at 320dp the *value* ellipsizes,
  /// which is the right sacrifice — the title is what names the row.
  Widget _navRow(
    ThemeData theme, {
    required IconData icon,
    required String title,
    required VoidCallback onTap,
    String? value,
    Widget? subtitle,
    bool isThreeLine = false,
  }) {
    final Widget titleText = Text(
      title,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
    return ListTile(
      leading: Icon(icon, color: theme.colorScheme.onSurfaceVariant),
      title: value == null
          ? titleText
          : Row(
              children: <Widget>[
                titleText,
                const SizedBox(width: 12),
                Expanded(
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: Text(
                      value,
                      maxLines: 1,
                      softWrap: false,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium
                          ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                    ),
                  ),
                ),
              ],
            ),
      subtitle: subtitle,
      isThreeLine: isThreeLine,
      trailing: Icon(
        Icons.chevron_right,
        color: theme.colorScheme.onSurfaceVariant,
      ),
      onTap: onTap,
    );
  }

  /// 退出软件 — its own card, centred red, no arrow (docs/18 §3.5).
  ///
  /// The colour comes from the `dangerAction` slot, so it changes with the
  /// palette instead of being a hex written here.
  Widget _exitRow(BuildContext context, ThemeData theme) => ListTile(
        title: Text(
          '退出软件',
          textAlign: TextAlign.center,
          style:
              theme.textTheme.titleMedium?.copyWith(color: readableDanger(theme)),
        ),
        onTap: () => SystemNavigator.pop(),
      );

  /// The folder the user configured right now (normalised; never blank).
  ///
  /// Read from the controller rather than from the port on purpose: the row's
  /// value and the row's actions must describe **the same** folder, and the
  /// controller is what the page already rebuilds on.
  String get _receivedSubdirectory =>
      widget.controller.settings.valueOrNull?.receivedSubdirectory ??
      kOverhopDownloadsSubdirectory;

  /// 「文件保存位置」 tapped on a phone (0.2.26 → 0.2.29): ask, don't assume.
  ///
  /// 0.2.26 made the tap open the folder — the answer to 「点了没反应」. With a
  /// *choosable* folder (0.2.29) a tap can no longer mean one thing, so it opens
  /// this three-row sheet:
  ///
  /// * 打开文件夹 — the 0.2.26 behaviour, still one tap away (dropping it would
  ///   re-break the complaint that produced it);
  /// * 选择文件夹 — the new capability;
  /// * 恢复默认 — **only when the current folder is not the default**, so the row
  ///   never offers a no-op.
  ///
  /// A bottom sheet, not a context menu: on a phone the sheet is the platform's
  /// own "small list of choices", it is reachable one-handed, and it does not
  /// depend on the row's pixel position.
  Future<void> _showSaveLocationMenu(BuildContext context) async {
    final ThemeData theme = Theme.of(context);
    final String subdirectory = _receivedSubdirectory;
    final bool isDefault = isDefaultDownloadsSubdirectory(subdirectory);
    final String? choice = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      backgroundColor: cardSurface(theme),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      // The sheet is about this one row; it must not outlive a module switch.
      builder: (BuildContext sheetContext) {
        final ThemeData sheetTheme = Theme.of(sheetContext);
        final double maxHeight = MediaQuery.sizeOf(sheetContext).height * 0.9;
        return ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxHeight),
          child: SafeArea(
            top: false,
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Center(
                    child: Container(
                      width: 36,
                      height: 4,
                      decoration: BoxDecoration(
                        color: sheetTheme.colorScheme.onSurfaceVariant
                            .withValues(alpha: 0.30),
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: Text(
                      '文件保存位置',
                      style: sheetTheme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                        letterSpacing: -0.2,
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  _saveLocationOption(
                    sheetTheme,
                    icon: Icons.folder_open_outlined,
                    title: '打开文件夹',
                    subtitle: downloadsFolderLabel(subdirectory),
                    onTap: () => Navigator.of(sheetContext).pop('open'),
                  ),
                  const SizedBox(height: 8),
                  _saveLocationOption(
                    sheetTheme,
                    icon: Icons.drive_file_move_outline,
                    title: '选择文件夹',
                    subtitle: '只能选「下载」里的文件夹',
                    onTap: () => Navigator.of(sheetContext).pop('pick'),
                  ),
                  if (!isDefault) ...<Widget>[
                    const SizedBox(height: 8),
                    _saveLocationOption(
                      sheetTheme,
                      icon: Icons.restart_alt,
                      title: '恢复默认',
                      subtitle: downloadsFolderLabel(
                        kOverhopDownloadsSubdirectory,
                      ),
                      onTap: () => Navigator.of(sheetContext).pop('reset'),
                    ),
                  ],
                ],
              ),
            ),
          ),
        );
      },
    );
    if (choice == null || !context.mounted) {
      return;
    }
    switch (choice) {
      case 'open':
        await _openDownloadsFolder(context);
      case 'pick':
        await _pickDownloadsFolder(context);
      case 'reset':
        await widget.controller
            .setReceivedSubdirectory(kOverhopDownloadsSubdirectory);
    }
  }

  Widget _saveLocationOption(
    ThemeData theme, {
    required IconData icon,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
  }) =>
      OverhopPressScale(
        pressedScale: 0.985,
        child: Material(
          color: theme.colorScheme.surfaceContainer,
          shape: overhopSquircleShape(
            14,
            side: BorderSide(color: dividerColor(theme), width: 1),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            customBorder: overhopSquircleShape(14),
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              child: Row(
                children: <Widget>[
                  Container(
                    width: 36,
                    height: 36,
                    alignment: Alignment.center,
                    decoration: ShapeDecoration(
                      color: cardSurface(theme),
                      shape: overhopSquircleShape(
                        10,
                        side: BorderSide(color: dividerColor(theme), width: 1),
                      ),
                    ),
                    child: Icon(
                      icon,
                      size: 18,
                      color: theme.colorScheme.onSurfaceVariant,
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
                          style: theme.textTheme.bodyMedium
                              ?.copyWith(fontWeight: FontWeight.w500),
                        ),
                        const SizedBox(height: 2),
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
                ],
              ),
            ),
          ),
        ),
      );

  /// Asks the platform for a folder and stores it — **only** if it is usable.
  ///
  /// Three of the five outcomes change nothing, and each says why (or says
  /// nothing, for a cancel):
  /// * [PickDownloadsFolderOutcome.cancelled] — the user backed out. Silence: a
  ///   toast for "you changed your mind" is noise;
  /// * [PickDownloadsFolderOutcome.invalid] — the pick was outside `Download` (or
  ///   was the `Download` root itself). The message names what is allowed, and the
  ///   stored setting is untouched, so files keep landing where they did;
  /// * [PickDownloadsFolderOutcome.unsupported] /  [PickDownloadsFolderOutcome.failed]
  ///   — the chooser could not run. Also nothing stored.
  ///
  /// A **persist failure** is not handled here: `setReceivedSubdirectory` routes
  /// it into `controller.error`, which this page draws as the in-place error
  /// banner (the 0.2.23 rule — never a silent fallback).
  Future<void> _pickDownloadsFolder(BuildContext context) async {
    final PlatformPorts platform = context.deps.platform;
    final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);
    final DownloadsFolderChoice choice = await platform.pickDownloadsFolder();
    if (!mounted) {
      return;
    }
    switch (choice.outcome) {
      case PickDownloadsFolderOutcome.cancelled:
        return;
      case PickDownloadsFolderOutcome.invalid:
        showTransientNoticeOn(messenger, '请选择「下载」里的文件夹');
        return;
      case PickDownloadsFolderOutcome.unsupported:
        showTransientNoticeOn(messenger, '这个系统不能选择保存文件夹');
        return;
      case PickDownloadsFolderOutcome.failed:
        showTransientNoticeOn(
          messenger,
          '选择文件夹失败：${choice.reason ?? '未知原因'}',
        );
        return;
      case PickDownloadsFolderOutcome.picked:
        await widget.controller
            .setReceivedSubdirectory(choice.subdirectory ?? '');
    }
  }

  /// 「文件保存位置」 → 打开文件夹: hand the **current** folder to the platform.
  ///
  /// **What this is not.** It is not an editor and it changes nothing — on
  /// Android `saveDirectory` is a temporary landing spot whose contents are
  /// published to the chosen folder under `Download` and then deleted (0.2.23
  /// removed the editor that pretended otherwise). It is the *destination* that
  /// gets opened, and since 0.2.29 that destination is user-configurable.
  ///
  /// **Every outcome is answered**, and the two dead ends end the same way: the
  /// readable folder path really goes to the clipboard, then the user is told.
  /// The clipboard is written with `await` **before** the message, because a
  /// toast that says 「路径已复制到剪贴板」 before anything was copied is a lie the
  /// user can catch by pasting — the same rule the attachment menu follows.
  ///
  /// [ViewInDownloadsOutcome.opened] stays silent: the folder the user just
  /// opened is its own confirmation.
  Future<void> _openDownloadsFolder(BuildContext context) async {
    final PlatformPorts platform = context.deps.platform;
    final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);
    final String subdirectory = _receivedSubdirectory;
    final ViewInDownloadsOutcome outcome =
        await platform.openDownloadsFolder(subdirectory: subdirectory);
    // The await can outlive this page (back button, module switch); writing to a
    // disposed messenger would throw.
    if (!mounted) {
      return;
    }
    switch (outcome) {
      case ViewInDownloadsOutcome.opened:
        return;
      case ViewInDownloadsOutcome.noApp:
      case ViewInDownloadsOutcome.noDirectory:
        await Clipboard.setData(
          ClipboardData(text: downloadsFolderPath(subdirectory)),
        );
        showTransientNoticeOn(
          messenger,
          '这个系统没有能打开文件夹的应用，路径已复制到剪贴板',
        );
      case ViewInDownloadsOutcome.unsupported:
      case ViewInDownloadsOutcome.failed:
        await Clipboard.setData(
          ClipboardData(text: downloadsFolderPath(subdirectory)),
        );
        showTransientNoticeOn(messenger, '打开文件夹失败，路径已复制到剪贴板');
    }
  }

  /// The alias editor, opened from the 本机名称 row.
  Future<void> _editAlias(BuildContext context) => _edit(
        context,
        title: '本机名称',
        controller: _aliasController,
        actionLabel: '保存名称',
        onSave: _saveAlias,
      );

  // 0.2.23 deleted `_editDirectory` (the phone's 更改位置 editor): a phone has no
  // editable save location. The receive directory is the app-private landing
  // spot and the published copy always goes to `Download/lanlink`, so the editor
  // could only ever lie. Desktop keeps its inline field + 更改位置 button, which
  // now take effect immediately (see `SettingsController.setSaveDirectory`).

  /// A small editor dialog. It holds the **same** controller and calls the
  /// **same** handler the inline desktop fields use, so the phone gains a row
  /// shape without a second way of writing settings.
  Future<void> _edit(
    BuildContext context, {
    required String title,
    required TextEditingController controller,
    required String actionLabel,
    required VoidCallback onSave,
  }) async {
    await showDialog<void>(
      context: context,
      builder: (BuildContext dialogContext) => AlertDialog(
        title: Text(title),
        content: SizedBox(
          width: 340,
          child: TextField(
            controller: controller,
            autofocus: true,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) {
              onSave();
              Navigator.of(dialogContext).pop();
            },
            // No local `border: OutlineInputBorder()`: the theme already draws
            // a radius-12 hairline box over `inputFill`, and the naked
            // constructor only overrode that with radius 4 + the default border
            // colour.
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('取消'),
          ),
          OverhopPressScale(
            child: FilledButton(
              onPressed: () {
                onSave();
                Navigator.of(dialogContext).pop();
              },
              child: Text(actionLabel),
            ),
          ),
        ],
      ),
    );
  }

  // ── desktop / compact: the two-column page (0.2.67) ────────────────────────
  //
  // The prototype's settings screen is three columns like the rest of the app
  // (rail | 偏好设置 | 外观与传输设置), so the shell hands the **whole** middle
  // + right area to this body and the split is drawn here: 288 dp of entry
  // cards, one seam, then the detail.
  //
  // **The entry cards really switch the detail** — they are not decoration.
  // The prototype's 传输与网络 row is inert (`cursor:default; opacity:.75`)
  // because it has no content behind it; ours does (本机 / 接收 / 保存位置 /
  // 手动设备), so it is a live card. That is the one place this file
  // deliberately leaves the prototype: an inert card next to a live one is the
  // "looks tappable, is not" shape docs/18 §8.2 rules out.
  //
  // **The 关于 card is a destination, not a switch** (0.2.74). It shows the same
  // `AboutBody` the phone's page shows, inside the detail column — no `push`,
  // so the rail and the middle column stay where they are.

  Widget _twoColumnBody(BuildContext context, String? error) {
    final ThemeData theme = Theme.of(context);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        SizedBox(width: kSettingsEntryWidth, child: _entryColumn(theme)),
        Container(width: kPaneSeam, color: paneSeamColor(theme)),
        Expanded(child: _detailColumn(context, theme, error)),
      ],
    );
  }

  /// 标题「偏好设置」 + the three entry cards, on the list-pane surface.
  ///
  /// The refused-upload notice rides at the very top, exactly where `ListPane`
  /// draws it: an inbound transfer we turned away while the user was on the
  /// settings page must not disappear just because this module draws its own
  /// columns instead of a list pane.
  Widget _entryColumn(ThemeData theme) {
    final UploadRejected? rejected = widget.home.transferNotice;
    return ColoredBox(
      color: surfaceList(theme),
      child: Column(
        children: <Widget>[
          if (rejected != null)
            NoticeBanner(
              message: transferRejectedText(rejected),
              onDismiss: widget.home.clearTransferNotice,
            ),
          SizedBox(
            height: kPaneHeaderHeight,
            child: Padding(
              padding: const EdgeInsets.only(left: 16, right: 12),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  '偏好设置',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  // 15 / w600 / -0.2 — the same head the other two columns
                  // draw, so one horizontal rule reads across the window.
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
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(10, 10, 10, 16),
              children: <Widget>[
                _entryCard(
                  theme,
                  group: _SettingsGroup.appearance,
                  icon: Icons.brightness_6_outlined,
                  title: '外观与动效',
                  subtitle: '主题模式与强调色',
                ),
                const SizedBox(height: 8),
                _entryCard(
                  theme,
                  group: _SettingsGroup.transfer,
                  icon: Icons.shield_outlined,
                  title: '传输与网络',
                  subtitle: _transferCardSubtitle,
                ),
                const SizedBox(height: 8),
                // 关于 — the third card (0.2.74). It carries the version as its
                // subtitle for the same reason the phone's 关于我们 row does:
                // there is no update server, so a 「检查更新」 row could only ever
                // be decorative (docs/18 §8.2), and the number still deserves to
                // be visible without opening anything.
                _entryCard(
                  theme,
                  group: _SettingsGroup.about,
                  icon: Icons.info_outline,
                  title: '关于',
                  subtitle: '版本 $kAppVersion',
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// 「端口 49494 · 组播 224.0.0.168」 — the **live** port, the documented
  /// group. Reading the port off the discovery status keeps the sentence true
  /// when a future build picks a different one; the group has no runtime source
  /// this layer may import, so it is the same printed-copy rule `about_page`
  /// uses for the port.
  String get _transferCardSubtitle {
    final int? port = widget.home.discoveryStatus.selfPort;
    return '端口 ${port ?? 49494} · 组播 $kSettingsMulticastGroup';
  }

  /// One entry card: 1px squircle outline at every state (they read as two
  /// cards, not as a list), the selected one adding the row-selection bar and
  /// the card fill — the exact language `device_row.dart` uses for a selected
  /// wide row, so the settings column cannot look like a different app.
  Widget _entryCard(
    ThemeData theme, {
    required _SettingsGroup group,
    required IconData icon,
    required String title,
    required String subtitle,
  }) {
    final bool selected = _group == group;
    return OverhopPressScale(
      pressedScale: 0.985,
      child: Material(
        // Transparent: the ink must paint **above** the pane's own surface.
        type: MaterialType.transparency,
        child: InkWell(
          key: ValueKey<String>('settings-entry-${group.name}'),
          customBorder: overhopSquircleShape(kRadiusCard),
          onTap: () {
            if (_group != group) {
              setState(() => _group = group);
            }
          },
          child: AnimatedContainer(
            duration: kMotionBase,
            curve: kCurveOutExpo,
            decoration: ShapeDecoration(
              color: selected ? cardSurface(theme) : Colors.transparent,
              shape: overhopSquircleShape(
                kRadiusCard,
                side: selected
                    ? BorderSide(color: dividerColor(theme), width: 1)
                    : BorderSide.none,
              ),
            ),
          child: Stack(
            children: <Widget>[
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 12, 12, 12),
                child: Row(
                  children: <Widget>[
                    Container(
                      width: 32,
                      height: 32,
                      decoration: ShapeDecoration(
                        color: selected
                            ? theme.colorScheme.primary.withValues(alpha: 0.12)
                            : theme.colorScheme.surfaceContainer,
                        shape: overhopSquircleShape(10),
                      ),
                      child: Icon(
                        icon,
                        size: 17,
                        color: selected
                            ? theme.colorScheme.primary
                            : theme.colorScheme.onSurfaceVariant,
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
                              fontSize: 13.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            subtitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              if (selected)
                Positioned(
                  left: 0,
                  top: 12,
                  bottom: 12,
                  child: Container(
                    // The only selection bar in the tree — the tests read
                    // "which card is selected" off this key.
                    key: const ValueKey<String>('settings-entry-bar'),
                    width: kSelectionBarWidth,
                    decoration: BoxDecoration(
                      color: theme.colorScheme.primary,
                      borderRadius: BorderRadius.circular(99),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    ),
    );
  }

  /// The detail column: the same head geometry as a conversation detail, then
  /// a **600 dp reading column** centred on the page (Overhop spec §3).
  Widget _detailColumn(BuildContext context, ThemeData theme, String? error) =>
      ColoredBox(
        color: paneSurface(theme),
        child: Column(
          children: <Widget>[
            _detailHeader(theme),
            Divider(height: 1, thickness: 1, color: dividerColor(theme)),
            if (error != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 16, 24, 0),
                child: ErrorBanner(
                  message: error,
                  onRetry: widget.controller.clearError,
                  retryLabel: '知道了',
                ),
              ),
            Expanded(
              child: SingleChildScrollView(
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 600),
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(24, 20, 24, 28),
                      child: FadeIn(
                        key: ValueKey<String>('settings-group-${_group.name}'),
                        child: _groupBody(context, theme),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      );

  /// The right pane's head: which card this is, then one line saying what it
  /// covers.
  ///
  /// **The pair follows the selected card** (0.2.74). It used to be a fixed
  /// 「外观与传输设置」 + the Overhop-style sentence, which stopped being true the
  /// moment the detail could show 关于 — a head that names the wrong group is
  /// worse than no head.
  ///
  /// **The 关于 subtitle is the version, not the slogan.** The slogan is painted
  /// by `AboutBody` 72 dp below this line, so stating it twice would waste the
  /// one line the head has; 「版本 …」 is the fact the head can add — the number a
  /// user reads off when they report a problem — and it is `kAppVersion`, the
  /// same single constant the body and the entry card use.
  Widget _detailHeader(ThemeData theme) {
    final (String title, String subtitle) = switch (_group) {
      _SettingsGroup.appearance => (
          '外观与动效',
          '调整明暗主题与界面强调色',
        ),
      _SettingsGroup.transfer => (
          '传输与网络',
          '设备名称、接收开关、保存位置与手动连接',
        ),
      _SettingsGroup.about => ('关于', '版本 $kAppVersion'),
    };
    return SizedBox(
      // Keyed so a test can say "the head says 关于" without catching the entry
      // card of the same name in the middle column.
      key: const ValueKey<String>('settings-detail-header'),
      height: kPaneHeaderHeight,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24),
        child: Align(
          alignment: Alignment.centerLeft,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.titleMedium?.copyWith(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                  letterSpacing: -0.2,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                subtitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// The group(s) the selected entry card owns.
  Widget _groupBody(BuildContext context, ThemeData theme) => switch (_group) {
        _SettingsGroup.appearance => _appearanceGroups(context, theme),
        _SettingsGroup.transfer => _transferGroups(context, theme),
        // The very content the phone's `AboutPage` draws, in place: one body,
        // two hosts, so the desktop copy cannot drift from the phone's.
        _SettingsGroup.about => const AboutBody(),
      };

  // ── 外观与动效 → 视觉与主题 ─────────────────────────────────────────────────

  Widget _appearanceGroups(BuildContext context, ThemeData theme) {
    // `AppearanceScope.of` subscribes this body to the controller (it is an
    // `InheritedNotifier`), so a tap on a segment / a dot rebuilds these rows —
    // no second listener needed.
    final AppearanceController appearance = AppearanceScope.of(context);
    return OverhopGroup(
      title: '视觉与主题',
      children: <Widget>[
        _row(
          theme,
          title: '外观模式',
          desc: '跟随系统，或在浅色与深色之间切换',
          trailing: OverhopSegmented<ThemeMode>(
            value: appearance.themeMode,
            // **Three, not the prototype's two.** 跟随系统 is a capability we
            // already ship (`theme_mode_test.dart` pins it); dropping it to
            // match the mock would be a regression dressed as parity.
            options: const <(ThemeMode, String)>[
              (ThemeMode.system, '系统'),
              (ThemeMode.light, '浅色'),
              (ThemeMode.dark, '深色'),
            ],
            onChanged: appearance.setThemeMode,
          ),
        ),
        _row(
          theme,
          title: '主题强调色',
          desc: '全界面仅保留一种品牌强调色，降低视觉噪音',
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              for (final OverhopAccent preset in OverhopAccent.values)
                Padding(
                  padding: const EdgeInsets.only(left: 8),
                  child: _accentDot(theme, appearance, preset),
                ),
            ],
          ),
        ),
        // ★ 动效演示倍速 is **deliberately absent**. The prototype's switch slows
        // every animation so the squircles / progress / spring can be watched
        // frame by frame; nothing in this app scales a duration yet (the
        // `--motion-scale` the spec mentions was never implemented), so the row
        // would be a switch that moves and changes nothing — the one shape this
        // file keeps deleting (docs/18 §8.2). It comes back the day a global
        // motion factor exists.
      ],
    );
  }

  /// One 22 dp accent dot with the prototype's **double ring** when selected:
  /// a 2 dp ring in the preset's own colour, a 1 dp gap, then the filled dot.
  Widget _accentDot(
    ThemeData theme,
    AppearanceController appearance,
    OverhopAccent preset,
  ) {
    final bool selected = appearance.accent == preset;
    return Tooltip(
      message: preset.label,
      child: OverhopPressScale(
        child: GestureDetector(
          key: ValueKey<String>('settings-accent-${preset.name}'),
          behavior: HitTestBehavior.opaque,
          // The **real** controller, so the whole app re-seeds its colour —
          // this is the Overhop selling point, not a local preview.
          onTap: () => appearance.setAccent(preset),
          child: SizedBox(
            width: 32,
            height: 32,
            child: Center(
              child: AnimatedContainer(
                duration: kMotionBase,
                curve: kCurveSpring,
                width: 30,
                height: 30,
                padding: const EdgeInsets.all(3),
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: selected ? preset.color : Colors.transparent,
                    width: 2,
                  ),
                ),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: preset.color,
                    border: selected
                        ? Border.all(color: cardSurface(theme), width: 2)
                        : null,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  // ── 传输与网络 → 本机 + 传输行为 + every legacy desktop row ─────────────────

  Widget _transferGroups(BuildContext context, ThemeData theme) {
    final AppSettings? settings = widget.controller.settings.valueOrNull;
    final List<ManualPeerTarget> peers =
        settings?.manualPeers ?? const <ManualPeerTarget>[];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        // 本机 first: "which machine is this" is the question the row under it
        // answers, and the alias field keeps its 0-based position for the tests
        // that type into it.
        OverhopGroup(
          title: '本机',
          children: <Widget>[
            _localInfoRow(theme),
            _aliasCell(theme),
          ],
        ),
        const SizedBox(height: 20),
        OverhopGroup(
          title: '传输行为',
          children: <Widget>[
            _row(
              theme,
              // **「接收模式」, not the prototype's 「自动接收局域网文件」**
              // (docs/18 §3.5): the two are different questions — ours means
              // "receive at all", Flix's means "skip the confirmation" — and
              // this one switch is the only place receiving can be turned off.
              // One name on both platforms is what keeps the promise checkable.
              title: '接收模式',
              desc: '关闭后将直接拒收来件，并在左栏显示中性提示',
              // The **same** source of truth as the phone's AcceptToggle
              // (`SettingsController.accepting`, docs/18 §3.5): this is the only
              // switch on the desktop page, so it cannot disagree with itself.
              trailing: OverhopSwitch(
                value: widget.controller.accepting,
                // Honest while unloaded: disabled rather than clickable-but-inert.
                onChanged: widget.controller.ready
                    ? (bool value) =>
                        unawaited(widget.controller.setAccepting(value))
                    : null,
              ),
            ),
            _savePathCell(theme),
          ],
        ),
        if (_presenceGroup(context, theme) case final Widget presenceGroup) ...<Widget>[
          const SizedBox(height: 20),
          presenceGroup,
        ],
        const SizedBox(height: 20),
        // 手动添加的设备 (0.2.54) — always drawn (0.2.56): the add row inside it
        // is the only durable door into the feature once the device list has a
        // row in it, and the `n / 8` count lives here too.
        OverhopGroup(
          title: kManualPeerListTitle,
          children: <Widget>[
            for (final ManualPeerTarget target in peers)
              _manualPeerRow(theme, target),
            _manualPeerAddRow(theme, peers.length),
          ],
        ),
        // ★ **No 关于 group here any more (0.2.74).** 关于 is the middle column's
        // third card, so this would be a second door to one destination — and it
        // was the door that covered all three columns. See `_SettingsGroup.about`.
        // ★ **No 退出软件 here.** Quitting the app from a settings card is a
        // phone affordance (docs/18 §3.5, and `about_page_test` guards the other
        // direction: a desktop settings page must not grow that row) — the
        // desktop closes its own window.
      ],
    );
  }

  /// The 「后台与通知」 settings section, rendered only on platforms that expose
  /// system tray or background notification controls.
  Widget? _presenceGroup(BuildContext context, ThemeData theme) {
    final SystemPresencePort presence = context.deps.systemPresence;
    if (!presence.supportsTray && !presence.supportsBackgroundNotifications) {
      return null;
    }
    return OverhopGroup(
      title: '后台与通知',
      children: <Widget>[
        if (presence.supportsTray)
          _row(
            theme,
            title: '关闭窗口时最小化到托盘',
            desc: '点击关闭按钮时留在右下角托盘继续收发文件',
            trailing: OverhopSwitch(
              key: const ValueKey<String>('settings-close-to-tray'),
              value: widget.controller.closeToTray,
              onChanged: widget.controller.ready
                  ? (bool value) =>
                      unawaited(widget.controller.setCloseToTray(value))
                  : null,
            ),
          ),
        if (presence.supportsBackgroundNotifications)
          _row(
            theme,
            title: '后台收到消息时通知',
            desc: '应用在后台时弹出系统通知，点击直达对应会话',
            trailing: OverhopSwitch(
              key: const ValueKey<String>('settings-notify-background-receive'),
              value: widget.controller.notifyOnBackgroundReceive,
              onChanged: widget.controller.ready
                  ? (bool value) => unawaited(
                        widget.controller.setNotifyOnBackgroundReceive(value),
                      )
                  : null,
            ),
          ),
      ],
    );
  }

  /// One overhop row: label + grey description on the left, a control on the
  /// right, never under 56 dp tall so the card reads as a list of rows.
  Widget _row(
    ThemeData theme, {
    required String title,
    String? desc,
    required Widget trailing,
  }) =>
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 12, 12),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 32),
          child: Row(
            children: <Widget>[
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Text(
                      title,
                      style: theme.textTheme.bodyMedium
                          ?.copyWith(fontWeight: FontWeight.w500),
                    ),
                    if (desc != null) ...<Widget>[
                      const SizedBox(height: 2),
                      Text(
                        desc,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 12),
              trailing,
            ],
          ),
        ),
      );

  /// 「本机名称」 — the editor the desktop page has always had, as a row.
  ///
  /// ★ The name is a **caption above the field** (`_fieldCaption`), never a
  /// `labelText`. A label renders *on* the outline — half its glyphs inside the
  /// box, half outside — and because the theme fills the field with `inputFill`,
  /// the outlined label punches a hole in that fill, so the card's white showed
  /// through behind the text: 「灰框 + 白斑 + 灰 label」三色并置. Moving the word
  /// out of the decoration removes all three symptoms at once, and dropping the
  /// local `border: OutlineInputBorder()` lets the theme's radius 12 + hairline
  /// apply instead of a naked radius-4 black box.
  Widget _aliasCell(ThemeData theme) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            _fieldCaption(theme, '本机名称'),
            const SizedBox(height: 6),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Expanded(
                  child: TextField(
                    controller: _aliasController,
                    textInputAction: TextInputAction.done,
                    onSubmitted: (_) => _saveAlias(),
                    style: theme.textTheme.bodyMedium,
                    decoration: const InputDecoration(
                      hintText: '例如：书房的台式机',
                      helperText: '修改后立即生效，且不会改变本机指纹',
                      isDense: true,
                      contentPadding:
                          EdgeInsets.symmetric(horizontal: 12, vertical: 11),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                OverhopPressScale(
                  child: FilledButton(
                    onPressed: _saveAlias,
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(0, 42),
                    ),
                    child: const Text('保存名称'),
                  ),
                ),
              ],
            ),
          ],
        ),
      );

  /// The one small title a fielded row gets, above the box.
  ///
  /// 12.5px in `onSurfaceVariant` + 6dp of air: small and muted enough to read as
  /// the field's *name* (it is not a section header — those are `bodyMedium`
  /// w500), yet a real line of text, not a 45°-tilted hint.
  Widget _fieldCaption(ThemeData theme, String text) => Text(
        text,
        style: theme.textTheme.bodySmall?.copyWith(
          fontSize: 12.5,
          color: theme.colorScheme.onSurfaceVariant,
        ),
      );

  /// 「保存位置」 — the prototype's row (label + pill) with the desktop's **real
  /// editor** inside it: a desktop cannot use the Android folder chooser, so the
  /// path stays typeable and 更改位置 applies it immediately
  /// (`SettingsController.setSaveDirectory`).
  ///
  /// ★ One name, and it lives *above* the box. The cell used to say 「保存路径」 in
  /// the title and 「保存位置」 on the field's `labelText` — two names for one row
  /// — and the label itself was the thing bleeding out of the frame (see
  /// `_aliasCell`). The title keeps the name the rest of the app uses
  /// (「保存位置没有改」 in `SettingsController`, and `find.text('保存位置')` in
  /// five desktop tests), the field keeps none.
  ///
  /// ★ No 「下载 / lanlink」 line here. That string is the **phone's** published
  /// destination (`uploadsFolderLabel` of the Android receiver), and printing it
  /// on a desktop is a lie about where the files go — `save_location_test` and
  /// `settings_save_folder_test` both guard exactly that. The path in the field
  /// *is* the answer on this platform.
  Widget _savePathCell(ThemeData theme) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Row(
              children: <Widget>[
                Expanded(
                  child: _fieldCaption(theme, '保存位置'),
                ),
                _pillTag(theme, '局域网直连 · 零中转'),
              ],
            ),
            const SizedBox(height: 6),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Expanded(
                  child: TextField(
                    controller: _directoryController,
                    textInputAction: TextInputAction.done,
                    onSubmitted: (_) => _saveDirectory(),
                    style: theme.textTheme.bodySmall,
                    decoration: const InputDecoration(
                      hintText: '例如：D:\\收到文件',
                      helperText: '接收到的文件会保存到这个目录，改完立即生效',
                      isDense: true,
                      contentPadding:
                          EdgeInsets.symmetric(horizontal: 12, vertical: 12),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                OverhopPressScale(
                  child: FilledButton(
                    onPressed: _saveDirectory,
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(0, 42),
                    ),
                    child: const Text('更改位置'),
                  ),
                ),
              ],
            ),
          ],
        ),
      );

  /// A small brand-tinted tag — the prototype's `pill-tag`.
  Widget _pillTag(ThemeData theme, String text) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: ShapeDecoration(
          color: theme.colorScheme.primary.withValues(alpha: 0.10),
          shape: overhopSquircleShape(8),
        ),
        child: Text(
          text,
          style: theme.textTheme.labelSmall?.copyWith(
            color: theme.colorScheme.primary,
            fontWeight: FontWeight.w500,
          ),
        ),
      );
}
