import 'package:dio/dio.dart';

import '../../../core/content/catalog_text.dart';
import '../../../core/network/anilist_request_scheduler.dart';
import '../../../core/network/catalog_request_context.dart';
import '../../../shared/models/media_item.dart';

import '../domain/shikimori_franchise.dart';
import 'russian_catalog_cache.dart';

typedef ShikimoriRussianDetails = ({
  String title,
  String description,
  String youtubeTrailerUrl,
});

class ShikimoriSearchHit {
  const ShikimoriSearchHit({
    this.id = 0,
    required this.malId,
    required this.russian,
    required this.name,
  });
  final int id;
  final int malId;
  final String russian;
  final String name;

  /// The caller has already verified the MAL ID and the media kind.
  MediaItem applyTo(MediaItem item, {required bool displayRussian}) {
    final localized = item.copyWith(
      aliases: {
        ...item.aliases,
        if (name.isNotEmpty && name != item.title) name,
        if (russian.isNotEmpty && russian != item.title) russian,
      }.toList(),
    );
    return displayRussian ? localized.withTranslatedTitle(russian) : localized;
  }
}

class ShikimoriClient {
  ShikimoriClient({Dio? dio, RussianCatalogCache? russianCache})
    : _russian =
          russianCache ??
          (dio == null ? RussianCatalogCache.shared : RussianCatalogCache()),
      _dio =
          dio ??
          Dio(
            BaseOptions(
              connectTimeout: const Duration(seconds: 10),
              receiveTimeout: const Duration(seconds: 14),
            ),
          ) {
    if (dio == null) AniListRequestScheduler.shikimori.install(_dio);
  }

  final Dio _dio;
  final RussianCatalogCache _russian;
  final Map<String, _CacheEntry> _cache = <String, _CacheEntry>{};

  static const String _restUrl = 'https://shikimori.io/api/animes';
  static const String _mangasUrl = 'https://shikimori.io/api/mangas';
  static const String _graphqlUrl = 'https://shikimori.io/api/graphql';
  static const Duration _cacheTtl = Duration(hours: 12);
  static const int _maxCacheSize = 300;

  /// Fetch one rated, uncensored anime with an explicit MAL identity link.
  /// The primary cover comes from the same catalog entry as the rating.
  Future<MediaItem?> fetchRatedAnimeCover(int malId) async {
    if (malId <= 0) return null;
    final response = await catalogPost<dynamic>(
      _dio,
      _graphqlUrl,
      data: {
        'query': r'''query RatedAnimeCover($id: String!) {
          animes(ids: $id, limit: 1, censored: true) {
            id malId rating isCensored genres { name } poster { mainUrl }
          }
        }''',
        'variables': {'id': '$malId'},
      },
      options: Options(
        headers: const {
          'Accept': 'application/json',
          'User-Agent': 'MiruShin/1.0',
        },
      ),
    );
    final body = response.data;
    if (body is! Map ||
        body['errors'] is List && (body['errors'] as List).isNotEmpty) {
      return null;
    }
    final data = body['data'];
    final animes = data is Map ? data['animes'] : null;
    final record = animes is List && animes.length == 1 ? animes.single : null;
    if (record is! Map ||
        _parseInt(record['malId']) != malId ||
        record['isCensored'] != false) {
      return null;
    }
    final id = _parseInt(record['id']);
    final rating = _parseString(record['rating']);
    final poster = record['poster'];
    final url = poster is Map ? _parseString(poster['mainUrl']) : '';
    final genres = record['genres'];
    if (id == null ||
        id <= 0 ||
        rating.isEmpty ||
        url.isEmpty ||
        genres is! List) {
      return null;
    }
    return MediaItem(
      id: 'shikimori:$id',
      title: '',
      originalTitle: '',
      overview: '',
      type: MediaType.anime,
      year: 0,
      posterUrl: url,
      backdropUrl: '',
      rating: 0,
      genres: [
        for (final genre in genres)
          if (genre is Map) _parseString(genre['name']),
      ],
      sourceProvider: 'Shikimori',
      externalIds: {
        'shikimori': '$id',
        'mal': '$malId',
        'shikimori_rating': rating,
        'shikimori_is_censored': 'false',
      },
      statusLabel: '',
    );
  }

