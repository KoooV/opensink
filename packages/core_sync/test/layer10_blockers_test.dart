import 'dart:typed_data';

import 'package:core_domain/core_domain.dart';
import 'package:core_sync/core_sync.dart';
import 'package:crypto/crypto.dart';
import 'package:test/test.dart';

// Блокеры Layer-10 из docs/OPEN_QUESTIONS.md (poll 2026-11-05).
// Каждый тест — один критерий приёмки; все тесты in-memory.

Uint8List _bytes(int length, {int seed = 0}) => Uint8List.fromList(
  List<int>.generate(length, (i) => (i * 31 + seed) & 0xff),
);

List<int> _zeroKey() => List<int>.filled(32, 0);

void main() {
  // AC1: domain separation. Файл из 64 Б, равный конкатенации двух листьев
  // двухлистового файла, не должен получать тот же fileId (второй прообраз).
  test('AC1: fileId однолистового файла не совпадает с корнем двухлистового', () async {
    final service = FileTransferServiceImpl(store: MemoryBlobStore());
    final x = _bytes(128, seed: 3);
    final two = (await service.prepare(x, chunkSize: 64)).unwrap();
    final hA = sha256.convert(x.sublist(0, 64)).bytes;
    final hB = sha256.convert(x.sublist(64, 128)).bytes;
    final y = Uint8List.fromList([...hA, ...hB]);
    final one = (await service.prepare(y, chunkSize: 64)).unwrap();

    expect(two.chunkCount, 2);
    expect(one.chunkCount, 1);
    expect(one.fileId, isNot(two.fileId));
    await service.close();
  });

  // AC2: fileId связан с chunkSize: один и тот же контент с разным разбиением
  // (одинаковые листья) не должен давать один fileId.
  test('AC2: fileId зависит от chunkSize при одинаковых листьях', () async {
    final service = FileTransferServiceImpl(store: MemoryBlobStore());
    final bytes = _bytes(64, seed: 9);
    final a = (await service.prepare(bytes, chunkSize: 64)).unwrap();
    final b = (await service.prepare(bytes, chunkSize: 128)).unwrap();

    expect(a.leafHashes, orderedEquals(b.leafHashes));
    expect(a.fileId, isNot(b.fileId));
    await service.close();
  });

  // AC3: нехексовый или неканонический лист отвергается до записи.
  // Сейчас hexDecode(...) ?? [] даёт fileId == '' и манифест проходит проверку.
  test('AC3: манифест с нехексовым листом отвергается в seed', () async {
    final store = MemoryBlobStore();
    final service = FileTransferServiceImpl(store: store);
    final manifest = FileManifest(
      fileId: '',
      fileName: 'f',
      mimeType: 'application/octet-stream',
      size: 1,
      chunkSize: 1,
      chunkCount: 1,
      leafHashes: List<String>.filled(1, 'z' * 64),
      fileKey: _zeroKey(),
    );

    final result = await service.seed(manifest, Uint8List.fromList([1]));

    expect(result.isErr, isTrue);
    expect(result.unwrapErr(), isA<InvalidManifest>());
    expect(await store.receivedChunks(manifest.fileId), isEmpty);
    await service.close();
  });

  // AC4: квота под гонку seed. Два seed разных файлов одновременно при квоте,
  // равной одному файлу: второй не должен записать сверх лимита.
  test('AC4: параллельные seed не превышают квоту', () async {
    final store = MemoryBlobStore();
    final a = _bytes(40 * 1024, seed: 1);
    final b = _bytes(40 * 1024, seed: 2);
    final probe = FileTransferServiceImpl(store: MemoryBlobStore());
    final mA = (await probe.prepare(a)).unwrap();
    final mB = (await probe.prepare(b)).unwrap();
    final oneFile = a.length + mA.chunkCount * FileChunkCipher.overhead;
    final service = FileTransferServiceImpl(store: store, maxStoreBytes: oneFile);

    final results = await Future.wait([
      service.seed(mA, a),
      service.seed(mB, b),
    ]);

    expect(results.where((r) => r.isOk), hasLength(1));
    expect(await store.totalBytes(), lessThanOrEqualTo(oneFile));
    await service.close();
    await probe.close();
  });
}
