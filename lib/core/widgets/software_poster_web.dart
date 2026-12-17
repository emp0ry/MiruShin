import 'dart:async';
import 'dart:js_interop';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:web/web.dart' as web;

@JS('mirushinSoftwareCanvas')
external bool? get _softwareCanvas;

typedef _Key = ({String url, int? width, int? height, BoxFit fit});

ImageProvider? softwarePoster(
  String url,
  int? width,
  int? height,
  BoxFit fit,
) => _softwareCanvas == true
    ? _SoftwarePoster((url: url, width: width, height: height, fit: fit))
    : null;

/// A texture-backed image can be successfully decoded but paint an empty
/// rectangle on a software CanvasKit surface. Copy only the display-sized
/// pixels of static artwork. CORS and the normal image error path still apply.
class _SoftwarePoster extends ImageProvider<_Key> {
  const _SoftwarePoster(this.data);
  final _Key data;

  @override
  Future<_Key> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(data);

  @override
  ImageStreamCompleter loadImage(_Key key, ImageDecoderCallback decode) {
    final completer = OneFrameImageStreamCompleter(_load(key));
    completer.addEphemeralErrorListener((_, _) {
      scheduleMicrotask(() => PaintingBinding.instance.imageCache.evict(key));
    });
    return completer;
  }

  Future<ImageInfo> _load(_Key key) async {
    final image = web.HTMLImageElement()
      ..crossOrigin = 'anonymous'
      ..referrerPolicy = 'no-referrer'
      ..src = key.url;
    final canvas = web.HTMLCanvasElement();
    try {
      await image.decode().toDart.timeout(const Duration(seconds: 15));
      final w = image.naturalWidth, h = image.naturalHeight;
      if (w <= 0 || h <= 0) throw const FormatException('Empty artwork');
      final x = key.width == null ? null : key.width! / w;
      final y = key.height == null ? null : key.height! / h;
      final scale = x == null || y == null
          ? x ?? y ?? 1.0
          : switch (key.fit) {
              BoxFit.cover || BoxFit.fill => math.max(x, y),
              BoxFit.fitWidth => x,
              BoxFit.fitHeight => y,
              BoxFit.none => 1.0,
              _ => math.min(x, y),
            };
      // Cap a single copy at 4 MiB and either dimension at 2048 px.
      final ratio = math.min(
        math.min(scale, 1.0),
        math.min(2048 / math.max(w, h), math.sqrt(1048576 / (w * h))),
      );
      final width = math.max(1, (w * ratio).floor());
      final height = math.max(1, (h * ratio).floor());
      canvas
        ..width = width
        ..height = height;
      final ctx = canvas.getContext('2d')! as web.CanvasRenderingContext2D;
      ctx.drawImage(image, 0, 0, width, height);
      final pixels = ctx.getImageData(0, 0, width, height).data.toDart;
      final bytes = Uint8List.view(
        pixels.buffer,
        pixels.offsetInBytes,
        pixels.lengthInBytes,
      );
      // getImageData supplies straight alpha, Skia expects premultiplied RGBA.
      for (int i = 3; i < bytes.length; i += 4) {
        final a = bytes[i];
        if (a == 255) continue;
        for (int j = i - 3; j < i; j++) {
          bytes[j] = (bytes[j] * a + 127) ~/ 255;
        }
      }
      final result = Completer<ui.Image>();
      ui.decodeImageFromPixels(bytes, width, height, ui.PixelFormat.rgba8888, (
        frame,
      ) {
        if (result.isCompleted) {
          frame.dispose();
        } else {
          result.complete(frame);
        }
      });
      final timer = Timer(const Duration(seconds: 8), () {
        if (!result.isCompleted) {
          result.completeError(TimeoutException('Artwork decoding timed out.'));
        }
      });
      try {
        return ImageInfo(image: await result.future);
      } finally {
        timer.cancel();
      }
    } finally {
      image.removeAttribute('src');
      canvas
        ..width = 0
        ..height = 0;
    }
  }
}
