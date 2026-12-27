import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';

import '../../../core/cache/metadata_cache_store.dart';
import '../../../core/network/catalog_request_context.dart';
import '../../../shared/models/calendar_item.dart';
import '../../../shared/models/media_item.dart';
import '../../metadata/application/media_catalog.dart';
import '../../metadata/data/tmdb_metadata_provider.dart';
import '../../tracking/data/anilist_api_client.dart';
import '../../tracking/data/mal_api_client.dart';
import 'catalog_mode.dart';

export '../../../core/network/catalog_request_context.dart'
    show CatalogRequestContext;

typedef CatalogOfflineCallback =
    void Function(
      Object error, {
      required String operation,
      required bool usingCache,
    });

typedef CatalogOnlineCallback = void Function({required String operation});

abstract interface class CatalogRepository {
  CatalogMode get mode;

  Future<BoardRails> boardRails();

  /// Shelves below the ones of [boardRails], as additional sections.
  Future<BoardRails> boardShelves();

  Future<List<MediaItem>> discover({
    required String search,
    required MediaType? type,
    required String filter,
    required int page,
    int pageSize = 20,
    String? anilistKind,
    CatalogRequestContext? context,
  });

  Future<MediaItem?> details(String id);

  Future<List<CalendarItem>> calendar({
    required DateTime from,
    required DateTime to,
  });
}

class TmdbCatalogRepository implements CatalogRepository {
  const TmdbCatalogRepository({
    required this.tmdb,
    required this.cache,
    required this.cacheScope,
    this.onOffline,
    this.onOnline,
  });

  final TmdbMetadataProvider tmdb;
  final MetadataCacheStore cache;
  final String cacheScope;
  final CatalogOfflineCallback? onOffline;
  final CatalogOnlineCallback? onOnline;

  @override
  CatalogMode get mode => CatalogMode.tmdb;

  @override
  Future<BoardRails> boardRails() {
    return _cachedBoardThenRefreshForNextLaunch(
      cache: cache,
      key: '$cacheScope.board',
      isCachedSnapshotCurrent: (Map<String, dynamic> json) =>
          json['schemaVersion'] == _boardCacheSchemaVersion,
      onOffline: onOffline,
      onOnline: onOnline,
      fetch: () async {
        final List<List<MediaItem>> results =
            await Future.wait(<Future<List<MediaItem>>>[
              loadLogicalMediaPage(
                page: 1,
                pageSize: _boardCacheItemLimit,
                fetchPage: (int page) =>
                    tmdb.getRecentlyReleasedMovies(page: page),
              ),
              loadLogicalMediaPage(
                page: 1,
                pageSize: _boardCacheItemLimit,
                fetchPage: (int page) =>
                    tmdb.getPopular(MediaType.series, page: page),
              ),
              loadLogicalMediaPage(
                page: 1,
                pageSize: _boardCacheItemLimit,
                fetchPage: (int page) =>
                    tmdb.getPopular(MediaType.anime, page: page),
              ),
            ]);
        return _limitBoardRails(
          BoardRails(
            recentMovies: results[0],
            recentSeries: results[1],
            topAnime: results[2],
          ),
        );
      },
    );
  }

  @override
  Future<BoardRails> boardShelves() async => BoardRails.empty();

  @override
  Future<List<MediaItem>> discover({
    required String search,
    required MediaType? type,
    required String filter,
    required int page,
    int pageSize = 20,
    String? anilistKind,
    CatalogRequestContext? context,
  }) {
    if (context != null) {
      return context.run(
        () => discover(
          search: search,
          type: type,
          filter: filter,
          page: page,
          pageSize: pageSize,
          anilistKind: anilistKind,
        ),
      );
    }
    final String normalizedSearch = search.trim();
    final String typeKey = type?.name ?? 'all';
    final String key =
        '$cacheScope.discovery.v2.${_searchKey(normalizedSearch)}.$filter.$typeKey.$page.$pageSize';
    return _cachedThenRefresh(
      cache: cache,
      key: key,
      operation: 'discovery',
      fallback: const <MediaItem>[],
      onOffline: onOffline,
      onOnline: onOnline,
      fetch: () async {
        if (normalizedSearch.isNotEmpty) {
          return loadLogicalMediaPage(
            page: page,
            pageSize: pageSize,
            fetchPage: (int sourcePage) async {
              final List<MediaItem> items = await tmdb.search(
                normalizedSearch,
                page: sourcePage,
              );
              return type == null
                  ? items
                  : items
                        .where((MediaItem item) => item.type == type)
                        .toList(growable: false);
            },
          );
        }
        return loadLogicalMediaPage(
          page: page,
          pageSize: pageSize,
          fetchPage: (int sourcePage) =>
              tmdb.discoverPage(filter: filter, type: type, page: sourcePage),
        );
      },
      decode: _mediaListFromJson,
      encode: _mediaListToJson,
    );
  }

