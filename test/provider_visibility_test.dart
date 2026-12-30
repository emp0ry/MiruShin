import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/core/cache/metadata_cache_store.dart';
import 'package:mirushin/core/content/content_safety_policy.dart';
import 'package:mirushin/core/content/distribution_profile.dart';
import 'package:mirushin/features/catalog/application/catalog_repository.dart';
import 'package:mirushin/features/metadata/application/metadata_content_policy.dart';
import 'package:mirushin/features/mirushin_id/application/mirushin_id_controller.dart';
import 'package:mirushin/features/settings/application/content_safety_preferences.dart';
import 'package:mirushin/features/settings/application/settings_state.dart';
import 'package:mirushin/features/tracking/data/anilist_api_client.dart';
import 'package:mirushin/shared/models/media_item.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Guest extends SettingsController {
  @override
  SettingsState build() => const SettingsState();
  void signIn() => state = state.copyWith(
    anilistViewerId: 23,
    anilistAccessToken: 'test-only',
  );
}

MediaItem record(
  Map<String, String> raw, {
  String kind = 'anime',
  String owner = 'AniList',
  String route = 'anilist:3',
}) => MediaItem.fromJson({
  'title': 'A study of violence and trauma',
  'id': route,
  'sourceProvider': owner,
  'type': kind,
  'overview': 'An ordinary documentary.',
  'externalIds': raw,
});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));
  test(
    'Session declaration and consent are independent, reset on identity change and restart',
    () async {
      ProviderContainer guest() => ProviderContainer(
        overrides: [
          mirushinIdProvider.overrideWithValue(null),
          settingsProvider.overrideWith(_Guest.new),
        ],
      );
      final c = guest();
      addTearDown(c.dispose);
      await c.read(contentSafetyPreferencesProvider.future);
      await c.pump();
      bool allowed() =>
          c.read(metadataContentPolicyProvider).allowsAniListAdult;
      expect(allowed(), isFalse);
      if (!DistributionProfile.current.allowsGuestDeclaration) return;
      await c.pump();
      final declaration = c.read(guestDeclarationProvider.notifier);
      final consent = c.read(deviceAdultMetadataOptInProvider.notifier);
      consent.setEnabled(true);
      expect(allowed(), isFalse);
      declaration.declare(true);
      expect(allowed(), isFalse);
      consent.setEnabled(true);
      expect(allowed(), isTrue);
      expect(c.read(metadataContentPolicyProvider).allowsTmdbAdult, isTrue);
      expect(
        c.read(metadataContentPolicyProvider).allowsSensitiveArtwork,
        DistributionProfile.current.allowsAdultDesignatedCatalog,
      );
      final restart = guest();
      addTearDown(restart.dispose);
      await restart.read(contentSafetyPreferencesProvider.future);
      expect(
        restart.read(metadataContentPolicyProvider).allowsAniListAdult,
        isFalse,
      );
      (c.read(settingsProvider.notifier) as _Guest).signIn();
      expect(allowed(), isFalse);
      expect(c.read(guestDeclarationProvider), isFalse);
    },
  );
  test(
    'Raw classification, artwork, source and discovery decisions across all profiles',
    () {
      final neutral = record({
        'anilist': '3',
        'anilist_is_adult': 'true',
        'mal_rating': 'rx',
      });
      final plain = record({
        'anilist': '3',
        'anilist_is_adult': 'false',
        'shikimori_rating': 'rx',
        'poster_classification': 'prohibited',
      });
      final manga = record(
        {'mal': '3', 'mal_nsfw': 'gray', 'mal_rating': 'r+'},
        kind: 'manga',
        owner: 'MyAnimeList',
        route: 'mal:manga:3',
      );
      final film = record(
        {
          'tmdb': '3',
          'tmdb_adult': 'false',
          'tmdb_certification': '18',
          'tmdb_certification_region': 'GB',
        },
        kind: 'movie',
        owner: 'TMDB',
        route: 'tmdb:movie:3',
      );
      final tv = record(
        {
          'tmdb': '3',
          'tmdb_adult': 'false',
          'tmdb_certification': 'TV-MA',
          'tmdb_certification_region': 'US',
        },
        kind: 'series',
        owner: 'TMDB',
        route: 'tmdb:tv:3',
      );
      for (final distribution in DistributionProfile.values) {
        for (final minor in [false, true]) {
          for (final mature in [false, true]) {
            for (final optIn in [false, true]) {
              for (final allowViewer in [false, true]) {
                final p = ContentSafetyPolicy(
                  distribution: distribution,
                  knownMinor: minor,
                  adultEligible: true,
                  showMature: mature,
                  tmdbAdultOptIn: optIn,
                  aniListAdultOptIn: optIn && allowViewer,
                );
                expect(
                  p.allowsMedia(neutral),
                  !minor &&
                      optIn &&
                      allowViewer &&
                      distribution.allowsNeutralAdultMetadata,
                );
                expect(p.artworkFor(neutral), ArtworkVisibility.placeholder);
                expect(p.allowsRecommendation(neutral), isFalse);
                expect(p.allowsAddonClaim(ContentRating.prohibited), isFalse);
                expect(
                  p.allowsMedia(plain),
                  distribution != DistributionProfile.invalid,
                );
                expect(p.artworkFor(plain), ArtworkVisibility.placeholder);
                for (final item in [manga, film, tv]) {
                  expect(
                    p.allowsSources(item),
                    !minor && mature && distribution.allowsOrdinaryMature,
                  );
                  expect(p.decisionFor(item).rating, ContentRating.mature);
                  expect(
                    MediaItem.fromJson(item.toJson()).externalIds,
                    item.externalIds,
                  );
                }
                expect(
                  p.decisionFor(record({'anilist': '3'})).rating,
                  ContentRating.unknown,
                );
              }
            }
          }
        }
      }
    },
  );
  test(
    'Discovery sends account credentials only for explicit list filters',
    () async {
      final auth = <Object?>[];
      final dio = Dio()
        ..interceptors.add(
          InterceptorsWrapper(
            onRequest: (options, handler) {
              auth.add(options.headers['Authorization']);
              handler.resolve(
                Response(
                  requestOptions: options,
                  data: {
                    'data': {
                      'Page': {'media': []},
                    },
                  },
                ),
              );
            },
          ),
        );
      addTearDown(dio.close);
      final client = AniListApiClient(dio: dio, accessToken: 'fixture');
      for (final onList in <bool?>[null, true, false]) {
        await client.getAdvancedFilteredCatalog(type: 'MANGA', onList: onList);
      }
      expect(auth, [null, 'Bearer fixture', 'Bearer fixture']);
    },
  );

  test(
    'Real client, guest filters, cached and fresh search and a restricted replay',
    () async {
      final cache = const MetadataCacheStore();
      final calls = <bool>[];
      final dio = Dio();
      addTearDown(dio.close);
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (r, h) {
            final query = r.data['query'] as String;
            calls.add(query.contains('isAdult: false'));
            final rows = [
              for (final id in [1, 2])
                {
                  'id': id,
                  'type': 'ANIME',
                  'isAdult': id == 2,
                  'title': {'romaji': 'Story $id'},
                },
            ];
            h.resolve(
              Response(
                requestOptions: r,
                statusCode: 200,
                data: {
                  'data': {
                    'Page': {'media': rows},
                  },
                },
              ),
            );
          },
        ),
      );
      const safe = ContentSafetyPolicy();
      const opted = ContentSafetyPolicy(
        guestDeclared: true,
        deviceAdultOptIn: true,
        aniListAdultOptIn: true,
      );
      Future<List<MediaItem>> search(ContentSafetyPolicy p, String key) =>
          AniListCatalogRepository(
            client: AniListApiClient(dio: dio, policy: p),
            cache: cache,
            cacheScope: key,
          ).discover(
            search: 'private test',
            type: null,
            filter: 'Popular',
            page: 1,
            pageSize: 20,
            anilistKind: 'anime',
          );
      expect(await search(safe, 'safe'), hasLength(1));
      expect(await search(opted, 'opted'), hasLength(2));
      expect(await search(opted, 'opted'), hasLength(2));
      expect(await search(safe, 'opted'), hasLength(1));
      expect(calls, [true, false]);
      expect(
        await AniListApiClient(
          dio: dio,
          policy: safe,
        ).getAdvancedFilteredCatalog(type: 'ANIME', isAdult: true),
        isEmpty,
      );
      expect(calls, hasLength(2));
    },
  );
}
