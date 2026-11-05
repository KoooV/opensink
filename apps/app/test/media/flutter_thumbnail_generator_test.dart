import 'dart:typed_data';

import 'package:app/media/flutter_thumbnail_generator.dart';
import 'package:core_domain/core_domain.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/png_images.dart';

/// PNG с сигнатурой, IHDR, минимальным IDAT (пустой zlib) и IEND; CRC верные.
/// Пикселей нет: декодирование такого файла падает, а заявленный размер читается.
Uint8List pngHeaderOnly(int width, int height) {
  final ihdr = Uint8List.fromList([
    ..._u32(width),
    ..._u32(height),
    8, 6, 0, 0, 0,
  ]);
  final idat = Uint8List.fromList(const [0x78, 0x9c, 0x03, 0x00, 0x00, 0x00, 0x00, 0x01]);
  final out = BytesBuilder()
    ..add(const <int>[137, 80, 78, 71, 13, 10, 26, 10])
    ..add(_chunk('IHDR', ihdr))
    ..add(_chunk('IDAT', idat))
    ..add(_chunk('IEND', Uint8List(0)));
  return out.toBytes();
}

Uint8List _chunk(String type, Uint8List data) {
  final typed = <int>[...type.codeUnits, ...data];
  return Uint8List.fromList([
    ..._u32(data.length),
    ...typed,
    ..._u32(_crc32(typed)),
  ]);
}

Uint8List _u32(int v) => Uint8List.fromList([
  (v >> 24) & 0xff,
  (v >> 16) & 0xff,
  (v >> 8) & 0xff,
  v & 0xff,
]);

int _crc32(List<int> bytes) {
  var crc = 0xffffffff;
  for (final b in bytes) {
    crc ^= b;
    for (var k = 0; k < 8; k++) {
      crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xedb88320 : crc >> 1;
    }
  }
  return crc ^ 0xffffffff;
}

void main() {
  test('генерирует PNG с ограничением длинной стороны', () async {
    const generator = FlutterThumbnailGenerator();
    final result = await generator.generate(png8x4(), maxEdge: 4);

    expect(result.isOk, isTrue);
    final thumbnail = result.unwrap();
    expect(thumbnail, isNotNull);
    expect(thumbnail!.width, 4);
    expect(thumbnail.height, 2);
    expect(thumbnail.mimeType, 'image/png');
    expect(thumbnail.bytes, isNotEmpty);
  });

  test('слишком маленький лимит байтов возвращает ThumbnailTooLarge', () async {
    const generator = FlutterThumbnailGenerator();
    final result = await generator.generate(png8x4(), maxEdge: 1, maxBytes: 10);

    expect(result.isErr, isTrue);
    expect(result.unwrapErr(), isA<ThumbnailTooLarge>());
  });

  test('повреждённое изображение возвращает ошибку', () async {
    const generator = FlutterThumbnailGenerator();
    final result = await generator.generate(
      Uint8List.fromList(const <int>[1, 2, 3, 4]),
    );

    expect(result.isErr, isTrue);
    expect(result.unwrapErr(), isA<ThumbnailGenerationFailed>());
  });

  test(
    'заявленный размер сверх лимита пикселей отклоняется до декодирования',
    () async {
      // IHDR заявляет 20000x20000 (400 Мпикс), тело обрезано: декодер бы упал,
      // поэтому ThumbnailTooLarge доказывает, что декодирования не было.
      const generator = FlutterThumbnailGenerator();
      final result = await generator.generate(pngHeaderOnly(20000, 20000));

      expect(result.isErr, isTrue);
      expect(result.unwrapErr(), isA<ThumbnailTooLarge>());
    },
  );

  test('лимит пикселей задаётся конструктором', () async {
    const generator = FlutterThumbnailGenerator(maxSourcePixels: 16);
    final result = await generator.generate(png8x4());

    expect(result.isErr, isTrue);
    expect(result.unwrapErr(), isA<ThumbnailTooLarge>());
  });
}
