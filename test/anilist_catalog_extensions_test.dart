import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/features/tracking/data/anilist_api_client.dart';

void main() {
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
      final extras = await AniListApiClient(dio: dio).relatedCatalog(42);
      expect(extras.titles.single.id, 'anilist:manga:42');
      expect(extras.links, {'Watch': Uri.parse('https://example.org/title')});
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
                      'Viewer': {'unreadNotificationCount': 4},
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
