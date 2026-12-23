/// Widget tests for the desktop clipboard multi-item thumbnail tray in
/// [ConversationThread].
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:overhop_app/data/fake/scenarios.dart';
import 'package:overhop_app/domain/models.dart';

import '../support/pump_app.dart';

PeerDevice _peer() => const PeerDevice(
      fingerprint: 'AAAA1111',
      alias: 'Alice Laptop',
      kind: DeviceKind.desktop,
      isOnline: true,
      lastPort: 53317,
    );

Future<void> _pressCtrlV(WidgetTester tester) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  await tester.sendKeyDownEvent(LogicalKeyboardKey.keyV);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.keyV);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  await tester.pumpAndSettle();
}

Future<void> _pressEnter(WidgetTester tester) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.enter);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.enter);
  await tester.pumpAndSettle();
}

List<ChatMessage> _messagesForPeer(FakeBackend backend, String fingerprint) {
  final List<Conversation> convs = backend.repo
      .conversations(includeArchived: true)
      .where((Conversation c) => c.deviceFingerprint == fingerprint)
      .toList(growable: false);
  return <ChatMessage>[
    for (final Conversation c in convs) ...backend.repo.history(c.id),
  ];
}

void main() {
  testWidgets(
      'sequential Ctrl+V appends multiple screenshots without overwriting',
      (WidgetTester tester) async {
    useSurfaceSize(tester, const Size(1400, 1000));
    final FakeBackend backend = Scenarios.e16SelectionSync();
    addTearDown(backend.dispose);

    await pumpShell(
      tester,
      backend: backend,
      settle: true,
      initialPeer: _peer(),
    );

    await tester.tap(find.byType(TextField).last);
    await tester.pump();

    backend.platform.clipboardFiles = <String>['/tmp/shot_1.png'];
    backend.platform.setLength('/tmp/shot_1.png', 1024);
    await _pressCtrlV(tester);

    expect(
      find.byKey(const ValueKey<String>('clipboard-draft-bar')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('clipboard-draft-remove-0')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('clipboard-draft-clear')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey<String>('clipboard-draft-send')),
      findsNothing,
    );

    // Second Ctrl+V with a new screenshot appends instead of overwriting.
    backend.platform.clipboardFiles = <String>['/tmp/shot_2.JPG'];
    backend.platform.setLength('/tmp/shot_2.JPG', 2048);
    await _pressCtrlV(tester);

    expect(
      find.byKey(const ValueKey<String>('clipboard-draft-remove-0')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('clipboard-draft-remove-1')),
      findsOneWidget,
    );
    expect(find.byTooltip('shot_1.png'), findsOneWidget);
    expect(find.byTooltip('shot_2.JPG'), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('clipboard-draft-clear')),
      findsOneWidget,
    );

    // Pasting a duplicate path does not create a third card.
    await _pressCtrlV(tester);
    expect(
      find.byKey(const ValueKey<String>('clipboard-draft-remove-2')),
      findsNothing,
    );
  });

  testWidgets('removing one thumbnail via clipboard-draft-remove-0 keeps rest',
      (WidgetTester tester) async {
    useSurfaceSize(tester, const Size(1400, 1000));
    final FakeBackend backend = Scenarios.e16SelectionSync();
    addTearDown(backend.dispose);

    await pumpShell(
      tester,
      backend: backend,
      settle: true,
      initialPeer: _peer(),
    );

    await tester.tap(find.byType(TextField).last);
    await tester.pump();

    backend.platform.clipboardFiles = <String>[
      '/tmp/first.png',
      '/tmp/second.png',
    ];
    backend.platform.setLength('/tmp/first.png', 512);
    backend.platform.setLength('/tmp/second.png', 512);
    await _pressCtrlV(tester);

    expect(find.byTooltip('first.png'), findsOneWidget);
    expect(find.byTooltip('second.png'), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('clipboard-draft-clear')),
      findsOneWidget,
    );

    await tester.tap(
      find.byKey(const ValueKey<String>('clipboard-draft-remove-0')),
    );
    await tester.pumpAndSettle();

    expect(find.byTooltip('first.png'), findsNothing);
    expect(find.byTooltip('second.png'), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('clipboard-draft-remove-0')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('clipboard-draft-remove-1')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey<String>('clipboard-draft-clear')),
      findsNothing,
    );
  });

  testWidgets('mixed image and non-image files render thumbnail and file chip',
      (WidgetTester tester) async {
    useSurfaceSize(tester, const Size(1400, 1000));
    final FakeBackend backend = Scenarios.e16SelectionSync();
    addTearDown(backend.dispose);

    await pumpShell(
      tester,
      backend: backend,
      settle: true,
      initialPeer: _peer(),
    );

    await tester.tap(find.byType(TextField).last);
    await tester.pump();

    backend.platform.clipboardFiles = <String>[
      '/tmp/preview.webp',
      '/tmp/quarterly_report.pdf',
    ];
    backend.platform.setLength('/tmp/preview.webp', 1024);
    backend.platform.setLength('/tmp/quarterly_report.pdf', 4096);
    await _pressCtrlV(tester);

    final Finder tray =
        find.byKey(const ValueKey<String>('clipboard-draft-bar'));
    expect(tray, findsOneWidget);
    // Image fallback renders Icons.image_outlined inside a 60x60 thumbnail card.
    expect(
      find.descendant(of: tray, matching: find.byIcon(Icons.image_outlined)),
      findsOneWidget,
    );
    expect(
      tester.getSize(
        find.byKey(const ValueKey<String>('clipboard-draft-item-/tmp/preview.webp')),
      ),
      const Size(60, 60),
    );
    // Non-image renders a 60dp-tall file chip with filename text.
    expect(
      find.descendant(of: tray, matching: find.text('quarterly_report.pdf')),
      findsOneWidget,
    );
    expect(
      tester
          .getSize(
            find.byKey(
              const ValueKey<String>(
                'clipboard-draft-item-/tmp/quarterly_report.pdf',
              ),
            ),
          )
          .height,
      60.0,
    );
  });

  testWidgets(
      'main 发送 button enables for staged files with empty text and sends all',
      (WidgetTester tester) async {
    useSurfaceSize(tester, const Size(1400, 1000));
    final FakeBackend backend = Scenarios.e16SelectionSync();
    addTearDown(backend.dispose);

    await pumpShell(
      tester,
      backend: backend,
      settle: true,
      initialPeer: _peer(),
    );

    final Finder sendButton = find.widgetWithText(FilledButton, '发送');
    expect(tester.widget<FilledButton>(sendButton).onPressed, isNull);

    await tester.tap(find.byType(TextField).last);
    await tester.pump();

    backend.platform.clipboardFiles = <String>[
      '/tmp/alpha.png',
      '/tmp/notes.txt',
    ];
    backend.platform.setLength('/tmp/alpha.png', 1024);
    backend.platform.setLength('/tmp/notes.txt', 256);
    await _pressCtrlV(tester);

    expect(tester.widget<FilledButton>(sendButton).onPressed, isNotNull);

    await tester.tap(sendButton);
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey<String>('clipboard-draft-bar')),
      findsNothing,
    );
    expect(tester.widget<FilledButton>(sendButton).onPressed, isNull);

    final List<ChatMessage> sent = _messagesForPeer(backend, 'AAAA1111');
    final List<String> sentNames = <String>[
      for (final ChatMessage m in sent)
        for (final FileAttachment f in backend.repo.filesOf(m.id)) f.fileName,
    ];
    expect(sentNames, containsAll(<String>['alpha.png', 'notes.txt']));
  });

  testWidgets(
      'combined staged image + typed text sends BOTH on Enter and clears both',
      (WidgetTester tester) async {
    useSurfaceSize(tester, const Size(1400, 1000));
    final FakeBackend backend = Scenarios.e16SelectionSync();
    addTearDown(backend.dispose);

    await pumpShell(
      tester,
      backend: backend,
      settle: true,
      initialPeer: _peer(),
    );

    final Finder field = find.byType(TextField).last;
    await tester.tap(field);
    await tester.pump();

    backend.platform.clipboardFiles = <String>['/tmp/diagram.png'];
    backend.platform.setLength('/tmp/diagram.png', 2048);
    await _pressCtrlV(tester);

    await tester.enterText(field, '看下这张架构图');
    await tester.pump();

    await _pressEnter(tester);

    expect(
      find.byKey(const ValueKey<String>('clipboard-draft-bar')),
      findsNothing,
    );
    expect(tester.widget<TextField>(field).controller?.text, isEmpty);

    final List<ChatMessage> messages = _messagesForPeer(backend, 'AAAA1111');
    final List<String> sentFileNames = <String>[
      for (final ChatMessage m in messages)
        for (final FileAttachment f in backend.repo.filesOf(m.id)) f.fileName,
    ];
    final List<String> sentTexts = <String>[
      for (final ChatMessage m in messages)
        if (m.kind == MessageKind.text && m.textBody != null) m.textBody!,
    ];
    expect(sentFileNames, contains('diagram.png'));
    expect(sentTexts, contains('看下这张架构图'));
  });

  testWidgets(
      'combined staged image + typed text sends BOTH on main 发送 button tap',
      (WidgetTester tester) async {
    useSurfaceSize(tester, const Size(1400, 1000));
    final FakeBackend backend = Scenarios.e16SelectionSync();
    addTearDown(backend.dispose);

    await pumpShell(
      tester,
      backend: backend,
      settle: true,
      initialPeer: _peer(),
    );

    final Finder field = find.byType(TextField).last;
    await tester.tap(field);
    await tester.pump();

    backend.platform.clipboardFiles = <String>['/tmp/photo.jpeg'];
    backend.platform.setLength('/tmp/photo.jpeg', 1536);
    await _pressCtrlV(tester);

    await tester.enterText(field, '附上说明文字');
    await tester.pump();

    await tester.tap(find.widgetWithText(FilledButton, '发送'));
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey<String>('clipboard-draft-bar')),
      findsNothing,
    );
    expect(tester.widget<TextField>(field).controller?.text, isEmpty);

    final List<ChatMessage> messages = _messagesForPeer(backend, 'AAAA1111');
    final List<String> sentFileNames = <String>[
      for (final ChatMessage m in messages)
        for (final FileAttachment f in backend.repo.filesOf(m.id)) f.fileName,
    ];
    final List<String> sentTexts = <String>[
      for (final ChatMessage m in messages)
        if (m.kind == MessageKind.text && m.textBody != null) m.textBody!,
    ];
    expect(sentFileNames, contains('photo.jpeg'));
    expect(sentTexts, contains('附上说明文字'));
  });

  testWidgets('清空 button clears all staged items when 2 or more are present',
      (WidgetTester tester) async {
    useSurfaceSize(tester, const Size(1400, 1000));
    final FakeBackend backend = Scenarios.e16SelectionSync();
    addTearDown(backend.dispose);

    await pumpShell(
      tester,
      backend: backend,
      settle: true,
      initialPeer: _peer(),
    );

    await tester.tap(find.byType(TextField).last);
    await tester.pump();

    backend.platform.clipboardFiles = <String>[
      '/tmp/one.png',
      '/tmp/two.png',
      '/tmp/three.zip',
    ];
    await _pressCtrlV(tester);

    expect(
      find.byKey(const ValueKey<String>('clipboard-draft-clear')),
      findsOneWidget,
    );
    await tester.tap(
      find.byKey(const ValueKey<String>('clipboard-draft-clear')),
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey<String>('clipboard-draft-bar')),
      findsNothing,
    );
  });

  testWidgets('staging more than 20 clipboard items caps at 20 and shows notice',
      (WidgetTester tester) async {
    useSurfaceSize(tester, const Size(1400, 1000));
    final FakeBackend backend = Scenarios.e16SelectionSync();
    addTearDown(backend.dispose);

    await pumpShell(
      tester,
      backend: backend,
      settle: true,
      initialPeer: _peer(),
    );

    await tester.tap(find.byType(TextField).last);
    await tester.pump();

    backend.platform.clipboardFiles = <String>[
      for (int i = 0; i < 22; i++) '/tmp/shot_$i.png',
    ];
    await _pressCtrlV(tester);

    expect(
      find.byKey(const ValueKey<String>('clipboard-draft-remove-19')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('clipboard-draft-remove-20')),
      findsNothing,
    );
    expect(find.text('最多同时待发 20 个剪贴板项目'), findsOneWidget);
  });
}
