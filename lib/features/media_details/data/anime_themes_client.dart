import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../shared/models/media_item.dart';

final Provider<AnimeThemesClient> animeThemesClientProvider =
    Provider<AnimeThemesClient>((Ref ref) => AnimeThemesClient());

class AnimeThemesClient {
  AnimeThemesClient({Dio? dio})
    : _dio =
          dio ??
          Dio(
            BaseOptions(
              connectTimeout: const Duration(seconds: 8),
              receiveTimeout: const Duration(seconds: 12),
              headers: const {
                'Accept': 'application/json',
                if (!kIsWeb) 'User-Agent': 'MiruShin',
              },
            ),
          );

  static const _fields = '''
    slug year title { romaji english native }
    synonyms { text }
    resourcesV2 { site externalId }
    imagesV2 { facet link }
    themes {
      slug type sequence
      song { title { romaji native } }
      entries { episodes version nsfw spoiler videos { nodes { tags link } } }
    }
  ''';

  static const _byId =
      '''
    query ThemesById(\$site: ResourceSite!, \$id: Int!) {
      filterAnimeByExternalSite(site: \$site, id: [\$id]) { $_fields }
    }
  ''';

  static const _byTitle =
      '''
    query ThemesByTitle(\$title: String!) {
      search(search: \$title, first: 5) {
        anime { data { $_fields } }
      }
    }
  ''';

  final Dio _dio;
  // The shared client lives for the app session. Keep completed lookups and
  // coalesce requests when the same title is opened while its lookup is running.
  final Map<String, AnimeThemesAnime?> _sessionCache = {};
  final Map<String, Future<AnimeThemesAnime?>> _pending = {};

  Future<AnimeThemesAnime?> findForMediaItem(MediaItem item) {
    if (item.type != MediaType.anime) return SynchronousFuture(null);
    final ids = <String, int>{};
    for (final key in const ['anilist', 'mal', 'kitsu']) {
      final id = int.tryParse(item.externalIds[key] ?? '');
      if (id != null && id > 0 && id <= 0x7fffffff) {
        ids[key.toUpperCase()] = id;
      }
    }
    final titles = _titleQueries(item);
    if (ids.isEmpty && titles.isEmpty) return SynchronousFuture(null);
    // Catalog details may add external IDs after a title-only preview.
    final key =
        '${item.id}|${item.year}|${ids.entries.join(',')}|${titles.join('|')}';
    if (_sessionCache.containsKey(key)) {
      return SynchronousFuture(_sessionCache[key]);
    }
    return _pending.putIfAbsent(
      key,
      () => _fetchForMediaItem(item, ids, titles)
          .then((anime) => _sessionCache[key] = anime)
          .whenComplete(() {
            _pending.remove(key);
          }),
    );
  }

  Future<Map<String, dynamic>> _query(
    String query,
    Map<String, Object> variables,
  ) async {
    final response = await _dio.post<Object?>(
      'https://rs.animethemes.moe/graphql',
      data: {'query': query, 'variables': variables},
    );
    // GraphQL may report an error alongside HTTP 200 or partial data. Don't
    // cache those failures as a missing anime for the rest of the session.
    final body = response.data;
    if (body is! Map ||
        _list(body['errors']).isNotEmpty ||
        body['data'] is! Map<String, dynamic>) {
      throw const FormatException('Invalid AnimeThemes response');
    }
    return body['data'] as Map<String, dynamic>;
  }

  Future<AnimeThemesAnime?> _fetchForMediaItem(
    MediaItem item,
    Map<String, int> ids,
    List<String> titles,
  ) async {
    final names = titles.map(_norm).toSet();
    for (final id in ids.entries) {
      final data = await _query(_byId, {'site': id.key, 'id': id.value});
      final results = data['filterAnimeByExternalSite'];
      if (results is! List) {
        throw const FormatException('Invalid AnimeThemes mapping');
      }
      if (results.isNotEmpty) {
        // An exact match with no themes must not fall through to a sequel.
        return _bestAnime(results, item, ids, names, mapped: true);
      }
    }

    for (final title in titles.take(3)) {
      final data = await _query(_byTitle, {'title': title});
      if (data case {'search': {'anime': {'data': List results}}}) {
        final anime = _bestAnime(results, item, ids, names, mapped: false);
        if (anime != null) return anime;
      } else {
        throw const FormatException('Invalid AnimeThemes search result');
      }
    }
    return null;
  }

