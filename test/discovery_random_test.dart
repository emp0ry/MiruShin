import 'dart:async';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:mirushin/app/app_routes.dart';
import 'package:mirushin/app/navigation/browser_history.dart';
import 'package:mirushin/app/router.dart';
import 'package:mirushin/core/network/anilist_request_scheduler.dart';
import 'package:mirushin/core/widgets/page_back_button.dart';
import 'package:mirushin/features/library/application/canonical_library_repository.dart';
import 'package:mirushin/features/library/application/local_library_provider.dart';
import 'package:mirushin/features/library/data/canonical_library_database.dart';
import 'package:mirushin/features/media_details/application/anilist_connections.dart';
import 'package:mirushin/features/media_details/presentation/media_details_page.dart';
import 'package:mirushin/features/metadata/application/metadata_providers.dart';
import 'package:mirushin/features/metadata/data/tmdb_metadata_provider.dart';
import 'package:mirushin/features/profile/application/anilist_profile_provider.dart';
import 'package:mirushin/features/tracking/application/tracker_library_provider.dart';
import 'package:mirushin/features/tracking/application/tracker_sync_coordinator.dart';
import 'package:mirushin/features/tracking/data/anilist_api_client.dart';
import 'package:mirushin/shared/models/library_item.dart';
import 'package:mirushin/shared/models/media_item.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/library_test_labels.dart';

class _EmptyLibrary extends LocalLibraryController {
  @override
  List<LibraryItem> build() => [];
}

Future<void> _frames(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<GoRouter> _start(
  WidgetTester tester,
  String path, {
  double width = 1250,
  void Function(int)? move,
  AniListApiClient? randomClient,
  TmdbMetadataProvider? tmdb,
  AniListRequestScheduler? scheduler,
}) async {
  SharedPreferences.setMockInitialValues({
    'settings.appLanguage': 'en',
    if (tmdb != null) 'catalog.mode': 'tmdb',
  });
  tester.view.physicalSize = Size(width, 840);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final database = CanonicalLibraryDatabase(NativeDatabase.memory());
  addTearDown(database.close);
  final router = buildAppRouter(path);
  addTearDown(router.dispose);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        canonicalLibraryDatabaseProvider.overrideWithValue(database),
        if (scheduler != null)
          aniListSchedulerProvider.overrideWithValue(scheduler),
        localLibraryProvider.overrideWith(_EmptyLibrary.new),
        trackerLocalAnimeLibraryProvider.overrideWith(
          (_) async =>
              const TrackerLocalAnimeLibrary(folders: [], pendingMutations: []),
        ),
        trackerAnimeListProvider.overrideWith((_) async => []),
        trackerMangaListProvider.overrideWith((_) async => []),
        trackerProviderHealthProvider.overrideWith((_) async => {}),
        trackerLocalMangaLibraryProvider.overrideWith(
          (_) async =>
              const TrackerLocalAnimeLibrary(folders: [], pendingMutations: []),
        ),
        titleConnectionsProvider.overrideWith((_, _) async => null),
        if (tmdb != null) tmdbProviderProvider.overrideWithValue(tmdb),
        if (randomClient != null)
          aniListProfileClientProvider.overrideWithValue(randomClient),
        activeCatalogRepositoryProvider.overrideWithValue(null),
        mediaDetailsProvider.overrideWith((_, _) async {
          final item = router.state.extra;
          return item is MediaItem ? item : null;
        }),
      ],
      child: MaterialApp.router(
        routerConfig: move == null ? router : browserRouterConfig(router, move),
        localizationsDelegates: const [LibraryTestLabels()],
      ),
    ),
  );
  await _frames(tester);
  return router;
}

Future<void> _close(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 5));
}

