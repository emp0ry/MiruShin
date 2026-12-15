import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'software_poster_stub.dart'
    if (dart.library.js_interop) 'software_poster_web.dart';

class SensitiveArtworkBlur extends StatelessWidget {
  const SensitiveArtworkBlur({
    required this.enabled,
    required this.child,
    super.key,
  });

  final bool enabled;
  final Widget child;

  @override
  Widget build(BuildContext context) => enabled
      ? ClipRect(
          child: ImageFiltered(
            imageFilter: ui.ImageFilter.blur(sigmaX: 18, sigmaY: 18),
            child: child,
          ),
        )
      : child;
}

/// Uses physical paint bounds to select a CDN variant and a memory decode size.
class PosterImage extends StatelessWidget {
  const PosterImage({
    required this.imageUrl,
    this.fit = BoxFit.cover,
    this.placeholder,
    this.errorWidget,
    super.key,
  });

  final String imageUrl;
  final BoxFit fit;
  final PlaceholderWidgetBuilder? placeholder;
  final LoadingErrorWidgetBuilder? errorWidget;

  /// Resolve the same source used by the thumbnail so viewers can fall back
  /// to that cached version when the original is unavailable.
  static String sourceForLayout(
    BuildContext context,
    String imageUrl, {
    required double width,
    required double height,
    BoxFit fit = BoxFit.cover,
  }) {
    final dpr = MediaQuery.devicePixelRatioOf(context);
    return posterForDisplay(imageUrl, width, height, dpr, fit, web: kIsWeb);
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final dpr = MediaQuery.devicePixelRatioOf(context);
      final width = _physicalExtent(constraints.maxWidth, dpr);
      final height = _physicalExtent(constraints.maxHeight, dpr);
      final source = sourceForLayout(
        context,
        imageUrl,
        width: constraints.maxWidth,
        height: constraints.maxHeight,
        fit: fit,
      );
      Widget load(String url, Widget Function(Object error) onError) => Image(
        key: ValueKey(url),
        image:
            softwarePoster(url, width, height, fit) ??
            (kIsWeb
                ? CachedNetworkImageProvider(url)
                : _PosterDecode((
                    source: CachedNetworkImageProvider(url),
                    width: width,
                    height: height,
                    fit: fit,
                  ))),
        fit: fit,
        filterQuality: kIsWeb ? FilterQuality.low : FilterQuality.medium,
        excludeFromSemantics: true,
        frameBuilder: (context, child, frame, synchronouslyLoaded) =>
            frame == null && !synchronouslyLoaded
            ? placeholder?.call(context, imageUrl) ?? child
            : child,
        errorBuilder: (context, error, _) => onError(error),
      );
      Widget unavailable(Object error) =>
          errorWidget?.call(context, imageUrl, error) ??
          const SizedBox.shrink();
      return load(
        source,
        (error) => source == imageUrl
            ? unavailable(error)
            : load(imageUrl, unavailable),
      );
    },
  );
}

int? _physicalExtent(double extent, double dpr) =>
    extent.isFinite && extent > 0 ? (extent * dpr).ceil() : null;

/// A Retina grid cell must not force an original cover for every title.
/// A preview stays on the provider's CDN. Signed and unknown URLs are opaque.
String posterForDisplay(
  String url,
  double logicalWidth,
  double logicalHeight,
  double dpr,
  BoxFit fit, {
  required bool web,
}) {
  if (web && logicalWidth > 0 && logicalWidth <= 230) {
    final edge = math.max(
      logicalWidth,
      fit == BoxFit.cover && logicalHeight.isFinite ? logicalHeight * .74 : 0.0,
    );
    if (edge <= 245) {
      final pixels = math.min(edge * dpr, 230.0).ceil();
      return posterCdnVariant(url, pixels);
    }
  }
  return _posterUrlForPixels(
    url,
    _physicalExtent(logicalWidth, dpr),
    _physicalExtent(logicalHeight, dpr),
    fit,
  );
}

