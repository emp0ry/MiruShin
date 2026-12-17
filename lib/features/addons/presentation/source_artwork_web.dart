import 'dart:async';
import 'dart:js_interop';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:web/web.dart' as web;

import '../../../app/theme/app_radius.dart';

Widget sourceArtworkLayer(Widget child) =>
    defaultTargetPlatform == TargetPlatform.iOS ? _Layer(child) : child;

Widget readerArtworkLayer(Widget child) => _Layer(child);

Widget sourceThumbnail(
  String url,
  Widget fallback,
  double? size, {
  bool readerCover = false,
}) => _Thumbnail(
  key: ValueKey((url, size, readerCover)),
  readerCover: readerCover,
  url: url,
  fallback: fallback,
  size: size,
);

/// Keep the browser artwork in one platform view at the top of the results
/// column. Flutter scrolls and clips it with the column. Interleaving platform
/// views with individual tiles costs extra full-screen surfaces on iOS.
class _Layer extends StatefulWidget {
  const _Layer(this.child);
  final Widget child;

  @override
  State<_Layer> createState() => _LayerState();
}

class _LayerState extends State<_Layer> {
  final tiles = <_ThumbnailState>{};
  web.HTMLDivElement? host;
  bool _scheduled = false;

  void sync() {
    if (_scheduled) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (!mounted || host == null) return;
      final root = context.findRenderObject()! as RenderBox;
      if (!root.attached || !root.hasSize) return;
      for (final tile in tiles) {
        tile.place(root, host!);
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  @override
  Widget build(BuildContext context) => _TrackLayout(
    onLayout: sync,
    child: Stack(
      children: [
        widget.child,
        Positioned.fill(
          child: IgnorePointer(
            child: HtmlElementView.fromTagName(
              tagName: 'div',
              hitTestBehavior: PlatformViewHitTestBehavior.transparent,
              onElementCreated: (node) {
                if (!mounted) return;
                host = node as web.HTMLDivElement;
                host!.setAttribute('aria-hidden', 'true');
                host!.style.cssText =
                    'position:relative;width:100%;height:100%;overflow:hidden;pointer-events:none';
                sync();
              },
            ),
          ),
        ),
      ],
    ),
  );
}

// A preceding addon can insert results without rebuilding the other tiles.
class _TrackLayout extends SingleChildRenderObjectWidget {
  const _TrackLayout({required this.onLayout, required super.child});
  final VoidCallback onLayout;

  @override
  RenderObject createRenderObject(BuildContext context) => _LayoutBox(onLayout);

  @override
  void updateRenderObject(BuildContext context, covariant _LayoutBox box) {
    box.onLayout = onLayout;
  }
}

class _LayoutBox extends RenderProxyBox {
  _LayoutBox(this.onLayout);
  VoidCallback onLayout;

  @override
  void performLayout() {
    super.performLayout();
    onLayout();
  }
}

class _Thumbnail extends StatefulWidget {
  const _Thumbnail({
    required super.key,
    required this.url,
    required this.fallback,
    required this.readerCover,
    this.size,
  });
  final String url;
  final bool readerCover;
  final Widget fallback;
  final double? size;

  @override
  State<_Thumbnail> createState() => _ThumbnailState();
}

class _ThumbnailState extends State<_Thumbnail> {
  // At most two full-size images decoding. Only the cropped, display-sized
  // copies stay mounted inside SourceArtworkWindow.
  static final _lanes = List.generate(2, (_) => Future<void>.value());
  static int _next = 0;
  late final _LayerState? _layer;
  web.HTMLImageElement? _loading;
  web.HTMLCanvasElement? _canvas;

  @override
  void initState() {
    super.initState();
    _layer = context.findAncestorStateOfType<_LayerState>();
    if (_layer == null) return;
    _layer.tiles.add(this);
    final index = _next++ % _lanes.length;
    _lanes[index] = _lanes[index].then((_) => _load());
  }

  Future<void> _load() async {
    if (!mounted) return;
    // Cross-origin artwork can be displayed without permission to read its
    // pixels. Never set crossOrigin, call getImageData or export the canvas.
    final image = _loading = web.HTMLImageElement()
      // Reader artwork can require the same public origin as chapter images.
      // Never expose a page path, query, local development host or token.
      ..referrerPolicy =
          widget.readerCover && Uri.base.origin == 'https://mirushin.emp0ry.com'
          ? 'origin'
          : 'no-referrer'
      ..src = widget.url;
    try {
      await image.decode().toDart.timeout(const Duration(seconds: 6));
      if (!mounted || image.naturalWidth == 0 || image.naturalHeight == 0) {
        return;
      }
      final icon = widget.size != null;
      final width = icon ? 84 : 216;
      final height = icon ? 84 : 144;
      final canvas = web.HTMLCanvasElement()
        ..width = width
        ..height = height;
      final scale = math.max(
        width / image.naturalWidth,
        height / image.naturalHeight,
      );
      final w = image.naturalWidth * scale, h = image.naturalHeight * scale;
      final ctx = canvas.getContext('2d')! as web.CanvasRenderingContext2D;
      ctx.drawImage(image, (width - w) / 2, (height - h) / 2, w, h);
      canvas.style
        ..position = 'absolute'
        ..borderRadius = icon ? '50%' : '${AppRadius.md}px';
      setState(() => _canvas = canvas);
      _layer!.sync();
    } catch (_) {
      // A missing or invalid file leaves the existing fallback visible.
    } finally {
      image.removeAttribute('src');
      _loading = null;
    }
  }

  void place(RenderBox root, web.HTMLDivElement parent) {
    final canvas = _canvas;
    if (canvas == null) return;
    final box = context.findRenderObject()! as RenderBox;
    if (!box.attached || !box.hasSize) return;
    final offset = box.localToGlobal(Offset.zero, ancestor: root);
    canvas.style
      ..left = '${offset.dx}px'
      ..top = '${offset.dy}px'
      ..width = '${box.size.width}px'
      ..height = '${box.size.height}px';
    if (canvas.parentElement != parent) parent.appendChild(canvas);
  }

  @override
  void dispose() {
    _layer?.tiles.remove(this);
    _loading?.removeAttribute('src');
    _canvas
      ?..remove()
      ..width = 0
      ..height = 0;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_layer == null) {
      return Image.network(
        widget.url,
        fit: BoxFit.cover,
        webHtmlElementStrategy: WebHtmlElementStrategy.prefer,
        errorBuilder: (_, _, _) => widget.fallback,
      );
    }
    return _canvas == null ? widget.fallback : const SizedBox.expand();
  }
}
