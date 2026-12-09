import '../data/addon_transport.dart';
import 'addon_protocol.dart';
import 'addon_urls.dart';
import 'torrent_source.dart';

class AddonMedia {
  AddonMedia(
    AddonJson json, {
    required String expectedType,
    this.extended = false,
  }) : id = addonText(json['id']) ?? '',
       type = addonText(json['type']) ?? '',
       title = addonText(json['name']) ?? '',
       description = addonText(json['description'], max: 8192) ?? '',
       release = addonText(json['releaseInfo']) ?? '',
       externalIds = extended
           ? addonExternalIds(json['externalIds'])
           : const {},
       rating = AddonContentPolicy.rating(
         extended ? json['classification'] : null,
       ),
       videos = addonObjects(json['videos']),
       direction = extended && json['readingDirection'] == 'rtl'
           ? 'rtl'
           : 'ltr' {
    if (!safeAddonRouteValue(id) || type != expectedType || title.isEmpty) {
      throw const AddonException('The addon returned invalid media metadata.');
    }
  }

  final bool extended;
  final String id;
  final String type;
  final String title;
  final String description;
  final String release;
  final Map<String, String> externalIds;
  final AddonRating rating;
  final List<AddonJson> videos;
  final String direction;
}

Map<String, String> addonExternalIds(Object? value) => {
  if (value is AddonJson)
    for (final MapEntry<String, Object?> entry in value.entries)
      if (addonText(entry.value) case final String id
          when safeAddonRouteValue(entry.key) && safeAddonRouteValue(id))
        entry.key: id,
};

enum AddonStreamKind { http, external, youtube, torrent, unsupported }

class AddonStream {
  AddonStream(AddonJson json)
    : label =
          addonText(json['description']) ??
          addonText(json['title']) ??
          addonText(json['name']) ??
          'Stream',
      direct = addonText(json['url'], max: 8192),
      external = addonText(json['externalUrl'], max: 8192),
      youtubeId = addonText(json['ytId']),
      infoHash = addonText(json['infoHash']),
      fileIndex = json['fileIdx'] is int ? json['fileIdx']! as int : null,
      _invalidFileIndex = json['fileIdx'] != null && json['fileIdx'] is! int,
      hints = json['behaviorHints'] is AddonJson
          ? json['behaviorHints']! as AddonJson
          : const {},
      subtitles = addonObjects(json['subtitles']);

  final String label;
  final String? direct;
  final String? external;
  final String? youtubeId;
  final String? infoHash;
  final int? fileIndex;
  final bool _invalidFileIndex;
  final AddonJson hints;
  final List<AddonJson> subtitles;

  TorrentSource? get torrent => _invalidFileIndex
      ? null
      : TorrentSource.parse(hash: infoHash, url: direct, fileIndex: fileIndex);

  AddonStreamKind get kind {
    if (direct != null &&
        (direct!.startsWith('https://') || direct!.startsWith('http://'))) {
      return AddonStreamKind.http;
    }
    if (external != null) return AddonStreamKind.external;
    if (RegExp(r'^[a-zA-Z0-9_-]{11}$').hasMatch(youtubeId ?? '')) {
      return AddonStreamKind.youtube;
    }
    if (torrent != null) {
      return AddonStreamKind.torrent;
    }
    return AddonStreamKind.unsupported;
  }

  Map<String, String> get requestHeaders {
    final Object? proxy = hints['proxyHeaders'];
    final Object? supplied = proxy is AddonJson ? proxy['request'] : null;
    if (supplied is! AddonJson || hints['notWebReady'] != true) return const {};
    final Map<String, String> safe = {};
    for (final MapEntry<String, Object?> entry in supplied.entries) {
      final String key = entry.key.toLowerCase();
      final Object? value = entry.value;
      if (!const {
            'accept',
            'accept-language',
            'user-agent',
            'referer',
            'origin',
          }.contains(key) ||
          value is! String ||
          value.length > 1024 ||
          value.contains(RegExp(r'[\u0000-\u001f\u007f]'))) {
        continue;
      }
      if (key == 'referer' || key == 'origin') {
        try {
          final Uri uri = addonHttpUri(value);
          safe[key] = key == 'origin' ? uri.origin : '${uri.origin}/';
        } on AddonException {
          continue;
        }
      } else {
        safe[key] = value;
      }
    }
    return Map.unmodifiable(safe);
  }
}
