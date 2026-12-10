import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:core_domain/core_domain.dart';

class FlutterThumbnailGenerator implements ThumbnailGenerator {
  /// Лимит `width * height` исходника. Проверяется по заголовку до декодирования,
  /// чтобы защититься от decompression bomb (25 Мпикс ≈ 100 МиБ RGBA).
  const FlutterThumbnailGenerator({this.maxSourcePixels = defaultMaxSourcePixels});

  static const int defaultMaxSourcePixels = 25 * 1000 * 1000;

  final int maxSourcePixels;

  @override
  Future<Result<ImageThumbnail?, ThumbnailError>> generate(
    Uint8List source, {
    int maxEdge = 512,
    int maxBytes = 256 * 1024,
  }) async {
    if (maxEdge <= 0 || maxBytes <= 0) {
      return Err(
        ThumbnailGenerationFailed(ArgumentError('invalid thumbnail limits')),
      );
    }
    try {
      final pixels = await _sourcePixels(source);
      if (pixels > maxSourcePixels) return const Err(ThumbnailTooLarge());
      var edge = maxEdge;
      while (true) {
        final codec = await _decode(source, edge);
        try {
          final frame = await codec.getNextFrame();
          final image = frame.image;
          try {
            final data = await image.toByteData(format: ui.ImageByteFormat.png);
            if (data == null) {
              return const Err(
                ThumbnailGenerationFailed('PNG encoding failed'),
              );
            }
            final bytes = data.buffer.asUint8List(
              data.offsetInBytes,
              data.lengthInBytes,
            );
            if (bytes.length <= maxBytes) {
              return Ok(
                ImageThumbnail(
                  bytes: Uint8List.fromList(bytes),
                  width: image.width,
                  height: image.height,
                  mimeType: 'image/png',
                ),
              );
            }
          } finally {
            image.dispose();
          }
        } finally {
          codec.dispose();
        }
        if (edge <= 1) return const Err(ThumbnailTooLarge());
        edge = math.max(1, edge * 3 ~/ 4);
      }
    } catch (error) {
      return Err(ThumbnailGenerationFailed(error));
    }
  }

  /// Читает размеры из заголовка без декодирования пикселей.
  Future<int> _sourcePixels(Uint8List source) async {
    final buffer = await ui.ImmutableBuffer.fromUint8List(source);
    try {
      final descriptor = await ui.ImageDescriptor.encoded(buffer);
      try {
        return descriptor.width * descriptor.height;
      } finally {
        descriptor.dispose();
      }
    } finally {
      buffer.dispose();
    }
  }

  Future<ui.Codec> _decode(Uint8List source, int maxEdge) async {
    final buffer = await ui.ImmutableBuffer.fromUint8List(source);
    return ui.instantiateImageCodecWithSize(
      buffer,
      getTargetSize: (width, height) {
        final longest = math.max(width, height);
        if (longest <= maxEdge) return const ui.TargetImageSize();
        final scale = maxEdge / longest;
        return ui.TargetImageSize(
          width: math.max(1, (width * scale).round()),
          height: math.max(1, (height * scale).round()),
        );
      },
    );
  }
}
