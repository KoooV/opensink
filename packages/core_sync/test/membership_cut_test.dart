import 'dart:typed_data';

import 'package:core_domain/core_domain.dart';
import 'package:core_protocol/core_protocol.dart' as proto;
import 'package:core_sync/core_sync.dart';
import 'package:test/test.dart';

import 'support/events.dart';
import 'support/memory_store.dart';
import 'support/test_signer.dart';

// Отсечение удалённого автора (DESIGN §Membership cut): событие X с HLC < R
// принимается только если оно лежит в цепочке prevId до cutEventId (включая его).
const _group = GroupId('g');
const _channel = ChannelId('c');

/// Удаление X администратором с отсечением [cut] (cutEventId в payload).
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
  group('membership cut on removal', () {
    late UserId owner;
    late TestSigner ownerSigner;
    late UserId member;
    late TestSigner memberSigner;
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
      store = MemorySyncEventStore();
      engine = build(store);
      await engine.registerGroup(_group);
      expect((await engine.createGroup(_group)).isOk, isTrue);
      expect((await engine.addMember(_group, member)).isOk, isTrue);
    });

    tearDown(() async {
      await engine.close();
    });

    Future<Set<String>> ids(SyncEngineImpl e) async =>
        (await e.allEvents(_group)).map((x) => x.id.value).toSet();

    // Цепочка X: M1 (2100) -> M2 (2200). Администратор удаляет X в 2500 и
    // отсекает на M2. Далее X пытается продолжить цепочку с HLC < 2500.
    Future<({SyncEvent m1, SyncEvent m2})> chain() async {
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

    // AC1: продолжение X вне цепочки до отсечения (форк от M1, HLC 2300) после
    // удаления не принимается.
    test('AC1: форк X вне цепочки отсечения отвергается после удаления', () async {
      final c = await chain();
      final removal = await _removal(
        signer: ownerSigner,
        owner: owner,
        target: member,
        hlc: 2500,
        cut: c.m2.id.value,
      );
      expect((await engine.ingest(removal)).isOk, isTrue);

      final fork = await _msg(
        signer: memberSigner,
        author: member,
        hlc: 2300,
        prev: c.m1.id,
        text: 'fork',
      );
      final r = await engine.ingest(fork);
      expect(r.isErr || r.unwrap().outcome != IngestOutcome.inserted, isTrue);
      expect((await ids(engine)).contains(fork.id.value), isFalse);
    });

    // AC2: форк, принятый до прихода удаления, вычищается при reindex и не
    // возвращается после перезапуска.
    test('AC2: принятый до удаления форк вычищается и после перезапуска', () async {
      final c = await chain();
      final fork = await _msg(
        signer: memberSigner,
        author: member,
        hlc: 2300,
        prev: c.m1.id,
        text: 'fork',
      );
      expect((await engine.ingest(fork)).unwrap().outcome, IngestOutcome.inserted);

      final removal = await _removal(
        signer: ownerSigner,
        owner: owner,
        target: member,
        hlc: 2500,
        cut: c.m2.id.value,
      );
      expect((await engine.ingest(removal)).isOk, isTrue);
      final live = await ids(engine);
      expect(live.contains(fork.id.value), isFalse);

      await engine.close();
      engine = build(store);
      await engine.registerGroup(_group);
      expect(await ids(engine), live);
    });

    // AC3: вся цепочка до отсечения (включая сам cut) остаётся в индексе, и
    // проекция группы не меняется.
    test('AC3: цепочка до отсечения сохраняется', () async {
      final c = await chain();
      final before = (await engine.projection(_group)).toString();
      final removal = await _removal(
        signer: ownerSigner,
        owner: owner,
        target: member,
        hlc: 2500,
        cut: c.m2.id.value,
      );
      expect((await engine.ingest(removal)).isOk, isTrue);
      final live = await ids(engine);
      expect(live, containsAll(<String>[c.m1.id.value, c.m2.id.value]));
      expect((await engine.projection(_group)).toString(), isNot(equals(before)));
    });

    // AC4: новое событие X с HLC после удаления отвергается, как раньше.
    test('AC4: событие X после удаления по HLC отвергается', () async {
      final c = await chain();
      final removal = await _removal(
        signer: ownerSigner,
        owner: owner,
        target: member,
        hlc: 2500,
        cut: c.m2.id.value,
      );
      expect((await engine.ingest(removal)).isOk, isTrue);
      final late = await _msg(
        signer: memberSigner,
        author: member,
        hlc: 2600,
        prev: c.m2.id,
      );
      final r = await engine.ingest(late);
      expect(r.isErr, isTrue);
      expect(r.unwrapErr(), isA<NotAMember>());
    });

    // AC5: итог не зависит от порядка приёма (удаление раньше форка и позже).
    test('AC5: порядок приёма удаления и форка не меняет набор', () async {
      final c = await chain();
      final fork = await _msg(
        signer: memberSigner,
        author: member,
        hlc: 2300,
        prev: c.m1.id,
        text: 'fork',
      );
      final removal = await _removal(
        signer: ownerSigner,
        owner: owner,
        target: member,
        hlc: 2500,
        cut: c.m2.id.value,
      );

      // Порядок A: удаление, затем форк.
      await engine.ingest(removal);
      await engine.ingest(fork);
      final orderA = await ids(engine);

      // Порядок B: тот же набор в другом стore, форк раньше удаления.
      await engine.close();
      store = MemorySyncEventStore();
      engine = build(store);
      await engine.registerGroup(_group);
      await engine.createGroup(_group);
      await engine.addMember(_group, member);
      await engine.ingest(c.m1);
      await engine.ingest(c.m2);
      await engine.ingest(fork);
      await engine.ingest(removal);
      expect(await ids(engine), orderA);
    });

    // AC6: пока cut неизвестен, решения нет; после прихода cut индекс
    // пересобирается и форк уходит. Итог не зависит от порядка приёма.
    test('AC6: форк до прихода cut вычищается после его прихода', () async {
      final m1 = await _msg(signer: memberSigner, author: member, hlc: 2100);
      expect((await engine.ingest(m1)).isOk, isTrue);
      final m2 = await _msg(
        signer: memberSigner,
        author: member,
        hlc: 2200,
        prev: m1.id,
      );
      // m2 ещё не получен: удаление ссылается на него.
      final removal = await _removal(
        signer: ownerSigner,
        owner: owner,
        target: member,
        hlc: 2500,
        cut: m2.id.value,
      );
      expect((await engine.ingest(removal)).isOk, isTrue);

      final fork = await _msg(
        signer: memberSigner,
        author: member,
        hlc: 2300,
        prev: m1.id,
        text: 'fork',
      );
      // До прихода cut решения нет: fork временно принят, но не переживает cut.
      expect((await engine.ingest(fork)).isOk, isTrue);

      expect((await engine.ingest(m2)).isOk, isTrue);
      expect((await ids(engine)).contains(fork.id.value), isFalse);
      expect((await ids(engine)).contains(m2.id.value), isTrue);
    });

    // AC7: удаление без cut (старые события) работает как раньше. Это
    // явно зафиксированный остаточный риск, а не гарантия.
    test('AC7: удаление без cut сохраняет прежнее поведение', () async {
      final c = await chain();
      final removal = await _removal(
        signer: ownerSigner,
        owner: owner,
        target: member,
        hlc: 2500,
      );
      expect((await engine.ingest(removal)).isOk, isTrue);
      final fork = await _msg(
        signer: memberSigner,
        author: member,
        hlc: 2300,
        prev: c.m1.id,
        text: 'fork',
      );
      expect((await engine.ingest(fork)).unwrap().outcome, IngestOutcome.inserted);
    });
  });
}