  /// The REST route accepts the usual MAL-compatible ID, but graph node IDs
  /// belong to Shikimori. Resolve `malId` explicitly before querying AniList.
  Future<ShikimoriFranchise> fetchAnimeFranchise(int malId) async {
    if (malId <= 0) return const ShikimoriFranchise();
    final options = Options(
      headers: const <String, String>{
        'Accept': 'application/json',
        'User-Agent': 'MiruShin/1.0',
      },
    );
    final Response<dynamic> response;
    try {
      response = await catalogGet<dynamic>(
        _dio,
        '$_restUrl/$malId/franchise',
        options: options,
      );
    } on DioException catch (error) {
      if (error.response?.statusCode == 404) return const ShikimoriFranchise();
      rethrow;
    }
    final body = response.data;
    if (body is! Map || body['nodes'] is! List || body['links'] is! List) {
      throw const FormatException('Invalid Shikimori franchise response');
    }
    final ids = <int>{};
    for (final node in body['nodes'] as List) {
      final id = node is Map ? _parseInt(node['id']) : null;
      if (id != null && id > 0) ids.add(id);
    }
    if (ids.isEmpty) return const ShikimoriFranchise();
    final currentId = _parseInt(body['current_id']);
    if (!ids.contains(currentId)) return const ShikimoriFranchise();
    final sortedIds = ids.toList()..sort();
    final malById = <int, int>{};
    final memberById = <int, Map<dynamic, dynamic>>{};
    for (var offset = 0; offset < sortedIds.length; offset += 50) {
      final batch = sortedIds.sublist(
        offset,
        (offset + 50).clamp(0, sortedIds.length),
      );
      final result = await catalogPost<dynamic>(
        _dio,
        _graphqlUrl,
        data: <String, dynamic>{
          'query':
              r'query FranchiseIds($ids: String!) { animes(ids: $ids, limit: 50) { id malId name russian episodes score rating status genres { name } poster { originalUrl mainUrl } } }',
          'variables': <String, dynamic>{'ids': batch.join(',')},
        },
        options: options,
      );
      final payload = result.data;
      if (payload is! Map ||
          (payload['errors'] is List &&
              (payload['errors'] as List).isNotEmpty)) {
        throw const FormatException('Shikimori franchise ID lookup failed');
      }
      final data = payload['data'];
      final animes = data is Map ? data['animes'] : null;
      if (animes is! List) {
        throw const FormatException('Missing Shikimori anime IDs');
      }
      for (final anime in animes) {
        if (anime is! Map) continue;
        final id = _parseInt(anime['id']);
        final mappedMalId = _parseInt(anime['malId']);
        if (id != null &&
            batch.contains(id) &&
            mappedMalId != null &&
            mappedMalId > 0) {
          malById[id] = mappedMalId;
          memberById[id] = anime;
        }
      }
    }
    // Never accept a franchise belonging to an unrelated, colliding ID.
    if (malById[currentId] != malId) return const ShikimoriFranchise();
    final members = <ShikimoriFranchiseMember>[];
    for (final anime in malById.entries) {
      final Map<dynamic, dynamic>? raw = memberById[anime.key];
      final Object? poster = raw?['poster'];
      final String posterUrl = poster is Map
          ? _parseString(poster['originalUrl']).isNotEmpty
                ? _parseString(poster['originalUrl'])
                : _parseString(poster['mainUrl'])
          : '';
      members.add(
        ShikimoriFranchiseMember(
          shikimoriId: anime.key,
          malId: anime.value,
          name: _parseString(raw?['name']),
          russian: _parseString(raw?['russian']),
          posterUrl: posterUrl,
          episodes: _parseInt(raw?['episodes']),
          score: _parseDouble(raw?['score']),
          rating: _parseString(raw?['rating']),
          status: _parseString(raw?['status']),
          genres: (raw?['genres'] is List ? raw!['genres'] as List : const [])
              .whereType<Map>()
              .map((genre) => _parseString(genre['name']))
              .where((name) => name.isNotEmpty)
              .toList(),
        ),
      );
    }
    final links = <ShikimoriFranchiseLink>[];
    for (final link in body['links'] as List) {
      if (link is! Map) continue;
      final source = malById[_parseInt(link['source_id'])];
      final target = malById[_parseInt(link['target_id'])];
      final relation = link['relation'];
      if (source == null ||
          target == null ||
          source == target ||
          relation is! String) {
        continue;
      }
      final normalized = relation.toUpperCase();
      links.add(
        ShikimoriFranchiseLink(
          source,
          target,
          normalized == 'PARENT_STORY' ? 'PARENT' : normalized,
        ),
      );
    }
    return ShikimoriFranchise(
      malIds: malById.values.toSet().toList()..sort(),
      links: links,
      members: members,
      unmappedCount: ids.length - malById.length,
    );
  }

