import 'dart:convert';
import 'dart:typed_data';

import 'package:core_domain/core_domain.dart';
import 'package:crypto/crypto.dart';

import 'bytes.dart';
import 'file_chunk_cipher.dart';

/// Квоты локального хранилища блобов (шифротекст). Общая — на устройство,
/// групповая — на одну группу; групповая вмещает один максимальный файл.
const int defaultBlobStoreQuotaBytes = 512 * 1024 * 1024;
const int defaultBlobGroupQuotaBytes = 256 * 1024 * 1024;

class FileTransferServiceImpl implements FileTransferService {
  FileTransferServiceImpl({
    required this.store,
    this.maxStoreBytes,
    this.maxGroupStoreBytes,
    this.thumbnails,
  });

  final BlobStore store;
  final int? maxStoreBytes;
  final int? maxGroupStoreBytes;
  final ThumbnailGenerator? thumbnails;
  final FileChunkCipher _cipher = FileChunkCipher();
  Future<void> _writeTail = Future<void>.value();

  /// Выполняет проверку квоты и запись строго по очереди (без гонки check-then-write).
  Future<T> _serialized<T>(Future<T> Function() action) {
    final run = _writeTail.then((_) => action());
    _writeTail = run.then((_) {}, onError: (_) {});
    return run;
  }

  @override
  Future<Result<FileManifest, FileTransferError>> prepare(
    Uint8List bytes, {
    String fileName = 'file',
    String mimeType = 'application/octet-stream',
    int chunkSize = FileLimits.chunkSize,
    String groupId = '',
  }) async {
    if (bytes.length > FileLimits.maxFileBytes) {
      return Err(FileTooLarge(bytes.length, FileLimits.maxFileBytes));
    }
    if (chunkSize <= 0 || chunkSize > 256 * 1024) {
      return const Err(InvalidManifest('invalid chunk size'));
    }
    final leafHashes = <String>[];
    for (var offset = 0; offset < bytes.length; offset += chunkSize) {
      final end = (offset + chunkSize < bytes.length)
          ? offset + chunkSize
          : bytes.length;
      leafHashes.add(sha256.convert(bytes.sublist(offset, end)).toString());
    }
    if (leafHashes.isEmpty) {
      leafHashes.add(sha256.convert(const <int>[]).toString());
    }
    final draft = FileManifest(
      fileId: '',
      fileName: fileName,
      mimeType: mimeType,
      size: bytes.length,
      chunkSize: chunkSize,
      chunkCount: leafHashes.length,
      leafHashes: List<String>.unmodifiable(leafHashes),
      groupId: groupId,
      fileKey: FileChunkCipher.newKey(),
    );
    return Ok(
      FileManifest(
        fileId: _computeFileId(draft),
        fileName: fileName,
        mimeType: mimeType,
        size: bytes.length,
        chunkSize: chunkSize,
        chunkCount: leafHashes.length,
        leafHashes: draft.leafHashes,
        groupId: groupId,
        fileKey: draft.fileKey,
      ),
    );
  }

  @override
  Future<Result<void, FileTransferError>> seed(
    FileManifest manifest,
    Uint8List bytes, {
    String? groupId,
  }) async {
    final invalid = _validate(manifest);
    if (invalid != null) return Err(invalid);
    final effectiveGroup = _effectiveGroupId(manifest, groupId);
    if (effectiveGroup == null) {
      return const Err(InvalidManifest('group id mismatch'));
    }
    if (bytes.length != manifest.size) {
      return const Err(InvalidManifest('size mismatch'));
    }
    // Проверка квоты и запись идут одной операцией очереди (без гонки).
    return _serialized(() => _seedLocked(manifest, bytes, effectiveGroup));
  }

