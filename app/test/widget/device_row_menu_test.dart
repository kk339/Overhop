/// 中栏设备行的**右键菜单**（0.2.75）。
///
/// 用户报告的形状：会话列表里点一行可以切过去，但想「把这个会话收起来」只能
/// 先进会话、再去右栏顶栏的 ⋮ 里找「归档会话」——**行本身**没有任何入口。
/// 本文件钉三件事：
///
/// 1. 桌面右键设备行弹出菜单，菜单里有且只有「归档会话」；点它之后，那一行
///    **从会话列表消失**，会话进入「已归档」（归档不是删除，历史还在）；
/// 2. 在线 / 离线**分组**那条渲染分支（`ListView(children:)`，不是
///    `ListView.builder`）同样接上了右键——两处返回的是同一个菜单；
/// 3. 只有设备、没有会话的行，菜单项是**灰的**而不是隐藏的：一个点了没反应的
///    入口比一个灰入口更糟（docs/18 §8.2 的「可点但无效」）。
///
/// 手机端**故意没有**右键 / 长按：触屏没有右键键，长按又会和行本身的点选抢手势，
/// 而「归档会话」在手机的 ⋮ 里本来就有。这条由 `device_row.dart` 的
/// `onSecondaryTapDown == null ⇒ 不插 GestureDetector` 保证，卡片的 widget 树
/// 一个节点都没变（`phone_card_test.dart` 继续钉它的几何）。
library;

import 'package:flutter/gestures.dart'
    show PointerDeviceKind, kSecondaryMouseButton;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:overhop_app/domain/models.dart';
import 'package:overhop_app/ui/widgets/device_row.dart';

import '../support/fakes.dart';
import '../support/pump_app.dart';

/// 一个右击（次要键按下 + 抬起）落在 [at]，然后等菜单动画走完。
///
/// `TestGesture` + `kind: PointerDeviceKind.mouse` + `buttons:
/// kSecondaryMouseButton` 是 Flutter 测试里唯一能模拟「右键」的组合：`tapAt`
/// 只发主键，`sendKeyEvent` 发的是键盘。
Future<void> _rightClickAt(WidgetTester tester, Offset at) async {
  final TestGesture gesture = await tester.startGesture(
    at,
    kind: PointerDeviceKind.mouse,
    buttons: kSecondaryMouseButton,
  );
  await gesture.up();
  await tester.pumpAndSettle();
}

/// 打开菜单里「归档会话」那一行的 `InkWell`（`fast_menu.dart` 用
/// `ValueKey('fast-menu-<value>')` 给每一行打了键）。
Finder _archiveItem() => find.byKey(const ValueKey<String>('fast-menu-archive'));

/// 「归档会话」这一行是否可以点（`enabled: false` ⇒ `onTap == null`）。
bool _archiveEnabled(WidgetTester tester) =>
    tester.widget<InkWell>(_archiveItem()).onTap != null;

