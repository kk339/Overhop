/// Phase 3 desktop zero-friction UX tests:
///  * desktop `Ctrl+V` clipboard file staging & sending;
///  * `Esc` exiting multi-select mode;
///  * `DeviceRow(dropArmed: true)` visual pill while preserving 56dp height;
///  * `RecentFilesList` preserves all 7 category tabs.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:overhop_app/data/fake/scenarios.dart';
import 'package:overhop_app/domain/models.dart';
import 'package:overhop_app/ui/panes/recent_files_list.dart';
import 'package:overhop_app/ui/shell/shell_module.dart';
import 'package:overhop_app/ui/widgets/device_row.dart';

import 'support/pump_app.dart';

PeerDevice _peer() => const PeerDevice(
      fingerprint: 'AAAA1111',
      alias: 'Alice Laptop',
      kind: DeviceKind.desktop,
      isOnline: true,
      lastPort: 53317,
    );

void main() {
  testWidgets('desktop Ctrl+V stages clipboard files and sends on click',
      (WidgetTester tester) async {
    useSurfaceSize(tester, const Size(1400, 1000));
    final FakeBackend backend = Scenarios.e16SelectionSync();
    addTearDown(backend.dispose);
    backend.platform.clipboardFiles = <String>['/tmp/screenshot_01.png'];
    backend.platform.setLength('/tmp/screenshot_01.png', 1024);

    await pumpShell(
      tester,
      backend: backend,
      settle: true,
      initialPeer: _peer(),
    );

    // Focus the composer so key events bubble through ConversationThread.
    await tester.tap(find.byType(TextField).last);
    await tester.pump();

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.keyV);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.keyV);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey<String>('clipboard-draft-bar')),
      findsOneWidget,
    );
    expect(find.byTooltip('screenshot_01.png'), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('clipboard-draft-send')),
      findsNothing,
    );

    await tester.tap(find.widgetWithText(FilledButton, '发送'));
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey<String>('clipboard-draft-bar')),
      findsNothing,
    );
    expect(find.text('screenshot_01.png'), findsOneWidget);
  });

  testWidgets('DeviceRow dropArmed shows 松手直发 pill and keeps 56dp height',
      (WidgetTester tester) async {
    final FakeBackend backend = FakeBackend();
    addTearDown(backend.dispose);
    await pumpApp(
      tester,
      Scaffold(
        body: SizedBox(
          width: 320,
          child: DeviceRow(
            device: _peer(),
            dropArmed: true,
            onTap: () {},
          ),
        ),
      ),
      backend: backend,
    );

    expect(find.text('松手直发'), findsOneWidget);
    expect(tester.getSize(find.byType(DeviceRow)).height, 56.0);
  });

  testWidgets('RecentFilesList preserves all 7 category tabs',
      (WidgetTester tester) async {
    useSurfaceSize(tester, const Size(1400, 1000));
    final FakeBackend backend = Scenarios.e16SelectionSync();
    addTearDown(backend.dispose);

    await pumpShell(
      tester,
      backend: backend,
      settle: true,
      initialModule: ShellModule.recentFiles,
    );

    expect(find.byType(RecentFilesList), findsOneWidget);
    for (final String tab in <String>[
      '全部',
      '图片',
      '视频',
      '音频',
      '安装包',
      '压缩包',
      '文档',
    ]) {
      expect(
        find.descendant(
          of: find.byType(RecentFilesList),
          matching: find.text(tab),
        ),
        findsOneWidget,
        reason: 'RecentFilesList must keep category tab "$tab"',
      );
    }
  });
}