  String? cachedRussianTitle(int malId, {bool isManga = false}) =>
      _russian.peek(malId, isManga);

  Future<String?> findRussianTitleByMalId(int malId) async =>
      (await batchRussianTitles([malId]))[malId];

  Future<String?> findRussianTitle(String query) async {
    final String key = query.trim().toLowerCase();
    if (key.isEmpty) return null;
    if (_cache.containsKey(key)) {
      final _CacheEntry entry = _cache[key]!;
      if (entry.expiry.isAfter(DateTime.now())) {
        return entry.value;
      }
      _cache.remove(key);
    }

    try {
      final Response<dynamic> response = await catalogGet<dynamic>(
        _dio,
        _restUrl,
        queryParameters: <String, String>{
          'search': query.trim(),
          'limit': '3',
          'censored': 'false',
        },
        options: Options(
          headers: const <String, String>{
            'Accept': 'application/json',
            'User-Agent': 'MiruShin/1.0',
          },
        ),
      );

      final Object? data = response.data;
      if (data is! List<dynamic> || data.isEmpty) {
        return null;
      }

      final Object? first = data.first;
      if (first is! Map) return null;

      final Object? russian = first['russian'];
      final String? result = russian is String && russian.trim().isNotEmpty
          ? russian.trim()
          : null;
      _putCache(key, result);
      return result;
    } catch (_) {
      return null;
    }
  }

  // A short positive page cache lets a MAL failover reuse the just-resolved
  // links after an AniList outage. Keep no raw queries on disk.
  final _pages =
      <
        (String, bool, int, int),
        ({DateTime expires, List<ShikimoriSearchHit> hits})
      >{};