/// 关掉当前打开的菜单：点菜单外面的**遮罩**（`showFastMenu` 的
/// `barrierDismissible`），坐标取屏幕左上角，那里既不在菜单上也不在任何控件上。
Future<void> _dismissMenu(WidgetTester tester) async {
  await tester.tapAt(const Offset(4, 4));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
      '桌面 800×600：右键设备行 → 「归档会话」→ 该行离开会话列表，'
      '会话进「已归档」而不是被删掉', (WidgetTester tester) async {
    useSurfaceSize(tester, const Size(800, 600));
    final FakeBackend backend = FakeBackend();
    addTearDown(backend.dispose);

    // 这台设备**只有会话**：没有存过的设备行、也不在线。于是中栏这一行就是那个
    // 会话本身，归档之后它应当整行消失（`mergeDeviceCards` 的卡片来自会话）。
    // 反过来，一台「还认识 / 还在线」的设备归档后仍留在列表里——那是设备列表的
    // 本意（设备还在，只是这个会话被收起了），不是本测试要断言的东西。
    backend.repo.addConversation(
      id: 'c-1',
      deviceFingerprint: 'AAAA1111',
      lastMessageAt: fixedEpoch,
      lastPreview: 'report.pdf',
    );

    await pumpShell(tester, backend: backend, settle: true);
    expect(find.byType(DeviceRow), findsOneWidget,
        reason: '夹具里恰好一条会话，也就是恰好一行');
    expect(find.text('归档会话'), findsNothing,
        reason: '菜单是右键之后才出现的，不是常驻的');

    // ★ 右键落在行上（鼠标次要键 —— 触屏世界没有这个动作）。
    await _rightClickAt(tester, tester.getCenter(find.byType(DeviceRow)));

    expect(_archiveItem(), findsOneWidget, reason: '右键必须弹出菜单');
    expect(find.text('归档会话'), findsOneWidget,
        reason: '名字要和右栏 ⋮ 里那个**一模一样**：同一个动作不能有两个名字');
    expect(_archiveEnabled(tester), isTrue,
        reason: '这一行有活会话，归档是能做的');

    await tester.tap(find.text('归档会话'));
    await tester.pumpAndSettle();

    expect(find.byType(DeviceRow), findsNothing,
        reason: '归档之后这一行必须从会话列表消失');
    expect(find.text('归档会话'), findsNothing, reason: '菜单已经关掉');

    // 归档 ≠ 删除：会话还在仓库里，只是 `isArchived`。
    final List<Conversation> all =
        backend.repo.conversations(includeArchived: true);
    expect(all, hasLength(1), reason: '历史不能被删掉——归档是可撤销的');
    expect(all.single.isArchived, isTrue, reason: '它进的是「已归档」');
    expect(all.single.id, 'c-1');
    expect(backend.repo.conversations(), isEmpty,
        reason: '活跃会话列表里不再有它');
  });

  testWidgets(
      '在线 / 离线分组那条分支也接了右键（不是只有不分组的 builder 分支）',
      (WidgetTester tester) async {
    useSurfaceSize(tester, const Size(800, 600));
    final FakeBackend backend = FakeBackend(
      devices: <PeerDevice>[
        const PeerDevice(
          fingerprint: 'AAAA1111',
          alias: 'Alice Laptop',
          kind: DeviceKind.desktop,
          isOnline: true,
          lastPort: 53317,
        ),
        const PeerDevice(
          fingerprint: 'BBBB2222',
          alias: 'Bob Phone',
          kind: DeviceKind.mobile,
          lastPort: 53317,
        ),
      ],
      online: <DiscoveredPeer>[
        DiscoveredPeer(
          fingerprint: 'AAAA1111',
          alias: 'Alice Laptop',
          kind: DeviceKind.desktop,
          address: '192.168.1.10',
          port: 53317,
          isOnline: true,
          lastSeen: fixedEpoch,
        ),
      ],
    );
    addTearDown(backend.dispose);
    // 一在线一离线 ⇒ 中栏走「分组头」那条分支（`ListView(children: rows)`），
    // 而它和上面那条 `ListView.builder` 是**两处**调用点，必须各接一次。
    backend.repo.addConversation(
      id: 'c-bob',
      deviceFingerprint: 'BBBB2222',
      lastMessageAt: fixedEpoch,
      lastPreview: 'notes.txt',
    );

    await pumpShell(tester, backend: backend, settle: true);
    expect(find.byType(DeviceRow), findsNWidgets(2));
    expect(find.text('在线设备  1'), findsOneWidget,
        reason: '分组头在，说明走的确实是分组分支');

    await _rightClickAt(
        tester, tester.getCenter(find.widgetWithText(DeviceRow, 'Bob Phone')));

    expect(find.text('归档会话'), findsOneWidget);
    expect(_archiveEnabled(tester), isTrue);

    await tester.tap(find.text('归档会话'));
    await tester.pumpAndSettle();

    // 这台离线设备仅有的会话被归档后，应当从首页离线列表隐藏（移入「已归档」），
    // 在线设备 Alice Laptop 保持留在列表中；会话本身保留在仓库里且标记已归档。
    expect(find.widgetWithText(DeviceRow, 'Bob Phone'), findsNothing,
        reason: '离线设备仅剩已归档会话时应从首页离线列表隐藏');
    expect(find.widgetWithText(DeviceRow, 'Alice Laptop'), findsOneWidget);
    expect(find.textContaining('notes.txt'), findsNothing,
        reason: '会话的预览不该再挂在首页上');
    expect(
        backend.repo
            .conversations(includeArchived: true)
            .single
            .isArchived,
        isTrue);
  });

  testWidgets('没有会话的设备行：菜单项是灰的（可点但无效是更糟的形状）',
      (WidgetTester tester) async {
    useSurfaceSize(tester, const Size(800, 600));
    // 只认识这台设备，从未传过东西 ⇒ `conversationId == null`。
    final FakeBackend backend = FakeBackend.peerOffline();
    addTearDown(backend.dispose);

    await pumpShell(tester, backend: backend, settle: true);
    expect(find.byType(DeviceRow), findsOneWidget);

    await _rightClickAt(
        tester, tester.getCenter(find.widgetWithText(DeviceRow, 'Eve Phone')));

    expect(find.text('归档会话'), findsOneWidget,
        reason: '菜单照开——藏起这一行会让用户以为右键坏了');
    expect(_archiveEnabled(tester), isFalse,
        reason: '没有会话可归档，这一项必须是灰的（enabled: false ⇒ onTap null）');

    await _dismissMenu(tester);
    expect(find.text('归档会话'), findsNothing);
    expect(find.byType(DeviceRow), findsOneWidget,
        reason: '点了灰项 / 关了菜单，设备行都不该动');
  });
}
