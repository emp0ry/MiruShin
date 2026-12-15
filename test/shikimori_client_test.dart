import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/features/metadata/data/shikimori_client.dart';
import 'package:mirushin/features/tracking/data/shikimori_api_client.dart'
    as tracking;
import 'package:mirushin/shared/models/anilist_models.dart';
import 'package:mirushin/shared/models/anime_airing.dart';
import 'package:mirushin/shared/models/media_item.dart';

void main() {
  test('skips unlinked and mismatched Shikimori IDs', () async {
    final fake = _FakeShikimoriAdapter()
      ..graphqlMediaByRequestedId[2] = {
        'id': 2,
        'malId': 17,
        'russian': 'Wrong',
      }
      ..graphqlMediaByRequestedId[3] = {'id': 3, 'russian': 'Unknown'};
    final result = await ShikimoriClient(
      dio: Dio()..httpClientAdapter = fake,
    ).batchRussianTitles([1, 2, 3]);
    expect(result, {1: 'Русское название 1'});
  });

  test('batchRussianTitles fetches large libraries in chunks', () async {
    final _FakeShikimoriAdapter adapter = _FakeShikimoriAdapter();
    final Dio dio = Dio()..httpClientAdapter = adapter;
    final ShikimoriClient client = ShikimoriClient(dio: dio);

    final Map<int, String> titles = await client.batchRussianTitles(
      List<int>.generate(55, (int index) => index + 1),
    );

    expect(titles, hasLength(55));
    expect(titles[1], 'Русское название 1');
    expect(titles[55], 'Русское название 55');
    expect(adapter.requestedIdChunks, hasLength(2));
    expect(adapter.requestedIdChunks.first, hasLength(50));
    expect(adapter.requestedIdChunks.last, hasLength(5));
  });

  test(
    'details lookup falls back from MAL id to Shikimori search id',
    () async {
      final _FakeShikimoriAdapter adapter = _FakeShikimoriAdapter()
        ..detailsById[999] = <String, Object>{
          'id': 999,
          'id_mal': 1,
          'russian': 'Неправильный тайтл',
          'description': 'Wrong match',
        }
        ..searchResults['Real Title'] = <Map<String, Object>>[
          <String, Object>{
            'id': 321,
            'id_mal': 999,
            'russian': 'Правильный тайтл',
            'name': 'real-title',
          },
        ]
        ..detailsById[321] = <String, Object>{
          'id': 321,
          'id_mal': 999,
          'russian': 'Правильный тайтл',
          'description': '[b]Русское описание[/b]',
        };
      final Dio dio = Dio()..httpClientAdapter = adapter;
      final ShikimoriClient client = ShikimoriClient(dio: dio);

      final ShikimoriRussianDetails? details = await client
          .getRussianDetailsForMedia(
            malId: 999,
            queries: <String>['Real Title'],
          );

      expect(details?.title, 'Правильный тайтл');
      expect(details?.description, 'Русское описание');
    },
  );

  test('rejects similar titles when the MAL ID is known', () async {
    final adapter = _FakeShikimoriAdapter()
      ..searchResults['Real Title'] = [
        {
          'id': 222,
          'id_mal': 222,
          'name': 'Real Title',
          'russian': 'Другая работа',
        },
      ]
      ..detailsById[222] = {
        'id': 222,
        'russian': 'Другая работа',
        'description': 'Не наш тайтл',
      };
    final client = ShikimoriClient(dio: Dio()..httpClientAdapter = adapter);
    expect(
      await client.getRussianDetailsForMedia(
        malId: 999,
        queries: ['Real Title'],
      ),
      isNull,
    );
  });

  test('manga batch titles have their own route and cache', () async {
    final adapter = _FakeShikimoriAdapter();
    final client = ShikimoriClient(dio: Dio()..httpClientAdapter = adapter);
    final anime = await client.batchRussianTitles([2]);
    final manga = await client.batchRussianMangaTitles([2]);
    expect(anime[2], 'Русское название 2');
    expect(manga[2], 'Манга 2');
    expect(client.cachedRussianTitle(2, isManga: true), 'Манга 2');
    expect(client.cachedRussianTitle(2), 'Русское название 2');
  });

  test('details lookup extracts russian YouTube trailer from videos', () async {
    final _FakeShikimoriAdapter adapter = _FakeShikimoriAdapter()
      ..detailsById[10] = <String, Object>{
        'id': 10,
        'id_mal': 10,
        'russian': 'Русский тайтл',
        'description': 'Описание',
        'videos': <Map<String, Object>>[
          <String, Object>{
            'url': 'https://vimeo.com/123',
            'hosting': 'vimeo',
            'kind': 'pv',
            'name': 'Трейлер',
          },
          <String, Object>{
            'url': 'https://www.youtube.com/watch?v=official',
            'hosting': 'youtube',
            'kind': 'op',
            'name': 'Opening',
          },
          <String, Object>{
            'url': 'https://youtu.be/unmarked-russian-trailer',
            'hosting': 'youtube',
            'kind': 'pv',
            'name': 'Русский трейлер',
          },
          <String, Object>{
            'url': 'https://youtu.be/bTccQKVzVlk',
            'player_url': 'http://youtube.com/embed/bTccQKVzVlk',
            'hosting': 'youtube',
            'kind': 'pv',
            'name': 'PV1 (AniMeow) Субтитры',
          },
          <String, Object>{
            'url': 'https://youtu.be/oXJrZUYWLcQ',
            'player_url': 'http://youtube.com/embed/oXJrZUYWLcQ',
            'hosting': 'youtube',
            'kind': 'pv',
            'name': 'Тизер (Shaman & Лизавета) Озвучка',
          },
        ],
      };
    final Dio dio = Dio()..httpClientAdapter = adapter;
    final ShikimoriClient client = ShikimoriClient(dio: dio);

    final ShikimoriRussianDetails? details = await client
        .getRussianDetailsForMedia(malId: 10);

    expect(details?.youtubeTrailerUrl, 'https://youtu.be/oXJrZUYWLcQ');
  });

  test(
    'details lookup accepts Shikimori player_url trailer fallback',
    () async {
      final _FakeShikimoriAdapter adapter = _FakeShikimoriAdapter()
        ..detailsById[20] = <String, Object>{
          'id': 20,
          'id_mal': 20,
          'russian': 'Русский тайтл',
          'description': 'Описание',
          'videos': <Map<String, Object>>[
            <String, Object>{
              'url': '',
              'player_url': 'http://youtube.com/embed/oXJrZUYWLcQ',
              'hosting': 'youtube',
              'kind': 'pv',
              'name': 'Тизер (Shaman & Лизавета)',
              'description': 'Озвучка',
            },
          ],
        };
      final Dio dio = Dio()..httpClientAdapter = adapter;
      final ShikimoriClient client = ShikimoriClient(dio: dio);

      final ShikimoriRussianDetails? details = await client
          .getRussianDetailsForMedia(malId: 20);

      expect(
        details?.youtubeTrailerUrl,
        'http://youtube.com/embed/oXJrZUYWLcQ',
      );
    },
  );

  test('details lookup ignores non-YouTube Shikimori voice trailer', () async {
    final _FakeShikimoriAdapter adapter = _FakeShikimoriAdapter()
      ..detailsById[61839] = <String, Object>{
        'id': 61839,
        'myanimelist_id': 61839,
        'russian': 'Я хочу закончить эту игру любви',
        'description': 'Описание',
        'videos': <Map<String, Object>>[
          <String, Object>{
            'name': 'Тизер',
            'kind': 'pv',
            'hosting': 'vk',
            'url': 'https://vk.com/video-34484100_456249277',
            'player_url':
                'https://vk.com/video_ext.php?oid=-34484100&id=456249277&hash=79f82f593a54bc2f',
          },
          <String, Object>{
            'name': 'Тизер (Silver AniAge) Озвучка',
            'kind': 'pv',
            'hosting': 'vk',
            'url': 'https://vk.com/video-200497484_456241464',
            'player_url':
                'https://vk.com/video_ext.php?oid=-200497484&id=456241464&hash=6a6ded50fdbc368d',
          },
        ],
      };
    final Dio dio = Dio()..httpClientAdapter = adapter;
    final ShikimoriClient client = ShikimoriClient(dio: dio);

    final ShikimoriRussianDetails? details = await client
        .getRussianDetailsForMedia(malId: 61839);

    expect(details?.youtubeTrailerUrl, isEmpty);
  });

  test('tracking writes the exact Shikimori anime target_id', () async {
    final _FakeShikimoriAdapter adapter = _FakeShikimoriAdapter();
    final Dio dio = Dio()..httpClientAdapter = adapter;
    final tracking.ShikimoriApiClient client = tracking.ShikimoriApiClient(
      accessToken: 'token',
      userId: 7,
      dio: dio,
    );

    await client.updateUserRate(
      targetId: 5114,
      status: AniListListStatus.current,
      episodes: 3,
      score: 8.4,
    );

    expect(adapter.createdUserRate?['target_id'], 5114);
    expect(adapter.createdUserRate?['target_type'], 'Anime');
  });

  test(
    'tracking resolves an exact Shikimori id from a MAL id before writing',
    () async {
      final _FakeShikimoriAdapter adapter = _FakeShikimoriAdapter()
        ..graphqlMediaByRequestedId[31553] = <String, Object>{
          'id': '31553',
          'malId': '31553',
        };
      final Dio dio = Dio()..httpClientAdapter = adapter;
      final tracking.ShikimoriApiClient client = tracking.ShikimoriApiClient(
        accessToken: 'token',
        userId: 7,
        dio: dio,
      );

      final int? targetId = await client.resolveMediaIdByMalId(malId: 31553);
      expect(targetId, 31553);

      await client.updateUserRate(
        targetId: targetId!,
        status: AniListListStatus.completed,
        episodes: 1,
      );
      expect(adapter.createdUserRate?['target_id'], 31553);
    },
  );

  test(
    'tracking rejects a Shikimori candidate with a different MAL id',
    () async {
      final _FakeShikimoriAdapter adapter = _FakeShikimoriAdapter()
        ..graphqlMediaByRequestedId[31553] = <String, Object>{
          'id': '99999',
          'malId': '28999',
        };
      final Dio dio = Dio()..httpClientAdapter = adapter;
      final tracking.ShikimoriApiClient client = tracking.ShikimoriApiClient(
        accessToken: 'token',
        userId: 7,
        dio: dio,
      );

      expect(await client.resolveMediaIdByMalId(malId: 31553), isNull);
      expect(adapter.createdUserRate, isNull);
    },
  );

  test('tracking anime list preserves airing without AniList', () async {
    final adapter = _FakeShikimoriAdapter()
      ..userRates.add({
        'id': 700,
        'target_id': 44,
        'status': 'watching',
        'episodes': 4,
      })
      ..graphqlMediaByRequestedId[0] = {
        'id': '44',
        'malId': '55',
        'name': 'Ongoing anime',
        'episodes': 12,
        'status': 'ongoing',
        'episodesAired': 6,
        'nextEpisodeAt': '2026-10-14T18:00:00Z',
      };
    final client = tracking.ShikimoriApiClient(
      accessToken: 'token',
      userId: 7,
      dio: Dio()..httpClientAdapter = adapter,
    );
    final entry = (await client.fetchAnimeList()).single.entries.single;
    expect(entry.progress, 4);
    expect(entry.mediaItem.externalIds[shikimoriEpisodesAiredKey], '6');
    expect(entry.mediaItem.statusLabel, 'RELEASING');
    expect(
      AnimeAiringSchedule.forLibrary(
        entry.mediaItem,
        now: DateTime.utc(2026, 10, 12),
      ).nextEpisode,
      7,
    );
    expect(
      animeEpisodesBehind(
        entry.mediaItem,
        progress: 4,
        now: DateTime.utc(2026, 10, 12),
      ),
      2,
    );
  });

  test(
    'tracking manga list preserves exact ids and presentation data',
    () async {
      final _FakeShikimoriAdapter adapter = _FakeShikimoriAdapter()
        ..userRates.add(<String, Object>{
          'id': 700,
          'target_id': 44,
          'status': 'watching',
          'chapters': 12,
          'volumes': 2,
          'score': 9,
          'rewatches': 1,
          'text': 'Reading note',
        })
        ..graphqlMediaByRequestedId[0] = <String, Object>{
          'id': '44',
          'malId': '55',
          'name': 'Exact Manga',
          'russian': 'Точная манга',
          'chapters': 380,
          'volumes': 42,
          'score': 8.8,
          'poster': <String, Object>{
            'originalUrl': '/system/mangas/original/44.jpg',
          },
        };
      final Dio dio = Dio()..httpClientAdapter = adapter;
      final tracking.ShikimoriApiClient client = tracking.ShikimoriApiClient(
        accessToken: 'token',
        userId: 7,
        dio: dio,
      );

      final List<AniListAnimeListFolder> folders = await client
          .fetchMangaList();
      final AniListAnimeListEntry entry = folders.single.entries.single;

      expect(entry.progress, 12);
      expect(entry.progressVolumes, 2);
      expect(entry.mediaItem.type, MediaType.manga);
      expect(entry.mediaItem.title, 'Exact Manga');
      expect(entry.mediaItem.originalTitle, 'Точная манга');
      expect(entry.mediaItem.externalIds['shikimori'], '44');
      expect(entry.mediaItem.externalIds['mal'], '55');
      expect(entry.mediaItem.episodeCount, 380);
      expect(entry.mediaItem.posterUrl, contains('/44.jpg'));
    },
  );
}

