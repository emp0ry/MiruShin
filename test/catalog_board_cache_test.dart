import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/core/cache/metadata_cache_store.dart';
import 'package:mirushin/features/catalog/application/catalog_mode.dart';
import 'package:mirushin/features/catalog/application/catalog_repository.dart';
import 'package:mirushin/features/metadata/application/media_catalog.dart';
import 'package:mirushin/features/metadata/data/tmdb_metadata_provider.dart';
import 'package:mirushin/features/tracking/data/anilist_api_client.dart';
import 'package:mirushin/features/tracking/data/mal_api_client.dart';
import 'package:mirushin/shared/models/media_item.dart';

void main() {
  test('logical media pages preserve exact row-sized boundaries', () async {
    final List<int> requestedPages = <int>[];
    final List<MediaItem> secondPage = await loadLogicalMediaPage(
      page: 2,
      pageSize: 24,
      fetchPage: (int page) async {
        requestedPages.add(page);
        if (page > 3) return const <MediaItem>[];
        return _items(
          'page',
          MediaType.anime,
          start: (page - 1) * 20,
          count: 20,
        );
      },
    );

    expect(requestedPages, <int>[1, 2, 3]);
    expect(secondPage, hasLength(24));
    expect(secondPage.first.id, 'page:24');
    expect(secondPage.last.id, 'page:47');
  });

  group('board metadata cache', () {
    test(
      'TMDB shows the previous snapshot immediately and saves the refresh for '
      'the next launch',
      () async {
        final _RecordingCacheStore cache = _RecordingCacheStore();
        final TmdbCatalogRepository firstLaunch = TmdbCatalogRepository(
          tmdb: _ImmediateTmdbProvider('cached'),
          cache: cache,
          cacheScope: 'test.tmdb',
        );

        final BoardRails initial = await firstLaunch.boardRails();
        expect(initial.recentMovies, hasLength(24));
        expect(initial.recentMovies.first.title, 'cached-recent-movie 0');
        expect(initial.recentSeries, hasLength(24));
        expect(initial.topAnime, hasLength(24));
        expect(initial.topAnime.first.title, 'cached-anime 0');

        final _BlockingTmdbProvider refreshProvider = _BlockingTmdbProvider();
        final Future<void> refreshWritten = cache.nextWrite;
        final BoardRails shown = await TmdbCatalogRepository(
          tmdb: refreshProvider,
          cache: cache,
          cacheScope: 'test.tmdb',
        ).boardRails();

        expect(shown.topAnime.first.title, 'cached-anime 0');
        expect(refreshProvider.callCount, 3);
        expect(refreshProvider.recentMoviesRequested, isTrue);

        refreshProvider.complete('fresh');
        await refreshWritten.timeout(const Duration(seconds: 1));

        final Map<String, dynamic>? stored = await cache.read(
          'test.tmdb.board',
        );
        final List<dynamic> storedAnime = stored!['topAnime'] as List<dynamic>;
        expect(storedAnime, hasLength(24));
        expect(
          (storedAnime.first as Map<String, dynamic>)['title'],
          'fresh-anime 0',
        );
        expect(
          (storedAnime.first as Map<String, dynamic>)['runtimeMinutes'],
          24,
        );
        expect(
          (storedAnime.first as Map<String, dynamic>)['trailer'],
          isA<Map<String, dynamic>>(),
        );

        final _BlockingTmdbProvider nextRefreshProvider =
            _BlockingTmdbProvider();
        final BoardRails nextLaunch = await TmdbCatalogRepository(
          tmdb: nextRefreshProvider,
          cache: cache,
          cacheScope: 'test.tmdb',
        ).boardRails();

        expect(nextLaunch.topAnime.first.title, 'fresh-anime 0');
        expect(nextLaunch.topAnime.first.runtimeMinutes, 24);
        expect(nextLaunch.topAnime.first.trailer?.id, 'trailer-0');
        expect(nextRefreshProvider.callCount, 3);
      },
    );

    test('AniList uses the same 24-item next-launch snapshot policy', () async {
      final _RecordingCacheStore cache = _RecordingCacheStore();
      final AniListCatalogRepository firstLaunch = AniListCatalogRepository(
        client: _ImmediateAniListClient('cached'),
        cache: cache,
        cacheScope: 'test.anilist',
      );

      final BoardRails initial = await firstLaunch.boardRails();
      expect(initial.recentMovies, hasLength(24));
      expect(initial.recentSeries, hasLength(24));
      expect(initial.topAnime, hasLength(24));
      expect(initial.topAnime.first.title, 'cached-top 0');
      expect(initial.additionalSections, isEmpty);

      final _BlockingAniListClient refreshClient = _BlockingAniListClient();
      cache._values['test.anilist.board.public']!['fetchedAtUtc'] =
          DateTime.utc(2000).toIso8601String();
      final Future<void> refreshWritten = cache.nextWrite;
      final BoardRails shown = await AniListCatalogRepository(
        client: refreshClient,
        cache: cache,
        cacheScope: 'test.anilist',
      ).boardRails();

      expect(shown.topAnime.first.title, 'cached-top 0');
      await Future<void>.delayed(Duration.zero);
      expect(refreshClient.callCount, 1);

      refreshClient.complete('fresh');
      await refreshWritten.timeout(const Duration(seconds: 1));
      expect(refreshClient.callCount, 1);

      final Map<String, dynamic>? stored = await cache.read(
        'test.anilist.board.public',
      );
      final List<dynamic> storedAnime = stored!['topAnime'] as List<dynamic>;
      expect(storedAnime, hasLength(24));
      final Map<String, dynamic> storedSections =
          stored['additionalSections'] as Map<String, dynamic>;
      expect(storedSections, isEmpty);
      expect(
        (storedAnime.first as Map<String, dynamic>)['title'],
        'fresh-top 0',
      );
    });
  });

  test(
    'pull refresh replaces a fresh board snapshot without clearing storage',
    () async {
      final cache = _RecordingCacheStore();
      Future<BoardRails> read(String data) => AniListCatalogRepository(
        client: _ImmediateAniListClient(data),
        cache: cache,
        cacheScope: 'test.pull',
      ).boardRails();
      expect((await read('first')).topAnime.first.title, 'first-top 0');
      expect((await read('ignored')).topAnime.first.title, 'first-top 0');
      final fresh = await CatalogRequestContext.withRefresh(
        true,
        () => read('new'),
      );
      expect(fresh.topAnime.first.title, 'new-top 0');
      expect(CatalogRequestContext.refreshing, isFalse);
      expect((await read('skipped')).topAnime.first.title, 'new-top 0');
    },
  );

  test('the lower shelves come in one cached request', () async {
    final cache = _RecordingCacheStore();
    AniListCatalogRepository catalog(AniListApiClient client) =>
        AniListCatalogRepository(
          client: client,
          cache: cache,
          cacheScope: 'test.shelves',
        );
    final client = _ImmediateAniListClient('first');
    await catalog(client).boardRails();
    final shelves = await catalog(client).boardShelves();
    expect(client.sections, [
      [
        'Favorites',
        'Airing',
        'Upcoming',
        'Finished',
        'Newest',
        'Recently Updated',
      ],
    ]);
    expect(shelves.additionalSections.keys, client.sections.single);
    expect(shelves.additionalSection('Airing'), hasLength(24));

    final next = _ImmediateAniListClient('next');
    final shown = await catalog(next).boardShelves();
    expect(next.sections, isEmpty);
    expect(shown.additionalSection('Airing').first.title, 'first-Airing 0');
    expect((await catalog(next).boardRails()).additionalSections, isEmpty);
  });

  test('the lower shelves ask AniList with the filters of Discovery', () async {
    late String query;
    final dio = Dio(BaseOptions(baseUrl: 'https://anilist.invalid'))
      ..interceptors.add(
        InterceptorsWrapper(
          onRequest: (request, handler) {
            query = (request.data as Map)['query'] as String;
            handler.resolve(
              Response(
                requestOptions: request,
                statusCode: 200,
                data: {
                  'data': {
                    for (var i = 0; i < 2; i++) 's$i': {'media': <Object>[]},
                  },
                },
              ),
            );
          },
        ),
      );
    final client = AniListApiClient(dio: dio);
    final result = await client.getBoardSections([
      'Airing',
      'Newest',
    ], perPage: 24);
    expect(result.keys, ['Airing', 'Newest']);
    expect(query, contains('sort:TRENDING_DESC,status:RELEASING, isAdult'));
    expect(query, contains('sort:START_DATE_DESC, isAdult'));
  });

  test('fresh AniList Board cache does not start another nine reads', () async {
    final cache = _RecordingCacheStore();
    await AniListCatalogRepository(
      client: _ImmediateAniListClient('cached'),
      cache: cache,
      cacheScope: 'test.fresh',
    ).boardRails();
    final client = _BlockingAniListClient();
    final shown = await AniListCatalogRepository(
      client: client,
      cache: cache,
      cacheScope: 'test.fresh',
    ).boardRails();
    expect(shown.topAnime.first.title, 'cached-top 0');
    expect(client.callCount, 0);
  });

  test(
    'concurrent Board loads share one refresh for the same account',
    () async {
      final cache = _RecordingCacheStore();
      final client = _BlockingAniListClient();
      final catalog = AniListCatalogRepository(
        client: client,
        cache: cache,
        cacheScope: 'test.concurrent',
      );
      final first = catalog.boardRails();
      final second = catalog.boardRails();
      await Future<void>.delayed(Duration.zero);
      expect(client.callCount, 1);
      client.complete('fresh');
      final shown = await Future.wait([first, second]);
      expect(client.callCount, 1);
      expect(
        shown.every((board) => board.topAnime.first.title == 'fresh-top 0'),
        isTrue,
      );
    },
  );

  group('details metadata cache', () {
    test(
      'TMDB restores the complete details page before refreshing it',
      () async {
        final _RecordingCacheStore cache = _RecordingCacheStore();
        const String id = 'tmdb:movie:42';
        final MediaItem? firstLoad = await TmdbCatalogRepository(
          tmdb: _ImmediateDetailsTmdbProvider('cached'),
          cache: cache,
          cacheScope: 'test.tmdb',
        ).details(id);

        expect(firstLoad?.overview, 'cached overview');
        expect(firstLoad?.posterUrl, 'https://example.com/cached-poster.jpg');
        expect(
          firstLoad?.backdropUrl,
          'https://example.com/cached-backdrop.jpg',
        );
        expect(firstLoad?.seasons.single.name, 'cached season');

        final _BlockingDetailsTmdbProvider refresh =
            _BlockingDetailsTmdbProvider();
        final Future<void> refreshWritten = cache.nextWrite;
        final MediaItem? restored = await TmdbCatalogRepository(
          tmdb: refresh,
          cache: cache,
          cacheScope: 'test.tmdb',
        ).details(id);

        expect(restored?.title, 'cached title');
        expect(restored?.originalTitle, 'cached original title');
        expect(restored?.genres, const <String>['Drama', 'Mystery']);
        expect(restored?.statusLabel, 'RELEASING');
        expect(restored?.aliases, const <String>['cached alias']);
        expect(restored?.trailer?.id, 'cached-trailer');
        expect(refresh.callCount, 1);

        refresh.complete(_detailsItem('fresh', id));
        await refreshWritten.timeout(const Duration(seconds: 1));

        final _BlockingDetailsTmdbProvider nextRefresh =
            _BlockingDetailsTmdbProvider();
        final MediaItem? nextLaunch = await TmdbCatalogRepository(
          tmdb: nextRefresh,
          cache: cache,
          cacheScope: 'test.tmdb',
        ).details(id);
        expect(nextLaunch?.title, 'fresh title');
        expect(nextLaunch?.seasons.single.overview, 'fresh season overview');
        expect(nextRefresh.callCount, 1);
      },
    );

    test('stale AniList details appear before the refresh', () async {
      final _RecordingCacheStore cache = _RecordingCacheStore();
      const String id = 'anilist:42';
      await AniListCatalogRepository(
        client: _ImmediateDetailsAniListClient('cached'),
        cache: cache,
        cacheScope: 'test.anilist',
      ).details(id);

      cache._values.values.single['fetchedAtUtc'] = DateTime.utc(
        2000,
      ).toIso8601String();
      final _BlockingDetailsAniListClient refresh =
          _BlockingDetailsAniListClient();
      final MediaItem? restored = await AniListCatalogRepository(
        client: refresh,
        cache: cache,
        cacheScope: 'test.anilist',
      ).details(id);

      expect(restored?.title, 'cached title');
      expect(restored?.overview, 'cached overview');
      expect(restored?.seasons.single.episodeCount, 12);
      expect(refresh.callCount, 1);
    });
  });

  group('AniList MAL fallback', () {
    testWidgets('a blocked health read cannot stall a cold Board', (
      tester,
    ) async {
      final check = Completer<bool>();
      final client = _FailingAniListClient();
      final pending = AniListCatalogRepository(
        client: client,
        malFallback: _FallbackMalClient(),
        shouldTryPrimary: () => check.future,
        cache: _RecordingCacheStore(),
        cacheScope: 'test.health.stall',
      ).boardRails();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 410));
      expect(client.callCount, 1);
      expect((await pending).hero?.sourceProvider, 'MyAnimeList');
      check.complete(false);
    });

    testWidgets('a queued AniList read times out independently of MAL', (
      tester,
    ) async {
      final client = _BlockingAniListClient();
      final failures = <Object>[];
      final cache = _RecordingCacheStore();
      final repository = AniListCatalogRepository(
        client: client,
        malFallback: _FallbackMalClient(),
        onPrimaryFailure: failures.add,
        cache: cache,
        cacheScope: 'test.queued.probe',
      );
      final pending = repository.boardRails();
      await tester.pump();
      expect(client.callCount, 1);
      await tester.pump(const Duration(seconds: 8));
      expect(failures, hasLength(1));
      expect((await pending).hero?.sourceProvider, 'MyAnimeList');
      client.complete('late');
      await tester.pump();
      expect(
        (await repository.boardRails()).hero?.sourceProvider,
        'MyAnimeList',
      );
    });

    test(
      'a failed optional MAL ranking leaves the primary rails available',
      () async {
        final client = _FailingAniListClient();
        final rails = await AniListCatalogRepository(
          client: client,
          malFallback: _PartialMalClient(),
          shouldTryPrimary: () async => false,
          cache: _RecordingCacheStore(),
          cacheScope: 'test.cooldown',
        ).boardRails();
        expect(client.callCount, 0);
        expect(rails.topAnime, hasLength(24));
        expect(rails.hero?.sourceProvider, 'MyAnimeList');
      },
    );

    test(
      'known outage skips the AniList probe and opens MAL immediately',
      () async {
        final _FallbackMalClient mal = _FallbackMalClient();
        final _FailingAniListClient aniList = _FailingAniListClient();
        final AniListCatalogRepository repository = AniListCatalogRepository(
          client: aniList,
          malFallback: mal,
          shouldTryPrimary: () async => false,
          cache: _RecordingCacheStore(),
          cacheScope: 'test.anilist.circuit-breaker',
        );

        final List<MediaItem> results = await repository.discover(
          search: 'Fullmetal Alchemist',
          type: MediaType.anime,
          filter: 'Trending',
          page: 1,
        );

        expect(results.single.id, 'mal:5114');
        expect(aniList.callCount, 0);
      },
    );

    test('MAL snapshot yields back to AniList after cooldown', () async {
      final cache = _RecordingCacheStore();
      final mal = _FallbackMalClient();
      var available = false;
      final repo = AniListCatalogRepository(
        client: _ImmediateAniListClient('recovered'),
        malFallback: mal,
        shouldTryPrimary: () async => available,
        cache: cache,
        cacheScope: 'test.return',
      );
      expect((await repo.boardRails()).hero?.sourceProvider, 'MyAnimeList');
      available = true;
      cache._values['test.return.board.public']!['fetchedAtUtc'] = DateTime.utc(
        2000,
      ).toIso8601String();
      expect((await repo.boardRails()).topAnime.first.title, 'recovered-top 0');
      expect(mal.requestedRankings, hasLength(5));
    });

    test('cold Board falls back to MAL rankings after AniList fails', () async {
      final _FallbackMalClient mal = _FallbackMalClient();
      final _FailingAniListClient aniList = _FailingAniListClient();
      final List<Object> primaryFailures = <Object>[];
      final BoardRails rails = await AniListCatalogRepository(
        client: aniList,
        malFallback: mal,
        cache: _RecordingCacheStore(),
        cacheScope: 'test.anilist.fallback',
        onPrimaryFailure: primaryFailures.add,
      ).boardRails();

      expect(rails.topAnime, hasLength(24));
      expect(rails.topAnime.first.id, startsWith('mal:'));
      expect(rails.topAnime.first.sourceProvider, 'MyAnimeList');
      expect(
        mal.requestedRankings,
        unorderedEquals([
          'airing',
          'bypopularity',
          'all',
          'favorite',
          'upcoming',
        ]),
      );
      expect(primaryFailures, hasLength(1));
      expect(aniList.callCount, 1);
    });

    test(
      'Discovery search and MAL details stay usable during outage',
      () async {
        final _FallbackMalClient mal = _FallbackMalClient();
        final AniListCatalogRepository repository = AniListCatalogRepository(
          client: _FailingAniListClient(),
          malFallback: mal,
          cache: _RecordingCacheStore(),
          cacheScope: 'test.anilist.fallback',
        );

        final List<MediaItem> results = await repository.discover(
          search: 'Fullmetal Alchemist',
          type: MediaType.anime,
          filter: 'Trending',
          page: 1,
        );
        final MediaItem? details = await repository.details(results.single.id);

        expect(results.single.id, 'mal:5114');
        expect(details?.id, 'mal:5114');
        expect(details?.overview, isNotEmpty);
        expect(catalogModeForMediaId('mal:5114'), CatalogMode.anilist);
        expect(mediaIdBelongsToMode('mal:5114', CatalogMode.anilist), isTrue);
      },
    );

    test(
      'manga search, browse and details fail over without anime ID collisions',
      () async {
        final mal = _FallbackMalClient();
        final primary = _FailingAniListClient();
        final notices = <String>[];
        final repository = AniListCatalogRepository(
          client: primary,
          malFallback: mal,
          shouldTryPrimary: () async => false,
          cache: _RecordingCacheStore(),
          cacheScope: 'manga-fallback',
          onFallback: (_, source) => notices.add(source),
        );
        final search = await repository.discover(
          search: 'Berserk',
          type: null,
          filter: 'Popular',
          page: 2,
          anilistKind: 'manga',
        );
        final ranked = await repository.discover(
          search: '',
          type: null,
          filter: 'Upcoming',
          page: 1,
          anilistKind: 'manga',
        );
        expect(search.single.id, 'mal:manga:2');
        expect(ranked.single.id, 'mal:manga:2');
        expect((await repository.details(ranked.single.id))?.id, 'mal:manga:2');
        expect(mal.requestedRankings, ['manga:all']);
        expect(primary.callCount, 0);
        expect(notices, ['MyAnimeList', 'MyAnimeList']);
      },
    );

    test(
      'known AniList identity resolves to MAL details during outage',
      () async {
        final AniListCatalogRepository repository = AniListCatalogRepository(
          client: _FailingAniListClient(),
          malFallback: _FallbackMalClient(),
          resolveMalId: (String mediaId) async =>
              mediaId == 'anilist:anime:21' ? 5114 : null,
          cache: _RecordingCacheStore(),
          cacheScope: 'test.anilist.identity-fallback',
        );

        final MediaItem? details = await repository.details('anilist:anime:21');

        expect(details?.id, 'mal:5114');
        expect(details?.sourceProvider, 'MyAnimeList');
      },
    );
  });
}