  @override
  Future<MediaItem?> details(String id) {
    return _cachedThenRefresh(
      cache: cache,
      key: '$cacheScope.details.${_safe(id)}',
      operation: 'details',
      fallback: null,
      onOffline: onOffline,
      onOnline: onOnline,
      fetch: () => tmdb.getDetails(id),
      decode: _mediaFromJsonOrNull,
      encode: _mediaToJsonOrNull,
    );
  }

  @override
  Future<List<CalendarItem>> calendar({
    required DateTime from,
    required DateTime to,
  }) {
    return _networkFirst(
      cache: cache,
      key: '$cacheScope.calendar.${_dateKey(from)}.${_dateKey(to)}',
      operation: 'calendar',
      fallback: const <CalendarItem>[],
      onOffline: onOffline,
      onOnline: onOnline,
      fetch: () => tmdb.getCalendarItems(from: from, to: to),
      decode: _calendarListFromJson,
      encode: _calendarListToJson,
    );
  }
}

class AniListCatalogRepository implements CatalogRepository {
  const AniListCatalogRepository({
    required this.client,
    required this.cache,
    required this.cacheScope,
    this.tmdb,
    this.malFallback,
    this.resolveMalId,
    this.viewerId,
    this.hasAccessToken = false,
    this.onPrimaryFailure,
    this.onPrimarySuccess,
    this.onFallback,
    this.shouldTryPrimary,
    this.onOffline,
    this.onOnline,
    this.boardRefreshInterval = const Duration(minutes: 5),
  });

  final AniListApiClient client;
  final MetadataCacheStore cache;
  final String cacheScope;
  final TmdbMetadataProvider? tmdb;
  final MalApiClient? malFallback;
  final Future<int?> Function(String mediaId)? resolveMalId;
  final int? viewerId;
  final bool hasAccessToken;
  final void Function(Object error)? onPrimaryFailure;
  final void Function()? onPrimarySuccess;
  final void Function(Object error, String sourceName)? onFallback;
  final Future<bool> Function()? shouldTryPrimary;
  final CatalogOfflineCallback? onOffline;
  final CatalogOnlineCallback? onOnline;
  final Duration boardRefreshInterval;

  @override
  CatalogMode get mode => CatalogMode.anilist;

  @override
  Future<BoardRails> boardRails() {
    return _cachedBoardThenRefreshForNextLaunch(
      cache: cache,
      key: '$cacheScope.board.${viewerId ?? 'public'}',
      refreshInterval: boardRefreshInterval,
      isCachedSnapshotCurrent: (Map<String, dynamic> json) =>
          json['schemaVersion'] == _boardCacheSchemaVersion,
      onOffline: onOffline,
      onOnline: onOnline,
      fetch: () => _withMalFallback<BoardRails>(() async {
        // Include scheduler waits and optional localization in the probe budget.
        // Give MAL its own context so a timed-out AniList request can't cancel it.
        final head = await CatalogRequestContext(
          timeout: const Duration(seconds: 8),
        ).run(() => client.getBoardHead(perPage: _boardCacheItemLimit));
        return _limitBoardRails(
          BoardRails(
            recentMovies: head['Trending']!,
            recentSeries: head['Popular']!,
            topAnime: head['Top Rated']!,
          ),
        );
      }, _malBoardRails),
    );
  }

  @override
  Future<BoardRails> boardShelves() {
    return _cachedBoardThenRefreshForNextLaunch(
      cache: cache,
      key: '$cacheScope.board.shelves.${viewerId ?? 'public'}',
      operation: 'discovery',
      refreshInterval: boardRefreshInterval,
      isCachedSnapshotCurrent: (Map<String, dynamic> json) =>
          json['schemaVersion'] == _boardCacheSchemaVersion,
      onOffline: onOffline,
      onOnline: onOnline,
      fetch: () => _withMalFallback<BoardRails>(
        () async => _limitBoardRails(
          BoardRails(
            additionalSections: await client.getBoardSections(
              _additionalAniListBoardFilters,
              perPage: _boardCacheItemLimit,
            ),
          ),
        ),
        (MalApiClient mal) async => BoardRails(
          additionalSections: (await _malBoardRails(mal)).additionalSections,
        ),
      ),
    );
  }

