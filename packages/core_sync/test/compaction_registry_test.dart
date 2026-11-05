import 'package:core_domain/core_domain.dart';
import 'package:core_sync/core_sync.dart';
import 'package:test/test.dart';

import 'support/memory_store.dart';
import 'support/test_signer.dart';

void main() {
  group('реестр компакции в конвейере приёма (core_sync)', () {
    late MemorySyncEventStore store;
    late UserId owner;
    late TestSigner ownerSigner;
    late HlcClock clock;
    late SyncEngineImpl engine;
    const group = GroupId('g');
    const channel = ChannelId('c');

    setUp(() async {
      store = MemorySyncEventStore();
      owner = testAuthor(0);
      ownerSigner = TestSigner(owner.value);
      clock = HlcClock(nowMs: () => 1000);
      engine = SyncEngineImpl(
        store: store,
        signer: ownerSigner,
        localAuthor: owner,
        clock: clock,
      );
      await engine.registerGroup(group);
      expect((await engine.createGroup(group)).isOk, isTrue);
    });

    tearDown(() async {
      await engine.close();
    });

    CompactedMark markOf(SyncEvent event) => CompactedMark(
      id: event.id.value,
      groupId: group,
      channelId: channel,
      author: event.authorId.value,
      physicalMs: event.hlc.physicalMs,
      counter: event.hlc.counter,
    );

    test('AC5: компактный id приходит повторно и отклоняется как duplicate, без записи', () async {
      final created = (await engine.postMessage(group, channel, 'hi')).unwrap();
      expect(await store.supersede(markOf(created)), isTrue);
      final sizeAfterCompaction = store.length;

      // Свежий движок: кэш в памяти пуст, решает только конвейер и реестр.
      final fresh = SyncEngineImpl(
        store: store,
        signer: ownerSigner,
        localAuthor: owner,
        clock: clock,
      );
      addTearDown(fresh.close);
      await fresh.registerGroup(group);

      final result = await fresh.ingest(created);
      expect(result.unwrap().outcome, IngestOutcome.duplicate);
      expect(store.length, sizeAfterCompaction);
      expect(await store.eventById(created.id.value), isNull);
    });

    test('AC6: подделка с компактным id отсекается проверкой подписи до реестра', () async {
      final created = (await engine.postMessage(group, channel, 'hi')).unwrap();
      expect(await store.supersede(markOf(created)), isTrue);

      final forged = created.copyWith(signature: 'deadbeef');
      final fresh = SyncEngineImpl(
        store: store,
        signer: ownerSigner,
        localAuthor: owner,
        clock: clock,
      );
      addTearDown(fresh.close);
      await fresh.registerGroup(group);

      final result = await fresh.ingest(forged);
      expect(result.isErr, isTrue);
      expect(result.unwrapErr(), isA<InvalidSignature>());
    });
  });
}
