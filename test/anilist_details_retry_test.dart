import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/app/localization/app_localizations.dart';
import 'package:mirushin/app/theme/app_theme.dart';
import 'package:mirushin/core/cache/metadata_cache_store.dart';
import 'package:mirushin/core/content/content_safety_policy.dart';
import 'package:mirushin/core/network/anilist_request_scheduler.dart';
import 'package:mirushin/features/catalog/application/catalog_mode.dart';
import 'package:mirushin/features/catalog/application/catalog_repository.dart';
import 'package:mirushin/features/library/application/canonical_library_repository.dart';
import 'package:mirushin/features/library/data/canonical_library_database.dart';
import 'package:mirushin/features/media_details/application/anilist_connections.dart';
import 'package:mirushin/features/media_details/presentation/media_details_page.dart';
import 'package:mirushin/features/metadata/application/metadata_cache_provider.dart';
import 'package:mirushin/features/metadata/application/metadata_content_policy.dart';
import 'package:mirushin/features/metadata/application/metadata_providers.dart';
import 'package:mirushin/features/tracking/application/local_first_sync_engine.dart';
import 'package:mirushin/features/tracking/application/tracker_sync_coordinator.dart';
import 'package:mirushin/features/tracking/data/anilist_api_client.dart';
import 'package:mirushin/features/tracking/data/mal_api_client.dart';
import 'package:mirushin/features/tracking/data/tracking_sync_store.dart';
import 'package:mirushin/features/tracking/domain/tracker_models.dart';
import 'package:mirushin/features/tracking/domain/tracking_sync_models.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _id = 'anilist:manga:42';

class _Cache extends MetadataCacheStore {
  final values = <String, Map<String, dynamic>>{};
  @override
  Future<Map<String, dynamic>?> read(String key) async => values[key];
  @override
  Future<void> write(String key, Map<String, dynamic> value) async {
    values[key] = value;
  }
}

class _Transport implements HttpClientAdapter {
  int requests = 0;
  int status = 200;
  Object? body;
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests++;
    return ResponseBody.fromString(
      jsonEncode(
        body ??
            {
              'data': {
                'Media': {
                  'id': 42,
                  'type': 'MANGA',
                  'format': 'MANGA',
                  'isAdult': false,
                  'title': {'english': 'Harbor'},
                  'description': 'Manga description',
                  'status': 'FINISHED',
                },
              },
            },
      ),
      status,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
        'retry-after': ['3'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Transport transport;
  late AniListApiClient client;
  late _Cache cache;
  late Dio dio;
  setUpAll(() => AppLocalizations.load(const Locale('en')));
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({'catalog.mode': 'anilist'});
    transport = _Transport();
    cache = _Cache();
    dio = Dio(BaseOptions(baseUrl: 'https://graphql.anilist.co'))
      ..httpClientAdapter = transport;
    client = AniListApiClient(dio: dio, retryTimeoutReads: false);
    addTearDown(() => dio.close(force: true));
  });

  testWidgets('related manga content waits for explicit retry after 503', (
    tester,
  ) async {
    transport.status = 503;
    final container = ProviderContainer(
      overrides: [anilistApiClientProvider.overrideWithValue(client)],
    );
    addTearDown(container.dispose);
    final related = titleConnectionsProvider((
      anilist: 42,
      mal: null,
      manga: true,
    ));
    container.listen(related, (_, _) {});
    await tester.pump();
    for (var i = 0; i < 11; i++) {
      await tester.pump(const Duration(seconds: 7));
    }
    expect(transport.requests, 1);
    transport.status = 200;
    final retry = container.refresh(related.future);
    await tester.pump(Duration.zero);
    await retry;
    expect(transport.requests, 2);
    expect(container.read(related).hasError, isFalse);
    container.dispose();
  });

  test(
    'reopening fresh manga details does not re-fetch the same title',
    () async {
      final repo = AniListCatalogRepository(
        client: client,
        cache: cache,
        cacheScope: 'test',
      );
      for (int i = 0; i < 5; i++) {
        expect((await repo.details(_id))?.title, 'Harbor');
        await Future<void>.delayed(Duration.zero);
      }
      expect(transport.requests, 1);
    },
  );

  test('concurrent cold reads share one probe and one health update', () async {
    var successes = 0;
    final repo = AniListCatalogRepository(
      client: client,
      cache: cache,
      cacheScope: 'test',
      onPrimarySuccess: () => successes++,
    );
    final responses = await Future.wait(
      List.generate(8, (_) => repo.details(_id)),
    );
    expect(responses.every((item) => item?.id == _id), isTrue);
    expect(transport.requests, 1);
    expect(successes, 1);
  });

