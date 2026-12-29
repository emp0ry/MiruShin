import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../addons/data/addon_transport.dart';
import 'reader_tile_native.dart'
    if (dart.library.js_interop) 'reader_tile_web.dart'
    as platform;

/// Read dimensions before asking the engine to allocate any pixel buffers.
Size? readerImageSize(Uint8List bytes) {
  if (bytes.length < 10) return null;
  final b = ByteData.sublistView(bytes);
  Size? size(int w, int h) =>
      w > 0 && h > 0 ? Size(w.toDouble(), h.toDouble()) : null;
  if (b.getUint32(0) == 0x89504e47 && bytes.length >= 24) {
    return size(b.getUint32(16), b.getUint32(20));
  }
  if (b.getUint16(0) == 0x4749) {
    return size(b.getUint16(6, Endian.little), b.getUint16(8, Endian.little));
  }
  if (b.getUint16(0) == 0xffd8) {
    var i = 2;
    while (i + 8 < bytes.length && bytes[i] == 0xff) {
      if (bytes[i + 1] == 255) {
        i++;
        continue;
      }
      final marker = bytes[i + 1];
      if (marker == 0xda || marker == 0xd9) break;
      if (marker >= 0xc0 &&
          marker <= 0xcf &&
          !const {0xc4, 0xc8, 0xcc}.contains(marker)) {
        return size(b.getUint16(i + 7), b.getUint16(i + 5));
      }
      final length = b.getUint16(i + 2);
      if (length < 2) break;
      i += length + 2;
    }
  }
  if (bytes.length >= 30 && b.getUint32(8) == 0x57454250) {
    switch (b.getUint32(12)) {
      case 0x56503858:
        return size(
          1 + bytes[24] + 256 * bytes[25] + 65536 * bytes[26],
          1 + bytes[27] + 256 * bytes[28] + 65536 * bytes[29],
        );
      case 0x56503820:
        return size(
          b.getUint16(26, Endian.little) & 16383,
          b.getUint16(28, Endian.little) & 16383,
        );
      case 0x5650384c:
        final bits = b.getUint32(21, Endian.little);
        return size((bits & 16383) + 1, ((bits >> 14) & 16383) + 1);
    }
  }
  return null;
}

typedef ReaderLoad = Future<Uint8List> Function(int, AddonCancellation);

// Bound simultaneous network reads and native/browser decodes independently.
// Waiting work is checked for cancellation when its slot becomes available.
class _Slots {
  _Slots(this.available);
  int available;
  final waiting = Queue<Completer<void>>();
  Future<T> run<T>(Future<T> Function() work) async {
    if (available == 0) {
      final ready = Completer<void>();
      waiting.add(ready);
      await ready.future;
    } else {
      available--;
    }
    try {
      return await work();
    } finally {
      if (waiting.isEmpty) {
        available++;
      } else {
        waiting.removeFirst().complete();
      }
    }
  }
}

class ReaderResourceManager {
  ReaderResourceManager(
    this.load,
    this.onReady, {
    this.budget = 16 << 20,
    int parallel = 3,
  }) : assert(parallel > 0),
       _reads = _Slots(parallel);
  final _Slots _reads;
  final _decodes = _Slots(2);
  final decoder = platform.ReaderTileDecoder();
  final ReaderLoad load;
  final void Function(int, Size) onReady;
  final int budget;
  final cache = <int, Uint8List>{};
  final _requests = <int, Future<Uint8List>>{};
  final _tokens = <int, AddonCancellation>{};
  final _tiles = <(int, int, int), Future<Uint8List>>{};
  final _providers = <int, Set<ImageProvider>>{};
  final dimensions = <int, Size>{};
  final trims = <int, Future<double>>{};
  final _fallback = <int>{};
  bool _disposed = false;
  int _bytes = 0;
  Future<Uint8List> request(int index) {
    if (_disposed) return Future.error(StateError('Reader closed'));
    final cached = cache.remove(index);
    if (cached != null) {
      cache[index] = cached;
      return Future.value(cached);
    }
    final pending = _requests[index];
    if (pending != null) return pending;
    final token = AddonCancellation();
    _tokens[index] = token;
    final future = _reads
        .run(() {
          token.check();
          return _get(index, token);
        })
        .whenComplete(() {
          if (_tokens[index] == token) {
            _tokens.remove(index);
            _requests.remove(index);
          }
        });
    future.ignore();
    _requests[index] = future;
    return future;
  }

