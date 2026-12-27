import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/cache/metadata_cache_store.dart';
import '../../../core/content/content_safety_policy.dart';
import '../../../core/network/anilist_request_scheduler.dart';
import '../../../shared/models/media_item.dart';
import '../../catalog/application/catalog_mode.dart';
import '../../catalog/application/catalog_repository.dart';
import '../../catalog/application/catalog_status.dart';
import '../../library/application/canonical_library_repository.dart';
import '../../library/application/local_library_provider.dart';
import '../../profile/application/anilist_user_settings_provider.dart';
import '../../settings/application/settings_state.dart';
import '../../tracking/application/tracker_sync_coordinator.dart';
import '../../tracking/data/anilist_api_client.dart';
import '../../tracking/data/mal_api_client.dart';
import '../../tracking/domain/tracker_models.dart';
import '../../tracking/domain/tracking_sync_models.dart';
import '../data/anime_episode_metadata_client.dart';
import '../data/shikimori_client.dart';
import '../data/tmdb_metadata_provider.dart';
import '../domain/anime_episode_metadata.dart';
import '../domain/metadata_provider.dart';
import '../domain/tmdb_episode_metadata.dart';
import 'media_catalog.dart';
import 'metadata_cache_provider.dart';
import 'metadata_content_policy.dart';

export 'media_catalog.dart' show BoardRails;

// TMDB (primary)

final tmdbProviderProvider = Provider<TmdbMetadataProvider?>((Ref ref) {
  ref.watch(
    settingsProvider.select(
      (settings) => (
        settings.effectiveTmdbReadAccessToken,
        settings.effectiveTmdbLanguage,
        settings.tmdbRegion,
      ),
    ),
  );
  final SettingsState settings = ref.read(settingsProvider);
  if (settings.effectiveTmdbReadAccessToken.isEmpty) {
    return null;
  }
  return TmdbMetadataProvider(
    readAccessToken: settings.effectiveTmdbReadAccessToken,
    language: settings.effectiveTmdbLanguage,
    region: settings.tmdbRegion,
    policy: ref.watch(metadataContentPolicyProvider),
  );
});

// Shikimori

bool isAniListManga(MediaItem item) => item.isReading;

// Query candidates are joined with a unit-separator so the family key stays a
// value type (records don't give List<String> structural equality).
const String _querySeparator = '\u0001';

final _shikimoriRussianDetailsProvider = FutureProvider.autoDispose
    .family<
      ShikimoriRussianDetails?,
      ({int malId, String queryBlob, bool isManga})
    >((Ref ref, ({int malId, String queryBlob, bool isManga}) key) async {
      final List<String> queries = key.queryBlob
          .split(_querySeparator)
          .where((String q) => q.isNotEmpty)
          .toList(growable: false);
      if (key.malId <= 0 && queries.isEmpty) return null;
      return ref
          .watch(shikimoriClientProvider)
          .getRussianDetailsForMedia(
            malId: key.malId > 0 ? key.malId : null,
            queries: queries,
            isManga: key.isManga,
          );
    });

/// The Russian title from Shikimori, whatever the title language is.
final russianCatalogTitleProvider = FutureProvider.autoDispose
    .family<String?, ({int mal, bool manga})>((ref, key) async {
      final client = ref.watch(shikimoriClientProvider);
      final result = key.manga
          ? await client.batchRussianMangaTitles([key.mal])
          : await client.batchRussianTitles([key.mal]);
      return result[key.mal];
    });

/// Resolve only the presentation string. Edits and navigation keep the
/// canonical item, and a translated value must pass the current display policy.
String localizedCatalogTitle(
  WidgetRef ref,
  MediaItem item, {
  String? fallback,
}) {
  if (item.type != MediaType.anime && item.type != MediaType.manga ||
      !item.id.startsWith('anilist:') && !item.id.startsWith('mal:')) {
    return fallback ?? item.title;
  }
  final policy = ref.watch(metadataContentPolicyProvider);
  if (!policy.allowsMedia(item) || policy.isProviderDesignated(item)) {
    return policy.forDisplay(item).title;
  }
  final display = localizedCatalogItem(ref, item, titleOnly: true);
  final title = policy.forDisplay(display).title;
  if (fallback == null || fallback == item.title) return title;
  return item.title.isEmpty
      ? fallback
      : fallback.replaceFirst(item.title, title);
}

