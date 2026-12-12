import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/features/profile/application/anilist_profile_provider.dart';
import 'package:mirushin/features/tracking/data/anilist_api_client.dart';

void main() {
  test('AniList uses the longer timeout and one-second retry delay', () {
    expect(AniListApiClient.defaultReceiveTimeout, const Duration(seconds: 30));
    expect(
      AniListApiClient.defaultTimeoutRetryDelay,
      const Duration(seconds: 1),
    );
  });

  test('public activity feed parses results without an access token', () async {
    final _ActivityFeedAdapter adapter = _ActivityFeedAdapter();
    final Dio dio = Dio()..httpClientAdapter = adapter;
    final AniListApiClient client = AniListApiClient(dio: dio);

    final chunk = await client.fetchActivities(
      typeIn: const <String>['TEXT', 'ANIME_LIST', 'MANGA_LIST'],
      authenticated: false,
    );

    expect(chunk.items, hasLength(1));
    expect(chunk.items.single.id, 42);
    expect(chunk.items.single.primaryUser.name, 'Feed User');
    expect(chunk.items.single.text, 'Hello from AniList');
    expect(chunk.items.single.markup, '<b>Hello from AniList</b>');
    expect(
      chunk.items.single.copyWith(isLiked: true).markup,
      chunk.items.single.markup,
    );
    expect(chunk.hasNextPage, isTrue);
    expect(adapter.authorizationHeader, isNull);
  });

  test(
    'profile activities include tracking updates without replies on later pages',
    () async {
      final adapter = _ActivityFeedAdapter(profileTracking: true);
      final client = AniListApiClient(
        accessToken: 'test-token',
        dio: Dio()..httpClientAdapter = adapter,
      );
      final container = ProviderContainer(
        overrides: [aniListProfileClientProvider.overrideWithValue(client)],
      );
      addTearDown(container.dispose);

      final page = await container.read(
        aniListActivitiesProvider(
          const AniListActivitiesQuery(userId: 7, page: 2, perPage: 4),
        ).future,
      );

      expect(adapter.variables['userId'], 7);
      expect(adapter.variables['page'], 2);
      expect(adapter.variables['perPage'], 4);
      expect(adapter.variables, isNot(contains('hasRepliesOrText')));
      expect(page.items.single.type, 'ANIME_LIST');
      expect(page.items.single.primaryUser.id, 7);
      expect(page.items.single.replyCount, 0);
      expect(page.hasNextPage, isTrue);
    },
  );

  test(
    'a missing activity response is a failure, not an empty timeline',
    () async {
      final client = AniListApiClient(
        dio: Dio()
          ..httpClientAdapter = _ActivityFeedAdapter(missingActivities: true),
      );
      await expectLater(
        client.fetchActivities(authenticated: false),
        throwsStateError,
      );
    },
  );

  test('a timed-out AniList request is retried once', () async {
    final _ActivityFeedAdapter adapter = _ActivityFeedAdapter(timeouts: 1);
    final Dio dio = Dio()..httpClientAdapter = adapter;
    final AniListApiClient client = AniListApiClient(
      dio: dio,
      timeoutRetryDelay: Duration.zero,
    );

    final chunk = await client.fetchActivities(
      typeIn: const <String>['TEXT'],
      authenticated: false,
    );

    expect(chunk.items.single.id, 42);
    expect(adapter.requestCount, 2);
  });

  test('a second AniList timeout is returned to cache fallback', () async {
    final _ActivityFeedAdapter adapter = _ActivityFeedAdapter(timeouts: 2);
    final Dio dio = Dio()..httpClientAdapter = adapter;
    final AniListApiClient client = AniListApiClient(
      dio: dio,
      timeoutRetryDelay: Duration.zero,
    );

    await expectLater(
      client.fetchActivities(
        typeIn: const <String>['TEXT'],
        authenticated: false,
      ),
      throwsA(
        isA<DioException>().having(
          (DioException error) => error.type,
          'type',
          DioExceptionType.receiveTimeout,
        ),
      ),
    );
    expect(adapter.requestCount, 2);
  });

  test('non-timeout AniList failures are not retried', () async {
    final _ActivityFeedAdapter adapter = _ActivityFeedAdapter(statusCode: 500);
    final Dio dio = Dio()..httpClientAdapter = adapter;
    final AniListApiClient client = AniListApiClient(
      dio: dio,
      timeoutRetryDelay: Duration.zero,
    );

    await expectLater(
      client.fetchActivities(
        typeIn: const <String>['TEXT'],
        authenticated: false,
      ),
      throwsA(
        isA<DioException>().having(
          (DioException error) => error.type,
          'type',
          DioExceptionType.badResponse,
        ),
      ),
    );
    expect(adapter.requestCount, 1);
  });

  test('timed-out AniList mutations are not duplicated', () async {
    final _ActivityFeedAdapter adapter = _ActivityFeedAdapter(timeouts: 1);
    final Dio dio = Dio()..httpClientAdapter = adapter;
    final AniListApiClient client = AniListApiClient(
      accessToken: 'token',
      dio: dio,
      timeoutRetryDelay: Duration.zero,
    );

    await expectLater(
      client.toggleActivityLike(42),
      throwsA(
        isA<DioException>().having(
          (DioException error) => error.type,
          'type',
          DioExceptionType.receiveTimeout,
        ),
      ),
    );
    expect(adapter.requestCount, 1);
  });
}

class _ActivityFeedAdapter implements HttpClientAdapter {
  _ActivityFeedAdapter({
    this.timeouts = 0,
    this.statusCode = 200,
    this.profileTracking = false,
    this.missingActivities = false,
  });

  final int timeouts;
  final int statusCode;
  final bool profileTracking;
  final bool missingActivities;
  late Map<String, dynamic> variables;
  int requestCount = 0;
  String? authorizationHeader;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requestCount += 1;
    final data = options.data as Map<String, dynamic>;
    variables = data['variables'] as Map<String, dynamic>;
    authorizationHeader = options.headers['Authorization']?.toString();
    if (requestCount <= timeouts) {
      throw DioException(
        requestOptions: options,
        type: DioExceptionType.receiveTimeout,
        message: 'AniList receive timeout',
      );
    }
    return ResponseBody.fromString(
      jsonEncode(<String, Object>{
        'data': <String, Object>{
          'Page': <String, Object>{
            'pageInfo': <String, Object>{'hasNextPage': true, 'total': 5000},
            if (!missingActivities)
              'activities': <Object>[
                if (profileTracking) ...[
                  if (variables['hasRepliesOrText'] != true)
                    <String, Object>{
                      'id': 43,
                      'type': 'ANIME_LIST',
                      'media': {'id': 21, 'isAdult': false},
                      'replyCount': 0,
                      'status': 'watched episode',
                      'progress': '8',
                      'user': {'id': 7, 'name': 'Feed User'},
                    },
                ] else
                  <String, Object>{
                    'id': 42,
                    'type': 'TEXT',
                    'replyCount': 2,
                    'likeCount': 3,
                    'isLiked': false,
                    'isSubscribed': false,
                    'isPinned': false,
                    'createdAt': 1700000000,
                    'siteUrl': 'https://anilist.co/activity/42',
                    'text': '<b>Hello from AniList</b>',
                    'user': <String, Object>{
                      'id': 7,
                      'name': 'Feed User',
                      'avatar': <String, Object>{
                        'large': 'https://example.com/avatar.jpg',
                      },
                    },
                  },
              ],
          },
        },
      }),
      statusCode,
      headers: <String, List<String>>{
        Headers.contentTypeHeader: <String>['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}
