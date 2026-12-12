import 'package:dio/dio.dart';

import '../../../core/network/catalog_request_context.dart';

import '../domain/shikimori_franchise.dart';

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
}

class ShikimoriClient {
  ShikimoriClient({Dio? dio})
    : _dio =
          dio ??
          Dio(
            BaseOptions(
              connectTimeout: const Duration(seconds: 10),
              receiveTimeout: const Duration(seconds: 14),
            ),
          );

  final Dio _dio;
  final Map<String, _CacheEntry> _cache = <String, _CacheEntry>{};

  static const String _restUrl = 'https://shikimori.io/api/animes';
  static const String _mangasUrl = 'https://shikimori.io/api/mangas';
  static const String _graphqlUrl = 'https://shikimori.io/api/graphql';
  static const Duration _cacheTtl = Duration(hours: 12);
  static const int _maxCacheSize = 300;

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
              r'query FranchiseIds($ids: String!) { animes(ids: $ids, limit: 50) { id malId name russian episodes score rating genres { name } poster { originalUrl mainUrl } } }',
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

  String _titleCacheKey(int id, {required bool isManga}) =>
      isManga ? 'mal:manga:$id' : 'mal:$id';

  String? cachedRussianTitle(int malId, {bool isManga = false}) {
    final cached = _cache[_titleCacheKey(malId, isManga: isManga)];
    return cached != null && cached.expiry.isAfter(DateTime.now())
        ? cached.value
        : null;
  }

