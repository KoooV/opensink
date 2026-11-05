import 'dart:async';
import 'dart:typed_data';

import 'package:core_domain/core_domain.dart';
import 'package:core_sync/core_sync.dart';
import 'package:test/test.dart';

import 'support/events.dart';
import 'support/memory_store.dart';
import 'support/test_signer.dart';

/// Линк, в который тест может подать входящий кадр.
class PushLink implements SyncLink {
  PushLink();

  @override
  final String peerId = 'peer';

  final List<Uint8List> sent = [];
  final StreamController<Uint8List> _incoming =
      StreamController<Uint8List>.broadcast();

  @override
  Stream<Uint8List> get incoming => _incoming.stream;

  @override
  Future<void> send(Uint8List bytes) async => sent.add(bytes);

  @override
  Future<void> close() async {
    if (!_incoming.isClosed) await _incoming.close();
  }

  void push(SyncFrame frame) {
    _incoming.add(const SyncFrameCodec().encode(frame).unwrap());
  }

  List<T> allSent<T extends SyncFrame>() => sent
      .map((bytes) => const SyncFrameCodec().decode(bytes).unwrap())
      .whereType<T>()
      .toList();

  T lastSent<T extends SyncFrame>() {
    final frames = sent
        .map((bytes) => const SyncFrameCodec().decode(bytes).unwrap())
        .whereType<T>()
        .toList();
    return frames.last;
  }
}

/// Считает чтения группы и может приостановить `eventById` для заданного id.
class ProbeStore extends MemorySyncEventStore {
  int groupReads = 0;
  String? blockedId;
  final Completer<void> reached = Completer<void>();
  final Completer<void> release = Completer<void>();

  @override
  Future<List<EventRecord>> groupEvents(
    GroupId groupId, {
    int? limit,
    int? offset,
  }) {
    groupReads++;
    return super.groupEvents(groupId, limit: limit, offset: offset);
  }

  @override
  Future<EventRecord?> eventById(String id) async {
    if (id == blockedId && !reached.isCompleted) {
      reached.complete();
      await release.future;
    }
    return super.eventById(id);
  }
}

