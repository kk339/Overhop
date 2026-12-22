/// Widget tests for the **bubble fill ↔ foreground pair** (docs/24 §1/§3).
///
/// ★ **Overhop v3.1 vocabulary (0.2.65/0.2.66).** The Telegram palette is gone and
/// the earlier "pale periwinkle fill + dark text" reading of Overhop is gone with it:
///
/// * **outgoing text** = a **solid `primary`** (#3B6EF6) with **white** text. A
///   pale `primaryContainer` looked like a tinted *container* rather than a
///   message, and it put our own words at the same weight as the incoming ones;
/// * **incoming text (desktop)** = `incomingBubbleFill` #F4F5F8 **plus a 1 px
///   `dividerColor` hairline** — the fill is a real grey on the white page, and
///   the line is what gives the bubble an edge without a shadow;
/// * **incoming text (phone)** = `surfaceContainerHighest` #ECEEF3, same hairline;
/// * **dark** = the same solid `primary` outgoing (#3B6EF6, white text) and the
///   #232732 incoming.
///
/// There are exactly three things that can be wrong independently, and each still
/// has a test here: the fill token, the body colour that has to contrast it, and
/// whether the hairline is drawn where the fill needs it.
///
/// The theme is passed in explicitly (`buildLightTheme()` / `buildDarkTheme()`)
/// rather than through `test/support/pump_app.dart`: a bubble is a pure view
/// with no `AppScope` / store dependency. It **must** be the app's real theme —
/// reading a bubble under `MaterialApp`'s default seed would measure Material's
/// purple `primaryContainer` (`#EADDFF`), not ours.
library;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:overhop_app/domain/models.dart';
import 'package:overhop_app/ui/theme.dart';
import 'package:overhop_app/ui/widgets/message_bubble.dart';

/// Overhop **light** outgoing fill — `buildLightTheme().colorScheme.primary`, the
/// brand blue itself. A message you sent is a **solid** surface, not a tint.
const Color kLightOutFill = Color(0xFF3B6EF6);

/// Overhop **light** desktop incoming fill — `kIncomingBubbleFill` (`#F4F5F8`).
const Color kLightDesktopInFill = Color(0xFFF4F5F8);

/// Overhop **light** phone incoming fill — `colorScheme.surfaceContainerHighest`.
const Color kLightPhoneInFill = Color(0xFFECEEF3);

/// Overhop **dark** outgoing fill — `buildDarkTheme().colorScheme.primary`, i.e. the
/// **same** #3B6EF6 as light: the accent does not fade in dark mode, the page
/// around it does.
const Color kDarkOutFill = Color(0xFF3B6EF6);

/// Overhop **dark** desktop incoming fill — `incomingBubbleFill(dark)` `#232732`.
const Color kDarkInFill = Color(0xFF232732);

/// The painted body colour in a **light** theme for an *incoming* bubble —
/// `colorScheme.onSurface`.
const Color kLightBodyText = Color(0xFF14171F);

/// The painted body colour for an **outgoing** bubble in either theme —
/// `colorScheme.onPrimary`, which 0.2.66 pins to white in both (`fromSeed`'s dark
/// derivation was a navy #1C2D61 on #3B6EF6 ≈ 1.9:1).
const Color kOutgoingBodyText = Color(0xFFFFFFFF);

/// The hairline an incoming bubble draws — `dividerColor(theme)`.
const Color kIncomingHairline = kDividerColor;

/// The painted body colour in a **dark** theme for an *incoming* bubble —
/// `colorScheme.onSurface`.
const Color kDarkBodyText = Color(0xFFF2F4F8);

const String kBody = '这是一条用来量颜色的消息';

ChatMessage _message(MessageDirection direction) => ChatMessage(
      id: 'm-${direction.name}',
      conversationId: 'c1',
      direction: direction,
      kind: MessageKind.text,
      textBody: kBody,
      createdAt: DateTime.utc(2026, 1, 7, 12),
      updatedAt: DateTime.utc(2026, 1, 7, 12),
      status: MessageStatus.done,
    );

/// Mounts [bubble] under a bare `MaterialApp` with the app's real [theme].
Future<void> _pump(
  WidgetTester tester,
  MessageBubble bubble, {
  ThemeData? theme,
}) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = const Size(900, 900);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: theme,
      home: Scaffold(body: bubble),
    ),
  );
  await tester.pumpAndSettle();
}

/// The bubble's own box: the first `Container` carrying a rounded fill.
///
/// (A flat `find.byType(Container).first` would be fragile the moment anything
/// else draws a `Container` — the fill is identified by *being* the bubble.)
Container _bubbleCard(WidgetTester tester) {
  for (final Container container in tester.widgetList<Container>(
    find.descendant(
      of: find.byType(MessageBubble),
      matching: find.byType(Container),
    ),
  )) {
    final Decoration? decoration = container.decoration;
    if (decoration is BoxDecoration && decoration.borderRadius != null) {
      return container;
    }
  }
  fail('the bubble draws no rounded BoxDecoration — the fill changed shape');
}

/// The fill (background decoration).
BoxDecoration _fill(WidgetTester tester) =>
    _bubbleCard(tester).decoration! as BoxDecoration;