class _RecordingCacheStore extends MetadataCacheStore {
  final Map<String, Map<String, dynamic>> _values =
      <String, Map<String, dynamic>>{};
  Completer<void>? _pendingWrite;

  Future<void> get nextWrite {
    final Completer<void> completer = Completer<void>();
    _pendingWrite = completer;
    return completer.future;
  }

  @override
  Future<Map<String, dynamic>?> read(String key) async => _values[key];

  @override
  Future<void> write(String key, Map<String, dynamic> value) async {
    _values[key] = value;
    final Completer<void>? pendingWrite = _pendingWrite;
    _pendingWrite = null;
    if (pendingWrite != null && !pendingWrite.isCompleted) {
      pendingWrite.complete();
    }
  }
}

class _ImmediateTmdbProvider extends TmdbMetadataProvider {
  _ImmediateTmdbProvider(this.prefix) : super(readAccessToken: 'test');

  final String prefix;

  @override
  Future<List<MediaItem>> getRecentlyReleasedMovies({int page = 1}) async {
    return _items('$prefix-recent-movie', MediaType.movie);
  }

  @override
  Future<List<MediaItem>> getPopular(MediaType type, {int page = 1}) async {
    return _items('$prefix-${type.name}', type);
  }
}

class _BlockingTmdbProvider extends TmdbMetadataProvider {
  _BlockingTmdbProvider() : super(readAccessToken: 'test');

