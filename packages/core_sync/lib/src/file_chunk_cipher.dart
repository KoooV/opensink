import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:core_crypto/core_crypto.dart';
import 'package:core_domain/core_domain.dart';
import 'package:cryptography/cryptography.dart' as crypto_pkg;

/// Шифрование чанков файла XChaCha20-Poly1305 (DESIGN §10).
///
/// AAD = "opensink/file/v1" || fileIdLen(u16 BE) || fileId(utf8) ||
///       index(u32 BE) || size(u64 BE).
/// Перенос шифротекста на другой индекс, файл или размер даёт отказ.
class FileChunkCipher {
  FileChunkCipher() : _aead = XChaCha20Poly1305Aead();

  /// nonce(24) + mac(16).
  static const int overhead = 40;
  static const int keyLength = 32;

  static const String _aadPrefix = 'opensink/file/v1';

  final XChaCha20Poly1305Aead _aead;

  /// Случайный ключ файла/миниатюры.
  static Uint8List newKey() {
    final random = Random.secure();
    return Uint8List.fromList(
      List<int>.generate(keyLength, (_) => random.nextInt(256)),
    );
  }

  Future<Result<Uint8List, InvalidManifest>> seal({
    required List<int> key,
    required String fileId,
    required int index,
    required int size,
    required Uint8List plaintext,
  }) async {
    if (key.length != keyLength) {
      return const Err(InvalidManifest('invalid file key'));
    }
    final result = await _aead.encrypt(
      key: crypto_pkg.SecretKey(key),
      plaintext: plaintext,
      aad: _aad(fileId, index, size),
    );
    if (result.isErr) return const Err(InvalidManifest('chunk seal failed'));
    return Ok(result.unwrap());
  }

  Future<Result<Uint8List, InvalidManifest>> open({
    required List<int> key,
    required String fileId,
    required int index,
    required int size,
    required List<int> ciphertext,
  }) async {
    if (key.length != keyLength) {
      return const Err(InvalidManifest('invalid file key'));
    }
    final result = await _aead.decrypt(
      key: crypto_pkg.SecretKey(key),
      data: Uint8List.fromList(ciphertext),
      aad: _aad(fileId, index, size),
    );
    if (result.isErr) return const Err(InvalidManifest('chunk auth failed'));
    return Ok(result.unwrap());
  }

  static Uint8List _aad(String fileId, int index, int size) {
    final prefix = utf8.encode(_aadPrefix);
    final id = utf8.encode(fileId);
    final out = Uint8List(prefix.length + 2 + id.length + 4 + 8);
    final data = ByteData.sublistView(out);
    var offset = 0;
    out.setRange(offset, offset + prefix.length, prefix);
    offset += prefix.length;
    data.setUint16(offset, id.length, Endian.big);
    offset += 2;
    out.setRange(offset, offset + id.length, id);
    offset += id.length;
    data.setUint32(offset, index, Endian.big);
    offset += 4;
    data.setUint64(offset, size, Endian.big);
    return out;
  }
}