  Future<Result<void, FileTransferError>> _seedLocked(
    FileManifest manifest,
    Uint8List bytes,
    String effectiveGroup,
  ) async {
    final received = await store.receivedChunks(manifest.fileId);
    final missingBytes = _missingBytes(manifest, received);
    final quota = await _checkQuota(effectiveGroup, missingBytes);
    if (quota != null) return Err(quota);
    for (var index = 0; index < manifest.chunkCount; index++) {
      if (received.contains(index)) continue;
      final offset = index * manifest.chunkSize;
      final end = (offset + manifest.chunkSize < bytes.length)
          ? offset + manifest.chunkSize
          : bytes.length;
      final sealed = await _cipher.seal(
        key: manifest.fileKey,
        fileId: manifest.fileId,
        index: index,
        size: manifest.size,
        plaintext: Uint8List.fromList(bytes.sublist(offset, end)),
      );
      if (sealed.isErr) return Err(InvalidManifest(sealed.unwrapErr().reason));
      await store.writeChunk(
        manifest.fileId,
        index,
        sealed.unwrap(),
        groupId: effectiveGroup,
      );
    }
    return const Ok(null);
  }

  @override
  Future<Result<FileTransferResult, FileTransferError>> download(
    FileManifest manifest,
    List<BlobSource> sources, {
    int maxSources = FileLimits.maxSources,
    int window = 8,
    String? groupId,
    Duration? sourceTimeout = FileLimits.defaultSourceTimeout,
  }) async {
    final invalid = _validate(manifest);
    if (invalid != null) return Err(invalid);
    final effectiveGroup = _effectiveGroupId(manifest, groupId);
    if (effectiveGroup == null) {
      return const Err(InvalidManifest('group id mismatch'));
    }
    final selected = sources
        .take(maxSources.clamp(1, FileLimits.maxSources))
        .toList();
    final received = await store.receivedChunks(manifest.fileId);
    final missing = <int>[
      for (var index = 0; index < manifest.chunkCount; index++)
        if (!received.contains(index)) index,
    ];
    if (missing.isNotEmpty) {
      final quota = await _checkQuota(
        effectiveGroup,
        _missingBytes(manifest, received),
      );
      if (quota != null) return Err(quota);
      if (selected.isEmpty) return Err(SourcesExhausted(missing));
    }

    final chunksBySource = <String, int>{};
    final batchSize = window.clamp(1, FileLimits.maxWindow);
    for (var start = 0; start < missing.length; start += batchSize) {
      final end = (start + batchSize < missing.length)
          ? start + batchSize
          : missing.length;
      final batch = missing.sublist(start, end);
      await Future.wait(
        batch.map((index) async {
          final source = await _fetchVerified(
            manifest,
            selected,
            index,
            chunksBySource,
            effectiveGroup,
            sourceTimeout,
          );
          return source;
        }),
      );
    }

    final after = await store.receivedChunks(manifest.fileId);
    final stillMissing = <int>[
      for (var index = 0; index < manifest.chunkCount; index++)
        if (!after.contains(index)) index,
    ];
    return Ok(
      FileTransferResult(
        fileId: manifest.fileId,
        completed: stillMissing.isEmpty,
        received: manifest.chunkCount - stillMissing.length,
        missing: List<int>.unmodifiable(stillMissing),
        chunksBySource: Map<String, int>.unmodifiable(chunksBySource),
      ),
    );
  }

  Future<bool> _fetchVerified(
    FileManifest manifest,
    List<BlobSource> sources,
    int index,
    Map<String, int> chunksBySource,
    String effectiveGroup,
    Duration? sourceTimeout,
  ) async {
    if (sources.isEmpty) return false;
    final offset = index % sources.length;
    for (var attempt = 0; attempt < sources.length; attempt++) {
      final source = sources[(offset + attempt) % sources.length];
      List<int>? data;
      try {
        final request = source.fetchChunk(manifest.fileId, index);
        data = sourceTimeout == null
            ? await request
            : await request.timeout(sourceTimeout);
      } catch (_) {
        continue;
      }
      final bytes = data;
      if (bytes == null) continue;
      if (bytes.length != _storedLength(manifest, index)) continue;
      final opened = await _cipher.open(
        key: manifest.fileKey,
        fileId: manifest.fileId,
        index: index,
        size: manifest.size,
        ciphertext: bytes,
      );
      if (opened.isErr) continue;
      final hash = sha256.convert(opened.unwrap()).toString();
      if (hash != manifest.leafHashes[index]) continue;
      final stored = await _serialized(() async {
        final quota = await _checkQuota(effectiveGroup, bytes.length);
        if (quota != null) return false;
        await store.writeChunk(
          manifest.fileId,
          index,
          bytes,
          groupId: effectiveGroup,
        );
        return true;
      });
      if (!stored) return false;
      chunksBySource[source.peerId] = (chunksBySource[source.peerId] ?? 0) + 1;
      return true;
    }
    return false;
  }