  final Map<MediaType, Completer<List<MediaItem>>> _requests =
      <MediaType, Completer<List<MediaItem>>>{
        for (final MediaType type in MediaType.values)
          type: Completer<List<MediaItem>>(),
      };
  int callCount = 0;
  bool recentMoviesRequested = false;

  @override
  Future<List<MediaItem>> getRecentlyReleasedMovies({int page = 1}) {
    callCount += 1;
    recentMoviesRequested = true;
    return _requests[MediaType.movie]!.future;
  }

  @override
  Future<List<MediaItem>> getPopular(MediaType type, {int page = 1}) {
    callCount += 1;
    return _requests[type]!.future;
  }

  void complete(String prefix) {
    for (final MediaType type in MediaType.values) {
      _requests[type]!.complete(_items('$prefix-${type.name}', type));
    }
  }
}

class _ImmediateDetailsTmdbProvider extends TmdbMetadataProvider {
  _ImmediateDetailsTmdbProvider(this.prefix) : super(readAccessToken: 'test');

  final String prefix;

  @override
  Future<MediaItem?> getDetails(String id) async => _detailsItem(prefix, id);
}

class _BlockingDetailsTmdbProvider extends TmdbMetadataProvider {
  _BlockingDetailsTmdbProvider() : super(readAccessToken: 'test');

