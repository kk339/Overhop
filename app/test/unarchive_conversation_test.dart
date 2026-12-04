/// Unit tests for `unarchiveConversation` — the reverse of archiving (0.2.75).
///
/// Why this file exists: archiving used to be **one-way** in the repository
/// (`archiveConversation` had no counterpart), so the 已归档 page could only say
/// "not supported". Restoring is now a real port method, and the three facts
/// asserted here are the ones the UI depends on:
///
/// 1. the row comes back to the **active** list (`isArchived == false`), which is
///    what makes it reappear in the middle pane;
/// 2. it is **idempotent** — naming an unknown thread, or one that is already
///    active, changes nothing and throws nothing (a second click is a no-op, not
///    an error);
/// 3. it **announces** the change (`ConversationsChanged`), because every list
///    that filters on `isArchived` re-reads on that event — without it a restored
///    thread would stay missing until an unrelated message arrived.
library;

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:lanlink_app/data/fake/fake_backend.dart';
import 'package:lanlink_app/data/fake/fake_session_repository.dart';
import 'package:lanlink_app/domain/models.dart';
import 'package:lanlink_app/domain/session_repository.dart';
import 'package:lanlink_app/domain/selectors.dart';

/// One active + one archived thread, both bound to a seeded device.
FakeBackend _fixture() {
  final DateTime t0 = DateTime.utc(2026, 1, 1, 12);
  final FakeBackend backend = FakeBackend(
    devices: <PeerDevice>[
      const PeerDevice(
        fingerprint: 'AAAA1111',
        alias: 'Alice Laptop',
        kind: DeviceKind.desktop,
      ),
      const PeerDevice(
        fingerprint: 'BBBB2222',
        alias: 'Bob Phone',
        kind: DeviceKind.mobile,
      ),
    ],
  );
  backend.repo.addConversation(
    id: 'c-active',
    deviceFingerprint: 'AAAA1111',
    createdAt: t0,
    lastMessageAt: t0,
    lastPreview: 'hi',
  );
  backend.repo.addConversation(
    id: 'c-arch',
    deviceFingerprint: 'BBBB2222',
    createdAt: t0,
    lastMessageAt: t0,
    lastPreview: 'old.pdf',
    isArchived: true,
  );
  return backend;
}

void main() {
  test('unarchiveConversation puts the thread back in the active list', () {
    final FakeBackend backend = _fixture();
    addTearDown(backend.dispose);
    final FakeSessionRepository repo = backend.repo;

    // Baseline: the archived thread is only reachable with `includeArchived`.
    expect(
      repo.conversations().map((Conversation c) => c.id).toList(),
      <String>['c-active'],
    );

    repo.unarchiveConversation('c-arch');

    final List<Conversation> active = repo.conversations();
    expect(
      active.map((Conversation c) => c.id),
      unorderedEquals(<String>['c-active', 'c-arch']),
      reason: 'the restored thread is active again',
    );
    final Conversation restored =
        active.firstWhere((Conversation c) => c.id == 'c-arch');
    expect(restored.isArchived, isFalse);
    expect(restored.lastPreview, 'old.pdf', reason: 'history is untouched');

    // …and it is gone from the archived slice the 已归档 page reads.
    expect(
      <Conversation>[
        for (final Conversation c in repo.conversations(includeArchived: true))
          if (c.isArchived) c,
      ].map((Conversation c) => c.id),
      isEmpty,
    );

    // The middle pane is `mergeDeviceCards`, which must see it again — the row
    // reappearing is the whole point of restoring, not just hiding it here.
    final List<PeerDevice> cards = mergeDeviceCards(
      online: const <DiscoveredPeer>[],
      conversations: active,
      devices: repo.devices(),
    );
    expect(
      cards.map((PeerDevice d) => d.fingerprint),
      contains('BBBB2222'),
      reason: 'the restored thread has a card in the conversations list',
    );
    expect(
      cards.where((PeerDevice d) => d.fingerprint == 'BBBB2222').single
          .conversationId,
      'c-arch',
    );
  });

  test('unarchiveConversation is idempotent for an unknown or active thread',
      () {
    final FakeBackend backend = _fixture();
    addTearDown(backend.dispose);
    final FakeSessionRepository repo = backend.repo;

    // Unknown id: no throw, nothing changes.
    repo.unarchiveConversation('nope');
    expect(repo.conversations(includeArchived: true), hasLength(2));

    // Already active: still active, still the same conversation.
    repo.unarchiveConversation('c-active');
    final Conversation active = repo.conversations(
      includeArchived: true,
    ).firstWhere((Conversation c) => c.id == 'c-active');
    expect(active.isArchived, isFalse);
    expect(repo.conversations(), hasLength(1));
  });

  test('archive and unarchive both emit ConversationsChanged', () async {
    final FakeBackend backend = _fixture();
    addTearDown(backend.dispose);
    final FakeSessionRepository repo = backend.repo;

    // `events` is broadcast and delivers asynchronously; collect in order.
    final List<RepoEvent> seen = <RepoEvent>[];
    final StreamSubscription<RepoEvent> sub = repo.events.listen(seen.add);

    repo.unarchiveConversation('c-arch');
    repo.archiveConversation('c-arch');
    await Future<void>.delayed(Duration.zero);

    expect(
      seen.whereType<ConversationsChanged>(),
      hasLength(2),
      reason: 'one event per write — restore and archive each announce it',
    );
    // The final state is "archived again", matching the last write.
    expect(
      repo.conversations().map((Conversation c) => c.id),
      <String>['c-active'],
    );
    await sub.cancel();
  });
}