MediaItem localizedCatalogItem(
  WidgetRef ref,
  MediaItem item, {
  bool titleOnly = false,
}) {
  if (item.type != MediaType.anime && item.type != MediaType.manga) return item;
  if (!item.id.startsWith('anilist:') && !item.id.startsWith('mal:')) {
    return item;
  }
  final int malId = int.tryParse(item.externalIds['mal'] ?? '') ?? 0;
  final language = ref.watch(aniListEffectiveTitleLanguageProvider);
  if (language != 'RUSSIAN') {
    // A persisted item can still carry a previous display translation.
    final field = switch (language) {
      'ENGLISH' => 'anilist_title_english',
      'NATIVE' => 'anilist_title_native',
      'ROMAJI' => 'anilist_title_romaji',
      _ => null,
    };
    final original = field == null ? null : item.externalIds[field];
    return original == null ? item : item.withTranslatedTitle(original);
  }
  if (malId <= 0) return item;
  if (titleOnly) {
    final manga = isAniListManga(item);
    final title =
        ref
            .watch(russianCatalogTitleProvider((mal: malId, manga: manga)))
            .value ??
        ref
            .read(shikimoriClientProvider)
            .cachedRussianTitle(malId, isManga: manga);
    return title == null ? item : item.withTranslatedTitle(title);
  }
  // Prefer stable source aliases so accepting the translated item does not
  // trigger another request for its newly translated display title.
  final List<String> queries = <String>{
    item.originalTitle.trim(),
    ...item.aliases.map((alias) => alias.trim()),
  }.where((query) => query.isNotEmpty).toList();
  if (queries.isEmpty && item.title.trim().isNotEmpty) {
    queries.add(item.title.trim());
  }
  if (malId <= 0 && queries.isEmpty) return item;
  final russian = ref
      .watch(
        _shikimoriRussianDetailsProvider((
          malId: malId,
          queryBlob: queries.join(_querySeparator),
          isManga: isAniListManga(item),
        )),
      )
      .value;
  if (russian == null) return item;
  return item
      .withTranslatedTitle(russian.title)
      .copyWith(
        overview: russian.description.isEmpty ? null : russian.description,
      );
}

final shikimoriClientProvider = Provider<ShikimoriClient>(
  (Ref ref) => ShikimoriClient(),
);

// AniList

final anilistApiClientProvider = Provider<AniListApiClient>((Ref ref) {
  ref.watch(
    settingsProvider.select(
      (settings) => (settings.anilistViewerId, settings.anilistAccessToken),
    ),
  );
  final SettingsState settings = ref.read(settingsProvider);
  final String token = settings.anilistAccessToken.trim();
  return AniListApiClient(
    accessToken: token.isEmpty ? null : token,
    titleLanguage: ref.watch(aniListEffectiveTitleLanguageProvider),
    policy: ref.watch(metadataContentPolicyProvider),
    shikimori: ref.watch(shikimoriClientProvider),
  );
});

final animeEpisodeMetadataClientProvider = Provider<AnimeEpisodeMetadataClient>(
  (Ref ref) => AnimeEpisodeMetadataClient(),
);

/// Public MAL reads can use an existing OAuth session or an app client ID.
final malCatalogClientProvider = Provider<MalApiClient?>((ref) {
  final (token, customId) = ref.watch(
    settingsProvider.select(
      (settings) => (
        settings.hasMalSession ? settings.malAccessToken.trim() : '',
        settings.effectiveMalClientId(
          isMobile:
              !kIsWeb &&
              (defaultTargetPlatform == TargetPlatform.android ||
                  defaultTargetPlatform == TargetPlatform.iOS),
        ),
      ),
    ),
  );
  if (token.isEmpty && customId.isEmpty) return null;
  return MalApiClient(
    accessToken: token,
    catalogClientId: token.isEmpty ? customId : '',
    policy: ref.watch(metadataContentPolicyProvider),
    onRefreshToken: token.isEmpty
        ? null
        : ref.read(settingsProvider.notifier).refreshMalToken,
  );
});

