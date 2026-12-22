/// Widget tests for the **two-column** settings page (0.2.67).
///
/// The desktop settings module is 中栏 288（偏好设置 + 三张入口卡：外观与动效 /
/// 传输与网络 / 关于）+ 右栏详情, not one long list. Three properties matter
/// enough to guard on their own:
///
/// 1. **Which card opens first.** 原型 selects 「外观与动效」 because its
///    「传输与网络」 is an empty placeholder; ours is the opposite — that card
///    holds 接收开关 / 本机名称 / 保存路径, i.e. the high-frequency rows and the
///    desktop's *only* way to turn receiving off. Selecting it is a product
///    decision, so it is pinned here (a later "tidy-up" that flips the default
///    back would otherwise be invisible).
/// 2. **The accent dots really re-colour the app.** Until now the Overhop selling
///    point — one brand accent, switched from 设置 — had **zero** coverage: a
///    dot that did nothing but paint itself would have stayed green.
/// 3. **关于 is a card, not a pushed page** (0.2.74). It used to be a row at the
///    bottom of 传输与网络 that covered all three columns. The third-card
///    assertion below states both halves: there are exactly three cards and the
///    content lands in the right pane.
///
/// Behavioural assertions only (what the user sees), no private state.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:overhop_app/app.dart';
import 'package:overhop_app/app_info.dart';
import 'package:overhop_app/data/fake/fake_backend.dart';
import 'package:overhop_app/ui/about_page.dart';
import 'package:overhop_app/ui/appearance.dart';
import 'package:overhop_app/ui/shell/shell_module.dart';

import '../support/pump_app.dart';

/// The middle column's entry cards, by the key `_entryCard` publishes.
Finder _entryCard(String group) =>
    find.byKey(ValueKey<String>('settings-entry-$group'));

/// **Every** entry card, in drawing order — a predicate rather than three
/// `find.byKey` calls, because the count itself is the property under test.
///
/// The selection bar shares the `settings-entry-` prefix but is a `Container`,
/// not the card's `InkWell`, so it cannot be counted by mistake.
final Finder _entryCards = find.byWidgetPredicate(
  (Widget w) =>
      w is InkWell &&
      w.key is ValueKey<String> &&
      (w.key! as ValueKey<String>).value.startsWith('settings-entry-'),
);

/// The selection bar lives inside whichever card is selected (and only one card
/// can be selected, so the bar is unique in the tree).
Finder get _selectionBar =>
    find.byKey(const ValueKey<String>('settings-entry-bar'));

