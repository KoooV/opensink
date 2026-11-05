import 'dart:typed_data';

import 'package:core_domain/core_domain.dart';
import 'package:core_sync/core_sync.dart';
import 'package:test/test.dart';

import 'support/ed25519_identity.dart';
import 'support/memory_store.dart';

// Приёмка Layer-10 (docs/Layer-10.md). Каждый тест — один критерий.

const _group = GroupId('layer10-accept-group');
const _channel = ChannelId('general');

Future<({Ed25519Identity identity, SyncEngineImpl engine})> _replica(
  int index,
  int Function() nowMs,
) async {
  final identity = await Ed25519Identity.create(index);
  final engine = SyncEngineImpl(
    store: MemorySyncEventStore(),
    signer: identity.signer,
    localAuthor: identity.author,
    nowMs: nowMs,
  );
  return (identity: identity, engine: engine);
}

Uint8List _bytes(int length, int seed) =>
    Uint8List.fromList(List<int>.generate(length, (i) => (i * 31 + seed) & 0xff));

/// Источник, отдающий испорченные данные для всех чанков.
class _CorruptSource implements BlobSource {
  _CorruptSource(this.store);
  final BlobStore store;
  @override
  String get peerId => 'corrupt';

  @override
  Future<List<int>?> fetchChunk(String fileId, int index) async {
    final data = await store.readChunk(fileId, index);
    if (data == null) return null;
    final copy = List<int>.from(data);
    copy[copy.length - 1] ^= 0x5a;
    return copy;
  }
}

/// Источник, честно отдающий чанки и считающий параллельность запросов.
class _CountingSource implements BlobSource {
  _CountingSource(this.peerId, this.store);
  @override
  final String peerId;
  final BlobStore store;
  int inFlight = 0;
  int maxInFlight = 0;

  @override
  Future<List<int>?> fetchChunk(String fileId, int index) async {
    inFlight++;
    if (inFlight > maxInFlight) maxInFlight = inFlight;
    await Future<void>.delayed(Duration.zero);
    inFlight--;
    return store.readChunk(fileId, index);
  }
}