// Only an explicit user retry can bypass the outage hint. Both the shared
// request budget and a persisted server rate limit survive a manual refresh.
final aniListSchedulerProvider = Provider(
  (_) => AniListRequestScheduler.shared,
);

DateTime? _rateLimitDeadline(TrackerProviderHealth? health) =>
    health?.lastError?.startsWith('Rate limited;') == true
    ? health?.nextRetryAt
    : null;

final aniListDetailsRetrySecondsProvider = Provider.autoDispose<int>((ref) {
  final scheduler = ref.watch(aniListSchedulerProvider);
  final health = ref
      .watch(trackerProviderHealthProvider)
      .value?[TrackerSource.anilist];
  final remaining = scheduler.retryDelay(persisted: _rateLimitDeadline(health));
  if (remaining == Duration.zero) return 0;
  final timer = Timer(
    remaining < const Duration(seconds: 1)
        ? remaining
        : const Duration(seconds: 1),
    ref.invalidateSelf,
  );
  ref.onDispose(timer.cancel);
  return (remaining.inMicroseconds / Duration.microsecondsPerSecond).ceil();
});

// Catalog Mode Routing

final catalogRepositoryProvider = Provider.family<CatalogRepository?, CatalogMode>((
  Ref ref,
  CatalogMode mode,
) {
  final MetadataCacheStore cache = ref.watch(metadataCacheStoreProvider);
  ref.watch(
    settingsProvider.select(
      (settings) => (
        settings.effectiveTmdbReadAccessToken,
        settings.effectiveTmdbLanguage,
        settings.tmdbRegion,
        settings.anilistAccessToken,
        settings.anilistViewerId,
        settings.malViewerId,
      ),
    ),
  );
  final SettingsState settings = ref.read(settingsProvider);
  final String aniListTitleLanguage = ref.watch(
    aniListEffectiveTitleLanguageProvider,
  );
  final policy = ref.watch(metadataContentPolicyProvider);
  final bool aniListAdultContent = policy.allowsAniListAdult;
  CatalogOfflineCallback offlineCallback(CatalogMode mode, String sourceName) {
    return (
      Object error, {
      required String operation,
      required bool usingCache,
    }) {
      markCatalogOffline(
        ref,
        mode: mode,
        sourceName: sourceName,
        operation: operation,
        usingCache: usingCache,
        error: error,
      );
    };
  }

  CatalogOnlineCallback onlineCallback(CatalogMode mode) {
    return ({required String operation}) {
      markCatalogOnline(ref, mode);
    };
  }

  return switch (mode) {
    CatalogMode.tmdb => switch (ref.watch(tmdbProviderProvider)) {
      final TmdbMetadataProvider tmdb => TmdbCatalogRepository(
        tmdb: tmdb,
        cache: cache,
        cacheScope:
            'tmdb.${settings.effectiveTmdbLanguage}.${settings.tmdbRegion}.${policy.allowsTmdbAdult}.${policy.allowsMature}.${policy.allowsAdultCatalog}.v5',
        onOffline: offlineCallback(CatalogMode.tmdb, 'TMDB'),
        onOnline: onlineCallback(CatalogMode.tmdb),
      ),
      null => null,
    },
    CatalogMode.anilist => AniListCatalogRepository(
      // Catalog reads are latency-sensitive. Mutations and reconciliation keep
      // the conservative client above, while Board/Discovery fail over to MAL
      // after one bounded probe instead of waiting through two 30-second
      // AniList timeouts.
      client: AniListApiClient(
        accessToken: settings.anilistAccessToken.trim().isEmpty
            ? null
            : settings.anilistAccessToken.trim(),
        connectTimeout: const Duration(seconds: 4),
        receiveTimeout: const Duration(seconds: 6),
        retryTimeoutReads: false,
        titleLanguage: aniListTitleLanguage,
        policy: policy,
        shikimori: ref.watch(shikimoriClientProvider),
      ),
      cache: cache,
      cacheScope:
          'anilist.$aniListTitleLanguage.$aniListAdultContent.${policy.allowsMalGrayMetadata}.${policy.allowsMature}.${policy.allowsAdultCatalog}.${settings.anilistViewerId ?? "guest"}.${settings.malViewerId ?? "public"}.v7',
      tmdb: ref.watch(tmdbProviderProvider),
      malFallback: ref.watch(malCatalogClientProvider),
      resolveMalId: (String mediaId) async {
        final int? anilistId = int.tryParse(mediaId.split(':').last);
        if (anilistId == null || anilistId <= 0) return null;
        final List<UserMediaState> states = await ref
            .read(trackingSyncStoreProvider)
            .loadStates();
        for (final UserMediaState state in states) {
          final kind = mediaId.startsWith('anilist:manga:') ? 'manga' : 'anime';
          if (state.identity.mediaKind == kind &&
              state.identity.anilistId == anilistId &&
              state.identity.malId != null) {
            return state.identity.malId;
          }
        }
        return null;
      },
      viewerId: settings.anilistViewerId,
      hasAccessToken: settings.anilistAccessToken.trim().isNotEmpty,
      onPrimaryFailure: (Object error) {
        unawaited(
          ref
              .read(trackerSyncCoordinatorProvider)
              .recordProviderFailure(TrackerSource.anilist, error),
        );
      },
      onPrimarySuccess: () {
        unawaited(
          ref
              .read(trackerSyncCoordinatorProvider)
              .recordProviderSuccess(TrackerSource.anilist),
        );
        markCatalogOnline(ref, CatalogMode.anilist);
      },
      onFallback: (Object error, String sourceName) {
        markCatalogOffline(
          ref,
          mode: CatalogMode.anilist,
          sourceName: 'AniList',
          operation: 'catalog',
          usingCache: false,
          error: error,
          fallbackSourceName: sourceName,
        );
      },
      shouldTryPrimary: () async {
        final scheduler = ref.read(aniListSchedulerProvider);
        if (scheduler.catalogRetryAt != null) return false;
        final Map<TrackerSource, TrackerProviderHealth> health = await ref
            .read(trackingSyncStoreProvider)
            .loadHealth();
        final TrackerProviderHealth? aniList = health[TrackerSource.anilist];
        if (CatalogRequestContext.refreshing) {
          return scheduler.retryDelay(persisted: _rateLimitDeadline(aniList)) ==
              Duration.zero;
        }
        if (aniList?.nextRetryAt?.isAfter(DateTime.now().toUtc()) == true) {
          return false;
        }
        final DateTime? failedAt = aniList?.lastFailureAt;
        if (aniList?.availability == TrackerProviderAvailability.unavailable &&
            failedAt != null &&
            DateTime.now().toUtc().difference(failedAt) <
                const Duration(seconds: 45)) {
          return false;
        }
        return true;
      },
      onOffline: offlineCallback(CatalogMode.anilist, 'AniList'),
    ),
  };
});

