import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'artwork_cache_manager.dart';

/// Produces a bounded PNG for widgets and system notifications. The caller
/// owns the bytes, so a notification can never move the shared cache file.
Future<Uint8List?> artworkThumbnail(String url) async {
  ui.ImmutableBuffer? buffer;
  ui.ImageDescriptor? descriptor;
  ui.Codec? codec;
  ui.Image? image;
  try {
    final file = await miruShinArtworkCacheManager
        .getSingleFile(url)
        .timeout(const Duration(seconds: 4));
    if (await file.length() > 10 * 1024 * 1024) return null;
    buffer = await ui.ImmutableBuffer.fromUint8List(await file.readAsBytes());
    descriptor = await ui.ImageDescriptor.encoded(buffer);
    final scale = math.min(
      1.0,
      420 / math.max(descriptor.width, descriptor.height),
    );
    codec = await descriptor.instantiateCodec(
      targetWidth: math.max(1, (descriptor.width * scale).round()),
      targetHeight: math.max(1, (descriptor.height * scale).round()),
    );
    image = (await codec.getNextFrame()).image;
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    if (bytes == null || bytes.lengthInBytes > 640 * 1024) return null;
    return bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes);
  } on Object {
    return null;
  } finally {
    image?.dispose();
    codec?.dispose();
    descriptor?.dispose();
    buffer?.dispose();
  }
}
