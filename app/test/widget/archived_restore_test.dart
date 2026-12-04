/// Widget tests for **restoring** an archived conversation (0.2.75).
///
/// The 已归档 page used to be read-only — its rows had no `onTap` and its copy
/// said "不支持恢复或删除" — so a misfired 归档 was unrecoverable from the UI.
/// These two tests are the acceptance pair for the fix, both driven through
/// `ShellPage` with fakes (the E5 scenario: one archived thread, `Eve (old)`):
///
/// 1. **the whole chain**, not just the row: pressing `恢复到列表` removes the row
///    from 已归档 *and* the thread is back in the conversations list
///    (`HomeController.cards` re-read on `ConversationsChanged`). A "row deleted
///    from this page" implementation would pass half of this and fail the rest;
/// 2. **the copy tells the truth**: both places that used to claim restoring is
///    impossible now say it is possible — the page's note and the right pane's
///    placeholder. Copy is the deliverable here, so it is asserted verbatim.
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lanlink_app/data/fake/scenarios.dart';
import 'package:lanlink_app/ui/shell/shell_module.dart';

import '../support/pump_app.dart';

void main() {
  testWidgets(
      '恢复到列表: the row leaves 已归档 and the thread returns to the '
      'conversations list', (WidgetTester tester) async {
    final FakeBackend backend = Scenarios.e5PeerReinstalled();
    addTearDown(backend.dispose);

    await pumpShell(
      tester,
      backend: backend,
      initialModule: ShellModule.archived,
      settle: true,
    );

    // The archived thread is on 已归档, and it is the only one.
    expect(find.text('Eve (old)'), findsOneWidget);
    expect(find.text('还没有归档的会话'), findsNothing);

    await tester.tap(find.text('恢复到列表'));
    await tester.pumpAndSettle();

    // ① the row is gone from this page, and the empty copy takes over…
    expect(find.text('Eve (old)'), findsNothing);
    expect(find.text('还没有归档的会话'), findsOneWidget);
    expect(find.text('恢复到列表'), findsNothing);

    // ② …and the thread really is in the conversations list again. This is the
    // half that proves the restore reached the middle pane's source
    // (`HomeController.cards` ← `repo.conversations()`), not just this page.
    await tester.tap(find.byTooltip('会话'));
    await tester.pumpAndSettle();
    expect(find.text('Eve (old)'), findsOneWidget,
        reason: 'the restored thread is back on the conversations list');
  });

  testWidgets('neither the 已归档 note nor the right pane claims restore is '
      'impossible', (WidgetTester tester) async {
    final FakeBackend backend = Scenarios.e5PeerReinstalled();
    addTearDown(backend.dispose);

    await pumpShell(
      tester,
      backend: backend,
      initialModule: ShellModule.archived,
      settle: true,
    );

    expect(
      find.text('以下会话已归档，历史不会被删除。点「恢复到列表」可把它放回会话列表。'),
      findsOneWidget,
      reason: 'the page states that restoring is possible',
    );
    // The lie that was there before must not come back.
    expect(find.textContaining('仅作查看'), findsNothing);
    expect(find.textContaining('不支持恢复'), findsNothing);

    // The right pane's placeholder carries the same claim, but the archived
    // module **never mounts `DetailPane`** (`shell_page.detailPaneFor` merges the
    // two columns into one list), so it cannot be reached from the tree. Reading
    // the source is the only way to hold that copy to the same standard — the
    // precedent is `feishu_selection_judges_test.dart`, which does exactly this
    // for `lib/ui/theme.dart`.
    final String pane = File('lib/ui/shell/detail_pane.dart').readAsStringSync();
    expect(pane, contains('恢复到列表'));
    expect(pane, isNot(contains('不支持恢复或删除')));
  });
}