final activeCatalogRepositoryProvider = Provider<CatalogRepository?>((Ref ref) {
  final CatalogMode mode = ref.watch(catalogModeProvider);
  return ref.watch(catalogRepositoryProvider(mode));
});

// MetadataRepository (search + details)

final metadataRepositoryProvider = Provider<MetadataRepository>((Ref ref) {
  final TmdbMetadataProvider? tmdb = ref.watch(tmdbProviderProvider);
  return MetadataRepository(providers: <MetadataProvider>[?tmdb]);
});

// Riverpod FutureProviders consumed by UI

final boardRailsProvider = FutureProvider.autoDispose<BoardRails>((
  Ref ref,
) async {
  final catalog = ref.watch(activeCatalogRepositoryProvider);
  final policy = ref.watch(metadataContentPolicyProvider);
  if (catalog == null) return BoardRails.empty();
  try {
    final rails = (await CatalogRequestContext.withRefresh(
      kIsWeb && ref.isRefresh,
      catalog.boardRails,
    )).where(policy.allowsMedia);
    if (ref.mounted &&
        catalog.mode == CatalogMode.anilist &&
        (rails.hero?.sourceProvider == 'MyAnimeList' || rails.hero == null)) {
      final retryAt = AniListRequestScheduler.shared.catalogRetryAt;
      final remaining = retryAt?.difference(DateTime.now()) ?? Duration.zero;
      final retry = Timer(
        remaining > const Duration(minutes: 1)
            ? remaining
            : const Duration(minutes: 1),
        ref.invalidateSelf,
      );
      ref.onDispose(retry.cancel);
    }
    return rails;
  } catch (_) {
    return BoardRails.empty();
  }
});