  Future<Uint8List> _get(int i, AddonCancellation token) async {
    final data = await load(i, token);
    token.check();
    Size? size = readerImageSize(data);
    if (size == null) {
      final buffer = await ui.ImmutableBuffer.fromUint8List(data);
      try {
        final desc = await ui.ImageDescriptor.encoded(buffer);
        size = Size(desc.width.toDouble(), desc.height.toDouble());
        desc.dispose();
      } finally {
        buffer.dispose();
      }
    }
    token.check();
    if (size.isEmpty ||
        size.width > 65535 ||
        size.height > 100000 ||
        size.width * size.height > 100000000) {
      throw const FormatException('Invalid page dimensions');
    }
    _bytes += data.length;
    cache[i] = data;
    while (_bytes > budget && cache.length > 1) {
      _bytes -= cache.remove(cache.keys.first)!.length;
    }
    dimensions[i] = size;
    if (!_disposed) onReady(i, size);
    return data;
  }

  Future<Uint8List> tile(
    int i,
    Uint8List bytes,
    int top,
    int height,
    int width,
  ) {
    final key = (i, top, height);
    final cached = _tiles.remove(key);
    if (cached != null) return _tiles[key] = cached;
    while (_tiles.length >= 6) {
      _tiles.remove(_tiles.keys.first);
    }
    final future = _decodes.run(() {
      if (_disposed || _fallback.contains(i)) throw const FormatException();
      return decoder.tile(bytes, top, height, width);
    });
    _tiles[key] = future;
    future.then<void>(
      (_) {},
      onError: (Object e) {
        if (_tiles[key] == future) _tiles.remove(key);
      },
    );
    return future;
  }

  void release(int i) {
    cancel(i);
    for (final image in _providers.remove(i) ?? const <ImageProvider>{}) {
      image.evict().ignore();
    }
  }

  void cancel(int i) {
    _tokens.remove(i)?.cancel();
    _requests.remove(i);
  }

  void trim() {
    decoder.dispose();
    cache.clear();
    _bytes = 0;
    _tiles.clear();
    trims.clear();
    for (final set in _providers.values) {
      for (final image in set) {
        image.evict().ignore();
      }
    }
    _providers.clear();
  }

  ImageProvider provider(
    int i,
    Uint8List bytes,
    int width, {
    int maxHeight = 8192,
  }) {
    final image = ResizeImage(
      MemoryImage(bytes),
      width: width,
      height: maxHeight,
      policy: ResizeImagePolicy.fit,
    );
    final providers = _providers[i] ??= {};
    if (providers.add(image) && providers.length > 6) {
      final oldest = providers.first;
      providers.remove(oldest);
      oldest.evict().ignore();
    }
    return image;
  }

  void retain(Set<int> active) {
    for (final i in _tokens.keys.toList()) {
      if (active.contains(i)) continue;
      cancel(i);
    }
    for (final i in _providers.keys.toList()) {
      if (active.contains(i)) continue;
      for (final image in _providers.remove(i)!) {
        image.evict().ignore();
      }
    }
  }

  void discard(int i) {
    final old = cache.remove(i);
    if (old != null) _bytes -= old.length;
    _tiles.removeWhere((k, _) => k.$1 == i);
    trims.remove(i);
  }

  void dispose() {
    _disposed = true;
    retain({});
    trim();
  }
}

