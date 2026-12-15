import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/localization/app_localizations.dart';
import '../../../app/navigation/app_page_transition.dart';
import '../../../core/content/content_safety_policy.dart';
import '../../../core/widgets/poster_image.dart';
import '../../../core/widgets/software_poster_stub.dart'
    if (dart.library.js_interop) '../../../core/widgets/software_poster_web.dart';
import '../../../shared/models/media_item.dart';
import '../../metadata/application/metadata_content_policy.dart';
import 'artwork_export.dart';

const ValueKey<String> posterFullscreenViewerKey = ValueKey<String>(
  'poster-fullscreen-viewer',
);
const ValueKey<String> posterInteractiveViewerKey = ValueKey<String>(
  'poster-interactive-viewer',
);
const ValueKey<String> posterViewerCloseKey = ValueKey<String>(
  'poster-viewer-close',
);
const ValueKey<String> posterViewerDownloadKey = ValueKey<String>(
  'poster-viewer-download',
);

typedef PosterDownloadCallback = Future<void> Function(BuildContext context);

String maximumQualityArtworkUrl(String imageUrl) {
  final Uri? uri = Uri.tryParse(imageUrl.trim());
  if (uri == null ||
      uri.scheme != 'https' ||
      (uri.hasQuery &&
          !(uri.host == 'image.tmdb.org' &&
              uri.queryParameters.keys.every((name) => name == 'language'))) ||
      uri.hasFragment ||
      uri.userInfo.isNotEmpty ||
      uri.hasPort) {
    return imageUrl;
  }

  final String host = uri.host.toLowerCase();
  final List<String> pathSegments = uri.pathSegments;

  if (RegExp(r'^s\d+\.anilist\.co$').hasMatch(host) &&
      pathSegments.length >= 7 &&
      pathSegments[0] == 'file' &&
      pathSegments[1] == 'anilistcdn' &&
      pathSegments[2] == 'media' &&
      pathSegments[4] == 'cover') {
    final String size = pathSegments[5].toLowerCase();
    if (size == 'large') return imageUrl;
    if (RegExp(r'^b\d+-').hasMatch(pathSegments.last)) {
      return posterCdnVariant(imageUrl, 230);
    }
    if (size != 'medium' && size != 'small') return imageUrl;

    return uri
        .replace(
          pathSegments: <String>[
            ...pathSegments.take(5),
            'large',
            ...pathSegments.skip(6),
          ],
        )
        .toString();
  }

  if (host != 'image.tmdb.org') return imageUrl;

  if (pathSegments.length < 4 ||
      pathSegments[0] != 't' ||
      pathSegments[1] != 'p') {
    return imageUrl;
  }

  final String size = pathSegments[2].toLowerCase();
  if (size == 'original') return imageUrl;
  if (!RegExp(r'^[wh]\d').hasMatch(size)) return imageUrl;

  return uri
      .replace(
        pathSegments: <String>[
          pathSegments[0],
          pathSegments[1],
          'original',
          ...pathSegments.skip(3),
        ],
      )
      .toString();
}

Future<void> showNetworkPosterFullscreenViewer(
  BuildContext context, {
  required String imageUrl,
  required String title,
  String? previewImageUrl,
  MediaItem? media,
}) {
  return _showNetworkImageFullscreenViewer(
    context,
    imageUrl: imageUrl,
    previewImageUrl: previewImageUrl,
    title: title,
    unavailableLabelKey: 'Poster unavailable',
    filenameSuffix: 'poster',
    media: media,
  );
}

Future<void> showNetworkBackdropFullscreenViewer(
  BuildContext context, {
  required String imageUrl,
  required String title,
  MediaItem? media,
}) {
  return _showNetworkImageFullscreenViewer(
    context,
    imageUrl: imageUrl,
    title: title,
    unavailableLabelKey: 'Background image unavailable',
    filenameSuffix: 'background',
    media: media,
  );
}