  final Completer<MediaItem?> _request = Completer<MediaItem?>();
  int callCount = 0;

  @override
  Future<MediaItem?> getDetails(String id) {
    callCount += 1;
    return _request.future;
  }

  void complete(MediaItem item) => _request.complete(item);
}

class _ImmediateAniListClient extends AniListApiClient {
  _ImmediateAniListClient(this.prefix);

  final String prefix;

  @override
  Future<Map<String, List<MediaItem>>> getBoardHead({
    required int perPage,
  }) async => {
    'Trending': _items('$prefix-trending', MediaType.anime),
    'Popular': _items('$prefix-popular', MediaType.anime),
    'Top Rated': _items('$prefix-top', MediaType.anime),
  };

  final sections = <List<String>>[];
  @override
  Future<Map<String, List<MediaItem>>> getBoardSections(
    List<String> filters, {
    required int perPage,
  }) async {
    sections.add(filters);
    return {
      for (final filter in filters)
        filter: _items('$prefix-$filter', MediaType.anime),
    };
  }
}

class _BlockingAniListClient extends AniListApiClient {
  final _response = Completer<Map<String, List<MediaItem>>>();
  int callCount = 0;
  @override
  Future<Map<String, List<MediaItem>>> getBoardHead({required int perPage}) {
    callCount++;
    return _response.future;
  }