  @override
  Future<List<MediaItem>> discover({
    required String search,
    required MediaType? type,
    required String filter,
    required int page,
    int pageSize = 20,
    String? anilistKind,
    CatalogRequestContext? context,
  }) {
    if (context != null) {
      return context.run(
        () => discover(
          search: search,
          type: type,
          filter: filter,
          page: page,
          pageSize: pageSize,
          anilistKind: anilistKind,
        ),
      );
    }
    final String requestedKind = (anilistKind?.trim().isNotEmpty ?? false)
        ? anilistKind!.trim()
        : 'anime';
    final String kind = requestedKind.toLowerCase();
    final bool manga = kind == 'manga';
    final String normalizedSearch = search.trim();
    final String key =
        '$cacheScope.discovery.v2.$kind.${_searchKey(normalizedSearch)}.$filter.$page.$pageSize';
    return _cachedThenRefresh(
      cache: cache,
      key: key,
      operation: 'discovery',
      fallback: const <MediaItem>[],
      onOffline: onOffline,
      onOnline: onOnline,
      fetch: () => _withMalFallback<List<MediaItem>>(
        () {
          if (normalizedSearch.isNotEmpty) {
            return client.searchCatalog(
              kind: kind,
              query: normalizedSearch,
              page: page,
              perPage: pageSize,
            );
          }
          if (filter == 'Trending') {
            return client.getTrendingCatalog(
              kind: kind,
              page: page,
              perPage: pageSize,
            );
          }
          if (filter == 'Popular') {
            return client.getPopularCatalog(
              kind: kind,
              page: page,
              perPage: pageSize,
            );
          }
          return client.getFilteredCatalog(
            kind: kind,
            filter: filter,
            page: page,
            perPage: pageSize,
          );
        },
        (MalApiClient mal) async {
          // A single ranked Shikimori page and one MAL page, even for
          // multi-season results. Never enrich an unrelated name match.
          if (client.shikimori != null &&
              RegExp(r'[а-яёА-ЯЁ]').hasMatch(normalizedSearch)) {
            final links = await client.shikimori!.searchByQuery(
              normalizedSearch,
              isManga: manga,
              limit: pageSize,
              page: page,
            );
            CatalogRequestContext.current?.check();
            if (links.isNotEmpty && links.first.name.isNotEmpty) {
              final name = links.first.name;
              final matches = manga
                  ? await mal.searchManga(name, pageSize: pageSize)
                  : await mal.searchAnime(name, pageSize: pageSize);
              final verified = {
                for (final item in _visibleMalItems(matches))
                  if ((item.type == MediaType.manga) == manga)
                    item.externalIds['mal']: item,
              };
              final linked = [
                for (final link in links)
                  if (verified['${link.malId}'] case final item?)
                    link.applyTo(
                      item,
                      displayRussian: client.titleLanguage == 'RUSSIAN',
                    ),
              ];
              if (linked.isNotEmpty) return linked;
            }
          }
          final items = normalizedSearch.isNotEmpty
              ? await (manga
                    ? mal.searchManga(
                        normalizedSearch,
                        page: page,
                        pageSize: pageSize,
                      )
                    : mal.searchAnime(
                        normalizedSearch,
                        page: page,
                        pageSize: pageSize,
                      ))
              : await (manga
                    ? mal.fetchMangaRanking(
                        rankingType: _malRankingType(filter, manga: true),
                        page: page,
                        pageSize: pageSize,
                      )
                    : mal.fetchAnimeRanking(
                        rankingType: _malRankingType(filter),
                        page: page,
                        pageSize: pageSize,
                      ));
          return client.localizeCatalogTitles(_visibleMalItems(items));
        },
        enabled: kind == 'anime' || manga,
      ),
      decode: (json) =>
          _mediaListFromJson(json).where(client.policy.allowsMedia).toList(),
      encode: _mediaListToJson,
    );
  }

  @override
  Future<MediaItem?> details(String id) {
    final key = '$cacheScope.details.${_safe(id)}';
    // Share a probe (including MAL mapping and health updates) only within
    // the same provider scope and cancellation lifetime.
    final pending = _detailRequests[cache] ??= {};
    final request = (key, CatalogRequestContext.current);
    Future<MediaItem?> fetch() async {
      final item = await _detailsWithFallback(id);
      if (item == null ||
          item.trailer != null ||
          tmdb == null ||
          item.isReading) {
        return item;
      }
      final trailer = await tmdb!.findAnimeTrailer(item);
      return trailer == null ? item : item.copyWith(trailer: trailer);
    }

    return _cachedThenRefresh(
      cache: cache,
      key: key,
      operation: 'details',
      freshness: const Duration(minutes: 5),
      fallback: null,
      onOffline: onOffline,
      onOnline: onOnline,
      fetch: () => pending[request] ??= fetch().whenComplete(() {
        pending.remove(request);
      }),
      decode: _mediaFromJsonOrNull,
      encode: _mediaToJsonOrNull,
    );
  }