Future<void> _showNetworkImageFullscreenViewer(
  BuildContext context, {
  required String imageUrl,
  required String title,
  required String unavailableLabelKey,
  required String filenameSuffix,
  String? previewImageUrl,
  MediaItem? media,
}) {
  final source = imageUrl.trim();
  final preview =
      previewImageUrl?.trim() ??
      (kIsWeb
          ? posterCdnVariant(source, filenameSuffix == 'poster' ? 220 : 500)
          : null);
  return showImmersiveArtwork(
    context,
    (_) => ArtworkViewerGate(
      media: media,
      backdrop: filenameSuffix == 'background',
      unavailableLabel: unavailableLabelKey,
      child: _NetworkArtworkViewer(
        title: title,
        preview: preview,
        sources: {
          if (source.isNotEmpty) maximumQualityArtworkUrl(source),
          if (preview != null && preview.isNotEmpty) preview,
          if (source.isNotEmpty) source,
        },
        unavailableLabelKey: unavailableLabelKey,
        filenameSuffix: filenameSuffix,
      ),
    ),
  );
}

class ArtworkViewerGate extends ConsumerWidget {
  const ArtworkViewerGate({
    required this.media,
    required this.unavailableLabel,
    required this.child,
    this.backdrop = false,
    super.key,
  });

  final MediaItem? media;
  final String unavailableLabel;
  final Widget child;
  final bool backdrop;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final item = media;
    if (item == null ||
        ref
                .watch(metadataContentPolicyProvider)
                .artworkFor(item, backdrop: backdrop) ==
            ArtworkVisibility.normal) {
      return child;
    }
    return PosterFullscreenViewer(
      title: context.t(unavailableLabel),
      poster: const SizedBox.shrink(),
    );
  }
}

class _NetworkArtworkViewer extends StatefulWidget {
  const _NetworkArtworkViewer({
    required this.preview,
    required this.title,
    required this.sources,
    required this.unavailableLabelKey,
    required this.filenameSuffix,
  });

  final String title;
  final String? preview;
  final Set<String> sources;
  final String unavailableLabelKey;
  final String filenameSuffix;

  @override
  State<_NetworkArtworkViewer> createState() => _NetworkArtworkViewerState();
}

class _NetworkArtworkViewerState extends State<_NetworkArtworkViewer> {
  Future<({String url, ImageProvider image})?>? _pending;

  Widget _preview() {
    const loading = Center(child: CircularProgressIndicator.adaptive());
    final url = widget.preview;
    if (!kIsWeb ||
        url == null ||
        url.isEmpty ||
        widget.sources.isEmpty ||
        widget.sources.first == url) {
      return loading;
    }
    return Image(
      key: const ValueKey('artwork-preview'),
      image:
          softwarePoster(url, 380, 570, BoxFit.contain) ??
          CachedNetworkImageProvider(url),
      fit: BoxFit.contain,
      filterQuality: FilterQuality.low,
      excludeFromSemantics: true,
      frameBuilder: (_, child, frame, sync) =>
          frame != null || sync ? child : loading,
      errorBuilder: (_, _, _) => loading,
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _pending ??= _load();
  }

  Future<({String url, ImageProvider image})?> _load() async {
    for (final url in widget.sources) {
      if (!mounted) return null;
      final provider =
          softwarePoster(url, null, null, BoxFit.contain) ??
          CachedNetworkImageProvider(url);
      var failed = false;
      await precacheImage(provider, context, onError: (_, _) => failed = true);
      if (!failed) return (url: url, image: provider);
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<({String url, ImageProvider image})?>(
      future: _pending,
      builder: (context, snapshot) {
        final provider = snapshot.data;
        return PosterFullscreenViewer(
          title: widget.title,
          onDownload: provider == null
              ? null
              : (dialogContext) => downloadArtworkImage(
                  dialogContext,
                  imageUrl: provider.url,
                  title: widget.title,
                  filenameSuffix: widget.filenameSuffix,
                ),
          poster: provider != null
              ? Image(
                  image: provider.image,
                  fit: BoxFit.contain,
                  excludeFromSemantics: true,
                )
              : snapshot.connectionState != ConnectionState.done
              ? _preview()
              : Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        Icons.broken_image_outlined,
                        color: Colors.white70,
                      ),
                      const SizedBox(height: 8),
                      Text(
                        context.t(widget.unavailableLabelKey),
                        style: Theme.of(context).textTheme.titleMedium
                            ?.copyWith(color: Colors.white70),
                        textAlign: TextAlign.center,
                      ),
                      if (widget.sources.isNotEmpty)
                        TextButton(
                          style: TextButton.styleFrom(
                            foregroundColor: Colors.white,
                          ),
                          onPressed: () => setState(() => _pending = _load()),
                          child: Text(context.t('Retry')),
                        ),
                    ],
                  ),
                ),
        );
      },
    );
  }
}