  void complete(String prefix) => _response.complete(
    _ImmediateAniListClient(prefix).getBoardHead(perPage: 24),
  );
}

class _ImmediateDetailsAniListClient extends AniListApiClient {
  _ImmediateDetailsAniListClient(this.prefix);

  final String prefix;

  @override
  Future<MediaItem?> getCatalogDetails(String id) async =>
      _detailsItem(prefix, id);
}

class _BlockingDetailsAniListClient extends AniListApiClient {
  final Completer<MediaItem?> _request = Completer<MediaItem?>();
  int callCount = 0;

  @override
  Future<MediaItem?> getCatalogDetails(String id) {
    callCount += 1;
    return _request.future;
  }
}

class _FailingAniListClient extends AniListApiClient {
  int callCount = 0;

  Future<T> _failure<T>() {
    callCount += 1;
    return Future<T>.error(StateError('AniList outage'));
  }

  @override
  Future<Map<String, List<MediaItem>>> getBoardHead({required int perPage}) =>
      _failure();
  @override
  Future<List<MediaItem>> getTrendingCatalog({
    required String kind,
    int page = 1,
    int perPage = 20,
  }) => _failure<List<MediaItem>>();

  @override
  Future<List<MediaItem>> getPopularCatalog({
    required String kind,
    int page = 1,
    int perPage = 20,
  }) => _failure<List<MediaItem>>();