  @override
  Future<List<CalendarItem>> calendar({
    required DateTime from,
    required DateTime to,
  }) {
    return _networkFirst(
      cache: cache,
      key: '$cacheScope.calendar.${_dateKey(from)}.${_dateKey(to)}',
      operation: 'calendar',
      fallback: const <CalendarItem>[],
      onOffline: onOffline,
      onOnline: onOnline,
      fetch: () =>
          _primaryRead(() => client.getAiringAnime(from: from, to: to)),
      decode: _calendarListFromJson,
      encode: _calendarListToJson,
    );
  }

  Future<T> _primaryRead<T>(Future<T> Function() operation) async {
    try {
      final T result = await operation();
      onPrimarySuccess?.call();
      return result;
    } catch (error) {
      CatalogRequestContext.current?.check();
      onPrimaryFailure?.call(error);
      rethrow;
    }
  }

  Future<bool> _mayProbePrimary() async {
    final check = shouldTryPrimary;
    if (check == null) return true;
    try {
      // Provider health is a hint. A slow SQLite startup must never prevent
      // the first network request to either catalog.
      return await check().timeout(const Duration(milliseconds: 400));
    } on Object {
      CatalogRequestContext.current?.check();
      return true;
    }
  }

  Future<T> _withMalFallback<T>(
    Future<T> Function() primary,
    Future<T> Function(MalApiClient mal) fallback, {
    bool enabled = true,
  }) async {
    final MalApiClient? availableFallback = enabled ? malFallback : null;
    if (availableFallback != null && !await _mayProbePrimary()) {
      final StateError skipped = StateError(
        'AniList is temporarily unavailable.',
      );
      final T result = await fallback(availableFallback);
      onFallback?.call(skipped, 'MyAnimeList');
      return result;
    }
    try {
      return await _primaryRead(primary);
    } catch (error) {
      CatalogRequestContext.current?.check();
      final MalApiClient? mal = availableFallback;
      if (mal == null) rethrow;
      final T result = await fallback(mal);
      onFallback?.call(error, 'MyAnimeList');
      return result;
    }
  }

  Future<BoardRails> _malBoardRails(MalApiClient mal) async {
    final List<String> rankings = <String>[
      'airing',
      'bypopularity',
      'all',
      for (final String filter in _additionalAniListBoardFilters)
        _malRankingType(filter),
    ];
    final unique = rankings.toSet().toList();
    Object? failure;
    final pages = await Future.wait(
      unique.map((ranking) async {
        try {
          return await CatalogRequestContext(
            timeout: const Duration(seconds: 8),
          ).run(
            () => mal.fetchAnimeRanking(
              rankingType: ranking,
              pageSize: _boardCacheItemLimit,
            ),
          );
        } on Object catch (error) {
          failure ??= error;
          return const <MediaItem>[];
        }
      }),
    );
    // One missing ranking must not discard other usable shelves. If none of
    // the primary rails loaded, retain the last good snapshot.
    if (pages.take(3).every((page) => page.isEmpty) && failure != null) {
      throw failure!;
    }
    final Map<String, List<MediaItem>> byRanking = {
      for (int index = 0; index < unique.length; index++)
        unique[index]: _visibleMalItems(pages[index]),
    };
    final Map<String, MediaItem> itemsById = {
      for (final items in byRanking.values)
        for (final item in items) item.id: item,
    };
    final originals = itemsById.values.toList();
    List<MediaItem> localized;
    try {
      localized = await CatalogRequestContext(
        timeout: const Duration(seconds: 2),
      ).run(() => client.localizeCatalogTitles(originals));
    } on Object {
      localized = originals;
    }
    final Map<String, MediaItem> byId = {
      for (final item in localized) item.id: item,
    };
    final results = [
      for (final ranking in rankings)
        [for (final item in byRanking[ranking]!) byId[item.id] ?? item],
    ];
    return _limitBoardRails(
      BoardRails(
        recentMovies: results[0],
        recentSeries: results[1],
        topAnime: results[2],
        additionalSections: <String, List<MediaItem>>{
          for (
            int index = 0;
            index < _additionalAniListBoardFilters.length;
            index += 1
          )
            _additionalAniListBoardFilters[index]: results[index + 3],
        },
      ),
    );
  }