  AnimeThemesAnime? _bestAnime(
    List<dynamic> results,
    MediaItem item,
    Map<String, int> ids,
    Set<String> names, {
    required bool mapped,
  }) {
    Map<String, dynamic>? best;
    int bestScore = -1;
    for (final row in results.whereType<Map<String, dynamic>>()) {
      final title = row['title'];
      final matchesTitle = [
        if (title is Map) ...title.values,
        for (final synonym in _list(row['synonyms']).whereType<Map>())
          synonym['text'],
      ].any((name) => names.contains(_norm(_string(name))));

      // Search can return similarly named films and other seasons.
      var matchesId = false;
      var conflictingId = false;
      for (final resource in _list(row['resourcesV2']).whereType<Map>()) {
        final id = ids[resource['site']];
        final candidate = _intOrNull(resource['externalId']);
        if (id == null || candidate == null) continue;
        if (id == candidate) {
          matchesId = true;
        } else {
          conflictingId = true;
        }
      }
      if (!mapped && !matchesId && (!matchesTitle || conflictingId)) continue;
      final score =
          (matchesId ? 4 : 0) +
          (matchesTitle ? 2 : 0) +
          (item.year > 0 && item.year == row['year'] ? 1 : 0);
      if (score > bestScore) {
        bestScore = score;
        best = row;
      }
    }
    if (best == null) return null;
    return AnimeThemesAnime.fromJson(best, fallbackImageUrl: item.posterUrl);
  }

  List<String> _titleQueries(MediaItem item) {
    final List<String> titles = <String>[
      item.externalIds['anilist_title_romaji'] ?? '',
      item.externalIds['anilist_title_english'] ?? '',
      item.externalIds['anilist_title_native'] ?? '',
      item.originalTitle,
      item.title,
      ...item.aliases,
    ];
    final Set<String> seen = <String>{};
    return <String>[
      for (final String title in titles)
        if (_norm(title).isNotEmpty && seen.add(_norm(title))) title.trim(),
    ];
  }
}

class AnimeThemesAnime {
  const AnimeThemesAnime({
    required this.name,
    required this.slug,
    required this.imageUrl,
    required this.themes,
    this.year,
  });

  final String name;
  final String slug;
  final String imageUrl;
  final List<AnimeThemeInfo> themes;
  final int? year;

  String get pageUrl =>
      slug.isEmpty ? 'https://animethemes.moe' : _animeThemesAnimeUrl(slug);

  factory AnimeThemesAnime.fromJson(
    Map<String, dynamic> json, {
    String fallbackImageUrl = '',
  }) {
    final String imageUrl =
        _imageForFacet(json['imagesV2'], 'LARGE_COVER') ??
        _imageForFacet(json['imagesV2'], 'SMALL_COVER') ??
        fallbackImageUrl;

    final String slug = _string(json['slug']);
    final String pageUrl = slug.isEmpty
        ? 'https://animethemes.moe'
        : _animeThemesAnimeUrl(slug);

    final List<AnimeThemeInfo> themes = <AnimeThemeInfo>[
      for (final Object? raw in _list(json['themes']))
        if (raw is Map)
          AnimeThemeInfo.fromJson(
            raw.cast<String, dynamic>(),
            animeSlug: slug,
            fallbackOpenUrl: pageUrl,
            imageUrl: imageUrl,
          ),
    ]..sort(_compareThemes);

    return AnimeThemesAnime(
      name: _title(json['title']),
      slug: slug,
      imageUrl: imageUrl,
      themes: themes,
      year: _intOrNull(json['year']),
    );
  }
}

class AnimeThemeInfo {
  const AnimeThemeInfo({
    required this.label,
    required this.songTitle,
    required this.imageUrl,
    required this.openUrl,
    required this.videoUrl,
    required this.episodes,
    required this.versionCount,
    required this.nsfw,
    required this.spoiler,
    required this.type,
    required this.sequence,
  });

  final String label;
  final String songTitle;
  final String imageUrl;
  final String openUrl;
  final String videoUrl;
  final String episodes;
  final int versionCount;
  final bool nsfw;
  final bool spoiler;
  final String type;
  final int? sequence;