  // The REST index normally omits malId. Request explicit links in the same
  // ranked search instead of assuming that a node ID is a MAL ID.
  Future<List<ShikimoriSearchHit>> _linkedSearch(
    String query,
    int page,
    int limit,
    bool manga,
  ) async {
    final key = (query, manga, page, limit);
    final cached = _pages[key];
    if (cached != null && cached.expires.isAfter(DateTime.now())) {
      return cached.hits;
    }
    final field = manga ? 'mangas' : 'animes';
    final response = await catalogPost<dynamic>(
      _dio,
      _graphqlUrl,
      data: {
        'query':
            'query LocalizedSearch(\$search: String!, \$page: Int!, \$limit: Int!) { '
            '$field(search: \$search, limit: \$limit, page: \$page) { id malId name russian } }',
        'variables': {'search': query, 'page': page, 'limit': limit},
      },
      options: Options(
        headers: const {
          'Accept': 'application/json',
          'User-Agent': 'MiruShin/3.2',
        },
      ),
    );
    final body = response.data;
    if (body is! Map || body['errors'] != null || body['data'] is! Map) {
      return const [];
    }
    final rows = body['data'][field];
    if (rows is! List || rows.length > limit) return const [];
    final byMal = <int, ShikimoriSearchHit>{};
    final byNode = <int, int>{};
    final ambiguous = <int>{};
    for (final row in rows.whereType<Map>()) {
      final mal = _parseInt(row['malId']);
      final node = _parseInt(row['id']);
      if (mal == null ||
          mal <= 0 ||
          mal > 2147483647 ||
          node == null ||
          node <= 0) {
        continue;
      }
      final previous = byNode.putIfAbsent(node, () => mal);
      if (previous != mal || byMal[mal] != null && byMal[mal]!.id != node) {
        ambiguous.addAll([previous, mal]);
        continue;
      }
      byMal.putIfAbsent(
        mal,
        () => ShikimoriSearchHit(
          id: node,
          malId: mal,
          name: sanitizeCatalogText(_parseString(row['name'])),
          russian: sanitizeCatalogText(_parseString(row['russian'])),
        ),
      );
    }
    byMal.removeWhere((id, _) => ambiguous.contains(id));
    final hits = List<ShikimoriSearchHit>.unmodifiable(byMal.values);
    if (hits.isNotEmpty) {
      await _russian.rememberTitles({
        for (final hit in hits)
          if (hit.russian.isNotEmpty) hit.malId: hit.russian,
      }, manga);
      if (_pages.length >= 16) _pages.remove(_pages.keys.first);
      _pages[key] = (
        hits: hits,
        expires: DateTime.now().add(const Duration(minutes: 2)),
      );
    }
    return hits;
  }

  // Search anime/manga by Russian (or any) query; returns up to [limit] hits.
  Future<List<ShikimoriSearchHit>> searchByQuery(
    String query, {
    int limit = 20,
    int page = 1,
    bool isManga = false,
  }) async {
    final String trimmed = query.trim();
    if (trimmed.isEmpty || trimmed.length > 500) {
      return const <ShikimoriSearchHit>[];
    }
    try {
      if (RegExp(r'[а-яёА-ЯЁ]').hasMatch(trimmed)) {
        return await _linkedSearch(trimmed, page, limit.clamp(1, 50), isManga);
      }
      final Response<dynamic> response = await catalogGet<dynamic>(
        _dio,
        isManga ? _mangasUrl : _restUrl,
        queryParameters: <String, String>{
          'search': trimmed,
          'limit': limit.clamp(1, 50).toString(),
          'page': page.toString(),
          'censored': 'false',
        },
        options: Options(
          headers: const <String, String>{
            'Accept': 'application/json',
            'User-Agent': 'MiruShin/1.0',
          },
        ),
      );
      final Object? data = response.data;
      if (data is! List<dynamic>) return const <ShikimoriSearchHit>[];
      final List<ShikimoriSearchHit> hits = <ShikimoriSearchHit>[];
      for (final Object? item in data) {
        if (item is! Map) continue;
        final int? shikimoriId = _parseInt(item['id']);
        final int? malId = _malIdFromJson(item);
        if ((shikimoriId == null || shikimoriId <= 0) &&
            (malId == null || malId <= 0)) {
          continue;
        }
        final String russian = item['russian']?.toString().trim() ?? '';
        final String name = item['name']?.toString().trim() ?? '';
        hits.add(
          ShikimoriSearchHit(
            id: shikimoriId ?? malId ?? 0,
            malId: malId ?? 0,
            russian: russian,
            name: name,
          ),
        );
      }
      return hits;
    } catch (_) {
      return const <ShikimoriSearchHit>[];
    }
  }

  // Batch-fetch Russian titles for a list of MAL IDs using explicit GraphQL identity links.
  Future<Map<int, String>> batchRussianTitles(List<int> ids) =>
      _batchRussianTitles(ids, isManga: false);

