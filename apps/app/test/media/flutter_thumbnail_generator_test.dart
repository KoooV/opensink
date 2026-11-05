import 'dart:typed_data';

import 'package:app/media/flutter_thumbnail_generator.dart';
import 'package:core_domain/core_domain.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/png_images.dart';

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
}
