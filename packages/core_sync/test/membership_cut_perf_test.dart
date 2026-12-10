import 'dart:typed_data';

import 'package:core_domain/core_domain.dart';
import 'package:core_protocol/core_protocol.dart' as proto;
import 'package:core_sync/core_sync.dart';
import 'package:test/test.dart';

import 'support/events.dart';
import 'support/memory_store.dart';
import 'support/test_signer.dart';

// Перф и повторный приём при отсечении (DESIGN §Membership cut, §Перф reindex).
const _group = GroupId('g');
const _channel = ChannelId('c');

Future<SyncEvent> _removal({
  required Signer signer,
  required UserId owner,
  required UserId target,
  required int hlc,
  String cut = '',
}) {
  final payload = proto.GroupEvent(
    id: '',
    groupId: _group.value,
    authorId: owner.value,
    timestamp: hlc,
    eventType: SyncEventKind.memberRemoved.code,
    userId: target.value,
    cutEventId: cut,
  ).toBytes();
  return signedEvent(
    signer: signer,
    author: owner,
    groupId: _group,
    hlc: Hlc(hlc, 0),
    kind: SyncEventKind.memberRemoved,
    targetId: target.value,
    payload: payload,
  );
}

Future<SyncEvent> _msg({
  required Signer signer,
  required UserId author,
  required int hlc,
  EventId? prev,
  String text = 'm',
}) => signedEvent(
  signer: signer,
  author: author,
  groupId: _group,
  hlc: Hlc(hlc, 0),
  kind: SyncEventKind.messageCreated,
  channelId: _channel,
  prevId: prev,
  payload: Uint8List.fromList(text.codeUnits),
);

void main() {
  late UserId owner;
  late TestSigner ownerSigner;
  late UserId member;
  late TestSigner memberSigner;
  late UserId carol;
  late TestSigner carolSigner;
  var now = 2000;

  late MemorySyncEventStore store;
  late SyncEngineImpl engine;

  SyncEngineImpl build(MemorySyncEventStore s) => SyncEngineImpl(
    store: s,
    signer: ownerSigner,
    localAuthor: owner,
    clock: HlcClock(nowMs: () => now),
    nowMs: () => now,
  );

  setUp(() async {
    now = 2000;
    owner = testAuthor(0);
    ownerSigner = TestSigner(owner.value);
    member = testAuthor(1);
    memberSigner = TestSigner(member.value);
    carol = testAuthor(2);
    carolSigner = TestSigner(carol.value);
    store = MemorySyncEventStore();
    engine = build(store);
    await engine.registerGroup(_group);
    expect((await engine.createGroup(_group)).isOk, isTrue);
    expect((await engine.addMember(_group, member)).isOk, isTrue);
    expect((await engine.addMember(_group, carol)).isOk, isTrue);
  });

  tearDown(() async {
    await engine.close();
  });

  // Цепочка M1 (2100) -> M2 (2200) от удаляемого участника.
  Future<({SyncEvent m1, SyncEvent m2})> memberChain() async {
    final m1 = await _msg(signer: memberSigner, author: member, hlc: 2100);
    final m2 = await _msg(
      signer: memberSigner,
      author: member,
      hlc: 2200,
      prev: m1.id,
    );
    expect((await engine.ingest(m1)).unwrap().outcome, IngestOutcome.inserted);
    expect((await engine.ingest(m2)).unwrap().outcome, IngestOutcome.inserted);
    return (m1: m1, m2: m2);
  }

  // AC5: после принятого удаления с отсечением обычное сообщение другого
  // участника не запускает полный reindex. Загрузка группы делает ровно один.
  test('AC5: сообщения после удаления с cut не пересобирают индекс', () async {
    final c = await memberChain();
    final removal = await _removal(
      signer: ownerSigner,
      owner: owner,
      target: member,
      hlc: 2500,
      cut: c.m2.id.value,
    );
    expect((await engine.ingest(removal)).isOk, isTrue);

    final before = engine.reindexCount;
    SyncEvent? prev;
    for (var i = 0; i < 200; i++) {
      final msg = await _msg(
        signer: carolSigner,
        author: carol,
        hlc: 3000 + i,
        prev: prev?.id,
        text: 'c$i',
      );
      expect(
        (await engine.ingest(msg)).unwrap().outcome,
        IngestOutcome.inserted,
      );
      prev = msg;
    }
    expect(engine.reindexCount, before);

    await engine.close();
    engine = build(store);
    await engine.registerGroup(_group);
    expect(engine.reindexCount, 1);
  });

  // AC6: приход cut-события, на которое ссылается удаление, пересобирает индекс
  // ровно один раз; несвязанное событие пересборки не вызывает.
  test('AC6: reindex только при приходе cut-цели', () async {
    final m1 = await _msg(signer: memberSigner, author: member, hlc: 2100);
    expect((await engine.ingest(m1)).isOk, isTrue);
    final m2 = await _msg(
      signer: memberSigner,
      author: member,
      hlc: 2200,
      prev: m1.id,
    );
    final removal = await _removal(
      signer: ownerSigner,
      owner: owner,
      target: member,
      hlc: 2500,
      cut: m2.id.value,
    );
    expect((await engine.ingest(removal)).isOk, isTrue);
    // m2 ещё не получен: удаление ссылается на отсутствующий cut.

    final unrelated = await _msg(signer: carolSigner, author: carol, hlc: 2300);
    final beforeUnrelated = engine.reindexCount;
    expect((await engine.ingest(unrelated)).isOk, isTrue);
    expect(engine.reindexCount, beforeUnrelated);

    final beforeCut = engine.reindexCount;
    expect((await engine.ingest(m2)).isOk, isTrue);
    expect(engine.reindexCount, beforeCut + 1);
  });

  // AC7: событие, которое reindex вычистил, не возвращается через повторный
  // приём из стора (дубликат), в том числе после перезапуска.
  test('AC7: дубликат вычищенного форка не возвращается в индекс', () async {
    final c = await memberChain();
    final fork = await _msg(
      signer: memberSigner,
      author: member,
      hlc: 2300,
      prev: c.m1.id,
      text: 'fork',
    );
    expect(
      (await engine.ingest(fork)).unwrap().outcome,
      IngestOutcome.inserted,
    );
    final removal = await _removal(
      signer: ownerSigner,
      owner: owner,
      target: member,
      hlc: 2500,
      cut: c.m2.id.value,
    );
    expect((await engine.ingest(removal)).isOk, isTrue);

    await engine.close();
    engine = build(store);
    await engine.registerGroup(_group);
    await engine.ingest(fork);

    final ids = (await engine.allEvents(_group)).map((e) => e.id.value);
    expect(ids, isNot(contains(fork.id.value)));
  });
}