AniListApiClient _randomClient(
  FutureOr<List<int>> Function(Map<String, dynamic> variables) fetch,
) {
  final dio = Dio()
    ..interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) async {
          final query = options.data['query'] as String;
          if (query.contains('query Genres') ||
              query.contains('query MediaTags')) {
            handler.resolve(
              Response(
                requestOptions: options,
                data: {
                  'data': {
                    'GenreCollection': ['Adventure'],
                    'MediaTagCollection': [],
                  },
                },
              ),
            );
            return;
          }
          final variables = options.data['variables'] as Map<String, dynamic>;
          final ids = await fetch(variables);
          handler.resolve(
            Response(
              requestOptions: options,
              data: {
                'data': {
                  'Page': {
                    'media': [
                      for (final id in ids)
                        {
                          'id': id,
                          'type': variables['type'],
                          'title': {'romaji': 'Pick $id'},
                          'isAdult': id == 99,
                          'startDate': {'year': 2021},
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
  return AniListApiClient(dio: dio);
}

void main() {
  for (final width in [390.0, 1250.0]) {
    testWidgets(
      'Discovery dice keeps filters and draws without replacement on Back at $width',
      (tester) async {
        final calls = <Map<String, dynamic>>[];
        final router = await _start(
          tester,
          '/discovery?kind=manga',
          width: width,
          randomClient: _randomClient((variables) {
            calls.add(variables);
            return [1, 2, 1, 99];
          }),
        );
        final dice = find.byKey(const ValueKey('discovery-random-button'));
        final roll = find.byKey(const ValueKey('random-roll'));
        await tester.tap(dice);
        await _frames(tester);
        expect(router.state.uri.path, AppRoutes.discoveryRandom);
        expect(find.text('Characters'), findsNothing);
        expect(calls, isEmpty);

        final years = find.byType(DropdownButton<int?>);
        tester.widget<DropdownButton<int?>>(years.first).onChanged!(2022);
        tester.widget<DropdownButton<int?>>(years.last).onChanged!(2021);
        await _frames(tester);
        expect(tester.widget<FilledButton>(roll).onPressed, isNull);
        tester.widget<DropdownButton<int?>>(years.first).onChanged!(2020);
        await _frames(tester);

        final picks = <String>{};
        for (var i = 0; i < 2; i++) {
          await tester.tap(roll);
          await _frames(tester);
          final details = tester.widget<MediaDetailsPage>(
            find.byType(MediaDetailsPage),
          );
          expect(details.initialItem?.id, details.id);
          expect(router.state.uri.pathSegments.last, details.id);
          picks.add(details.id);
          if (i == 0) {
            await tester.tap(find.byType(PageBackButton).first);
          } else {
            await tester.binding.handlePopRoute();
          }
          await _frames(tester);
          expect(router.state.uri.path, AppRoutes.discoveryRandom);
          expect(find.text('Roll again'), findsOneWidget);
          expect(tester.widget<DropdownButton<int?>>(years.first).value, 2020);
          expect(tester.widget<DropdownButton<int?>>(years.last).value, 2021);
        }
        expect(picks, {'anilist:manga:1', 'anilist:manga:2'});
        expect(calls.single, containsPair('type', 'MANGA'));
        expect(calls.single['startDate_greater'], 20191231);
        expect(calls.single['startDate_lesser'], 20220000);
        expect(calls.single['perPage'], 50);
        expect(calls.single['page'], 1);
        expect(find.textContaining('You’ve seen all matches'), findsOneWidget);
        await tester.tap(find.byType(PageBackButton).first);
        await _frames(tester);
        expect(router.state.uri.toString(), '/discovery?kind=manga');
        expect(dice, findsOneWidget);
        expect(find.text('Filters (active)'), findsNothing);
        await _close(tester);
      },
    );
  }

  testWidgets(
    'Discovery dice ignores duplicate taps and late results after a type change',
    (tester) async {
      final pending = Completer<List<int>>();
      final calls = <String>[];
      final router = await _start(
        tester,
        AppRoutes.discovery,
        randomClient: _randomClient((variables) {
          final type = variables['type'] as String;
          calls.add(type);
          if (type == 'ANIME') return pending.future;
          return [5];
        }),
      );
      await tester.tap(find.byKey(const ValueKey('discovery-random-button')));
      await _frames(tester);
      final roll = find.byKey(const ValueKey('random-roll'));
      await tester.tap(roll);
      await tester.tap(roll);
      await _frames(tester);
      expect(calls, ['ANIME']);
      await tester.tap(find.text('Manga').first);
      await _frames(tester);
      pending.complete([3]);
      await _frames(tester);
      expect(router.state.uri.path, AppRoutes.discoveryRandom);
      await tester.tap(roll);
      await _frames(tester);
      expect(calls, ['ANIME', 'MANGA']);
      expect(router.state.uri.pathSegments.last, 'anilist:manga:5');
      await _close(tester);
    },
  );

  testWidgets('Discovery dice stays usable after browser Back', (tester) async {
    var calls = 0;
    final router = await _start(
      tester,
      AppRoutes.discovery,
      move: (_) {},
      randomClient: _randomClient((_) {
        calls++;
        return [6, 7];
      }),
    );
    await tester.tap(find.byKey(const ValueKey('discovery-random-button')));
    await _frames(tester);
    final picker = router.routeInformationProvider.value;
    final roll = find.byKey(const ValueKey('random-roll'));
    await tester.tap(roll);
    await _frames(tester);
    final first = router.state.uri;
    expect(find.byType(MediaDetailsPage), findsOneWidget);
    await router.routeInformationProvider.didPushRouteInformation(picker);
    await _frames(tester);
    expect(tester.widget<FilledButton>(roll).onPressed, isNotNull);
    await tester.tap(roll);
    await _frames(tester);
    expect(find.byType(MediaDetailsPage), findsOneWidget);
    expect(router.state.uri, isNot(first));
    expect(calls, 1);
    await _close(tester);
  });

  testWidgets(
    'Discovery dice pauses after a rate limit and retries only on tap',
    (tester) async {
      var calls = 0;
      final scheduler = AniListRequestScheduler(now: tester.binding.clock.now);
      final dio = Dio(BaseOptions(baseUrl: 'https://graphql.anilist.co'));
      scheduler.install(dio);
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            calls++;
            handler.reject(
              DioException(
                requestOptions: options,
                response: Response(
                  requestOptions: options,
                  statusCode: 429,
                  headers: Headers.fromMap({
                    'retry-after': ['5'],
                  }),
                ),
              ),
              true,
            );
          },
        ),
      );
      await _start(
        tester,
        AppRoutes.discoveryRandom,
        randomClient: AniListApiClient(dio: dio),
        scheduler: scheduler,
      );
      final roll = find.byKey(const ValueKey('random-roll'));
      await tester.tap(roll);
      await _frames(tester);
      expect(calls, 1);
      expect(tester.widget<FilledButton>(roll).onPressed, isNull);
      expect(find.textContaining('AniList is busy'), findsOneWidget);
      await tester.pump(const Duration(seconds: 6));
      await _frames(tester);
      expect(tester.widget<FilledButton>(roll).onPressed, isNotNull);
      expect(calls, 1);
      await _close(tester);
    },
  );

  testWidgets('Discovery dice uses the selected TMDB type and filters', (
    tester,
  ) async {
    final requests = <RequestOptions>[];
    final dio = Dio()
      ..interceptors.add(
        InterceptorsWrapper(
          onRequest: (o, h) {
            requests.add(o);
            h.resolve(
              Response(
                requestOptions: o,
                data: {
                  'results': [
                    {
                      'id': 42,
                      'title': 'Film',
                      'adult': false,
                      'release_date': '2019-04-07',
                    },
                  ],
                },
              ),
            );
          },
        ),
      );
    final router = await _start(
      tester,
      '/discovery?type=movie',
      width: 390,
      tmdb: TmdbMetadataProvider(readAccessToken: 'fixture', dio: dio),
    );
    await tester.tap(find.byKey(const ValueKey('discovery-random-button')));
    await _frames(tester);
    final years = find.byType(DropdownButton<int?>);
    tester.widget<DropdownButton<int?>>(years.last).onChanged!(2019);
    await _frames(tester);
    await tester.tap(find.byKey(const ValueKey('random-roll')));
    await _frames(tester);
    expect(requests.single.path, '/discover/movie');
    expect(
      requests.single.queryParameters['primary_release_date.lte'],
      '2019-12-31',
    );
    expect(router.state.uri.pathSegments.last, 'tmdb:movie:42');
    await _close(tester);
  });

  testWidgets(
    'Discovery dice copies filters and keeps edits separate from the grid',
    (tester) async {
      final calls = <Map<String, dynamic>>[];
      final router = await _start(
        tester,
        AppRoutes.discovery,
        randomClient: _randomClient((variables) {
          calls.add(variables);
          return [4, 8];
        }),
      );
      Future<void> applyFilter(String key, String name) async {
        await tester.tap(find.byKey(ValueKey(key)));
        await _frames(tester);
        final chip = find.widgetWithText(FilterChip, name);
        await tester.ensureVisible(chip);
        await tester.tap(chip);
        final apply = find.text('Apply');
        await tester.scrollUntilVisible(
          apply.hitTestable(),
          160,
          scrollable: find
              .descendant(
                of: find.byType(BottomSheet),
                matching: find.byType(Scrollable),
              )
              .first,
        );
        await tester.tap(apply);
        await _frames(tester);
      }

      await applyFilter('discovery-filters-button', 'TV');
      await tester.tap(find.byKey(const ValueKey('discovery-random-button')));
      await _frames(tester);
      expect(find.text('Filters (active)'), findsOneWidget);
      await applyFilter('random-filters', 'Finished');
      await tester.tap(find.byKey(const ValueKey('random-roll')));
      await _frames(tester);
      expect(find.byType(MediaDetailsPage), findsOneWidget);
      expect(calls.last['format_in'], ['TV']);
      expect(calls.last['status_in'], ['FINISHED']);
      router.pop();
      await _frames(tester);
      await tester.tap(find.text('Reset'));
      await _frames(tester);
      router.pop();
      await _frames(tester);
      expect(find.text('Filters (active)'), findsOneWidget);
      await _close(tester);
    },
  );

  testWidgets('Discovery dice can continue beyond a full hidden page', (
    tester,
  ) async {
    final pages = <int>[];
    final router = await _start(
      tester,
      AppRoutes.discoveryRandom,
      randomClient: _randomClient((variables) {
        final page = variables['page'] as int;
        pages.add(page);
        return page == 1 ? List.filled(50, 99) : [88];
      }),
    );
    final years = find.byType(DropdownButton<int?>);
    tester.widget<DropdownButton<int?>>(years.first).onChanged!(2021);
    await _frames(tester);
    final roll = find.byKey(const ValueKey('random-roll'));
    await tester.tap(roll);
    await _frames(tester);
    expect(find.textContaining('No matches'), findsOneWidget);
    await tester.tap(roll);
    await _frames(tester);
    expect(pages, [1, 2]);
    expect(router.state.uri.pathSegments.last, 'anilist:88');
    await _close(tester);
  });
}
