import 'dart:typed_data';

import 'package:core_domain/core_domain.dart' hide GroupState;
import 'package:core_group/core_group.dart';
import 'package:core_protocol/core_protocol.dart' as proto;
import 'package:core_sync/core_sync.dart';
import 'package:test/test.dart';

import 'support/fake_sync.dart';
import 'support/fixtures.dart';

// Отсечение в пути GroupSyncBridge (DESIGN §Membership cut): удаление,
// опубликованное через мост, несёт cutEventId последнего известного события
// удаляемого участника.

final UserId _member = testUserId(2);

/// Управляемые часы движка: добавление участника и его события идут раньше
/// удаления, иначе HLC моста (wall clock) ставит добавление после событий.
int _now = 2000;

class Harness {
  Harness({required this.owner, required this.engine, required this.bridge});

  final FakeIdentity owner;
  final SyncEngineImpl engine;
  final GroupSyncBridge bridge;
}

Future<Harness> createHarness() async {
  final owner = FakeIdentity(testUserId(1));
  _now = 2000;
  final engine = SyncEngineImpl(
    store: MemorySyncEventStore(),
    signer: owner.signer,
    localAuthor: owner.author,
    clock: HlcClock(nowMs: () => _now),
    nowMs: () => _now,
  );
  final created = await GroupSyncBridge.create(
    syncEngine: engine,
    groupId: testGroupId,
    name: 'Test group',
    initialMembers: {owner.author},
    distributor: InMemoryGroupKeyDistributor(),
    inviteProofVerifier: allowAllProofs,
  );
  return Harness(owner: owner, engine: engine, bridge: created.unwrap());
}

MemberAdded _addDraft(Harness h, UserId user, EventId? prev) => MemberAdded(
  id: const EventId(''),
  groupId: testGroupId,
  authorId: h.owner.author,
  timestamp: 0,
  prevId: prev,
  userId: user,
);

MemberRemoved _removeDraft(Harness h, UserId user, EventId? prev) =>
    MemberRemoved(
      id: const EventId(''),
      groupId: testGroupId,
      authorId: h.owner.author,
      timestamp: 0,
      prevId: prev,
      userId: user,
    );

/// Событие участника в обход моста: подписано его ключом, как у удалённого.
Future<SyncEvent> _memberMsg({
  required FakeIdentity id,
  required int hlc,
  EventId? prev,
  String text = 'm',
}) async {
  final draft = SyncEvent(
    id: const EventId(''),
    groupId: testGroupId,
    channelId: const ChannelId('c'),
    authorId: id.author,
    hlc: Hlc(hlc, 0),
    kind: SyncEventKind.messageCreated,
    prevId: prev,
    payload: Uint8List.fromList(text.codeUnits),
  );
  final unsigned = draft.copyWith(id: EventId(draft.computeId()));
  final signature = await id.signer.sign(unsigned.signedBytes());
  return unsigned.copyWith(signature: signature);
}

void main() {
  group('membership cut через GroupSyncBridge', () {
    // AC1 + AC2: удаление через мост кодирует cutEventId = последнее событие
    // участника и убирает его из состояния группы.
    test(
      'AC1/AC2: removal несёт cut и убирает участника из состояния',
      () async {
        final h = await createHarness();
        addTearDown(h.bridge.close);
        addTearDown(h.engine.close);

        expect(
          (await h.bridge.publish(_addDraft(h, _member, h.bridge.nextPrevId)))
              .isOk,
          isTrue,
        );
        final member = FakeIdentity(_member);
        final m1 = await _memberMsg(id: member, hlc: 2100);
        final m2 = await _memberMsg(id: member, hlc: 2200, prev: m1.id);
        expect((await h.engine.ingest(m1)).isOk, isTrue);
        expect((await h.engine.ingest(m2)).isOk, isTrue);

        _now = 2500;
        final removed = await h.bridge.publish(
          _removeDraft(h, _member, h.bridge.nextPrevId),
        );
        expect(removed.isOk, isTrue);
        expect(h.bridge.state.memberIds, isNot(contains(_member)));

        final stored = (await h.engine.allEvents(testGroupId))
            .singleWhere((e) => e.kind == SyncEventKind.memberRemoved);
        final payload = proto.GroupEvent.fromBytes(stored.payload);
        expect(payload.cutEventId, m2.id.value);
        expect(payload.userId, _member.value);
      },
    );

    // AC3: форк участника вне цепочки отсечения, принятый через движок после
    // удаления через мост, не попадает в набор.
    test('AC3: форк после removal из моста отвергается', () async {
      final h = await createHarness();
      addTearDown(h.bridge.close);
      addTearDown(h.engine.close);

      await h.bridge.publish(_addDraft(h, _member, h.bridge.nextPrevId));
      final member = FakeIdentity(_member);
      final m1 = await _memberMsg(id: member, hlc: 2100);
      final m2 = await _memberMsg(id: member, hlc: 2200, prev: m1.id);
      await h.engine.ingest(m1);
      await h.engine.ingest(m2);
      _now = 2500;
      await h.bridge.publish(_removeDraft(h, _member, h.bridge.nextPrevId));

      final fork = await _memberMsg(
        id: member,
        hlc: 2300,
        prev: m1.id,
        text: 'fork',
      );
      final result = await h.engine.ingest(fork);
      expect(
        result.isErr || result.unwrap().outcome != IngestOutcome.inserted,
        isTrue,
      );
      final ids = (await h.engine.allEvents(testGroupId))
          .map((e) => e.id.value);
      expect(ids, isNot(contains(fork.id.value)));
    });

    // AC4 (Q36): участник без известных событий — cut пуст, публикация не
    // падает. Остаточный риск (поздние события с меньшим HLC) фиксируется как
    // принятый, см. OPEN_QUESTIONS Q36.
    test(
      'AC4: removal без известных событий участника несёт пустой cut',
      () async {
        final h = await createHarness();
        addTearDown(h.bridge.close);
        addTearDown(h.engine.close);

        await h.bridge.publish(_addDraft(h, _member, h.bridge.nextPrevId));
        _now = 2500;
        final removed = await h.bridge.publish(
          _removeDraft(h, _member, h.bridge.nextPrevId),
        );
        expect(removed.isOk, isTrue);

        final stored = (await h.engine.allEvents(testGroupId))
            .singleWhere((e) => e.kind == SyncEventKind.memberRemoved);
        expect(proto.GroupEvent.fromBytes(stored.payload).cutEventId, isEmpty);
      },
    );
  });
}