// Use a small proof image. Require a uniform neutral border and retain a
// safety gutter. A dark panel or a speech bubble touching the edge wins.
Future<double> readerTrim(Uint8List bytes) async {
  const side = 160;
  final codec = await ui.instantiateImageCodec(
    bytes,
    targetWidth: side,
    targetHeight: side,
  );
  try {
    final frame = await codec.getNextFrame();
    try {
      final data = await frame.image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      );
      if (data == null ||
          frame.image.width != side ||
          frame.image.height != side) {
        return 0;
      }
      final tone = data.getUint8(0);
      if (tone > 12 && tone < 243) return 0;
      bool same(int x, int y) {
        final i = (y * side + x) * 4;
        return data.getUint8(i + 3) > 250 &&
            (data.getUint8(i) - tone).abs() < 12 &&
            (data.getUint8(i + 1) - tone).abs() < 12 &&
            (data.getUint8(i + 2) - tone).abs() < 12;
      }

      for (int n = 0; n < side ~/ 8; n++) {
        for (int i = n; i < side - n; i++) {
          if (!same(n, i) ||
              !same(side - n - 1, i) ||
              !same(i, n) ||
              !same(i, side - n - 1)) {
            return math.max(0, n - 2) / side;
          }
        }
      }
      return 0;
    } finally {
      frame.image.dispose();
    }
  } finally {
    codec.dispose();
  }
}

/// Reuse the same image key when the prefetched page comes into view.
int readerDecodeWidth(Size size, double width, double dpr) => math.min(
  size.width.ceil(),
  ((width * dpr / 128).ceil() * 128).clamp(128, 4096),
);

