import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart'
    show SynchronousFuture, visibleForTesting;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_widget_from_html_core/flutter_widget_from_html_core.dart';
import 'package:go_router/go_router.dart';
import 'package:image/image.dart' as image;
import 'package:url_launcher/url_launcher.dart';

import '../../../../app/app_routes.dart';
import '../../../../app/localization/app_localizations.dart';
import '../../../../app/theme/deferred_fonts.dart';
import '../../../../core/widgets/app_text.dart';
import '../../../../shared/utils/anilist_markup.dart';
import '../../application/anilist_profile_provider.dart';

class ExpandableAniListText extends StatefulWidget {
  const ExpandableAniListText({
    super.key,
    required this.text,
    this.maxLines = 2,
    this.style,
  });

  final int maxLines;
  final TextStyle? style;

  final String text;

  @override
  State<ExpandableAniListText> createState() => _ExpandableAniListTextState();
}

class _ExpandableAniListTextState extends State<ExpandableAniListText>
    with RebuildOnFonts {
  bool _expanded = false;
  AniListMarkup? _parsedMarkup;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _parsedMarkup = null;
  }

  @override
  void didUpdateWidget(covariant ExpandableAniListText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.text != widget.text ||
        oldWidget.maxLines != widget.maxLines) {
      _expanded = false;
      _parsedMarkup = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final style =
        widget.style ??
        Theme.of(context).textTheme.bodyMedium?.copyWith(letterSpacing: 0);
    final markup = _parsedMarkup ??= AniListMarkup.parse(
      widget.text,
      spoilerLabel: context.t('Spoiler'),
      previewLines: widget.maxLines,
    );
    return LayoutBuilder(
      builder: (context, box) {
        final painter = TextPainter(
          text: TextSpan(text: markup.previewText, style: style),
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
          maxLines: widget.maxLines,
        )..layout(maxWidth: box.maxWidth);
        final overflows = painter.didExceedMaxLines;
        painter.dispose();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (overflows && !_expanded && markup.preview == null)
              AppText(
                markup.previewText,
                maxLines: widget.maxLines,
                overflow: TextOverflow.ellipsis,
                style: style,
              )
            else
              AniListRichText(
                overflows && !_expanded ? markup.preview! : markup,
                style: style,
              ),
            if (overflows)
              TextButton(
                onPressed: () => setState(() => _expanded = !_expanded),
                style: TextButton.styleFrom(
                  padding: EdgeInsets.zero,
                  minimumSize: const Size(0, 34),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                child: Text(context.t(_expanded ? 'Show less' : 'Show more')),
              ),
          ],
        );
      },
    );
  }
}

class AniListRichText extends ConsumerWidget {
  const AniListRichText(this.markup, {this.style, super.key});

  final AniListMarkup markup;
  final TextStyle? style;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (markup.isPlainText) return AppText(markup.previewText, style: style);
    return HtmlWidget(
      markup.html,
      textStyle: style,
      factoryBuilder: _AniListWidgetFactory.new,
      onTapUrl: (url) async {
        final uri = aniListMarkupLink(url);
        if (uri == null) return false;
        final profile = uri.host == 'anilist.co'
            ? RegExp(r'^/user/([\w-]+)/?$').firstMatch(uri.path)
            : null;
        if (profile != null && !uri.hasQuery && !uri.hasFragment) {
          try {
            final id = await ref
                .read(aniListProfileClientProvider)
                .userIdByName(profile[1]!);
            if (!context.mounted) return true;
            if (id != null) {
              context.push(AppRoutes.profileUserPath(id));
              return true;
            }
          } catch (_) {
            // The public profile may be unavailable through the API.
          }
        }
        if (!context.mounted) return true;
        try {
          if (await launchUrl(uri, mode: LaunchMode.externalApplication)) {
            return true;
          }
        } catch (_) {
          // Some platforms throw when there is no URL handler.
        }
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(context.t('Could not open link'))),
          );
        }
        return true;
      },
    );
  }
}

class _AniListWidgetFactory extends WidgetFactory {
  @override
  Widget? buildImageWidget(BuildTree tree, ImageSource src) {
    final uri = aniListMarkupImage(src.url);
    if (uri == null) return null;
    return Image(
      image: _StaticImage(uri.removeFragment()),
      semanticLabel: src.image?.alt,
      fit: BoxFit.contain,
      errorBuilder: (context, error, stackTrace) =>
          const Icon(Icons.broken_image_outlined, size: 24),
    );
  }
}

