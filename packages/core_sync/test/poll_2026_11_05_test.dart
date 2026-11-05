import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:core_domain/core_domain.dart';
import 'package:core_sync/core_sync.dart';
import 'package:test/test.dart';

import 'support/ed25519_identity.dart';
import 'support/events.dart';
import 'support/memory_store.dart';
import 'support/simulator.dart';

const _channel = ChannelId('general');

Future<SyncEvent> _readMark(
  Signer signer,
  UserId author,
  GroupId group,
  int hlc,
  String target,
) {
  return signedEvent(
    signer: signer,
    author: author,
    groupId: group,
    channelId: _channel,
    hlc: Hlc(hlc, 0),
    kind: SyncEventKind.readMarked,
    targetId: target,
  );
}

void main() {
  group('компакция маркеров: ключ включает groupId', () {
    test('одинаковые канал и автор в двух группах не схлопываются', () async {
      final identity = await Ed25519Identity.create(0);
      const g1 = GroupId('g1');
      const g2 = GroupId('g2');

      final inG1 = await _readMark(
        identity.signer,
        identity.author,
        g1,
        10,
        'm1',
      );
      final inG2 = await _readMark(
        identity.signer,
        identity.author,
        g2,
        20,
        'm2',
      );

      final kept = compactChatMarks([inG1, inG2])
          .map((e) => e.id.value)
          .toSet();
      expect(kept, {inG1.id.value, inG2.id.value});
    });
  });

  group('SyncIngestPipeline: membership до rate-check', () {
    test('не-член не создаёт окно и не вытесняет окно члена', () async {
      final store = MemorySyncEventStore();
      final member = await Ed25519Identity.create(0);
      final outsider = await Ed25519Identity.create(1);
      const group = GroupId('g');
      var now = 1000;

      final pipeline = SyncIngestPipeline(
        store: store,
        signer: member.signer,
        membershipCheck: (event) => event.authorId == member.author
            ? MembershipStatus.member
            : MembershipStatus.notMember,
        nowMs: () => now,
        maxEventsPerAuthorPerWindow: 1,
        maxAuthorWindows: 1,
        authorRateWindow: const Duration(seconds: 10),
      );

      Future<SyncEvent> event(Ed25519Identity who, String text) async {
        now += 1;
        return signedEvent(
          signer: who.signer,
          author: who.author,
          groupId: group,
          channelId: _channel,
          hlc: Hlc(now, 0),
          kind: SyncEventKind.messageCreated,
          payload: Uint8List.fromList(utf8.encode(text)),
        );
      }

      expect((await pipeline.ingest(await event(member, 'a'))).isOk, isTrue);

      final rejected = await pipeline.ingest(await event(outsider, 'x'));
      expect(rejected.unwrapErr(), isA<NotAMember>());

      final limited = await pipeline.ingest(await event(member, 'b'));
      expect(limited.unwrapErr(), isA<AuthorRateLimited>());
    });
  });

  group('SyncIngestPipeline: окно списывается у принимаемых событий', () {
    test('pending от неизвестного автора учитывается в окне', () async {
      final store = MemorySyncEventStore();
      final stranger = await Ed25519Identity.create(2);
      var now = 1000;
      final pipeline = SyncIngestPipeline(
        store: store,
        signer: stranger.signer,
        membershipCheck: (_) => MembershipStatus.unknown,
        nowMs: () => now,
        maxEventsPerAuthorPerWindow: 1,
      );
      Future<SyncEvent> event(String text) async {
        now += 1;
        return signedEvent(
          signer: stranger.signer,
          author: stranger.author,
          groupId: const GroupId('g'),
          channelId: _channel,
          hlc: Hlc(now, 0),
          kind: SyncEventKind.messageCreated,
          payload: Uint8List.fromList(utf8.encode(text)),
        );
      }

      final first = await pipeline.ingest(await event('a'));
      expect(first.unwrap().outcome, IngestOutcome.pending);
      final second = await pipeline.ingest(await event('b'));
      expect(second.unwrapErr(), isA<AuthorRateLimited>());
    });

    test('дубликат не расходует окно автора', () async {
      final store = MemorySyncEventStore();
      final member = await Ed25519Identity.create(0);
      var now = 1000;
      final pipeline = SyncIngestPipeline(
        store: store,
        signer: member.signer,
        membershipCheck: (_) => MembershipStatus.member,
        nowMs: () => now,
        maxEventsPerAuthorPerWindow: 2,
      );
      Future<SyncEvent> event(String text) async {
        now += 1;
        return signedEvent(
          signer: member.signer,
          author: member.author,
          groupId: const GroupId('g'),
          channelId: _channel,
          hlc: Hlc(now, 0),
          kind: SyncEventKind.messageCreated,
          payload: Uint8List.fromList(utf8.encode(text)),
        );
      }

      final first = await event('a');
      expect((await pipeline.ingest(first)).isOk, isTrue);
      final dup = await pipeline.ingest(first);
      expect(dup.unwrap().outcome, IngestOutcome.duplicate);
      expect((await pipeline.ingest(await event('b'))).isOk, isTrue);
      expect(
        (await pipeline.ingest(await event('c'))).unwrapErr(),
        isA<AuthorRateLimited>(),
      );
    });
  });

  group('range-ответ под ingress-лимитом', () {
    test('солицитованные события диапазона не теряются', () async {
      final pair = await _SyncPair.create(receiverLimit: 3);
      expect(pair.sb.length, pair.sa.length);

      pair.advance(11000);
      pair.net.loss = 1.0;
      for (var i = 0; i < 10; i++) {
        expect(
          (await pair.a.postMessage(pair.group, _channel, 'm$i')).isOk,
          isTrue,
        );
      }
      pair.net.loss = 0;

      await pair.b.requestHistory(pair.group);
      await pair.pump();

      expect(pair.sb.length, pair.sa.length);
    });

    test('подделанный requestId не обходит лимит', () async {
      final pair = await _SyncPair.create(receiverLimit: 3);
      pair.advance(11000);
      final author = await Ed25519Identity.create(0);
      final events = <SyncEvent>[];
      for (var i = 0; i < 5; i++) {
        events.add(
          await signedEvent(
            signer: author.signer,
            author: author.author,
            groupId: pair.group,
            channelId: _channel,
            hlc: Hlc(pair.now + i, 0),
            kind: SyncEventKind.messageCreated,
            payload: Uint8List.fromList(utf8.encode('f$i')),
          ),
        );
      }
      final before = pair.sb.length;
      final bytes = const SyncFrameCodec().encode(
        EventsFrame(requestId: 'forged', groupId: pair.group, events: events),
      );
      pair.net.send(0, 1, bytes.unwrap());
      await pair.pump();

      expect(pair.sb.length - before, 3);
    });

    test('не солицитованные события остаются под лимитом', () async {
      final pair = await _SyncPair.create(receiverLimit: 3);
      pair.advance(11000);
      final author = await Ed25519Identity.create(0);

      final results = <Result<IngestResult, SyncError>>[];
      for (var i = 0; i < 4; i++) {
        final event = await signedEvent(
          signer: author.signer,
          author: author.author,
          groupId: pair.group,
          channelId: _channel,
          hlc: Hlc(pair.now + i, 0),
          kind: SyncEventKind.messageCreated,
          payload: Uint8List.fromList(utf8.encode('u$i')),
        );
        results.add(await pair.b.ingest(event));
      }
      expect(results.last.unwrapErr(), isA<AuthorRateLimited>());
    });
  });

  group('квоты DI', () {
    test('групповая квота задана, не больше общей и вмещает один файл', () {
      expect(
        defaultBlobGroupQuotaBytes,
        lessThanOrEqualTo(defaultBlobStoreQuotaBytes),
      );
      expect(
        defaultBlobGroupQuotaBytes,
        greaterThanOrEqualTo(FileLimits.maxFileBytes),
      );
    });
  });
}