void main() {
  const kGroup = GroupId('g');
  const channel = ChannelId('c');

  group('review 2026-11-05: core_sync открытые пункты', () {
    late ProbeStore store;
    late TestSigner signer;
    late UserId owner;
    late int now;
    late SyncEngineImpl engine;

    setUp(() {
      store = ProbeStore();
      owner = testAuthor(0);
      signer = TestSigner(owner.value);
      now = 1000000;
      engine = SyncEngineImpl(
        store: store,
        signer: signer,
        localAuthor: owner,
        nowMs: () => now,
        maxEventsPerAuthorPerWindow: 3,
        authorRateWindow: const Duration(seconds: 10),
      );
    });

    tearDown(() async {
      await engine.close();
    });

    Future<SyncEvent> message(String text, int hlcMs) {
      return signedEvent(
        signer: signer,
        author: owner,
        groupId: kGroup,
        hlc: Hlc(hlcMs, 0),
        kind: SyncEventKind.messageCreated,
        channelId: channel,
        payload: Uint8List.fromList(text.codeUnits),
      );
    }

    // AC1: envelope и подпись проверяются до загрузки группы из стора.
    test(
      'AC1: неверная подпись чужой группы не грузит группу из стора',
      () async {
        final valid = await message('x', now);
        final forged = valid.copyWith(
          signature: (await message('y', now + 1)).signature,
        );

        final result = await engine.ingest(forged);

        expect(result.isErr, isTrue);
        expect(result.unwrapErr(), isA<InvalidSignature>());
        expect(store.groupReads, 0);
      },
    );

    // AC2: смена корня во время await не оставляет событие в сторе.
    test(
      'AC2: pin корня во время приёма не оставляет чужой genesis в сторе',
      () async {
        final a = await signedEvent(
          signer: signer,
          author: owner,
          groupId: kGroup,
          hlc: Hlc(now, 0),
          kind: SyncEventKind.groupCreated,
          payload: Uint8List(0),
        );
        final b = await signedEvent(
          signer: signer,
          author: owner,
          groupId: kGroup,
          hlc: Hlc(now + 1, 0),
          kind: SyncEventKind.groupCreated,
          payload: Uint8List(0),
        );
        store.blockedId = a.id.value;

        final future = engine.ingest(a);
        await store.reached.future;
        expect((await engine.pinGroupRoot(kGroup, b.id)).isOk, isTrue);
        store.release.complete();
        final result = await future;

        expect(result.isErr, isTrue);
        expect(result.unwrapErr(), isA<ForeignGroupRoot>());
        expect(await store.eventById(a.id.value), isNull);
      },
    );

    // AC3: range-состояние живёт TTL, после него солицитованный обход пропадает.
    test('AC3: range-ответ внутри TTL обходит лимит автора', () async {
      await engine.createGroup(kGroup);
      await engine.createChannel(kGroup, channel, name: 'general');
      final link = PushLink();
      await engine.attach(link);
      await engine.drain();
      await engine.requestHistory(kGroup);
      await engine.drain();
      final requestId = link.lastSent<RangeRequestFrame>().requestId;

      final before = store.length;
      link.push(
        EventsFrame(
          requestId: requestId,
          groupId: kGroup,
          events: [
            for (var i = 0; i < 4; i++) await message('m$i', now + 1 + i),
          ],
          more: false,
        ),
      );
      await engine.drain();

      expect(store.length - before, 4);
    });

    test('AC3: range-ответ после TTL идёт под обычным лимитом', () async {
      await engine.createGroup(kGroup);
      await engine.createChannel(kGroup, channel, name: 'general');
      final link = PushLink();
      await engine.attach(link);
      await engine.drain();
      await engine.requestHistory(kGroup);
      await engine.drain();
      final requestId = link.lastSent<RangeRequestFrame>().requestId;

      now += 61000;
      final before = store.length;
      link.push(
        EventsFrame(
          requestId: requestId,
          groupId: kGroup,
          events: [
            for (var i = 0; i < 4; i++) await message('m$i', now + 1 + i),
          ],
          more: false,
        ),
      );
      await engine.drain();

      expect(store.length - before, 3);
    });

    // AC4: window-ответ на наш WindowRequest принимает до limit событий мимо
    // ingress-лимита.
    test(
      'AC4: window-ответ на свой запрос обходит лимит в пределах limit',
      () async {
        await engine.createGroup(kGroup);
        await engine.createChannel(kGroup, channel, name: 'general');
        final link = PushLink();
        await engine.attach(link);
        await engine.drain();
        await engine.loadChannelWindow(kGroup, channel, limit: 5);
        await engine.drain();
        final requestId = link.lastSent<WindowRequestFrame>().requestId;

        final before = store.length;
        link.push(
          EventsFrame(
            requestId: requestId,
            groupId: kGroup,
            events: [
              for (var i = 0; i < 5; i++) await message('w$i', now + 1 + i),
            ],
            more: false,
          ),
        );
        await engine.drain();

        expect(store.length - before, 5);
      },
    );

    // AC5: сверх limit window-ответ подчиняется обычному лимиту автора.
    test('AC5: window-ответ сверх limit идёт под обычным лимитом', () async {
      await engine.createGroup(kGroup);
      await engine.createChannel(kGroup, channel, name: 'general');
      final link = PushLink();
      await engine.attach(link);
      await engine.drain();
      await engine.loadChannelWindow(kGroup, channel, limit: 5);
      await engine.drain();
      final requestId = link.lastSent<WindowRequestFrame>().requestId;

      final before = store.length;
      link.push(
        EventsFrame(
          requestId: requestId,
          groupId: kGroup,
          events: [
            for (var i = 0; i < 7; i++) await message('w$i', now + 1 + i),
          ],
          more: false,
        ),
      );
      await engine.drain();

      // 5 мимо лимита; из двух оставшихся лимит (3 - 2 уже использованы)
      // пропускает одно.
      expect(store.length - before, 6);
    });
    // AC6: range-запрос, инициированный сводкой пира, не обходит лимит автора.
    test(
      'AC6: ответ на запрос от сводки пира идёт под обычным лимитом',
      () async {
        await engine.createGroup(kGroup);
        await engine.createChannel(kGroup, channel, name: 'general');
        final link = PushLink();
        await engine.attach(link);
        await engine.drain();
        final sent = link.allSent<SummaryFrame>().length;
        link.push(
          const SummaryFrame(
            groupId: kGroup,
            ranges: [
              RangeDigest(
                fromHlc: 0,
                toHlc: 9000000,
                count: 999,
                hashHex: 'ff',
              ),
            ],
          ),
        );
        await engine.drain();
        expect(link.allSent<SummaryFrame>().length, sent);
        final requestId = link.lastSent<RangeRequestFrame>().requestId;

        final before = store.length;
        link.push(
          EventsFrame(
            requestId: requestId,
            groupId: kGroup,
            events: [
              for (var i = 0; i < 4; i++) await message('s$i', now + 1 + i),
            ],
            more: false,
          ),
        );
        await engine.drain();

        // Лимит 3, уже использованы 2 (createGroup, createChannel): проходит 1.
        expect(store.length - before, 1);
      },
    );

    // AC7: состояние открытых запросов ограничено; вытесненный запрос
    // не получает обхода.
    test('AC7: старейший range-запрос вытесняется при переполнении', () async {
      await engine.createGroup(kGroup);
      await engine.createChannel(kGroup, channel, name: 'general');
      final link = PushLink();
      await engine.attach(link);
      await engine.drain();
      for (var i = 0; i <= maxOpenRangeRequests; i++) {
        await engine.requestHistory(kGroup);
      }
      await engine.drain();
      final requests = link.allSent<RangeRequestFrame>();
      final evicted = requests.first.requestId;
      final kept = requests.last.requestId;

      Future<int> deliver(String requestId, String tag) async {
        final before = store.length;
        link.push(
          EventsFrame(
            requestId: requestId,
            groupId: kGroup,
            events: [
              for (var i = 0; i < 4; i++) await message('$tag$i', now + 1 + i),
            ],
            more: false,
          ),
        );
        await engine.drain();
        return store.length - before;
      }

      expect(await deliver(evicted, 'e'), 1);
      // Свежий запрос сохраняет обход: 4 мимо лимита.
      expect(await deliver(kept, 'k'), 4);
    });
  });

  group('review 2026-11-05: идентичность автора', () {
    test('AC8: автор в верхнем регистре отклоняется', () async {
      final store = ProbeStore();
      final owner = testAuthor(0);
      final signer = TestSigner(owner.value);
      final engine = SyncEngineImpl(
        store: store,
        signer: signer,
        localAuthor: owner,
        nowMs: () => 1000000,
      );
      addTearDown(engine.close);
      final upper = UserId(owner.value.toUpperCase());
      final event = await signedEvent(
        signer: signer,
        author: upper,
        groupId: kGroup,
        hlc: const Hlc(1000000, 0),
        kind: SyncEventKind.groupCreated,
        payload: Uint8List(0),
      );

      final result = await engine.ingest(event);

      expect(result.isErr, isTrue);
      expect(result.unwrapErr(), isA<InvalidEventAuthor>());
      expect(store.length, 0);
    });
  });
}