void main() {
  test('AC1 чат: лимит отправки по автору = ChatLimits.maxMessagesPerMinute', () async {
    var now = 1000;
    final a = await _replica(0, () => now);
    await a.engine.createGroup(_group);
    final chat = ChatServiceImpl(
      engine: a.engine,
      localUser: a.identity.author,
      nowMs: () => now,
    );

    for (var i = 0; i < ChatLimits.maxMessagesPerMinute; i++) {
      final ok = await chat.send(_group, _channel, 'm$i');
      expect(ok.isOk, isTrue, reason: 'сообщение $i должно пройти');
    }
    final over = await chat.send(_group, _channel, 'overflow');
    expect(over.unwrapErr(), isA<RateLimited>());

    now += const Duration(minutes: 1).inMilliseconds;
    final afterWindow = await chat.send(_group, _channel, 'next');
    expect(afterWindow.isOk, isTrue);
  });

  test('AC2 чат: typing и presence не попадают в лог синхронизации', () async {
    var now = 1000;
    final a = await _replica(0, () => now);
    await a.engine.createGroup(_group);
    final bus = FakeEphemeralChatBus();
    final chat = ChatServiceImpl(
      engine: a.engine,
      localUser: a.identity.author,
      bus: bus,
      nowMs: () => now,
    );
    final presence = PresenceServiceImpl(
      bus: bus,
      localUser: a.identity.author,
      nowMs: () => now,
    );
    final before = (await a.engine.allEvents(_group)).length;

    await chat.setTyping(_group, _channel, true);
    await presence.setStatus(UserPresenceStatus.dnd);

    expect((await a.engine.allEvents(_group)).length, before);
    expect(bus.published.length, 2);
    await presence.close();
    await chat.close();
  });

  test('AC3 presence: close() публикует offline, не дожидаясь TTL', () async {
    var now = 1000;
    final author = (await Ed25519Identity.create(0)).author;
    final bus = FakeEphemeralChatBus();
    final presence = PresenceServiceImpl(
      bus: bus,
      localUser: author,
      nowMs: () => now,
    );
    await presence.setStatus(UserPresenceStatus.online);
    await presence.close();

    final last = bus.published.last;
    expect(last.kind, EphemeralChatEventKind.presence);
    expect(last.status, UserPresenceStatus.offline);
  });

  test('AC4 файлы: 50 МиБ с двух пиров, испорченный источник отбрасывается', () async {
    final sourceStore = MemoryBlobStore();
    final sender = FileTransferServiceImpl(store: sourceStore);
    final data = _bytes(50 * 1024 * 1024, 7);
    final manifest = (await sender.prepare(
      data,
      fileName: 'big.bin',
      groupId: _group.value,
    )).unwrap();
    await sender.seed(manifest, data, groupId: _group.value);

    final good = _CountingSource('good', sourceStore);
    final bad = _CorruptSource(sourceStore);
    final receiverStore = MemoryBlobStore();
    final receiver = FileTransferServiceImpl(store: receiverStore);

    final result = (await receiver.download(
      manifest,
      [bad, good],
      window: 16,
      groupId: _group.value,
    )).unwrap();

    expect(result.completed, isTrue);
    expect(result.chunksBySource.containsKey('corrupt'), isFalse);
    expect(result.chunksBySource['good'], manifest.chunkCount);
    final restored = (await receiver.readAll(manifest)).unwrap();
    expect(restored, data);
  }, tags: 'slow', timeout: const Timeout(Duration(minutes: 2)));

  test('AC5 файлы: backpressure — число параллельных запросов ≤ window', () async {
    final sourceStore = MemoryBlobStore();
    final sender = FileTransferServiceImpl(store: sourceStore);
    final data = _bytes(1024 * 1024, 3);
    final manifest = (await sender.prepare(data, groupId: _group.value))
        .unwrap();
    await sender.seed(manifest, data, groupId: _group.value);

    final source = _CountingSource('peer', sourceStore);
    final receiver = FileTransferServiceImpl(store: MemoryBlobStore());
    const window = 4;
    final result = (await receiver.download(
      manifest,
      [source],
      window: window,
      groupId: _group.value,
    )).unwrap();

    expect(result.completed, isTrue);
    expect(source.maxInFlight, lessThanOrEqualTo(window));
    expect(source.maxInFlight, greaterThan(1));
  });

  test('AC6 файлы: квота не превышается при параллельных загрузках', () async {
    final sourceStore = MemoryBlobStore();
    final sender = FileTransferServiceImpl(store: sourceStore);
    final a = _bytes(1024 * 1024, 1);
    final b = _bytes(1024 * 1024, 2);
    final ma = (await sender.prepare(a, groupId: _group.value)).unwrap();
    final mb = (await sender.prepare(b, groupId: _group.value)).unwrap();
    await sender.seed(ma, a, groupId: _group.value);
    await sender.seed(mb, b, groupId: _group.value);

    const limit = 1024 * 1024 + 1024 * 1024 ~/ 2; // полтора МиБ
    final receiverStore = MemoryBlobStore();
    final receiver = FileTransferServiceImpl(
      store: receiverStore,
      maxStoreBytes: limit,
    );
    final source = _CountingSource('peer', sourceStore);

    await Future.wait([
      receiver.download(ma, [source], groupId: _group.value),
      receiver.download(mb, [source], groupId: _group.value),
    ]);

    expect(await receiverStore.totalBytes(), lessThanOrEqualTo(limit));
  });

  test('AC7 превью: миниатюра, превышающая maxEdge/maxBytes, отклоняется', () async {
    final data = _bytes(2048, 9);
    final service = FileTransferServiceImpl(
      store: MemoryBlobStore(),
      thumbnails: FakeThumbnailGenerator()
        ..next = ImageThumbnail(
          bytes: Uint8List(300 * 1024),
          width: 100,
          height: 100,
          mimeType: 'image/jpeg',
        ),
    );
    final manifest = (await service.prepare(
      data,
      mimeType: 'image/png',
    )).unwrap();

    final tooBig = await service.preview(
      manifest,
      data,
      maxEdge: 512,
      maxBytes: 256 * 1024,
    );
    expect(tooBig.isErr, isTrue);

    final generator = FakeThumbnailGenerator()
      ..next = ImageThumbnail(
        bytes: Uint8List(1024),
        width: 1000,
        height: 200,
        mimeType: 'image/jpeg',
      );
    final wideService = FileTransferServiceImpl(
      store: MemoryBlobStore(),
      thumbnails: generator,
    );
    final wide = await wideService.preview(
      manifest,
      data,
      maxEdge: 512,
      maxBytes: 256 * 1024,
    );
    expect(wide.isErr, isTrue);
  });
}