/// The shelves of the Board that [boardRailsProvider] did not bring.
final boardShelvesProvider = FutureProvider.autoDispose<BoardRails>((
  Ref ref,
) async {
  final catalog = ref.watch(activeCatalogRepositoryProvider);
  final policy = ref.watch(metadataContentPolicyProvider);
  if (catalog == null) return BoardRails.empty();
  try {
    return (await CatalogRequestContext.withRefresh(
      kIsWeb && ref.isRefresh,
      catalog.boardShelves,
    )).where(policy.allowsMedia);
  } catch (_) {
    return BoardRails.empty();
  }
});

final discoveryMetadataProvider =
    FutureProvider.family<List<MediaItem>, DiscoveryMetadataQuery>((
      Ref ref,
      DiscoveryMetadataQuery query,
    ) async {
      final CatalogRepository? repository = ref.watch(
        activeCatalogRepositoryProvider,
      );
      if (repository == null) return const <MediaItem>[];
      try {
        return repository.discover(
          search: query.search,
          type: query.type,
          filter: query.filter,
          page: query.page,
          anilistKind: query.anilistKind,
        );
      } catch (_) {
        return const <MediaItem>[];
      }
    });

final mediaDetailsProvider = FutureProvider.autoDispose.family<MediaItem?, String>((
  Ref ref,
  String id,
) async {
  final policy = ref.watch(metadataContentPolicyProvider);
  final refresh = ref.isRefresh;
  final CatalogMode? mode = catalogModeForMediaId(id);
  if (mode == CatalogMode.tmdb) {
    final CatalogRepository? repository = ref.watch(
      catalogRepositoryProvider(CatalogMode.tmdb),
    );
    if (repository == null) {
      // An independent build may have no public credential. Keep its saved
      // entries usable by applying the current policy to the exact local item.
      final saved = ref
          .watch(localLibraryProvider)
          .map((entry) => entry.mediaItem)
          .where((item) => item.id == id)
          .firstOrNull;
      return saved != null && policy.allowsMedia(saved) ? saved : null;
    }
    try {
      final item = await CatalogRequestContext.withRefresh(
        kIsWeb && refresh,
        () => repository.details(id),
      );
      return item != null && policy.allowsMedia(item) ? item : null;
    } catch (_) {
      return null;
    }
  }

  final CatalogRepository? repository = ref.watch(
    catalogRepositoryProvider(CatalogMode.anilist),
  );
  final trackingStore = ref.watch(trackingSyncStoreProvider);
  final canonicalRepository = ref.watch(canonicalLibraryRepositoryProvider);
  final MalApiClient? mal = ref.watch(malCatalogClientProvider);
  // A damaged library must not hide details that the network still provides.
  Future<MediaItem> saved(MediaIdentity identity, MediaItem fetched) async {
    try {
      return await canonicalRepository.enrichPresentationMetadata(
        identity: identity,
        mediaItem: fetched,
      );
    } on Object catch (error) {
      debugPrint('Could not save title details: ${error.runtimeType}');
      return fetched;
    }
  }

  List<UserMediaState> states = const <UserMediaState>[];
  try {
    states = await trackingStore.loadStates();
  } on Object catch (error) {
    debugPrint('Could not read the library: ${error.runtimeType}');
  }
  final MediaIdentity requested = MediaIdentity.fromExternalIds(
    const <String, String>{},
    mediaId: id,
  );
  UserMediaState? localState;
  for (final UserMediaState state in states) {
    if (state.mediaItem.id == id ||
        state.identity.localId == id ||
        (requested.hasProviderId && state.identity.matches(requested))) {
      localState = state;
      break;
    }
  }

  MediaItem? result = localState?.mediaItem;
  final MediaIdentity? localIdentity = localState?.identity;
  if (!refresh &&
      _hasCompleteOfflineDetails(result) &&
      policy.allowsMedia(result!)) {
    return _safeRelatedSeasons(result, policy);
  }
  final String requestId = _bestDetailsMediaId(id, localIdentity);
  if (repository != null && _hasExactDetailRoute(requestId)) {
    try {
      final MediaItem? fetched = await CatalogRequestContext.withRefresh(
        refresh,
        () => repository.details(requestId),
      );
      if (fetched != null) {
        result = await saved(
          localIdentity ??
              MediaIdentity.fromExternalIds(
                fetched.externalIds,
                mediaId: fetched.id,
              ),
          fetched,
        );
      }
    } catch (_) {
      // The exact MAL fallback below can still render the saved entry.
    }
  }

  final MediaIdentity fallbackIdentity =
      localIdentity ??
      MediaIdentity.fromExternalIds(
        result?.externalIds ?? const <String, String>{},
        mediaId: result?.id ?? id,
      );
  final int? malId = fallbackIdentity.malId;
  if (malId != null &&
      mal != null &&
      !requestId.startsWith('mal:') &&
      !_hasCompleteOfflineDetails(result)) {
    try {
      final fallback = await repository?.details(
        fallbackIdentity.mediaKind == 'manga'
            ? 'mal:manga:$malId'
            : 'mal:$malId',
      );
      if (fallback != null) {
        result = await saved(fallbackIdentity, fallback);
      }
    } catch (_) {
      // Keep the canonical snapshot visible if neither provider is available.
    }
  }
  if (result == null) return null;
  return policy.allowsMedia(result)
      ? _safeRelatedSeasons(result, policy)
      : null;
});

