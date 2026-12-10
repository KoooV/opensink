import 'dart:typed_data';

import 'package:core_domain/core_domain.dart';
import 'package:core_sync/core_sync.dart';
import 'package:test/test.dart';

import 'support/ed25519_identity.dart';
import 'support/memory_store.dart';

const _group = GroupId('file-key-group');
const _channel = ChannelId('general');
const _chunk = FileLimits.chunkSize;
const _overhead = FileChunkCipher.overhead;

Uint8List _bytes(int length, {int seed = 0}) => Uint8List.fromList(
  List<int>.generate(length, (i) => (i * 31 + seed) & 0xff),
);

/// Источник, который отдаёт данные через произвольную функцию.
class _FnSource implements BlobSource {
  _FnSource(this.peerId, this.fetch);

  @override
  final String peerId;
  final Future<List<int>?> Function(String fileId, int index) fetch;

  @override
  Future<List<int>?> fetchChunk(String fileId, int index) =>
      fetch(fileId, index);
}

_FnSource _honest(String peerId, BlobStore store) =>
    _FnSource(peerId, (fileId, index) => store.readChunk(fileId, index));

void main() {
  // AC1: prepare выдаёт случайный 32-байтный ключ на каждый файл.
  test(
    'AC1: prepare выдаёт 32-байтный fileKey, уникальный для каждого файла',
    () async {
      final service = FileTransferServiceImpl(store: MemoryBlobStore());
      final bytes = _bytes(40 * 1024);
      final first = (await service.prepare(bytes)).unwrap();
      final second = (await service.prepare(bytes)).unwrap();

      expect(first.fileKey, hasLength(32));
      expect(second.fileKey, hasLength(32));
      expect(first.fileKey, isNot(orderedEquals(second.fileKey)));
      await service.close();
    },
  );

  // AC2: BlobStore хранит только шифротекст; квота считает шифротекст.
  test(
    'AC2: BlobStore хранит шифротекст чанков, квота учитывает его размер',
    () async {
      final store = MemoryBlobStore();
      final service = FileTransferServiceImpl(store: store);
      final bytes = _bytes(40 * 1024, seed: 7);
      final manifest = (await service.prepare(bytes)).unwrap();
      expect((await service.seed(manifest, bytes)).isOk, isTrue);

      final stored = await store.readChunk(manifest.fileId, 0);
      expect(stored, isNotNull);
      expect(stored!.length, _chunk + _overhead);
      expect(
        List<int>.from(stored.sublist(0, _chunk)),
        isNot(orderedEquals(bytes.sublist(0, _chunk))),
      );
      expect(
        await store.totalBytes(),
        bytes.length + manifest.chunkCount * _overhead,
      );
      await service.close();
    },
  );

  // AC3: верный ключ восстанавливает файл у получателя; сторонний ключ — нет.
  test(
    'AC3: download с верным ключом завершается, с чужим ключом не пишет чанков',
    () async {
      final sender = FileTransferServiceImpl(store: MemoryBlobStore());
      final bytes = _bytes(70 * 1024, seed: 3);
      final manifest = (await sender.prepare(bytes)).unwrap();
      await sender.seed(manifest, bytes);
      final source = _honest('sender', sender.store);

      final receiverStore = MemoryBlobStore();
      final receiver = FileTransferServiceImpl(store: receiverStore);
      final ok = await receiver.download(manifest, [source]);
      expect(ok.unwrap().completed, isTrue);
      expect((await receiver.readAll(manifest)).unwrap(), orderedEquals(bytes));

      final wrongKey = FileManifest(
        fileId: manifest.fileId,
        fileName: manifest.fileName,
        mimeType: manifest.mimeType,
        size: manifest.size,
        chunkSize: manifest.chunkSize,
        chunkCount: manifest.chunkCount,
        leafHashes: manifest.leafHashes,
        fileKey: _bytes(32, seed: 99),
      );
      final attackerStore = MemoryBlobStore();
      final attacker = FileTransferServiceImpl(store: attackerStore);
      final rejected = await attacker.download(wrongKey, [source]);
      expect(rejected.unwrap().completed, isFalse);
      expect(await attackerStore.receivedChunks(manifest.fileId), isEmpty);
      // Шифротекст у получателя есть, но чужой ключ его не открывает.
      expect((await receiver.readAll(wrongKey)).isErr, isTrue);
      await sender.close();
      await receiver.close();
      await attacker.close();
    },
  );

  // AC3b: манифест без ключа отклоняется (fail-closed).
  test('AC3b: манифест без fileKey отклоняется', () async {
    final sender = FileTransferServiceImpl(store: MemoryBlobStore());
    final bytes = _bytes(20 * 1024);
    final manifest = (await sender.prepare(bytes)).unwrap();
    await sender.seed(manifest, bytes);

    final noKey = FileManifest(
      fileId: manifest.fileId,
      fileName: manifest.fileName,
      mimeType: manifest.mimeType,
      size: manifest.size,
      chunkSize: manifest.chunkSize,
      chunkCount: manifest.chunkCount,
      leafHashes: manifest.leafHashes,
    );
    final receiver = FileTransferServiceImpl(store: MemoryBlobStore());
    final result = await receiver.download(noKey, [_honest('s', sender.store)]);
    expect(result.isErr, isTrue);
    expect(result.unwrapErr(), isA<InvalidManifest>());
    await sender.close();
    await receiver.close();
  });

  // AC4: AAD привязывает шифротекст к fileId, индексу и размеру.
  test('AC4: FileChunkCipher отклоняет перенос чанка на другой индекс, файл или размер', () async {
    final cipher = FileChunkCipher();
    final key = FileChunkCipher.newKey();
    final plain = _bytes(_chunk);
    final sealed = (await cipher.seal(
      key: key,
      fileId: 'file-a',
      index: 2,
      size: 100 * 1024,
      plaintext: plain,
    )).unwrap();

    final ok = await cipher.open(
      key: key,
      fileId: 'file-a',
      index: 2,
      size: 100 * 1024,
      ciphertext: sealed,
    );
    expect(ok.unwrap(), orderedEquals(plain));

    Future<bool> opens({
      String fileId = 'file-a',
      int index = 2,
      int size = 100 * 1024,
    }) async => (await cipher.open(
      key: key,
      fileId: fileId,
      index: index,
      size: size,
      ciphertext: sealed,
    )).isOk;

    expect(await opens(index: 3), isFalse);
    expect(await opens(fileId: 'file-b'), isFalse);
    expect(await opens(size: 100 * 1024 + 1), isFalse);
  });

  // AC6: повреждённый чанок отклоняется, загрузка переходит к другому источнику.
  test(
    'AC6: повреждённый чанок от источника отклоняется, берётся у другого',
    () async {
      final sender = FileTransferServiceImpl(store: MemoryBlobStore());
      final bytes = _bytes(48 * 1024, seed: 5);
      final manifest = (await sender.prepare(bytes)).unwrap();
      await sender.seed(manifest, bytes);

      final corrupt = _FnSource('bad', (fileId, index) async {
        final data = await sender.store.readChunk(fileId, index);
        if (data == null) return null;
        final copy = List<int>.from(data);
        copy[copy.length - 1] ^= 0x01;
        return copy;
      });
      final receiver = FileTransferServiceImpl(store: MemoryBlobStore());
      final result = await receiver.download(manifest, [
        corrupt,
        _honest('good', sender.store),
      ]);
      expect(result.unwrap().completed, isTrue);
      expect(result.unwrap().chunksBySource.containsKey('bad'), isFalse);
      expect((await receiver.readAll(manifest)).unwrap(), orderedEquals(bytes));
      await sender.close();
      await receiver.close();
    },
  );

  // AC5: ключи файла и миниатюры едут внутри ChatPayload.
  test('AC5: ChatPayload переносит fileKey и thumbnailKey вложения', () {
    const codec = ChatPayloadCodec();
    final attachment = ChatAttachment(
      fileId: 'f1',
      fileName: 'a.png',
      mimeType: 'image/png',
      size: 10,
      chunkSize: 16,
      chunkCount: 1,
      thumbnailId: 't1',
      fileKey: _bytes(32, seed: 1),
      thumbnailKey: _bytes(32, seed: 2),
    );
    final decoded = codec.decode(
      codec.encode(ChatPayload(text: 'x', attachments: [attachment])),
    );
    final restored = decoded!.attachments.single;
    expect(restored.fileKey, orderedEquals(attachment.fileKey));
    expect(restored.thumbnailKey, orderedEquals(attachment.thumbnailKey));
  });

  test(
    'AC5b: вложение без fileKey отклоняется при отправке и декодировании',
    () async {
      const codec = ChatPayloadCodec();
      const noKey = ChatAttachment(
        fileId: 'f1',
        fileName: 'a.png',
        mimeType: 'image/png',
        size: 10,
        chunkSize: 16,
        chunkCount: 1,
      );
      final decoded = codec.decode(
        codec.encode(const ChatPayload(text: 'x', attachments: [noKey])),
      );
      expect(decoded!.attachments, isEmpty);

      final identity = await Ed25519Identity.create(0);
      final engine = SyncEngineImpl(
        store: MemorySyncEventStore(),
        signer: identity.signer,
        localAuthor: identity.author,
        nowMs: () => 1000,
      );
      final chat = ChatServiceImpl(engine: engine, localUser: identity.author);
      await engine.createGroup(_group);
      final sent = await chat.send(
        _group,
        _channel,
        'файл',
        attachments: [noKey],
      );
      expect(sent.isErr, isTrue);
      expect(sent.unwrapErr(), isA<InvalidMessage>());
      await chat.close();
    },
  );
}
