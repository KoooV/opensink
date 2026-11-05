import 'package:core_domain/core_domain.dart';
import 'package:core_sync/core_sync.dart';
import 'package:test/test.dart';

import 'support/events.dart';
import 'support/memory_store.dart';
import 'support/test_signer.dart';

const _group = GroupId('g');
const _channel = ChannelId('c');
const _other = ChannelId('c2');
const _codec = ChatPayloadCodec();

void main() {
  group('удаление superseded-маркеров при приёме (core_sync)', () {
    late MemorySyncEventStore store;
    late UserId owner;
    late TestSigner ownerSigner;
    late SyncEngineImpl engine;
    late Set<String> baseline;

    setUp(() async {
      store = MemorySyncEventStore();
      owner = testAuthor(0);
      ownerSigner = TestSigner(owner.value);
      engine = SyncEngineImpl(
        store: store,
        signer: ownerSigner,
        localAuthor: owner,
        clock: HlcClock(nowMs: () => 1000),
      );
      await engine.registerGroup(_group);
      expect((await engine.createGroup(_group)).isOk, isTrue);
      baseline = await _allIds(store);
    });

    tearDown(() async {
      await engine.close();
    });

    Future<SyncEvent> readMark(int hlc, int counter, {ChannelId? channel}) =>
        signedEvent(
          signer: ownerSigner,
          author: owner,
          groupId: _group,
          channelId: channel ?? _channel,
          hlc: Hlc(hlc, counter),
          kind: SyncEventKind.readMarked,
          targetId: 'm-$hlc-$counter',
        );

    Future<SyncEvent> reaction(int hlc, int counter, String emoji) =>
        signedEvent(
          signer: ownerSigner,
          author: owner,
          groupId: _group,
          channelId: _channel,
          hlc: Hlc(hlc, counter),
          kind: SyncEventKind.messageReactionSet,
          targetId: 'msg-1',
          payload: _codec.encodeReaction(
            ReactionPayload(emoji: emoji, active: true),
          ),
        );

    Future<SyncEvent> message(int hlc) => signedEvent(
      signer: ownerSigner,
      author: owner,
      groupId: _group,
      channelId: _channel,
      hlc: Hlc(hlc, 0),
      kind: SyncEventKind.messageCreated,
      payload: _codec.encode(ChatPayload(text: 'hi $hlc')),
    );

    /// Идентификаторы событий, созданных тестом (без genesis группы).
    Future<Set<String>> storedIds() async =>
        (await _allIds(store)).difference(baseline);

    test('AC1: после приёма read-маркеров одного ключа остаётся только победитель', () async {
      final r1 = await readMark(1100, 0);
      final r2 = await readMark(1101, 0);
      final r3 = await readMark(1102, 0);
      for (final e in [r1, r2, r3]) {
        expect((await engine.ingest(e)).unwrap().isInserted, isTrue);
      }
      expect(await storedIds(), {r3.id.value});
      expect(await store.isCompacted(r1.id.value), isTrue);
      expect(await store.isCompacted(r2.id.value), isTrue);
    });

    test('AC2: поздно пришедший маркер ниже победителя сразу компактится', () async {
      final newer = await readMark(2000, 0);
      final older = await readMark(1500, 0);
      expect((await engine.ingest(newer)).unwrap().isInserted, isTrue);
      expect(
        (await engine.ingest(older)).unwrap().outcome,
        IngestOutcome.duplicate,
      );
      expect(await storedIds(), {newer.id.value});
      expect(await store.isCompacted(older.id.value), isTrue);
    });

    test('AC3: при равном physicalMs победитель выбирается по счётчику HLC', () async {
      final low = await readMark(3000, 0);
      final high = await readMark(3000, 1);
      expect((await engine.ingest(high)).isOk, isTrue);
      expect((await engine.ingest(low)).isOk, isTrue);
      expect(await storedIds(), {high.id.value});
    });

    test('AC4: реакции с разным emoji и read-маркеры другого канала не конкурируют', () async {
      final thumb1 = await reaction(4000, 0, '👍');
      final thumb2 = await reaction(4001, 0, '👍');
      final heart = await reaction(4000, 1, '❤');
      final readOther = await readMark(4002, 0, channel: _other);
      final readMain = await readMark(4003, 0);
      for (final e in [thumb1, thumb2, heart, readOther, readMain]) {
        expect((await engine.ingest(e)).isOk, isTrue);
      }
      expect(await storedIds(), {
        thumb2.id.value,
        heart.id.value,
        readOther.id.value,
        readMain.id.value,
      });
    });

    test('AC5: сообщения не компактятся, хранилище совпадает с compactChatMarks', () async {
      final msg = await message(5000);
      final r1 = await readMark(5001, 0);
      final r2 = await readMark(5002, 0);
      for (final e in [msg, r1, r2]) {
        expect((await engine.ingest(e)).isOk, isTrue);
      }
      expect(await storedIds(), {msg.id.value, r2.id.value});
    });

    test('AC6: после перезапуска узла победитель не меняется', () async {
      final low = await readMark(6000, 0);
      final high = await readMark(6000, 1);
      expect((await engine.ingest(high)).isOk, isTrue);
      await engine.close();

      final fresh = SyncEngineImpl(
        store: store,
        signer: ownerSigner,
        localAuthor: owner,
        clock: HlcClock(nowMs: () => 1000),
      );
      addTearDown(fresh.close);
      await fresh.registerGroup(_group);

      expect((await fresh.ingest(low)).isOk, isTrue);
      expect(await storedIds(), {high.id.value});
      expect(await store.isCompacted(low.id.value), isTrue);
    });

    test('AC7: повторная доставка уже компактного маркера не пишет и не воскрешает', () async {
      final r1 = await readMark(7000, 0);
      final r2 = await readMark(7001, 0);
      expect((await engine.ingest(r1)).isOk, isTrue);
      expect((await engine.ingest(r2)).isOk, isTrue);
      final before = await storedIds();
      final again = (await engine.ingest(r1)).unwrap();
      expect(again.outcome, IngestOutcome.duplicate);
      expect(await storedIds(), before);
    });
  });
}

Future<Set<String>> _allIds(MemorySyncEventStore store) async =>
    (await store.groupEvents(_group)).map((r) => r.id).toSet();