String _posterUrlForPixels(String url, int? width, int? height, BoxFit fit) =>
    width == null
    ? url
    : posterCdnVariant(
        url,
        fit == BoxFit.cover
            ? math.max(width, ((height ?? 0) * .74).ceil())
            : width,
      );

String posterCdnVariant(String url, int width) {
  final uri = Uri.tryParse(url);
  if (uri == null ||
      uri.scheme != 'https' ||
      uri.hasQuery ||
      uri.hasFragment ||
      uri.userInfo.isNotEmpty ||
      uri.hasPort) {
    return url;
  }
  final segments = uri.pathSegments.toList();
  if (uri.host == 's4.anilist.co' &&
      segments.length == 7 &&
      segments[0] == 'file' &&
      segments[1] == 'anilistcdn' &&
      segments[2] == 'media' &&
      (segments[3] == 'anime' || segments[3] == 'manga') &&
      segments[4] == 'cover' &&
      const {'small', 'medium', 'large'}.contains(segments[5])) {
    // Some AniList covers use /medium/b<ID>-… even for extraLarge.
    // An invented /large/ URL for these assets returns 404.
    final mediumOnly =
        segments[5] != 'large' && RegExp(r'^b\d+-').hasMatch(segments.last);
    segments[5] = width <= 100
        ? 'small'
        : width <= 230 || mediumOnly
        ? 'medium'
        : 'large';
  } else if (uri.host == 'image.tmdb.org' &&
      segments.length == 4 &&
      segments[0] == 't' &&
      segments[1] == 'p' &&
      const {
        'w92',
        'w154',
        'w185',
        'w342',
        'w500',
        'w780',
        'original',
      }.contains(segments[2])) {
    const sizes = [92, 154, 185, 342, 500, 780];
    final size = sizes.firstWhere(
      (value) => value >= width,
      orElse: () => sizes.last,
    );
    segments[2] = 'w$size';
  } else {
    return url;
  }
  return uri.replace(pathSegments: segments).toString();
}

typedef _PosterKey = ({
  CachedNetworkImageProvider source,
  int? width,
  int? height,
  BoxFit fit,
});

class _PosterDecode extends ImageProvider<_PosterKey> {
  const _PosterDecode(this.keyData);

  final _PosterKey keyData;

  @override
  Future<_PosterKey> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(keyData);

  @override
  ImageStreamCompleter loadImage(_PosterKey key, ImageDecoderCallback decode) {
    final stream = key.source.loadImage(
      key.source,
      (buffer, {getTargetSize}) => decode(
        buffer,
        getTargetSize: (width, height) =>
            posterDecodeSize(width, height, key.width, key.height, key.fit),
      ),
    );
    stream.addEphemeralErrorListener((_, _) {
      scheduleMicrotask(() => PaintingBinding.instance.imageCache.evict(key));
    });
    return stream;
  }
}

/// Keep enough source pixels to paint the fitted image, without enlarging it.
ui.TargetImageSize posterDecodeSize(
  int sourceWidth,
  int sourceHeight,
  int? paintWidth,
  int? paintHeight,
  BoxFit fit,
) {
  if (paintWidth == null) {
    return ui.TargetImageSize(height: paintHeight?.clamp(1, sourceHeight));
  }
  if (paintHeight == null) {
    return ui.TargetImageSize(width: paintWidth.clamp(1, sourceWidth));
  }

  final widthScale = paintWidth / sourceWidth;
  final heightScale = paintHeight / sourceHeight;
  final scale = switch (fit) {
    BoxFit.cover || BoxFit.fill => math.max(widthScale, heightScale),
    BoxFit.contain || BoxFit.scaleDown => math.min(widthScale, heightScale),
    BoxFit.fitWidth => widthScale,
    BoxFit.fitHeight => heightScale,
    BoxFit.none => 1.0,
  }.clamp(0.0, 1.0);
  return ui.TargetImageSize(
    width: (sourceWidth * scale).ceil().clamp(1, sourceWidth),
  );
}