Future<void> showPosterFullscreenViewer(
  BuildContext context, {
  required String title,
  required Widget poster,
  PosterDownloadCallback? onDownload,
}) => showImmersiveArtwork(
  context,
  (_) => PosterFullscreenViewer(
    title: title,
    poster: poster,
    onDownload: onDownload,
  ),
);

class PosterFullscreenViewer extends StatefulWidget {
  const PosterFullscreenViewer({
    required this.title,
    required this.poster,
    this.onDownload,
    super.key,
  });

  final String title;
  final Widget poster;
  final PosterDownloadCallback? onDownload;

  @override
  State<PosterFullscreenViewer> createState() => _PosterFullscreenViewerState();
}

class _PosterFullscreenViewerState extends State<PosterFullscreenViewer> {
  final TransformationController _transformationController =
      TransformationController();
  bool _downloading = false;

  void _resetView() {
    _transformationController.value = Matrix4.identity();
  }

  Future<void> _download() async {
    final PosterDownloadCallback? callback = widget.onDownload;
    if (callback == null || _downloading) return;
    setState(() => _downloading = true);
    try {
      await callback(context);
    } finally {
      if (mounted) setState(() => _downloading = false);
    }
  }

  @override
  void dispose() {
    _transformationController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.escape): () {
          Navigator.of(context).maybePop();
        },
      },
      child: Focus(
        autofocus: true,
        child: SizedBox.expand(
          key: posterFullscreenViewerKey,
          child: ColoredBox(
            color: Colors.black,
            child: Stack(
              fit: StackFit.expand,
              children: <Widget>[
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => Navigator.of(context).maybePop(),
                  onDoubleTap: _resetView,
                  child: MouseRegion(
                    cursor: SystemMouseCursors.grab,
                    child: InteractiveViewer(
                      key: posterInteractiveViewerKey,
                      transformationController: _transformationController,
                      minScale: 1,
                      maxScale: 6,
                      scaleFactor: 180,
                      trackpadScrollCausesScale: true,
                      child: Semantics(
                        image: true,
                        label: widget.title,
                        child: SizedBox.expand(child: widget.poster),
                      ),
                    ),
                  ),
                ),
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: SafeArea(
                    minimum: const EdgeInsets.all(12),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: _PosterViewerButton(
                        key: posterViewerCloseKey,
                        tooltip: context.t('Close'),
                        icon: Icons.close_rounded,
                        onPressed: () => Navigator.of(context).maybePop(),
                      ),
                    ),
                  ),
                ),
                if (widget.onDownload != null)
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    child: SafeArea(
                      minimum: const EdgeInsets.all(12),
                      child: Align(
                        alignment: Alignment.centerRight,
                        child: _PosterViewerButton(
                          key: posterViewerDownloadKey,
                          tooltip: context.t('Download'),
                          icon: Icons.download_rounded,
                          busy: _downloading,
                          onPressed: _downloading ? null : _download,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _PosterViewerButton extends StatelessWidget {
  const _PosterViewerButton({
    required this.tooltip,
    required this.icon,
    required this.onPressed,
    this.busy = false,
    super.key,
  });

  final String tooltip;
  final IconData icon;
  final VoidCallback? onPressed;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.black.withValues(alpha: 0.66),
      shape: const CircleBorder(),
      child: IconButton(
        tooltip: tooltip,
        color: Colors.white,
        disabledColor: Colors.white70,
        icon: busy
            ? const SizedBox.square(
                dimension: 20,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: Colors.white,
                ),
              )
            : Icon(icon),
        onPressed: onPressed,
      ),
    );
  }
}