class _StaticImage extends ImageProvider<Uri> {
  const _StaticImage(this.uri);

  final Uri uri;

  static const _imageContentTypes = {
    'application/octet-stream',
    'image/gif',
    'image/jpeg',
    'image/png',
    'image/webp',
  };
  static const _maximumBytes = 6 * 1024 * 1024;
  static const _timeout = Duration(seconds: 12);
  static final _client = Dio(
    BaseOptions(
      connectTimeout: _timeout,
      receiveTimeout: _timeout,
      followRedirects: false,
    ),
  );

  @override
  Future<Uri> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(uri);

  @override
  ImageStreamCompleter loadImage(Uri key, ImageDecoderCallback decode) =>
      OneFrameImageStreamCompleter(_load(key));

  static Future<ImageInfo> _load(Uri uri) async {
    final data = await _download(uri);
    return ImageInfo(image: await decodeAniListImagePreview(data));
  }

  static Future<Uint8List> _download(Uri uri) async {
    final cancel = CancelToken();
    final timeout = Timer(
      _timeout,
      () => cancel.cancel('Image download timed out'),
    );
    try {
      final response = await _client.getUri<ResponseBody>(
        uri,
        options: Options(responseType: ResponseType.stream),
        cancelToken: cancel,
        onReceiveProgress: (received, total) {
          if (received > _maximumBytes || total > _maximumBytes) {
            cancel.cancel('Image is too large');
          }
        },
      );
      final length = int.tryParse(
        response.headers.value(Headers.contentLengthHeader) ?? '',
      );
      final contentType = response.headers
          .value(Headers.contentTypeHeader)
          ?.split(';')
          .first
          .trim()
          .toLowerCase();
      if (response.isRedirect ||
          (length != null && length > _maximumBytes) ||
          (contentType != null && !_imageContentTypes.contains(contentType))) {
        cancel.cancel('Image response rejected');
        throw const FormatException('Unsupported image response');
      }

      final bytes = BytesBuilder(copy: false);
      await for (final chunk in response.data!.stream) {
        if (chunk.length > _maximumBytes - bytes.length) {
          cancel.cancel('Image is too large');
          throw const FormatException('Image is too large');
        }
        bytes.add(chunk);
      }
      return bytes.takeBytes();
    } finally {
      timeout.cancel();
    }
  }
}

const _maximumPixels = 20 * 1000 * 1000;
const _maximumDimension = 8192;
const _previewDimension = 1600;
@visibleForTesting
Future<ui.Image> decodeAniListImagePreview(Uint8List data) async {
  final dimensions = _imageDimensions(data);
  if (dimensions == null ||
      dimensions.width < 1 ||
      dimensions.height < 1 ||
      dimensions.width > _maximumDimension ||
      dimensions.height > _maximumDimension ||
      dimensions.width * dimensions.height > _maximumPixels) {
    throw const FormatException('Unsupported image format or dimensions');
  }

  final wide = dimensions.width >= dimensions.height;
  final codec = await ui.instantiateImageCodec(
    data,
    targetWidth: wide ? _previewDimension : null,
    targetHeight: wide ? null : _previewDimension,
    allowUpscaling: false,
  );
  try {
    final frame = await codec.getNextFrame();
    return frame.image;
  } finally {
    codec.dispose();
  }
}

({int width, int height})? _imageDimensions(Uint8List bytes) {
  if (bytes.length < 24) return null;
  final data = ByteData.sublistView(bytes);
  if (data.getUint32(0) == 0x89504e47 &&
      data.getUint32(4) == 0x0d0a1a0a &&
      data.getUint32(12) == 0x49484452) {
    return (width: data.getUint32(16), height: data.getUint32(20));
  }
  if (data.getUint32(0) == 0x47494638 &&
      (data.getUint16(4) == 0x3761 || data.getUint16(4) == 0x3961)) {
    return (
      width: data.getUint16(6, Endian.little),
      height: data.getUint16(8, Endian.little),
    );
  }

  final image.Decoder? decoder;
  if (data.getUint16(0) == 0xffd8) {
    decoder = image.JpegDecoder();
  } else if (data.getUint32(0) == 0x52494646 &&
      data.getUint32(8) == 0x57454250) {
    decoder = image.WebPDecoder();
  } else {
    return null;
  }
  final info = decoder.startDecode(bytes);
  return info == null ? null : (width: info.width, height: info.height);
}
