import 'dart:convert';
import 'dart:typed_data';

import 'package:core_domain/core_domain.dart';
import 'package:core_sync/core_sync.dart';
import 'package:test/test.dart';

import 'support/events.dart';
import 'support/memory_store.dart';
import 'support/test_signer.dart';

// Квота pending на автора по умолчанию: 64 (см. defaultMaxPendingPerAuthor).
const _cap = 64;
const _group = GroupId('g');
const _channel = ChannelId('c');

Future<SyncEvent> _unknownMsg(
  UserId author,
  TestSigner signer,
  int hlc,
  String text,
) => signedEvent(
  signer: signer,
  author: author,
  groupId: _group,
  hlc: Hlc(hlc, 0),
  kind: SyncEventKind.messageCreated,
  channelId: _channel,
  payload: Uint8List.fromList(utf8.encode(text)),
);

void main() {
  group('pending quota per author and membership by full timeline', () {
    late MemorySyncEventStore store;
    late HlcClock clock;
    late SyncEngineImpl engine;
    late UserId owner;
    late TestSigner ownerSigner;
    var now = 1000;

    SyncEngineImpl build({
      required MemorySyncEventStore onStore,
      int maxPendingEvents = 2048,
    }) => SyncEngineImpl(
      store: onStore,
      signer: ownerSigner,
      localAuthor: owner,
      clock: clock,
      nowMs: () => now,
      maxPendingEvents: maxPendingEvents,
    );

    setUp(() async {
      store = MemorySyncEventStore();
      now = 1000;
      clock = HlcClock(nowMs: () => now);
      owner = testAuthor(0);
      ownerSigner = TestSigner(owner.value);
      engine = build(onStore: store);
      await engine.registerGroup(_group);
      expect((await engine.createGroup(_group)).isOk, isTrue);
    });

    tearDown(() async {
      await engine.close();
    });

    // AC1: 65-е pending автора отвергается, стор не растёт.
    test('AC1: pending автора сверх квоты отвергается', () async {
      final sybil = testAuthor(10);
      final signer = TestSigner(sybil.value);
      for (var i = 0; i < _cap; i++) {
        final r = await engine.ingest(
          await _unknownMsg(sybil, signer, 1100 + i, 'p$i'),
        );
        expect(r.unwrap().outcome, IngestOutcome.pending);
      }
      final over = await engine.ingest(
        await _unknownMsg(sybil, signer, 1500, 'over'),
      );
      expect(over.isErr, isTrue);
      expect(over.unwrapErr().toString(), contains('PendingAuthorQuotaExceeded'));
      expect(store.pendingLength, _cap);
    });

    // AC2: исчерпанная квота одного автора не блокирует другого.
    test('AC2: флуд одного автора не блокирует pending других', () async {
      final sybil = testAuthor(10);
      final signer = TestSigner(sybil.value);
      for (var i = 0; i < _cap; i++) {
        await engine.ingest(await _unknownMsg(sybil, signer, 1100 + i, 'p$i'));
      }
      final legit = testAuthor(11);
      final legitSigner = TestSigner(legit.value);
      final accepted = await engine.ingest(
        await _unknownMsg(legit, legitSigner, 1200, 'legit'),
      );
      expect(accepted.isOk, isTrue);
      expect(accepted.unwrap().outcome, IngestOutcome.pending);
      final over = await engine.ingest(
        await _unknownMsg(sybil, signer, 1500, 'over'),
      );
      expect(over.unwrapErr().toString(), contains('PendingAuthorQuotaExceeded'));
    });

    // AC3: при переполнении глобального pending вытесняется автор с наибольшим
    // числом pending; единственное pending легитимного автора выживает.
    test('AC3: вытеснение бьёт по автору с наибольшей очередью', () async {
      final small = MemorySyncEventStore();
      final e2 = build(onStore: small, maxPendingEvents: 4);
      await e2.registerGroup(_group);
      expect((await e2.createGroup(_group)).isOk, isTrue);

      final legit = testAuthor(20);
      final legitEvent = await _unknownMsg(
        legit,
        TestSigner(legit.value),
        1100,
        'legit',
      );
      expect((await e2.ingest(legitEvent)).isOk, isTrue);

      for (var a = 21; a <= 23; a++) {
        final s = testAuthor(a);
        final signer = TestSigner(s.value);
        for (var i = 0; i < 2; i++) {
          await e2.ingest(await _unknownMsg(s, signer, 1101 + i, 'f$a-$i'));
        }
      }
      expect(small.pendingLength, lessThanOrEqualTo(4));

      expect((await e2.addMember(_group, legit)).isOk, isTrue);
      final ids = (await e2.allEvents(
        _group,
      )).map((e) => e.id.value).toList();
      expect(ids, contains(legitEvent.id.value));
      await e2.close();
    });

    // AC4: повтор уже pending-события не занимает квоту.
    test('AC4: дубликат pending не расходует квоту', () async {
      final sybil = testAuthor(10);
      final signer = TestSigner(sybil.value);
      final first = await _unknownMsg(sybil, signer, 1100, 'p0');
      await engine.ingest(first);
      for (var i = 1; i < _cap - 1; i++) {
        await engine.ingest(await _unknownMsg(sybil, signer, 1100 + i, 'p$i'));
      }
      final dup = await engine.ingest(first);
      expect(dup.unwrap().outcome, IngestOutcome.pending);
      final last = await engine.ingest(
        await _unknownMsg(sybil, signer, 1400, 'last'),
      );
      expect(last.isOk, isTrue);
      expect(last.unwrap().outcome, IngestOutcome.pending);
      final over = await engine.ingest(
        await _unknownMsg(sybil, signer, 1500, 'over'),
      );
      expect(over.unwrapErr().toString(), contains('PendingAuthorQuotaExceeded'));
    });

    // AC5: когда membership появилось, все pending автора применяются.
    test('AC5: membership применяет все pending автора', () async {
      final sybil = testAuthor(10);
      final signer = TestSigner(sybil.value);
      final ids = <String>[];
      for (var i = 0; i < _cap; i++) {
        final e = await _unknownMsg(sybil, signer, 1100 + i, 'p$i');
        ids.add(e.id.value);
        await engine.ingest(e);
      }
      expect(store.pendingLength, _cap);
      // Membership с HLC раньше pending (1000 < 1100), иначе по HLC они не применяются.
      expect((await engine.addMember(_group, sybil)).isOk, isTrue);
      expect(store.pendingLength, 0);
      final applied = (await engine.allEvents(_group)).map((e) => e.id.value);
      expect(applied, containsAll(ids));
    });

    // AC6: квота восстанавливается из стора после перезапуска.
    test('AC6: квота переживает перезапуск', () async {
      final sybil = testAuthor(10);
      final signer = TestSigner(sybil.value);
      for (var i = 0; i < _cap; i++) {
        await engine.ingest(await _unknownMsg(sybil, signer, 1100 + i, 'p$i'));
      }
      final restarted = build(onStore: store);
      await restarted.registerGroup(_group);
      final over = await restarted.ingest(
        await _unknownMsg(sybil, signer, 1500, 'over'),
      );
      expect(over.isErr, isTrue);
      expect(over.unwrapErr().toString(), contains('PendingAuthorQuotaExceeded'));
      await restarted.close();
    });

    // AC7: членство проверяется по полному таймлайну, а не по моменту прихода.
    // Событие члена с HLC 3000 принято до того, как пришёл memberRemoved с
    // HLC 2500. После прихода удаления событие не входит в проекцию, и
    // перезапуск даёт тот же набор.
    test('AC7: событие после удаления по HLC уходит из индекса', () async {
      now = 2000;
      final member = testAuthor(1);
      final memberSigner = TestSigner(member.value);
      expect((await engine.addMember(_group, member)).isOk, isTrue);

      final late = await signedEvent(
        signer: memberSigner,
        author: member,
        groupId: _group,
        hlc: const Hlc(3000, 0),
        kind: SyncEventKind.messageCreated,
        channelId: _channel,
        payload: Uint8List.fromList(utf8.encode('late')),
      );
      expect((await engine.ingest(late)).unwrap().outcome, IngestOutcome.inserted);

      final removal = await signedEvent(
        signer: ownerSigner,
        author: owner,
        groupId: _group,
        hlc: const Hlc(2500, 0),
        kind: SyncEventKind.memberRemoved,
        targetId: member.value,
      );
      expect((await engine.ingest(removal)).isOk, isTrue);

      final live = (await engine.allEvents(
        _group,
      )).map((e) => e.id.value).toList();
      expect(live, isNot(contains(late.id.value)));

      final restarted = build(onStore: store);
      await restarted.registerGroup(_group);
      final after = (await restarted.allEvents(
        _group,
      )).map((e) => e.id.value).toList();
      expect(after, live);
      await restarted.close();
    });
  });
}