/// Два реплики с ручным временем; приёмник b с заданным ingress-лимитом.
class _SyncPair {
  _SyncPair._(
    this.a,
    this.b,
    this.sa,
    this.sb,
    this.net,
    this._time,
    this.group,
  );

  final SyncEngineImpl a;
  final SyncEngineImpl b;
  final MemorySyncEventStore sa;
  final MemorySyncEventStore sb;
  final SimulatedNetwork net;
  final GroupId group;
  final _Clock _time;

  int get now => _time.value;
  void advance(int ms) => _time.value += ms;

  static Future<_SyncPair> create({required int receiverLimit}) async {
    final time = _Clock();
    final net = SimulatedNetwork(Random(3));
    final ia = await Ed25519Identity.create(0);
    final ib = await Ed25519Identity.create(1);
    final sa = MemorySyncEventStore();
    final sb = MemorySyncEventStore();
    final a = SyncEngineImpl(
      store: sa,
      signer: ia.signer,
      localAuthor: ia.author,
      nowMs: () => time.value,
      priorityWindow: 8,
      maxBatchSize: 4,
    );
    final b = SyncEngineImpl(
      store: sb,
      signer: ib.signer,
      localAuthor: ib.author,
      nowMs: () => time.value,
      priorityWindow: 8,
      maxBatchSize: 4,
      maxEventsPerAuthorPerWindow: receiverLimit,
    );
    final pair = _SyncPair._(a, b, sa, sb, net, time, const GroupId('group-1'));
    await a.attach(
      SimulatedLink(network: net, from: 0, to: 1, peerId: ib.author.value),
    );
    await b.attach(
      SimulatedLink(network: net, from: 1, to: 0, peerId: ia.author.value),
    );
    await a.registerGroup(pair.group);
    await b.registerGroup(pair.group);
    await pair.pump();
    await a.createGroup(pair.group);
    await pair.pump();
    await a.addMember(pair.group, ib.author);
    await pair.pump();
    await a.createChannel(pair.group, _channel, name: 'general');
    await pair.pump();
    await a.runAntiEntropy();
    await pair.pump();
    return pair;
  }

  Future<void> pump() async {
    for (var i = 0; i < 200; i++) {
      final had = net.queueLength;
      await net.flush();
      await Future.wait([a.drain(), b.drain()]);
      await Future<void>.delayed(Duration.zero);
      if (net.queueLength == 0 && had == 0) return;
    }
    throw StateError('network did not settle');
  }
}

class _Clock {
  int value = 1700000000000;
}
