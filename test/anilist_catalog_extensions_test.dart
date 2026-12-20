import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/features/profile/domain/anilist_profile_models.dart';
import 'package:mirushin/features/tracking/data/anilist_api_client.dart';
import 'package:mirushin/features/tracking/domain/anilist_connections.dart';

void main() {
  test(
    'favourite media exposes searchable metadata and viewer scores',
    () async {
      final dio = Dio()
        ..interceptors.add(
          InterceptorsWrapper(
            onRequest: (request, handler) {
              expect(request.data['variables']['page'], 2);
              expect(request.data['variables']['withManga'], isTrue);
              expect(
                request.data['query'],
                contains('score(format: POINT_100)'),
              );
              expect(request.data['variables']['pageSize'], 25);
              expect(request.data['query'], contains('isLicensed'));
              expect(request.data['query'], contains('tags { name rank'));
              expect(request.data['query'], contains('nextAiringEpisode'));
              expect(request.data['query'], contains(r'perPage: $pageSize'));
              handler.resolve(
                Response(
                  requestOptions: request,
                  data: {
                    'data': {
                      'User': {
                        'favourites': {
                          'manga': {
                            'pageInfo': {'hasNextPage': true, 'total': 49},
                            'nodes': [
                              {
                                'id': 42,
                                'isAdult': false,
                                'type': 'MANGA',
                                'title': {'english': 'Example', 'native': '例'},
                                'synonyms': ['Alternate title'],
                                'coverImage': {
                                  'extraLarge': 'large',
                                  'medium': 'medium',
                                },
                                'startDate': {
                                  'year': 2008,
                                  'month': 3,
                                  'day': 19,
                                },
                                'averageScore': 83,
                                'format': 'MANGA',
                                'status': 'FINISHED',
                                'genres': ['Drama'],
                                'countryOfOrigin': 'JP',
                                'popularity': 402,
                                'isLicensed': true,
                                'source': 'ORIGINAL',
                                'tags': [
                                  {
                                    'name': 'Rescue',
                                    'category': 'Theme',
                                    'rank': 80,
                                  },
                                ],
                                'chapters': 19,
                                'mediaListEntry': {'score': 94},
                              },
                            ],
                          },
                        },
                      },
                    },
                  },
                ),
              );
            },
          ),
        );
      final result = await AniListApiClient(dio: dio, accessToken: 'fixture')
          .fetchFavouritePage(
            userId: 1,
            kind: AniListFavouriteKind.manga,
            page: 2,
          );
      final item = result.items.single;
      expect(result.hasNextPage, isTrue);
      expect(item.id, 'anilist:manga:42');
      expect(item.posterUrl, 'large');
      expect(item.aliases, containsAll(['例', 'Alternate title']));
      expect(item.rating, 8.3);
      expect(item.genres, ['Drama']);
      expect(item.externalIds['anilist_format'], 'MANGA');
      expect(item.externalIds['anilist_country'], 'JP');
      expect(item.externalIds['anilist_start_date'], '2008-03-19');
      expect(item.externalIds['anilist_popularity'], '402');
      expect(item.externalIds['anilist_is_licensed'], 'true');
      expect(item.externalIds['anilist_tags'], 'Rescue:80:0:0:Theme');
      expect(item.externalIds['anilist_source'], 'ORIGINAL');
      expect(item.episodeCount, 19);
      expect(item.externalIds[aniListFavouritePersonalScoreKey], '94');
    },
  );

  test(
    'favourite progress loads the chosen manga owner without a second set of details',
    () async {
      final dio = Dio()
        ..interceptors.add(
          InterceptorsWrapper(
            onRequest: (request, handler) {
              expect(request.data['variables']['userId'], 73);
              expect(request.data['variables']['type'], 'MANGA');
              expect(request.data['query'], isNot(contains('description')));
              expect(request.data['query'], contains('media { id type }'));
              handler.resolve(
                Response(
                  requestOptions: request,
                  data: {
                    'data': {
                      'MediaListCollection': {
                        'hasNextChunk': false,
                        'lists': [
                          {
                            'name': 'Reading',
                            'status': 'CURRENT',
                            'entries': [
                              {
                                'id': 7,
                                'status': 'CURRENT',
                                'progress': 12,
                                'score': 8.5,
                                'createdAt': 85,
                                'updatedAt': 128,
                                'repeat': 2,
                                'media': {'id': 42, 'type': 'MANGA'},
                              },
                            ],
                          },
                        ],
                      },
                    },
                  },
                ),
              );
            },
          ),
        );
      final entries = await AniListApiClient(
        dio: dio,
        accessToken: 'fixture',
      ).fetchFavouriteListEntries(userId: 73, anime: false);
      expect(entries.single.mediaItem.id, 'anilist:manga:42');
      expect(entries.single.progress, 12);
      expect(entries.single.score, 8.5);
      expect(entries.single.repeat, 2);
      expect(entries.single.createdAt, 85);
      expect(entries.single.updatedAt, 128);
    },
  );

  test(
    'title services preserve streaming links and filter mature recommendations',
    () async {
      final dio = Dio()
        ..interceptors.add(
          InterceptorsWrapper(
            onRequest: (o, h) => h.resolve(
              Response(
                requestOptions: o,
                data: {
                  'data': {
                    'Media': {
                      'id': 42,
                      'type': 'ANIME',
                      'isAdult': false,
                      'recommendations': {
                        'nodes': [
                          for (final adult in [true, false])
                            {
                              'mediaRecommendation': {
                                'id': 42,
                                'type': 'MANGA',
                                'isAdult': adult,
                                'title': {'romaji': 'Manga'},
                              },
                            },
                        ],
                      },
                      'externalLinks': [
                        {
                          'site': 'Watch',
                          'type': 'STREAMING',
                          'url': 'https://example.org/title',
                        },
                        {
                          'site': 'News',
                          'type': 'INFO',
                          'url': 'https://example.org/news',
                        },
                      ],
                      'streamingEpisodes': [
                        {'site': 'Watch', 'url': 'https://example.org/ep1'},
                        {'site': 'Unsafe', 'url': 'file:///tmp/example'},
                      ],
                    },
                  },
                },
              ),
            ),
          ),
        );
      final extras = await AniListApiClient(
        dio: dio,
      ).titleConnections((anilist: 42, mal: null, manga: false));
      expect(
        extras!.sections[CreditSection.recommendations]!.items.single.media!.id,
        'anilist:manga:42',
      );
      expect(extras.links.map((link) => link.site), ['Watch', 'News']);
      expect(extras.links.first.url, Uri.parse('https://example.org/title'));
    },
  );

  test(
    'inbox uses the account token and only resets the count on request',
    () async {
      final reset = <bool>[];
      final dio = Dio()
        ..interceptors.add(
          InterceptorsWrapper(
            onRequest: (o, h) {
              expect(o.headers['Authorization'], 'Bearer fixture');
              final vars = o.data['variables'] as Map;
              if (vars.containsKey('types')) {
                expect(vars['types'], ['ACTIVITY_MENTION']);
                final query = o.data['query'] as String;
                expect(query, contains('type_in:'));
                expect(query, contains('resetNotificationCount:false'));
                expect(
                  query,
                  contains('ActivityMentionNotification { type createdAt }'),
                );
                expect(query, isNot(contains('avatar')));
              }
              if (vars.containsKey('read')) {
                reset.add(vars['read']);
                expect(
                  o.data['query'],
                  contains('coverImage { extraLarge large medium }'),
                );
                expect(o.data['query'], contains('avatar { medium large }'));
              }
              h.resolve(
                Response(
                  requestOptions: o,
                  data: {
                    'data': {
                      'Viewer': {'id': 42, 'unreadNotificationCount': 4},
                      'Page': {
                        'pageInfo': {'hasNextPage': true},
                        'notifications': [
                          {
                            'id': 13,
                            'type': 'AIRING',
                            'media': {
                              'coverImage': {
                                'large': 'https://example.org/cover.jpg',
                              },
                            },
                          },
                          {
                            'id': 12,
                            'type': 'MEDIA_DELETION',
                            'deletedMediaTitle': 'Old title',
                          },
                        ],
                      },
                    },
                  },
                ),
              );
            },
          ),
        );
      final client = AniListApiClient(dio: dio, accessToken: 'fixture');
      expect(await client.unreadNotifications(), 4);
      final inbox = await client.notifications(2);
      expect(inbox.items.first['media'], {
        'coverImage': {'large': 'https://example.org/cover.jpg'},
      });
      expect(inbox.items.last['deletedMediaTitle'], 'Old title');
      expect((await client.notifications(1, markRead: true)).more, isTrue);
      expect(
        await client.notificationAlerts(42, ['ACTIVITY_MENTION']),
        hasLength(2),
      );
      await expectLater(
        client.notificationAlerts(43, ['ACTIVITY_MENTION']),
        throwsStateError,
      );
      expect(reset, [false, true]);
    },
  );

  test(
    'calendar reads every page and deduplicates overlapping episodes',
    () async {
      final pages = <int>[];
      final from = DateTime.utc(2026, 1, 1);
      final dio = Dio()
        ..interceptors.add(
          InterceptorsWrapper(
            onRequest: (o, h) {
              final vars = o.data['variables'] as Map;
              final page = vars['page'] as int;
              pages.add(page);
              expect(vars['from'], from.millisecondsSinceEpoch ~/ 1000 - 1);
              h.resolve(
                Response(
                  requestOptions: o,
                  data: {
                    'data': {
                      'Page': {
                        'pageInfo': {'hasNextPage': page == 1},
                        'airingSchedules': [
                          for (final episode in (page == 1 ? [1] : [1, 2]))
                            {
                              'episode': episode,
                              'airingAt':
                                  from.millisecondsSinceEpoch ~/ 1000 + episode,
                              'media': {
                                'id': 21,
                                'isAdult': false,
                                'title': {'romaji': 'Title'},
                              },
                            },
                        ],
                      },
                    },
                  },
                ),
              );
            },
          ),
        );
      final events = await AniListApiClient(
        dio: dio,
      ).getAiringSchedule(from: from, to: from.add(const Duration(days: 7)));
      expect(pages, [1, 2]);
      expect(events.map((e) => e.id), [
        'anilist-calendar:21:1',
        'anilist-calendar:21:2',
      ]);
    },
  );
}