  @override
  Future<List<MediaItem>> getFilteredCatalog({
    required String kind,
    required String filter,
    int page = 1,
    int perPage = 20,
  }) => _failure<List<MediaItem>>();

  @override
  Future<List<MediaItem>> searchCatalog({
    required String kind,
    required String query,
    int page = 1,
    int perPage = 20,
  }) => _failure<List<MediaItem>>();

  @override
  Future<MediaItem?> getCatalogDetails(String id) => _failure<MediaItem?>();
}

class _PartialMalClient extends _FallbackMalClient {
  @override
  Future<List<MediaItem>> fetchAnimeRanking({
    required String rankingType,
    int page = 1,
    int pageSize = 20,
  }) {
    if (rankingType == 'upcoming') throw StateError('Unavailable');
    return super.fetchAnimeRanking(
      rankingType: rankingType,
      page: page,
      pageSize: pageSize,
    );
  }
}

class _FallbackMalClient extends MalApiClient {
  _FallbackMalClient() : super(accessToken: 'test');

  final List<String> requestedRankings = <String>[];

  @override
  Future<List<MediaItem>> fetchAnimeRanking({
    required String rankingType,
    int page = 1,
    int pageSize = 20,
  }) async {
    requestedRankings.add(rankingType);
    return List<MediaItem>.generate(
      pageSize,
      (int index) => _malItem(index + 1, title: '$rankingType $index'),
      growable: false,
    );
  }