  // Direct GraphQL lookup by MAL ID avoids redirects.
  Future<String?> findRussianTitleByMalId(int malId) async {
    final String key = 'mal:$malId';
    final _CacheEntry? cached = _cache[key];
    if (cached != null && cached.expiry.isAfter(DateTime.now())) {
      return cached.value;
    }

    try {
      final Response<dynamic> response = await catalogPost<dynamic>(
        _dio,
        _graphqlUrl,
        data: <String, dynamic>{
          'query': '{ animes(ids: "$malId") { russian } }',
        },
        options: Options(
          headers: const <String, String>{
            'Content-Type': 'application/json',
            'Accept': 'application/json',
            'User-Agent': 'MiruShin/1.0',
          },
        ),
      );

      final Object? body = response.data;
      if (body is! Map) return null;
      final Object? animes = (body['data'] as Map?)?['animes'];
      if (animes is! List<dynamic> || animes.isEmpty) return null;
      final Object? first = animes.first;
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

  // Search anime/manga by Russian (or any) query; returns up to [limit] hits.
  Future<List<ShikimoriSearchHit>> searchByQuery(
    String query, {
    int limit = 20,
    int page = 1,
    bool isManga = false,
  }) async {
    final String trimmed = query.trim();
    if (trimmed.isEmpty) return const <ShikimoriSearchHit>[];
    try {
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
            malId: malId ?? shikimoriId ?? 0,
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

  // Batch-fetch Russian titles for a list of MAL IDs via REST.
  Future<Map<int, String>> batchRussianTitles(List<int> ids) =>
      _batchRussianTitles(ids, isManga: false);

  Future<Map<int, String>> batchRussianMangaTitles(List<int> ids) =>
      _batchRussianTitles(ids, isManga: true);

  Future<Map<int, String>> _batchRussianTitles(
    List<int> ids, {
    required bool isManga,
  }) async {
    if (ids.isEmpty) return const <int, String>{};

    final List<int> uniqueIds = ids
        .where((int id) => id > 0)
        .toSet()
        .toList(growable: false);
    if (uniqueIds.isEmpty) return const <int, String>{};

    final DateTime now = DateTime.now();
    final Map<int, String> result = <int, String>{};
    final List<int> pendingIds = <int>[];
    for (final int id in uniqueIds) {
      final String cacheKey = _titleCacheKey(id, isManga: isManga);
      final _CacheEntry? cached = _cache[cacheKey];
      if (cached != null && cached.expiry.isAfter(now)) {
        final String? value = cached.value;
        if (value != null && value.isNotEmpty) {
          result[id] = value;
        }
        continue;
      }
      if (cached != null) _cache.remove(cacheKey);
      pendingIds.add(id);
    }

    for (int i = 0; i < pendingIds.length; i += 50) {
      final int end = i + 50 < pendingIds.length ? i + 50 : pendingIds.length;
      result.addAll(
        await _fetchRussianTitleBatch(
          pendingIds.sublist(i, end),
          isManga: isManga,
        ),
      );
    }

    return result;
  }

  Future<Map<int, String>> _fetchRussianTitleBatch(
    List<int> ids, {
    required bool isManga,
  }) async {
    if (ids.isEmpty) return const <int, String>{};
    final String joined = ids.join(',');
    try {
      final Response<dynamic> response = await catalogGet<dynamic>(
        _dio,
        isManga ? _mangasUrl : _restUrl,
        queryParameters: <String, String>{
          'ids': joined,
          'limit': ids.length.clamp(1, 50).toString(),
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
      if (data is! List<dynamic>) return const <int, String>{};
      final Map<int, String> result = <int, String>{};
      for (final Object? item in data) {
        if (item is! Map) continue;
        // id_mal is the MAL ID; Shikimori's own `id` may differ.
        final int? malId = _malIdFromJson(item) ?? _parseInt(item['id']);
        if (malId == null || malId <= 0) continue;
        final String? russian = item['russian']?.toString().trim();
        if (russian != null && russian.isNotEmpty) {
          result[malId] = russian;
          _putCache(_titleCacheKey(malId, isManga: isManga), russian);
        }
      }
      for (final int id in ids) {
        if (!result.containsKey(id)) {
          _putCache(_titleCacheKey(id, isManga: isManga), null);
        }
      }
      return result;
    } catch (_) {
      return const <int, String>{};
    }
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
        // Shikimori's REST detail endpoint omits `id_mal`, so only reject when
        // it is actually present AND disagrees. Rejecting on a missing id_mal
        // (the common case) discarded every valid response, which is why the
        // Russian description never came through while titles did.
        if (actualMalId != null && actualMalId != expectedMalId) return null;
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
    Iterable<String> queries = const <String>[],
    bool isManga = false,
  }) async {
    if (malId != null && malId > 0) {
      final ShikimoriRussianDetails? direct = await getRussianDetails(
        malId,
        expectedMalId: malId,
        isManga: isManga,
      );
      if (_hasDetails(direct)) return direct;
    }

    final Set<String> seenQueries = <String>{};
    for (final String rawQuery in queries) {
      final String query = rawQuery.trim();
      if (query.isEmpty || !seenQueries.add(query.toLowerCase())) continue;
      final List<ShikimoriSearchHit> hits = await searchByQuery(
        query,
        limit: 5,
        isManga: isManga,
      );
      if (hits.isEmpty) continue;
      final bool hasMalId = malId != null && malId > 0;
      ShikimoriSearchHit? match;
      for (final hit in hits) {
        if (hasMalId
            ? hit.malId == malId
            : _titleKey(hit.name) == _titleKey(query) ||
                  _titleKey(hit.russian) == _titleKey(query)) {
          match = hit;
          break;
        }
      }
      if (match == null) continue;
      final int detailId = match.id > 0 ? match.id : match.malId;
      final ShikimoriRussianDetails? details = await getRussianDetails(
        detailId,
        expectedMalId: hasMalId ? malId : null,
        isManga: isManga,
      );
      if (_hasDetails(details)) return details;
      if (match.russian.isNotEmpty) {
        return (title: match.russian, description: '', youtubeTrailerUrl: '');
      }
    }
    return null;
  }

  static String _titleKey(String title) => title.toLowerCase().replaceAll(
    RegExp(r'[^a-z0-9а-яё\p{L}]', unicode: true),
    '',
  );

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
    return _parseInt(data['id_mal'] ?? data['myanimelist_id']);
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