/// The hairline a bubble draws, or `null` when it draws none.
///
/// v3.1 paints it as the **`BoxDecoration.border`** of the bubble's own box (the
/// card is `Container(decoration:)`, so the 1 px is part of the padding box and
/// the text does not shift). This reads `border` first and falls back to
/// `foregroundDecoration`, which is how the earlier palette drew it.
Border? _outline(WidgetTester tester) {
  final BoxDecoration fill = _fill(tester);
  final Border? border = fill.border is Border ? fill.border! as Border : null;
  if (border != null) {
    return border;
  }
  final BoxDecoration? foreground =
      _bubbleCard(tester).foregroundDecoration as BoxDecoration?;
  return foreground?.border is Border
      ? foreground!.border! as Border
      : null;
}

/// The colour the body paragraph is **actually painted** in.
///
/// ★ Read from the `RenderParagraph` instead of `Text.style`: under Overhop the
/// body declares no style of its own (`Text(body)`), so it inherits the merged
/// `DefaultTextStyle` — `colorScheme.onSurface`. The render object is therefore
/// the only place the real, resolved colour exists, and it is a stricter thing
/// to assert than the (now `null`) widget field would be.
Color? _bodyColor(WidgetTester tester) => tester
    .renderObject<RenderParagraph>(find.descendant(
      of: find.text(kBody),
      matching: find.byType(RichText),
    ))
    .text
    .style
    ?.color;

void main() {
  testWidgets(
      'desktop light: an OUTGOING bubble is the SOLID primary fill with white '
      'text and no hairline', (WidgetTester tester) async {
    await _pump(
      tester,
      MessageBubble(message: _message(MessageDirection.outgoing)),
      theme: buildLightTheme(),
    );

    expect(_fill(tester).color, kLightOutFill,
        reason: 'outgoing takes colorScheme.primary — my own message is a solid '
            'brand surface, not a tinted container');
    expect(_outline(tester), isNull,
        reason: 'a saturated fill needs no hairline to be seen on the white page');
    // The other half of the pair: a solid blue fill must carry light text.
    expect(_bodyColor(tester), kOutgoingBodyText,
        reason: 'the body is colorScheme.onPrimary (white)');
  });

  testWidgets(
      'desktop light: an INCOMING bubble is #F4F5F8 — a real grey on the white '
      'page — closed by a 1 px hairline', (WidgetTester tester) async {
    await _pump(
      tester,
      MessageBubble(message: _message(MessageDirection.incoming)),
      theme: buildLightTheme(),
    );

    expect(_fill(tester).color, kLightDesktopInFill,
        reason: 'incomingBubbleFill(light) is #F4F5F8');
    // v3.1 keeps the fill *and* adds the line: the fill separates the bubble from
    // the page, the hairline gives it an edge without a shadow.
    final Border? outline = _outline(tester);
    expect(outline, isNotNull,
        reason: 'the incoming bubble is closed by a 1 px dividerColor hairline');
    expect(outline!.top.width, 1);
    expect(outline.top.color, kIncomingHairline,
        reason: 'dividerColor(light) = #E6E8EE');
    expect(_fill(tester).color, isNot(kPaneSurface),
        reason: 'the fill must not be the page colour');
    expect(_bodyColor(tester), kLightBodyText);
  });

  testWidgets(
      'phone light: an OUTGOING bubble keeps the fill **and** a readable body '
      '(fill changed, text must follow)', (WidgetTester tester) async {
    await _pump(
      tester,
      MessageBubble(
        message: _message(MessageDirection.outgoing),
        isMobile: true,
      ),
      theme: buildLightTheme(),
    );

    expect(_fill(tester).color, kLightOutFill);
    // The regression this catches: the fill switched but the paragraph kept a
    // colour that vanished into it. Contrast is the contract, not a hex per se.
    expect(_bodyColor(tester), kOutgoingBodyText,
        reason: 'the body is onPrimary (white) on #3B6EF6');
  });

  testWidgets('phone light: an INCOMING bubble is #ECEEF3 with a 1 px hairline',
      (WidgetTester tester) async {
    await _pump(
      tester,
      MessageBubble(
        message: _message(MessageDirection.incoming),
        isMobile: true,
      ),
      theme: buildLightTheme(),
    );

    expect(_fill(tester).color, kLightPhoneInFill,
        reason: 'the phone incoming fill stays the neutral '
            'surfaceContainerHighest, not the desktop grey');
    expect(_outline(tester)?.top.color, kIncomingHairline);
  });

  testWidgets('dark: outgoing is the same solid #3B6EF6 with white text, '
      'incoming is #232732 with its own hairline (both ends of the app)',
      (WidgetTester tester) async {
    final ThemeData dark = buildDarkTheme();

    await _pump(
      tester,
      MessageBubble(message: _message(MessageDirection.outgoing)),
      theme: dark,
    );
    expect(_fill(tester).color, kDarkOutFill);
    expect(_bodyColor(tester), kOutgoingBodyText,
        reason: 'the body is onPrimary — white, in dark mode too');

    // Same mounted app, second bubble: unmount first so `find` cannot match the
    // previous tree (and so the incoming colour is read from a fresh build).
    await tester.pumpWidget(const SizedBox.shrink());
    await _pump(
      tester,
      MessageBubble(message: _message(MessageDirection.incoming)),
      theme: dark,
    );
    expect(_fill(tester).color, kDarkInFill);
    expect(_outline(tester)?.top.color, kDarkDividerColor,
        reason: 'the dark hairline is the 8 % white rule, not the light grey');
  });
}
