import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../../app/theme/app_radius.dart';
import '../../../core/widgets/software_poster_stub.dart'
    if (dart.library.js_interop) '../../../core/widgets/software_poster_web.dart';
import '../protocol/addon_urls.dart';

/// Display only public HTTPS icons. Never use a configured manifest's query
/// or credentials as an implicit image URL.
String webAddonIconUrl(Object? value, {String? manifestUrl}) {
  if (value is! String || value.length > 8192) return '';
  Uri? uri = Uri.tryParse(value.trim());
  if (uri == null || (uri.path.isEmpty && !uri.hasAuthority)) return '';
  if (!uri.hasScheme) {
    final base = Uri.tryParse(manifestUrl ?? '');
    if (base == null || base.scheme != 'https') return '';
    uri = base.resolveUri(uri);
  }
  if (uri.scheme != 'https' ||
      uri.authority.contains('@') ||
      isLocalAddonHost(uri.host) ||
      !RegExp(r'^(?:[a-z0-9-]+\.)+[a-z]{2,63}$').hasMatch(uri.host)) {
    return '';
  }
  return uri.toString();
}

// Addon hosts often allow displaying a cover but not reading its bytes.
// Use one browser image request without a preliminary cross-origin fetch.
Widget addonArtwork(
  String url,
  Widget fallback, {
  double? size,
  bool sourceRow = false,
}) {
  if (url.trim().isEmpty) return fallback;
  if (kIsWeb) {
    final uri = Uri.tryParse(url);
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty) {
      return fallback;
    }
    // HTML platform views between Flutter tiles force extra full-screen
    // surfaces in WebKit. Draw bounded pixels in the existing canvas instead.
    if (sourceRow && defaultTargetPlatform == TargetPlatform.iOS) {
      final iconPixels = size == null ? null : (size * 3).ceil();
      return Image(
        image: softwarePoster(
          url,
          iconPixels ?? 216,
          iconPixels ?? 144,
          BoxFit.cover,
          thumbnail: true,
        )!,
        fit: BoxFit.cover,
        filterQuality: FilterQuality.low,
        errorBuilder: (context, error, stack) => fallback,
      );
    }
    return Image.network(
      url,
      width: size,
      height: size,
      fit: BoxFit.cover,
      webHtmlElementStrategy: WebHtmlElementStrategy.prefer,
      errorBuilder: (context, error, stack) => fallback,
    );
  }
  return CachedNetworkImage(
    imageUrl: url,
    width: size,
    height: size,
    fit: BoxFit.cover,
    placeholder: size == null ? null : (context, url) => fallback,
    errorWidget: (context, url, error) => fallback,
  );
}

class AddonIcon extends StatelessWidget {
  const AddonIcon({
    super.key,
    required this.url,
    required this.size,
    this.name = '',
    this.manifestUrl,
    this.round = false,
    this.sourceRow = false,
  });

  final String url;
  final double size;
  final String name;
  final String? manifestUrl;
  final bool round;
  final bool sourceRow;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final label = name.trim();
    final fallback = ColoredBox(
      color: scheme.primary.withValues(alpha: 0.14),
      child: Center(
        child: kIsWeb && label.isNotEmpty
            ? Text(
                label.characters.first.toUpperCase(),
                style: TextStyle(
                  fontSize: size * .45,
                  fontWeight: FontWeight.bold,
                  color: scheme.primary,
                ),
              )
            : Icon(Icons.extension_rounded, size: size * 0.48),
      ),
    );
    final image = addonArtwork(
      kIsWeb ? webAddonIconUrl(url, manifestUrl: manifestUrl) : url,
      fallback,
      size: size,
      sourceRow: sourceRow,
    );
    return SizedBox.square(
      dimension: size,
      child: round
          ? ClipOval(child: image)
          : ClipRRect(borderRadius: AppRadius.all(AppRadius.md), child: image),
    );
  }
}