  @override
  Future<List<MediaItem>> searchAnime(
    String query, {
    int page = 1,
    int pageSize = 20,
  }) async => <MediaItem>[_malItem(5114, title: 'Fullmetal Alchemist')];

  @override
  Future<List<MediaItem>> searchManga(
    String query, {
    int page = 1,
    int pageSize = 20,
  }) async {
    expect(page, 2);
    return [(await fetchMangaDetails(2))!];
  }

  @override
  Future<List<MediaItem>> fetchMangaRanking({
    required String rankingType,
    int page = 1,
    int pageSize = 20,
  }) async {
    requestedRankings.add('manga:$rankingType');
    return [(await fetchMangaDetails(2))!];
  }

  @override
  Future<MediaItem?> fetchMangaDetails(int malId) async => MediaItem.fromJson({
    ..._malItem(malId, title: 'Berserk').toJson(),
    'id': 'mal:manga:$malId',
    'type': 'manga',
  });

  @override
  Future<MediaItem?> fetchAnimeDetails(int malId) async =>
      _malItem(malId, title: 'Fullmetal Alchemist', details: true);
}

MediaItem _malItem(int malId, {required String title, bool details = false}) {
  return MediaItem(
    id: 'mal:$malId',
    title: title,
    originalTitle: '鋼の錬金術師',
    overview: details ? 'MAL fallback details' : '',
    type: MediaType.anime,
    year: 2009,
    posterUrl: 'https://example.com/mal-$malId.jpg',
    backdropUrl: '',
    rating: 9.1,
    genres: const <String>['Action'],
    sourceProvider: 'MyAnimeList',
    externalIds: <String, String>{'mal': '$malId', 'mal_nsfw': 'white'},
    episodeCount: 64,
    statusLabel: 'FINISHED_AIRING',
  );
}