  List<MediaItem> _visibleMalItems(List<MediaItem> items) =>
      items.where(_malItemVisible).toList(growable: false);

  bool _malItemVisible(MediaItem item) {
    return client.policy.allowsMedia(item);
  }

  Future<MediaItem?> _detailsWithFallback(String id) async {
    final bool manga = _isMangaMediaId(id);
    final int? directMalId = _malIdFromMediaId(id);

    Future<MediaItem?> readMal(MalApiClient mal, int malId) async {
      final item = await (manga
          ? mal.fetchMangaDetails(malId)
          : mal.fetchAnimeDetails(malId));
      if (item == null || !_malItemVisible(item)) return null;
      return client.localizeCatalogDetails(item);
    }

    MediaItem withAniListId(MediaItem item) {
      final anilistId = int.tryParse(id.split(':').last);
      if (anilistId == null || !id.startsWith('anilist:')) return item;
      return item.copyWith(
        externalIds: {...item.externalIds, 'anilist': '$anilistId'},
      );
    }

    final mal = malFallback;
    if (directMalId != null) {
      return mal == null ? null : readMal(mal, directMalId);
    }
    if (shouldTryPrimary != null && !await _mayProbePrimary()) {
      final mappedMalId = mal == null ? null : await resolveMalId?.call(id);
      if (mal == null || mappedMalId == null) {
        throw StateError('AniList is temporarily unavailable.');
      }
      final item = await readMal(mal, mappedMalId);
      if (item != null) {
        onFallback?.call(
          StateError('AniList is temporarily unavailable.'),
          'MyAnimeList',
        );
      }
      return item == null ? null : withAniListId(item);
    }
    try {
      // An absent or filtered title says nothing about provider health.
      final current = CatalogRequestContext.current;
      final result = current != null
          ? await client.getCatalogDetails(id)
          : await CatalogRequestContext().run(
              () => client.getCatalogDetails(id),
            );
      if (result != null) onPrimarySuccess?.call();
      return result;
    } catch (error) {
      CatalogRequestContext.current?.check();
      if (error is DioException && error.response?.statusCode == 404) {
        return null;
      }
      onPrimaryFailure?.call(error);
      if (mal == null) rethrow;
      final mappedMalId = await resolveMalId?.call(id);
      if (mappedMalId == null) rethrow;
      final item = await readMal(mal, mappedMalId);
      if (item == null) rethrow;
      onFallback?.call(error, 'MyAnimeList');
      return withAniListId(item);
    }
  }
}

const List<String> _additionalAniListBoardFilters = <String>[
  'Favorites',
  'Airing',
  'Upcoming',
  'Finished',
  'Newest',
  'Recently Updated',
];

String _malRankingType(String filter, {bool manga = false}) {
  return switch (filter) {
    'Popular' => 'bypopularity',
    'Favorites' => 'favorite',
    'Airing' ||
    'Trending' ||
    'Recently Updated' => manga ? 'bypopularity' : 'airing',
    'Upcoming' => manga ? 'all' : 'upcoming',
    _ => 'all',
  };
}

const _malRefreshInterval = Duration(seconds: 30);

bool _isMalItem(MediaItem item) => item.sourceProvider == 'MyAnimeList';

int? _malIdFromMediaId(String id) {
  final List<String> parts = id.trim().toLowerCase().split(':');
  if ((parts.length != 2 && parts.length != 3) || parts.first != 'mal') {
    return null;
  }
  final int? parsed = int.tryParse(parts.last);
  return parsed != null && parsed > 0 ? parsed : null;
}

bool _isMangaMediaId(String id) {
  final String normalized = id.trim().toLowerCase();
  return normalized.startsWith('anilist:manga:') ||
      normalized.startsWith('mal:manga:') ||
      normalized.startsWith('shikimori:manga:');
}