class ReaderImage extends StatelessWidget {
  const ReaderImage({
    super.key,
    required this.index,
    this.crop = false,
    this.decodeWidth,
    this.spreadWidth,
    required this.bytes,
    required this.resources,
    required this.visible,
    required this.rendered,
    required this.error,
    required this.label,
  });
  final int index;
  final bool crop;
  final double? decodeWidth, spreadWidth;
  final Uint8List bytes;
  final ReaderResourceManager resources;
  final Rect visible;
  final ValueChanged<int?> rendered;
  final Widget Function() error;
  final String label;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, c) {
      final size = resources.dimensions[index]!;
      final dpr = MediaQuery.devicePixelRatioOf(context);
      final target = readerDecodeWidth(size, decodeWidth ?? c.maxWidth, dpr);
      Widget image(
        Uint8List data, {
        bool fallback = false,
        bool report = true,
        int? preview,
        int? band,
      }) => Image(
        image: resources.provider(
          index,
          data,
          preview ?? target,
          maxHeight: fallback ? 8192 : 4096,
        ),
        // The request and tile keys keep the page identity stable. Keep its
        // last frame visible while decoding a sharper size during a pinch.
        gaplessPlayback: true,
        fit: BoxFit.fill,
        width: double.infinity,
        height: double.infinity,
        excludeFromSemantics: true,
        frameBuilder: (context, child, frame, _) {
          if (frame != null && report) {
            WidgetsBinding.instance.addPostFrameCallback((_) => rendered(band));
          }
          return child;
        },
        // A preview is optional. Only a failed page or tile needs a retry.
        errorBuilder: (context, _, _) =>
            preview == null ? error() : const SizedBox.shrink(),
      );
      Widget body() {
        if (size.height <= 4096 && crop) {
          return FutureBuilder<double>(
            future: resources.trims.putIfAbsent(index, () => readerTrim(bytes)),
            builder: (context, s) {
              final factor = 1 / (1 - 2 * (s.data ?? 0));
              return ClipRect(
                child: Transform.scale(scale: factor, child: image(bytes)),
              );
            },
          );
        }
        if (size.height <= 4096 ||
            size.width > 4096 ||
            !resources.decoder.canTile(bytes, size.width * size.height)) {
          return image(bytes, fallback: true);
        }
        // Keep the same Image mounted while switching to sharper tiles.
        // Its last frame stays visible even if the fitted preview was evicted.
        final tiled =
            !resources._fallback.contains(index) &&
            size.height * target / size.width > 4096;
        final fittedWidth = spreadWidth;
        if (!tiled && fittedWidth == null) return image(bytes, fallback: true);
        final scale = c.maxHeight / size.height;
        final showTiles = tiled && !visible.isEmpty && scale > 0;
        if (!showTiles && fittedWidth == null) return const SizedBox.shrink();
        final previewWidth = tiled && fittedWidth != null
            ? readerDecodeWidth(size, fittedWidth, dpr)
            : null;
        final first = !showTiles
            ? 0
            : math.max(0, (visible.top / scale / 2048).floor() - 1);
        final last = !showTiles
            ? 0
            : math.min(
                (size.height / 2048).ceil(),
                (visible.bottom / scale / 2048).ceil() + 1,
              );
        return Stack(
          children: [
            if (fittedWidth != null)
              Positioned.fill(
                child: image(
                  bytes,
                  report: !tiled,
                  preview: previewWidth,
                  fallback:
                      previewWidth == null ||
                      size.height * previewWidth / size.width <= 4096,
                ),
              ),
            for (int n = first; n < last; n++)
              Builder(
                key: ValueKey(n),
                builder: (context) {
                  final top = n * 2048,
                      h = math.min(size.height.toInt() - top, 2048);
                  final focus =
                      visible.top >= top * scale &&
                      visible.top < (top + h) * scale;
                  return Positioned(
                    left: 0,
                    right: 0,
                    top: top * scale,
                    height: h * scale,
                    child: FutureBuilder<Uint8List>(
                      future: resources.tile(
                        index,
                        bytes,
                        top,
                        h,
                        size.width.toInt(),
                      ),
                      builder: (context, s) {
                        if (s.hasError) {
                          if (resources._fallback.add(index)) {
                            WidgetsBinding.instance.addPostFrameCallback((_) {
                              if (!resources._disposed) {
                                resources.onReady(index, size);
                              }
                            });
                          }
                          return const SizedBox.shrink();
                        }
                        if (!s.hasData) {
                          if (fittedWidth != null) {
                            return const SizedBox.shrink();
                          }
                          return const Center(
                            child: CircularProgressIndicator(),
                          );
                        }
                        return image(s.requireData, report: focus, band: n);
                      },
                    ),
                  );
                },
              ),
          ],
        );
      }

      return Semantics(label: label, image: true, child: body());
    },
  );
}

/// Fetch a thumbnail only after a cell remains visible. Scrolling rapidly
/// through the grid never queues an entire chapter of full size images.
class ReaderThumbnail extends StatefulWidget {
  const ReaderThumbnail({
    super.key,
    required this.index,
    required this.previews,
    this.cached,
  });
  final int index;
  final ReaderResourceManager previews;
  final Uint8List? cached;
  @override
  State<ReaderThumbnail> createState() => _ReaderThumbnailState();
}

class _ReaderThumbnailState extends State<ReaderThumbnail> {
  late final Future<Uint8List> bytes = load();
  Future<Uint8List> load() async {
    if (widget.cached case final Uint8List existing) return existing;
    await Future<void>.delayed(const Duration(milliseconds: 250));
    if (!mounted) throw const FormatException();
    return widget.previews.request(widget.index);
  }

  @override
  void dispose() {
    widget.previews.release(widget.index);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<Uint8List>(
    future: bytes,
    builder: (context, snap) {
      if (snap.hasError) return const Icon(Icons.broken_image_outlined);
      if (!snap.hasData) return const Icon(Icons.image_outlined);
      return Image(
        image: widget.previews.provider(
          widget.index,
          snap.requireData,
          192,
          maxHeight: 2048,
        ),
        alignment: Alignment.topCenter,
        fit: BoxFit.cover,
        width: double.infinity,
        height: double.infinity,
        errorBuilder: (_, _, _) => const Icon(Icons.broken_image_outlined),
      );
    },
  );
}