  factory AnimeThemeInfo.fromJson(
    Map<String, dynamic> json, {
    required String animeSlug,
    required String fallbackOpenUrl,
    required String imageUrl,
  }) {
    final String type = _string(json['type']).toUpperCase();
    final int? sequence = _intOrNull(json['sequence']);
    final String slug = _string(json['slug']);
    final String label = slug.isNotEmpty
        ? slug
        : sequence == null || sequence <= 0
        ? type
        : '$type$sequence';

    final List<Object?> entries = _list(json['entries']);
    final List<String> episodes = <String>[];
    bool nsfw = false;
    bool spoiler = false;
    String videoUrl = '';
    String themePageUrl = '';
    for (final Object? rawEntry in entries) {
      if (rawEntry is! Map) continue;
      final Map<String, dynamic> entry = rawEntry.cast<String, dynamic>();
      final String entryEpisodes = _string(entry['episodes']);
      if (entryEpisodes.isNotEmpty) episodes.add(entryEpisodes);
      nsfw = nsfw || entry['nsfw'] == true;
      spoiler = spoiler || entry['spoiler'] == true;
      final videos = entry['videos'];
      if (videoUrl.isNotEmpty || videos is! Map) continue;
      for (final Object? rawVideo in _list(videos['nodes'])) {
        if (rawVideo is! Map) continue;
        final Map<String, dynamic> video = rawVideo.cast<String, dynamic>();
        final link = _string(video['link']);
        final uri = Uri.tryParse(link);
        // Only hand the player direct video links from the AnimeThemes CDN.
        if (uri == null ||
            uri.scheme != 'https' ||
            uri.host != 'v.animethemes.moe' ||
            uri.port != 443 ||
            uri.userInfo.isNotEmpty ||
            !uri.path.toLowerCase().endsWith('.webm')) {
          continue;
        }
        videoUrl = link;
        final String videoPageSlug = _videoPageSlug(
          themeSlug: label,
          entryVersion: _intOrNull(entry['version']),
          video: video,
        );
        if (animeSlug.isNotEmpty && videoPageSlug.isNotEmpty) {
          themePageUrl = _animeThemesThemeUrl(animeSlug, videoPageSlug);
        }
        break;
      }
    }

    final Object? song = json['song'];
    final String songTitle = song is Map ? _title(song['title']) : '';

    return AnimeThemeInfo(
      label: label,
      songTitle: songTitle.isNotEmpty ? songTitle : label,
      imageUrl: imageUrl,
      openUrl: themePageUrl.isNotEmpty ? themePageUrl : fallbackOpenUrl,
      videoUrl: videoUrl,
      episodes: episodes.join(', '),
      versionCount: entries.length,
      nsfw: nsfw,
      spoiler: spoiler,
      type: type,
      sequence: sequence,
    );
  }
}

int _compareThemes(AnimeThemeInfo a, AnimeThemeInfo b) {
  final int typeCompare = _themeTypeRank(
    a.type,
  ).compareTo(_themeTypeRank(b.type));
  if (typeCompare != 0) return typeCompare;
  final int sequenceCompare = (a.sequence ?? 9999).compareTo(
    b.sequence ?? 9999,
  );
  if (sequenceCompare != 0) return sequenceCompare;
  return a.label.compareTo(b.label);
}

int _themeTypeRank(String type) => switch (type.toUpperCase()) {
  'OP' => 0,
  'ED' => 1,
  _ => 2,
};

String _videoPageSlug({
  required String themeSlug,
  required int? entryVersion,
  required Map<String, dynamic> video,
}) {
  final String tags = _string(video['tags']);
  if (themeSlug.isEmpty) return '';
  final String versionSuffix = entryVersion != null && entryVersion > 1
      ? 'v$entryVersion'
      : '';
  return '$themeSlug$versionSuffix${tags.isEmpty ? '' : '-$tags'}';
}

String _animeThemesAnimeUrl(String animeSlug) {
  return Uri.https('animethemes.moe', '/anime/$animeSlug').toString();
}

String _animeThemesThemeUrl(String animeSlug, String videoPageSlug) {
  return Uri.https(
    'animethemes.moe',
    '/anime/$animeSlug/$videoPageSlug',
  ).toString();
}

String? _imageForFacet(Object? rawImages, String facet) {
  for (final Object? rawImage in _list(rawImages)) {
    if (rawImage is! Map) continue;
    final Map<String, dynamic> image = rawImage.cast<String, dynamic>();
    if (_string(image['facet']).toLowerCase() == facet.toLowerCase()) {
      final String link = _string(image['link']);
      if (link.isNotEmpty) return link;
    }
  }
  return null;
}

List<Object?> _list(Object? value) {
  if (value is List) return value.cast<Object?>();
  return const <Object?>[];
}

String _string(Object? value) => value?.toString().trim() ?? '';

int? _intOrNull(Object? value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  return int.tryParse(_string(value));
}

String _title(Object? value) {
  if (value is! Map) return '';
  for (final key in const ['romaji', 'english', 'native']) {
    final name = _string(value[key]);
    if (name.isNotEmpty) return name;
  }
  return '';
}

String _norm(String value) {
  return value
      .toLowerCase()
      .replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), ' ')
      .trim();
}