/// Returns the previous complete board snapshot immediately, then replaces the
/// stored snapshot in the background for the next app launch.
///
/// A cold cache remains network-first so first-time users still receive live
/// board data. Refresh failures are contained because this work is unawaited.
Future<BoardRails> _cachedBoardThenRefreshForNextLaunch({
  required MetadataCacheStore cache,
  required String key,
  required Future<BoardRails> Function() fetch,
  bool Function(Map<String, dynamic> json)? isCachedSnapshotCurrent,
  CatalogOfflineCallback? onOffline,
  CatalogOnlineCallback? onOnline,
  Duration refreshInterval = Duration.zero,
  String operation = 'board',
}) async {
  Future<BoardRails> fetchOnce() {
    final requests = _boardRequests[cache] ??= {};
    return requests[key] ??= Future<BoardRails>.sync(fetch).whenComplete(() {
      requests.remove(key);
    });
  }

  final Map<String, dynamic>? cachedJson = await cache.read(key);
  if (!CatalogRequestContext.refreshing &&
      cachedJson != null &&
      (isCachedSnapshotCurrent?.call(cachedJson) ?? true)) {
    try {
      final BoardRails cached = _limitBoardRails(_boardFromJson(cachedJson));
      final fetchedAt = DateTime.tryParse(
        '${cachedJson['fetchedAtUtc'] ?? ''}',
      );
      final MediaItem? sample =
          cached.hero ??
          cached.additionalSections.values
              .expand((List<MediaItem> items) => items)
              .firstOrNull;
      final bool temporary = sample?.sourceProvider == 'MyAnimeList';
      if (fetchedAt != null &&
          DateTime.now().toUtc().difference(fetchedAt) <
              (temporary ? _malRefreshInterval : refreshInterval)) {
        return cached;
      }
      if (temporary) {
        return _networkFirst(
          cache: cache,
          key: key,
          operation: operation,
          fallback: cached,
          onOffline: onOffline,
          onOnline: onOnline,
          fetch: fetchOnce,
          decode: _boardFromJson,
          encode: _boardToJson,
        );
      }
      unawaited(
        _refreshBoardCache(
          cache: cache,
          key: key,
          operation: operation,
          fetch: fetchOnce,
          onOffline: onOffline,
          onOnline: onOnline,
        ),
      );
      return cached;
    } catch (_) {
      CatalogRequestContext.current?.check();
      // Treat an invalid snapshot as a cold cache and replace it from network.
    }
  }

  return _networkFirst(
    cache: cache,
    key: key,
    operation: operation,
    fallback: BoardRails.empty(),
    onOffline: onOffline,
    onOnline: onOnline,
    fetch: fetchOnce,
    decode: (Map<String, dynamic> json) =>
        _limitBoardRails(_boardFromJson(json)),
    encode: (BoardRails value) => _boardToJson(_limitBoardRails(value)),
  );
}

final _boardRequests = Expando<Map<String, Future<BoardRails>>>();
final _detailRequests =
    Expando<Map<(String, CatalogRequestContext?), Future<MediaItem?>>>();

Future<void> _refreshBoardCache({
  required MetadataCacheStore cache,
  required String key,
  required String operation,
  required Future<BoardRails> Function() fetch,
  CatalogOfflineCallback? onOffline,
  CatalogOnlineCallback? onOnline,
}) async {
  try {
    final BoardRails fresh = _limitBoardRails(await fetch());
    await cache.write(key, _boardToJson(fresh));
    try {
      onOnline?.call(operation: operation);
    } catch (_) {
      // The provider may have been disposed while this refresh was running.
    }
  } catch (error) {
    try {
      onOffline?.call(error, operation: operation, usingCache: true);
    } catch (_) {
      // Keep background refresh errors from escaping as unhandled futures.
    }
  }
}

/// Returns a complete saved value first, then refreshes the persisted snapshot
/// in the background. This keeps detail pages instant across app restarts while
/// still allowing the provider to replace stale text and artwork URLs.
Future<T> _cachedThenRefresh<T>({
  Duration? freshness,
  required MetadataCacheStore cache,
  required String key,
  required String operation,
  required T fallback,
  required Future<T> Function() fetch,
  required T Function(Map<String, dynamic> json) decode,
  required Map<String, dynamic> Function(T value) encode,
  CatalogOfflineCallback? onOffline,
  CatalogOnlineCallback? onOnline,
}) async {
  final Map<String, dynamic>? cachedJson = await cache.read(key);
  if (!CatalogRequestContext.refreshing && cachedJson != null) {
    try {
      final T cached = decode(cachedJson);
      if (cached != null) {
        if (operation == 'discovery' || freshness != null) {
          final fetchedAt = DateTime.tryParse(
            cachedJson['fetchedAtUtc']?.toString() ?? '',
          );
          if (fetchedAt != null &&
              DateTime.now().toUtc().difference(fetchedAt) <
                  ((cached is List<MediaItem> && cached.any(_isMalItem)) ||
                          (cached is MediaItem && _isMalItem(cached))
                      ? _malRefreshInterval
                      : freshness ?? const Duration(minutes: 5))) {
            CatalogRequestContext.current?.cacheHit = true;
            return cached;
          }
        }
        if (operation == 'discovery') {
          return _networkFirst(
            cache: cache,
            key: key,
            operation: operation,
            fallback: fallback,
            fetch: fetch,
            decode: decode,
            encode: encode,
            onOffline: onOffline,
            onOnline: onOnline,
          );
        }
        unawaited(
          _refreshCachedValue(
            cache: cache,
            key: key,
            operation: operation,
            fetch: fetch,
            encode: encode,
            onOffline: onOffline,
            onOnline: onOnline,
          ),
        );
        return cached;
      }
    } catch (_) {
      CatalogRequestContext.current?.check();
      // Treat an invalid or incomplete snapshot as a cold cache.
    }
  }

  return _networkFirst(
    cache: cache,
    key: key,
    operation: operation,
    fallback: fallback,
    fetch: fetch,
    decode: decode,
    encode: encode,
    onOffline: onOffline,
    onOnline: onOnline,
  );
}