/// Independent cover lookup runs only after details load and never changes the
/// saved record, library operation history, or its source permissions.
final alternateCatalogCoverProvider = FutureProvider.autoDispose
    .family<MediaItem?, ({String provider, int id, MediaType type})>((
      ref,
      key,
    ) async {
      final manga = key.type == MediaType.manga;
      final mal = key.provider == 'mal'
          ? ref.watch(malCatalogClientProvider)
          : null;
      final Future<MediaItem?>? request = switch (key.provider) {
        'mal' when manga => mal?.fetchMangaDetails(key.id),
        'mal' when mal != null => mal.fetchAnimeDetails(key.id),
        'mal' =>
          ref.watch(shikimoriClientProvider).fetchRatedAnimeCover(key.id),
        'anilist' =>
          ref
              .watch(anilistApiClientProvider)
              .getMediaDetails(key.id, type: manga ? 'MANGA' : 'ANIME'),
        'anilist_by_mal' when manga =>
          ref.watch(anilistApiClientProvider).resolveMangaByMalId(key.id),
        'anilist_by_mal' =>
          ref.watch(anilistApiClientProvider).resolveAnimeByMalId(key.id),
        _ => null,
      };
      try {
        return await request?.timeout(const Duration(seconds: 5));
      } on Exception {
        return null;
      }
    });

MediaItem _safeRelatedSeasons(MediaItem item, ContentSafetyPolicy policy) =>
    item.copyWith(
      seasons: item.seasons
          .where(
            (season) =>
                !season.externalIds.containsKey('anilist') ||
                policy.allowsMedia(
                  item.copyWith(
                    externalIds: season.externalIds,
                    genres: const [],
                  ),
                ),
          )
          .toList(),
    );

bool _hasExactDetailRoute(String mediaId) {
  final String normalized = mediaId.trim().toLowerCase();
  return normalized.startsWith('anilist:') || normalized.startsWith('mal:');
}

String _bestDetailsMediaId(String requested, MediaIdentity? identity) {
  final int? anilistId = identity?.anilistId;
  if (anilistId != null) {
    return identity!.mediaKind == 'manga'
        ? 'anilist:manga:$anilistId'
        : 'anilist:$anilistId';
  }
  final int? malId = identity?.malId;
  if (malId != null) {
    return identity!.mediaKind == 'manga' ? 'mal:manga:$malId' : 'mal:$malId';
  }
  return requested;
}

bool _hasCompleteOfflineDetails(MediaItem? item) {
  if (item == null) return false;
  if (item.externalIds['mirushin_anilist_metadata'] != null ||
      item.externalIds['mirushin_mal_metadata'] != null) {
    return true;
  }
  final String overview = item.overview.trim();
  return overview.isNotEmpty &&
      overview != 'No AniList description yet.' &&
      item.backdropUrl.trim().isNotEmpty &&
      item.genres.isNotEmpty &&
      (item.runtimeMinutes != null || item.episodeCount != null);
}