class _FakeShikimoriAdapter implements HttpClientAdapter {
  final List<List<int>> requestedIdChunks = <List<int>>[];
  final Map<int, Map<String, Object>> detailsById =
      <int, Map<String, Object>>{};
  final Map<String, List<Map<String, Object>>> searchResults =
      <String, List<Map<String, Object>>>{};
  final Map<int, Map<String, Object>> graphqlMediaByRequestedId =
      <int, Map<String, Object>>{};
  final List<Map<String, Object>> userRates = <Map<String, Object>>[];
  Map<String, dynamic>? createdUserRate;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    if (options.uri.path == '/api/graphql') {
      final Object? payload = options.data;
      final Object? rawVariables = payload is Map ? payload['variables'] : null;
      final Map<dynamic, dynamic> variables = rawVariables is Map
          ? rawVariables
          : const <dynamic, dynamic>{};
      final int requestedId = int.tryParse('${variables['ids'] ?? ''}') ?? 0;
      final Map<String, Object>? node = graphqlMediaByRequestedId[requestedId];
      final String query = payload is Map ? '${payload['query'] ?? ''}' : '';
      final String field = query.contains('mangas(') ? 'mangas' : 'animes';
      if (query.contains('query Localized(')) {
        final ids = (variables['ids'] as String)
            .split(',')
            .map(int.parse)
            .toList();
        requestedIdChunks.add(ids);
        return _json(
          jsonEncode({
            'data': {
              field: [
                for (final id in ids)
                  graphqlMediaByRequestedId[id] ??
                      {
                        'id': id,
                        'malId': id,
                        'russian': field == 'mangas'
                            ? 'Манга $id'
                            : 'Русское название $id',
                      },
              ],
            },
          }),
        );
      }
      return _json(
        jsonEncode(<String, Object>{
          'data': <String, Object>{
            field: <Map<String, Object>>[?node],
          },
        }),
      );
    }