Future<void> _refreshCachedValue<T>({
  required MetadataCacheStore cache,
  required String key,
  required String operation,
  required Future<T> Function() fetch,
  required Map<String, dynamic> Function(T value) encode,
  CatalogOfflineCallback? onOffline,
  CatalogOnlineCallback? onOnline,
}) async {
  try {
    final T fresh = await fetch();
    if (fresh == null) return;
    await cache.write(key, encode(fresh));
    try {
      onOnline?.call(operation: operation);
    } catch (_) {
      // The provider may have been disposed while this refresh was running.
    }
  } catch (error) {
    try {
      onOffline?.call(error, operation: operation, usingCache: true);
    } catch (_) {
      // Keep background refresh errors from escaping as unhandled futures.
    }
  }
}

Future<T> _networkFirst<T>({
  required MetadataCacheStore cache,
  required String key,
  required String operation,
  required T fallback,
  required Future<T> Function() fetch,
  required T Function(Map<String, dynamic> json) decode,
  required Map<String, dynamic> Function(T value) encode,
  CatalogOfflineCallback? onOffline,
  CatalogOnlineCallback? onOnline,
}) async {
  try {
    final T value = await fetch();
    if (value == null) return value;
    await cache.write(key, encode(value));
    onOnline?.call(operation: operation);
    return value;
  } catch (error) {
    CatalogRequestContext.current?.check();
    final Map<String, dynamic>? cached = await cache.read(key);
    if (cached != null) {
      onOffline?.call(error, operation: operation, usingCache: true);
      return decode(cached);
    }
    onOffline?.call(error, operation: operation, usingCache: false);
    if (operation == 'discovery' && CatalogRequestContext.current != null) {
      rethrow;
    }
    return fallback;
  }
}

Map<String, dynamic> _boardToJson(BoardRails rails) {
  final BoardRails limited = _limitBoardRails(rails);
  return <String, dynamic>{
    'schemaVersion': _boardCacheSchemaVersion,
    'fetchedAtUtc': DateTime.now().toUtc().toIso8601String(),
    'recentMovies': limited.recentMovies
        .map((MediaItem item) => item.toJson())
        .toList(growable: false),
    'recentSeries': limited.recentSeries
        .map((MediaItem item) => item.toJson())
        .toList(growable: false),
    'topAnime': limited.topAnime
        .map((MediaItem item) => item.toJson())
        .toList(growable: false),
    'additionalSections': <String, dynamic>{
      for (final MapEntry<String, List<MediaItem>> section
          in limited.additionalSections.entries)
        section.key: section.value
            .map((MediaItem item) => item.toJson())
            .toList(growable: false),
    },
  };
}

BoardRails _boardFromJson(Map<String, dynamic> json) {
  return _limitBoardRails(
    BoardRails(
      recentMovies: _mediaList(json['recentMovies']),
      recentSeries: _mediaList(json['recentSeries']),
      topAnime: _mediaList(json['topAnime']),
      additionalSections: _mediaSectionMap(json['additionalSections']),
    ),
  );
}

const int _boardCacheSchemaVersion = 3;
const int _boardCacheItemLimit = 24;

Future<List<MediaItem>> loadLogicalMediaPage({
  required int page,
  required int pageSize,
  required Future<List<MediaItem>> Function(int page) fetchPage,
}) async {
  if (page < 1 || pageSize < 1) return const <MediaItem>[];

  final int start = (page - 1) * pageSize;
  final int end = start + pageSize;
  final Map<String, MediaItem> collected = <String, MediaItem>{};
  int sourcePage = 1;
  while (collected.length < end) {
    final List<MediaItem> batch = await fetchPage(sourcePage);
    if (batch.isEmpty) break;
    final int previousLength = collected.length;
    for (final MediaItem item in batch) {
      collected.putIfAbsent(item.id, () => item);
    }
    if (collected.length == previousLength) break;
    sourcePage += 1;
  }
  return collected.values.skip(start).take(pageSize).toList(growable: false);
}