  Future<Map<int, String>> batchRussianMangaTitles(List<int> ids) =>
      _batchRussianTitles(ids, isManga: true);

  Future<Map<int, String>> _batchRussianTitles(
    List<int> ids, {
    required bool isManga,
  }) => _russian.titles(ids, isManga, _fetchRussianTitleBatch);

  // A Shikimori node id is not proof of a MyAnimeList identity.
  Future<Map<int, int>> malIdsForShikimoriIds(
    List<int> ids, {
    required bool manga,
  }) async {
    final rows = await _linkedRows(ids, manga, byNode: true);
    return {
      for (final entry in rows.entries)
        entry.key: _parseInt(entry.value['malId'])!,
    };
  }

  Future<Map<int, Map>> _linkedRows(
    List<int> ids,
    bool manga, {
    bool byNode = false,
  }) async {
    final field = manga ? 'mangas' : 'animes';
    final response = await catalogPost<dynamic>(
      _dio,
      _graphqlUrl,
      data: {
        'query':
            'query Localized(\$ids: String!) { $field(ids: \$ids, limit: 50) { id malId russian } }',
        'variables': {'ids': ids.join(',')},
      },
      options: Options(
        headers: const {
          'Accept': 'application/json',
          'User-Agent': 'MiruShin/3.2',
        },
      ),
    );
    final data = response.data;
    if (data is! Map ||
        data['errors'] != null ||
        data['data'] is! Map ||
        data['data'][field] is! List) {
      throw const FormatException('Invalid catalog mapping response');
    }
    final linked = <int, Map>{};
    for (final row in data['data'][field] as List) {
      if (row is! Map) continue;
      final mal = _parseInt(row['malId']);
      final node = _parseInt(row['id']);
      if (mal == null || mal <= 0 || node == null || node <= 0) continue;
      final key = byNode ? node : mal;
      if (ids.contains(key)) {
        if (linked.containsKey(key)) {
          throw const FormatException('Ambiguous provider identity');
        }
        linked[key] = row;
      }
    }
    return linked;
  }

  Future<Map<int, String>> _fetchRussianTitleBatch(
    List<int> ids,
    bool manga,
  ) async {
    final rows = await _linkedRows(ids, manga);
    return {
      for (final entry in rows.entries)
        entry.key: _parseString(entry.value['russian']),
    };
  }

  // Fetch full details from Shikimori REST for Russian text and trailer data.
  Future<ShikimoriRussianDetails?> getRussianDetails(
    int id, {
    int? expectedMalId,
    bool isManga = false,
  }) async {
    try {
      final Response<dynamic> response = await catalogGet<dynamic>(
        _dio,
        '${isManga ? _mangasUrl : _restUrl}/$id',
        options: Options(
          headers: const <String, String>{
            'Accept': 'application/json',
            'User-Agent': 'MiruShin/1.0',
          },
        ),
      );
      final Object? data = response.data;
      if (data is! Map) return null;
      if (expectedMalId != null && expectedMalId > 0) {
        final int? actualMalId = _malIdFromJson(data);
        if (_parseInt(data['id']) != id) return null;
        if (actualMalId != null && actualMalId != expectedMalId) return null;
        if (actualMalId == null) {
          final link = (await _linkedRows([
            expectedMalId,
          ], isManga))[expectedMalId];
          if (link == null || _parseInt(link['id']) != id) return null;
        }
      }
      final String russian = data['russian']?.toString().trim() ?? '';
      final String description = _stripMarkup(
        data['description']?.toString().trim() ?? '',
      );
      final String youtubeTrailerUrl = isManga
          ? ''
          : _russianYoutubeTrailerUrl(data['videos']);
      if (russian.isEmpty && description.isEmpty && youtubeTrailerUrl.isEmpty) {
        return null;
      }
      return (
        title: russian,
        description: description,
        youtubeTrailerUrl: youtubeTrailerUrl,
      );
    } catch (_) {
      return null;
    }
  }