  test(
    'an incomplete response cannot replace a saved title or mark the provider healthy',
    () async {
      var successes = 0;
      final offline = <bool>[];
      final repo = AniListCatalogRepository(
        client: client,
        cache: cache,
        cacheScope: 'test',
        onPrimarySuccess: () => successes++,
        onOffline: (_, {required operation, required usingCache}) =>
            offline.add(usingCache),
      );
      transport.body = {'data': null};
      expect(await repo.details(_id), isNull);
      expect(cache.values, isEmpty);
      transport.body = null;
      expect((await repo.details(_id))?.title, 'Harbor');
      final saved = cache.values.values.single;
      transport.body = {
        'data': {'Media': null},
      };
      final fallback = await CatalogRequestContext.withRefresh(
        true,
        () => repo.details(_id),
      );
      expect(fallback?.title, 'Harbor');
      expect(cache.values.values.single, same(saved));
      expect(successes, 1);
      expect(offline, [false, true]);
      expect(transport.requests, 3);
    },
  );

  test('a missing title is not a global outage or a cached success', () async {
    var failures = 0;
    final repo = AniListCatalogRepository(
      client: client,
      cache: cache,
      cacheScope: 'test',
      onPrimaryFailure: (_) => failures++,
    );
    transport.body = {
      'errors': [
        {'status': '404'},
      ],
    };
    expect(await repo.details(_id), isNull);
    transport.status = 404;
    expect(await repo.details(_id), isNull);
    expect(cache.values, isEmpty);
    expect(failures, 0);
    transport.status = 200;
    transport.body = null;
    expect((await repo.details(_id))?.id, _id);
    expect(transport.requests, 3);
  });

  test(
    'manual refresh honors persisted limits but can retry a transient outage',
    () async {
      const store = SharedPreferencesTrackingSyncStore();
      const source = TrackerSource.anilist;
      const health = TrackerProviderHealth(provider: source);
      final now = DateTime.now().toUtc();
      final container = ProviderContainer(
        overrides: [
          metadataCacheStoreProvider.overrideWithValue(cache),
          trackingSyncStoreProvider.overrideWithValue(store),
          metadataContentPolicyProvider.overrideWithValue(
            const ContentSafetyPolicy(),
          ),
          aniListSchedulerProvider.overrideWithValue(
            AniListRequestScheduler(now: () => now),
          ),
        ],
      );
      addTearDown(container.dispose);
      await store.saveHealth({source: health.failure(now, 'network')});
      Future<bool> probe() {
        final repository =
            container.read(catalogRepositoryProvider(CatalogMode.anilist))
                as AniListCatalogRepository;
        return repository.shouldTryPrimary!();
      }

      expect(await probe(), isFalse);
      expect(await CatalogRequestContext.withRefresh(true, probe), isTrue);
      final deadline = now.add(const Duration(seconds: 20));
      await store.saveHealth({
        source: health.failure(
          now,
          TrackerRateLimitException(deadline),
          retryAt: deadline,
        ),
      });
      expect(await CatalogRequestContext.withRefresh(true, probe), isFalse);
    },
  );

  Future<void> pumpManga(
    WidgetTester tester, {
    AniListRequestScheduler? scheduler,
  }) async {
    final database = CanonicalLibraryDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final repo = AniListCatalogRepository(
      client: client,
      cache: cache,
      cacheScope: 'test',
      malFallback: MalApiClient(accessToken: 'fake', dio: dio),
      shouldTryPrimary: () async => scheduler != null
          ? scheduler.catalogRetryAt == null
          : CatalogRequestContext.refreshing,
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          if (scheduler != null)
            aniListSchedulerProvider.overrideWithValue(scheduler),
          canonicalLibraryDatabaseProvider.overrideWithValue(database),
          trackingSyncStoreProvider.overrideWithValue(
            const SharedPreferencesTrackingSyncStore(),
          ),
          catalogRepositoryProvider(
            CatalogMode.anilist,
          ).overrideWithValue(repo),
          metadataContentPolicyProvider.overrideWithValue(
            const ContentSafetyPolicy(),
          ),
          titleConnectionsProvider.overrideWith((ref, key) async => null),
        ],
        child: MaterialApp(
          locale: const Locale('en'),
          theme: AppTheme.dark(),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: const [
            AppLocalizations.delegate,
            ...GlobalMaterialLocalizations.delegates,
          ],
          home: const Scaffold(body: MediaDetailsPage(id: _id)),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets(
    'manga Retry probes through a soft outage without a MAL mapping',
    (tester) async {
      await pumpManga(tester);
      expect(find.text('Details unavailable'), findsOneWidget);
      expect(transport.requests, 0);
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();
      expect(transport.requests, 1);
      expect(find.byKey(const ValueKey('details-$_id')), findsOneWidget);
      expect(find.text('Details unavailable'), findsNothing);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(Duration.zero);
    },
  );

  testWidgets('manga 429 disables Retry until the server allows one probe', (
    tester,
  ) async {
    final scheduler = AniListRequestScheduler(now: tester.binding.clock.now);
    scheduler.install(dio);
    transport.status = 429;
    await pumpManga(tester, scheduler: scheduler);
    expect(transport.requests, 1);
    expect(find.textContaining('AniList is busy.'), findsOneWidget);
    await tester.tap(find.text('Retry'));
    await tester.pump(const Duration(seconds: 1));
    expect(transport.requests, 1);
    transport.status = 200;
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    expect(find.textContaining('AniList is busy.'), findsNothing);
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(transport.requests, 2);
    expect(find.byKey(const ValueKey('details-$_id')), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(Duration.zero);
  });
}