BoardRails _limitBoardRails(BoardRails rails) {
  return BoardRails(
    recentMovies: rails.recentMovies
        .take(_boardCacheItemLimit)
        .toList(growable: false),
    recentSeries: rails.recentSeries
        .take(_boardCacheItemLimit)
        .toList(growable: false),
    topAnime: rails.topAnime.take(_boardCacheItemLimit).toList(growable: false),
    additionalSections: <String, List<MediaItem>>{
      for (final MapEntry<String, List<MediaItem>> section
          in rails.additionalSections.entries)
        section.key: section.value
            .take(_boardCacheItemLimit)
            .toList(growable: false),
    },
  );
}

Map<String, List<MediaItem>> _mediaSectionMap(Object? value) {
  if (value is! Map<dynamic, dynamic>) {
    return const <String, List<MediaItem>>{};
  }
  return <String, List<MediaItem>>{
    for (final MapEntry<dynamic, dynamic> section in value.entries)
      if (section.key is String)
        section.key as String: _mediaList(section.value),
  };
}

Map<String, dynamic> _mediaListToJson(List<MediaItem> items) {
  return <String, dynamic>{
    'fetchedAtUtc': DateTime.now().toUtc().toIso8601String(),
    'items': items
        .map((MediaItem item) => item.toJson())
        .toList(growable: false),
  };
}

List<MediaItem> _mediaListFromJson(Map<String, dynamic> json) {
  return _mediaList(json['items']);
}

Map<String, dynamic> _mediaToJsonOrNull(MediaItem? item) {
  return <String, dynamic>{
    'fetchedAtUtc': DateTime.now().toUtc().toIso8601String(),
    if (item != null) 'item': item.toJson(),
  };
}

MediaItem? _mediaFromJsonOrNull(Map<String, dynamic> json) {
  final Object? item = json['item'];
  return item is Map<String, dynamic> ? MediaItem.fromJson(item) : null;
}

List<MediaItem> _mediaList(Object? value) {
  if (value is! List<dynamic>) return const <MediaItem>[];
  return value
      .whereType<Map<String, dynamic>>()
      .map(MediaItem.fromJson)
      .toList(growable: false);
}

Map<String, dynamic> _calendarListToJson(List<CalendarItem> items) {
  return <String, dynamic>{
    'items': items.map(_calendarToJson).toList(growable: false),
  };
}

List<CalendarItem> _calendarListFromJson(Map<String, dynamic> json) {
  final Object? items = json['items'];
  if (items is! List<dynamic>) return const <CalendarItem>[];
  return items
      .whereType<Map<String, dynamic>>()
      .map(_calendarFromJson)
      .whereType<CalendarItem>()
      .toList(growable: false);
}

Map<String, dynamic> _calendarToJson(CalendarItem item) {
  return <String, dynamic>{
    'id': item.id,
    'mediaItem': item.mediaItem.toJson(),
    'date': item.date.toIso8601String(),
    'title': item.title,
    'description': item.description,
    'type': item.type.name,
    'isFromLibrary': item.isFromLibrary,
  };
}

CalendarItem? _calendarFromJson(Map<String, dynamic> json) {
  final Object? mediaItem = json['mediaItem'];
  final DateTime? date = DateTime.tryParse(json['date']?.toString() ?? '');
  if (mediaItem is! Map<String, dynamic> || date == null) return null;
  return CalendarItem(
    id: json['id']?.toString() ?? '',
    mediaItem: MediaItem.fromJson(mediaItem),
    date: date,
    title: json['title']?.toString() ?? '',
    description: json['description']?.toString() ?? '',
    type: CalendarItemType.values.firstWhere(
      (CalendarItemType type) => type.name == json['type'],
      orElse: () => CalendarItemType.reminder,
    ),
    isFromLibrary: json['isFromLibrary'] == true,
  );
}

String _dateKey(DateTime date) {
  return '${date.year}-${date.month.toString().padLeft(2, '0')}-'
      '${date.day.toString().padLeft(2, '0')}';
}

String _safe(String value) {
  if (value.trim().isEmpty) return 'empty';
  return value.replaceAll(RegExp(r'[^a-zA-Z0-9._-]+'), '_');
}

String _searchKey(String value) =>
    sha256.convert(utf8.encode(value)).toString();