  Future<ShikimoriRussianDetails?> getRussianDetailsForMedia({
    int? malId,
    Iterable<String> queries = const [],
    bool isManga = false,
  }) async {
    if (malId == null || malId <= 0) return null;
    return _russian.details(malId, isManga, () async {
      final direct = await getRussianDetails(
        malId,
        expectedMalId: malId,
        isManga: isManga,
      );
      if (_hasDetails(direct)) return direct;
      final seen = <String>{};
      for (final query
          in queries
              .map((q) => q.trim())
              .where((q) => q.isNotEmpty && seen.add(q.toLowerCase()))
              .take(2)) {
        final hits = await searchByQuery(query, limit: 5, isManga: isManga);
        final matches = hits
            .where((hit) => hit.malId == malId && hit.id > 0 && hit.id != malId)
            .toList();
        if (matches.length != 1) continue;
        final details = await getRussianDetails(
          matches.single.id,
          expectedMalId: malId,
          isManga: isManga,
        );
        if (_hasDetails(details)) return details;
      }
      return null;
    });
  }

  static bool _hasDetails(ShikimoriRussianDetails? details) {
    return details != null &&
        (details.title.trim().isNotEmpty ||
            details.description.trim().isNotEmpty ||
            details.youtubeTrailerUrl.trim().isNotEmpty);
  }

  static String _russianYoutubeTrailerUrl(Object? videos) {
    if (videos is! List<dynamic>) return '';
    final List<({String url, int localizationRank, int score, int order})>
    candidates = <({String url, int localizationRank, int score, int order})>[];
    var order = 0;
    for (final Object? entry in videos) {
      if (entry is! Map) continue;
      final int currentOrder = order++;
      final String url = _bestVideoUrl(entry);
      if (url.isEmpty) continue;
      final String hosting = entry['hosting']?.toString().trim() ?? '';
      if (!_isYoutubeHosting(hosting) || !_isYoutubeUrl(url)) continue;
      final String kind = entry['kind']?.toString().trim().toLowerCase() ?? '';
      final String videoText = _videoText(entry);
      if (!_hasRussianLocalizationMarker(videoText)) continue;
      if (!_isTrailerVideo(kind, videoText)) continue;
      candidates.add((
        url: url,
        localizationRank: _russianTrailerLocalizationRank(videoText),
        score: _trailerVideoScore(kind, videoText),
        order: currentOrder,
      ));
    }
    if (candidates.isEmpty) return '';
    candidates.sort((a, b) {
      final int localization = a.localizationRank.compareTo(b.localizationRank);
      if (localization != 0) return localization;
      final int score = b.score.compareTo(a.score);
      if (score != 0) return score;
      return a.order.compareTo(b.order);
    });
    return candidates.first.url;
  }

  static bool _isYoutubeHosting(String hosting) {
    final String normalized = hosting.toLowerCase();
    return normalized == 'youtube' ||
        normalized == 'youtu.be' ||
        normalized == 'youtube.com' ||
        normalized == 'www.youtube.com';
  }

  static bool _isYoutubeUrl(String url) {
    final Uri? uri = Uri.tryParse(url);
    if (uri == null) return false;
    final String host = uri.host.toLowerCase();
    return host == 'youtu.be' || host.endsWith('youtube.com');
  }

  static String _bestVideoUrl(Map<dynamic, dynamic> entry) {
    for (final String key in const <String>['url', 'player_url']) {
      final String url = _normalizeYoutubeUrl(
        entry[key]?.toString().trim() ?? '',
      );
      if (url.isNotEmpty && _isYoutubeUrl(url)) return url;
    }
    return '';
  }

  static String _videoText(Map<dynamic, dynamic> entry) {
    return <String>[
      entry['name']?.toString().trim() ?? '',
      entry['description']?.toString().trim() ?? '',
    ].where((String value) => value.isNotEmpty).join(' ');
  }