void main() {
  group('default card', () {
    testWidgets(
        '设置 opens on 「传输与网络」 — the card with the receive switch, the alias '
        'and the save path — and the first card really switches the detail',
        (WidgetTester tester) async {
      final FakeBackend backend = FakeBackend();
      addTearDown(backend.dispose);

      await pumpShell(
        tester,
        initialModule: ShellModule.settings,
        backend: backend,
        settle: true,
      );

      // All three cards exist…
      expect(_entryCard('appearance'), findsOneWidget);
      expect(_entryCard('transfer'), findsOneWidget);
      expect(_entryCard('about'), findsOneWidget);
      expect(find.text('偏好设置'), findsOneWidget);
      // …and the **transfer** one is selected: its bar rides inside it, and the
      // right pane is showing that card's groups.
      expect(
        find.descendant(of: _entryCard('transfer'), matching: _selectionBar),
        findsOneWidget,
        reason: '传输与网络 is the default card (see the doc at the top)',
      );
      expect(
        find.descendant(of: _entryCard('appearance'), matching: _selectionBar),
        findsNothing,
      );

      expect(find.text('接收模式'), findsOneWidget,
          reason:
              'the receive switch is the first thing this page owes a user');
      expect(find.text('本机名称'), findsOneWidget);
      expect(find.text('保存位置'), findsOneWidget);

      // The other card's content is not built at all — the detail shows one
      // group set, not both.
      expect(find.text('外观模式'), findsNothing);
      expect(find.text('主题强调色'), findsNothing);

      // The first card really switches the right pane.
      await tester.tap(_entryCard('appearance'));
      await tester.pumpAndSettle();

      expect(find.text('外观模式'), findsOneWidget);
      expect(find.text('主题强调色'), findsOneWidget);
      expect(find.text('接收模式'), findsNothing,
          reason: 'one card, one detail — the previous group is gone');
      expect(
        find.descendant(of: _entryCard('appearance'), matching: _selectionBar),
        findsOneWidget,
        reason: 'the selection bar follows the tap',
      );
      expect(
        find.descendant(of: _entryCard('transfer'), matching: _selectionBar),
        findsNothing,
      );
    });
  });

  group('the 关于 card (0.2.74)', () {
    testWidgets(
        '★ the entry column has exactly three cards, the third is 「关于」 with '
        '「版本 …」 as its subtitle, and it renders the About body in the right '
        'pane instead of pushing a page', (WidgetTester tester) async {
      final FakeBackend backend = FakeBackend();
      addTearDown(backend.dispose);

      // Wide + tall: the layout a desktop actually gets (`ShellLayout.wide`),
      // where the rail, the entry column and the detail all draw.
      useSurfaceSize(tester, const Size(1400, 1000));

      await pumpShell(
        tester,
        initialModule: ShellModule.settings,
        backend: backend,
        settle: true,
      );

      // 1) ★ Exactly three entry cards, drawn top to bottom as
      //    外观与动效 → 传输与网络 → 关于.
      expect(_entryCards, findsNWidgets(3),
          reason: 'the middle column is the whole settings map: one card more '
              'would be a setting nobody can name, one less a lost destination');
      final Finder appearanceCard = _entryCards.at(0);
      final Finder transferCard = _entryCards.at(1);
      final Finder aboutCard = _entryCards.at(2);
      // Identity, read off the keys — `Finder`s do not compare by what they
      // find, so naming each card's own key is the way to say "in this order".
      String cardKey(Finder card) =>
          (tester.widget<InkWell>(card).key! as ValueKey<String>).value;
      expect(<String>[
        cardKey(appearanceCard),
        cardKey(transferCard),
        cardKey(aboutCard),
      ], <String>[
        'settings-entry-appearance',
        'settings-entry-transfer',
        'settings-entry-about',
      ]);
      expect(tester.getTopLeft(appearanceCard).dy,
          lessThan(tester.getTopLeft(transferCard).dy));
      expect(tester.getTopLeft(transferCard).dy,
          lessThan(tester.getTopLeft(aboutCard).dy),
          reason: '关于 comes last — after 传输与网络, as the page reads');

      // 2) Its title and subtitle, from the single-sourced version constant.
      expect(find.descendant(of: aboutCard, matching: find.text('关于')),
          findsOneWidget);
      expect(
        find.descendant(of: aboutCard, matching: find.text('版本 $kAppVersion')),
        findsOneWidget,
        reason: 'the version is `kAppVersion`, not a hand-typed copy',
      );

      // 3) ★ Tapping it renders the content **in the right pane** — no route over
      //    the columns, which is what the old 「关于我们」 row did.
      await tester.tap(aboutCard);
      await tester.pumpAndSettle();

      expect(find.byType(AboutPage), findsNothing,
          reason: 'a pushed page would cover all three columns again');
      expect(find.byType(AboutBody), findsOneWidget);
      expect(
        find.descendant(of: aboutCard, matching: _selectionBar),
        findsOneWidget,
        reason: 'the selection bar follows the tap',
      );

      // The head names the group, and states the installed version — the slogan
      // is the body's line, 72 dp below, and must not be repeated up here.
      final Finder header =
          find.byKey(const ValueKey<String>('settings-detail-header'));
      expect(find.descendant(of: header, matching: find.text('关于')),
          findsOneWidget);
      expect(
        find.descendant(of: header, matching: find.text('版本 $kAppVersion')),
        findsOneWidget,
        reason: 'the version is what the head can add: the number a user '
            'reads off when they report a problem',
      );
      expect(find.descendant(of: header, matching: find.text(AboutBody.slogan)),
          findsNothing,
          reason: 'the slogan belongs to the body only');

      // …and the previous group is gone (one card, one detail).
      expect(find.text('接收模式'), findsNothing);
      expect(find.text('外观模式'), findsNothing);

      // The body really is the About content, and it really is scrollable in
      // that pane (the entry column stays put next to it).
      expect(
          find.descendant(
              of: find.byType(AboutBody), matching: find.text('信息')),
          findsOneWidget);
      expect(find.text('其他'), findsOneWidget);
      expect(find.text('© 2026 Overhop'), findsOneWidget);
      expect(find.byKey(const ValueKey<String>('settings-entry-transfer')),
          findsOneWidget,
          reason: 'the entry column is still mounted: nothing was covered');

      // 4) …and switching away restores the transfer detail (the pane is not
      //    stuck on 关于).
      await tester.tap(_entryCard('transfer'));
      await tester.pumpAndSettle();
      expect(find.byType(AboutBody), findsNothing);
      expect(find.text('接收模式'), findsOneWidget);
    });
  });

  group('accent dots', () {
    tearDown(() {
      // `AppearanceController.instance` is the app-wide singleton; a test that
      // re-seeds it must hand it back, or the next test starts in pink.
      AppearanceController.instance
        ..setAccent(OverhopAccent.blue)
        ..setThemeMode(ThemeMode.system);
    });

    testWidgets(
        'tapping a dot writes the app-wide accent AND re-seeds the MaterialApp '
        '(the Overhop selling point, not a self-painting dot)',
        (WidgetTester tester) async {
      final FakeBackend backend = FakeBackend();
      addTearDown(backend.dispose);

      // The real root: `AppScope → AppearanceScope → ListenableBuilder →
      // MaterialApp`, i.e. exactly the wiring production uses. A test that
      // mounted `ShellPage` under a fixed `MaterialApp` could not see the theme
      // follow at all.
      await tester.pumpWidget(OverhopApp(deps: testDeps(backend)));
      await tester.pumpAndSettle();

      await tester.tap(find.byIcon(Icons.settings_outlined));
      await tester.pumpAndSettle();

      // The accent picker is the 外观与动效 card.
      await tester.tap(_entryCard('appearance'));
      await tester.pumpAndSettle();

      const OverhopAccent from = OverhopAccent.blue;
      const OverhopAccent to = OverhopAccent.pink;
      expect(AppearanceController.instance.accent, from,
          reason: 'precondition: the singleton starts on 克制蓝');
      MaterialApp app = tester.widget<MaterialApp>(find.byType(MaterialApp));
      expect(app.theme?.colorScheme.primary, from.color);

      await tester
          .tap(find.byKey(const ValueKey<String>('settings-accent-pink')));
      await tester.pumpAndSettle();

      // 1) The controller really moved…
      expect(AppearanceController.instance.accent, to,
          reason: 'the dot must call AppearanceController.setAccent');
      // …2) and the app was re-seeded from it (theme animation settled above).
      app = tester.widget<MaterialApp>(find.byType(MaterialApp));
      expect(app.theme?.colorScheme.primary, to.color,
          reason: 'the whole UI re-colours — this is what the dot is for');
      expect(app.darkTheme?.colorScheme.primary, to.color,
          reason: 'the dark theme is seeded from the same accent');
    });
  });
}
