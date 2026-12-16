import 'dart:convert';

import '../protocol/addon_urls.dart';
import 'sora_models.dart';

/// Only links supplied by the installed module. Never construct a stream URL
/// from a provider identifier, or forward a module's headers to the browser.
class SoraBrowserLink {
  const SoraBrowserLink(this.uri, {required this.player, this.label = ''});

  final Uri uri;
  final bool player;
  final String label;
}

Map<String, dynamic> _payload(String href) {
  if (href.length > 256 * 1024 ||
      !RegExp(r'^[a-zA-Z][a-zA-Z0-9+.-]{0,36}:%7[bB]').hasMatch(href)) {
    return const {};
  }
  try {
    final data = jsonDecode(
      Uri.decodeComponent(href.substring(href.indexOf(':') + 1)),
    );
    if (data is Map<String, dynamic>) return data;
  } on FormatException {
    // Some modules use a custom scheme with non-JSON content.
  } on ArgumentError {
    // Malformed percent escapes are not valid module data.
  }
  return const {};
}

const _playerFields = {
  'translations',
  'only_episode',
  'only_season',
  'season',
  'episode',
};

Uri? _publicPage(Object? value, Set<String> hosts, {required bool player}) {
  if (value is! String ||
      value.length > 2048 ||
      !value.startsWith('https://')) {
    return null;
  }
  try {
    final uri = addonHttpUri(value);
    final host = uri.host;
    if (!hosts.contains(host) ||
        uri.hasPort ||
        uri.path.length <= 1 ||
        !RegExp(r'^[a-z0-9.-]+\.[a-z]{2,63}$').hasMatch(host) ||
        isLocalAddonHost(host) ||
        RegExp(
          r'(^|\.)(emp0ry\.com|mirushin\.com|workers\.dev|internal|home|arpa|localhost|local|test|invalid|onion|example|cloudflare\.com|supabase\.co|nip\.io|sslip\.io)$',
        ).hasMatch(host) ||
        !value.startsWith('https://$host/') ||
        value.contains(RegExp(r'%(?:00|0a|0d|5c)', caseSensitive: false))) {
      return null;
    }
    if (uri.hasQuery) {
      if (!player) return null;
      for (final field in uri.queryParametersAll.entries) {
        if (!_playerFields.contains(field.key) ||
            field.value.length != 1 ||
            !RegExp(
              r'^(?:true|false|[0-9]{1,10}(?:,[0-9]{1,10}){0,15})$',
            ).hasMatch(field.value.single)) {
          return null;
        }
      }
    }
    return uri;
  } on AddonException {
    return null;
  } on FormatException {
    return null;
  } on ArgumentError {
    return null;
  }
}

List<SoraBrowserLink> soraBrowserLinks({
  required SoraSearchResult source,
  required SoraEpisode episode,
  required Set<String> hosts,
  required String baseUrl,
}) {
  if (hosts.isEmpty) return const [];
  final episodeData = _payload(episode.href);
  final choices = <Uri, SoraBrowserLink>{};
  final options = episodeData['options'] ?? episode.raw['options'];
  if (options is List) {
    for (final option in options.take(48)) {
      if (option is! Map) continue;
      final uri = _publicPage(option['iframe_url'], hosts, player: true);
      if (uri == null) continue;
      final name = option['dubbing'];
      final label =
          name is String &&
              name.length <= 64 &&
              !name.contains(
                RegExp(r'[\x00-\x1f\x7f\u202a-\u202e\u2066-\u2069]'),
              )
          ? name.trim()
          : '';
      choices.putIfAbsent(
        uri,
        () => SoraBrowserLink(uri, player: true, label: label),
      );
    }
  }
  if (choices.isNotEmpty) return choices.values.toList(growable: false);

  // Some addons expose a public title page instead of individual embeds.
  // Require both packets to agree and keep navigation on the addon's own site.
  final page = _publicPage(episodeData['animeUrl'], hosts, player: false);
  if (page != null &&
      page.host == Uri.tryParse(baseUrl)?.host &&
      _payload(source.href)['animeUrl'] == page.toString()) {
    return [SoraBrowserLink(page, player: false)];
  }
  return const [];
}