  static bool _isTrailerVideo(String kind, String name) {
    final String normalizedName = name.toLowerCase();
    return kind == 'pv' ||
        kind == 'trailer' ||
        kind == 'promo' ||
        normalizedName.contains('trailer') ||
        normalizedName.contains('трейлер') ||
        normalizedName.contains('тизер') ||
        normalizedName.contains('анонс') ||
        RegExp(r'\bpv\b').hasMatch(normalizedName);
  }

  static bool _hasRussianLocalizationMarker(String name) {
    return _russianTrailerLocalizationRank(name) < 2;
  }

  static int _russianTrailerLocalizationRank(String name) {
    final String normalizedName = name.toLowerCase();
    if (normalizedName.contains('озвучк')) return 0;
    if (normalizedName.contains('субтитр') ||
        normalizedName.contains('субтритр')) {
      return 1;
    }
    return 2;
  }

  static int _trailerVideoScore(String kind, String name) {
    final String normalizedName = name.toLowerCase();
    int score = 0;
    if (_hasCyrillic(name) ||
        normalizedName.contains('рус') ||
        normalizedName.contains('russian')) {
      score += 100;
    }
    if (normalizedName.contains('трейлер') ||
        normalizedName.contains('trailer')) {
      score += 40;
    }
    if (kind == 'pv' || RegExp(r'\bpv\b').hasMatch(normalizedName)) {
      score += 20;
    }
    if (normalizedName.contains('тизер') || normalizedName.contains('анонс')) {
      score += 10;
    }
    return score;
  }

  static bool _hasCyrillic(String value) {
    return RegExp(r'[а-яёА-ЯЁ]').hasMatch(value);
  }

  static int? _malIdFromJson(Map<dynamic, dynamic> data) {
    return _parseInt(data['id_mal'] ?? data['myanimelist_id'] ?? data['malId']);
  }

  static String _normalizeYoutubeUrl(String url) {
    final String trimmed = url.trim();
    if (trimmed.isEmpty) return '';
    if (trimmed.startsWith('//')) return 'https:$trimmed';
    if (trimmed.startsWith('http://') || trimmed.startsWith('https://')) {
      return trimmed;
    }
    final String lower = trimmed.toLowerCase();
    if (lower.startsWith('www.youtube.com') ||
        lower.startsWith('youtube.com') ||
        lower.startsWith('youtu.be')) {
      return 'https://$trimmed';
    }
    return trimmed;
  }

  static String _stripMarkup(String text) {
    // [tag=id text content] -> "text content"
    String result = text.replaceAllMapped(
      RegExp(r'\[\w+=\d+\s+([^\]]+)\]'),
      (Match m) => m.group(1) ?? '',
    );
    // [tag=id]content[/tag] -> "content"
    result = result.replaceAllMapped(
      RegExp(r'\[\w+=\d+\]([^\[]*)\[/\w+\]'),
      (Match m) => m.group(1) ?? '',
    );
    // strip any remaining [tag] or [/tag]
    result = result.replaceAll(RegExp(r'\[/?[^\]]*\]'), '');
    return result.trim();
  }

  static int? _parseInt(Object? value) {
    if (value is int) return value;
    if (value is String) return int.tryParse(value);
    return null;
  }

  static double _parseDouble(Object? value) {
    if (value is num) return value.toDouble();
    return double.tryParse('${value ?? ''}') ?? 0;
  }

  static String _parseString(Object? value) {
    return value is String ? value.trim() : '';
  }

  void _putCache(String key, String? value) {
    if (_cache.length >= _maxCacheSize) {
      _cache.remove(_cache.keys.first);
    }
    _cache[key] = _CacheEntry(
      value: value,
      expiry: DateTime.now().add(_cacheTtl),
    );
  }
}

class _CacheEntry {
  const _CacheEntry({required this.value, required this.expiry});
  final String? value;
  final DateTime expiry;
}