  @override
  Future<Result<ImageThumbnail?, FileTransferError>> preview(
    FileManifest manifest,
    Uint8List bytes, {
    int maxEdge = 512,
    int maxBytes = 256 * 1024,
  }) async {
    final invalid = _validate(manifest);
    if (invalid != null) return Err(invalid);
    if (bytes.length != manifest.size) {
      return const Err(InvalidManifest('size mismatch'));
    }
    if (!manifest.mimeType.toLowerCase().startsWith('image/')) {
      return const Ok(null);
    }
    final generator = thumbnails;
    if (generator == null) return const Ok(null);
    final mismatch = _verifyBytes(manifest, bytes);
    if (mismatch != null) return Err(mismatch);
    final generated = await generator.generate(
      bytes,
      maxEdge: maxEdge,
      maxBytes: maxBytes,
    );
    if (generated.isErr) return Err(ThumbnailFailed(generated.unwrapErr()));
    final thumb = generated.unwrap();
    if (thumb != null &&
        (thumb.bytes.length > maxBytes ||
            thumb.width > maxEdge ||
            thumb.height > maxEdge)) {
      return const Err(ThumbnailFailed(ThumbnailTooLarge()));
    }
    return Ok(thumb);
  }

  @override
  Future<Result<Uint8List, FileTransferError>> readAll(
    FileManifest manifest,
  ) async {
    final invalid = _validate(manifest);
    if (invalid != null) return Err(invalid);
    final received = await store.receivedChunks(manifest.fileId);
    final builder = BytesBuilder(copy: false);
    for (var index = 0; index < manifest.chunkCount; index++) {
      if (!received.contains(index)) {
        return const Err(SourcesExhausted(<int>[]));
      }
      final stored = await store.readChunk(manifest.fileId, index);
      if (stored == null) return const Err(SourcesExhausted(<int>[]));
      final opened = await _cipher.open(
        key: manifest.fileKey,
        fileId: manifest.fileId,
        index: index,
        size: manifest.size,
        ciphertext: stored,
      );
      if (opened.isErr) return const Err(InvalidManifest('chunk auth failed'));
      final chunk = opened.unwrap();
      final hash = sha256.convert(chunk).toString();
      if (hash != manifest.leafHashes[index]) {
        return const Err(InvalidManifest('chunk hash mismatch'));
      }
      builder.add(chunk);
    }
    final bytes = builder.takeBytes();
    if (bytes.length != manifest.size) {
      return const Err(InvalidManifest('size mismatch'));
    }
    if (_computeFileId(manifest) != manifest.fileId) {
      return const Err(InvalidManifest('root mismatch'));
    }
    return Ok(bytes);
  }

  InvalidManifest? _verifyBytes(FileManifest manifest, Uint8List bytes) {
    if (bytes.length != manifest.size) {
      return const InvalidManifest('size mismatch');
    }
    for (var index = 0; index < manifest.chunkCount; index++) {
      final offset = index * manifest.chunkSize;
      final end = (offset + manifest.chunkSize < manifest.size)
          ? offset + manifest.chunkSize
          : manifest.size;
      final hash = sha256.convert(bytes.sublist(offset, end)).toString();
      if (hash != manifest.leafHashes[index]) {
        return const InvalidManifest('chunk hash mismatch');
      }
    }
    if (_computeFileId(manifest) != manifest.fileId) {
      return const InvalidManifest('root mismatch');
    }
    return null;
  }

  String? _effectiveGroupId(FileManifest manifest, String? explicit) {
    final requested = explicit?.trim();
    if (requested != null &&
        requested.isNotEmpty &&
        manifest.groupId.isNotEmpty &&
        requested != manifest.groupId) {
      return null;
    }
    if (requested != null && requested.isNotEmpty) return requested;
    return manifest.groupId;
  }