MediaItem _detailsItem(String prefix, String id) {
  return MediaItem(
    id: id,
    title: '$prefix title',
    originalTitle: '$prefix original title',
    overview: '$prefix overview',
    type: MediaType.anime,
    year: 2026,
    posterUrl: 'https://example.com/$prefix-poster.jpg',
    backdropUrl: 'https://example.com/$prefix-backdrop.jpg',
    rating: 9.1,
    genres: const <String>['Drama', 'Mystery'],
    sourceProvider: 'test',
    externalIds: const <String, String>{
      'anilist': '42',
      'tmdb': '84',
      'anilist_is_adult': 'false',
    },
    runtimeMinutes: 24,
    episodeCount: 12,
    seasons: <MediaSeason>[
      MediaSeason(
        seasonNumber: 1,
        name: '$prefix season',
        episodeCount: 12,
        posterUrl: 'https://example.com/$prefix-season.jpg',
        overview: '$prefix season overview',
      ),
    ],
    statusLabel: 'RELEASING',
    aliases: <String>['$prefix alias'],
    originalLanguage: 'ja',
    trailer: MediaTrailer(id: '$prefix-trailer', site: 'youtube'),
  );
}

List<MediaItem> _items(
  String prefix,
  MediaType type, {
  int start = 0,
  int count = 25,
}) {
  return List<MediaItem>.generate(count, (int offset) {
    final int index = start + offset;
    return MediaItem(
      id: '$prefix:$index',
      title: '$prefix $index',
      originalTitle: 'Original $index',
      overview: 'Overview $index',
      type: type,
      year: 2026,
      posterUrl: 'https://example.com/poster-$index.jpg',
      backdropUrl: 'https://example.com/backdrop-$index.jpg',
      rating: 8.5,
      genres: const <String>['Animation'],
      sourceProvider: 'test',
      externalIds: <String, String>{
        'test': index.toString(),
        'tmdb_adult': 'false',
        'anilist_is_adult': 'false',
      },
      runtimeMinutes: 24 + index,
      episodeCount: 12,
      seasons: <MediaSeason>[
        MediaSeason(
          seasonNumber: 1,
          name: 'Season 1',
          episodeCount: 12,
          posterUrl: '',
          overview: '',
        ),
      ],
      statusLabel: 'RELEASING',
      aliases: <String>['Alias $index'],
      originalLanguage: 'ja',
      trailer: MediaTrailer(id: 'trailer-$index', site: 'youtube'),
    );
  }, growable: false);
}