    if (options.uri.path == '/api/v2/user_rates') {
      if (options.method == 'GET') {
        return _json(jsonEncode(userRates));
      }
      final Object? payload = options.data;
      if (payload is Map<String, dynamic>) {
        final Object? rate = payload['user_rate'];
        if (rate is Map<String, dynamic>) {
          createdUserRate = Map<String, dynamic>.from(rate);
        }
      }
      return _json('{}');
    }

    final RegExpMatch? detailMatch = RegExp(
      r'/api/(?:animes|mangas)/(\d+)$',
    ).firstMatch(options.uri.path);
    if (detailMatch != null) {
      final int id = int.parse(detailMatch.group(1)!);
      return _json(jsonEncode(detailsById[id] ?? <String, Object>{}));
    }

    final String search = options.queryParameters['search']?.toString() ?? '';
    if (search.isNotEmpty) {
      return _json(
        jsonEncode(searchResults[search] ?? const <Map<String, Object>>[]),
      );
    }

    final String ids = options.queryParameters['ids']?.toString() ?? '';
    final List<int> parsedIds = ids
        .split(',')
        .map(int.tryParse)
        .whereType<int>()
        .toList(growable: false);
    requestedIdChunks.add(parsedIds);

    final String body = jsonEncode(
      parsedIds
          .map(
            (int id) => <String, Object>{
              'id_mal': id,
              'russian': options.uri.path == '/api/mangas'
                  ? 'Манга $id'
                  : 'Русское название $id',
            },
          )
          .toList(growable: false),
    );
    return _json(body);
  }

  ResponseBody _json(String body) {
    return ResponseBody.fromString(
      body,
      200,
      headers: <String, List<String>>{
        Headers.contentTypeHeader: <String>['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}