  InvalidManifest? _validate(FileManifest manifest) {
    if (manifest.size < 0 || manifest.size > FileLimits.maxFileBytes) {
      return const InvalidManifest('invalid size');
    }
    if (manifest.chunkSize <= 0) {
      return const InvalidManifest('invalid chunk size');
    }
    if (manifest.chunkCount <= 0 ||
        manifest.chunkCount != manifest.leafHashes.length) {
      return const InvalidManifest('chunk count mismatch');
    }
    final expectedCount =
        (manifest.size + manifest.chunkSize - 1) ~/ manifest.chunkSize;
    if (expectedCount != manifest.chunkCount) {
      return const InvalidManifest('chunk count does not match size');
    }
    if (manifest.leafHashes.any((leaf) => !_leafPattern.hasMatch(leaf))) {
      return const InvalidManifest('invalid leaf hash');
    }
    if (_computeFileId(manifest) != manifest.fileId) {
      return const InvalidManifest('root mismatch');
    }
    if (manifest.fileKey.length != FileChunkCipher.keyLength) {
      return const InvalidManifest('missing file key');
    }
    return null;
  }

  Future<FileTransferError?> _checkQuota(String groupId, int requested) async {
    final limit = maxStoreBytes;
    if (limit != null) {
      final used = await store.totalBytes();
      if (used + requested > limit) {
        return QuotaExceeded(used, limit, requested);
      }
    }
    final groupLimit = maxGroupStoreBytes;
    if (groupId.isNotEmpty && groupLimit != null) {
      final used = await store.totalBytesForGroup(groupId);
      if (used + requested > groupLimit) {
        return GroupQuotaExceeded(groupId, used, groupLimit, requested);
      }
    }
    return null;
  }

  int _missingBytes(FileManifest manifest, Set<int> received) {
    var total = 0;
    for (var index = 0; index < manifest.chunkCount; index++) {
      if (received.contains(index)) continue;
      total += _storedLength(manifest, index);
    }
    return total;
  }

  /// Размер чанка в хранилище: plaintext + nonce + MAC.
  int _storedLength(FileManifest manifest, int index) =>
      _chunkLength(manifest, index) + FileChunkCipher.overhead;

  int _chunkLength(FileManifest manifest, int index) {
    final offset = index * manifest.chunkSize;
    final end = (offset + manifest.chunkSize < manifest.size)
        ? offset + manifest.chunkSize
        : manifest.size;
    return end - offset;
  }

  static final RegExp _leafPattern = RegExp(r'^[0-9a-f]{64}$');

  /// fileId = H(domain || root || size || chunkSize || chunkCount).
  /// Связывает корень с разбиением: один корень при другом размере/разбиении
  /// даёт другой fileId, а однолистовой файл не совпадает с внутренним узлом.
  String _computeFileId(FileManifest manifest) {
    final root = hexDecode(_merkleRoot(manifest.leafHashes)) ?? const <int>[];
    final tail = ByteData(16)
      ..setUint32(0, manifest.size ~/ 0x100000000, Endian.big)
      ..setUint32(4, manifest.size & 0xffffffff, Endian.big)
      ..setUint32(8, manifest.chunkSize, Endian.big)
      ..setUint32(12, manifest.chunkCount, Endian.big);
    final domain = utf8.encode('opensink/file-id/v1');
    return sha256.convert(<int>[
      ...domain,
      ...root,
      ...tail.buffer.asUint8List(),
    ]).toString();
  }

  /// Дерево: лист = H(0x00 || leafHash), узел = H(0x01 || left || right).
  /// Лишний узел на уровне переносится без хеширования.
  String _merkleRoot(List<String> leaves) {
    if (leaves.isEmpty) return sha256.convert(const <int>[]).toString();
    var level = leaves
        .map((leaf) => sha256.convert(<int>[0x00, ...?hexDecode(leaf)]).bytes)
        .toList();
    while (level.length > 1) {
      final next = <List<int>>[];
      for (var index = 0; index < level.length; index += 2) {
        if (index + 1 >= level.length) {
          next.add(level[index]);
          continue;
        }
        next.add(
          sha256.convert(<int>[
            0x01,
            ...level[index],
            ...level[index + 1],
          ]).bytes,
        );
      }
      level = next;
    }
    return hexEncode(level.first);
  }

  @override
  Future<void> close() async {}
}
