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
       rating = AddonContentPolicy.rating(json['classification']),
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

// Render provider text only. A link on one line must not erase the release
// notes on the others. Never derive display data from transport URLs or headers.
final _sensitive = RegExp(
  r'(?:[a-z0-9+.-]{1,24}://|https?%3a%2f%2f|magnet:|www\.)\S*'
  r'|\b(?:bearer|authorization|cookie|password|token|api[_-]?key|signature)\b[\s:=]+\S+.*'
  r'|\b(?:[0-9a-f]{40,}|[a-z2-7]{32})\b',
  caseSensitive: false,
);
String? streamText(Object? value) {
  if (value is! String || value.isEmpty) return null;
  final bounded = value.length > 8192 ? value.substring(0, 8192) : value;
  final text = bounded
      .replaceAll('\r', '\n')
      .replaceAll(
        RegExp(r'[\x00-\x08\x0b-\x1f\x7f\u202a-\u202e\u2066-\u2069]'),
        '',
      )
      .split('\n')
      .map((line) => line.replaceAll(_sensitive, '').trim())
      .where((line) => line.isNotEmpty)
      .take(40)
      .join('\n');
  return text.isEmpty ? null : text;
}

int? _count(Object? raw) {
  final n = raw is int
      ? raw
      : raw is String
      ? int.tryParse(raw, radix: 10)
      : null;
  return n != null && n >= 0 && n <= 9007199254740991 ? n : null;
}

class AddonStream {
  AddonStream(AddonJson json)
    : name = streamText(json['name']),
      description = streamText(json['description']),
      title = streamText(json['title']),
      reportedSeeds = _count(json['seeders'] ?? json['seeds']),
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

  final String? name;
  final String? description;
  final String? title;
  final int? reportedSeeds;

  String get label {
    final parts = <String>{?name, ?description, ?title};
    return parts.isEmpty ? 'Stream' : parts.join(' · ');
  }

  List<String> displayLines(String provider, AddonJson raw, AddonJson details) {
    final lines = <String>{};
    void add(String? text) {
      if (text == null) return;
      for (final line in text.split('\n')) {
        if (line.toLowerCase() != provider.trim().toLowerCase()) {
          lines.add(line);
        }
      }
    }

    add(name);
    add(description);
    add(title);
    final file = hints['filename'];
    if (file is String && !_sensitive.hasMatch(file)) {
      add(streamText(file.split(RegExp(r'[/\\]')).last));
    }
    final attributes = <String>{};
    for (final key in [
      'releaseName',
      'resolution',
      'quality',
      'codec',
      'videoCodec',
      'hdr',
      'dolbyVision',
      'audio',
      'audioLanguages',
      'dub',
      'releaseGroup',
    ]) {
      final value = details[key] ?? raw[key] ?? hints[key];
      if (value == true && (key == 'hdr' || key == 'dolbyVision')) {
        attributes.add(key == 'hdr' ? 'HDR' : 'Dolby Vision');
      }
      for (final v in (value is List ? value.take(16) : [value])) {
        if (v is! String || v.length > 128) continue;
        if (streamText(v) case final String text) {
          if (!lines.contains(text)) attributes.add(text);
        }
      }
    }
    final size = _count(hints['videoSize']);
    if (size != null && size > 0) {
      attributes.add(
        size >= 1073741824
            ? '${(size / 1073741824).toStringAsFixed(2)} GiB'
            : size >= 1048576
            ? '${(size / 1048576).toStringAsFixed(1)} MiB'
            : '$size B',
      );
    }
    if (attributes.isNotEmpty) lines.add(attributes.join(' · '));
    return List.unmodifiable(lines);
  }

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