final animeEpisodeMetadataProvider =
    FutureProvider.family<
      AnimeEpisodeMetadataBundle,
      AnimeEpisodeMetadataRequest
    >((Ref ref, AnimeEpisodeMetadataRequest request) async {
      if (request.anilistId <= 0) return AnimeEpisodeMetadataBundle.empty;
      final MetadataCacheStore cache = ref.watch(metadataCacheStoreProvider);
      final String cacheKey =
          'anilist.episodeMetadata.${request.anilistId}.${request.languageCode}';
      final Map<String, dynamic>? cached = await cache.read(cacheKey);
      if (cached != null) return _episodeMetadataFromJson(cached);
      if (!request.loadNetwork) return AnimeEpisodeMetadataBundle.empty;

      final AnimeEpisodeMetadataBundle bundle = await ref
          .watch(animeEpisodeMetadataClientProvider)
          .fetch(
            anilistId: request.anilistId,
            languageCode: request.languageCode,
          );
      if (!bundle.isEmpty) {
        await cache.write(cacheKey, _episodeMetadataToJson(bundle));
      }
      return bundle;
    });

final tmdbSeasonEpisodeMetadataProvider =
    FutureProvider.family<
      TmdbSeasonEpisodeMetadataBundle,
      TmdbSeasonEpisodeMetadataRequest
    >((Ref ref, TmdbSeasonEpisodeMetadataRequest request) async {
      if (request.tmdbId <= 0 || request.seasonNumber <= 0) {
        return TmdbSeasonEpisodeMetadataBundle.empty;
      }
      final TmdbMetadataProvider? tmdb = ref.watch(tmdbProviderProvider);
      if (tmdb == null) return TmdbSeasonEpisodeMetadataBundle.empty;

      final MetadataCacheStore cache = ref.watch(metadataCacheStoreProvider);
      final String cacheKey =
          'tmdb.seasonEpisodes.${request.tmdbId}.${request.seasonNumber}';
      final Map<String, dynamic>? cached = await cache.read(cacheKey);
      if (cached != null) return _tmdbSeasonMetadataFromJson(cached);
      if (!request.loadNetwork) return TmdbSeasonEpisodeMetadataBundle.empty;

      final TmdbSeasonEpisodeMetadataBundle bundle = await tmdb
          .getSeasonEpisodes(
            tmdbId: request.tmdbId,
            seasonNumber: request.seasonNumber,
          );
      if (!bundle.isEmpty) {
        await cache.write(cacheKey, _tmdbSeasonMetadataToJson(bundle));
      }
      return bundle;
    });

class AnimeEpisodeMetadataRequest {
  const AnimeEpisodeMetadataRequest({
    required this.anilistId,
    required this.languageCode,
    this.loadNetwork = true,
  });

  final int anilistId;
  final String languageCode;
  final bool loadNetwork;

  @override
  bool operator ==(Object other) {
    return other is AnimeEpisodeMetadataRequest &&
        other.anilistId == anilistId &&
        other.languageCode == languageCode &&
        other.loadNetwork == loadNetwork;
  }

  @override
  int get hashCode => Object.hash(anilistId, languageCode, loadNetwork);
}

class TmdbSeasonEpisodeMetadataRequest {
  const TmdbSeasonEpisodeMetadataRequest({
    required this.tmdbId,
    required this.seasonNumber,
    this.loadNetwork = true,
  });

  final int tmdbId;
  final int seasonNumber;
  final bool loadNetwork;

  @override
  bool operator ==(Object other) {
    return other is TmdbSeasonEpisodeMetadataRequest &&
        other.tmdbId == tmdbId &&
        other.seasonNumber == seasonNumber &&
        other.loadNetwork == loadNetwork;
  }

  @override
  int get hashCode => Object.hash(tmdbId, seasonNumber, loadNetwork);
}

class DiscoveryMetadataQuery {
  const DiscoveryMetadataQuery({
    required this.search,
    required this.type,
    this.filter = 'Trending',
    this.page = 1,
    this.anilistKind,
  });

  final String search;
  final MediaType? type;
  final String filter;
  final int page;
  final String? anilistKind;

  @override
  bool operator ==(Object other) {
    return other is DiscoveryMetadataQuery &&
        other.search == search &&
        other.type == type &&
        other.filter == filter &&
        other.page == page &&
        other.anilistKind == anilistKind;
  }

  @override
  int get hashCode => Object.hash(search, type, filter, page, anilistKind);
}

Map<String, dynamic> _episodeMetadataToJson(AnimeEpisodeMetadataBundle bundle) {
  return <String, dynamic>{
    'anilistId': bundle.anilistId,
    'languageCode': bundle.languageCode,
    'episodes': bundle.episodes.map(
      (int number, AnimeEpisodeMetadata metadata) =>
          MapEntry<String, dynamic>(number.toString(), <String, dynamic>{
            'aniZipImage': metadata.aniZipImage,
            'aniZipTitle': metadata.aniZipTitle,
            'aniListThumbnail': metadata.aniListThumbnail,
            'aniListTitle': metadata.aniListTitle,
            'tvdbTitle': metadata.tvdbTitle,
          }),
    ),
  };
}

AnimeEpisodeMetadataBundle _episodeMetadataFromJson(Map<String, dynamic> json) {
  final Object? episodes = json['episodes'];
  final Map<int, AnimeEpisodeMetadata> parsed = <int, AnimeEpisodeMetadata>{};
  if (episodes is Map) {
    episodes.forEach((Object? key, Object? value) {
      final int? number = int.tryParse(key.toString());
      if (number == null || value is! Map) return;
      parsed[number] = AnimeEpisodeMetadata(
        aniZipImage: value['aniZipImage']?.toString() ?? '',
        aniZipTitle: value['aniZipTitle']?.toString() ?? '',
        aniListThumbnail: value['aniListThumbnail']?.toString() ?? '',
        aniListTitle: value['aniListTitle']?.toString() ?? '',
        tvdbTitle: value['tvdbTitle']?.toString() ?? '',
      );
    });
  }
  return AnimeEpisodeMetadataBundle(
    anilistId: int.tryParse(json['anilistId']?.toString() ?? '') ?? 0,
    languageCode: json['languageCode']?.toString() ?? '',
    episodes: Map<int, AnimeEpisodeMetadata>.unmodifiable(parsed),
  );
}

Map<String, dynamic> _tmdbSeasonMetadataToJson(
  TmdbSeasonEpisodeMetadataBundle bundle,
) {
  return <String, dynamic>{
    'seasonNumber': bundle.seasonNumber,
    'episodes': bundle.episodes.map(
      (int number, TmdbEpisodeMetadata metadata) =>
          MapEntry<String, dynamic>(number.toString(), <String, dynamic>{
            'title': metadata.title,
            'overview': metadata.overview,
            'imageUrl': metadata.imageUrl,
            if (metadata.runtimeMinutes != null)
              'runtimeMinutes': metadata.runtimeMinutes,
          }),
    ),
  };
}

TmdbSeasonEpisodeMetadataBundle _tmdbSeasonMetadataFromJson(
  Map<String, dynamic> json,
) {
  final Object? episodes = json['episodes'];
  final Map<int, TmdbEpisodeMetadata> parsed = <int, TmdbEpisodeMetadata>{};
  if (episodes is Map) {
    episodes.forEach((Object? key, Object? value) {
      final int? number = int.tryParse(key.toString());
      if (number == null || value is! Map) return;
      parsed[number] = TmdbEpisodeMetadata(
        number: number,
        title: value['title']?.toString() ?? '',
        overview: value['overview']?.toString() ?? '',
        imageUrl: value['imageUrl']?.toString() ?? '',
        runtimeMinutes: int.tryParse(value['runtimeMinutes']?.toString() ?? ''),
      );
    });
  }
  return TmdbSeasonEpisodeMetadataBundle(
    seasonNumber: int.tryParse(json['seasonNumber']?.toString() ?? '') ?? 0,
    episodes: Map<int, TmdbEpisodeMetadata>.unmodifiable(parsed),
  );
}
